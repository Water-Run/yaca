/*
Author: WaterRun
Date: 2026-12-31
File: net.c
Description: HTTP/1.1 client over Winsock and statically linked Mbed TLS. Each request runs on a worker thread and streams its response head and decoded body to Lua as events, so TLS 1.2/1.3 works on Windows XP without system TLS. A worker may keep its connection for the next request to the same service.
*/

#include "yaca.h"

#include <stdio.h>
#include <ctype.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <mstcpip.h>

#include "mbedtls/ctr_drbg.h"
#include "mbedtls/entropy.h"
#include "mbedtls/error.h"
#include "mbedtls/net_sockets.h"
#include "mbedtls/ssl.h"
#include "mbedtls/x509_crt.h"
#include "psa/crypto.h"

#define NET_BUFFER 65536
#define NET_SLICE_MS 200
/* Time for reaching a service unless the caller sets another limit. An answer may take much longer. */
#define NET_CONNECT_MS 60000
/* Time for reaching a proxy that only the settings of Windows name. Programs that set one often leave it behind. */
#define NET_PROXY_MS 10000
/* How long and how many idle connections wait for another request to the same service. */
#define NET_KEEP_MS 30000
#define NET_KEEP_MAX 4
/* A kept connection that closes this soon after a request was sent had already been given up by the server. */
#define NET_STALE_MS 5000
/* A connection that could not be opened within this time is reported as lost rather than as unsent. */
#define NET_RETRY_MS 5000
/* Number of an "error" event. Unsent: the network failed quickly, before any byte of the request left.
 * Lost: the connection broke or expired, possibly after the service received the request. */
#define NET_UNSENT 1
#define NET_LOST 2
/* Received bytes that may wait for the reader before a worker pauses. */
#define NET_BACKLOG (8 * 1024 * 1024)

/* PEM certificate bundle generated at build time from the pinned Mozilla CA list, NUL-terminated. */
extern const char yaca_ca_bundle[];
/* Byte length of yaca_ca_bundle including its terminating NUL, as mbedtls_x509_crt_parse requires. */
extern const size_t yaca_ca_bundle_size;

/* @struct http_job Single HTTP request owned by its worker thread.
 * @field id int Public request id reported to Lua.
 * @field host char* Target host name used for DNS, SNI and certificate checks.
 * @field port int Target TCP port.
 * @field tls int Non-zero for HTTPS.
 * @field proxy_host char* HTTP proxy host for CONNECT tunnelling, or NULL.
 * @field proxy_port int HTTP proxy port.
 * @field proxy_auth char* Base64 credentials for the tunnel, or NULL.
 * @field proxy_kind char[8] Proxy protocol: http, https or socks5.
 * @field proxy_user char* User name for a SOCKS proxy, or NULL.
 * @field proxy_pass char* Password for a SOCKS5 proxy, or NULL.
 * @field automatic int Non-zero to take the proxy from the settings of Windows. The worker then fills in both fields above.
 * @field deserted int Non-zero when that proxy did not answer and the service was tried directly.
 * @field request char* Complete request bytes (line, headers and body) built by Lua.
 * @field request_size size_t Byte length of request.
 * @field timeout_ms int Milliseconds without data after which an open connection is given up.
 * @field connect_ms int Milliseconds for reaching the service: all its addresses together, then each wait of a handshake.
 * @field keep int Non-zero when the connection may serve a later request to the same service.
 * @field cancelled LONG Set to 1 when Lua cancels the request.
 * @field next struct_http_job* Next job in the active list.
 */
typedef struct http_job {
  int id;
  char *host;
  int port;
  int tls;
  char *proxy_host;
  int proxy_port;
  char *proxy_auth;
  char proxy_kind[8];
  char *proxy_user;
  char *proxy_pass;
  int automatic;
  int deserted;
  char *request;
  size_t request_size;
  int timeout_ms;
  int connect_ms;
  int keep;
  volatile LONG cancelled;
  struct http_job *next;
} http_job;

/* @struct tls_layer One TLS session in the chain of a connection. Layer 0 talks to the socket, or to the plain proxy
 * socket; a second layer talks through layer 0 (an HTTPS proxy) to the target server.
 * @field owner struct_http_conn* Connection that owns this layer.
 * @field index int Position in the TLS chain, zero for the socket layer.
 * @field active int Non-zero when this layer owns an initialized Mbed TLS session.
 * @field ready int Non-zero after the handshake and certificate checks succeeded.
 * @field session mbedtls_ssl_context Mbed TLS connection state.
 * @field config mbedtls_ssl_config TLS configuration and trusted roots.
 * @field entropy mbedtls_entropy_context Entropy source for the handshake.
 * @field drbg mbedtls_ctr_drbg_context Random generator for the handshake.
 */
typedef struct tls_layer {
  struct http_conn *owner;
  int index;
  int active;
  int ready;
  mbedtls_ssl_context session;
  mbedtls_ssl_config config;
  mbedtls_entropy_context entropy;
  mbedtls_ctr_drbg_context drbg;
} tls_layer;

/* @struct http_conn Buffered connection used by one worker thread.
 * @field job http_job* Request that owns this connection, or NULL while it is idle.
 * @field socket SOCKET Connected socket, or INVALID_SOCKET.
 * @field layers tls_layer[2] TLS sessions from the socket (0) to the request (layer_count - 1).
 * @field layer_count int Number of active TLS layers, 0 for a plain connection.
 * @field buffer char[NET_BUFFER] Received bytes not yet consumed.
 * @field start size_t Offset of the first unconsumed byte.
 * @field end size_t Offset after the last received byte.
 * @field patience int Milliseconds that one wait may take in the present phase of the request.
 * @field local int Non-zero when the socket leads to this computer or into the local network.
 * @field answered int Non-zero once the current request received a byte.
 * @field lost int Non-zero when the peer closed or reset the connection, or stopped responding.
 * @field transient int NET_UNSENT or NET_LOST after a network failure worth another attempt, otherwise 0.
 * @field persistent int Non-zero when the response left the connection ready for another request.
 * @field route char* Copy of the service address this connection belongs to.
 * @field wake HANDLE Signalled when an idle connection receives another job.
 * @field since DWORD Tick count when the connection became idle.
 * @field next struct_http_conn* Next idle connection.
 * @field error char[640] Last failure description for the "error" event.
 */
typedef struct http_conn {
  http_job *job;
  SOCKET socket;
  tls_layer layers[2];
  int layer_count;
  char buffer[NET_BUFFER];
  size_t start;
  size_t end;
  int patience;
  int local;
  int answered;
  int lost;
  int transient;
  int persistent;
  char *route;
  HANDLE wake;
  DWORD since;
  struct http_conn *next;
  char error[640];
} http_conn;

/* This build of Mbed TLS shares PSA state. Serialize library calls, never socket waits. */
static CRITICAL_SECTION g_tls_lock;
static CRITICAL_SECTION g_jobs_lock;
static int g_net_ready;
static int g_net_failed;
static mbedtls_x509_crt g_ca;
static http_job *g_jobs;
/* Idle connections, guarded by g_jobs_lock together with the active list. */
static http_conn *g_idle;
static int g_next_http_id = 1;

/* Signature of yaca_windows_trusts.
 * @param chain const_mbedtls_x509_crt* Certificates as sent by a server.
 * @return int result Nonzero for a trusted chain.
 */
typedef int (*judge_fn)(const mbedtls_x509_crt *chain);

/* Judges an issuer that is not in g_ca. */
static judge_fn g_judge = yaca_windows_trusts;

/* Initializes Winsock, PSA crypto and the shared CA chain once.
 * @param none No arguments.
 * @return int result 1 when the network stack is usable, 0 otherwise.
 * @effect Starts Winsock and parses the embedded certificate bundle.
 */
static int net_init(void)
{
  WSADATA data;
  if (g_net_ready) return !g_net_failed;
  g_net_ready = 1;
  yaca_proxy_prepare();
  InitializeCriticalSection(&g_tls_lock);
  InitializeCriticalSection(&g_jobs_lock);
  if (WSAStartup(MAKEWORD(2, 2), &data) != 0) {
    g_net_failed = 1;
    return 0;
  }
  if (psa_crypto_init() != PSA_SUCCESS) {
    g_net_failed = 1;
    return 0;
  }
  mbedtls_x509_crt_init(&g_ca);
  if (mbedtls_x509_crt_parse(&g_ca, (const unsigned char *)yaca_ca_bundle, yaca_ca_bundle_size) < 0) {
    g_net_failed = 1;
    return 0;
  }
  return 1;
}

/* Replaces the authorities known to the program and the judgement of Windows. Only the test host calls this.
 * @param pem const_char* Certificates in PEM form, an empty text for none, or NULL for the built-in list.
 * @param judge FARPROC Function with the signature judge_fn, or NULL for Windows.
 * @return void result No value.
 * @effect Applies to every later connection. No request may be running.
 */
void yaca_net_authorities(const char *pem, FARPROC judge)
{
  if (!net_init()) return;
  mbedtls_x509_crt_free(&g_ca);
  mbedtls_x509_crt_init(&g_ca);
  if (!pem) mbedtls_x509_crt_parse(&g_ca, (const unsigned char *)yaca_ca_bundle, yaca_ca_bundle_size);
  else if (*pem) mbedtls_x509_crt_parse(&g_ca, (const unsigned char *)pem, strlen(pem) + 1);
  g_judge = judge ? (judge_fn)(void *)judge : yaca_windows_trusts;
}

/* Releases every allocation owned by a job.
 * @param job http_job* Job to free; NULL is ignored.
 * @return void result The pointer is invalid afterwards.
 */
