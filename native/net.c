/*
Author: WaterRun
Date: 2026-12-12
File: net.c
Description: SSH command and HTTP/1.1 clients over Winsock and statically linked Mbed TLS. Each request runs on a worker thread and streams its response head and decoded body to Lua as events, so TLS 1.2/1.3 works on Windows XP without system TLS.
*/

#include "yaca.h"

#include <stdio.h>
#include <ctype.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>

#include "mbedtls/ctr_drbg.h"
#include "mbedtls/entropy.h"
#include "mbedtls/error.h"
#include "mbedtls/net_sockets.h"
#include "mbedtls/ssl.h"
#include "mbedtls/x509_crt.h"
#include "psa/crypto.h"
#define LIBSSH2_STATIC
#include "libssh2.h"

#define NET_BUFFER 65536
#define NET_SLICE_MS 200

/* PEM certificate bundle generated at build time from the pinned Mozilla CA list, NUL-terminated. */
extern const char yaca_ca_bundle[];
/* Byte length of yaca_ca_bundle including its terminating NUL, as mbedtls_x509_crt_parse requires. */
extern const size_t yaca_ca_bundle_size;

/* @struct http_job Single HTTP request or named SSH command owned by its worker thread.
 * @field ssh_user char* SSH account for a configured target, NULL for HTTP.
 * @field ssh_pin char* Expected 32-byte SHA-256 server key fingerprint.
 * @field ssh_secret char* Per-process password or optional private key passphrase.
 * @field ssh_key char* Optional in-memory private key.
 * @field ssh_key_size size_t Byte length of the private key.
 * @field exit_code int Status of the completed SSH command or zero for HTTP.
 * @field id int Public request id reported to Lua.
 * @field host char* Target host name used for DNS, SNI and certificate checks.
 * @field port int Target TCP port.
 * @field tls int Non-zero for HTTPS.
 * @field proxy_host char* HTTP proxy host for CONNECT tunnelling, or NULL.
 * @field proxy_port int HTTP proxy port.
 * @field request char* Complete request bytes (line, headers and body) built by Lua.
 * @field request_size size_t Byte length of request.
 * @field timeout_ms int Connect and idle-read timeout in milliseconds.
 * @field cancelled LONG Set to 1 when Lua cancels the request.
 * @field next struct_http_job* Next job in the active list.
 */
typedef struct http_job {
  int id;
  char *ssh_user, *ssh_pin, *ssh_secret, *ssh_key;
  size_t ssh_key_size;
  int exit_code;
  char *host;
  int port;
  int tls;
  char *proxy_host;
  int proxy_port;
  char *request;
  size_t request_size;
  int timeout_ms;
  volatile LONG cancelled;
  struct http_job *next;
} http_job;

/* @struct http_conn Buffered connection used by one worker thread.
 * @field job http_job* Request that owns this connection.
 * @field socket SOCKET Connected socket, or INVALID_SOCKET.
 * @field ssl mbedtls_ssl_context* TLS session when HTTPS is active, otherwise NULL.
 * @field buffer char[NET_BUFFER] Received bytes not yet consumed.
 * @field start size_t Offset of the first unconsumed byte.
 * @field end size_t Offset after the last received byte.
 * @field error char[256] Last failure description for the "error" event.
 */
typedef struct http_conn {
  http_job *job;
  SOCKET socket;
  mbedtls_ssl_context *ssl;
  char buffer[NET_BUFFER];
  size_t start;
  size_t end;
  char error[256];
} http_conn;

/* This build of Mbed TLS shares PSA state. Serialize library calls, never socket waits. */
static CRITICAL_SECTION g_tls_lock;
static CRITICAL_SECTION g_jobs_lock;
static int g_net_ready;
static int g_net_failed;
static mbedtls_x509_crt g_ca;
static http_job *g_jobs;
static int g_next_http_id = 1;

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

/* Releases every allocation owned by a job.
 * @param job http_job* Job to free; NULL is ignored.
 * @return void result The pointer is invalid afterwards.
 */
