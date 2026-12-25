/*
Author: WaterRun
Date: 2026-12-25
File: backup.c
Description: Background comparison and atomic publication of a single portable conversation XML. Never copies configuration, credentials or working files.
*/

#include "yaca.h"
#include <stdlib.h>
#include <string.h>

/* @struct backup_job One asynchronous comparison or explicit synchronization request.
 * @field id LONG Event identity, zero for an available worker slot.
 * @field cancelled LONG Cancellation request from the UI.
 * @field copy int Nonzero to create or refresh the backup.
 * @field salvage int Nonzero for a raw recovery copy that must never replace an existing backup.
 * @field root_units int UTF-16 length of the instance root before the CONTEXT suffix.
 * @field selection char[] Expected volume, file index, creation and modification times.
 * @field size DWORD Expected XML length in bytes.
 * @field reference char[] Stable uppercase Context ID, empty for a damaged document.
 * @field digest unsigned_char[] Selected SHA-256 for each copy or any unidentifiable source.
 * @field source WCHAR* Existing absolute extended path of the conversation XML.
 * @field target WCHAR* Validated extended path in the instance backup mirror.
 */
typedef struct backup_job {
  volatile LONG id, cancelled;
  int copy, salvage;
  int root_units;
  char selection[5 * sizeof(DWORD) + sizeof(FILETIME)];
  DWORD size;
  char reference[17];
  unsigned char digest[32];
  WCHAR *source, *target;
} backup_job;

static backup_job workers[4];
static LONG serial;

/* Check every component below the drive or UNC share, rejecting links and non-directory nodes.
 * @param path WCHAR* Writable extended file path with drive or UNC root.
 * @param create int Nonzero to make missing directories.
 * @return DWORD result Windows error or ERROR_SUCCESS.
 * @effect Creates missing target directories for an explicit copy only, restoring all separators.
 */
static DWORD parents(WCHAR *path, int create)
{
  WCHAR *part;
  if (!wcsncmp(path, L"\\\\?\\UNC\\", 8)) {
    part = wcschr(path + 8, L'\\');
    if (part) part = wcschr(part + 1, L'\\');
    if (!part) return ERROR_INVALID_NAME;
    part++;
  } else if (!wcsncmp(path, L"\\\\?\\", 4) && path[4] && path[5] == L':' && path[6] == L'\\') {
    part = path + 7;
  } else return ERROR_INVALID_NAME;
  for (WCHAR *edge; (edge = wcschr(part, L'\\')) != NULL; part = edge + 1) {
    *edge = 0;
    DWORD attr = GetFileAttributesW(path);
    if (create && attr == INVALID_FILE_ATTRIBUTES && (GetLastError() == ERROR_PATH_NOT_FOUND || GetLastError() == ERROR_FILE_NOT_FOUND)) {
      if (CreateDirectoryW(path, NULL) || GetLastError() == ERROR_ALREADY_EXISTS) attr = GetFileAttributesW(path);
    }
    DWORD error = attr == INVALID_FILE_ATTRIBUTES ? GetLastError() :
        (!(attr & FILE_ATTRIBUTE_DIRECTORY) || (attr & FILE_ATTRIBUTE_REPARSE_POINT)) ? ERROR_ACCESS_DENIED : 0;
    *edge = L'\\';
    if (error) return error;
  }
  return 0;
}

/* Read a regular file as a snapshot. Callers replacing the primary XML wait for active backups to close.
 * @param path const_WCHAR* Full extended path.
 * @return HANDLE result Read handle or INVALID_HANDLE_VALUE.
 * @ownership The caller closes every successful handle.
 * @effect Opens a file without following its final reparse point.
 */
static HANDLE snapshot(const WCHAR *path)
{
  HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                           FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN, NULL);
  if (file == INVALID_HANDLE_VALUE) return file;
  BY_HANDLE_FILE_INFORMATION info;
  if (!GetFileInformationByHandle(file, &info) || (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
      info.nFileSizeHigh || info.nFileSizeLow > 32UL * 1024 * 1024) {
    CloseHandle(file);
    SetLastError(ERROR_INVALID_DATA);
    return INVALID_HANDLE_VALUE;
  }
  return file;
}

