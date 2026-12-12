/*
Author: WaterRun
Date: 2026-12-12
File: ssh_fixture.c
Description: Optional development-only libssh peer. Generates disposable identities and accepts exactly three loopback sessions from test/ssh.lua. No shell is attached or executed.
*/

#include <winsock2.h>
#include <windows.h>
#include <libssh/libssh.h>
#include <libssh/server.h>
#include <stdio.h>
#include <string.h>

/* Serve one synthetic channel on the existing local socket.
 * @param session ssh_session A fresh connection from the fixture client.
 * @param stage int Zero for a pin rejection, one for a test password, two for a disposable public key.
 * @param client ssh_key Ephemeral key associated with this run.
 * @return int result True for the expected complete exchange.
 * @effect Writes only a fixed message and exit status. No request is executed.
 * @ownership Releases each parsed message and the created session channel.
 */
static int exchange(ssh_session session, int stage, ssh_key client)
{
  long timeout = 10;
  ssh_options_set(session, SSH_OPTIONS_TIMEOUT, &timeout);
  ssh_set_auth_methods(session, SSH_AUTH_METHOD_PASSWORD | SSH_AUTH_METHOD_PUBLICKEY);
  if (ssh_handle_key_exchange(session) != SSH_OK) return 0;
  int attempts = 0, authenticated = 0, sent = 0;
  ssh_channel channel = NULL;
  for (int i = 0; i < 32; ++i) {
    ssh_message msg = ssh_message_get(session);
    if (!msg) break;
    int kind = ssh_message_type(msg);
    int method = ssh_message_subtype(msg);
    int handled = 0;
    if (kind == SSH_REQUEST_AUTH) {
      ++attempts;
      const char *user = ssh_message_auth_user(msg);
      if (stage && user && !strcmp(user, "fixture")) {
        if (stage == 1 && method == SSH_AUTH_METHOD_PASSWORD) {
          const char *password = ssh_message_auth_password(msg);
          authenticated = password && !strcmp(password, "fixture-only");
        } else if (stage == 2 && method == SSH_AUTH_METHOD_PUBLICKEY) {
          ssh_key offered = ssh_message_auth_pubkey(msg);
          if (offered && !ssh_key_cmp(offered, client, SSH_KEY_CMP_PUBLIC)) {
            int state = ssh_message_auth_publickey_state(msg);
            if (state == SSH_PUBLICKEY_STATE_NONE) {
              ssh_message_auth_reply_pk_ok_simple(msg);
              handled = 1;
            } else authenticated = state == SSH_PUBLICKEY_STATE_VALID;
          }
        }
        if (authenticated) {
          ssh_message_auth_reply_success(msg, 0);
          handled = 1;
        }
      }
      if (!handled) ssh_message_auth_set_methods(msg, SSH_AUTH_METHOD_PASSWORD | SSH_AUTH_METHOD_PUBLICKEY);
    } else if (authenticated && kind == SSH_REQUEST_CHANNEL_OPEN && method == SSH_CHANNEL_SESSION && !channel) {
      channel = ssh_message_channel_request_open_reply_accept(msg);
      handled = channel != NULL;
    } else if (channel && kind == SSH_REQUEST_CHANNEL && method == SSH_CHANNEL_REQUEST_EXEC) {
      const char *command = ssh_message_channel_request_command(msg);
      if (command && !strcmp(command, "fixture-message")) {
        ssh_message_channel_request_reply_success(msg);
        sent = ssh_channel_write(channel, "fixture response", 16) == 16;
        ssh_channel_request_send_exit_status(channel, 0);
        ssh_channel_send_eof(channel);
        ssh_channel_close(channel);
        handled = 1;
      }
    }
    if (!handled) ssh_message_reply_default(msg);
    ssh_message_free(msg);
    if (sent) { Sleep(150); break; }
  }
  if (channel) ssh_channel_free(channel);
  return stage == 0 ? attempts == 0 : sent && authenticated;
}

/* Run the fixed client against an exclusive IPv4 loopback listener and fresh RSA keys.
 * @param none No command-line credentials, paths or addresses are accepted.
 * @return int result Zero only after both positive sessions and the pin refusal.
 * @effect Spawns the project's isolated console test client. The test binds no external interface.
 * @ownership Releases the private key file, process handles, sockets, hashes and libssh state.
 */
