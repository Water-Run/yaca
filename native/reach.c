/*
Author: WaterRun
Date: 2026-12-30
File: reach.c
Description: Keeps the window responsive when a network folder does not answer. Windows waits up to a minute for a server that is gone, so a background thread asks first and the window thread waits for it only a few seconds.
*/
#include "yaca.h"

/* Longest time in milliseconds that the window thread waits for a server, and for one that did not answer before. */
#define PATIENCE 4000
#define SECOND_CHANCE 400
/* Time in milliseconds after which a server that answered, and one that did not, is asked again. */
#define FRESH 5000
#define STALE 10000
/* Shares and network drives observed at the same time. */
#define ROOTS 16

/* @struct network_root One share or network drive.
 * @field name WCHAR[MAX_PATH] Root folder with a backslash at the end, empty for a free row.
 * @field done HANDLE Event that is set while no question is under way.
 * @field started DWORD Tick count of the last question.
 * @field checked DWORD Tick count of the last answer.
 * @field busy LONG Nonzero while a thread uses this row.
 * @field alive LONG Nonzero when the last question was answered.
 * @field known LONG Nonzero once a question has ended.
 */
typedef struct network_root {
  WCHAR name[MAX_PATH];
  HANDLE done;
  DWORD started;
  DWORD checked;
  volatile LONG busy;
  volatile LONG alive;
  volatile LONG known;
} network_root;

static network_root g_roots[ROOTS];
static int g_guarding;

/* Find the share or network drive that a path belongs to. Asks no server.
 * @param path const_WCHAR* Absolute path, also in the extended form.
 * @param name WCHAR* Receives the root folder with a backslash at the end, room for MAX_PATH characters.
 * @return int result Nonzero for a path on the network, 0 for any other path.
 */
static int network_name(const WCHAR *path, WCHAR *name)
{
  WCHAR drive[3], target[MAX_PATH];
  size_t length = 0;
  int parts = 0;
  if (!wcsncmp(path, L"\\\\?\\", 4)) path += 4;
  if (((path[0] >= L'A' && path[0] <= L'Z') || (path[0] >= L'a' && path[0] <= L'z')) && path[1] == L':') {
    drive[0] = path[0];
    drive[1] = L':';
    drive[2] = 0;
    if (!QueryDosDeviceW(drive, target, MAX_PATH)) return 0;
    if (wcsncmp(target, L"\\Device\\LanmanRedirector", 24) && wcsncmp(target, L"\\Device\\Mup", 11) &&
        wcsncmp(target, L"\\Device\\WebDavRedirector", 24) && wcsncmp(target, L"\\??\\UNC\\", 8)) return 0;
    wsprintfW(name, L"%c:\\", drive[0]);
    return 1;
  }
  if (!wcsncmp(path, L"UNC\\", 4)) path += 4;
  else if (path[0] == L'\\' && path[1] == L'\\' && path[2] != L'.' && path[2] != L'?') path += 2;
  else return 0;
  name[length++] = L'\\';
  name[length++] = L'\\';
  while (*path && length < MAX_PATH - 2) {
    if (*path == L'\\' && ++parts == 2) break;
    name[length++] = *path++;
  }
  name[length++] = L'\\';
  name[length] = 0;
  return 1;
}

/* Read server and share out of the target of a drive letter. Asks no server.
 * @param target const_WCHAR* Target as Windows keeps it, such as \??\UNC\server\share or
 *        \Device\LanmanRedirector\;Z:0000000000012345\server\share.
 * @param share WCHAR* Receives \\server\share without a backslash at the end, room for MAX_PATH characters.
 * @return int result Nonzero for a share, 0 for a local disk or a folder.
 */
int yaca_share_name(const WCHAR *target, WCHAR *share)
{
  if (!wcsncmp(target, L"\\??\\UNC\\", 8)) target += 7;
  else {
    const WCHAR *mark = NULL;
    for (const WCHAR *next = target; (next = wcsstr(next, L"\\;")) != NULL; next += 2) mark = next;
    if (!mark || !(target = wcschr(mark + 2, L'\\'))) return 0;
  }
  int length = lstrlenW(target);
  while (length && target[length - 1] == L'\\') length--;
  if (length < 4 || length + 2 > MAX_PATH) return 0;
  share[0] = L'\\';
  lstrcpynW(share + 1, target, length + 1);
  return wcschr(share + 2, L'\\') != NULL;
}

/* Name a file on a network drive by its share, which also programs of another logon session understand.
 * @param path WCHAR* Absolute path, replaced in place when its letter stands for a share.
 * @param capacity size_t Characters that fit.
 * @return void result Leaves any other path and a result that does not fit as they are.
 */
void yaca_share_path(WCHAR *path, size_t capacity)
{
  WCHAR drive[3] = {path[0], path[1], 0}, target[MAX_PATH], share[MAX_PATH];
  if (path[0] == 0 || path[1] != L':' || path[2] != L'\\') return;
  if (!QueryDosDeviceW(drive, target, MAX_PATH) || !yaca_share_name(target, share)) return;
  size_t front = wcslen(share), rest = wcslen(path + 2) + 1;
  if (front + rest > capacity) return;
  memmove(path + front, path + 2, rest * sizeof(WCHAR));
  memcpy(path, share, front * sizeof(WCHAR));
}

/* Ask a server for its folder, however long that takes.
 * @param parameter LPVOID Pointer to the network_root owned by this thread.
 * @return DWORD result Always 0.
 * @effect Records the answer. Any answer other than a lost connection counts as one, also a refusal.
 */
