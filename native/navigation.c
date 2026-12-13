/*
Author: WaterRun
Date: 2026-12-13
File: navigation.c
Description: Asynchronous, non-recursive directory enumeration for the workspace tree. No shell extensions or blocking filesystem calls run on the window thread.
*/

#include "yaca.h"
#include <stdlib.h>
#include <string.h>

/* @struct directory_job One bounded worker slot. A slow network volume cannot stall other pages.
 * @field path WCHAR* Owned search pattern ending with a wildcard.
 * @field id LONG Positive id until the worker has finished.
 * @field cancelled LONG Nonzero when its view is gone or has navigated away.
 * @field create int Create only the explicitly selected final directory before enumeration.
 */
typedef struct directory_job {
  WCHAR *path;
  volatile LONG id;
  volatile LONG cancelled;
  int create;
} directory_job;

static directory_job jobs[12];
static LONG sequence;

/* Read a directory on a worker, omitting linked subdirectories. Send one immutable result to Lua.
 * @param argument LPVOID Pointer to the reserved worker slot.
 * @return DWORD result Always zero after releasing resources.
 * @effect Queues UTF-8 entries as a type byte and a NUL-terminated filename. Never enters Lua.
 * @ownership Closes the search handle and releases the job path and result buffer.
 */
static DWORD WINAPI scan_directory(LPVOID argument)
{
  directory_job *job = argument;
  WIN32_FIND_DATAW data;
  size_t used = 0, capacity = 4096;
  unsigned count = 0;
  char *bytes = malloc(capacity);
  DWORD error = 0;
  if (job->create && !job->cancelled) {
    size_t last = wcslen(job->path) - 2;
    job->path[last] = 0;
    if (!CreateDirectoryW(job->path, NULL)) error = GetLastError();
    job->path[last] = L'\\';
  }
  HANDLE search = error || job->cancelled ? INVALID_HANDLE_VALUE : FindFirstFileW(job->path, &data);
  if (search == INVALID_HANDLE_VALUE) {
    if (!error) {
      error = GetLastError();
      if (error == ERROR_FILE_NOT_FOUND) error = 0;
    }
  } else {
    do {
      if (job->cancelled) break;
      if (!wcscmp(data.cFileName, L".") || !wcscmp(data.cFileName, L"..")) continue;
      if (data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) continue;
      if (++count > 8192) break;
      if (!bytes) { error = ERROR_OUTOFMEMORY; break; }
      if (used + 1100 > capacity) {
        char *larger = realloc(bytes, capacity * 2);
        if (!larger) { error = ERROR_OUTOFMEMORY; break; }
        bytes = larger;
        capacity *= 2;
      }
      int n = WideCharToMultiByte(CP_UTF8, 0, data.cFileName, -1, bytes + used + 1, 1099, NULL, NULL);
      if (n <= 0) continue;
      bytes[used] = data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY ? 'd' : 'f';
      used += (size_t)n + 1;
    } while (FindNextFileW(search, &data));
    if (count <= 8192 && !job->cancelled && !error) {
      error = GetLastError();
      if (error == ERROR_NO_MORE_FILES) error = 0;
    }
    FindClose(search);
  }
  if (!job->cancelled) yaca_event_push("folder", job->id, error ? "error" : "done",
      error ? (long long)error : count > 8192 ? -1LL : (long long)count, bytes, used);
  free(bytes);
  free(job->path);
  job->path = NULL;
  InterlockedExchange(&job->id, 0);
  return 0;
}

/* Lua: fs_scan(path, create?) starts an isolated search with a finite number of outstanding requests.
 * @param L lua_State* Absolute UTF-8 directory path and optional explicit creation flag.
 * @return int result Worker id or nil and a startup diagnostic.
 * @effect The worker optionally creates the last path component and enumerates the folder asynchronously.
 * @ownership Transfers the allocated search pattern to the worker and closes the thread handle.
 * @error Raises on invalid strings or allocation failure.
 */
static int l_fs_scan(lua_State *L)
{
  WCHAR *path = yaca_check_wide(L, 1);
  size_t length = wcslen(path);
  WCHAR *pattern = realloc(path, (length + 3) * sizeof(WCHAR));
  if (!pattern) { free(path); return luaL_error(L, "directory allocation failed"); }
  if (!length || wcspbrk(pattern, L"*?")) { free(pattern); return yaca_push_win_error(L, "folder", ERROR_INVALID_NAME); }
  if (pattern[length - 1] != L'\\') pattern[length++] = L'\\';
  pattern[length++] = L'*';
  pattern[length] = 0;
  LONG id = InterlockedIncrement(&sequence);
  for (size_t i = 0; i < sizeof(jobs) / sizeof(jobs[0]); ++i) {
    if (InterlockedCompareExchange(&jobs[i].id, id, 0)) continue;
    jobs[i].cancelled = 0;
    jobs[i].create = lua_toboolean(L, 2);
    jobs[i].path = pattern;
    HANDLE worker = CreateThread(NULL, 0, scan_directory, jobs + i, 0, NULL);
    if (!worker) {
      DWORD error = GetLastError();
      free(pattern);
      jobs[i].path = NULL;
      InterlockedExchange(&jobs[i].id, 0);
      return yaca_push_win_error(L, "directory worker", error);
    }
    CloseHandle(worker);
    lua_pushinteger(L, id);
    return 1;
  }
  free(pattern);
  return yaca_push_win_error(L, "directory workers", ERROR_BUSY);
}

/* Lua: fs_cancel_scan(id) stops enumeration at the next available Windows boundary.
 * @param L lua_State* Worker id from fs_scan.
 * @return int result No values.
 * @effect Signals only the matching worker. A blocked driver call can finish after its tab closes.
 */
static int l_fs_cancel_scan(lua_State *L)
{
  LONG id = (LONG)luaL_checkinteger(L, 1);
  for (size_t i = 0; i < sizeof(jobs) / sizeof(jobs[0]); ++i)
    if (id && jobs[i].id == id) InterlockedExchange(&jobs[i].cancelled, 1);
  return 0;
}

/* Register asynchronous workspace enumeration on the shared native table.
 * @param L lua_State* Lua stack ending in the module table.
 * @return void result No return value.
 * @effect Installs scan and cancellation functions.
 */
void yaca_open_navigation(lua_State *L)
{
  lua_pushcfunction(L, l_fs_scan);
  lua_setfield(L, -2, "fs_scan");
  lua_pushcfunction(L, l_fs_cancel_scan);
  lua_setfield(L, -2, "fs_cancel_scan");
}
