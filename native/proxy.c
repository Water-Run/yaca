/*
Author: WaterRun
Date: 2026-12-29
File: proxy.c
Description: Finds the HTTP proxy that Windows is set to use for an address: a fixed one with its exceptions, or the answer of an automatic configuration script. Called on network worker threads.
*/
#include "yaca.h"

#include <winhttp.h>

/* Milliseconds for each step of fetching a configuration script. */
#define SCRIPT_MS 5000

/* Signature of WinHttpGetIEProxyConfigForCurrentUser, looked up at run time.
 * @param config WINHTTP_CURRENT_USER_IE_PROXY_CONFIG* Receives texts to be released with GlobalFree.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *user_config_fn)(WINHTTP_CURRENT_USER_IE_PROXY_CONFIG *config);

/* Signature of WinHttpOpen, looked up at run time.
 * @param agent LPCWSTR Name of the program.
 * @param access DWORD WINHTTP_ACCESS_TYPE_NO_PROXY.
 * @param proxy LPCWSTR Unused, NULL.
 * @param bypass LPCWSTR Unused, NULL.
 * @param flags DWORD Zero for blocking calls.
 * @return HINTERNET session Handle, or NULL.
 */
typedef HINTERNET (WINAPI *open_session_fn)(LPCWSTR agent, DWORD access, LPCWSTR proxy, LPCWSTR bypass, DWORD flags);

/* Signature of WinHttpSetTimeouts, looked up at run time.
 * @param session HINTERNET Session handle.
 * @param resolve int Milliseconds for the name.
 * @param connect int Milliseconds for the connection.
 * @param send int Milliseconds for sending.
 * @param receive int Milliseconds for receiving.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *set_timeouts_fn)(HINTERNET session, int resolve, int connect, int send, int receive);

/* Signature of WinHttpGetProxyForUrl, looked up at run time.
 * @param session HINTERNET Session handle that keeps the script between calls.
 * @param url LPCWSTR Address to look up.
 * @param options WINHTTP_AUTOPROXY_OPTIONS* Location of the script.
 * @param info WINHTTP_PROXY_INFO* Receives texts to be released with GlobalFree.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *proxy_for_url_fn)(HINTERNET session, LPCWSTR url, WINHTTP_AUTOPROXY_OPTIONS *options,
                                        WINHTTP_PROXY_INFO *info);

static user_config_fn g_user_config;
static proxy_for_url_fn g_proxy_for_url;
static HINTERNET g_session;

/* Loads WinHTTP, which Windows 2000 lacks before Service Pack 3. Without it no proxy is found.
 * @param none No arguments.
 * @return void result No value.
 * @effect Opens one session for the life of the process. Must run before the first worker thread.
 */
void yaca_proxy_prepare(void)
{
  WCHAR path[MAX_PATH];
  UINT length = GetSystemDirectoryW(path, MAX_PATH);
  if (g_user_config || !length || length >= MAX_PATH - 14) return;
  lstrcatW(path, L"\\winhttp.dll");
  HMODULE dll = LoadLibraryW(path);
  if (!dll) return;
  g_user_config = (user_config_fn)(void *)GetProcAddress(dll, "WinHttpGetIEProxyConfigForCurrentUser");
  g_proxy_for_url = (proxy_for_url_fn)(void *)GetProcAddress(dll, "WinHttpGetProxyForUrl");
  open_session_fn start = (open_session_fn)(void *)GetProcAddress(dll, "WinHttpOpen");
  set_timeouts_fn limit = (set_timeouts_fn)(void *)GetProcAddress(dll, "WinHttpSetTimeouts");
  if (g_proxy_for_url && start) g_session = start(L"yaca", WINHTTP_ACCESS_TYPE_NO_PROXY, NULL, NULL, 0);
  if (g_session && limit) limit(g_session, SCRIPT_MS, SCRIPT_MS, SCRIPT_MS, SCRIPT_MS);
}

/* Replaces the source of the settings. Only the test host calls this, so that a test never touches the settings themselves.
 * @param reader FARPROC Function with the signature user_config_fn, or NULL for Windows.
 * @return void result No value.
 * @effect Applies to every later request.
 */
void yaca_proxy_source(FARPROC reader)
{
  static user_config_fn own;
  yaca_proxy_prepare();
  if (!own) own = g_user_config;
  g_user_config = reader ? (user_config_fn)(void *)reader : own;
}

/* Tells whether an address is on this computer or in the local network, where a proxy is never asked.
 * @param host const_char* Name or address literal without brackets.
 * @return int result Nonzero for loopback names and for private or link-local addresses.
 */