static void job_free(http_job *job)
{
  if (job == NULL) return;
  free(job->host);
  free(job->proxy_host);
  free(job->proxy_auth);
  free(job->proxy_user);
  free(job->proxy_pass);
  free(job->request);
  free(job);
}

/* Records a formatted failure on the connection.
 * @param conn http_conn* Connection receiving the message.
 * @param what const_char* Operation that failed.
 * @param code int Library or Winsock error code; 0 when not applicable.
 * @return int result Always -1 so callers can return it directly.
 */
static int conn_fail(http_conn *conn, const char *what, int code)
{
  if (conn->job->cancelled) {
    snprintf(conn->error, sizeof(conn->error), "cancelled");
  } else if (code < 0) {
    char detail[160];
    mbedtls_strerror(code, detail, sizeof(detail));
    snprintf(conn->error, sizeof(conn->error), "%s: %s (-0x%04x)", what, detail, (unsigned)-code);
  } else if (code > 0) {
    snprintf(conn->error, sizeof(conn->error), "%s (socket error %d)", what, code);
  } else {
    snprintf(conn->error, sizeof(conn->error), "%s", what);
  }
  return -1;
}

/* Records an operation that ran out of time. The connection cannot be used again.
 * @param conn http_conn* Connection receiving the message.
 * @param what const_char* Description of the expired wait.
 * @return int result Always -1 so callers can return it directly.
 * @effect Marks the connection as lost.
 */
static int conn_expire(http_conn *conn, const char *what)
{
  conn->lost = 1;
  return conn_fail(conn, what, 0);
}

/* Waits until the socket is readable or writable, honouring cancellation and a millisecond budget.
 * @param conn http_conn* Connection whose socket is polled.
 * @param write int Non-zero to wait for writability instead of readability.
 * @param limit_ms int Maximum milliseconds to wait; non-positive uses conn->patience.
 * @return int result 1 when ready, 0 on timeout or cancellation, -1 on a select failure.
 */
static int conn_wait_budget(http_conn *conn, int write, int limit_ms)
{
  int budget = limit_ms > 0 ? limit_ms : conn->patience;
  int waited = 0;
  while (!conn->job->cancelled) {
    fd_set set, exceptions;
    struct timeval slice;
    int ready;
    int step = budget - waited;
    if (step > NET_SLICE_MS) step = NET_SLICE_MS;
    FD_ZERO(&set);
    FD_SET(conn->socket, &set);
    exceptions = set;
    slice.tv_sec = step / 1000;
    slice.tv_usec = (step % 1000) * 1000;
    ready = select(0, write ? NULL : &set, write ? &set : NULL, write ? &exceptions : NULL, &slice);
    if (ready > 0) return 1;
    if (ready < 0) return -1;
    waited += step;
    if (waited >= budget) return 0;
  }
  return 0;
}

/* Waits until the socket is readable or writable, honouring cancellation and the limit of the present phase.
 * @param conn http_conn* Connection whose socket is polled.
 * @param write int Non-zero to wait for writability instead of readability.
 * @return int result 1 when ready, 0 on timeout or cancellation, -1 on a select failure.
 */
static int conn_wait(http_conn *conn, int write)
{
  return conn_wait_budget(conn, write, 0);
}

/* Nonblocking receive callback for both plain sockets and Mbed TLS.
 * @param context void* The http_conn owning the socket.
 * @param buffer unsigned_char* Destination for received bytes.
 * @param length size_t Maximum number of bytes to receive.
 * @return int result Bytes received, 0 at end of stream, or a negative Mbed TLS error.
 */
static int bio_recv(void *context, unsigned char *buffer, size_t length)
{
  http_conn *conn = (http_conn *)context;
  int got;
  if (conn->job != NULL && conn->job->cancelled) return MBEDTLS_ERR_SSL_TIMEOUT;
  got = recv(conn->socket, (char *)buffer, (int)(length > 0x7fffffff ? 0x7fffffff : length), 0);
  if (got < 0) return WSAGetLastError() == WSAEWOULDBLOCK ? MBEDTLS_ERR_SSL_WANT_READ : MBEDTLS_ERR_NET_RECV_FAILED;
  return got;
}

/* Nonblocking send callback for both plain sockets and Mbed TLS.
 * @param context void* The http_conn owning the socket.
 * @param buffer const_unsigned_char* Bytes to send.
 * @param length size_t Number of bytes offered.
 * @return int result Bytes sent, or a negative Mbed TLS error.
 */
static int bio_send(void *context, const unsigned char *buffer, size_t length)
{
  http_conn *conn = (http_conn *)context;
  int sent;
  if (conn->job != NULL && conn->job->cancelled) return MBEDTLS_ERR_SSL_TIMEOUT;
  sent = send(conn->socket, (const char *)buffer, (int)(length > 0x7fffffff ? 0x7fffffff : length), 0);
  if (sent < 0) return WSAGetLastError() == WSAEWOULDBLOCK ? MBEDTLS_ERR_SSL_WANT_WRITE : MBEDTLS_ERR_NET_SEND_FAILED;
  return sent;
}

/* Sends from a TLS layer to the layer below it, or to the socket for layer 0. The caller holds g_tls_lock.
 * @param context void* The tls_layer sending the bytes.
 * @param buffer const_unsigned_char* Bytes to send.
 * @param length size_t Number of bytes to send.
 * @return int result Bytes sent, or a negative Mbed TLS error.
 */
static int layer_send(void *context, const unsigned char *buffer, size_t length)
{
  tls_layer *layer = (tls_layer *)context;
  int sent;
  if (layer->index == 0) return bio_send(layer->owner, buffer, length);
  sent = mbedtls_ssl_write(&layer->owner->layers[layer->index - 1].session, buffer, length);
  return sent;
}

/* Receives for a TLS layer from the layer below it, or from the socket for layer 0. The caller holds g_tls_lock.
 * @param context void* The tls_layer receiving the bytes.
 * @param buffer unsigned_char* Destination for received bytes.
 * @param length size_t Maximum number of bytes to read.
 * @return int result Bytes read, zero on close, or a negative Mbed TLS error.
 */
static int layer_recv(void *context, unsigned char *buffer, size_t length)
{
  tls_layer *layer = (tls_layer *)context;
  int got;
  if (layer->index == 0) return bio_recv(layer->owner, buffer, length);
  for (;;) {
    got = mbedtls_ssl_read(&layer->owner->layers[layer->index - 1].session, buffer, length);
#ifdef MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET
    if (got == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET) continue;
#endif
    if (got == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) return 0;
    return got;
  }
}

/* Sends every byte over TLS when active, otherwise over the plain socket.
 * @param conn http_conn* Connected connection.
 * @param data const_char* Bytes to send.
 * @param size size_t Number of bytes.
 * @return int result 0 on success, -1 with conn->error set on failure.
 */
static int conn_write(http_conn *conn, const char *data, size_t size)
{
  tls_layer *top = conn->layer_count ? &conn->layers[conn->layer_count - 1] : NULL;
  while (size > 0) {
    int sent;
    if (top != NULL) {
      EnterCriticalSection(&g_tls_lock);
      sent = mbedtls_ssl_write(&top->session, (const unsigned char *)data, size);
      LeaveCriticalSection(&g_tls_lock);
    } else sent = bio_send(conn, (const unsigned char *)data, size);
    if (sent == MBEDTLS_ERR_SSL_WANT_READ || sent == MBEDTLS_ERR_SSL_WANT_WRITE) {
      if (conn_wait(conn, sent == MBEDTLS_ERR_SSL_WANT_WRITE) <= 0)
        return conn_expire(conn, "timed out sending the request");
      continue;
    }
    if (sent <= 0) {
      conn->lost = 1;
      return conn_fail(conn, "send", sent < 0 ? sent : 0);
    }
    data += sent;
    size -= (size_t)sent;
  }
  return 0;
}

/* Receives more bytes into the connection buffer.
 * @param conn http_conn* Connected connection.
 * @return int result Bytes added, 0 at end of stream, -1 with conn->error set on failure.
 */
static int conn_fill(http_conn *conn)
{
  tls_layer *top = conn->layer_count ? &conn->layers[conn->layer_count - 1] : NULL;
  int got;
  if (conn->start == conn->end) conn->start = conn->end = 0;
  if (conn->end == NET_BUFFER) {
    if (conn->start == 0) return conn_fail(conn, "response line too long", 0);
    memmove(conn->buffer, conn->buffer + conn->start, conn->end - conn->start);
    conn->end -= conn->start;
    conn->start = 0;
  }
  for (;;) {
    if (top != NULL) {
      EnterCriticalSection(&g_tls_lock);
      got = mbedtls_ssl_read(&top->session, (unsigned char *)conn->buffer + conn->end, NET_BUFFER - conn->end);
      LeaveCriticalSection(&g_tls_lock);
    } else got = bio_recv(conn, (unsigned char *)conn->buffer + conn->end, NET_BUFFER - conn->end);
    if (got == MBEDTLS_ERR_SSL_WANT_READ || got == MBEDTLS_ERR_SSL_WANT_WRITE) {
      if (conn_wait(conn, got == MBEDTLS_ERR_SSL_WANT_WRITE) <= 0)
        return conn_expire(conn, "timed out waiting for the server");
      continue;
    }
#ifdef MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET
    if (got == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET) continue;
#endif
    break;
  }
  if (got == MBEDTLS_ERR_SSL_TIMEOUT) return conn_expire(conn, "timed out waiting for the server");
  if (got <= 0) conn->lost = 1;
  if (got == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY || got == 0) return 0;
  if (got < 0) return conn_fail(conn, "receive", got);
  conn->answered = 1;
  conn->end += (size_t)got;
  return got;
}

