/*
Author: WaterRun
Date: 2026-12-15
File: sshd.c
Description: Temporary SSH server using Mbed TLS for X25519 or P-256 key exchange, an ECDSA P-256 host key and AES-CTR with HMAC-SHA-256. At most two authenticated sessions use a single command channel each.
*/

#include "yaca.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <shellapi.h>
#include <tlhelp32.h>

#include "mbedtls/aes.h"
#include "mbedtls/base64.h"
#include "mbedtls/bignum.h"
#include "mbedtls/ctr_drbg.h"
#include "mbedtls/ecdh.h"
#include "mbedtls/ecdsa.h"
#include "mbedtls/ecp.h"
#include "mbedtls/entropy.h"
#include "mbedtls/platform_util.h"
#include "mbedtls/sha256.h"

#define SSHD_SESSIONS 2
#define SSHD_PACKET_MAX 35000
#define SSHD_RAW 8192
#define SSHD_WINDOW 16384
#define SSHD_LINE 1024
#define SSHD_INPUT (2 * SSHD_WINDOW + SSHD_LINE + 4)
#define SSHD_PIPE 8192
#define SSHD_ECHO 512
#define SSHD_IDLE_MS 600000
#define SSHD_LOGIN_MS 60000
#define SSHD_PACKET_MS 30000
#define SSHD_SLICE_MS 250
#define SSHD_TRIES 3
#define SSHD_REQUESTS 20
#define SSHD_COMMAND 8000
#define SSHD_KEY_FILE 121
#define SSHD_BLOB 104
#define SSHD_VERSION "SSH-2.0-yaca_1.0"

#define MSG_DISCONNECT 1
#define MSG_IGNORE 2
#define MSG_UNIMPLEMENTED 3
#define MSG_DEBUG 4
#define MSG_SERVICE_REQUEST 5
#define MSG_SERVICE_ACCEPT 6
#define MSG_KEXINIT 20
#define MSG_NEWKEYS 21
#define MSG_KEX_ECDH_INIT 30
#define MSG_KEX_ECDH_REPLY 31
#define MSG_USERAUTH_REQUEST 50
#define MSG_USERAUTH_FAILURE 51
#define MSG_USERAUTH_SUCCESS 52
#define MSG_GLOBAL_REQUEST 80
#define MSG_REQUEST_SUCCESS 81
#define MSG_REQUEST_FAILURE 82
#define MSG_CHANNEL_OPEN 90
#define MSG_CHANNEL_OPEN_CONFIRMATION 91
#define MSG_CHANNEL_OPEN_FAILURE 92
#define MSG_CHANNEL_WINDOW_ADJUST 93
#define MSG_CHANNEL_DATA 94
#define MSG_CHANNEL_EXTENDED_DATA 95
#define MSG_CHANNEL_EOF 96
#define MSG_CHANNEL_CLOSE 97
#define MSG_CHANNEL_REQUEST 98
#define MSG_CHANNEL_SUCCESS 99
#define MSG_CHANNEL_FAILURE 100

#define REASON_PROTOCOL_ERROR 2
#define REASON_KEY_EXCHANGE_FAILED 3
#define REASON_MAC_ERROR 5
#define REASON_SERVICE_NOT_AVAILABLE 7
#define REASON_BY_APPLICATION 11
#define REASON_NO_MORE_AUTH_METHODS 14

#define KEX_CURVE "curve25519-sha256"
#define KEX_CURVE_LIBSSH "curve25519-sha256@libssh.org"
#define KEX_P256 "ecdh-sha2-nistp256"
#define KEX_OFFER KEX_CURVE "," KEX_CURVE_LIBSSH "," KEX_P256
static const char *const kex_names[] = { KEX_CURVE, KEX_CURVE_LIBSSH, KEX_P256 };
static const char *const cipher_names[] = { "aes128-ctr", "aes192-ctr", "aes256-ctr" };
static const unsigned cipher_bits[] = { 128, 192, 256 };
static const char *const key_names[] = { "ecdsa-sha2-nistp256" };
static const char *const mac_names[] = { "hmac-sha2-256" };
static const char *const none_names[] = { "none" };
static const char *const strict_names[] = { "kex-strict-c-v00@openssh.com" };

/* SEC1 ECPrivateKey DER around the 32-byte scalar and the 65-byte uncompressed point of a P-256 key. */
static const unsigned char key_head[7] = { 0x30, 0x77, 0x02, 0x01, 0x01, 0x04, 0x20 };
static const unsigned char key_middle[17] = { 0xa0, 0x0a, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d,
                                              0x03, 0x01, 0x07, 0xa1, 0x44, 0x03, 0x42, 0x00 };

/* @struct sshd_direction Packet protection for one direction of the transport.
 * @field active int Nonzero after NEWKEYS switched this direction to encryption.
 * @field seq uint32_t Packet sequence number, counted from the first packet.
 * @field aes mbedtls_aes_context Expanded AES encryption key for CTR mode.
 * @field counter unsigned_char[16] Big-endian CTR counter block.
 * @field stream unsigned_char[16] Keystream of the current counter block.
 * @field offset size_t Used bytes of the keystream block.
 * @field inner mbedtls_sha256_context HMAC state after absorbing the inner pad.
 * @field outer mbedtls_sha256_context HMAC state after absorbing the outer pad.
 */
typedef struct sshd_direction {
  int active;
  uint32_t seq;
  mbedtls_aes_context aes;
  unsigned char counter[16];
  unsigned char stream[16];
  size_t offset;
  mbedtls_sha256_context inner;
  mbedtls_sha256_context outer;
} sshd_direction;

/* @struct sshd_channel The single session channel of a connection and its child process.
 * @field open int Nonzero between confirmation and the client's CLOSE.
 * @field id int Channel number assigned by this server.
 * @field pty int Nonzero after pty-req: local echo, line editing and code page conversion.
 * @field started int Nonzero once a shell or command was started.
 * @field exited int Nonzero once the direct child process has ended.
 * @field eof_in int Nonzero after the client ended its input.
 * @field closing int Nonzero after this server sent CLOSE.
 * @field escape int Terminal escape sequence parser state in pty mode.
 * @field cr int Nonzero when the previous input byte was a carriage return.
 * @field carry_set int Nonzero while carry holds an incomplete double-byte character.
 * @field peer uint32_t Channel number at the client.
 * @field window uint32_t Bytes the client still accepts.
 * @field max_packet uint32_t Largest data packet the client accepts.
 * @field local uint32_t Bytes this server still accepts.
 * @field code DWORD Exit code of the child process.
 * @field pid DWORD Process id of the direct child.
 * @field process HANDLE Direct child process, or NULL.
 * @field job HANDLE Job object holding the child tree, or NULL when assignment failed.
 * @field in_write HANDLE Nonblocking write end of the child's standard input, or NULL.
 * @field out_read HANDLE Read end of the child's merged standard output and error, or NULL.
 * @field carry unsigned_char Lead byte kept from the previous output read.
 * @field input unsigned_char* Pending bytes for the child's standard input, SSHD_INPUT capacity.
 * @field input_len size_t Valid bytes in input.
 * @field line_len size_t Bytes in the pty line editor.
 * @field line char[SSHD_LINE] UTF-8 text of the line being typed in pty mode.
 */
typedef struct sshd_channel {
  int open, id, pty, started, exited, eof_in, closing, escape, cr, carry_set;
  uint32_t peer, window, max_packet, local;
  DWORD code, pid;
  HANDLE process, job, in_write, out_read;
  unsigned char carry;
  unsigned char *input;
  size_t input_len, line_len;
  char line[SSHD_LINE];
} sshd_channel;

/* @struct sshd_session State of one accepted connection, owned by its session thread.
 * @field socket SOCKET Nonblocking connected socket.
 * @field serial DWORD Process-local connection identity, independent of the socket and reusable table slot.
 * @field disconnect LONG Set by the local UI while holding the registry lock.
 * @field peer char[64] Client address and port for events.
 * @field reason char[128] Why the connection ended, for the status note.
 * @field deadline DWORD Tick count by which the pending read must complete.
 * @field last DWORD Tick count of the last activity, for the idle timeout.
 * @field authenticated int Nonzero after a successful password login.
 * @field failures int Failed password attempts.
 * @field requests int Authentication requests of any method.
 * @field strict int Nonzero when both sides agreed on strict key exchange.
 * @field kex_done int Nonzero after the first key exchange completed.
 * @field kex_sent int Nonzero when this server's KEXINIT for the current exchange was sent.
 * @field channels int Channel numbers assigned so far.
 * @field closing int Nonzero while a DISCONNECT is being sent, to avoid recursion.
 * @field session_id unsigned_char[32] Exchange hash of the first key exchange.
 * @field version char[256] Client identification string without CR LF.
 * @field kexinit unsigned_char* Payload of the last KEXINIT this server sent.
 * @field kexinit_len size_t Byte length of kexinit.
 * @field rx sshd_direction Client to server protection.
 * @field tx sshd_direction Server to client protection.
 * @field entropy mbedtls_entropy_context Entropy source for this session's generator.
 * @field drbg mbedtls_ctr_drbg_context Random generator for keys, padding and signatures.
 * @field raw unsigned_char[SSHD_RAW] Received socket bytes not yet consumed.
 * @field raw_start size_t First unconsumed byte in raw.
 * @field raw_end size_t End of the received bytes in raw.
 * @field in unsigned_char[] Decrypted incoming packet including its MAC.
 * @field payload const_unsigned_char* Payload of the current incoming packet inside in.
 * @field payload_len size_t Byte length of payload.
 * @field out unsigned_char[] Outgoing packet under construction; the payload starts at offset 5.
 * @field out_len size_t Bytes used in out, including the five header bytes.
 * @field out_bad int Nonzero when the payload under construction overflowed.
 * @field pipe unsigned_char[] Staging buffer for child output.
 * @field wide WCHAR[] UTF-16 staging buffer for code page conversion.
 * @field text char[] Converted text ready to send or to pass to the child.
 * @field echo char[SSHD_ECHO] Pending echo bytes of the pty line editor.
 * @field echo_len size_t Valid bytes in echo.
 * @field channel sshd_channel The session channel.
 */
typedef struct sshd_session {
  SOCKET socket;
  DWORD serial;
  volatile LONG disconnect;
  char peer[64];
  char reason[128];
  DWORD deadline, last;
  int authenticated, failures, requests, strict, kex_done, kex_sent, channels, closing;
  unsigned char session_id[32];
  char version[256];
  unsigned char *kexinit;
  size_t kexinit_len;
  sshd_direction rx, tx;
  mbedtls_entropy_context entropy;
  mbedtls_ctr_drbg_context drbg;
  unsigned char raw[SSHD_RAW];
  size_t raw_start, raw_end;
  unsigned char in[SSHD_PACKET_MAX + 64];
  const unsigned char *payload;
  size_t payload_len;
  unsigned char out[SSHD_PACKET_MAX + 64];
  size_t out_len;
  int out_bad;
  unsigned char pipe[SSHD_PIPE + 4];
  WCHAR wide[SSHD_PIPE + 4];
  char text[3 * SSHD_PIPE + 16];
  char echo[SSHD_ECHO];
  size_t echo_len;
  sshd_channel channel;
} sshd_session;

/* @struct sshd_state Process-wide server state shared by Lua, the listener and the sessions.
 * @field lock CRITICAL_SECTION Guards the text fields and the live client registry.
 * @field clients sshd_session*[SSHD_SESSIONS] Borrowed session pointers removed before socket closure.
 * @field sequence DWORD Last assigned identity, preserved across listener restarts.
 * @field ready int Nonzero after Winsock and the lock were initialized.
 * @field stop LONG Set to ask the listener and every session to end.
 * @field running LONG Nonzero while the listener thread owns the socket.
 * @field listener HANDLE Listener thread, or NULL.
 * @field socket SOCKET Listening socket, owned by the listener thread while it runs.
 * @field port int Listening TCP port.
 * @field connections LONG Live session threads, logged in or not.
 * @field sessions LONG Logged-in sessions.
 * @field secret unsigned_char[32] SHA-256 of the lower-case user name, a NUL and the password.
 * @field host_d unsigned_char[32] Private host key scalar while the server runs.
 * @field host_blob unsigned_char[SSHD_BLOB] Public host key in SSH wire format.
 * @field fingerprint char[64] OpenSSH style SHA256 fingerprint of the host key.
 * @field error char[192] Last start or listener failure.
 * @field note char[192] Last session event worth showing, without secrets.
 * @field peer char[64] Address of the last successful login.
 */
typedef struct sshd_state {
  CRITICAL_SECTION lock;
  sshd_session *clients[SSHD_SESSIONS];
  DWORD sequence;
  int ready;
  volatile LONG stop, running;
  HANDLE listener;
  SOCKET socket;
  int port;
  volatile LONG connections, sessions;
  unsigned char secret[32], host_d[32], host_blob[SSHD_BLOB];
  char fingerprint[64], error[192], note[192], peer[64];
} sshd_state;

static sshd_state g_sshd;

/* Register a socket before its worker starts or retire it before closing its handle.
 * @param s sshd_session* Session whose lifetime includes this call.
 * @param add int Nonzero to reserve a slot, zero to remove the exact pointer.
 * @return int result Nonzero if the registry changed.
 * @effect Publishes an opaque identity and notifies the local panel after releasing the lock.
 * @ownership The listener or worker retains sole ownership of the socket and allocation.
 */
static int register_client(sshd_session *s, int add)
{
  int changed = 0;
  EnterCriticalSection(&g_sshd.lock);
  for (int i = 0; i < SSHD_SESSIONS; ++i) {
    if (g_sshd.clients[i] != (add ? NULL : s)) continue;
    if (add) {
      if (!++g_sshd.sequence) ++g_sshd.sequence;
      s->serial = g_sshd.sequence;
    }
    g_sshd.clients[i] = add ? s : NULL;
    changed = 1;
    break;
  }
  LeaveCriticalSection(&g_sshd.lock);
  if (changed) yaca_event_push("sshd", 0, "clients", 0, NULL, 0);
  return changed;
}

/* @struct sshd_reader Bounds-checked cursor over a received payload.
 * @field at const_unsigned_char* Next unread byte.
 * @field left size_t Unread bytes.
 * @field bad int Nonzero after any read past the end.
 */
typedef struct sshd_reader {
  const unsigned char *at;
  size_t left;
  int bad;
} sshd_reader;

/* Store a 32-bit value in network byte order.
 * @param at unsigned_char* Four writable bytes.
 * @param value uint32_t Value to store.
 * @return void result No return value.
 */