static void job_free(http_job *job)
{
  if (job == NULL) return;
  free(job->ssh_user);
  free(job->ssh_pin);
  if (job->ssh_secret) SecureZeroMemory(job->ssh_secret, strlen(job->ssh_secret));
  if (job->ssh_key) SecureZeroMemory(job->ssh_key, job->ssh_key_size);
  free(job->ssh_key);
  free(job->ssh_secret);
  free(job->host);
  free(job->proxy_host);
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

/* Waits until the socket is readable or writable, honouring cancellation and the idle timeout.
 * @param conn http_conn* Connection whose socket is polled.
 * @param write int Non-zero to wait for writability instead of readability.
 * @return int result 1 when ready, 0 on timeout or cancellation, -1 on a select failure.
 */
static int conn_wait(http_conn *conn, int write)
{
  int waited = 0;
  while (!conn->job->cancelled) {
    fd_set set, exceptions;
    struct timeval slice;
    int ready;
    FD_ZERO(&set);
    FD_SET(conn->socket, &set);
    exceptions = set;
    slice.tv_sec = 0;
    slice.tv_usec = NET_SLICE_MS * 1000;
    ready = select(0, write ? NULL : &set, write ? &set : NULL, write ? &exceptions : NULL, &slice);
    if (ready > 0) return 1;
    if (ready < 0) return -1;
    waited += NET_SLICE_MS;
    if (waited >= conn->job->timeout_ms) return 0;
  }
  return 0;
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
  if (conn->job->cancelled) return MBEDTLS_ERR_SSL_TIMEOUT;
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
  if (conn->job->cancelled) return MBEDTLS_ERR_SSL_TIMEOUT;
  sent = send(conn->socket, (const char *)buffer, (int)(length > 0x7fffffff ? 0x7fffffff : length), 0);
  if (sent < 0) return WSAGetLastError() == WSAEWOULDBLOCK ? MBEDTLS_ERR_SSL_WANT_WRITE : MBEDTLS_ERR_NET_SEND_FAILED;
  return sent;
}

/* Sends every byte over TLS when active, otherwise over the plain socket.
 * @param conn http_conn* Connected connection.
 * @param data const_char* Bytes to send.
 * @param size size_t Number of bytes.
 * @return int result 0 on success, -1 with conn->error set on failure.
 */
static int conn_write(http_conn *conn, const char *data, size_t size)
{
  while (size > 0) {
    int sent;
    if (conn->ssl != NULL) {
      EnterCriticalSection(&g_tls_lock);
      sent = mbedtls_ssl_write(conn->ssl, (const unsigned char *)data, size);
      LeaveCriticalSection(&g_tls_lock);
    } else sent = bio_send(conn, (const unsigned char *)data, size);
    if (sent == MBEDTLS_ERR_SSL_WANT_READ || sent == MBEDTLS_ERR_SSL_WANT_WRITE) {
      if (conn_wait(conn, sent == MBEDTLS_ERR_SSL_WANT_WRITE) <= 0)
        return conn_fail(conn, "timed out sending the request", 0);
      continue;
    }
    if (sent <= 0) return conn_fail(conn, "send", sent < 0 ? sent : 0);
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
  int got;
  if (conn->start == conn->end) conn->start = conn->end = 0;
  if (conn->end == NET_BUFFER) {
    if (conn->start == 0) return conn_fail(conn, "response line too long", 0);
    memmove(conn->buffer, conn->buffer + conn->start, conn->end - conn->start);
    conn->end -= conn->start;
    conn->start = 0;
  }
  for (;;) {
    if (conn->ssl != NULL) {
      EnterCriticalSection(&g_tls_lock);
      got = mbedtls_ssl_read(conn->ssl, (unsigned char *)conn->buffer + conn->end, NET_BUFFER - conn->end);
      LeaveCriticalSection(&g_tls_lock);
    } else got = bio_recv(conn, (unsigned char *)conn->buffer + conn->end, NET_BUFFER - conn->end);
    if (got == MBEDTLS_ERR_SSL_WANT_READ || got == MBEDTLS_ERR_SSL_WANT_WRITE) {
      if (conn_wait(conn, got == MBEDTLS_ERR_SSL_WANT_WRITE) <= 0)
        return conn_fail(conn, "timed out waiting for the server", 0);
      continue;
    }
#ifdef MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET
    if (got == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET) continue;
#endif
    break;
  }
  if (got == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY || got == 0) return 0;
  if (got == MBEDTLS_ERR_SSL_TIMEOUT) return conn_fail(conn, "timed out waiting for the server", 0);
  if (got < 0) return conn_fail(conn, "receive", got);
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

/* Resolves a host synchronously, then tries each address with a bounded socket wait.
 * @param conn http_conn* Connection receiving the socket.
 * @param host const_char* Host name or address literal.
 * @param port int TCP port.
 * @return int result 0 on success, -1 with conn->error set on failure.
 */
static int conn_connect(http_conn *conn, const char *host, int port)
{
  struct addrinfo hints, *list = NULL, *item;
  HMODULE winsock = GetModuleHandleW(L"ws2_32.dll");
  LPFN_GETADDRINFO lookup = (LPFN_GETADDRINFO)(void *)GetProcAddress(winsock, "getaddrinfo");
  LPFN_FREEADDRINFO release = (LPFN_FREEADDRINFO)(void *)GetProcAddress(winsock, "freeaddrinfo");
  struct sockaddr_in addresses[16];
  struct addrinfo records[16];
  char service[16];
  int status, last_error = 0;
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
    return -1;
  }
  for (item = list; item != NULL && !conn->job->cancelled; item = item->ai_next) {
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
      int ready = conn_wait(conn, 1);
      if (ready == 0) last_error = WSAETIMEDOUT;
      else if (ready < 0 || getsockopt(handle, SOL_SOCKET, SO_ERROR, (char *)&last_error, &error_size) != 0)
        last_error = WSAGetLastError();
    }
    if (last_error == 0) {
        if (release) release(list);
        return 0;
    }
    conn->socket = INVALID_SOCKET;
    closesocket(handle);
  }
  if (release) release(list);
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

/* Establishes an HTTP CONNECT tunnel through the configured proxy.
 * @param conn http_conn* Connection already connected to the proxy.
 * @return int result 0 when the proxy answered 2xx, -1 with conn->error set otherwise.
 */
static int conn_tunnel(http_conn *conn)
{
  char request[600];
  size_t head_end;
  const char *open = strchr(conn->job->host, ':') ? "[" : "";
  const char *close = *open ? "]" : "";
  int length = snprintf(request, sizeof(request),
                        "CONNECT %s%s%s:%d HTTP/1.1\r\nHost: %s%s%s:%d\r\nProxy-Connection: keep-alive\r\n\r\n",
                        open, conn->job->host, close, conn->job->port, open, conn->job->host, close, conn->job->port);
  if (length <= 0 || length >= (int)sizeof(request)) return conn_fail(conn, "host name too long", 0);
  if (conn_write(conn, request, (size_t)length) != 0) return -1;
  if (conn_head(conn, &head_end) <= 0) return conn_fail(conn, "proxy closed the connection", 0);
  if (head_end - conn->start < 12 || conn->buffer[conn->start + 9] != '2') {
    const char *line = conn->buffer + conn->start;
    const char *cr = (const char *)memchr(line, '\r', head_end - conn->start);
    size_t length = cr != NULL ? (size_t)(cr - line) : head_end - conn->start;
    snprintf(conn->error, sizeof(conn->error), "proxy refused the tunnel: %.*s",
             (int)(length < 180 ? length : 180), line);
    return -1;
  }
  conn->start = head_end + 4;
  return 0;
}

/* Delivers body bytes to Lua as one "data" event.
 * @param conn http_conn* Connection whose job id labels the event.
 * @param data const_char* Body bytes.
 * @param size size_t Number of bytes; nothing is sent for zero.
 * @return void result Queues an event.
 */
static void emit_body(http_conn *conn, const char *data, size_t size)
{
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
    if (conn_line(conn, &line_end) <= 0) return conn_fail(conn, "connection closed inside a chunk header", 0);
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
    if (conn_line(conn, &line_end) <= 0) return conn_fail(conn, "connection closed after a chunk", 0);
    if (line_end != conn->start) return conn_fail(conn, "missing chunk terminator", 0);
    conn->start = line_end + 2;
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

/* Reads the status line and headers, reports them, then streams the body.
 * @param conn http_conn* Connection after the request was sent.
 * @return int result 0 on success, -1 with conn->error set on failure.
 */
static int read_response(http_conn *conn)
{
  size_t head_end;
  int status;
  char value[64];
  char *headers;
  for (;;) {
    if (conn_head(conn, &head_end) <= 0) return conn_fail(conn, "server closed the connection without a complete response head", 0);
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
  if (status == 204 || status == 304) {
    free(headers);
    return 0;
  }
  if (header_value(headers, "transfer-encoding:", value, sizeof(value)) && _stricmp(value, "identity") != 0) {
    free(headers);
    if (_stricmp(value, "chunked") != 0) return conn_fail(conn, "unsupported transfer encoding", 0);
    return stream_chunked(conn);
  }
  if (header_value(headers, "content-length:", value, sizeof(value))) {
    long long count;
    char *end;
    free(headers);
    errno = 0;
    count = strtoll(value, &end, 10);
    if (!isdigit((unsigned char)value[0]) || *end || errno == ERANGE)
      return conn_fail(conn, "invalid content length", 0);
    return stream_body(conn, count);
  }
  free(headers);
  return stream_body(conn, -1);
}

/* Run one authenticated SSH command with a pinned server fingerprint. All libssh2 calls occur
 * under the same crypto lock as HTTPS. Socket waits and event delivery never hold that lock.
 * @param conn http_conn* Worker-owned connected nonblocking socket and immutable SSH options.
 * @return int result Zero after receipt of a remote exit status, -1 for failure or cancellation.
 * @effect Authenticates only after checking the raw host key and sends a single noninteractive command.
 * @ownership The worker owns the socket. This function releases the session and channel before returning.
 */
static int ssh_command(http_conn *conn)
{
  /* @enum ssh_phase Nonblocking operations, retried only on socket backpressure.
   * @field HANDSHAKE int Establish transport and verify the pinned host key.
   * @field AUTH int Authenticate using the selected local method.
   * @field OPEN int Create one session channel.
   * @field MERGE int Route standard error into captured output.
   * @field EXECUTE int Submit the approved command.
   * @field INPUT_EOF int Signal that no interactive input will follow.
   * @field READ int Drain bounded output until remote EOF.
   * @field CLOSE int Complete channel shutdown and record the exit code.
   */
  enum ssh_phase { HANDSHAKE, AUTH, OPEN, MERGE, EXECUTE, INPUT_EOF, READ, CLOSE } phase = HANDSHAKE;
  static const char *const names[] = { "handshake", "authentication", "channel", "stderr", "exec", "stdin", "read", "close" };
  http_job *job = conn->job;
  LIBSSH2_CHANNEL *channel = NULL;
  LIBSSH2_SESSION *session;
  DWORD started = GetTickCount();
  unsigned char key_hash[32];
  int result = -1;
  size_t total = 0;
  EnterCriticalSection(&g_tls_lock);
  session = libssh2_session_init();
  if (session) libssh2_session_set_blocking(session, 0);
  LeaveCriticalSection(&g_tls_lock);
  if (!session) return conn_fail(conn, "SSH initialization failed", 0);
  while (!job->cancelled) {
    int status = 0, wait = 0, write = 0, output = 0, complete = 0;
    if (GetTickCount() - started >= (DWORD)job->timeout_ms) {
      conn_fail(conn, "SSH timeout", 0);
      break;
    }
    EnterCriticalSection(&g_tls_lock);
    switch (phase) {
    case HANDSHAKE:
      status = libssh2_session_handshake(session, conn->socket);
      if (!status) {
        size_t length = 0;
        int kind = 0;
        const char *key = libssh2_session_hostkey(session, &length, &kind);
        if (!key || mbedtls_sha256((const unsigned char *)key, length, key_hash, 0)
            || memcmp(key_hash, job->ssh_pin, 32) != 0) {
          conn_fail(conn, "SSH host key mismatch", 0);
          status = -1;
        } else phase = AUTH;
      }
      break;
    case AUTH:
      if (job->ssh_key)
        status = libssh2_userauth_publickey_frommemory(session, job->ssh_user, strlen(job->ssh_user),
            NULL, 0, job->ssh_key, job->ssh_key_size, job->ssh_secret);
      else
        status = libssh2_userauth_password(session, job->ssh_user, job->ssh_secret);
      if (!status) phase = OPEN;
      break;
    case OPEN:
      channel = libssh2_channel_open_session(session);
      if (!channel) status = libssh2_session_last_errno(session);
      else phase = MERGE;
      break;
    case MERGE:
      status = libssh2_channel_handle_extended_data2(channel, LIBSSH2_CHANNEL_EXTENDED_DATA_MERGE);
      if (!status) phase = EXECUTE;
      break;
    case EXECUTE:
      status = libssh2_channel_exec(channel, job->request);
      if (!status) phase = INPUT_EOF;
      break;
    case INPUT_EOF:
      status = libssh2_channel_send_eof(channel);
      if (!status) phase = READ;
      break;
    case READ:
      status = (int)libssh2_channel_read(channel, conn->buffer, sizeof(conn->buffer));
      if (status > 0) { output = status; status = 0; }
      else if (status == 0 && libssh2_channel_eof(channel)) phase = CLOSE;
      else if (status == 0) status = LIBSSH2_ERROR_EAGAIN;
      break;
    case CLOSE:
      status = libssh2_channel_close(channel);
      if (!status) {
        job->exit_code = libssh2_channel_get_exit_status(channel);
        complete = 1;
      }
      break;
    }
    if (status == LIBSSH2_ERROR_EAGAIN) {
      wait = 1;
      write = (libssh2_session_block_directions(session) & LIBSSH2_SESSION_BLOCK_OUTBOUND) != 0;
    }
    LeaveCriticalSection(&g_tls_lock);
    if (complete) { result = 0; break; }
    if (wait) {
      if (conn_wait(conn, write) <= 0) { conn_fail(conn, "SSH timeout or disconnected", 0); break; }
    } else if (status) {
      if (!conn->error[0]) snprintf(conn->error, sizeof(conn->error), "SSH %s failed (%d)", names[phase], status);
      break;
    } else if (output) {
      total += (size_t)output;
      if (total > 4 * 1024 * 1024) { conn_fail(conn, "SSH output exceeds 4 MiB", 0); break; }
      emit_body(conn, conn->buffer, (size_t)output);
    }
  }
  if (job->cancelled) conn_fail(conn, "cancelled", 0);
  shutdown(conn->socket, SD_BOTH);
  EnterCriticalSection(&g_tls_lock);
  if (channel) libssh2_channel_free(channel);
  libssh2_session_free(session);
  LeaveCriticalSection(&g_tls_lock);
  return result;
}

/* Performs one complete request on a worker thread. TLS calls share a lock; socket waits never hold it.
 * @param parameter LPVOID The http_job owned by this thread.
 * @return DWORD result Always 0.
 * @effect Opens network connections, pushes "head", "data", "done" or "error" events and frees the job.
 */
static DWORD WINAPI http_worker(LPVOID parameter)
{
  http_job *job = (http_job *)parameter;
  http_conn *conn = (http_conn *)calloc(1, sizeof(http_conn));
  mbedtls_ssl_context ssl;
  mbedtls_ssl_config config;
  mbedtls_entropy_context entropy;
  mbedtls_ctr_drbg_context drbg;
  int status = -1;
  int tls_ready = 0;
  if (conn == NULL) {
    yaca_event_push("http", job->id, "error", 0, "out of memory", 13);
    goto finish;
  }
  conn->job = job;
  conn->socket = INVALID_SOCKET;
  if (job->cancelled) {
    conn_fail(conn, "cancelled", 0);
    goto report;
  }
  if (conn_connect(conn, job->proxy_host != NULL ? job->proxy_host : job->host,
                   job->proxy_host != NULL ? job->proxy_port : job->port) != 0) goto report;
  if (job->ssh_user) {
    status = ssh_command(conn);
    goto report;
  }
  if (job->proxy_host != NULL && job->tls && conn_tunnel(conn) != 0) goto report;
  if (job->tls) {
    int code;
    static const char personal[] = "yaca-http";
    EnterCriticalSection(&g_tls_lock);
    mbedtls_ssl_init(&ssl);
    mbedtls_ssl_config_init(&config);
    mbedtls_entropy_init(&entropy);
    mbedtls_ctr_drbg_init(&drbg);
    tls_ready = 1;
    code = mbedtls_ctr_drbg_seed(&drbg, mbedtls_entropy_func, &entropy,
                                 (const unsigned char *)personal, sizeof(personal) - 1);
    if (code != 0) { conn_fail(conn, "random generator", code); goto tls_failure; }
    code = mbedtls_ssl_config_defaults(&config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM,
                                       MBEDTLS_SSL_PRESET_DEFAULT);
    if (code != 0) { conn_fail(conn, "TLS configuration", code); goto tls_failure; }
    mbedtls_ssl_conf_authmode(&config, MBEDTLS_SSL_VERIFY_REQUIRED);
    mbedtls_ssl_conf_ca_chain(&config, &g_ca, NULL);
    mbedtls_ssl_conf_rng(&config, mbedtls_ctr_drbg_random, &drbg);
    code = mbedtls_ssl_setup(&ssl, &config);
    if (code != 0) { conn_fail(conn, "TLS setup", code); goto tls_failure; }
    code = mbedtls_ssl_set_hostname(&ssl, job->host);
    if (code != 0) { conn_fail(conn, "TLS host name", code); goto tls_failure; }
    mbedtls_ssl_set_bio(&ssl, conn, bio_send, bio_recv, NULL);
    while ((code = mbedtls_ssl_handshake(&ssl)) != 0) {
      if (code == MBEDTLS_ERR_SSL_WANT_READ || code == MBEDTLS_ERR_SSL_WANT_WRITE) {
        LeaveCriticalSection(&g_tls_lock);
        if (conn_wait(conn, code == MBEDTLS_ERR_SSL_WANT_WRITE) <= 0) {
          conn_fail(conn, "timed out during the TLS handshake", 0);
          goto report;
        }
        EnterCriticalSection(&g_tls_lock);
        continue;
      }
      if (code == MBEDTLS_ERR_X509_CERT_VERIFY_FAILED) {
        char detail[200];
        uint32_t flags = mbedtls_ssl_get_verify_result(&ssl);
        mbedtls_x509_crt_verify_info(detail, sizeof(detail), "", flags);
        snprintf(conn->error, sizeof(conn->error), "certificate check failed: %.200s", detail);
        goto tls_failure;
      }
      if (code == MBEDTLS_ERR_SSL_TIMEOUT) {
        conn_fail(conn, "timed out during the TLS handshake", 0);
        goto tls_failure;
      }
      conn_fail(conn, "TLS handshake", code);
      goto tls_failure;
    }
    LeaveCriticalSection(&g_tls_lock);
    conn->ssl = &ssl;
  }
  if (conn_write(conn, job->request, job->request_size) != 0) goto report;
  if (read_response(conn) != 0) goto report;
  status = 0;
  goto report;
tls_failure:
  LeaveCriticalSection(&g_tls_lock);
report:
  if (status == 0) yaca_event_push("http", job->id, "done", job->exit_code, NULL, 0);
  else yaca_event_push("http", job->id, "error", 0, conn->error, strlen(conn->error));
  if (tls_ready) {
    EnterCriticalSection(&g_tls_lock);
    if (conn->ssl != NULL) mbedtls_ssl_close_notify(conn->ssl);
    mbedtls_ssl_free(&ssl);
    mbedtls_ssl_config_free(&config);
    mbedtls_ctr_drbg_free(&drbg);
    mbedtls_entropy_free(&entropy);
    LeaveCriticalSection(&g_tls_lock);
  }
  if (conn->socket != INVALID_SOCKET) closesocket(conn->socket);
finish:
  free(conn);
  EnterCriticalSection(&g_jobs_lock);
  {
    http_job **link = &g_jobs;
    while (*link != NULL && *link != job) link = &(*link)->next;
    if (*link == job) *link = job->next;
  }
  LeaveCriticalSection(&g_jobs_lock);
  job_free(job);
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

/* Start one bounded HTTP or preconfigured SSH operation with an independent cancellation id.
 * @param L lua_State* Lua state whose argument 1 is the options table.
 * @param ssh int True for an authenticated SSH command, false for HTTP.
 * @return int result 1 on success (request id), 2 on startup failure (nil, message).
 * @error Raises on invalid options or insufficient memory for the job.
 * @effect Starts a worker thread that performs network I/O.
 */
static int start_job(lua_State *L, int ssh)
{
  static int ssh_ready;
  http_job *job;
  HANDLE thread;
  luaL_checktype(L, 1, LUA_TTABLE);
  if (!net_init()) {
    lua_pushnil(L);
    lua_pushliteral(L, "network stack initialization failed");
    return 2;
  }
  if (ssh && !ssh_ready) {
    EnterCriticalSection(&g_tls_lock);
    ssh_ready = libssh2_init(0) == 0;
    LeaveCriticalSection(&g_tls_lock);
    if (!ssh_ready) return luaL_error(L, "SSH initialization failed");
  }
  job = (http_job *)calloc(1, sizeof(http_job));
  if (job == NULL) return luaL_error(L, "out of memory");
  if (!copy_field(L, "host", &job->host, NULL) || !copy_field(L, "request", &job->request, &job->request_size)
      || !copy_field(L, "proxy_host", &job->proxy_host, NULL)) {
    job_free(job);
    return luaL_error(L, "out of memory copying HTTP options");
  }
  if (ssh) {
    size_t pin_size = 0;
    if (!copy_field(L, "user", &job->ssh_user, NULL) || !copy_field(L, "pin", &job->ssh_pin, &pin_size)
        || !copy_field(L, "secret", &job->ssh_secret, NULL)
        || !copy_field(L, "key", &job->ssh_key, &job->ssh_key_size)
        || !job->ssh_user || !*job->ssh_user || !job->ssh_pin || pin_size != 32
        || (!job->ssh_key && (!job->ssh_secret || !*job->ssh_secret))
        || !job->request || strlen(job->request) != job->request_size || job->proxy_host) {
      job_free(job);
      return luaL_error(L, "incomplete SSH options");
    }
  }
  job->port = integer_field(L, "port", ssh ? 22 : 443);
  job->proxy_port = integer_field(L, "proxy_port", 8080);
  job->timeout_ms = integer_field(L, "timeout_ms", 300000);
  lua_getfield(L, 1, "tls");
  job->tls = lua_toboolean(L, -1);
  lua_pop(L, 1);
  if (job->host == NULL || job->request == NULL || job->port <= 0 || job->port > 65535
      || strlen(job->host) > 255) {
    job_free(job);
    return luaL_error(L, "http_start needs host, port and request");
  }
  if (job->timeout_ms < 1000) job->timeout_ms = 1000;
  EnterCriticalSection(&g_jobs_lock);
  job->id = g_next_http_id++;
  job->next = g_jobs;
  g_jobs = job;
  LeaveCriticalSection(&g_jobs_lock);
  lua_pushinteger(L, job->id);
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

/* Lua: http_start(options) submits an HTTP request to the shared worker pool.
 * @param L lua_State* Table containing host, port and serialized HTTP request.
 * @return int result Worker id or nil plus a startup error.
 * @effect Starts a cancellable request.
 * @error Raises for invalid request options.
 */
static int l_http_start(lua_State *L)
{
  return start_job(L, 0);
}

/* Lua: ssh_start(options) runs one noninteractive command on the configured remote endpoint.
 * @param L lua_State* Options holding an exact target, pin, user, local authentication material and command.
 * @return int result Worker id or nil plus a startup error.
 * @effect Sends output and exit status through the network event queue.
 * @error Raises for a missing host key fingerprint, credential or invalid parameters.
 */
static int l_ssh_start(lua_State *L)
{
  return start_job(L, 1);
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
  {"ssh_start", l_ssh_start},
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