/* Finds a CRLF-terminated line in the unconsumed buffer, receiving more bytes as needed.
 * @param conn http_conn* Connected connection.
 * @param line_end size_t* Receives the offset of the CR that ends the line.
 * @return int result 1 when a line is available, 0 at end of stream, -1 on failure.
 */
static int conn_line(http_conn *conn, size_t *line_end)
{
  for (;;) {
    size_t index;
    for (index = conn->start; index + 1 < conn->end; index++) {
      if (conn->buffer[index] == '\r' && conn->buffer[index + 1] == '\n') {
        *line_end = index;
        return 1;
      }
    }
    {
      int got = conn_fill(conn);
      if (got <= 0) return got;
    }
  }
}

/* WSAIoctl, looked up at run time so that the import list stays as it is.
 * @param socket SOCKET Socket to change.
 * @param code DWORD Control code.
 * @param input void* Input structure.
 * @param input_size DWORD Bytes of input.
 * @param output void* Output buffer, or NULL.
 * @param output_size DWORD Bytes of output.
 * @param returned DWORD* Receives the number of output bytes.
 * @param overlapped void* NULL for a synchronous call.
 * @param routine void* NULL for a synchronous call.
 * @return int result 0 on success.
 */
typedef int (WINAPI *socket_control_fn)(SOCKET socket, DWORD code, void *input, DWORD input_size, void *output,
                                        DWORD output_size, DWORD *returned, void *overlapped, void *routine);

/* Lets Windows probe a silent connection. A model may think for minutes without sending a byte, while a peer that is
 * gone, for example after Wi-Fi was lost, would otherwise be noticed only when the whole wait has expired.
 * @param handle SOCKET Connected socket.
 * @return void result
 * @effect Probes after 30 seconds of silence and then every 3 seconds. Windows gives up after 5 to 10 lost probes and
 * the pending receive fails. A system that refuses the setting keeps the plain wait.
 */
static void conn_probe(SOCKET handle)
{
  socket_control_fn control = (socket_control_fn)(void *)GetProcAddress(GetModuleHandleW(L"ws2_32.dll"), "WSAIoctl");
  struct tcp_keepalive probe = {1, 30000, 3000};
  DWORD written = 0;
  if (control) control(handle, SIO_KEEPALIVE_VALS, &probe, sizeof(probe), NULL, 0, &written, NULL, NULL);
}

/* Releases the socket and TLS state, leaving the connection object ready to connect again.
 * @param conn http_conn* Connection owned by the calling worker, active or idle.
 * @return void result No value.
 * @effect Sends a TLS close notification when a session was established.
 */
static void conn_close(http_conn *conn)
{
  if (conn->layer_count) {
    int top = conn->layer_count - 1;
    EnterCriticalSection(&g_tls_lock);
    if (conn->layers[top].ready) mbedtls_ssl_close_notify(&conn->layers[top].session);
    for (int i = top; i >= 0; --i) {
      tls_layer *layer = &conn->layers[i];
      mbedtls_ssl_free(&layer->session);
      mbedtls_ssl_config_free(&layer->config);
      mbedtls_ctr_drbg_free(&layer->drbg);
      mbedtls_entropy_free(&layer->entropy);
      layer->active = layer->ready = 0;
    }
    LeaveCriticalSection(&g_tls_lock);
  }
  conn->layer_count = 0;
  if (conn->socket != INVALID_SOCKET) closesocket(conn->socket);
  conn->socket = INVALID_SOCKET;
  conn->start = conn->end = 0;
}

/* Tells whether an address is on this computer or in the local network.
 * @param address const_struct_sockaddr* IPv4 or IPv6 address.
 * @return int result Nonzero for loopback, private and link-local addresses.
 */
static int within_reach(const struct sockaddr *address)
{
  static const unsigned char own[16] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1};
  const unsigned char *a = (const unsigned char *)&((const struct sockaddr_in *)address)->sin_addr;
  const unsigned char *b = (const unsigned char *)&((const struct sockaddr_in6 *)address)->sin6_addr;
  if (address->sa_family == AF_INET) return a[0] == 127 || a[0] == 10 || (a[0] == 172 && a[1] >= 16 && a[1] <= 31)
    || (a[0] == 192 && a[1] == 168) || (a[0] == 169 && a[1] == 254);
  return address->sa_family == AF_INET6
    && ((b[0] & 0xfe) == 0xfc || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) || !memcmp(b, own, 16));
}

/* Resolves a host synchronously, then tries each address with a bounded socket wait. An address leaves half of the
 * remaining time to those that follow, so that a silent one does not hide a working one.
 * @param conn http_conn* Connection receiving the socket.
 * @param host const_char* Host name or address literal.
 * @param port int TCP port.
 * @param limit_ms int Milliseconds for all addresses together.
 * @return int result 0 on success, -1 with conn->error set on failure.
 */
static int conn_connect(http_conn *conn, const char *host, int port, int limit_ms)
{
  struct addrinfo hints, *list = NULL, *item;
  HMODULE winsock = GetModuleHandleW(L"ws2_32.dll");
  LPFN_GETADDRINFO lookup = (LPFN_GETADDRINFO)(void *)GetProcAddress(winsock, "getaddrinfo");
  LPFN_FREEADDRINFO release = (LPFN_FREEADDRINFO)(void *)GetProcAddress(winsock, "freeaddrinfo");
  struct sockaddr_in addresses[16];
  struct addrinfo records[16];
  char service[16];
  int status, last_error = 0, left = 0;
  memset(&hints, 0, sizeof(hints));
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  hints.ai_protocol = IPPROTO_TCP;
  snprintf(service, sizeof(service), "%d", port);
  if (lookup && release) status = lookup(host, service, &hints, &list);
  else {
    /* Windows 2000 supplies IPv4 gethostbyname. Copy its thread-local result before connecting. */
    release = NULL;
    struct hostent *entry = gethostbyname(host);
    status = entry ? WSAHOST_NOT_FOUND : WSAGetLastError();
    if (entry && entry->h_addrtype == AF_INET && entry->h_length == 4) {
      memset(records, 0, sizeof(records));
      memset(addresses, 0, sizeof(addresses));
      for (int i = 0; i < 16 && entry->h_addr_list[i]; ++i) {
        addresses[i].sin_family = AF_INET;
        addresses[i].sin_port = htons((u_short)port);
        memcpy(&addresses[i].sin_addr, entry->h_addr_list[i], 4);
        records[i].ai_family = AF_INET;
        records[i].ai_socktype = SOCK_STREAM;
        records[i].ai_protocol = IPPROTO_TCP;
        records[i].ai_addr = (struct sockaddr *)&addresses[i];
        records[i].ai_addrlen = sizeof(addresses[i]);
        if (i) records[i - 1].ai_next = &records[i];
        list = records;
        status = 0;
      }
    }
  }
  if (status != 0) {
    if (conn->job->cancelled) return conn_fail(conn, "cancelled", 0);
    snprintf(conn->error, sizeof(conn->error), "cannot resolve %s (error %d)", host, status);
    conn->transient = NET_UNSENT;
    return -1;
  }
  DWORD began = GetTickCount();
  for (item = list; item != NULL; item = item->ai_next) ++left;
  for (item = list; item != NULL && !conn->job->cancelled; item = item->ai_next) {
    DWORD elapsed = GetTickCount() - began;
    int remaining = limit_ms - (int)elapsed;
    if (remaining <= 0) {
      last_error = WSAETIMEDOUT;
      break;
    }
    /* Windows repeats a lost connection request after three seconds. Leave time for that repetition. */
    if (--left > 0 && remaining > 4000) remaining = remaining / 2 > 4000 ? remaining / 2 : 4000;
    u_long nonblocking = 1;
    SOCKET handle = socket(item->ai_family, item->ai_socktype, item->ai_protocol);
    if (handle == INVALID_SOCKET) {
      last_error = WSAGetLastError();
      continue;
    }
    if (ioctlsocket(handle, FIONBIO, &nonblocking) == SOCKET_ERROR) {
      last_error = WSAGetLastError();
      closesocket(handle);
      continue;
    }
    conn->socket = handle;
    status = connect(handle, item->ai_addr, (int)item->ai_addrlen);
    last_error = status == 0 ? 0 : WSAGetLastError();
    if (last_error == WSAEWOULDBLOCK) {
      int error_size = sizeof(last_error);
      int ready = conn_wait_budget(conn, 1, remaining);
      if (ready == 0) last_error = WSAETIMEDOUT;
      else if (ready < 0 || getsockopt(handle, SOL_SOCKET, SO_ERROR, (char *)&last_error, &error_size) != 0)
        last_error = WSAGetLastError();
    }
    if (last_error == 0) {
      /* The request follows the last handshake message at once. Do not hold its tail for an acknowledgement. */
      int immediate = 1;
      setsockopt(handle, IPPROTO_TCP, TCP_NODELAY, (const char *)&immediate, sizeof(immediate));
      conn_probe(handle);
      conn->local = within_reach(item->ai_addr);
      if (release) release(list);
      return 0;
    }
    conn->socket = INVALID_SOCKET;
    closesocket(handle);
  }
  if (release) release(list);
  conn->transient = NET_UNSENT;
  return conn_fail(conn, "cannot connect", last_error);
}

/* Finds the blank line ending a response head that starts at conn->start, receiving more bytes as needed.
 * @param conn http_conn* Connected connection; conn->start must point at the status line.
 * @param head_end size_t* Receives the offset of the CRLFCRLF terminator, valid until the next fill.
 * @return int result 1 when the head is complete, 0 at end of stream, -1 on failure.
 */
static int conn_head(http_conn *conn, size_t *head_end)
{
  for (;;) {
    size_t index;
    int got;
    for (index = conn->start; index + 3 < conn->end; index++) {
      if (memcmp(conn->buffer + index, "\r\n\r\n", 4) == 0) {
        *head_end = index;
        return 1;
      }
    }
    got = conn_fill(conn);
    if (got <= 0) return got;
  }
}