static void be32_put(unsigned char *at, uint32_t value)
{
  at[0] = (unsigned char)(value >> 24);
  at[1] = (unsigned char)(value >> 16);
  at[2] = (unsigned char)(value >> 8);
  at[3] = (unsigned char)value;
}

/* Load a 32-bit value in network byte order.
 * @param at const_unsigned_char* Four readable bytes.
 * @return uint32_t result Decoded value.
 */
static uint32_t be32_get(const unsigned char *at)
{
  return ((uint32_t)at[0] << 24) | ((uint32_t)at[1] << 16) | ((uint32_t)at[2] << 8) | at[3];
}

/* Copy a short note into a shared status field under the state lock.
 * @param field char* Destination inside g_sshd.
 * @param size size_t Destination capacity.
 * @param peer const_char* Optional client address prefix, or NULL.
 * @param text const_char* Message without secrets.
 * @return void result No return value.
 * @effect Replaces the previous note.
 */
static void state_note(char *field, size_t size, const char *peer, const char *text)
{
  EnterCriticalSection(&g_sshd.lock);
  if (peer && *peer) snprintf(field, size, "%s %s", peer, text);
  else snprintf(field, size, "%s", text);
  LeaveCriticalSection(&g_sshd.lock);
}

/* Start a payload reader.
 * @param r sshd_reader* Reader to initialize.
 * @param data const_unsigned_char* Payload bytes, borrowed.
 * @param size size_t Payload length.
 * @return void result No return value.
 */
static void reader_init(sshd_reader *r, const unsigned char *data, size_t size)
{
  r->at = data;
  r->left = size;
  r->bad = 0;
}

/* Read one byte.
 * @param r sshd_reader* Reader.
 * @return unsigned result Byte value, or zero after marking the reader bad.
 */
static unsigned read_u8(sshd_reader *r)
{
  if (r->left < 1) { r->bad = 1; return 0; }
  r->left--;
  return *r->at++;
}

/* Read one uint32.
 * @param r sshd_reader* Reader.
 * @return uint32_t result Value, or zero after marking the reader bad.
 */
static uint32_t read_u32(sshd_reader *r)
{
  uint32_t value;
  if (r->left < 4) { r->bad = 1; return 0; }
  value = be32_get(r->at);
  r->at += 4;
  r->left -= 4;
  return value;
}

/* Read one length-prefixed string.
 * @param r sshd_reader* Reader.
 * @param size size_t* Receives the string length, zero on failure.
 * @return const_unsigned_char* result Borrowed bytes inside the payload, or NULL after marking the reader bad.
 */
static const unsigned char *read_string(sshd_reader *r, size_t *size)
{
  uint32_t length = read_u32(r);
  const unsigned char *data = r->at;
  *size = 0;
  if (r->bad || length > r->left) { r->bad = 1; return NULL; }
  r->at += length;
  r->left -= length;
  *size = length;
  return data;
}

/* Compare a received string with a NUL-terminated name.
 * @param data const_unsigned_char* Received bytes, or NULL.
 * @param size size_t Received length.
 * @param name const_char* Expected ASCII name.
 * @return int result Nonzero for an exact match.
 */
static int same_name(const unsigned char *data, size_t size, const char *name)
{
  return data && strlen(name) == size && !memcmp(data, name, size);
}

/* Choose the first client algorithm this server supports, as RFC 4253 section 7.1 requires.
 * @param list const_unsigned_char* Client name-list, comma separated.
 * @param size size_t Name-list length.
 * @param ours const_char*const* Supported names.
 * @param count int Number of supported names.
 * @return int result Index into ours, or -1 when nothing matches.
 */
static int pick(const unsigned char *list, size_t size, const char *const *ours, int count)
{
  size_t start = 0;
  while (list && start <= size) {
    size_t end = start;
    while (end < size && list[end] != ',') end++;
    for (int i = 0; i < count; ++i)
      if (same_name(list + start, end - start, ours[i])) return i;
    start = end + 1;
  }
  return -1;
}

/* Tell whether a name-list starts with the given name, for first_kex_packet_follows.
 * @param list const_unsigned_char* Client name-list.
 * @param size size_t Name-list length.
 * @param name const_char* Negotiated name.
 * @return int result Nonzero when name is the client's first choice.
 */
static int first_is(const unsigned char *list, size_t size, const char *name)
{
  size_t end = 0;
  while (list && end < size && list[end] != ',') end++;
  return same_name(list, end, name);
}

/* Encode an unsigned big-endian magnitude as an SSH mpint with its length prefix.
 * @param magnitude const_unsigned_char* Big-endian bytes, leading zeros allowed.
 * @param size size_t Number of magnitude bytes.
 * @param out unsigned_char* Destination with room for size + 5 bytes.
 * @return size_t result Encoded byte count.
 */
static size_t mpint_encode(const unsigned char *magnitude, size_t size, unsigned char *out)
{
  size_t extra;
  while (size && !*magnitude) { magnitude++; size--; }
  extra = size && (magnitude[0] & 0x80) ? 1 : 0;
  be32_put(out, (uint32_t)(size + extra));
  if (extra) out[4] = 0;
  memcpy(out + 4 + extra, magnitude, size);
  return 4 + extra + size;
}

/* Hash an SSH string: a uint32 length followed by the bytes.
 * @param hash mbedtls_sha256_context* Running hash.
 * @param data const_void* Bytes to hash.
 * @param size size_t Byte length.
 * @return void result No return value.
 */
static void hash_string(mbedtls_sha256_context *hash, const void *data, size_t size)
{
  unsigned char length[4];
  be32_put(length, (uint32_t)size);
  mbedtls_sha256_update(hash, length, 4);
  mbedtls_sha256_update(hash, (const unsigned char *)data, size);
}

/* Compare two byte strings in time independent of their contents.
 * @param a const_unsigned_char* First buffer.
 * @param b const_unsigned_char* Second buffer.
 * @param size size_t Number of bytes compared.
 * @return int result Nonzero when equal.
 */
static int same_bytes(const unsigned char *a, const unsigned char *b, size_t size)
{
  unsigned char diff = 0;
  for (size_t i = 0; i < size; ++i) diff |= a[i] ^ b[i];
  return diff == 0;
}

/* Hash the login name and password the same way for the configured and the offered credentials.
 * @param user const_unsigned_char* User name bytes; ASCII letters are folded to lower case.
 * @param user_len size_t User name length.
 * @param password const_unsigned_char* Password bytes.
 * @param password_len size_t Password length.
 * @param out unsigned_char* Receives 32 digest bytes.
 * @return void result No return value.
 * @effect Clears the hash state before returning.
 */
static void credential_digest(const unsigned char *user, size_t user_len, const unsigned char *password,
                              size_t password_len, unsigned char *out)
{
  mbedtls_sha256_context hash;
  unsigned char letter, zero = 0;
  mbedtls_sha256_init(&hash);
  mbedtls_sha256_starts(&hash, 0);
  for (size_t i = 0; i < user_len; ++i) {
    letter = user[i] >= 'A' && user[i] <= 'Z' ? (unsigned char)(user[i] + 32) : user[i];
    mbedtls_sha256_update(&hash, &letter, 1);
  }
  mbedtls_sha256_update(&hash, &zero, 1);
  mbedtls_sha256_update(&hash, password, password_len);
  mbedtls_sha256_finish(&hash, out);
  mbedtls_sha256_free(&hash);
}

/* Prepare HMAC-SHA-256 with a 32-byte key by absorbing both pads once.
 * @param d sshd_direction* Direction receiving the MAC state.
 * @param key const_unsigned_char* 32-byte integrity key.
 * @return void result No return value.
 * @effect Clears the expanded pad from the stack.
 */
static void mac_key(sshd_direction *d, const unsigned char *key)
{
  unsigned char pad[64];
  memset(pad, 0x36, sizeof(pad));
  for (int i = 0; i < 32; ++i) pad[i] ^= key[i];
  mbedtls_sha256_init(&d->inner);
  mbedtls_sha256_starts(&d->inner, 0);
  mbedtls_sha256_update(&d->inner, pad, sizeof(pad));
  memset(pad, 0x5c, sizeof(pad));
  for (int i = 0; i < 32; ++i) pad[i] ^= key[i];
  mbedtls_sha256_init(&d->outer);
  mbedtls_sha256_starts(&d->outer, 0);
  mbedtls_sha256_update(&d->outer, pad, sizeof(pad));
  mbedtls_platform_zeroize(pad, sizeof(pad));
}

/* Compute the packet MAC over the sequence number and the unencrypted packet.
 * @param d const_sshd_direction* Direction with its sequence number and MAC state.
 * @param data const_unsigned_char* Packet from the length field to the end of the padding.
 * @param size size_t Packet length.
 * @param out unsigned_char* Receives the 32-byte MAC.
 * @return void result No return value.
 */
static void mac_compute(const sshd_direction *d, const unsigned char *data, size_t size, unsigned char *out)
{
  mbedtls_sha256_context hash;
  unsigned char seq[4], inner[32];
  be32_put(seq, d->seq);
  mbedtls_sha256_init(&hash);
  mbedtls_sha256_clone(&hash, &d->inner);
  mbedtls_sha256_update(&hash, seq, 4);
  mbedtls_sha256_update(&hash, data, size);
  mbedtls_sha256_finish(&hash, inner);
  mbedtls_sha256_clone(&hash, &d->outer);
  mbedtls_sha256_update(&hash, inner, 32);
  mbedtls_sha256_finish(&hash, out);
  mbedtls_sha256_free(&hash);
}

/* Install new keys for one direction after NEWKEYS.
 * @param d sshd_direction* Direction to rekey.
 * @param iv const_unsigned_char* Initial counter block, at least 16 bytes.
 * @param key const_unsigned_char* Encryption key, at least bits / 8 bytes.
 * @param bits unsigned AES key size in bits.
 * @param mac const_unsigned_char* 32-byte integrity key.
 * @return int result Zero on success, -1 when AES rejects the key.
 * @effect Replaces the previous AES and MAC state.
 */
static int direction_keys(sshd_direction *d, const unsigned char *iv, const unsigned char *key, unsigned bits,
                          const unsigned char *mac)
{
  mbedtls_aes_free(&d->aes);
  mbedtls_aes_init(&d->aes);
  if (mbedtls_aes_setkey_enc(&d->aes, key, bits) != 0) return -1;
  memcpy(d->counter, iv, 16);
  memset(d->stream, 0, sizeof(d->stream));
  d->offset = 0;
  mac_key(d, mac);
  d->active = 1;
  return 0;
}

/* Release the key material of one direction.
 * @param d sshd_direction* Direction to clear.
 * @return void result No return value.
 * @effect Zeroizes the AES schedule and both MAC states.
 */
static void direction_free(sshd_direction *d)
{
  mbedtls_aes_free(&d->aes);
  mbedtls_sha256_free(&d->inner);
  mbedtls_sha256_free(&d->outer);
  mbedtls_platform_zeroize(d, sizeof(*d));
}

/* Record why the session ends unless an earlier reason is already set.
 * @param s sshd_session* Session.
 * @param text const_char* Reason without secrets.
 * @return int result Always -1 so callers can return it.
 */
static int session_fail(sshd_session *s, const char *text)
{
  if (!s->reason[0]) snprintf(s->reason, sizeof(s->reason), "%s", text);
  return -1;
}

/* Wait until the socket is readable or writable.
 * @param s sshd_session* Session owning the socket.
 * @param write int Nonzero to wait for writability.
 * @param ms int Longest wait in milliseconds.
 * @return int result Positive when ready, zero on timeout, negative on a socket error.
 */
static int net_ready(sshd_session *s, int write, int ms)
{
  fd_set set, errors;
  struct timeval wait;
  FD_ZERO(&set);
  FD_SET(s->socket, &set);
  errors = set;
  wait.tv_sec = ms / 1000;
  wait.tv_usec = (ms % 1000) * 1000;
  return select(0, write ? NULL : &set, write ? &set : NULL, &errors, &wait);
}

/* Receive more bytes into the empty raw buffer before the session deadline.
 * @param s sshd_session* Session with no unconsumed raw bytes.
 * @return int result Zero after receiving at least one byte, -1 on close, error, timeout or stop.
 */
static int net_fill(sshd_session *s)
{
  s->raw_start = s->raw_end = 0;
  for (;;) {
    int got;
    if (g_sshd.stop || s->disconnect) return session_fail(s, "connection stopped");
    if ((LONG)(GetTickCount() - s->deadline) >= 0) return session_fail(s, "timed out");
    got = recv(s->socket, (char *)s->raw, SSHD_RAW, 0);
    if (got > 0) { s->raw_end = (size_t)got; return 0; }
    if (got == 0) return session_fail(s, "connection closed");
    if (WSAGetLastError() != WSAEWOULDBLOCK) return session_fail(s, "connection reset");
    if (net_ready(s, 0, SSHD_SLICE_MS) < 0) return session_fail(s, "socket error");
  }
}

/* Read exactly size bytes from the connection.
 * @param s sshd_session* Session.
 * @param out unsigned_char* Destination.
 * @param size size_t Byte count.
 * @return int result Zero on success, -1 on failure.
 */
static int net_read(sshd_session *s, unsigned char *out, size_t size)
{
  while (size) {
    size_t n;
    if (s->raw_start == s->raw_end && net_fill(s)) return -1;
    n = s->raw_end - s->raw_start;
    if (n > size) n = size;
    memcpy(out, s->raw + s->raw_start, n);
    s->raw_start += n;
    out += n;
    size -= n;
  }
  return 0;
}

/* Send every byte, waiting for socket buffer space with a bounded delay.
 * @param s sshd_session* Session.
 * @param data const_unsigned_char* Bytes to send.
 * @param size size_t Byte count.
 * @return int result Zero on success, -1 on failure or timeout.
 */
static int net_send(sshd_session *s, const unsigned char *data, size_t size)
{
  DWORD started = GetTickCount();
  while (size) {
    if (s->disconnect) return session_fail(s, "connection stopped");
    int sent = send(s->socket, (const char *)data, size > 65536 ? 65536 : (int)size, 0);
    if (sent > 0) {
      data += sent;
      size -= (size_t)sent;
      continue;
    }
    if (sent < 0 && WSAGetLastError() != WSAEWOULDBLOCK) return session_fail(s, "send failed");
    if (GetTickCount() - started >= (DWORD)(g_sshd.stop ? 2000 : SSHD_PACKET_MS)) return session_fail(s, "send timed out");
    if (net_ready(s, 1, SSHD_SLICE_MS) < 0) return session_fail(s, "socket error");
  }
  return 0;
}

