/*
Author: WaterRun
Date: 2026-12-25
File: secret.c
Description: Optional current-user Windows protection and portable password envelopes. PBKDF2-HMAC-SHA256 and AES-256-GCM run on a worker without entering the Lua state.
*/

#include "yaca.h"
#include <wincrypt.h>
#include <stdlib.h>
#include <string.h>
#include "mbedtls/gcm.h"
#include "mbedtls/pkcs5.h"
#include "mbedtls/platform_util.h"

/* Protect a blob using the current Windows user's profile.
 * @param input DATA_BLOB* Plaintext API key.
 * @param label LPCWSTR Non-sensitive application label.
 * @param entropy DATA_BLOB* Service binding.
 * @param reserved PVOID Always NULL.
 * @param prompt PVOID Always NULL.
 * @param flags DWORD No interactive system dialog.
 * @param output DATA_BLOB* Receives protected bytes.
 * @return BOOL result True on success.
 * @ownership Caller frees output with LocalFree.
 */
typedef BOOL (WINAPI *protect_fn)(DATA_BLOB *input, LPCWSTR label, DATA_BLOB *entropy,
                                  PVOID reserved, PVOID prompt, DWORD flags, DATA_BLOB *output);

/* Open a DPAPI record only with its associated user profile and service identity.
 * @param input DATA_BLOB* Stored ciphertext.
 * @param label LPWSTR* Always NULL.
 * @param entropy DATA_BLOB* Service binding.
 * @param reserved PVOID Always NULL.
 * @param prompt PVOID Always NULL.
 * @param flags DWORD Noninteractive protection flags.
 * @param output DATA_BLOB* Receives the verified key.
 * @return BOOL result True for a successful decryption.
 * @ownership Caller wipes and releases the returned bytes.
 */
typedef BOOL (WINAPI *unprotect_fn)(DATA_BLOB *input, LPWSTR *label, DATA_BLOB *entropy,
                                    PVOID reserved, PVOID prompt, DWORD flags, DATA_BLOB *output);

/* Lua: secret_windows() probes both functions, or protects or opens a current-user data blob.
 * @param L lua_State* Optional input bytes, entropy and decrypt flag.
 * @return int result One boolean in probe mode, otherwise a string or nil on failure.
 * @effect Calls only the crypt32 DLL in the system directory. No machine-wide protection flag is used.
 * @ownership Wipes DPAPI plaintext buffers and releases the dynamic library.
 * @error Rejects missing input or excessively large records before loading the API.
 */
static int windows_secret(lua_State *L)
{
  DATA_BLOB data = {0}, extra = {0}, result = {0};
  int probe = lua_gettop(L) == 0;
  int open = lua_toboolean(L, 3);
  if (!probe) {
    size_t len, binding;
    data.pbData = (BYTE *)luaL_checklstring(L, 1, &len);
    extra.pbData = (BYTE *)luaL_checklstring(L, 2, &binding);
    luaL_argcheck(L, len && len <= 32768 && binding == 32, 1, "invalid protected record");
    data.cbData = (DWORD)len;
    extra.cbData = (DWORD)binding;
  }
  WCHAR path[MAX_PATH];
  UINT length = GetSystemDirectoryW(path, MAX_PATH);
  HMODULE dll = NULL;
  if (length && length < MAX_PATH - 14) {
    lstrcatW(path, L"\\crypt32.dll");
    dll = LoadLibraryW(path);
  }
  protect_fn seal = dll ? (protect_fn)(void *)GetProcAddress(dll, "CryptProtectData") : NULL;
  unprotect_fn unlock = dll ? (unprotect_fn)(void *)GetProcAddress(dll, "CryptUnprotectData") : NULL;
  int ok = seal && unlock;
  if (!probe && ok) {
    if (open) ok = unlock(&data, NULL, &extra, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN, &result);
    else ok = seal(&data, L"yaca", &extra, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN, &result);
  }
  if (dll) FreeLibrary(dll);
  if (probe) lua_pushboolean(L, ok);
  else if (ok && result.pbData && result.cbData) lua_pushlstring(L, (char *)result.pbData, result.cbData);
  else lua_pushnil(L);
  if (result.pbData) {
    mbedtls_platform_zeroize(result.pbData, result.cbData);
    LocalFree(result.pbData);
  }
  return 1;
}

#define KEY_CAPACITY 8192
/* Salt, nonce, password check and authentication tag, in wire order. */
#define ENVELOPE_PREFIX (16u + 12u + 16u + 16u)

/* @struct secret_job Immutable input owned by one short-lived derivation worker.
 * @field id LONG Scheduler event identity.
 * @field open int Nonzero for authenticated decryption.
 * @field size size_t Length of the plaintext.
 * @field secret_size size_t Length of the UTF-8 password.
 * @field secret unsigned_char[1024] Temporary password bytes.
 * @field binding unsigned_char[32] Hash of version and service identity.
 * @field envelope unsigned_char[8252] Complete pw2 header followed by up to KEY_CAPACITY ciphertext bytes.
 * @field key_text unsigned_char[8192] Plaintext storage until the result is queued.
 */
typedef struct secret_job {
  LONG id;
  int open;
  size_t size, secret_size;
  unsigned char secret[1024], binding[32], envelope[ENVELOPE_PREFIX + KEY_CAPACITY], key_text[KEY_CAPACITY];
} secret_job;

static LONG serial;