static DWORD WINAPI ask_server(LPVOID parameter)
{
  network_root *root = parameter;
  DWORD code = GetFileAttributesW(root->name) == INVALID_FILE_ATTRIBUTES ? GetLastError() : ERROR_SUCCESS;
  root->alive = code != ERROR_BAD_NETPATH && code != ERROR_REM_NOT_LIST && code != ERROR_NETNAME_DELETED &&
                code != ERROR_SEM_TIMEOUT && code != ERROR_NO_NET_OR_BAD_PATH && code != ERROR_NO_NETWORK &&
                code != ERROR_NETWORK_UNREACHABLE && code != ERROR_HOST_UNREACHABLE;
  root->checked = GetTickCount();
  root->known = 1;
  InterlockedExchange(&root->busy, 0);
  SetEvent(root->done);
  return 0;
}

/* Ask whether the server of a path answers, and remember the outcome for some seconds.
 * @param path const_WCHAR* Absolute path, also in the extended form.
 * @param patience DWORD Longest wait in milliseconds, 0 to start the question only. That also asks a server again that has
 *        just failed to answer, as the user may have connected the network in the meantime.
 * @return int result Zero when the path is on the network and its server has not answered in time, otherwise nonzero.
 * @effect Waits for the thread that asks. The thread goes on, so a slow server counts once it has answered.
 */
static int ask_reachable(const WCHAR *path, DWORD patience)
{
  WCHAR name[MAX_PATH];
  network_root *root = NULL;
  DWORD now = GetTickCount();
  if (!g_guarding || !network_name(path, name)) return 1;
  for (int i = 0; i < ROOTS && !root; i++) {
    if (!lstrcmpiW(g_roots[i].name, name)) root = &g_roots[i];
  }
  if (!root) {
    /* Take a free row, or the one that was used longest ago. */
    for (int i = 0; i < ROOTS; i++) {
      if (g_roots[i].busy) continue;
      if (!g_roots[i].name[0]) { root = &g_roots[i]; break; }
      if (!root || now - g_roots[i].checked > now - root->checked) root = &g_roots[i];
    }
    if (root && !root->done) root->done = CreateEventW(NULL, TRUE, TRUE, NULL);
    if (!root || !root->done) return 1;
    lstrcpyW(root->name, name);
    root->checked = now - STALE;
    root->alive = root->known = 0;
  }
  if (!root->busy) {
    if (now - root->checked < (root->alive ? FRESH : patience ? STALE : 0)) return root->alive;
    ResetEvent(root->done);
    root->started = now;
    root->busy = 1;
    HANDLE thread = CreateThread(NULL, 0, ask_server, root, 0, NULL);
    if (!thread) {
      root->busy = 0;
      SetEvent(root->done);
      return 1;
    }
    CloseHandle(thread);
  }
  /* A question that is under way for longer has shown already that the server does not answer. */
  DWORD spent = now - root->started;
  if (root->known && !root->alive) patience = min(patience, SECOND_CHANCE);
  if (WaitForSingleObject(root->done, spent < patience ? patience - spent : 0) != WAIT_OBJECT_0) return 0;
  return root->alive;
}

/* Ask whether the server of a path answers, as the declaration in yaca.h describes.
 * @param path const_WCHAR* Absolute path, also in the extended form.
 * @return int result Zero for a server that does not answer.
 */
int yaca_reachable(const WCHAR *path)
{
  return ask_reachable(path, PATIENCE);
}

/* Lua: fs_guard_network(on) decides whether file functions give up early on servers that do not answer.
 * @param L lua_State* Boolean, true in a program with a window.
 * @return int result No values.
 * @effect Applies to this process from the next call on.
 */
static int l_fs_guard_network(lua_State *L)
{
  g_guarding = lua_toboolean(L, 1);
  return 0;
}

/* Lua: fs_remote(path) tells whether a path is on the network.
 * @param L lua_State* Absolute path.
 * @return int result True for a share and for a drive letter that stands for one. The server is not asked.
 * @error Raises on an invalid UTF-8 path.
 */
static int l_fs_remote(lua_State *L)
{
  WCHAR *path = yaca_check_wide(L, 1), name[MAX_PATH];
  int remote = network_name(path, name);
  free(path);
  lua_pushboolean(L, remote);
  return 1;
}

/* Lua: fs_answers(path, milliseconds?) tells whether a path can be used without a long wait for its server.
 * @param L lua_State* Absolute path and the longest wait, 0 to start the question only.
 * @return int result False only for a path on the network whose server has not answered.
 * @effect Without a second argument it may wait a few seconds the first time.
 * @error Raises on an invalid UTF-8 path.
 */
static int l_fs_answers(lua_State *L)
{
  WCHAR *path = yaca_check_wide(L, 1);
  lua_Integer patience = luaL_optinteger(L, 2, PATIENCE);
  int answers = ask_reachable(path, patience < 0 ? 0 : patience > PATIENCE ? PATIENCE : (DWORD)patience);
  free(path);
  lua_pushboolean(L, answers);
  return 1;
}

static const luaL_Reg reach_functions[] = {
  {"fs_answers", l_fs_answers},
  {"fs_guard_network", l_fs_guard_network},
  {"fs_remote", l_fs_remote},
  {NULL, NULL}
};

/* Registers the functions of this file into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions in place.
 */
void yaca_open_reach(lua_State *L)
{
  luaL_setfuncs(L, reach_functions, 0);
}