/* Fill a buffer from the session's random generator.
 * @param s sshd_session* Session with a seeded generator.
 * @param out unsigned_char* Destination.
 * @param size size_t Byte count.
 * @return int result Zero on success, nonzero on generator failure.
 */
static int random_fill(sshd_session *s, unsigned char *out, size_t size)
{
  return mbedtls_ctr_drbg_random(&s->drbg, out, size);
}

/* Start building an outgoing packet.
 * @param s sshd_session* Session.
 * @param type int Message number.
 * @return void result No return value.
 */
static void out_begin(sshd_session *s, int type)
{
  s->out_len = 5;
  s->out_bad = 0;
  s->out[s->out_len++] = (unsigned char)type;
}

/* Append raw bytes to the outgoing payload.
 * @param s sshd_session* Session.
 * @param data const_void* Bytes to append.
 * @param size size_t Byte count.
 * @return void result Marks the packet bad instead of overflowing.
 */
static void out_raw(sshd_session *s, const void *data, size_t size)
{
  if (s->out_bad || s->out_len + size > SSHD_PACKET_MAX - 64) { s->out_bad = 1; return; }
  memcpy(s->out + s->out_len, data, size);
  s->out_len += size;
}

/* Append one byte to the outgoing payload.
 * @param s sshd_session* Session.
 * @param value unsigned Byte value.
 * @return void result No return value.
 */
static void out_u8(sshd_session *s, unsigned value)
{
  unsigned char byte = (unsigned char)value;
  out_raw(s, &byte, 1);
}

/* Append a uint32 to the outgoing payload.
 * @param s sshd_session* Session.
 * @param value uint32_t Value.
 * @return void result No return value.
 */
static void out_u32(sshd_session *s, uint32_t value)
{
  unsigned char bytes[4];
  be32_put(bytes, value);
  out_raw(s, bytes, 4);
}

/* Append a length-prefixed string to the outgoing payload.
 * @param s sshd_session* Session.
 * @param data const_void* String bytes.
 * @param size size_t String length.
 * @return void result No return value.
 */
static void out_string(sshd_session *s, const void *data, size_t size)
{
  out_u32(s, (uint32_t)size);
  out_raw(s, data, size);
}

/* Append a NUL-terminated text as an SSH string.
 * @param s sshd_session* Session.
 * @param text const_char* ASCII or UTF-8 text.
 * @return void result No return value.
 */
static void out_text(sshd_session *s, const char *text)
{
  out_string(s, text, strlen(text));
}

/* Pad, authenticate, encrypt and send the packet built in s->out.
 * @param s sshd_session* Session.
 * @return int result Zero on success, -1 on failure.
 * @effect Advances the send sequence number and the CTR counter.
 */
static int send_packet(sshd_session *s)
{
  sshd_direction *d = &s->tx;
  size_t block = d->active ? 16 : 8, length = s->out_len, pad, total;
  if (s->out_bad) return session_fail(s, "outgoing packet too large");
  pad = block - length % block;
  if (pad < 4) pad += block;
  if (random_fill(s, s->out + length, pad)) return session_fail(s, "random generator failed");
  total = length + pad;
  be32_put(s->out, (uint32_t)(total - 4));
  s->out[4] = (unsigned char)pad;
  if (d->active) {
    mac_compute(d, s->out, total, s->out + total);
    mbedtls_aes_crypt_ctr(&d->aes, total, &d->offset, d->counter, d->stream, s->out, s->out);
  }
  d->seq++;
  return net_send(s, s->out, total + (d->active ? 32 : 0));
}

/* Receive, decrypt and verify one packet.
 * @param s sshd_session* Session.
 * @return int result Message number of the payload, or -1 on failure.
 * @effect Sets s->payload, advances the receive sequence number and records activity.
 */
static int read_packet(sshd_session *s)
{
  sshd_direction *d = &s->rx;
  size_t block = d->active ? 16 : 8, mac = d->active ? 32 : 0;
  unsigned char *p = s->in, want[32];
  uint32_t length;
  unsigned pad;
  if (net_read(s, p, block)) return -1;
  if (d->active) mbedtls_aes_crypt_ctr(&d->aes, block, &d->offset, d->counter, d->stream, p, p);
  length = be32_get(p);
  if (length < 12 || length > SSHD_PACKET_MAX - 4 || (length + 4) % block) return session_fail(s, "invalid packet length");
  if (net_read(s, p + block, length + 4 - block + mac)) return -1;
  if (d->active) {
    mbedtls_aes_crypt_ctr(&d->aes, length + 4 - block, &d->offset, d->counter, d->stream, p + block, p + block);
    mac_compute(d, p, length + 4, want);
    if (!same_bytes(want, p + length + 4, 32)) return session_fail(s, "packet authentication failed");
  }
  d->seq++;
  pad = p[4];
  if (pad < 4 || pad + 1 >= length) return session_fail(s, "invalid padding");
  s->payload = p + 5;
  s->payload_len = length - pad - 1;
  s->last = GetTickCount();
  return s->payload[0];
}

/* Send DISCONNECT once and end the session.
 * @param s sshd_session* Session.
 * @param code uint32_t RFC 4253 reason code.
 * @param text const_char* Description sent to the client and kept as the end reason.
 * @return int result Always -1.
 * @effect Sends a final packet unless a previous send already failed.
 */
static int drop(sshd_session *s, uint32_t code, const char *text)
{
  session_fail(s, text);
  if (s->closing) return -1;
  s->closing = 1;
  out_begin(s, MSG_DISCONNECT);
  out_u32(s, code);
  out_text(s, text);
  out_text(s, "");
  send_packet(s);
  return -1;
}

/* Report a protocol violation in the status note, then disconnect.
 * @param s sshd_session* Session.
 * @param code uint32_t RFC 4253 reason code.
 * @param text const_char* Description without secrets.
 * @return int result Always -1.
 * @effect Updates the shared note and sends DISCONNECT.
 */
static int protocol_error(sshd_session *s, uint32_t code, const char *text)
{
  state_note(g_sshd.note, sizeof(g_sshd.note), s->peer, text);
  return drop(s, code, text);
}

/* Read the next message during key exchange or authentication, skipping transport chatter.
 * @param s sshd_session* Session.
 * @return int result Message number, or -1 on failure or DISCONNECT.
 */
static int read_message(sshd_session *s)
{
  for (;;) {
    int type = read_packet(s);
    if (type < 0) return -1;
    if (type == MSG_DISCONNECT) return session_fail(s, "client disconnected");
    if (type != MSG_IGNORE && type != MSG_DEBUG && type != MSG_UNIMPLEMENTED) return type;
    if (s->strict && !s->kex_done) return protocol_error(s, REASON_PROTOCOL_ERROR, "unexpected message during strict key exchange");
  }
}

/* Send this server's KEXINIT and keep its payload for the exchange hash.
 * @param s sshd_session* Session.
 * @return int result Zero on success, -1 on failure.
 */
static int send_kexinit(sshd_session *s)
{
  unsigned char cookie[16];
  out_begin(s, MSG_KEXINIT);
  if (random_fill(s, cookie, sizeof(cookie))) return session_fail(s, "random generator failed");
  out_raw(s, cookie, sizeof(cookie));
  /* The strict key exchange marker is valid only in the first KEXINIT. */
  out_text(s, s->kex_done ? KEX_OFFER : KEX_OFFER ",kex-strict-s-v00@openssh.com");
  out_text(s, "ecdsa-sha2-nistp256");
  for (int i = 0; i < 2; ++i) out_text(s, "aes128-ctr,aes192-ctr,aes256-ctr");
  for (int i = 0; i < 2; ++i) out_text(s, "hmac-sha2-256");
  for (int i = 0; i < 2; ++i) out_text(s, "none");
  for (int i = 0; i < 2; ++i) out_text(s, "");
  out_u8(s, 0);
  out_u32(s, 0);
  free(s->kexinit);
  s->kexinit_len = s->out_len - 5;
  s->kexinit = (unsigned char *)malloc(s->kexinit_len);
  if (!s->kexinit) return session_fail(s, "out of memory");
  memcpy(s->kexinit, s->out + 5, s->kexinit_len);
  s->kex_sent = 1;
  return send_packet(s);
}

/* Perform RFC 5656 P-256 or RFC 8731 X25519 agreement with a fresh ephemeral pair.
 * @param s sshd_session* Session providing the random generator.
 * @param peer const_unsigned_char* Client point with validated wire length and encoding prefix.
 * @param point_len size_t Negotiated public key length, 32 for X25519 or 65 for P-256.
 * @param mine unsigned_char* Receives this server's public key in the negotiated encoding.
 * @param shared unsigned_char* Receives the 32 bytes to convert into the SSH positive integer K.
 * @return int result Zero on success, -1 on an invalid point or an all-zero secret.
 * @effect Zeroizes the ephemeral private key.
 */
static int agree_key(sshd_session *s, const unsigned char *peer, size_t point_len, unsigned char *mine, unsigned char *shared)
{
  mbedtls_ecp_group group;
  mbedtls_ecp_point q, p;
  mbedtls_mpi d, z;
  size_t written = 0;
  unsigned char any = 0;
  int ret;
  mbedtls_ecp_group_init(&group);
  mbedtls_ecp_point_init(&q);
  mbedtls_ecp_point_init(&p);
  mbedtls_mpi_init(&d);
  mbedtls_mpi_init(&z);
  int p256 = point_len == 65;
  ret = mbedtls_ecp_group_load(&group, p256 ? MBEDTLS_ECP_DP_SECP256R1 : MBEDTLS_ECP_DP_CURVE25519);
  if (!ret) ret = mbedtls_ecp_point_read_binary(&group, &p, peer, point_len);
  if (!ret) ret = mbedtls_ecp_check_pubkey(&group, &p);
  if (!ret) ret = mbedtls_ecdh_gen_public(&group, &d, &q, mbedtls_ctr_drbg_random, &s->drbg);
  if (!ret) ret = mbedtls_ecp_point_write_binary(&group, &q, MBEDTLS_ECP_PF_UNCOMPRESSED, &written, mine, point_len);
  if (!ret) ret = mbedtls_ecdh_compute_shared(&group, &z, &p, &d, mbedtls_ctr_drbg_random, &s->drbg);
  /* RFC 8731 uses the X25519 byte string verbatim. RFC 5656 uses the integer x-coordinate. */
  if (!ret) ret = p256 ? mbedtls_mpi_write_binary(&z, shared, 32) : mbedtls_mpi_write_binary_le(&z, shared, 32);
  for (int i = 0; !ret && i < 32; ++i) any |= shared[i];
  mbedtls_mpi_free(&z);
  mbedtls_mpi_free(&d);
  mbedtls_ecp_point_free(&p);
  mbedtls_ecp_point_free(&q);
  mbedtls_ecp_group_free(&group);
  return ret || written != point_len || !any ? -1 : 0;
}

/* Sign an exchange hash with the host key and encode the ecdsa-sha2-nistp256 signature blob.
 * @param s sshd_session* Session providing the random generator.
 * @param hash const_unsigned_char* 32-byte exchange hash H.
 * @param out unsigned_char* Receives the signature blob, at least 112 bytes.
 * @param size size_t* Receives the blob length.
 * @return int result Zero on success, -1 on failure.
 * @effect Zeroizes the private scalar copy.
 */
static int host_sign(sshd_session *s, const unsigned char *hash, unsigned char *out, size_t *size)
{
  mbedtls_ecp_group group;
  mbedtls_mpi d, r, v;
  unsigned char digest[32], rb[32], vb[32], inner[80];
  size_t n = 0;
  int ret;
  mbedtls_ecp_group_init(&group);
  mbedtls_mpi_init(&d);
  mbedtls_mpi_init(&r);
  mbedtls_mpi_init(&v);
  ret = mbedtls_sha256(hash, 32, digest, 0);
  if (!ret) ret = mbedtls_ecp_group_load(&group, MBEDTLS_ECP_DP_SECP256R1);
  if (!ret) ret = mbedtls_mpi_read_binary(&d, g_sshd.host_d, 32);
  if (!ret) ret = mbedtls_ecdsa_sign(&group, &r, &v, &d, digest, 32, mbedtls_ctr_drbg_random, &s->drbg);
  if (!ret) ret = mbedtls_mpi_write_binary(&r, rb, 32);
  if (!ret) ret = mbedtls_mpi_write_binary(&v, vb, 32);
  if (!ret) {
    n = mpint_encode(rb, 32, inner);
    n += mpint_encode(vb, 32, inner + n);
    be32_put(out, 19);
    memcpy(out + 4, "ecdsa-sha2-nistp256", 19);
    be32_put(out + 23, (uint32_t)n);
    memcpy(out + 27, inner, n);
    *size = 27 + n;
  }
  mbedtls_mpi_free(&v);
  mbedtls_mpi_free(&r);
  mbedtls_mpi_free(&d);
  mbedtls_ecp_group_free(&group);
  return ret ? -1 : 0;
}

/* Compute the exchange hash over both versions, both KEXINITs, the host key, both public keys and K.
 * @param s sshd_session* Session with both version strings and this server's KEXINIT.
 * @param client const_unsigned_char* Client KEXINIT payload.
 * @param client_len size_t Client KEXINIT length.
 * @param qc const_unsigned_char* Client public key in wire form.
 * @param qs const_unsigned_char* Server public key in wire form.
 * @param point_len size_t Length of each encoded public key.
 * @param k const_unsigned_char* Shared secret already encoded as an mpint.
 * @param k_len size_t Encoded secret length.
 * @param out unsigned_char* Receives the 32-byte hash.
 * @return void result No return value.
 */
static void exchange_hash(sshd_session *s, const unsigned char *client, size_t client_len, const unsigned char *qc,
                          const unsigned char *qs, size_t point_len, const unsigned char *k, size_t k_len, unsigned char *out)
{
  mbedtls_sha256_context hash;
  mbedtls_sha256_init(&hash);
  mbedtls_sha256_starts(&hash, 0);
  hash_string(&hash, s->version, strlen(s->version));
  hash_string(&hash, SSHD_VERSION, sizeof(SSHD_VERSION) - 1);
  hash_string(&hash, client, client_len);
  hash_string(&hash, s->kexinit, s->kexinit_len);
  hash_string(&hash, g_sshd.host_blob, SSHD_BLOB);
  hash_string(&hash, qc, point_len);
  hash_string(&hash, qs, point_len);
  mbedtls_sha256_update(&hash, k, k_len);
  mbedtls_sha256_finish(&hash, out);
  mbedtls_sha256_free(&hash);
}