/* Derive the envelope key and authenticate all bytes before revealing plaintext.
 * The header keeps 16 bytes of the derived material, so a wrong password ("password") can be
 * told apart from a correct password with damaged or foreign data ("damaged").
 * @param context LPVOID Owned secret_job pointer.
 * @return DWORD result Always zero after queueing success or failure.
 * @effect Sends only a verified result to the registered Lua completion callback.
 * @ownership Wipes the job and derived key, and frees all cipher state.
 */
static DWORD WINAPI derive(LPVOID context)
{
  secret_job *job = context;
  unsigned char derived[48];
  unsigned char *salt = job->envelope, *nonce = salt + 16, *check = nonce + 12;
  unsigned char *tag = check + 16, *cipher = job->envelope + ENVELOPE_PREFIX;
  const char *outcome = "failed";
  mbedtls_gcm_context gcm;
  mbedtls_gcm_init(&gcm);
  int status = mbedtls_pkcs5_pbkdf2_hmac_ext(MBEDTLS_MD_SHA256, job->secret, job->secret_size,
                                            salt, 16, 600000, sizeof(derived), derived);
  if (!status && job->open) {
    unsigned char difference = 0;
    for (int i = 0; i < 16; ++i) difference |= (unsigned char)(check[i] ^ derived[32 + i]);
    if (difference) { status = -1; outcome = "password"; }
  }
  if (!status) status = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, derived, 256);
  if (!status && job->open) {
    status = mbedtls_gcm_auth_decrypt(&gcm, job->size, nonce, 12, job->binding, 32, tag, 16, cipher, job->key_text);
    if (status) outcome = "damaged";
  } else if (!status) {
    memcpy(check, derived + 32, 16);
    status = mbedtls_gcm_crypt_and_tag(&gcm, MBEDTLS_GCM_ENCRYPT, job->size, nonce, 12, job->binding, 32,
                                       job->key_text, cipher, 16, tag);
  }
  mbedtls_gcm_free(&gcm);
  mbedtls_platform_zeroize(derived, sizeof(derived));
  const unsigned char *result = job->open ? job->key_text : job->envelope;
  yaca_event_push("secret", job->id, status ? outcome : "done", 0,
                  status ? NULL : (const char *)result, status ? 0 : job->size + (job->open ? 0 : ENVELOPE_PREFIX));
  mbedtls_platform_zeroize(job, sizeof(*job));
  free(job);
  return 0;
}

/* Lua: secret_start(bytes, password, binding, random) protects or unlocks a pw2 record.
 * @param L lua_State* Payload, password, service digest, 28 fresh random bytes for encryption or nil for
 *                    decryption.
 * @return int result One asynchronous request id, or nil plus an error.
 * @effect Starts one CPU-bound worker after checking lengths and random input.
 * @ownership Transfers one temporary input copy to the worker and closes the thread handle.
 * @error Rejects invalid sizes or insufficient memory before worker startup.
 */
static int start_secret(lua_State *L)
{
  size_t size, pass_len, bind_len, rand_len = 0;
  const char *data = luaL_checklstring(L, 1, &size);
  const char *pass = luaL_checklstring(L, 2, &pass_len);
  const char *binding = luaL_checklstring(L, 3, &bind_len);
  const char *random = lua_isnoneornil(L, 4) ? NULL : luaL_checklstring(L, 4, &rand_len);
  int open = !random;
  size_t overhead = open ? ENVELOPE_PREFIX : 0;
  if (size <= overhead || size > KEY_CAPACITY + overhead || !pass_len || pass_len > 1024 ||
      bind_len != 32 || (!open && rand_len != 28)) { lua_pushnil(L); return 1; }
  secret_job *job = calloc(1, sizeof(*job));
  if (!job) return luaL_error(L, "key protection unavailable");
  LONG id = InterlockedIncrement(&serial);
  job->id = id;
  job->open = open;
  job->size = size - overhead;
  job->secret_size = pass_len;
  memcpy(job->binding, binding, 32);
  memcpy(job->secret, pass, pass_len);
  if (open) memcpy(job->envelope, data, size);
  else {
    memcpy(job->envelope, random, 28);
    memcpy(job->key_text, data, size);
  }
  HANDLE thread = CreateThread(NULL, 0, derive, job, 0, NULL);
  if (!thread) {
    DWORD error = GetLastError();
    mbedtls_platform_zeroize(job, sizeof(*job));
    free(job);
    return yaca_push_win_error(L, "key protection", error);
  }
  CloseHandle(thread);
  lua_pushinteger(L, id);
  return 1;
}

/* Register optional OS protection and portable authenticated encryption.
 * @param L lua_State* Native module table on top of the Lua stack.
 * @return void result No return value.
 * @effect Initializes Mbed TLS AES tables on the main thread and publishes the protection functions.
 */
void yaca_open_secret(lua_State *L)
{
  /* Warm up Mbed TLS static AES tables before any worker thread uses AES concurrently. */
  mbedtls_gcm_context warm;
  unsigned char zero[32] = {0};
  mbedtls_gcm_init(&warm);
  (void)mbedtls_gcm_setkey(&warm, MBEDTLS_CIPHER_ID_AES, zero, 256);
  mbedtls_gcm_free(&warm);
  lua_pushcfunction(L, windows_secret);
  lua_setfield(L, -2, "secret_windows");
  lua_pushcfunction(L, start_secret);
  lua_setfield(L, -2, "secret_start");
  lua_pushinteger(L, KEY_CAPACITY);
  lua_setfield(L, -2, "secret_capacity");
}