/* Finds a header case-insensitively and copies its value without surrounding spaces and tabs.
 * @param headers const_char* NUL-terminated header block without the status line.
 * @param name const_char* Header name followed by a colon, such as "content-length:".
 * @param out char* Buffer receiving the value.
 * @param size size_t Capacity of out.
 * @return int result 1 when found, 0 otherwise.
 */
static int header_value(const char *headers, const char *name, char *out, size_t size)
{
  size_t name_length = strlen(name);
  const char *line = headers;
  while (*line) {
    const char *next = strstr(line, "\r\n");
    size_t length = next != NULL ? (size_t)(next - line) : strlen(line);
    if (length >= name_length && _strnicmp(line, name, name_length) == 0) {
      const char *value = line + name_length;
      size_t value_length = length - name_length;
      while (value_length > 0 && (*value == ' ' || *value == '\t')) {
        value++;
        value_length--;
      }
      while (value_length && (value[value_length - 1] == ' ' || value[value_length - 1] == '\t')) value_length--;
      if (value_length >= size) value_length = size - 1;
      memcpy(out, value, value_length);
      out[value_length] = 0;
      return 1;
    }
    if (next == NULL) break;
    line = next + 2;
  }
  return 0;
}

/* Tells whether a response leaves its connection open for another request.
 * @param line const_char* Status line at the start of the response head.
 * @param headers const_char* NUL-terminated header block.
 * @return int result Non-zero for HTTP/1.1 without a "close" option.
 */
static int stays_open(const char *line, const char *headers)
{
  char value[64];
  if (strncmp(line, "HTTP/1.1", 8) != 0) return 0;
  if (!header_value(headers, "connection:", value, sizeof(value))) return 1;
  for (const char *part = value; *part; ++part) if (_strnicmp(part, "close", 5) == 0) return 0;
  return 1;
}

/* Sends one CONNECT request to a proxy and reads the head of its answer.
 * @param conn http_conn* Connection to the proxy.
 * @param scheme const_char* Way of signing in, or NULL.
 * @param token const_char* Credentials for it.
 * @param head_end size_t* Receives the offset of the blank line behind the head.
 * @return int result HTTP status, 0 for an answer without one, or -1 with conn->error set.
 */
static int conn_ask(http_conn *conn, const char *scheme, const char *token, size_t *head_end)
{
  const char *open = strchr(conn->job->host, ':') ? "[" : "", *close = *open ? "]" : "", *status;
  size_t room = 400 + 2 * strlen(conn->job->host) + (scheme ? strlen(token) : 0);
  char *request = malloc(room);
  int got;
  if (!request) return conn_fail(conn, "out of memory", 0);
  snprintf(request, room, "CONNECT %s%s%s:%d HTTP/1.1\r\nHost: %s%s%s:%d\r\nProxy-Connection: keep-alive\r\n%s%s%s%s%s\r\n",
           open, conn->job->host, close, conn->job->port, open, conn->job->host, close, conn->job->port,
           scheme ? "Proxy-Authorization: " : "", scheme ? scheme : "", scheme ? " " : "", scheme ? token : "", scheme ? "\r\n" : "");
  got = conn_write(conn, request, strlen(request));
  free(request);
  if (got != 0) return -1;
  got = conn_head(conn, head_end);
  if (got <= 0) conn->transient = NET_UNSENT;
  if (got < 0) return -1;
  if (got == 0) return conn_fail(conn, "proxy closed the connection", 0);
  status = conn->buffer + conn->start + 9;
  if (*head_end - conn->start < 12) return 0;
  return isdigit((unsigned char)status[0]) && isdigit((unsigned char)status[1]) && isdigit((unsigned char)status[2])
    ? (status[0] - '0') * 100 + (status[1] - '0') * 10 + status[2] - '0' : 0;
}

/* Looks for a way of signing in among those that a proxy offers.
 * @param headers const_char* NUL-terminated header block.
 * @param scheme const_char* Negotiate or NTLM.
 * @return char* token Message of the proxy to be released with free, empty when it only names the scheme, or NULL when it
 * does not offer it.
 */
static char *offered(const char *headers, const char *scheme)
{
  static const char name[] = "proxy-authenticate:";
  size_t length = strlen(scheme);
  for (const char *line = headers; line && *line; line = strstr(line, "\r\n") ? strstr(line, "\r\n") + 2 : NULL) {
    if (_strnicmp(line, name, sizeof(name) - 1) != 0) continue;
    for (const char *part = line + sizeof(name) - 1; part; part = strpbrk(part, ",\r")) {
      if (*part == '\r') break;
      while (*part == ',' || *part == ' ' || *part == '\t') ++part;
      if (_strnicmp(part, scheme, length) != 0 || (part[length] && !strchr(" ,\r", part[length]))) continue;
      part += length;
      while (*part == ' ') ++part;
      size_t size = strcspn(part, " ,\r");
      char *token = malloc(size + 1);
      if (token) {
        memcpy(token, part, size);
        token[size] = 0;
      }
      return token;
    }
  }
  return NULL;
}

/* Passes over the body of a refusal, so that the next request can use the same connection.
 * @param conn http_conn* Connection whose refusal is NUL-terminated at head_end.
 * @param headers const_char* Header block of the refusal.
 * @param head_end size_t Offset behind the head.
 * @return int result Nonzero when the connection can be used again.
 */
static int conn_settle(http_conn *conn, const char *headers, size_t head_end)
{
  char value[64];
  long long left;
  int kept = strncmp(conn->buffer + conn->start, "HTTP/1.1", 8) == 0;
  for (int i = 0; i < 2; ++i)
    if (header_value(headers, i ? "connection:" : "proxy-connection:", value, sizeof(value)))
      kept = !_strnicmp(value, "keep-alive", 10) || (kept && _strnicmp(value, "close", 5) != 0);
  if (!kept || !header_value(headers, "content-length:", value, sizeof(value))) return 0;
  left = strtol(value, NULL, 10);
  if (left < 0 || left > 1024 * 1024) return 0;
  conn->start = head_end + 4;
  while (left > 0) {
    size_t have = conn->end - conn->start;
    if (have == 0 && conn_fill(conn) <= 0) return 0;
    if (have > (size_t)left) have = (size_t)left;
    conn->start += have;
    left -= (long long)have;
  }
  return 1;
}

/* Signs in to a proxy with the Windows account in use. All messages of a login travel over one connection.
 * @param conn http_conn* Connection on which the proxy has asked for a login.
 * @param head_end size_t* Offset of the blank line behind its answer, renewed with each answer.
 * @return int result Last HTTP status, 407 when no login succeeded, or -1 with conn->error set.
 * @effect May open a new connection to the proxy.
 */
static int conn_login(http_conn *conn, size_t *head_end)
{
  static const char *const schemes[2] = {"Negotiate", "NTLM"};
  char *headers, *first[2] = {NULL, NULL};
  int status = 407, usable;
  /* The end comes first. An answer without any header has no line break before it, and its body is not to be read. */
  conn->buffer[*head_end] = 0;
  headers = strstr(conn->buffer + conn->start, "\r\n");
  headers = headers ? headers + 2 : conn->buffer + *head_end;
  for (int i = 0; i < 2; ++i) first[i] = offered(headers, schemes[i]);
  usable = (first[0] || first[1]) && conn_settle(conn, headers, *head_end);
  snprintf(conn->error, sizeof(conn->error), "proxy asks for a name and a password (HTTP 407)");
  for (int i = 0; i < 2 && status == 407 && !conn->job->cancelled; ++i) {
    struct yaca_login *login = first[i] ? yaca_login_open(schemes[i], conn->job->proxy_host) : NULL;
    char *challenge = login ? _strdup("") : NULL;
    for (int round = 0; challenge && round < 6 && status == 407; ++round) {
      char *reply = yaca_login_step(login, challenge);
      free(challenge);
      challenge = NULL;
      if (reply && !usable && round == 0) {
        conn_close(conn);
        if (conn_connect(conn, conn->job->proxy_host, conn->job->proxy_port, conn->patience) != 0) status = -1;
        else usable = 1;
      }
      if (reply && usable && status == 407) {
        status = conn_ask(conn, schemes[i], reply, head_end);
        if (status == 407) {
          conn->buffer[*head_end] = 0;
          headers = strstr(conn->buffer + conn->start, "\r\n");
          headers = headers ? headers + 2 : conn->buffer + *head_end;
          challenge = offered(headers, schemes[i]);
          if (challenge && !*challenge) {
            free(challenge);
            challenge = NULL;
          }
          usable = conn_settle(conn, headers, *head_end);
          snprintf(conn->error, sizeof(conn->error), "proxy does not accept the Windows account in use (HTTP 407)");
        }
      }
      free(reply);
    }
    free(challenge);
    yaca_login_close(login);
  }
  free(first[0]);
  free(first[1]);
  return status;
}

/* Establishes an HTTP CONNECT tunnel through the configured proxy.
 * @param conn http_conn* Connection already connected to the proxy.
 * @return int result 0 when the proxy answered 2xx, -1 with conn->error set otherwise.
 * @effect Signs in with the Windows account when the proxy asks for it, the user has given no other name, and the proxy is
 * set in Windows or stands in the local network. A stranger must not learn about the account. Marks a proxy that restarts
 * or has lost its own connection as worth another attempt. A refusal is final.
 */