/* Derive one key as HASH(K || H || letter || session_id), RFC 4253 section 7.2. SHA-256 covers every size used here.
 * @param s const_sshd_session* Session holding the session identifier.
 * @param k const_unsigned_char* Shared secret encoded as an mpint.
 * @param k_len size_t Encoded secret length.
 * @param hash const_unsigned_char* Exchange hash H of this exchange.
 * @param letter char One of 'A' to 'F'.
 * @param out unsigned_char* Receives 32 bytes.
 * @return void result No return value.
 */
static void derive(const sshd_session *s, const unsigned char *k, size_t k_len, const unsigned char *hash, char letter,
                   unsigned char *out)
{
  mbedtls_sha256_context context;
  mbedtls_sha256_init(&context);
  mbedtls_sha256_starts(&context, 0);
  mbedtls_sha256_update(&context, k, k_len);
  mbedtls_sha256_update(&context, hash, 32);
  mbedtls_sha256_update(&context, (const unsigned char *)&letter, 1);
  mbedtls_sha256_update(&context, s->session_id, 32);
  mbedtls_sha256_finish(&context, out);
  mbedtls_sha256_free(&context);
}

/* Complete one key exchange started by the client's KEXINIT in s->payload, including rekeying.
 * @param s sshd_session* Session whose current payload is the client's KEXINIT.
 * @return int result Zero once both directions use the new keys, -1 on failure.
 * @effect Sends KEXINIT when needed, KEX_ECDH_REPLY and NEWKEYS, and zeroizes the shared secret and keys.
 */
static int kex_run(sshd_session *s)
{
  sshd_reader r;
  const unsigned char *lists[10], *peer;
  size_t sizes[10], peer_len, client_len = s->payload_len, k_len, sig_len = 0;
  unsigned char *client = NULL, shared[32], k[40], hash[32], qs[65], sig[128], keys[6][32];
  int initial = !s->kex_done, result = -1, skip = 0, kex, host, enc_in, enc_out, mac_in, mac_out, comp_in, comp_out;
  int type;
  if (client_len < 17) return protocol_error(s, REASON_PROTOCOL_ERROR, "short KEXINIT");
  if (s->authenticated) s->deadline = GetTickCount() + SSHD_PACKET_MS;
  client = (unsigned char *)malloc(client_len);
  if (!client) return session_fail(s, "out of memory");
  memcpy(client, s->payload, client_len);
  reader_init(&r, client + 17, client_len - 17);
  for (int i = 0; i < 10; ++i) lists[i] = read_string(&r, &sizes[i]);
  skip = (int)read_u8(&r);
  read_u32(&r);
  if (r.bad) { protocol_error(s, REASON_PROTOCOL_ERROR, "malformed KEXINIT"); goto done; }
  kex = pick(lists[0], sizes[0], kex_names, (int)(sizeof(kex_names) / sizeof(kex_names[0])));
  host = pick(lists[1], sizes[1], key_names, 1);
  enc_in = pick(lists[2], sizes[2], cipher_names, 3);
  enc_out = pick(lists[3], sizes[3], cipher_names, 3);
  mac_in = pick(lists[4], sizes[4], mac_names, 1);
  mac_out = pick(lists[5], sizes[5], mac_names, 1);
  comp_in = pick(lists[6], sizes[6], none_names, 1);
  comp_out = pick(lists[7], sizes[7], none_names, 1);
  if (kex < 0 || host < 0 || enc_in < 0 || enc_out < 0 || mac_in < 0 || mac_out < 0 || comp_in < 0 || comp_out < 0) {
    protocol_error(s, REASON_KEY_EXCHANGE_FAILED, "no matching algorithm");
    goto done;
  }
  if (initial && pick(lists[0], sizes[0], strict_names, 1) >= 0) {
    s->strict = 1;
    if (s->rx.seq != 1) { protocol_error(s, REASON_PROTOCOL_ERROR, "KEXINIT was not the first packet"); goto done; }
  }
  /* A wrong guess in first_kex_packet_follows means the next packet must be ignored. */
  skip = skip && (!first_is(lists[0], sizes[0], kex_names[kex]) || !first_is(lists[1], sizes[1], key_names[host]));
  if (!s->kex_sent && send_kexinit(s)) goto done;
  for (;;) {
    type = read_message(s);
    if (type < 0) goto done;
    if (skip) { skip = 0; continue; }
    if (type == MSG_KEX_ECDH_INIT) break;
    protocol_error(s, REASON_PROTOCOL_ERROR, "unexpected message during key exchange");
    goto done;
  }
  reader_init(&r, s->payload + 1, s->payload_len - 1);
  peer = read_string(&r, &peer_len);
  int p256 = !strcmp(kex_names[kex], KEX_P256);
  if (r.bad || r.left || peer_len != (p256 ? 65u : 32u) || (p256 && peer[0] != 4)) {
    protocol_error(s, REASON_KEY_EXCHANGE_FAILED, "invalid client key");
    goto done;
  }
  if (agree_key(s, peer, peer_len, qs, shared)) {
    protocol_error(s, REASON_KEY_EXCHANGE_FAILED, "key agreement failed");
    goto done;
  }
  k_len = mpint_encode(shared, 32, k);
  exchange_hash(s, client, client_len, peer, qs, peer_len, k, k_len, hash);
  if (initial) memcpy(s->session_id, hash, 32);
  if (host_sign(s, hash, sig, &sig_len)) { protocol_error(s, REASON_KEY_EXCHANGE_FAILED, "host key signature failed"); goto done; }
  out_begin(s, MSG_KEX_ECDH_REPLY);
  out_string(s, g_sshd.host_blob, SSHD_BLOB);
  out_string(s, qs, peer_len);
  out_string(s, sig, sig_len);
  if (send_packet(s)) goto done;
  out_begin(s, MSG_NEWKEYS);
  if (send_packet(s)) goto done;
  for (int i = 0; i < 6; ++i) derive(s, k, k_len, hash, (char)('A' + i), keys[i]);
  if (direction_keys(&s->tx, keys[1], keys[3], cipher_bits[enc_out], keys[5])) { session_fail(s, "cipher setup failed"); goto done; }
  if (s->strict) s->tx.seq = 0;
  type = read_message(s);
  if (type < 0) goto done;
  if (type != MSG_NEWKEYS) { protocol_error(s, REASON_PROTOCOL_ERROR, "expected NEWKEYS"); goto done; }
  if (direction_keys(&s->rx, keys[0], keys[2], cipher_bits[enc_in], keys[4])) { session_fail(s, "cipher setup failed"); goto done; }
  if (s->strict) s->rx.seq = 0;
  s->kex_done = 1;
  s->kex_sent = 0;
  result = 0;
done:
  mbedtls_platform_zeroize(shared, sizeof(shared));
  mbedtls_platform_zeroize(k, sizeof(k));
  mbedtls_platform_zeroize(keys, sizeof(keys));
  free(client);
  return result;
}

/* Exchange identification strings and run the first key exchange.
 * @param s sshd_session* Fresh session.
 * @return int result Zero once the transport is encrypted, -1 on failure.
 * @effect Reports an incoming SSH client only after its identification, excluding banner-only probes.
 */
static int handshake(sshd_session *s)
{
  static const char banner[] = SSHD_VERSION "\r\n";
  size_t n = 0;
  int type;
  if (net_send(s, (const unsigned char *)banner, sizeof(banner) - 1)) return -1;
  for (;;) {
    unsigned char c;
    if (net_read(s, &c, 1)) return -1;
    if (c == '\n') break;
    if (!c || n >= sizeof(s->version) - 1) return session_fail(s, "invalid client identification");
    s->version[n++] = (char)c;
  }
  if (n && s->version[n - 1] == '\r') n--;
  s->version[n] = 0;
  if (strncmp(s->version, "SSH-2.0-", 8) && strncmp(s->version, "SSH-1.99-", 9)) return session_fail(s, "unsupported protocol version");
  yaca_event_push("sshd", 0, "connect", g_sshd.sessions, s->peer, strlen(s->peer));
  if (send_kexinit(s)) return -1;
  type = read_message(s);
  if (type < 0) return -1;
  if (type != MSG_KEXINIT) return protocol_error(s, REASON_PROTOCOL_ERROR, "expected KEXINIT");
  return kex_run(s);
}

/* Sleep in short slices so a stop request is not delayed.
 * @param ms int Total delay in milliseconds.
 * @return void result No return value.
 */
static void pause_ms(int ms)
{
  while (ms > 0 && !g_sshd.stop) {
    Sleep(ms < 100 ? (DWORD)ms : 100);
    ms -= 100;
  }
}

/* Accept the ssh-userauth service and check passwords until one matches or the attempts run out.
 * @param s sshd_session* Session with an encrypted transport.
 * @return int result Zero after USERAUTH_SUCCESS, -1 on failure or disconnect.
 * @effect Pushes "reject" events, waits one second after each wrong password and zeroizes received passwords.
 */
static int authenticate(sshd_session *s)
{
  sshd_reader r;
  const unsigned char *name, *user, *service, *method, *password;
  size_t size, user_len, service_len, method_len, password_len;
  unsigned char digest[32];
  int type;
  for (;;) {
    type = read_message(s);
    if (type < 0) return -1;
    if (type != MSG_KEXINIT) break;
    if (kex_run(s)) return -1;
  }
  reader_init(&r, s->payload + 1, s->payload_len - 1);
  name = read_string(&r, &size);
  if (type != MSG_SERVICE_REQUEST || r.bad || !same_name(name, size, "ssh-userauth"))
    return protocol_error(s, REASON_SERVICE_NOT_AVAILABLE, "expected the ssh-userauth service");
  out_begin(s, MSG_SERVICE_ACCEPT);
  out_text(s, "ssh-userauth");
  if (send_packet(s)) return -1;
  for (;;) {
    int ok = 0;
    type = read_message(s);
    if (type < 0) return -1;
    if (type == MSG_KEXINIT) {
      if (kex_run(s)) return -1;
      continue;
    }
    if (type != MSG_USERAUTH_REQUEST) return protocol_error(s, REASON_PROTOCOL_ERROR, "expected an authentication request");
    if (++s->requests > SSHD_REQUESTS) return drop(s, REASON_NO_MORE_AUTH_METHODS, "too many authentication requests");
    reader_init(&r, s->payload + 1, s->payload_len - 1);
    user = read_string(&r, &user_len);
    service = read_string(&r, &service_len);
    method = read_string(&r, &method_len);
    if (r.bad) return protocol_error(s, REASON_PROTOCOL_ERROR, "malformed authentication request");
    if (!same_name(service, service_len, "ssh-connection")) return protocol_error(s, REASON_SERVICE_NOT_AVAILABLE, "unknown service");
    if (same_name(method, method_len, "password")) {
      unsigned change = read_u8(&r);
      password = read_string(&r, &password_len);
      if (!r.bad) {
        credential_digest(user, user_len, password, password_len, digest);
        ok = !change && same_bytes(digest, g_sshd.secret, 32);
        mbedtls_platform_zeroize((void *)password, password_len);
        mbedtls_platform_zeroize(digest, sizeof(digest));
      }
      if (ok) {
        out_begin(s, MSG_USERAUTH_SUCCESS);
        return send_packet(s);
      }
      s->failures++;
      yaca_event_push("sshd", 0, "reject", s->failures, s->peer, strlen(s->peer));
      pause_ms(1000);
      if (s->failures >= SSHD_TRIES) {
        state_note(g_sshd.note, sizeof(g_sshd.note), s->peer, "too many failed passwords");
        return drop(s, REASON_NO_MORE_AUTH_METHODS, "too many failed passwords");
      }
    }
    out_begin(s, MSG_USERAUTH_FAILURE);
    out_text(s, "password");
    out_u8(s, 0);
    if (send_packet(s)) return -1;
  }
}

/* Send child output or echo to the client on the session channel.
 * @param s sshd_session* Session with an open channel.
 * @param data const_void* Bytes within the client's window and packet limit.
 * @param size size_t Byte count.
 * @return int result Zero on success, -1 on failure.
 * @effect Consumes client window and records activity.
 */
static int channel_send(sshd_session *s, const void *data, size_t size)
{
  sshd_channel *ch = &s->channel;
  out_begin(s, MSG_CHANNEL_DATA);
  out_u32(s, ch->peer);
  out_string(s, data, size);
  ch->window -= (uint32_t)size;
  s->last = GetTickCount();
  return send_packet(s);
}

/* Send a channel message that carries only the client's channel number.
 * @param s sshd_session* Session with an open channel.
 * @param type int Message number such as CHANNEL_EOF, CHANNEL_CLOSE, CHANNEL_SUCCESS or CHANNEL_FAILURE.
 * @return int result Zero on success, -1 on failure.
 */
static int channel_simple(sshd_session *s, int type)
{
  out_begin(s, type);
  out_u32(s, s->channel.peer);
  return send_packet(s);
}

/* Send pending pty echo as far as the client's window allows; the rest is dropped.
 * @param s sshd_session* Session in pty mode.
 * @return int result Zero on success, -1 on failure.
 */
static int echo_flush(sshd_session *s)
{
  sshd_channel *ch = &s->channel;
  size_t n = s->echo_len;
  s->echo_len = 0;
  if (n > ch->window) n = ch->window;
  if (n > ch->max_packet) n = ch->max_packet;
  return n ? channel_send(s, s->echo, n) : 0;
}

/* Queue echo bytes for the client.
 * @param s sshd_session* Session in pty mode.
 * @param text const_char* Bytes to echo.
 * @param size size_t Byte count, at most SSHD_ECHO.
 * @return int result Zero on success, -1 when flushing failed.
 */
static int echo_add(sshd_session *s, const char *text, size_t size)
{
  if (s->echo_len + size > SSHD_ECHO && echo_flush(s)) return -1;
  memcpy(s->echo + s->echo_len, text, size);
  s->echo_len += size;
  return 0;
}

/* Append bytes for the child's standard input.
 * @param ch sshd_channel* Channel with an input buffer.
 * @param data const_void* Bytes to queue.
 * @param size size_t Byte count.
 * @return void result Drops bytes that do not fit; the window rules keep this from happening.
 */
static void input_add(sshd_channel *ch, const void *data, size_t size)
{
  if (ch->input_len + size > SSHD_INPUT) return;
  memcpy(ch->input + ch->input_len, data, size);
  ch->input_len += size;
}