static int nearby(const char *host)
{
  unsigned a, b, c, d;
  char rest;
  size_t length = strlen(host);
  if (!_stricmp(host, "localhost") || (length > 10 && !_stricmp(host + length - 10, ".localhost"))) return 1;
  if (strchr(host, ':')) return !strcmp(host, "::1") || !_strnicmp(host, "fe80:", 5)
      || ((host[0] | 0x20) == 'f' && ((host[1] | 0x20) == 'c' || (host[1] | 0x20) == 'd'));
  if (sscanf(host, "%3u.%3u.%3u.%3u%c", &a, &b, &c, &d, &rest) != 4) return 0;
  return a == 127 || a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) || (a == 169 && b == 254);
}

/* Copies a setting to plain characters. Host names in it are ASCII, so anything else becomes a mark that matches nothing.
 * @param text const_WCHAR* Text of Windows, or NULL.
 * @return char* copy Text to be released with free, or NULL without a text or memory.
 */
static char *narrow(const WCHAR *text)
{
  size_t length = text ? wcslen(text) : 0;
  char *copy = length ? malloc(length + 1) : NULL;
  if (!copy) return NULL;
  for (size_t i = 0; i < length; ++i) copy[i] = text[i] < 127 ? (char)text[i] : '\1';
  copy[length] = 0;
  return copy;
}

/* Tells whether a character separates the entries of a proxy setting.
 * @param c char Character of the setting.
 * @return int result Nonzero for a semicolon or white space.
 */