int main(void)
{
  WSADATA sockets;
  if (WSAStartup(MAKEWORD(2,2), &sockets)) return 1;
  ssh_init();
  int failed = 1, created = 0, skip_config = 0;
  SOCKET listener = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in local = {0};
  local.sin_family = AF_INET;
  local.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  int size = sizeof(local);
  unsigned char *hash = NULL;
  size_t count = 0;
  char *pin = NULL;
  ssh_key client = NULL, host = NULL;
  ssh_bind server = ssh_bind_new();
  PROCESS_INFORMATION process = {0};
  char file[128], cmd[1024], absolute[MAX_PATH];
  STARTUPINFOA startup = {0};
  startup.cb = sizeof(startup);
  if (!server || bind(listener, (struct sockaddr *)&local, size) || listen(listener, 1) ||
      getsockname(listener, (struct sockaddr *)&local, &size)) goto done;
  if (ssh_pki_generate(SSH_KEYTYPE_RSA, 2048, &host) || ssh_pki_generate(SSH_KEYTYPE_RSA, 2048, &client)) goto done;
  if (ssh_get_publickey_hash(host, SSH_PUBLICKEY_HASH_SHA256, &hash, &count)) goto done;
  pin = ssh_get_fingerprint_hash(SSH_PUBLICKEY_HASH_SHA256, hash, count);
  if (!pin || ssh_bind_options_set(server, SSH_BIND_OPTIONS_PROCESS_CONFIG, &skip_config) ||
      ssh_bind_options_set(server, SSH_BIND_OPTIONS_IMPORT_KEY, host)) goto done;
  host = NULL;
  snprintf(file, sizeof(file), "build\\ssh-check-%lu-%lu.pem", GetCurrentProcessId(), GetTickCount());
  if (GetFileAttributesA(file) != INVALID_FILE_ATTRIBUTES) goto done;
  if (ssh_pki_export_privkey_file_format(client, NULL, NULL, NULL, file, SSH_FILE_FORMAT_PEM)) goto done;
  created = 1;
  DWORD length = GetFullPathNameA(file, MAX_PATH, absolute, NULL);
  if (!length || length >= MAX_PATH) goto done;
  snprintf(cmd, sizeof(cmd), "build\\host\\lua.exe test\\ssh.lua %u %s \"%s\"", ntohs(local.sin_port), pin, absolute);
  if (!CreateProcessA("build\\host\\lua.exe", cmd, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, NULL, &startup, &process)) goto done;
  for (int i = 0; i < 3; ++i) {
    fd_set reads;
    FD_ZERO(&reads);
    FD_SET(listener, &reads);
    struct timeval wait = {15,0};
    if (select(0, &reads, NULL, NULL, &wait) < 1) {
      fprintf(stderr, "Fixture client did not open session %d\n", i + 1);
      goto done;
    }
    SOCKET peer = accept(listener, NULL, NULL);
    if (peer == INVALID_SOCKET) goto done;
    ssh_session session = ssh_new();
    if (!session) { closesocket(peer); goto done; }
    int ok = ssh_bind_accept_fd(server, session, peer) == SSH_OK && exchange(session, i, client);
    if (!ok) fprintf(stderr, "SSH fixture stage %d: %s\n", i, ssh_get_error(session));
    ssh_disconnect(session);
    ssh_free(session);
    if (!ok) goto done;
  }
  if (WaitForSingleObject(process.hProcess, 10000) == WAIT_OBJECT_0) {
    DWORD status = 1;
    if (GetExitCodeProcess(process.hProcess, &status) && status == 0) failed = 0;
  }
done:
  if (process.hProcess) {
    if (WaitForSingleObject(process.hProcess, 0) == WAIT_TIMEOUT) {
      TerminateProcess(process.hProcess, 1);
      WaitForSingleObject(process.hProcess, 5000);
    }
    CloseHandle(process.hProcess);
    CloseHandle(process.hThread);
  }
  if (created) DeleteFileA(file);
  if (listener != INVALID_SOCKET) closesocket(listener);
  if (server) ssh_bind_free(server);
  if (host) ssh_key_free(host);
  if (client) ssh_key_free(client);
  if (hash) ssh_clean_pubkey_hash(&hash);
  if (pin) ssh_string_free_char(pin);
  ssh_finalize();
  WSACleanup();
  puts(failed ? "SSH fixture FAILED" : "SSH host pin, password, public key, output and exit status PASS");
  return failed;
}