/* Move the edited pty line to the child's input in the console code page.
 * @param s sshd_session* Session in pty mode.
 * @param newline int Nonzero to end the line with CR LF.
 * @return void result No return value.
 * @effect Clears the line editor.
 */
static void line_submit(sshd_session *s, int newline)
{
  sshd_channel *ch = &s->channel;
  UINT cp = GetOEMCP();
  if (ch->line_len && cp == CP_UTF8) input_add(ch, ch->line, ch->line_len);
  else if (ch->line_len) {
    int wide = MultiByteToWideChar(CP_UTF8, 0, ch->line, (int)ch->line_len, s->wide, SSHD_PIPE);
    int bytes = wide > 0 ? WideCharToMultiByte(cp, 0, s->wide, wide, s->text, (int)sizeof(s->text), NULL, NULL) : 0;
    if (bytes > 0) input_add(ch, s->text, (size_t)bytes);
  }
  if (newline) input_add(ch, "\r\n", 2);
  ch->line_len = 0;
}

/* Tell whether a code point occupies two terminal columns.
 * @param cp uint32_t Unicode code point.
 * @return int result Nonzero for East Asian wide and full-width characters.
 */
static int wide_char(uint32_t cp)
{
  return (cp >= 0x1100 && cp <= 0x115F) || (cp >= 0x2E80 && cp <= 0xA4CF) || (cp >= 0xAC00 && cp <= 0xD7A3) ||
         (cp >= 0xF900 && cp <= 0xFAFF) || (cp >= 0xFE30 && cp <= 0xFE4F) || (cp >= 0xFF00 && cp <= 0xFF60) ||
         (cp >= 0xFFE0 && cp <= 0xFFE6) || cp >= 0x20000;
}

/* Remove the last UTF-8 character from the pty line.
 * @param ch sshd_channel* Channel in pty mode.
 * @return int result Columns the character occupied: zero for an empty line, otherwise one or two.
 */
static int line_backspace(sshd_channel *ch)
{
  size_t start = ch->line_len;
  uint32_t cp;
  if (!start) return 0;
  do --start; while (start && ((unsigned char)ch->line[start] & 0xC0) == 0x80);
  cp = (unsigned char)ch->line[start];
  if (cp >= 0xF0) cp &= 0x07;
  else if (cp >= 0xE0) cp &= 0x0F;
  else if (cp >= 0xC0) cp &= 0x1F;
  for (size_t i = start + 1; i < ch->line_len; ++i) cp = (cp << 6) | ((unsigned char)ch->line[i] & 0x3F);
  ch->line_len = start;
  return wide_char(cp) ? 2 : 1;
}

/* Stop programs started from the shell, leaving the shell and its console host running.
 * @param ch sshd_channel* Channel whose job holds the process tree.
 * @return int result Number of processes terminated; zero without a job.
 * @effect Terminates job members other than the direct child and conhost.exe.
 */
static int interrupt_children(sshd_channel *ch)
{
  ULONG_PTR buffer[130];
  JOBOBJECT_BASIC_PROCESS_ID_LIST *list = (JOBOBJECT_BASIC_PROCESS_ID_LIST *)buffer;
  PROCESSENTRY32W entry;
  HANDLE snapshot;
  BOOL more;
  int killed = 0;
  if (!ch->job) return 0;
  memset(buffer, 0, sizeof(buffer));
  if (!QueryInformationJobObject(ch->job, JobObjectBasicProcessIdList, list, sizeof(buffer), NULL)
      && GetLastError() != ERROR_MORE_DATA) return 0;
  snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return 0;
  entry.dwSize = sizeof(entry);
  for (more = Process32FirstW(snapshot, &entry); more; more = Process32NextW(snapshot, &entry)) {
    if (entry.th32ProcessID == ch->pid || !lstrcmpiW(entry.szExeFile, L"conhost.exe")) continue;
    for (DWORD i = 0; i < list->NumberOfProcessIdsInList && i < 120; ++i) {
      if ((DWORD)list->ProcessIdList[i] != entry.th32ProcessID) continue;
      HANDLE process = OpenProcess(PROCESS_TERMINATE, FALSE, entry.th32ProcessID);
      if (process) {
        if (TerminateProcess(process, 0xC000013AUL)) killed++;
        CloseHandle(process);
      }
    }
  }
  CloseHandle(snapshot);
  return killed;
}

/* Minimal line discipline for a pty session over pipes: echo, editing, Enter, Ctrl+C and Ctrl+D.
 * @param s sshd_session* Session in pty mode.
 * @param data const_unsigned_char* Bytes typed by the client.
 * @param size size_t Byte count.
 * @return int result Zero on success, -1 when sending echo failed.
 * @effect Queues complete lines for the child, sends echo and may stop running programs on Ctrl+C.
 */
static int line_input(sshd_session *s, const unsigned char *data, size_t size)
{
  sshd_channel *ch = &s->channel;
  for (size_t i = 0; i < size; ++i) {
    unsigned char c = data[i];
    int failed = 0, columns;
    if (ch->escape == 1) { ch->escape = c == '[' || c == 'O' ? 2 : 0; continue; }
    if (ch->escape == 2) { if (c >= 0x40 && c <= 0x7e) ch->escape = 0; continue; }
    if (c == '\n' && ch->cr) { ch->cr = 0; continue; }
    ch->cr = c == '\r';
    switch (c) {
    case 0x1b:
      ch->escape = 1;
      break;
    case '\r':
    case '\n':
      line_submit(s, 1);
      failed = echo_add(s, "\r\n", 2);
      break;
    case 0x08:
    case 0x7f:
      columns = line_backspace(ch);
      failed = columns == 2 ? echo_add(s, "\b\b  \b\b", 6) : columns ? echo_add(s, "\b \b", 3) : 0;
      break;
    case 0x15:
      while (!failed && (columns = line_backspace(ch)) != 0)
        failed = columns == 2 ? echo_add(s, "\b\b  \b\b", 6) : echo_add(s, "\b \b", 3);
      break;
    case 0x03:
      ch->line_len = 0;
      if (interrupt_children(ch)) failed = echo_add(s, "^C", 2);
      else {
        /* Nothing to stop: an empty line makes the shell print a fresh prompt. */
        line_submit(s, 1);
        failed = echo_add(s, "^C\r\n", 4);
      }
      break;
    case 0x04:
      if (!ch->line_len) ch->eof_in = 1;
      break;
    default:
      if (c < 0x20 && c != '\t') break;
      if (ch->line_len < SSHD_LINE) {
        ch->line[ch->line_len++] = (char)c;
        failed = echo_add(s, (const char *)&c, 1);
      }
      break;
    }
    if (failed) return -1;
  }
  return echo_flush(s);
}

/* Convert child output from the OEM code page to UTF-8, keeping an incomplete double-byte character.
 * @param s sshd_session* Session whose pipe buffer holds size bytes.
 * @param size size_t Bytes in s->pipe.
 * @return size_t result UTF-8 bytes written to s->text.
 * @effect Updates the channel's carried lead byte.
 */
static size_t oem_to_utf8(sshd_session *s, size_t size)
{
  sshd_channel *ch = &s->channel;
  UINT cp = GetOEMCP();
  size_t cut = 0;
  int wide, bytes;
  while (cut < size) {
    if (IsDBCSLeadByteEx(cp, s->pipe[cut])) {
      if (cut + 1 >= size) break;
      cut += 2;
    } else cut++;
  }
  if (cut < size) {
    ch->carry = s->pipe[cut];
    ch->carry_set = 1;
  }
  if (!cut) return 0;
  wide = MultiByteToWideChar(cp, 0, (const char *)s->pipe, (int)cut, s->wide, SSHD_PIPE + 4);
  bytes = wide > 0 ? WideCharToMultiByte(CP_UTF8, 0, s->wide, wide, s->text, (int)sizeof(s->text), NULL, NULL) : 0;
  return bytes > 0 ? (size_t)bytes : 0;
}

/* Start cmd.exe for a shell request or "cmd.exe /s /c" for an exec request, connected through pipes.
 * @param s sshd_session* Session with an open channel.
 * @param command const_unsigned_char* UTF-8 command for exec, or NULL for an interactive shell.
 * @param size size_t Command length.
 * @return int result Zero once the child runs, -1 on failure.
 * @effect Creates two pipes, a hidden process in the user's profile directory and a job object.
 * @ownership The channel owns the process, job and pipe handles afterwards.
 */
static int start_child(sshd_session *s, const unsigned char *command, size_t size)
{
  sshd_channel *ch = &s->channel;
  WCHAR shell[MAX_PATH + 16], home[MAX_PATH + 1], *line, *wide = NULL;
  SECURITY_ATTRIBUTES inherit;
  STARTUPINFOW startup;
  PROCESS_INFORMATION info;
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits;
  HANDLE in_read = NULL, in_write = NULL, out_read = NULL, out_write = NULL, job;
  DWORD mode = PIPE_READMODE_BYTE | PIPE_NOWAIT, n, attributes;
  size_t length;
  int ok;
  n = GetEnvironmentVariableW(L"ComSpec", shell, MAX_PATH + 1);
  if (!n || n > MAX_PATH) {
    n = GetSystemDirectoryW(shell, MAX_PATH);
    if (!n || n >= MAX_PATH) return -1;
    wcscat(shell, L"\\cmd.exe");
  }
  if (command) {
    if (size > SSHD_COMMAND || memchr(command, 0, size)) return -1;
    wide = yaca_wide((const char *)command, size);
    if (!wide) return -1;
  }
  length = wcslen(shell) + (wide ? wcslen(wide) : 0) + 16;
  line = (WCHAR *)malloc(length * sizeof(WCHAR));
  if (!line) { free(wide); return -1; }
  wcscpy(line, L"\"");
  wcscat(line, shell);
  wcscat(line, wide ? L"\" /s /c \"" : L"\" /q");
  if (wide) {
    wcscat(line, wide);
    wcscat(line, L"\"");
  }
  free(wide);
  inherit.nLength = sizeof(inherit);
  inherit.lpSecurityDescriptor = NULL;
  inherit.bInheritHandle = TRUE;
  ok = CreatePipe(&in_read, &in_write, &inherit, 16384) && SetHandleInformation(in_write, HANDLE_FLAG_INHERIT, 0);
  ok = ok && CreatePipe(&out_read, &out_write, &inherit, 16384) && SetHandleInformation(out_read, HANDLE_FLAG_INHERIT, 0);
  /* Writes must never block the session thread when the child stops reading. */
  if (ok) SetNamedPipeHandleState(in_write, &mode, NULL, NULL);
  memset(&startup, 0, sizeof(startup));
  startup.cb = sizeof(startup);
  startup.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
  startup.wShowWindow = SW_HIDE;
  startup.hStdInput = in_read;
  startup.hStdOutput = out_write;
  startup.hStdError = out_write;
  n = GetEnvironmentVariableW(L"USERPROFILE", home, MAX_PATH + 1);
  attributes = n && n <= MAX_PATH ? GetFileAttributesW(home) : INVALID_FILE_ATTRIBUTES;
  memset(&info, 0, sizeof(info));
  ok = ok && CreateProcessW(NULL, line, NULL, NULL, TRUE, CREATE_NO_WINDOW | CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT,
                            NULL, attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY) ? home : NULL,
                            &startup, &info);
  free(line);
  if (in_read) CloseHandle(in_read);
  if (out_write) CloseHandle(out_write);
  if (!ok) {
    if (in_write) CloseHandle(in_write);
    if (out_read) CloseHandle(out_read);
    return -1;
  }
  job = CreateJobObjectW(NULL, NULL);
  if (job) {
    memset(&limits, 0, sizeof(limits));
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof(limits));
    /* Windows XP and 7 refuse a second job when yaca already runs inside one. */
    if (!AssignProcessToJobObject(job, info.hProcess)) {
      CloseHandle(job);
      job = NULL;
    }
  }
  ResumeThread(info.hThread);
  CloseHandle(info.hThread);
  ch->process = info.hProcess;
  ch->pid = info.dwProcessId;
  ch->job = job;
  ch->in_write = in_write;
  ch->out_read = out_read;
  ch->started = 1;
  return 0;
}

/* Terminate the child tree and release every handle of the channel.
 * @param s sshd_session* Session.
 * @return void result No return value.
 * @effect Ends the shell and programs it started, then resets the channel while keeping its input buffer.
 */
static void channel_release(sshd_session *s)
{
  sshd_channel *ch = &s->channel;
  unsigned char *input = ch->input;
  if (ch->process) {
    if (!ch->exited && (!ch->job || !TerminateJobObject(ch->job, 1))) TerminateProcess(ch->process, 1);
    CloseHandle(ch->process);
  }
  if (ch->job) CloseHandle(ch->job);
  if (ch->in_write) CloseHandle(ch->in_write);
  if (ch->out_read) CloseHandle(ch->out_read);
  mbedtls_platform_zeroize(ch, sizeof(*ch));
  ch->input = input;
}

/* Send exit-status, EOF and CLOSE after the child ended and its output was drained.
 * @param s sshd_session* Session with an open channel.
 * @return int result Zero on success, -1 on failure.
 */
static int channel_finish(sshd_session *s)
{
  sshd_channel *ch = &s->channel;
  out_begin(s, MSG_CHANNEL_REQUEST);
  out_u32(s, ch->peer);
  out_text(s, "exit-status");
  out_u8(s, 0);
  out_u32(s, ch->code);
  if (send_packet(s) || channel_simple(s, MSG_CHANNEL_EOF) || channel_simple(s, MSG_CHANNEL_CLOSE)) return -1;
  ch->closing = 1;
  return 0;
}

/* Move data between the child and the client without blocking, then finish the channel when the child ends.
 * @param s sshd_session* Session.
 * @param busy int* Set to one when bytes moved, so the caller polls again at once.
 * @return int result Zero on success, -1 when sending failed.
 * @effect Writes child input, returns window credit, relays child output and reports the exit status.
 */