static int conn_tunnel(http_conn *conn)
{
  const char *auth = conn->job->proxy_auth;
  size_t head_end;
  int status = conn_ask(conn, auth ? "Basic" : NULL, auth, &head_end);
  if (status == 407 && !auth && (conn->job->automatic || conn->local)) {
    status = conn_login(conn, &head_end);
    if (status == 407) return conn->job->cancelled ? conn_fail(conn, "", 0) : -1;
  }
  if (status < 0) return -1;
  if (status < 200 || status > 299) {
    const char *line = conn->buffer + conn->start;
    const char *cr = (const char *)memchr(line, '\r', head_end - conn->start);
    size_t length = cr != NULL ? (size_t)(cr - line) : head_end - conn->start;
    snprintf(conn->error, sizeof(conn->error), "proxy refused the tunnel: %.*s",
             (int)(length < 180 ? length : 180), line);
    if (status >= 502 && status <= 504) conn->transient = NET_UNSENT;
    return -1;
  }
  /* Reject any unencrypted bytes smuggled after the CONNECT response before TLS begins. */
  if (head_end + 4 != conn->end) {
    conn->start = conn->end = 0;
    return conn_fail(conn, "unexpected data after proxy tunnel response", 0);
  }
  conn->start = conn->end = 0;
  return 0;
}

/* Reads an exact number of bytes from a connection during a SOCKS handshake.
 * @param conn http_conn* Connected proxy socket.
 * @param data unsigned_char* Destination, or NULL to discard the bytes.
 * @param size size_t Number of bytes to consume.
 * @return int result 0 on success, -1 with conn->error set on failure.
 */
static int socks_take(http_conn *conn, unsigned char *data, size_t size)
{
  while (size > 0) {
    size_t have;
    if (conn->start == conn->end) {
      int got = conn_fill(conn);
      if (got < 0) return -1;
      if (got == 0) {
        conn->transient = NET_UNSENT;
        return conn_fail(conn, "SOCKS proxy closed the connection", 0);
      }
    }
    have = conn->end - conn->start;
    if (have > size) have = size;
    if (data != NULL) {
      memcpy(data, conn->buffer + conn->start, have);
      data += have;
    }
    conn->start += have;
    size -= have;
  }
  return 0;
}

/* Parses an IPv4 or IPv6 literal for a SOCKS request, using getaddrinfo when Windows provides it.
 * @param host const_char* Host literal from the target URL.
 * @param out unsigned_char* Buffer that receives 4 IPv4 or 16 IPv6 bytes.
 * @param ipv6 int Non-zero to parse an IPv6 literal.
 * @return int result 1 when a numeric address was parsed, 0 otherwise.
 */
static int numeric_address(const char *host, unsigned char *out, int ipv6)
{
  HMODULE winsock = GetModuleHandleW(L"ws2_32.dll");
  LPFN_GETADDRINFO lookup = (LPFN_GETADDRINFO)(void *)GetProcAddress(winsock, "getaddrinfo");
  LPFN_FREEADDRINFO release = (LPFN_FREEADDRINFO)(void *)GetProcAddress(winsock, "freeaddrinfo");
  if (lookup && release) {
    struct addrinfo hints, *list = NULL;
    int ok = 0;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = ipv6 ? AF_INET6 : AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_flags = AI_NUMERICHOST;
    if (lookup(host, "0", &hints, &list) == 0 && list != NULL) {
      if (!ipv6 && list->ai_family == AF_INET && list->ai_addrlen >= sizeof(struct sockaddr_in)) {
        memcpy(out, &((struct sockaddr_in *)list->ai_addr)->sin_addr, 4);
        ok = 1;
      } else if (ipv6 && list->ai_family == AF_INET6 && list->ai_addrlen >= sizeof(struct sockaddr_in6)) {
        memcpy(out, &((struct sockaddr_in6 *)list->ai_addr)->sin6_addr, 16);
        ok = 1;
      }
    }
    if (list != NULL) release(list);
    if (ok || ipv6) return ok;
  }
  return 0;
}

/* Describes a SOCKS5 reply code for an error message.
 * @param reply int Reply code from the SOCKS5 server.
 * @return const_char* Short English description of the code.
 */
static const char *socks5_reason(int reply)
{
  switch (reply) {
    case 1: return "general failure";
    case 2: return "connection not allowed";
    case 3: return "network unreachable";
    case 4: return "host unreachable";
    case 5: return "connection refused";
    case 6: return "TTL expired";
    case 7: return "command not supported";
    case 8: return "address type not supported";
    default: return "unknown error";
  }
}

/* Establishes a SOCKS5 tunnel, with optional user name and password authentication.
 * @param conn http_conn* Connection already connected to the proxy.
 * @return int result 0 when the proxy accepted the target, -1 with conn->error set otherwise.
 */
static int socks5_open(http_conn *conn)
{
  const http_job *job = conn->job;
  const char *user = job->proxy_user, *pass = job->proxy_pass;
  int auth = user != NULL && *user != 0;
  unsigned char packet[520], reply[4], address[16], length;
  size_t ulen = auth ? strlen(user) : 0, plen = auth && pass ? strlen(pass) : 0, at;
  size_t skip;
  int code, ipv6 = strchr(job->host, ':') != NULL;
  if (ulen > 255 || plen > 255) return conn_fail(conn, "SOCKS5 credentials are too long", 0);
  packet[0] = 5;
  packet[1] = 1;
  packet[2] = auth ? 2 : 0;
  if ((code = conn_write(conn, (const char *)packet, 3)) != 0) return code;
  if (socks_take(conn, reply, 2) != 0) return -1;
  if (reply[0] != 5) return conn_fail(conn, "SOCKS5 proxy sent an invalid greeting", 0);
  if (reply[1] == 0xff) return conn_fail(conn, "SOCKS5 proxy accepts none of the offered authentication methods", 0);
  if (auth) {
    if (reply[1] != 2) return conn_fail(conn, "SOCKS5 proxy did not ask for the configured user name and password", 0);
    at = 0;
    packet[at++] = 1;
    packet[at++] = (unsigned char)ulen;
    memcpy(packet + at, user, ulen);
    at += ulen;
    packet[at++] = (unsigned char)plen;
    memcpy(packet + at, pass ? pass : "", plen);
    at += plen;
    if ((code = conn_write(conn, (const char *)packet, at)) != 0) return code;
    if (socks_take(conn, reply, 2) != 0) return -1;
    if (reply[0] != 1) return conn_fail(conn, "SOCKS5 proxy sent an invalid authentication reply", 0);
    if (reply[1] != 0) {
      snprintf(conn->error, sizeof(conn->error), "SOCKS5 proxy rejected the user name or password (reply %u)",
               (unsigned)reply[1]);
      return -1;
    }
  } else if (reply[1] != 0) {
    return conn_fail(conn, "SOCKS5 proxy requires user name and password authentication", 0);
  }
  memset(packet, 0, 4);
  packet[0] = 5;
  packet[1] = 1;
  packet[2] = 0;
  if (!ipv6 && numeric_address(job->host, address, 0)) {
    packet[3] = 1;
    memcpy(packet + 4, address, 4);
    at = 8;
  } else if (ipv6 && numeric_address(job->host, address, 1)) {
    packet[3] = 4;
    memcpy(packet + 4, address, 16);
    at = 20;
  } else if (ipv6) {
    return conn_fail(conn, "invalid IPv6 address for SOCKS5", 0);
  } else {
    size_t hlen = strlen(job->host);
    if (hlen > 255) return conn_fail(conn, "host name is too long for SOCKS5", 0);
    packet[3] = 3;
    packet[4] = (unsigned char)hlen;
    memcpy(packet + 5, job->host, hlen);
    at = 5 + hlen;
  }
  packet[at++] = (unsigned char)(job->port >> 8);
  packet[at++] = (unsigned char)(job->port & 255);
  if ((code = conn_write(conn, (const char *)packet, at)) != 0) return code;
  if (socks_take(conn, reply, sizeof(reply)) != 0) return -1;
  if (reply[0] != 5) return conn_fail(conn, "SOCKS5 proxy sent an invalid reply", 0);
  if (reply[1] != 0) {
    snprintf(conn->error, sizeof(conn->error), "SOCKS5 proxy could not reach the target: %s (reply %u)",
             socks5_reason(reply[1]), (unsigned)reply[1]);
    return -1;
  }
  if (reply[3] == 1) skip = 4 + 2;
  else if (reply[3] == 4) skip = 16 + 2;
  else if (reply[3] == 3) {
    if (socks_take(conn, &length, 1) != 0) return -1;
    skip = (size_t)length + 2;
  } else return conn_fail(conn, "SOCKS5 proxy sent an unknown address type", 0);
  if (socks_take(conn, NULL, skip) != 0) return -1;
  conn->start = conn->end = 0;
  return 0;
}

/* Delivers body bytes to Lua as one "data" event.
 * @param conn http_conn* Connection whose job id labels the event.
 * @param data const_char* Body bytes.
 * @param size size_t Number of bytes; nothing is sent for zero.
 * @return void result Queues an event.
 * @effect Waits while too much data has not been collected yet.
 */
static void emit_body(http_conn *conn, const char *data, size_t size)
{
  /* A download can arrive faster than it is written to a slow disk. */
  while (yaca_events_backlog() > NET_BACKLOG && !conn->job->cancelled) Sleep(10);
  if (size > 0) yaca_event_push("http", conn->job->id, "data", (long long)size, data, size);
}

/* Streams exactly count body bytes, or everything until end of stream when count is negative.
 * @param conn http_conn* Connection positioned at body bytes.
 * @param count long_long Number of bytes, or -1 to read until the peer closes.
 * @return int result 0 on success, -1 with conn->error set on failure.
 */
static int stream_body(http_conn *conn, long long count)
{
  while (count != 0) {
    size_t available = conn->end - conn->start;
    if (available == 0) {
      int got = conn_fill(conn);
      if (got < 0) return -1;
      if (got == 0) return count < 0 ? 0 : conn_fail(conn, "connection closed before the response ended", 0);
      continue;
    }
    if (count > 0 && (long long)available > count) available = (size_t)count;
    emit_body(conn, conn->buffer + conn->start, available);
    conn->start += available;
    if (count > 0) count -= (long long)available;
  }
  return 0;
}