/* Compare or stream a bounded snapshot in fixed-size chunks without a second in-memory document.
 * @param job backup_job* Active work slot.
 * @param input HANDLE Local conversation stream.
 * @param other HANDLE Previous backup for comparison or private temporary file for writing.
 * @param write int Nonzero to write instead of comparing.
 * @return DWORD result ERROR_CRC for different bytes, zero for success or another Windows error.
 * @effect Reads the input and checks for cancellation between chunks.
 */
static DWORD transfer(backup_job *job, HANDLE input, HANDLE other, int write)
{
  char a[16384], b[16384];
  DWORD n, m;
  while (!job->cancelled) {
    if (!ReadFile(input, a, sizeof(a), &n, NULL)) return GetLastError();
    if (write) {
      if (n && !yaca_write_all(other, a, n)) return GetLastError();
    } else {
      if (!ReadFile(other, b, sizeof(b), &m, NULL)) return GetLastError();
      if (m != n || memcmp(a, b, n)) return ERROR_CRC;
    }
    if (!n) return 0;
  }
  return ERROR_CANCELLED;
}

/* Read the stable identifier in the canonical header emitted by context.lua.
 * @param file HANDLE Open bounded XML snapshot.
 * @param id char* Output storage for exactly 16 uppercase hexadecimal characters and a terminator.
 * @return DWORD result Zero for a recognized identifier, otherwise a file or format error.
 * @effect Repositions the file for reading and leaves it at the start on success.
 */
static DWORD read_identity(HANDLE file, char *id)
{
  char head[8193];
  DWORD got;
  if (SetFilePointer(file, 0, NULL, FILE_BEGIN) == INVALID_SET_FILE_POINTER ||
      !ReadFile(file, head, sizeof(head) - 1, &got, NULL)) return GetLastError();
  head[got] = 0;
  const char *name = strstr(head, "<Header><Name");
  const char *open = name ? name + strlen("<Header><Name") : NULL;
  if (!open || (*open != '>' && *open != ' ')) return ERROR_INVALID_DATA;
  const char *start = strchr(open, '>');
  const char *value = start ? strchr(start + 1, '<') : NULL;
  if (!value || strncmp(value, "</Name><Id>", strlen("</Name><Id>"))) return ERROR_INVALID_DATA;
  value += strlen("</Name><Id>");
  if (strspn(value, "0123456789ABCDEF") != 16 || strncmp(value + 16, "</Id><CreatedAt>", strlen("</Id><CreatedAt>")))
    return ERROR_INVALID_DATA;
  memcpy(id, value, 16);
  id[16] = 0;
  if (SetFilePointer(file, 0, NULL, FILE_BEGIN) == INVALID_SET_FILE_POINTER) return GetLastError();
  return ERROR_SUCCESS;
}

/* Bind a freshly opened source to the actual conversation selected before queueing.
 * @param job const_backup_job* Immutable selection copied out of Lua.
 * @param input HANDLE Newly opened source at offset zero.
 * @return DWORD result Zero with the file rewound, otherwise a conflict or read error.
 * @effect Reads the canonical header or verifies the complete bytes of an unreadable XML.
 * @ownership Borrows input and never closes it.
 */
static DWORD check_source(const backup_job *job, HANDLE input)
{
  BY_HANDLE_FILE_INFORMATION info;
  DWORD err = yaca_check_revision(input, job->reference[0] ? NULL : job->digest, job->selection, &info);
  if (err) return err;
  if (info.nFileSizeLow != job->size) return ERROR_REVISION_MISMATCH;
  if (!job->reference[0])
    return SetFilePointer(input, 0, NULL, FILE_BEGIN) == INVALID_SET_FILE_POINTER ? GetLastError() : ERROR_SUCCESS;
  char id[17];
  err = read_identity(input, id);
  if (err) return err;
  return strcmp(id, job->reference) ? ERROR_REVISION_MISMATCH : ERROR_SUCCESS;
}

/* Save an older conversation under Retained\<id>\CONTEXT before its title is reused.
 * @param job backup_job* Active writer holding the normal destination lock.
 * @param input HANDLE Freshly verified source XML.
 * @param previous HANDLE Existing destination snapshot.
 * @return DWORD result Zero for the same identity or an independently verified retained copy.
 * @effect Never replaces a retained file. Unknown identities or any copy failure block publication.
 * @ownership Releases the temporary path and its own handles. The caller owns both snapshots.
 */