static int pump(sshd_session *s, int *busy)
{
  sshd_channel *ch = &s->channel;
  DWORD avail = 0, got = 0, wrote = 0;
  if (!ch->open || ch->closing) return 0;
  if (ch->in_write && ch->input_len) {
    DWORD chunk = ch->input_len > 4096 ? 4096 : (DWORD)ch->input_len;
    if (!WriteFile(ch->in_write, ch->input, chunk, &wrote, NULL)) {
      CloseHandle(ch->in_write);
      ch->in_write = NULL;
    } else if (wrote) {
      memmove(ch->input, ch->input + wrote, ch->input_len - wrote);
      ch->input_len -= wrote;
      *busy = 1;
    }
  }
  if (ch->in_write && !ch->input_len && ch->eof_in) {
    CloseHandle(ch->in_write);
    ch->in_write = NULL;
  }
  if (ch->started && !ch->in_write) ch->input_len = 0;
  /* Credit the window only after the child consumed what it already received. */
  if (ch->local <= SSHD_WINDOW / 2 && !ch->input_len) {
    out_begin(s, MSG_CHANNEL_WINDOW_ADJUST);
    out_u32(s, ch->peer);
    out_u32(s, SSHD_WINDOW - ch->local);
    if (send_packet(s)) return -1;
    ch->local = SSHD_WINDOW;
  }
  if (ch->out_read) {
    int text = ch->pty && GetOEMCP() != CP_UTF8;
    size_t room = ch->window < ch->max_packet ? ch->window : ch->max_packet, want;
    if (room > SSHD_WINDOW) room = SSHD_WINDOW;
    /* One OEM byte can become three UTF-8 bytes, and a carried lead byte adds one more. */
    want = text ? (room > 6 ? (room - 3) / 3 : 0) : room;
    if (want > SSHD_PIPE - 1) want = SSHD_PIPE - 1;
    if (!PeekNamedPipe(ch->out_read, NULL, 0, NULL, &avail, NULL)) {
      CloseHandle(ch->out_read);
      ch->out_read = NULL;
      avail = 0;
    }
    if (avail && want) {
      size_t at = ch->carry_set ? 1 : 0, n;
      const void *data = s->pipe;
      if (want > avail) want = avail;
      if (at) s->pipe[0] = ch->carry;
      if (ReadFile(ch->out_read, s->pipe + at, (DWORD)want, &got, NULL) && got) {
        n = at + got;
        ch->carry_set = 0;
        if (text) {
          n = oem_to_utf8(s, n);
          data = s->text;
        }
        if (n && channel_send(s, data, n)) return -1;
        *busy = 1;
      }
    }
  }
  if (ch->process && !ch->exited && WaitForSingleObject(ch->process, 0) == WAIT_OBJECT_0) {
    ch->exited = 1;
    GetExitCodeProcess(ch->process, &ch->code);
  }
  if (ch->exited) {
    avail = 0;
    if (ch->out_read && !PeekNamedPipe(ch->out_read, NULL, 0, NULL, &avail, NULL)) avail = 0;
    if (!avail) return channel_finish(s);
  }
  return 0;
}

/* Find the open channel addressed by a channel message.
 * @param s sshd_session* Session.
 * @param r sshd_reader* Reader positioned at the recipient channel field.
 * @return sshd_channel* result The channel, or NULL for an unknown or closed channel.
 */
static sshd_channel *channel_find(sshd_session *s, sshd_reader *r)
{
  uint32_t id = read_u32(r);
  sshd_channel *ch = &s->channel;
  return !r->bad && ch->open && id == (uint32_t)ch->id ? ch : NULL;
}

/* Handle CHANNEL_OPEN: accept one "session" channel per connection.
 * @param s sshd_session* Logged-in session.
 * @return int result Zero on success, -1 on failure.
 */
static int channel_open(sshd_session *s)
{
  sshd_channel *ch = &s->channel;
  sshd_reader r;
  const unsigned char *type;
  size_t type_len;
  uint32_t sender, window, max_packet;
  const char *problem = NULL;
  uint32_t reason = 0;
  reader_init(&r, s->payload + 1, s->payload_len - 1);
  type = read_string(&r, &type_len);
  sender = read_u32(&r);
  window = read_u32(&r);
  max_packet = read_u32(&r);
  if (r.bad) return protocol_error(s, REASON_PROTOCOL_ERROR, "malformed channel request");
  if (!same_name(type, type_len, "session")) { reason = 3; problem = "unsupported channel type"; }
  else if (ch->open) { reason = 4; problem = "one session per connection"; }
  else if (!ch->input && !(ch->input = (unsigned char *)malloc(SSHD_INPUT))) { reason = 4; problem = "out of memory"; }
  if (problem) {
    out_begin(s, MSG_CHANNEL_OPEN_FAILURE);
    out_u32(s, sender);
    out_u32(s, reason);
    out_text(s, problem);
    out_text(s, "");
    return send_packet(s);
  }
  channel_release(s);
  ch->open = 1;
  ch->id = ++s->channels;
  ch->peer = sender;
  ch->window = window;
  ch->max_packet = max_packet ? max_packet : 1;
  ch->local = SSHD_WINDOW;
  out_begin(s, MSG_CHANNEL_OPEN_CONFIRMATION);
  out_u32(s, sender);
  out_u32(s, (uint32_t)ch->id);
  out_u32(s, SSHD_WINDOW);
  out_u32(s, SSHD_WINDOW);
  return send_packet(s);
}

/* Handle CHANNEL_REQUEST: pty-req, env and window-change are accepted; shell and exec start the child.
 * @param s sshd_session* Logged-in session.
 * @return int result Zero on success, -1 on failure.
 * @effect May start a child process.
 */
static int channel_request(sshd_session *s)
{
  sshd_reader r;
  sshd_channel *ch;
  const unsigned char *type, *command;
  size_t type_len, command_len;
  unsigned reply;
  int ok = 0;
  reader_init(&r, s->payload + 1, s->payload_len - 1);
  ch = channel_find(s, &r);
  type = read_string(&r, &type_len);
  reply = read_u8(&r);
  if (r.bad) return protocol_error(s, REASON_PROTOCOL_ERROR, "malformed channel request");
  if (!ch || ch->closing) return 0;
  if (same_name(type, type_len, "pty-req")) {
    ok = !ch->started;
    if (ok) ch->pty = 1;
  } else if (same_name(type, type_len, "env") || same_name(type, type_len, "window-change")) ok = 1;
  else if (same_name(type, type_len, "shell")) ok = !ch->started && !start_child(s, NULL, 0);
  else if (same_name(type, type_len, "exec")) {
    command = read_string(&r, &command_len);
    ok = !r.bad && !ch->started && !start_child(s, command, command_len);
  }
  return reply ? channel_simple(s, ok ? MSG_CHANNEL_SUCCESS : MSG_CHANNEL_FAILURE) : 0;
}

/* Handle CHANNEL_DATA and CHANNEL_EXTENDED_DATA from the client.
 * @param s sshd_session* Logged-in session.
 * @param extended int Nonzero for extended data, which is counted and discarded.
 * @return int result Zero on success, -1 on failure or a window violation.
 */
static int channel_data(sshd_session *s, int extended)
{
  sshd_reader r;
  sshd_channel *ch;
  const unsigned char *data;
  size_t size;
  reader_init(&r, s->payload + 1, s->payload_len - 1);
  ch = channel_find(s, &r);
  if (extended) read_u32(&r);
  data = read_string(&r, &size);
  if (r.bad) return protocol_error(s, REASON_PROTOCOL_ERROR, "malformed channel data");
  if (!ch) return 0;
  if (size > ch->local) return protocol_error(s, REASON_PROTOCOL_ERROR, "channel window exceeded");
  ch->local -= (uint32_t)size;
  if (extended || ch->eof_in || ch->closing || (ch->started && !ch->in_write)) return 0;
  if (ch->pty) return line_input(s, data, size);
  input_add(ch, data, size);
  return 0;
}

/* Dispatch one message of the connection protocol.
 * @param s sshd_session* Logged-in session.
 * @param type int Message number of s->payload.
 * @return int result Zero to continue, -1 to end the session.
 */
static int dispatch(sshd_session *s, int type)
{
  sshd_reader r;
  sshd_channel *ch;
  const unsigned char *name;
  size_t size;
  unsigned reply;
  uint32_t add;
  reader_init(&r, s->payload + 1, s->payload_len - 1);
  switch (type) {
  case MSG_IGNORE:
  case MSG_DEBUG:
  case MSG_UNIMPLEMENTED:
  case MSG_SERVICE_REQUEST:
  case MSG_USERAUTH_REQUEST:
  case MSG_REQUEST_SUCCESS:
  case MSG_REQUEST_FAILURE:
  case MSG_CHANNEL_SUCCESS:
  case MSG_CHANNEL_FAILURE:
    return 0;
  case MSG_DISCONNECT:
    return session_fail(s, "client disconnected");
  case MSG_KEXINIT:
    return kex_run(s);
  case MSG_GLOBAL_REQUEST:
    name = read_string(&r, &size);
    reply = read_u8(&r);
    if (r.bad || !name) return protocol_error(s, REASON_PROTOCOL_ERROR, "malformed global request");
    if (!reply) return 0;
    out_begin(s, MSG_REQUEST_FAILURE);
    return send_packet(s);
  case MSG_CHANNEL_OPEN:
    return channel_open(s);
  case MSG_CHANNEL_REQUEST:
    return channel_request(s);
  case MSG_CHANNEL_DATA:
    return channel_data(s, 0);
  case MSG_CHANNEL_EXTENDED_DATA:
    return channel_data(s, 1);
  case MSG_CHANNEL_WINDOW_ADJUST:
    ch = channel_find(s, &r);
    add = read_u32(&r);
    if (ch && !r.bad) ch->window = add > 0xFFFFFFFFu - ch->window ? 0xFFFFFFFFu : ch->window + add;
    return 0;
  case MSG_CHANNEL_EOF:
    ch = channel_find(s, &r);
    if (ch && ch->pty && ch->line_len) line_submit(s, 0);
    if (ch) ch->eof_in = 1;
    return 0;
  case MSG_CHANNEL_CLOSE:
    ch = channel_find(s, &r);
    if (!ch) return 0;
    if (!ch->closing && channel_simple(s, MSG_CHANNEL_CLOSE)) return -1;
    channel_release(s);
    return 0;
  default:
    out_begin(s, MSG_UNIMPLEMENTED);
    out_u32(s, s->rx.seq - 1);
    return send_packet(s);
  }
}

/* Serve the connection protocol until the client leaves, the server stops or the session idles out.
 * @param s sshd_session* Logged-in session.
 * @return void result No return value.
 * @effect Relays data between the client and the child process.
 */
static void serve(sshd_session *s)
{
  for (;;) {
    int busy = 0, ready, type;
    if (s->disconnect) return;
    if (g_sshd.stop) { drop(s, REASON_BY_APPLICATION, "server stopped"); return; }
    if (GetTickCount() - s->last >= SSHD_IDLE_MS) { drop(s, REASON_BY_APPLICATION, "idle timeout"); return; }
    if (pump(s, &busy)) return;
    /* Poll the child often while it runs; otherwise wait on the socket in stop-check slices. */
    ready = s->raw_end > s->raw_start ? 1
          : net_ready(s, 0, busy ? 0 : (s->channel.process && !s->channel.closing) ? 20 : SSHD_SLICE_MS);
    if (ready < 0) { session_fail(s, "socket error"); return; }
    if (!ready) continue;
    s->deadline = GetTickCount() + SSHD_PACKET_MS;
    type = read_packet(s);
    if (type < 0 || s->disconnect || dispatch(s, type)) return;
  }
}

/* Run one connection from the identification exchange to the end of the session.
 * @param argument LPVOID The sshd_session allocated by the listener.
 * @return DWORD result Always zero.
 * @effect Pushes connect, login and disconnect events and terminates the child tree at the end.
 * @ownership Closes the socket and frees the session after zeroizing it.
 */
static DWORD WINAPI session_main(LPVOID argument)
{
  static const unsigned char personal[] = "yaca-sshd";
  sshd_session *s = (sshd_session *)argument;
  u_long nonblocking = 1;
  BOOL nodelay = TRUE;
  ioctlsocket(s->socket, FIONBIO, &nonblocking);
  setsockopt(s->socket, IPPROTO_TCP, TCP_NODELAY, (const char *)&nodelay, sizeof(nodelay));
  s->last = GetTickCount();
  s->deadline = s->last + SSHD_LOGIN_MS;
  mbedtls_entropy_init(&s->entropy);
  mbedtls_ctr_drbg_init(&s->drbg);
  if (mbedtls_ctr_drbg_seed(&s->drbg, mbedtls_entropy_func, &s->entropy, personal, sizeof(personal) - 1) == 0
      && handshake(s) == 0 && authenticate(s) == 0) {
    EnterCriticalSection(&g_sshd.lock);
    s->authenticated = !s->disconnect && !g_sshd.stop;
    LeaveCriticalSection(&g_sshd.lock);
  }
  if (s->authenticated) {
    InterlockedIncrement(&g_sshd.sessions);
    state_note(g_sshd.peer, sizeof(g_sshd.peer), NULL, s->peer);
    yaca_event_push("sshd", 0, "login", g_sshd.sessions, s->peer, strlen(s->peer));
    serve(s);
  }
  channel_release(s);
  if (s->authenticated) InterlockedDecrement(&g_sshd.sessions);
  register_client(s, 0);
  shutdown(s->socket, SD_BOTH);
  closesocket(s->socket);
  if (s->authenticated && !g_sshd.stop)
    yaca_event_push("sshd", 0, "disconnect", g_sshd.sessions, s->peer, strlen(s->peer));
  if (s->channel.input) mbedtls_platform_zeroize(s->channel.input, SSHD_INPUT);
  free(s->channel.input);
  free(s->kexinit);
  direction_free(&s->rx);
  direction_free(&s->tx);
  mbedtls_ctr_drbg_free(&s->drbg);
  mbedtls_entropy_free(&s->entropy);
  mbedtls_platform_zeroize(s, sizeof(*s));
  free(s);
  InterlockedDecrement(&g_sshd.connections);
  return 0;
}

/* Accept connections until a stop request, starting one session thread each, at most SSHD_SESSIONS.
 * @param argument LPVOID Unused.
 * @return DWORD result Always zero.
 * @effect Closes the listening socket on exit and pushes "full" or "stopped" events.
 */