/* Decodes a chunked transfer-encoded body and streams its payload.
 * @param conn http_conn* Connection positioned at the first chunk size line.
 * @return int result 0 on success, -1 with conn->error set on failure.
 */
static int stream_chunked(http_conn *conn)
{
  for (;;) {
    size_t line_end;
    long long size;
    char *end_of_number;
    int got = conn_line(conn, &line_end);
    if (got < 0) return -1;
    if (got == 0) return conn_fail(conn, "connection closed inside a chunk header", 0);
    conn->buffer[line_end] = 0;
    if (!isxdigit((unsigned char)conn->buffer[conn->start])) return conn_fail(conn, "malformed chunk size", 0);
    errno = 0;
    size = strtoll(conn->buffer + conn->start, &end_of_number, 16);
    while (*end_of_number == ' ' || *end_of_number == '\t') end_of_number++;
    if (errno == ERANGE || (*end_of_number && *end_of_number != ';')) return conn_fail(conn, "malformed chunk size", 0);
    conn->start = line_end + 2;
    if (size == 0) {
      for (;;) {
        int got = conn_line(conn, &line_end);
        if (got < 0) return -1;
        if (got == 0) return conn_fail(conn, "connection closed inside chunk trailers", 0);
        if (line_end == conn->start) {
          conn->start = line_end + 2;
          return 0;
        }
        conn->start = line_end + 2;
      }
    }
    if (stream_body(conn, size) != 0) return -1;
    got = conn_line(conn, &line_end);
    if (got < 0) return -1;
    if (got == 0) return conn_fail(conn, "connection closed after a chunk", 0);
    if (line_end != conn->start) return conn_fail(conn, "missing chunk terminator", 0);
    conn->start = line_end + 2;
  }
}

/* Reads the status line and headers, reports them, then streams the body. A reply to HEAD only describes one.
 * @param conn http_conn* Connection after the request was sent.
 * @return int result 0 on success, -1 with conn->error set on failure.
 * @effect Sets conn->persistent when a delimited response allows another request.
 */
static int read_response(http_conn *conn)
{
  size_t head_end;
  int status, open;
  char value[64];
  char *headers;
  for (;;) {
    int got = conn_head(conn, &head_end);
    if (got < 0) return -1;
    if (got == 0) return conn_fail(conn, "server closed the connection without a complete response head", 0);
    if (head_end - conn->start < 12 || strncmp(conn->buffer + conn->start, "HTTP/1.", 7) != 0) {
      return conn_fail(conn, "malformed status line", 0);
    }
    status = atoi(conn->buffer + conn->start + 9);
    if (status >= 100 && status < 200) {
      conn->start = head_end + 4; /* skip an interim response */
      continue;
    }
    break;
  }
  headers = (char *)malloc(head_end - conn->start + 3);
  if (headers == NULL) return conn_fail(conn, "out of memory", 0);
  memcpy(headers, conn->buffer + conn->start, head_end - conn->start);
  memcpy(headers + (head_end - conn->start), "\r\n", 3);
  conn->start = head_end + 4;
  yaca_event_push("http", conn->job->id, "head", status, headers, strlen(headers));
  open = stays_open(headers, headers);
  if (status == 204 || status == 304
      || (conn->job->request_size > 5 && memcmp(conn->job->request, "HEAD ", 5) == 0)) {
    free(headers);
    conn->persistent = open;
    return 0;
  }
  if (header_value(headers, "transfer-encoding:", value, sizeof(value)) && _stricmp(value, "identity") != 0) {
    free(headers);
    if (_stricmp(value, "chunked") != 0) return conn_fail(conn, "unsupported transfer encoding", 0);
    if (stream_chunked(conn) != 0) return -1;
    conn->persistent = open;
    return 0;
  }
  if (header_value(headers, "content-length:", value, sizeof(value))) {
    long long count;
    char *end;
    free(headers);
    errno = 0;
    count = strtoll(value, &end, 10);
    if (!isdigit((unsigned char)value[0]) || *end || errno == ERANGE)
      return conn_fail(conn, "invalid content length", 0);
    if (stream_body(conn, count) != 0) return -1;
    conn->persistent = open;
    return 0;
  }
  free(headers);
  return stream_body(conn, -1);
}

/* Prepares certificate-checked TLS settings for the target host.
 * @param conn http_conn* Connected connection without TLS state. The caller holds g_tls_lock.
 * @return int result 0 on success, -1 with conn->error set on failure.
 * @param layer tls_layer* Layer to initialize.
 * @param name const_char* Server name for SNI and certificate checks.
 * @effect Allocates the TLS objects released by conn_close.
 */
static int conn_configure(http_conn *conn, tls_layer *layer, const char *name)
{
  static const char personal[] = "yaca-http";
  int code;
  layer->owner = conn;
  layer->index = conn->layer_count++;
  layer->active = 1;
  layer->ready = 0;
  mbedtls_ssl_init(&layer->session);
  mbedtls_ssl_config_init(&layer->config);
  mbedtls_entropy_init(&layer->entropy);
  mbedtls_ctr_drbg_init(&layer->drbg);
  code = mbedtls_ctr_drbg_seed(&layer->drbg, mbedtls_entropy_func, &layer->entropy,
                               (const unsigned char *)personal, sizeof(personal) - 1);
  if (code != 0) return conn_fail(conn, "random generator", code);
  code = mbedtls_ssl_config_defaults(&layer->config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM,
                                     MBEDTLS_SSL_PRESET_DEFAULT);
  if (code != 0) return conn_fail(conn, "TLS configuration", code);
  /* The handshake runs to its end, and conn_judge decides before anything is sent. */
  mbedtls_ssl_conf_authmode(&layer->config, MBEDTLS_SSL_VERIFY_OPTIONAL);
  mbedtls_ssl_conf_ca_chain(&layer->config, &g_ca, NULL);
  mbedtls_ssl_conf_rng(&layer->config, mbedtls_ctr_drbg_random, &layer->drbg);
  code = mbedtls_ssl_setup(&layer->session, &layer->config);
  if (code != 0) return conn_fail(conn, "TLS setup", code);
  code = mbedtls_ssl_set_hostname(&layer->session, name);
  if (code != 0) return conn_fail(conn, "TLS host name", code);
  mbedtls_ssl_set_bio(&layer->session, layer, layer_send, layer_recv, NULL);
  return 0;
}

/* Accepts or refuses the certificate of a finished handshake. The name, the signatures and the keys have to pass the
 * check of the library in any case. An issuer it does not know, or an expired one, may be known to Windows.
 * @param conn http_conn* Connection after the handshake.
 * @param layer tls_layer* Layer whose certificate was received.
 * @return int result 0 for a trusted server, -1 with conn->error set otherwise.
 * @effect May ask Windows, outside the lock.
 */
static int conn_judge(http_conn *conn, tls_layer *layer)
{
  const uint32_t open = MBEDTLS_X509_BADCERT_NOT_TRUSTED | MBEDTLS_X509_BADCERT_EXPIRED;
  const mbedtls_x509_crt *chain = mbedtls_ssl_get_peer_cert(&layer->session);
  uint32_t flags = mbedtls_ssl_get_verify_result(&layer->session);
  char detail[240], issuer[160];
  int length, asked = chain && (flags & ~open) == 0;
  if (chain && flags == 0) return 0;
  if (asked && g_judge(chain)) return 0;
  length = mbedtls_x509_crt_verify_info(detail, sizeof(detail), "", chain ? flags : MBEDTLS_X509_BADCERT_MISSING);
  if (length < 0) detail[0] = 0;
  while (length > 0 && detail[length - 1] == '\n') detail[--length] = 0;
  for (char *c = detail; *c; ++c)
    if (*c == '\n') *c = ' ';
  snprintf(conn->error, sizeof(conn->error), "certificate check failed: %s", detail);
  length = (int)strlen(conn->error);
  if (flags & (MBEDTLS_X509_BADCERT_EXPIRED | MBEDTLS_X509_BADCERT_FUTURE)) {
    int64_t now = yaca_now(NULL);
    struct tm today;
    if (yaca_localtime(&now, &today)) snprintf(conn->error + length, sizeof(conn->error) - length,
        " (the clock of this computer says %04d-%02d-%02d)", today.tm_year + 1900, today.tm_mon + 1, today.tm_mday);
  } else if (asked && mbedtls_x509_dn_gets(issuer, sizeof(issuer), &chain->issuer) > 0)
    snprintf(conn->error + length, sizeof(conn->error) - length, " (issued by %s, which Windows does not trust either)", issuer);
  return -1;
}

/* Completes the TLS handshake. Library calls share a lock; socket waits never hold it.
 * @param conn http_conn* Connected connection.
 * @param name const_char* Server name for this layer.
 * @return int result 0 with a new active layer, -1 with conn->error set on failure.
 */