static DWORD retain_previous(backup_job *job, HANDLE input, HANDLE previous)
{
  char incoming[17], prior[17];
  DWORD err = read_identity(input, incoming);
  if (!err) err = read_identity(previous, prior);
  if (err || !strcmp(incoming, prior)) return err;
  size_t root = (size_t)job->root_units;
  WCHAR *path = malloc((wcslen(job->target) + 32) * sizeof(WCHAR));
  if (!path) return ERROR_NOT_ENOUGH_MEMORY;
  memcpy(path, job->target, root * sizeof(WCHAR));
  wcscpy(path + root, L"\\Retained\\");
  WCHAR *name = path + wcslen(path);
  for (int i = 0; i < 16; ++i) name[i] = (WCHAR)prior[i];
  wcscpy(name + 16, job->target + root);
  err = parents(path, 1);
  int created = 0;
  if (!err) {
    HANDLE copy = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (copy != INVALID_HANDLE_VALUE) {
      created = 1;
      err = transfer(job, previous, copy, 1);
      if (!err && !FlushFileBuffers(copy)) err = GetLastError();
      CloseHandle(copy);
      if (!err && SetFilePointer(previous, 0, NULL, FILE_BEGIN) == INVALID_SET_FILE_POINTER) err = GetLastError();
    } else {
      err = GetLastError();
      if (err == ERROR_FILE_EXISTS) err = 0;
    }
  }
  if (!err) {
    HANDLE check = snapshot(path);
    if (check == INVALID_HANDLE_VALUE) err = GetLastError();
    else {
      err = transfer(job, previous, check, 0);
      CloseHandle(check);
    }
  }
  if (err && created) DeleteFileW(path);
  free(path);
  return err;
}

/* Serialize backup writers for one destination and swap in the private temporary only after verification.
 * @param job backup_job* Current slot.
 * @param state const_char** Output status for the UI event.
 * @return DWORD result Windows error or zero for a valid comparison or copy.
 * @effect Never deletes the source. A stale source or failed write leaves the previous backup intact.
 * @ownership Closes source, destination, verification and lock handles and removes only its own temporary.
 */