static DWORD WINAPI listener_main(LPVOID argument)
{
  (void)argument;
  while (!g_sshd.stop) {
    fd_set set;
    struct timeval wait = { 0, SSHD_SLICE_MS * 1000 };
    struct sockaddr_in from;
    int length = sizeof(from), ready;
    SOCKET client;
    sshd_session *s;
    HANDLE thread;
    char peer[64];
    FD_ZERO(&set);
    FD_SET(g_sshd.socket, &set);
    ready = select(0, &set, NULL, NULL, &wait);
    if (ready < 0) {
      char text[64];
      snprintf(text, sizeof(text), "listener failed (socket error %d)", WSAGetLastError());
      state_note(g_sshd.error, sizeof(g_sshd.error), NULL, text);
      yaca_event_push("sshd", 0, "stopped", 0, text, strlen(text));
      break;
    }
    if (!ready) continue;
    client = accept(g_sshd.socket, (struct sockaddr *)&from, &length);
    if (client == INVALID_SOCKET) continue;
    {
      const unsigned char *a = (const unsigned char *)&from.sin_addr;
      snprintf(peer, sizeof(peer), "%u.%u.%u.%u:%u", a[0], a[1], a[2], a[3], ntohs(from.sin_port));
    }
    if (g_sshd.connections >= SSHD_SESSIONS || !(s = (sshd_session *)calloc(1, sizeof(*s)))) {
      closesocket(client);
      yaca_event_push("sshd", 0, "full", g_sshd.sessions, peer, strlen(peer));
      continue;
    }
    s->socket = client;
    memcpy(s->peer, peer, sizeof(peer));
    if (!register_client(s, 1)) {
      closesocket(client);
      free(s);
      continue;
    }
    InterlockedIncrement(&g_sshd.connections);
    thread = CreateThread(NULL, 0, session_main, s, 0, NULL);
    if (!thread) {
      InterlockedDecrement(&g_sshd.connections);
      register_client(s, 0);
      closesocket(client);
      free(s);
      continue;
    }
    CloseHandle(thread);
  }
  closesocket(g_sshd.socket);
  g_sshd.socket = INVALID_SOCKET;
  InterlockedExchange(&g_sshd.running, 0);
  return 0;
}

/* Initialize Winsock and the state lock once, on the UI thread.
 * @param none No arguments.
 * @return int result Nonzero when the server can be used.
 * @effect Starts Winsock 2.2.
 */
static int sshd_init(void)
{
  WSADATA data;
  if (g_sshd.ready) return 1;
  if (WSAStartup(MAKEWORD(2, 2), &data) != 0) return 0;
  InitializeCriticalSection(&g_sshd.lock);
  g_sshd.socket = INVALID_SOCKET;
  g_sshd.ready = 1;
  return 1;
}

/* Build the SSH public key blob and its OpenSSH fingerprint from an uncompressed P-256 point.
 * @param point const_unsigned_char* 65-byte point starting with 0x04.
 * @param blob unsigned_char* Receives SSHD_BLOB bytes.
 * @param fingerprint char* Receives "SHA256:" and the unpadded base64 digest.
 * @param size size_t Fingerprint capacity, at least 52.
 * @return void result No return value.
 */
static void key_publish(const unsigned char *point, unsigned char *blob, char *fingerprint, size_t size)
{
  unsigned char digest[32], text[48];
  size_t n = 0;
  be32_put(blob, 19);
  memcpy(blob + 4, "ecdsa-sha2-nistp256", 19);
  be32_put(blob + 23, 8);
  memcpy(blob + 27, "nistp256", 8);
  be32_put(blob + 35, 65);
  memcpy(blob + 39, point, 65);
  mbedtls_sha256(blob, SSHD_BLOB, digest, 0);
  if (mbedtls_base64_encode(text, sizeof(text), &n, digest, 32)) n = 0;
  while (n && text[n - 1] == '=') n--;
  snprintf(fingerprint, size, "SHA256:%.*s", (int)n, (const char *)text);
}

/* Read a stored host key and check its fixed SEC1 DER layout.
 * @param path const_WCHAR* Key file path.
 * @param file unsigned_char* Receives SSHD_KEY_FILE bytes.
 * @param error DWORD* Receives a Windows error code on failure.
 * @return int result Zero on success, -1 on failure.
 */
static int key_read(const WCHAR *path, unsigned char *file, DWORD *error)
{
  HANDLE handle = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  DWORD got = 0;
  int ok;
  if (handle == INVALID_HANDLE_VALUE) { *error = GetLastError(); return -1; }
  ok = GetFileSize(handle, NULL) == SSHD_KEY_FILE && ReadFile(handle, file, SSHD_KEY_FILE, &got, NULL) && got == SSHD_KEY_FILE;
  CloseHandle(handle);
  if (!ok || memcmp(file, key_head, 7) || memcmp(file + 39, key_middle, 17) || file[56] != 0x04) {
    *error = ERROR_INVALID_DATA;
    return -1;
  }
  return 0;
}

/* Generate a P-256 host key and write it as SEC1 DER without replacing an existing file.
 * @param path const_WCHAR* Key file path in the data folder.
 * @param file unsigned_char* Receives the SSHD_KEY_FILE bytes that were written.
 * @param drbg mbedtls_ctr_drbg_context* Seeded random generator.
 * @param error DWORD* Receives a Windows error code on failure.
 * @return int result Zero on success, -1 on failure.
 * @effect Creates the key file.
 */
static int key_create(const WCHAR *path, unsigned char *file, mbedtls_ctr_drbg_context *drbg, DWORD *error)
{
  mbedtls_ecp_group group;
  mbedtls_ecp_point q;
  mbedtls_mpi d;
  size_t written = 0;
  DWORD wrote = 0;
  HANDLE handle;
  int ret, ok;
  mbedtls_ecp_group_init(&group);
  mbedtls_ecp_point_init(&q);
  mbedtls_mpi_init(&d);
  ret = mbedtls_ecp_group_load(&group, MBEDTLS_ECP_DP_SECP256R1);
  if (!ret) ret = mbedtls_ecp_gen_keypair(&group, &d, &q, mbedtls_ctr_drbg_random, drbg);
  if (!ret) ret = mbedtls_mpi_write_binary(&d, file + 7, 32);
  if (!ret) ret = mbedtls_ecp_point_write_binary(&group, &q, MBEDTLS_ECP_PF_UNCOMPRESSED, &written, file + 56, 65);
  mbedtls_mpi_free(&d);
  mbedtls_ecp_point_free(&q);
  mbedtls_ecp_group_free(&group);
  if (ret || written != 65) { *error = ERROR_INVALID_DATA; return -1; }
  memcpy(file, key_head, 7);
  memcpy(file + 39, key_middle, 17);
  handle = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
  if (handle == INVALID_HANDLE_VALUE) { *error = GetLastError(); return -1; }
  ok = WriteFile(handle, file, SSHD_KEY_FILE, &wrote, NULL) && wrote == SSHD_KEY_FILE && FlushFileBuffers(handle);
  *error = ok ? 0 : GetLastError();
  CloseHandle(handle);
  if (!ok) DeleteFileW(path);
  return ok ? 0 : -1;
}

/* Load the host key, creating it on first use, and verify that the public point matches the scalar.
 * @param path const_WCHAR* Key file path.
 * @param error DWORD* Receives a Windows error code on failure.
 * @return int result Zero once g_sshd holds the key and fingerprint, -1 on failure.
 * @effect May create the key file. Zeroizes the file image.
 */
static int host_key_load(const WCHAR *path, DWORD *error)
{
  static const unsigned char personal[] = "yaca-sshd-key";
  mbedtls_entropy_context entropy;
  mbedtls_ctr_drbg_context drbg;
  mbedtls_ecp_group group;
  mbedtls_ecp_point q;
  mbedtls_mpi d;
  unsigned char file[SSHD_KEY_FILE], point[65];
  size_t written = 0;
  int result = -1;
  mbedtls_entropy_init(&entropy);
  mbedtls_ctr_drbg_init(&drbg);
  mbedtls_ecp_group_init(&group);
  mbedtls_ecp_point_init(&q);
  mbedtls_mpi_init(&d);
  *error = ERROR_INVALID_DATA;
  if (mbedtls_ctr_drbg_seed(&drbg, mbedtls_entropy_func, &entropy, personal, sizeof(personal) - 1)) goto done;
  if (key_read(path, file, error)) {
    if (*error != ERROR_FILE_NOT_FOUND || key_create(path, file, &drbg, error)) goto done;
  }
  *error = ERROR_INVALID_DATA;
  if (mbedtls_ecp_group_load(&group, MBEDTLS_ECP_DP_SECP256R1) || mbedtls_mpi_read_binary(&d, file + 7, 32)
      || mbedtls_ecp_check_privkey(&group, &d) || mbedtls_ecp_mul(&group, &q, &d, &group.G, mbedtls_ctr_drbg_random, &drbg)
      || mbedtls_ecp_point_write_binary(&group, &q, MBEDTLS_ECP_PF_UNCOMPRESSED, &written, point, sizeof(point))
      || written != 65 || memcmp(point, file + 56, 65)) goto done;
  memcpy(g_sshd.host_d, file + 7, 32);
  EnterCriticalSection(&g_sshd.lock);
  key_publish(point, g_sshd.host_blob, g_sshd.fingerprint, sizeof(g_sshd.fingerprint));
  LeaveCriticalSection(&g_sshd.lock);
  *error = 0;
  result = 0;
done:
  mbedtls_platform_zeroize(file, sizeof(file));
  mbedtls_mpi_free(&d);
  mbedtls_ecp_point_free(&q);
  mbedtls_ecp_group_free(&group);
  mbedtls_ctr_drbg_free(&drbg);
  mbedtls_entropy_free(&entropy);
  return result;
}

/* Push nil and a message, and keep the message as the last start error.
 * @param L lua_State* Lua state.
 * @param text const_char* Message without secrets.
 * @return int result Always 2.
 */
static int start_failed(lua_State *L, const char *text)
{
  state_note(g_sshd.error, sizeof(g_sshd.error), NULL, text);
  lua_pushnil(L);
  lua_pushstring(L, text);
  return 2;
}

/* Push nil and a Windows error message, and keep it as the last start error.
 * @param L lua_State* Lua state.
 * @param what const_char* Failed operation.
 * @param code DWORD Windows or Winsock error code.
 * @return int result Always 2.
 */
static int start_win_failed(lua_State *L, const char *what, DWORD code)
{
  yaca_push_win_error(L, what, code);
  state_note(g_sshd.error, sizeof(g_sshd.error), NULL, lua_tostring(L, -1));
  return 2;
}

/* Lua: sshd_start(port, user, password, key_path, loopback?) loads or creates the host key and starts listening.
 * @param L lua_State* Port 1 to 65535, user name, password, absolute host key path and an optional flag that binds 127.0.0.1 instead of every IPv4 address.
 * @return int result True, or nil and a message.
 * @effect Starts the listener thread; may create the host key file.
 * @error Raises for argument types and an invalid path string.
 */
static int l_sshd_start(lua_State *L)
{
  lua_Integer port = luaL_checkinteger(L, 1);
  size_t user_len, password_len;
  const char *user = luaL_checklstring(L, 2, &user_len);
  const char *password = luaL_checklstring(L, 3, &password_len);
  WCHAR *path = yaca_check_wide(L, 4);
  int loopback = lua_toboolean(L, 5);
  struct sockaddr_in address;
  SOCKET listener;
  BOOL exclusive = TRUE;
  DWORD code = 0;
  luaL_argcheck(L, port >= 1 && port <= 65535, 1, "invalid port");
  if (!sshd_init()) { free(path); return start_failed(L, "network stack initialization failed"); }
  if (!user_len || user_len > 256 || !password_len || password_len > 256) {
    free(path);
    return start_failed(L, "user name and password must each be 1 to 256 bytes");
  }
  if (g_sshd.running) { free(path); return start_failed(L, "already running"); }
  if (g_sshd.connections) { free(path); return start_failed(L, "previous sessions are still closing"); }
  if (g_sshd.listener) {
    WaitForSingleObject(g_sshd.listener, INFINITE);
    CloseHandle(g_sshd.listener);
    g_sshd.listener = NULL;
  }
  state_note(g_sshd.error, sizeof(g_sshd.error), NULL, "");
  state_note(g_sshd.note, sizeof(g_sshd.note), NULL, "");
  if (host_key_load(path, &code)) {
    free(path);
    return start_win_failed(L, "host key", code);
  }
  free(path);
  listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if (listener == INVALID_SOCKET) return start_win_failed(L, "socket", (DWORD)WSAGetLastError());
  setsockopt(listener, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (const char *)&exclusive, sizeof(exclusive));
  memset(&address, 0, sizeof(address));
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(loopback ? INADDR_LOOPBACK : INADDR_ANY);
  address.sin_port = htons((u_short)port);
  if (bind(listener, (struct sockaddr *)&address, sizeof(address)) || listen(listener, 4)) {
    code = (DWORD)WSAGetLastError();
    closesocket(listener);
    return start_win_failed(L, "listen", code);
  }
  credential_digest((const unsigned char *)user, user_len, (const unsigned char *)password, password_len, g_sshd.secret);
  InterlockedExchange(&g_sshd.stop, 0);
  g_sshd.socket = listener;
  g_sshd.port = (int)port;
  InterlockedExchange(&g_sshd.running, 1);
  g_sshd.listener = CreateThread(NULL, 0, listener_main, NULL, 0, NULL);
  if (!g_sshd.listener) {
    code = GetLastError();
    InterlockedExchange(&g_sshd.running, 0);
    closesocket(listener);
    g_sshd.socket = INVALID_SOCKET;
    mbedtls_platform_zeroize(g_sshd.secret, sizeof(g_sshd.secret));
    return start_win_failed(L, "listener thread", code);
  }
  lua_pushboolean(L, 1);
  return 1;
}

/* Lua: sshd_stop() ends the listener and every session and waits up to about five seconds.
 * @param L lua_State* No arguments.
 * @return int result True when every thread ended within the wait.
 * @effect Disconnects clients, terminates their child processes and zeroizes the credential digest and host key.
 */
static int l_sshd_stop(lua_State *L)
{
  if (!g_sshd.ready) {
    lua_pushboolean(L, 1);
    return 1;
  }
  InterlockedExchange(&g_sshd.stop, 1);
  if (g_sshd.listener && WaitForSingleObject(g_sshd.listener, 2000) == WAIT_OBJECT_0) {
    CloseHandle(g_sshd.listener);
    g_sshd.listener = NULL;
  }
  for (int i = 0; i < 100 && g_sshd.connections > 0; ++i) Sleep(30);
  mbedtls_platform_zeroize(g_sshd.secret, sizeof(g_sshd.secret));
  mbedtls_platform_zeroize(g_sshd.host_d, sizeof(g_sshd.host_d));
  lua_pushboolean(L, !g_sshd.listener && g_sshd.connections == 0);
  return 1;
}

/* Lua: sshd_status() reports the listener state without any secret.
 * @param L lua_State* No arguments.
 * @return int result One table: running, port, sessions, connections, fingerprint, last_error, note and peer.
 */