static int conn_secure(http_conn *conn, const char *name)
{
  tls_layer *layer;
  int code;
  if (conn->layer_count >= 2) return conn_fail(conn, "too many TLS layers", 0);
  layer = &conn->layers[conn->layer_count];
  EnterCriticalSection(&g_tls_lock);
  code = conn_configure(conn, layer, name);
  LeaveCriticalSection(&g_tls_lock);
  if (code != 0) return -1;
  for (;;) {
    EnterCriticalSection(&g_tls_lock);
    code = mbedtls_ssl_handshake(&layer->session);
    LeaveCriticalSection(&g_tls_lock);
    if (code == 0) {
      if (conn_judge(conn, layer) != 0) return -1;
      layer->ready = 1;
      return 0;
    }
    if (code != MBEDTLS_ERR_SSL_WANT_READ && code != MBEDTLS_ERR_SSL_WANT_WRITE) break;
    if (conn_wait(conn, code == MBEDTLS_ERR_SSL_WANT_WRITE) <= 0) {
      conn->transient = NET_UNSENT;
      return conn_fail(conn, "timed out during the TLS handshake", 0);
    }
  }
  if (code == MBEDTLS_ERR_SSL_TIMEOUT || code == MBEDTLS_ERR_NET_RECV_FAILED || code == MBEDTLS_ERR_NET_SEND_FAILED
      || code == MBEDTLS_ERR_SSL_CONN_EOF) conn->transient = NET_UNSENT;
  if (code == MBEDTLS_ERR_SSL_TIMEOUT) return conn_fail(conn, "timed out during the TLS handshake", 0);
  return conn_fail(conn, "TLS handshake", code);
}

/* Opens the route of the current request: socket, optional proxy tunnel and optional TLS.
 * @param conn http_conn* Closed connection with a job.
 * @return int result 0 when a request can be written, -1 with conn->error set otherwise.
 * @effect Sets conn->transient to NET_UNSENT for a quick network failure and to NET_LOST for a slow one. Limits each wait
 * for a proxy or a handshake to what the connection left of connect_ms. Looks up the proxy of Windows when the job asks
 * for it, and does without it when it does not answer.
 */
static int conn_open(http_conn *conn)
{
  http_job *job = conn->job;
  DWORD began = GetTickCount();
  int limit = job->connect_ms, status;
  conn->transient = 0;
  if (job->automatic) {
    char name[256];
    free(job->proxy_host);
    job->proxy_host = yaca_windows_proxy(job->host, job->port, job->tls, name, sizeof(name), &job->proxy_port) ? _strdup(name) : NULL;
    job->deserted = 0;
    if (job->proxy_host && limit > NET_PROXY_MS) limit = NET_PROXY_MS;
  }
  int proxied = job->proxy_host != NULL;
  status = conn_connect(conn, proxied ? job->proxy_host : job->host, proxied ? job->proxy_port : job->port, limit);
  if (status != 0 && proxied && job->automatic && !job->cancelled) {
    proxied = conn->transient = 0;
    job->deserted = 1;
    status = conn_connect(conn, job->host, job->port, job->connect_ms);
  }
  if (status == 0) {
    int opened = 1;
    conn->patience = job->connect_ms - (int)(GetTickCount() - began);
    if (conn->patience < 1000) conn->patience = 1000;
    if (proxied && strcmp(job->proxy_kind, "https") == 0 && conn_secure(conn, job->proxy_host) != 0) opened = 0;
    if (opened && proxied) {
      if (strcmp(job->proxy_kind, "socks5") == 0) opened = socks5_open(conn) == 0;
      else if (job->tls) opened = conn_tunnel(conn) == 0;
    }
    if (opened && job->tls) opened = conn_secure(conn, job->host) == 0;
    if (opened) return 0;
  }
  if (job->cancelled) conn->transient = 0;
  else if (conn->transient && GetTickCount() - began > NET_RETRY_MS) conn->transient = NET_LOST;
  return -1;
}

/* Sends the current request. A plain one that goes to a proxy found by the worker gets its complete address.
 * @param conn http_conn* Open connection with a job.
 * @return int result 0 on success, -1 with conn->error set on failure.
 */
static int conn_request(http_conn *conn)
{
  const http_job *job = conn->job;
  const char *space = (const char *)memchr(job->request, ' ', job->request_size);
  char origin[300];
  size_t head;
  if (!job->automatic || job->tls || job->proxy_host == NULL || job->deserted || space == NULL)
    return conn_write(conn, job->request, job->request_size);
  head = (size_t)(space - job->request) + 1;
  int bracket = strchr(job->host, ':') != NULL;
  int length = snprintf(origin, sizeof(origin), "http://%s%s%s", bracket ? "[" : "", job->host, bracket ? "]" : "");
  if (job->port != 80) length += snprintf(origin + length, sizeof(origin) - (size_t)length, ":%d", job->port);
  if (conn_write(conn, job->request, head) != 0 || conn_write(conn, origin, (size_t)length) != 0) return -1;
  return conn_write(conn, job->request + head, job->request_size - head);
}

/* Tells whether an idle connection must not carry another request. Any unexpected byte counts as a close.
 * @param conn http_conn* Connected connection without a request in progress.
 * @return int result Non-zero when the peer closed the connection or sent something.
 */
static int conn_stale(const http_conn *conn)
{
  fd_set set;
  struct timeval now = {0, 0};
  const tls_layer *top = conn->layer_count ? &conn->layers[conn->layer_count - 1] : NULL;
  if (conn->start != conn->end || (top != NULL && mbedtls_ssl_check_pending(&top->session))) return 1;
  FD_ZERO(&set);
  FD_SET(conn->socket, &set);
  return select(0, &set, NULL, NULL, &now) != 0;
}

/* Performs the current request, reusing a kept connection when it is still open.
 * @param conn http_conn* Connection with a job, connected or not.
 * @return int result 0 on success, -1 with conn->error set on failure.
 * @effect Sends the request again on a new connection only when a kept one had already been closed by the server.
 * Sets conn->transient to NET_LOST when the connection broke or expired after the request was sent.
 */
static int conn_exchange(http_conn *conn)
{
  const http_job *job = conn->job;
  int kept = conn->socket != INVALID_SOCKET;
  if (kept && conn_stale(conn)) {
    conn_close(conn);
    kept = 0;
  }
  for (;;) {
    DWORD began;
    if (!kept && conn_open(conn) != 0) return -1;
    conn->patience = job->timeout_ms;
    conn->answered = conn->lost = conn->persistent = 0;
    began = GetTickCount();
    if (conn_request(conn) == 0 && read_response(conn) == 0) return 0;
    if (conn->lost && !job->cancelled) conn->transient = NET_LOST;
    if (!kept || conn->answered || !conn->lost || job->cancelled || GetTickCount() - began > NET_STALE_MS) return -1;
    conn_close(conn);
    kept = 0;
  }
}

/* Describes the service a request talks to, so that only identical routes share a connection.
 * @param job const_http_job* Request with a host.
 * @return char* route Text allocated with malloc, or NULL without memory.
 * @ownership The caller frees the text.
 */
static char *route_of(const http_job *job)
{
  /* The proxy of Windows is not known yet when a request looks for a kept connection. */
  const char *proxy = job->automatic ? "*" : job->proxy_host != NULL ? job->proxy_host : "";
  const char *kind = job->proxy_host != NULL ? job->proxy_kind : "";
  size_t user = job->proxy_user ? strlen(job->proxy_user) : 0;
  size_t pass = job->proxy_pass ? strlen(job->proxy_pass) : 0;
  size_t size = strlen(job->host) + strlen(proxy) + strlen(kind) + 80;
  char *route = (char *)malloc(size);
  if (route != NULL) snprintf(route, size, "%d|%d|%s|%d|%s|%s|%d|%d|%d", job->tls != 0, job->port, job->host,
                              job->automatic ? 0 : job->proxy_port, proxy, kind,
                              job->proxy_auth != NULL, (int)user, (int)pass);
  return route;
}

/* Offers a finished connection to later requests before its result is announced.
 * @param conn http_conn* Connection whose current request succeeded.
 * @return int result Non-zero when the connection is idle and may receive a job at any moment.
 * @effect Clears conn->job and adds the connection to the idle list.
 */
static int conn_offer(http_conn *conn)
{
  const http_job *job = conn->job;
  int count = 0;
  /* A plain request through a proxy leaves the connection's lifetime to that proxy. */
  if (!job->keep || !conn->persistent || job->cancelled || conn->start != conn->end
      || (job->proxy_host != NULL && !job->deserted && !job->tls)) return 0;
  if (conn->wake == NULL) conn->wake = CreateEventW(NULL, FALSE, FALSE, NULL);
  if (conn->route == NULL) conn->route = route_of(job);
  if (conn->wake == NULL || conn->route == NULL) return 0;
  ResetEvent(conn->wake);
  conn->since = GetTickCount();
  EnterCriticalSection(&g_jobs_lock);
  for (const http_conn *item = g_idle; item != NULL; item = item->next) ++count;
  if (count < NET_KEEP_MAX) {
    conn->job = NULL;
    conn->next = g_idle;
    g_idle = conn;
  }
  LeaveCriticalSection(&g_jobs_lock);
  return count < NET_KEEP_MAX;
}

/* Waits for another request until the server closes the connection or the idle time ends.
 * @param conn http_conn* Connection accepted by conn_offer.
 * @return http_job* job Next request, or NULL when the connection is no longer listed.
 */
static http_job *conn_idle(http_conn *conn)
{
  http_job *job;
  while (WaitForSingleObject(conn->wake, 1000) == WAIT_TIMEOUT)
    if (GetTickCount() - conn->since >= NET_KEEP_MS || conn_stale(conn)) break;
  EnterCriticalSection(&g_jobs_lock);
  job = conn->job;
  if (job == NULL) {
    http_conn **link = &g_idle;
    while (*link != NULL && *link != conn) link = &(*link)->next;
    if (*link == conn) *link = conn->next;
  }
  LeaveCriticalSection(&g_jobs_lock);
  return job;
}

/* Removes a finished request from the active list and frees it.
 * @param job http_job* Request whose final event was pushed.
 * @return void result No value.
 */
static void job_retire(http_job *job)
{
  EnterCriticalSection(&g_jobs_lock);
  {
    http_job **link = &g_jobs;
    while (*link != NULL && *link != job) link = &(*link)->next;
    if (*link == job) *link = job->next;
  }
  LeaveCriticalSection(&g_jobs_lock);
  job_free(job);
}

