/*
Author: WaterRun
Date: 2026-12-30
File: login.c
Description: Signs in to a proxy with the Windows account in use, through the security functions of the system (Negotiate and NTLM). Called on network worker threads.
*/
#define SECURITY_WIN32
#include "yaca.h"

#include <mbedtls/base64.h>
#include <security.h>

/* Largest token accepted in either direction, in bytes. A ticket with many groups stays below it. */
#define TOKEN_BYTES 49152

/* @struct yaca_login Conversation with one proxy.
 * @field table PSecurityFunctionTableW Functions of the system.
 * @field credential CredHandle The Windows account in use.
 * @field context CtxtHandle State between two messages.
 * @field started int Nonzero once context is valid.
 * @field target WCHAR[300] Name of the proxy as a service.
 */
struct yaca_login {
  PSecurityFunctionTableW table;
  CredHandle credential;
  CtxtHandle context;
  int started;
  WCHAR target[300];
};

/* Signature of InitSecurityInterfaceW, looked up at run time.
 * @param none No arguments.
 * @return PSecurityFunctionTableW table Functions, valid while the library is loaded, or NULL.
 */
typedef PSecurityFunctionTableW (WINAPI *security_table_fn)(void);

/* Prepares a login.
 * @param scheme const_char* Negotiate or NTLM.
 * @param host const_char* Host name of the proxy.
 * @return struct_yaca_login* login Conversation to be released with yaca_login_close, or NULL when the system has none.
 */
struct yaca_login *yaca_login_open(const char *scheme, const char *host)
{
  WCHAR path[MAX_PATH], package[16];
  char target[300];
  TimeStamp until;
  UINT length = GetSystemDirectoryW(path, MAX_PATH);
  if (!length || length >= MAX_PATH - 14) return NULL;
  lstrcatW(path, L"\\secur32.dll");
  HMODULE dll = LoadLibraryW(path);
  security_table_fn functions = dll ? (security_table_fn)(void *)GetProcAddress(dll, "InitSecurityInterfaceW") : NULL;
  struct yaca_login *login = functions ? calloc(1, sizeof(*login)) : NULL;
  if (!login) return NULL;
  login->table = functions();
  snprintf(target, sizeof(target), "HTTP/%s", host);
  if (login->table && MultiByteToWideChar(CP_ACP, 0, target, -1, login->target, 300) &&
      MultiByteToWideChar(CP_ACP, 0, scheme, -1, package, 16) &&
      login->table->AcquireCredentialsHandleW(NULL, package, SECPKG_CRED_OUTBOUND, NULL, NULL, NULL, NULL,
                                              &login->credential, &until) == SEC_E_OK) return login;
  free(login);
  return NULL;
}

/* Makes the next message for the proxy.
 * @param login struct_yaca_login* Conversation.
 * @param challenge const_char* Last message of the proxy in Base64, empty at the beginning.
 * @return char* reply Message in Base64 to be released with free, or NULL when the login cannot go on.
 */
char *yaca_login_step(struct yaca_login *login, const char *challenge)
{
  size_t received = 0, written = 0;
  unsigned char *input = malloc(TOKEN_BYTES), *output = malloc(TOKEN_BYTES);
  char *reply = NULL;
  if (input && output && (!*challenge) == !login->started &&
      (!*challenge || mbedtls_base64_decode(input, TOKEN_BYTES, &received, (const unsigned char *)challenge, strlen(challenge)) == 0)) {
    SecBuffer in = {(unsigned long)received, SECBUFFER_TOKEN, input}, out = {TOKEN_BYTES, SECBUFFER_TOKEN, output};
    SecBufferDesc given = {SECBUFFER_VERSION, 1, &in}, made = {SECBUFFER_VERSION, 1, &out};
    unsigned long attributes = 0;
    TimeStamp until;
    SECURITY_STATUS status = login->table->InitializeSecurityContextW(
        &login->credential, login->started ? &login->context : NULL, login->target, ISC_REQ_CONNECTION, 0,
        SECURITY_NATIVE_DREP, received ? &given : NULL, 0, &login->context, &made, &attributes, &until);
    if (status >= 0) login->started = 1;
    if (status == SEC_I_COMPLETE_NEEDED || status == SEC_I_COMPLETE_AND_CONTINUE)
      status = login->table->CompleteAuthToken(&login->context, &made);
    size_t room = out.cbBuffer * 4u / 3 + 8;
    if (status >= 0 && out.cbBuffer && (reply = malloc(room)) != NULL &&
        mbedtls_base64_encode((unsigned char *)reply, room, &written, output, out.cbBuffer) != 0) {
      free(reply);
      reply = NULL;
    }
  }
  free(input);
  free(output);
  return reply;
}

/* Ends a login.
 * @param login struct_yaca_login* Conversation, or NULL.
 * @return void result The pointer is invalid afterwards.
 */
void yaca_login_close(struct yaca_login *login)
{
  if (!login) return;
  if (login->started) login->table->DeleteSecurityContext(&login->context);
  login->table->FreeCredentialsHandle(&login->credential);
  free(login);
}