static int l_sshd_status(lua_State *L)
{
  int ready = g_sshd.ready;
  lua_createtable(L, 0, 8);
  lua_pushboolean(L, ready && g_sshd.running && !g_sshd.stop);
  lua_setfield(L, -2, "running");
  lua_pushinteger(L, ready ? g_sshd.port : 0);
  lua_setfield(L, -2, "port");
  lua_pushinteger(L, ready ? g_sshd.sessions : 0);
  lua_setfield(L, -2, "sessions");
  lua_pushinteger(L, ready ? g_sshd.connections : 0);
  lua_setfield(L, -2, "connections");
  if (ready) EnterCriticalSection(&g_sshd.lock);
  lua_pushstring(L, g_sshd.fingerprint);
  lua_setfield(L, -2, "fingerprint");
  lua_pushstring(L, g_sshd.error);
  lua_setfield(L, -2, "last_error");
  lua_pushstring(L, g_sshd.note);
  lua_setfield(L, -2, "note");
  lua_pushstring(L, g_sshd.peer);
  lua_setfield(L, -2, "peer");
  if (ready) LeaveCriticalSection(&g_sshd.lock);
  return 1;
}

/* @struct client_info Small non-secret snapshot used outside the registry lock.
 * @field serial DWORD Session identity valid only in this process.
 * @field peer char[64] Numeric address and client port.
 * @field authenticated int Whether the session has signed in.
 * @field closing int Whether a local disconnect has already been requested.
 */
typedef struct client_info {
  DWORD serial;
  char peer[64];
  int authenticated, closing;
} client_info;

/* Lua: sshd_clients() snapshots the live connections for the local settings page.
 * @param L lua_State* No arguments.
 * @return int result One array of identities, endpoints and authentication states.
 * @ownership Copies all data before unlocking. Lua never receives a socket or worker pointer.
 */
static int l_sshd_clients(lua_State *L)
{
  client_info items[SSHD_SESSIONS];
  int count = 0;
  if (g_sshd.ready) {
    EnterCriticalSection(&g_sshd.lock);
    for (int i = 0; i < SSHD_SESSIONS; ++i) {
      sshd_session *s = g_sshd.clients[i];
      if (!s) continue;
      client_info *row = &items[count++];
      row->serial = s->serial;
      memcpy(row->peer, s->peer, sizeof(row->peer));
      row->authenticated = s->authenticated;
      row->closing = s->disconnect != 0;
    }
    LeaveCriticalSection(&g_sshd.lock);
  }
  lua_createtable(L, count, 0);
  for (int i = 0; i < count; ++i) {
    lua_createtable(L, 0, 4);
    lua_pushinteger(L, items[i].serial); lua_setfield(L, -2, "id");
    lua_pushstring(L, items[i].peer); lua_setfield(L, -2, "peer");
    lua_pushboolean(L, items[i].authenticated); lua_setfield(L, -2, "authenticated");
    lua_pushboolean(L, items[i].closing); lua_setfield(L, -2, "closing");
    lua_rawseti(L, -2, i + 1);
  }
  return 1;
}

/* Lua: sshd_disconnect(id) requests termination of one previously displayed client.
 * @param L lua_State* The process-local connection identity from sshd_clients.
 * @return int result One boolean, false for a stale or already closing connection.
 * @effect Interrupts the matching worker's socket. The listener and other clients stay active.
 * @ownership The worker closes its own socket and releases its process and memory.
 */
static int l_sshd_disconnect(lua_State *L)
{
  lua_Integer id = luaL_checkinteger(L, 1);
  int changed = 0;
  if (g_sshd.ready) {
    EnterCriticalSection(&g_sshd.lock);
    for (int i = 0; i < SSHD_SESSIONS; ++i) {
      sshd_session *s = g_sshd.clients[i];
      if (!s || s->serial != id || s->disconnect) continue;
      InterlockedExchange(&s->disconnect, 1);
      shutdown(s->socket, SD_BOTH);
      changed = 1;
      break;
    }
    LeaveCriticalSection(&g_sshd.lock);
  }
  lua_pushboolean(L, changed);
  return 1;
}

/* Lua: sshd_fingerprint(key_path) returns the fingerprint of an existing host key without creating one.
 * @param L lua_State* Absolute host key path.
 * @return int result The "SHA256:..." string, or nil and a message when the file is missing or invalid.
 * @error Raises for an invalid path string.
 */
static int l_sshd_fingerprint(lua_State *L)
{
  WCHAR *path = yaca_check_wide(L, 1);
  unsigned char file[SSHD_KEY_FILE], blob[SSHD_BLOB];
  char fingerprint[64];
  DWORD code = 0;
  int failed = key_read(path, file, &code);
  free(path);
  if (failed) return yaca_push_win_error(L, "host key", code);
  key_publish(file + 56, blob, fingerprint, sizeof(fingerprint));
  mbedtls_platform_zeroize(file, sizeof(file));
  lua_pushstring(L, fingerprint);
  return 1;
}

/* Wait until a socket can be read or written, or a time limit passes.
 * @param s SOCKET Connecting or connected socket.
 * @param writing int Nonzero to wait for a completed connection.
 * @param milliseconds int Time limit.
 * @return int result One when ready, zero on timeout or a reported socket failure.
 */
static int probe_wait(SOCKET s, int writing, int milliseconds)
{
  fd_set ready, failed;
  FD_ZERO(&ready);
  FD_SET(s, &ready);
  FD_ZERO(&failed);
  FD_SET(s, &failed);
  struct timeval limit = { milliseconds / 1000, (milliseconds % 1000) * 1000 };
  if (select(0, writing ? NULL : &ready, writing ? &ready : NULL, &failed, &limit) <= 0) return 0;
  return FD_ISSET(s, &ready) && !FD_ISSET(s, &failed);
}

/* Lua: sshd_probe(port) connects to 127.0.0.1 and reads the server identification line.
 * @param L lua_State* Local port number.
 * @return int result The identification line, or nil and "refused", "no answer", "closed" or "not ssh".
 * @effect Opens and closes one loopback connection, waiting at most about three seconds.
 */
static int l_sshd_probe(lua_State *L)
{
  lua_Integer port = luaL_checkinteger(L, 1);
  luaL_argcheck(L, port > 0 && port < 65536, 1, "port");
  WSADATA data;
  if (WSAStartup(MAKEWORD(2, 2), &data) != 0) {
    lua_pushnil(L);
    lua_pushliteral(L, "network unavailable");
    return 2;
  }
  const char *reason = NULL;
  char line[256];
  int used = 0;
  SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if (s == INVALID_SOCKET) reason = "network unavailable";
  else {
    u_long nonblocking = 1;
    struct sockaddr_in to;
    ioctlsocket(s, FIONBIO, &nonblocking);
    ZeroMemory(&to, sizeof(to));
    to.sin_family = AF_INET;
    to.sin_port = htons((u_short)port);
    to.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if ((connect(s, (struct sockaddr *)&to, sizeof(to)) == SOCKET_ERROR && WSAGetLastError() != WSAEWOULDBLOCK) ||
        !probe_wait(s, 1, 1500))
      reason = "refused";
    while (!reason && used < (int)sizeof(line) - 1 && !memchr(line, '\n', used)) {
      if (!probe_wait(s, 0, 1500)) { reason = "no answer"; break; }
      int n = recv(s, line + used, (int)sizeof(line) - 1 - used, 0);
      if (n <= 0) { reason = "closed"; break; }
      used += n;
    }
    closesocket(s);
  }
  WSACleanup();
  if (!reason) {
    line[used] = 0;
    line[strcspn(line, "\r\n")] = 0;
    if (strncmp(line, "SSH-", 4) != 0) reason = "not ssh";
  }
  if (reason) {
    lua_pushnil(L);
    lua_pushstring(L, reason);
    return 2;
  }
  lua_pushstring(L, line);
  return 1;
}

/* Lua: sshd_addresses() lists the IPv4 addresses other computers can use to reach this one.
 * @param L lua_State* No arguments.
 * @return int result One array of dotted addresses, loopback excluded; empty when none is known.
 * @effect Resolves the local host name only; no network traffic leaves the computer.
 */
static int l_sshd_addresses(lua_State *L)
{
  WSADATA data;
  char name[256];
  lua_newtable(L);
  if (WSAStartup(MAKEWORD(2, 2), &data) != 0) return 1;
  if (gethostname(name, sizeof(name)) == 0) {
    struct hostent *host = gethostbyname(name);
    for (int i = 0; host && host->h_addrtype == AF_INET && host->h_addr_list[i] && i < 16; ++i) {
      struct in_addr address;
      memcpy(&address, host->h_addr_list[i], sizeof(address));
      if ((ntohl(address.s_addr) >> 24) == 127) continue;
      lua_pushstring(L, inet_ntoa(address));
      lua_rawseti(L, -2, (lua_Integer)lua_rawlen(L, -2) + 1);
    }
  }
  WSACleanup();
  return 1;
}

/* @struct firewall_job An elevated netsh run whose exit code is reported to Lua.
 * @field process HANDLE Elevated command interpreter.
 * @field id int Request id returned to Lua.
 */
typedef struct firewall_job {
  HANDLE process;
  int id;
} firewall_job;

static LONG g_firewall_serial;

/* Wait for the elevated command and publish its exit code.
 * @param context LPVOID Owned firewall_job pointer.
 * @return DWORD result Always zero.
 * @effect Pushes one "sshd_firewall" event and frees the job.
 */
static DWORD WINAPI firewall_wait(LPVOID context)
{
  firewall_job *job = context;
  DWORD code = 1;
  WaitForSingleObject(job->process, INFINITE);
  if (!GetExitCodeProcess(job->process, &code)) code = 1;
  CloseHandle(job->process);
  yaca_event_push("sshd_firewall", job->id, "exit", (long long)code, NULL, 0);
  free(job);
  return 0;
}

/* Lua: sshd_firewall(action, port) adds or removes the inbound Windows Firewall rule for this program.
 * The command line is fixed here, so Lua can only choose the action and the port.
 * @param L lua_State* "allow" or "remove", and the server port.
 * @return int result A request id whose "sshd_firewall" event carries netsh's exit code, or nil and
 *                    "cancelled", "unsupported" or a Windows error.
 * @effect Asks for administrator rights through the standard prompt, then runs netsh hidden.
 */
static int l_sshd_firewall(lua_State *L)
{
  static const char *const actions[] = { "allow", "remove", NULL };
  int remove = luaL_checkoption(L, 1, NULL, actions);
  lua_Integer port = luaL_checkinteger(L, 2);
  luaL_argcheck(L, port > 0 && port < 65536, 2, "port");
  DWORD version = GetVersion();
  int major = LOBYTE(LOWORD(version)), minor = HIBYTE(LOWORD(version));
  if (major < 5 || (major == 5 && minor == 0)) {
    lua_pushnil(L);
    lua_pushliteral(L, "unsupported");
    return 2;
  }
  WCHAR system[MAX_PATH], exe[MAX_PATH], shell[MAX_PATH + 16], params[2048];
  UINT length = GetSystemDirectoryW(system, MAX_PATH);
  DWORD exe_length = GetModuleFileNameW(NULL, exe, MAX_PATH);
  if (!length || length >= MAX_PATH - 16 || !exe_length || exe_length >= MAX_PATH)
    return yaca_push_win_error(L, "firewall", ERROR_PATH_NOT_FOUND);
  _snwprintf(shell, MAX_PATH + 16, L"%s\\cmd.exe", system);
  if (major >= 6) {
    if (remove)
      _snwprintf(params, 2048, L"/s /c \"\"%s\\netsh.exe\" advfirewall firewall delete rule name=\"yaca SSH\"\"", system);
    else
      _snwprintf(params, 2048,
                 L"/s /c \"\"%s\\netsh.exe\" advfirewall firewall delete rule name=\"yaca SSH\" >nul 2>nul & "
                 L"\"%s\\netsh.exe\" advfirewall firewall add rule name=\"yaca SSH\" dir=in action=allow protocol=TCP "
                 L"localport=%d program=\"%s\" enable=yes\"",
                 system, system, (int)port, exe);
  } else {
    _snwprintf(params, 2048, remove
               ? L"/s /c \"\"%s\\netsh.exe\" firewall delete portopening protocol=TCP port=%d\""
               : L"/s /c \"\"%s\\netsh.exe\" firewall add portopening protocol=TCP port=%d name=\"yaca SSH\" mode=ENABLE\"",
               system, (int)port);
  }
  params[2047] = 0;
  SHELLEXECUTEINFOW action;
  ZeroMemory(&action, sizeof(action));
  action.cbSize = sizeof(action);
  action.hwnd = GetForegroundWindow();
  action.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC;
  action.lpVerb = L"runas";
  action.lpFile = shell;
  action.lpParameters = params;
  action.nShow = SW_HIDE;
  if (!ShellExecuteExW(&action) || !action.hProcess) {
    DWORD code = GetLastError();
    if (code == ERROR_CANCELLED) {
      lua_pushnil(L);
      lua_pushliteral(L, "cancelled");
      return 2;
    }
    return yaca_push_win_error(L, "firewall", code ? code : ERROR_ACCESS_DENIED);
  }
  firewall_job *job = calloc(1, sizeof(*job));
  if (!job) {
    CloseHandle(action.hProcess);
    return yaca_push_win_error(L, "firewall", ERROR_OUTOFMEMORY);
  }
  int id = (int)InterlockedIncrement(&g_firewall_serial);
  job->process = action.hProcess;
  job->id = id;
  /* The worker owns and frees the job from here on. */
  HANDLE thread = CreateThread(NULL, 0, firewall_wait, job, 0, NULL);
  if (!thread) {
    DWORD code = GetLastError();
    CloseHandle(job->process);
    free(job);
    return yaca_push_win_error(L, "firewall", code);
  }
  CloseHandle(thread);
  lua_pushinteger(L, id);
  return 1;
}

static const luaL_Reg sshd_functions[] = {
  {"sshd_start", l_sshd_start},
  {"sshd_stop", l_sshd_stop},
  {"sshd_status", l_sshd_status},
  {"sshd_clients", l_sshd_clients},
  {"sshd_disconnect", l_sshd_disconnect},
  {"sshd_fingerprint", l_sshd_fingerprint},
  {"sshd_probe", l_sshd_probe},
  {"sshd_addresses", l_sshd_addresses},
  {"sshd_firewall", l_sshd_firewall},
  {NULL, NULL}
};

/* Registers the temporary SSH server functions into the module table.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions in place.
 */
void yaca_open_sshd(lua_State *L)
{
  luaL_setfuncs(L, sshd_functions, 0);
}