static int between(char c)
{
  return c == ';' || c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

/* Compares a host with a pattern that may contain asterisks, without regard to case.
 * @param pattern const_char* Start of the pattern.
 * @param end const_char* End of the pattern.
 * @param host const_char* Host name.
 * @return int result Nonzero for a complete match.
 */
static int matches(const char *pattern, const char *end, const char *host)
{
  const char *star = NULL;
  const char *mark = NULL;
  while (*host) {
    if (pattern < end && *pattern == '*') {
      star = ++pattern;
      mark = host;
    } else if (pattern < end && tolower((unsigned char)*pattern) == tolower((unsigned char)*host)) {
      ++pattern;
      ++host;
    } else if (star) {
      pattern = star;
      host = ++mark;
    } else return 0;
  }
  while (pattern < end && *pattern == '*') ++pattern;
  return pattern == end;
}

/* Finds a text inside a range.
 * @param from const_char* Start of the range.
 * @param end const_char* End of the range.
 * @param text const_char* Text to find.
 * @return const_char* place First occurrence, or NULL.
 */
static const char *within(const char *from, const char *end, const char *text)
{
  size_t length = strlen(text);
  for (; from + length <= end; ++from)
    if (!strncmp(from, text, length)) return from;
  return NULL;
}

/* Tells whether the exceptions of a fixed proxy name a host.
 * @param list const_char* Patterns such as *.example.com, http://10.* or <local>, or NULL.
 * @param host const_char* Host name.
 * @param port int Port of the service.
 * @param tls int Nonzero for HTTPS.
 * @return int result Nonzero when the host is reached directly.
 */
static int excepted(const char *list, const char *host, int port, int tls)
{
  while (list && *list) {
    while (between(*list)) ++list;
    const char *from = list;
    while (*list && !between(*list)) ++list;
    const char *end = list, *scheme = within(from, end, "://");
    if (from == end) continue;
    if (end - from == 7 && !_strnicmp(from, "<local>", 7)) {
      if (!strchr(host, '.') && !strchr(host, ':')) return 1;
      continue;
    }
    if (scheme) {
      if (scheme - from != (tls ? 5 : 4) || _strnicmp(from, tls ? "https" : "http", scheme - from)) continue;
      from = scheme + 3;
    }
    const char *colon = end;
    while (colon > from && isdigit((unsigned char)colon[-1])) --colon;
    if (colon < end && colon - 1 > from && colon[-1] == ':' && !within(from, colon - 1, ":")) {
      if (strtol(colon, NULL, 10) != port) continue;
      end = colon - 1;
    }
    if (matches(from, end, host)) return 1;
  }
  return 0;
}

/* Takes the proxy for one kind of address out of a setting.
 * @param list const_char* Text such as proxy:8080 or http=one:80;https=two:80, or NULL.
 * @param tls int Nonzero for HTTPS.
 * @param name char* Receives the host name.
 * @param size size_t Room for the host name.
 * @param port int* Receives the port.
 * @return int result Nonzero when the setting names a usable proxy. SOCKS entries are passed over.
 */
static int choose(const char *list, int tls, char *name, size_t size, int *port)
{
  while (list && *list) {
    while (between(*list)) ++list;
    const char *from = list;
    while (*list && !between(*list)) ++list;
    const char *end = list, *sign = within(from, end, "="), *scheme;
    if (from == end) continue;
    if (sign) {
      if (sign - from != (tls ? 5 : 4) || _strnicmp(from, tls ? "https" : "http", sign - from)) continue;
      from = sign + 1;
    }
    scheme = within(from, end, "://");
    if (scheme) {
      if (scheme == from || _strnicmp(from, "http", 4)) continue;
      from = scheme + 3;
    }
    while (end > from && end[-1] == '/') --end;
    const char *digits = end;
    while (digits > from && isdigit((unsigned char)digits[-1])) --digits;
    *port = 80;
    if (digits < end && digits - 1 > from && digits[-1] == ':') {
      *port = (int)strtol(digits, NULL, 10);
      end = digits - 1;
    }
    if (end - from > 2 && *from == '[' && end[-1] == ']') ++from, --end;
    if (end <= from || *port < 1 || *port > 65535 || (size_t)(end - from) >= size) continue;
    int plain = 1;
    for (const char *c = from; c < end; ++c) {
      if (*c <= 32 || *c > 126 || *c == '@') plain = 0;
      name[c - from] = *c;
    }
    name[end - from] = 0;
    if (plain) return 1;
  }
  return 0;
}

/* Applies one pair of a proxy and its exceptions.
 * @param proxy const_WCHAR* Proxy setting, or NULL.
 * @param bypass const_WCHAR* Exceptions, or NULL.
 * @param host const_char* Host name of the service.
 * @param port int Port of the service.
 * @param tls int Nonzero for HTTPS.
 * @param name char* Receives the host name of the proxy.
 * @param size size_t Room for the host name.
 * @param proxy_port int* Receives the port of the proxy.
 * @return int result Nonzero when the service is reached through a proxy.
 */
static int apply(const WCHAR *proxy, const WCHAR *bypass, const char *host, int port, int tls, char *name, size_t size,
                 int *proxy_port)
{
  char *list = narrow(proxy), *exceptions = narrow(bypass);
  int found = list && !excepted(exceptions, host, port, tls) && choose(list, tls, name, size, proxy_port);
  free(list);
  free(exceptions);
  return found;
}

/* Finds the proxy that this account uses for a service.
 * @param host const_char* Host name or address literal of the service.
 * @param port int Port of the service.
 * @param tls int Nonzero for HTTPS.
 * @param name char* Receives the host name of the proxy.
 * @param size size_t Room for the host name.
 * @param proxy_port int* Receives the port of the proxy.
 * @return int result Nonzero when a proxy applies, 0 for a direct connection.
 * @effect Reads the Internet settings. May fetch a configuration script, which takes some seconds when its server is silent.
 */
int yaca_windows_proxy(const char *host, int port, int tls, char *name, size_t size, int *proxy_port)
{
  WINHTTP_CURRENT_USER_IE_PROXY_CONFIG config;
  int found = 0, settled = 0;
  if (!g_user_config || nearby(host)) return 0;
  memset(&config, 0, sizeof(config));
  if (!g_user_config(&config)) return 0;
  if (config.lpszAutoConfigUrl && *config.lpszAutoConfigUrl && g_session) {
    WINHTTP_AUTOPROXY_OPTIONS options;
    WINHTTP_PROXY_INFO info;
    char address[300];
    WCHAR url[300];
    memset(&options, 0, sizeof(options));
    memset(&info, 0, sizeof(info));
    options.dwFlags = WINHTTP_AUTOPROXY_CONFIG_URL;
    options.lpszAutoConfigUrl = config.lpszAutoConfigUrl;
    options.fAutoLogonIfChallenged = TRUE;
    int bracket = strchr(host, ':') != NULL;
    snprintf(address, sizeof(address), "%s://%s%s%s:%d/", tls ? "https" : "http", bracket ? "[" : "", host, bracket ? "]" : "", port);
    settled = MultiByteToWideChar(CP_ACP, 0, address, -1, url, 300) > 0 && g_proxy_for_url(g_session, url, &options, &info) != 0;
    if (settled && info.dwAccessType == WINHTTP_ACCESS_TYPE_NAMED_PROXY)
      found = apply(info.lpszProxy, info.lpszProxyBypass, host, port, tls, name, size, proxy_port);
    if (info.lpszProxy) GlobalFree(info.lpszProxy);
    if (info.lpszProxyBypass) GlobalFree(info.lpszProxyBypass);
  }
  /* As in Internet Explorer, the fixed proxy serves when the script is out of reach. */
  if (!settled) found = apply(config.lpszProxy, config.lpszProxyBypass, host, port, tls, name, size, proxy_port);
  if (config.lpszAutoConfigUrl) GlobalFree(config.lpszAutoConfigUrl);
  if (config.lpszProxy) GlobalFree(config.lpszProxy);
  if (config.lpszProxyBypass) GlobalFree(config.lpszProxyBypass);
  return found;
}