static DWORD synchronize(backup_job *job, const char **state)
{
  HANDLE lock = INVALID_HANDLE_VALUE, input = INVALID_HANDLE_VALUE, other = INVALID_HANDLE_VALUE;
  int temporary = 0;
  DWORD err = parents(job->source, 0);
  if (err) return err;
  err = parents(job->target, job->copy);
  if (!job->copy && (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND)) { *state = "missing"; return 0; }
  if (err || job->cancelled) return err ? err : ERROR_CANCELLED;
  size_t length = wcslen(job->target);
  WCHAR *side = malloc((length + 64) * sizeof(WCHAR));
  if (!side) return ERROR_OUTOFMEMORY;
  wcscpy(side, job->target);
  if (job->copy) {
    wcscpy(side + length, L".yaca-lock");
    for (int i = 0; i < 30 && !job->cancelled; ++i) {
      lock = CreateFileW(side, GENERIC_WRITE | DELETE, 0, NULL, CREATE_NEW,
                         FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, NULL);
      if (lock != INVALID_HANDLE_VALUE) break;
      err = GetLastError();
      if (err != ERROR_FILE_EXISTS && err != ERROR_SHARING_VIOLATION && err != ERROR_ACCESS_DENIED) goto done;
      Sleep(40);
    }
    if (lock == INVALID_HANDLE_VALUE) { err = ERROR_BUSY; goto done; }
  }
  input = snapshot(job->source);
  if (input == INVALID_HANDLE_VALUE) { err = GetLastError(); goto done; }
  err = check_source(job, input);
  if (err) goto done;
  other = snapshot(job->target);
  if (other != INVALID_HANDLE_VALUE) {
    err = transfer(job, input, other, 0);
    CloseHandle(other);
    other = INVALID_HANDLE_VALUE;
    if (!err) { *state = "synced"; goto done; }
    if (err != ERROR_CRC) goto done;
    if (!job->copy) { *state = "stale"; err = 0; goto done; }
    if (job->salvage) { err = ERROR_INVALID_DATA; goto done; }
    if (SetFilePointer(input, 0, NULL, FILE_BEGIN) == INVALID_SET_FILE_POINTER) { err = GetLastError(); goto done; }
  } else {
    err = GetLastError();
    if (err != ERROR_FILE_NOT_FOUND) goto done;
    if (!job->copy) { *state = "missing"; err = 0; goto done; }
  }
  wsprintfW(side + length, L".%08lx-%08lx.tmp", GetCurrentProcessId(), (DWORD)job->id);
  other = CreateFileW(side, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
  if (other == INVALID_HANDLE_VALUE) { err = GetLastError(); goto done; }
  temporary = 1;
  err = transfer(job, input, other, 1);
  if (!err && !FlushFileBuffers(other)) err = GetLastError();
  CloseHandle(other);
  other = INVALID_HANDLE_VALUE;
  if (err) goto done;
  CloseHandle(input);
  input = snapshot(job->source);
  if (input == INVALID_HANDLE_VALUE) { err = GetLastError(); goto done; }
  err = check_source(job, input);
  if (err) goto done;
  other = snapshot(side);
  if (other == INVALID_HANDLE_VALUE) { err = GetLastError(); goto done; }
  err = transfer(job, input, other, 0);
  CloseHandle(other);
  other = INVALID_HANDLE_VALUE;
  if (err == ERROR_CRC) { err = 0; *state = "stale"; goto done; }
  if (err || job->cancelled) { if (!err) err = ERROR_CANCELLED; goto done; }
  other = snapshot(job->target);
  DWORD flags = MOVEFILE_WRITE_THROUGH;
  if (other != INVALID_HANDLE_VALUE) {
    if (job->salvage) { err = ERROR_INVALID_DATA; goto done; }
    err = retain_previous(job, input, other);
    /* The destination must be closed before MoveFileExW on older file systems. */
    CloseHandle(other);
    other = INVALID_HANDLE_VALUE;
    if (err) goto done;
    flags |= MOVEFILE_REPLACE_EXISTING;
  } else if (GetLastError() != ERROR_FILE_NOT_FOUND) {
    err = GetLastError();
    goto done;
  }
  if (job->cancelled) { err = ERROR_CANCELLED; goto done; }
  if (!MoveFileExW(side, job->target, flags)) err = GetLastError();
  else { *state = "synced"; temporary = 0; }
done:
  if (other != INVALID_HANDLE_VALUE) CloseHandle(other);
  if (input != INVALID_HANDLE_VALUE) CloseHandle(input);
  if (temporary) DeleteFileW(side);
  if (lock != INVALID_HANDLE_VALUE) CloseHandle(lock);
  free(side);
  return err;
}

/* Perform a background comparison and send a status only, never file contents.
 * @param argument LPVOID Reserved backup_job slot.
 * @return DWORD result Always zero after notifying the scheduler.
 * @ownership Releases both allocated paths and the worker slot.
 * @effect Queues an event unless cancelled.
 */
static DWORD WINAPI backup_worker(LPVOID argument)
{
  backup_job *job = argument;
  const char *state = "failed";
  DWORD err = synchronize(job, &state);
  if (!job->cancelled) yaca_event_push("backup", job->id, err ? "failed" : state, err, NULL, 0);
  free(job->source);
  free(job->target);
  InterlockedExchange(&job->id, 0);
  return 0;
}

/* Start a bounded backup with a private copy of the original selection.
 * @param L lua_State* Source, destination, copy flag, UTF-8 root length, selection, size, ID or digest and salvage flag.
 * @return int result Worker id or nil and the Windows error diagnostic.
 * @effect Starts a worker without probing network paths on the window thread.
 * @ownership Transfers both allocated paths to the worker. Closes the thread handle.
 * @error Raises on invalid paths, root boundary, selection or revision arguments.
 */
static int l_backup(lua_State *L)
{
  size_t length;
  const char *path = luaL_checklstring(L, 2, &length);
  lua_Integer root = luaL_checkinteger(L, 4);
  luaL_argcheck(L, root > 0 && root < 131072 && (size_t)root < length &&
      !strncmp(path + root, "\\CONTEXT\\", 9), 4, "invalid mirror root");
  int units = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, (int)root, NULL, 0);
  luaL_argcheck(L, units > 0, 4, "invalid mirror path");
  size_t bytes, count;
  const char *selection = luaL_checklstring(L, 5, &bytes);
  lua_Integer size = luaL_checkinteger(L, 6);
  const char *ref = luaL_checklstring(L, 7, &count);
  luaL_argcheck(L, bytes == sizeof(workers[0].selection), 5, "expected file identity and timestamp");
  luaL_argcheck(L, size >= 0 && size <= 32 * 1024 * 1024, 6, "invalid XML size");
  luaL_argcheck(L, count == 32 || (count == 16 && strspn(ref, "0123456789ABCDEF") == 16), 7, "invalid XML selection");
  WCHAR *target;
  WCHAR *source = yaca_check_wide_pair(L, 1, 2, &target);
  DWORD error = ERROR_BUSY;
  LONG id = InterlockedIncrement(&serial);
  for (size_t i = 0; i < sizeof(workers) / sizeof(workers[0]); ++i) {
    backup_job *job = &workers[i];
    if (InterlockedCompareExchange(&job->id, id, 0)) continue;
    job->source = source;
    job->target = target;
    job->cancelled = 0;
    job->copy = lua_toboolean(L, 3);
    job->salvage = lua_toboolean(L, 8);
    job->root_units = units;
    job->size = (DWORD)size;
    memcpy(job->selection, selection, bytes);
    job->reference[0] = 0;
    if (count == 16) memcpy(job->reference, ref, 17);
    else memcpy(job->digest, ref, 32);
    HANDLE thread = CreateThread(NULL, 0, backup_worker, job, 0, NULL);
    if (thread) { CloseHandle(thread); lua_pushinteger(L, id); return 1; }
    error = GetLastError();
    InterlockedExchange(&job->id, 0);
    break;
  }
  free(source);
  free(target);
  return yaca_push_win_error(L, "backup", error);
}