/* Names the proxy in a failure. Otherwise nobody can tell which of the two did not answer, or that Windows set one at all.
 * @param conn http_conn* Connection whose request failed.
 * @return void result No value.
 * @effect Appends to conn->error.
 */
static void name_proxy(http_conn *conn)
{
  const http_job *job = conn->job;
  size_t length = strlen(conn->error);
  if (job->proxy_host == NULL || job->cancelled) return;
  snprintf(conn->error + length, sizeof(conn->error) - length,
           job->deserted ? " (directly, because the proxy %s:%d set in Windows does not answer)"
           : job->automatic ? " (through the proxy %s:%d set in Windows)" : " (through the proxy %s:%d)",
           job->proxy_host, job->proxy_port);
}

/* Performs requests on a worker thread: the first one, then any handed over while its connection is kept.
 * @param parameter LPVOID The first http_job owned by this thread.
 * @return DWORD result Always 0.
 * @effect Opens network connections, pushes "head", "data", "done" or "error" events and frees each job.
 */
static DWORD WINAPI http_worker(LPVOID parameter)
{
  http_job *job = (http_job *)parameter;
  http_conn *conn = (http_conn *)calloc(1, sizeof(http_conn));
  if (conn == NULL) {
    yaca_event_push("http", job->id, "error", 0, "out of memory", 13);
    job_retire(job);
    return 0;
  }
  conn->socket = INVALID_SOCKET;
  while (job != NULL) {
    int status, kept;
    conn->job = job;
    status = job->cancelled ? conn_fail(conn, "cancelled", 0) : conn_exchange(conn);
    if (status != 0) name_proxy(conn);
    kept = status == 0 && conn_offer(conn);
    if (status == 0) yaca_event_push("http", job->id, "done", 0, NULL, 0);
    else yaca_event_push("http", job->id, "error", conn->transient, conn->error, strlen(conn->error));
    /* An unkept connection must stop using the request before it is freed. */
    if (!kept) conn_close(conn);
    job_retire(job);
    job = kept ? conn_idle(conn) : NULL;
  }
  conn->job = NULL;
  conn_close(conn);
  if (conn->wake != NULL) CloseHandle(conn->wake);
  free(conn->route);
  free(conn);
  return 0;
}

/* Copies an optional string field, distinguishing an absent field from allocation failure.
 * @param L lua_State* Lua state whose argument 1 is the options table.
 * @param name const_char* Field name.
 * @param destination char** Receives the owned copy, or NULL when absent.
 * @param size size_t* Receives the byte length; may be NULL.
 * @return int result 1 for a copied or absent field, 0 when allocation failed.
 * @ownership The job releases any allocated destination in job_free.
 */
static int copy_field(lua_State *L, const char *name, char **destination, size_t *size)
{
  size_t length = 0;
  const char *value;
  char *copy;
  lua_getfield(L, 1, name);
  value = lua_tolstring(L, -1, &length);
  if (value == NULL) {
    *destination = NULL;
    lua_pop(L, 1);
    return 1;
  }
  copy = (char *)malloc(length + 1);
  if (copy != NULL) {
    memcpy(copy, value, length);
    copy[length] = 0;
    if (size != NULL) *size = length;
  }
  lua_pop(L, 1);
  *destination = copy;
  return copy != NULL;
}

/* Reads an integer field from the options table.
 * @param L lua_State* Lua state whose argument 1 is the options table.
 * @param name const_char* Field name.
 * @param fallback int Value used when the field is absent.
 * @return int result Field value or fallback.
 */
static int integer_field(lua_State *L, const char *name, int fallback)
{
  int value;
  lua_getfield(L, 1, name);
  value = lua_isinteger(L, -1) ? (int)lua_tointeger(L, -1) : fallback;
  lua_pop(L, 1);
  return value;
}

/* Hands a request to an idle connection for the same service.
 * @param job http_job* Complete request that allows a kept connection.
 * @return int result Non-zero when a waiting worker took the request.
 * @effect Moves the connection out of the idle list and the request into the active list.
 */
static int hand_over(http_job *job)
{
  char *route = route_of(job);
  http_conn **link = &g_idle, *conn;
  if (route == NULL) return 0;
  EnterCriticalSection(&g_jobs_lock);
  /* After the computer sleeps, the worker needs a moment to notice that its idle time is over. */
  while (*link != NULL && (strcmp((*link)->route, route) != 0 || GetTickCount() - (*link)->since >= NET_KEEP_MS))
    link = &(*link)->next;
  conn = *link;
  if (conn != NULL) {
    *link = conn->next;
    job->next = g_jobs;
    g_jobs = job;
    conn->job = job;
    SetEvent(conn->wake);
  }
  LeaveCriticalSection(&g_jobs_lock);
  free(route);
  return conn != NULL;
}

/* Start one bounded HTTP request with an independent cancellation id.
 * @param L lua_State* Lua state whose argument 1 is the options table.
 * @return int result 1 on success (request id), 2 on startup failure (nil, message).
 * @error Raises on invalid options or insufficient memory for the job.
 * @effect Starts a worker thread that performs network I/O, or gives the request to one that kept its connection.
 */
static int l_http_start(lua_State *L)
{
  http_job *job;
  HANDLE thread;
  luaL_checktype(L, 1, LUA_TTABLE);
  if (!net_init()) {
    lua_pushnil(L);
    lua_pushliteral(L, "network stack initialization failed");
    return 2;
  }
  job = (http_job *)calloc(1, sizeof(http_job));
  if (job == NULL) return luaL_error(L, "out of memory");
  if (!copy_field(L, "host", &job->host, NULL) || !copy_field(L, "request", &job->request, &job->request_size)
      || !copy_field(L, "proxy_host", &job->proxy_host, NULL) || !copy_field(L, "proxy_auth", &job->proxy_auth, NULL)
      || !copy_field(L, "proxy_user", &job->proxy_user, NULL) || !copy_field(L, "proxy_pass", &job->proxy_pass, NULL)) {
    job_free(job);
    return luaL_error(L, "out of memory copying HTTP options");
  }
  lua_getfield(L, 1, "proxy_kind");
  {
    size_t kindlen = 0;
    const char *kind = lua_tolstring(L, -1, &kindlen);
    if (kind == NULL) strcpy(job->proxy_kind, "http");
    else if (kindlen < sizeof(job->proxy_kind)
             && (strcmp(kind, "http") == 0 || strcmp(kind, "https") == 0
                 || strcmp(kind, "socks5") == 0)) strcpy(job->proxy_kind, kind);
    else {
      lua_pop(L, 1);
      job_free(job);
      return luaL_error(L, "unknown proxy protocol");
    }
  }
  lua_pop(L, 1);
  job->port = integer_field(L, "port", 443);
  job->proxy_port = integer_field(L, "proxy_port", 8080);
  job->timeout_ms = integer_field(L, "timeout_ms", 300000);
  job->connect_ms = integer_field(L, "connect_ms", NET_CONNECT_MS);
  lua_getfield(L, 1, "tls");
  job->tls = lua_toboolean(L, -1);
  lua_getfield(L, 1, "keep");
  job->keep = lua_toboolean(L, -1);
  lua_getfield(L, 1, "proxy_auto");
  job->automatic = lua_toboolean(L, -1) && job->proxy_host == NULL;
  lua_pop(L, 3);
  if (job->host == NULL || job->request == NULL || job->port <= 0 || job->port > 65535
      || strlen(job->host) > 255) {
    job_free(job);
    return luaL_error(L, "http_start needs host, port and request");
  }
  if (job->timeout_ms < 1000) job->timeout_ms = 1000;
  if (job->connect_ms > job->timeout_ms) job->connect_ms = job->timeout_ms;
  if (job->connect_ms < 1000) job->connect_ms = 1000;
  job->id = g_next_http_id++;
  lua_pushinteger(L, job->id);
  if (job->keep && hand_over(job)) return 1;
  EnterCriticalSection(&g_jobs_lock);
  job->next = g_jobs;
  g_jobs = job;
  LeaveCriticalSection(&g_jobs_lock);
  thread = CreateThread(NULL, 0, http_worker, job, 0, NULL);
  if (thread == NULL) {
    DWORD code = GetLastError();
    EnterCriticalSection(&g_jobs_lock);
    g_jobs = job->next;
    LeaveCriticalSection(&g_jobs_lock);
    job_free(job);
    return yaca_push_win_error(L, "network thread", code);
  }
  CloseHandle(thread);
  return 1;
}

/* Lua: http_cancel(id) requests cancellation of a job that has not yet left the active list.
 * @param L lua_State* Lua state holding the request id.
 * @return int result 1 boolean: true when the id matched a worker still on the active list.
 * @effect Sets the flag checked before connection and between socket polls.
 */
static int l_http_cancel(lua_State *L)
{
  int id = (int)luaL_checkinteger(L, 1);
  int found = 0;
  http_job *job;
  if (!g_net_ready) {
    lua_pushboolean(L, 0);
    return 1;
  }
  EnterCriticalSection(&g_jobs_lock);
  for (job = g_jobs; job != NULL; job = job->next) {
    if (job->id == id) {
      InterlockedExchange(&job->cancelled, 1);
      found = 1;
      break;
    }
  }
  LeaveCriticalSection(&g_jobs_lock);
  lua_pushboolean(L, found);
  return 1;
}

static const luaL_Reg net_functions[] = {
  {"http_start", l_http_start},
  {"http_cancel", l_http_cancel},
  {NULL, NULL}
};

/* Registers the HTTPS client functions into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions in place.
 */
void yaca_open_net(lua_State *L)
{
  luaL_setfuncs(L, net_functions, 0);
}