/* Lua: fs_cancel_backup(id) retires the indicated backup operation between filesystem calls.
 * @param L lua_State* Worker id.
 * @return int result No values.
 * @effect Stops further publication without blocking other windows.
 */
static int l_cancel_backup(lua_State *L)
{
  LONG id = (LONG)luaL_checkinteger(L, 1);
  for (size_t i = 0; i < sizeof(workers) / sizeof(workers[0]); ++i)
    if (id && workers[i].id == id) InterlockedExchange(&workers[i].cancelled, 1);
  return 0;
}

/* Lua: fs_wait_backup(id, timeout_ms?) cancels matching backup worker(s) and waits for handles to close.
 * @param L lua_State* Worker id (0 for all active workers) and optional timeout in milliseconds.
 * @return int result One boolean: true when every matching worker has closed its file handles.
 * @effect Signals cancellation and sleeps briefly so foreground MoveFileExW calls do not hit sharing errors.
 */
static int l_wait_backup(lua_State *L)
{
  LONG id = (LONG)luaL_optinteger(L, 1, 0);
  int limit = (int)luaL_optinteger(L, 2, 2000);
  if (limit < 0) limit = 0;
  if (limit > 5000) limit = 5000;
  for (size_t i = 0; i < sizeof(workers) / sizeof(workers[0]); ++i) {
    LONG active = workers[i].id;
    if (active && (!id || active == id)) InterlockedExchange(&workers[i].cancelled, 1);
  }
  DWORD began = GetTickCount();
  for (;;) {
    int busy = 0;
    for (size_t i = 0; i < sizeof(workers) / sizeof(workers[0]); ++i) {
      LONG active = workers[i].id;
      if (active && (!id || active == id)) {
        InterlockedExchange(&workers[i].cancelled, 1);
        busy = 1;
      }
    }
    if (!busy) { lua_pushboolean(L, 1); return 1; }
    if ((int)(GetTickCount() - began) >= limit) { lua_pushboolean(L, 0); return 1; }
    Sleep(1);
  }
}

/* Register native snapshot operations on the application module.
 * @param L lua_State* Stack with the module table on top.
 * @return void result No return value.
 * @effect Exposes the background worker, cancellation and synchronization entry points.
 */
void yaca_open_backup(lua_State *L)
{
  lua_pushcfunction(L, l_backup);
  lua_setfield(L, -2, "fs_backup");
  lua_pushcfunction(L, l_cancel_backup);
  lua_setfield(L, -2, "fs_cancel_backup");
  lua_pushcfunction(L, l_wait_backup);
  lua_setfield(L, -2, "fs_wait_backup");
}
