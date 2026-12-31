/*
Author: WaterRun
Date: 2027-01-01
File: fs.c
Description: UTF-8 file system and system information functions built on wide-character Win32 APIs, so non-ASCII paths work on every supported Windows version.
*/

#include "yaca.h"

#include "mbedtls/base64.h"
#include "mbedtls/sha256.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Signature of RtlGetVersion, loaded dynamically from ntdll.
 * @param info OSVERSIONINFOEXW* Structure receiving the true system version.
 * @return LONG result NTSTATUS, zero on success.
 */
typedef LONG (WINAPI *rtl_get_version_fn)(OSVERSIONINFOEXW *info);

/* Signature of IsWow64Process, loaded dynamically because early XP lacks it.
 * @param process HANDLE Process to query.
 * @param result BOOL* Receives TRUE for a 32-bit process on 64-bit Windows.
 * @return BOOL result Non-zero on success.
 */
typedef BOOL (WINAPI *is_wow64_process_fn)(HANDLE process, BOOL *result);

/* Converts a FILETIME to Unix seconds.
 * @param time const_FILETIME* Windows timestamp in 100 ns units since 1601.
 * @return lua_Integer result Seconds since 1970-01-01 UTC.
 */
static lua_Integer unix_seconds(const FILETIME *time)
{
  ULARGE_INTEGER value;
  value.LowPart = time->dwLowDateTime;
  value.HighPart = time->dwHighDateTime;
  return (lua_Integer)((value.QuadPart / 10000000ULL) - 11644473600ULL);
}

/* Extend canonical absolute paths before a 28-unit sibling suffix can reach MAX_PATH. The same form reaches files that other
 * systems and programs leave behind with a name that Windows changes or takes for a device, such as "aux.txt", "report."
 * or "report ". It is used for them only when a file of exactly that name exists, so that no new one is ever made.
 * @param path WCHAR* Owned path returned by the UTF-8 conversion helpers.
 * @return WCHAR* result Extended drive or UNC path, or the ordinary name for short paths,
 * explicit namespaces, DOS devices and inputs needing normalization by Windows.
 * @ownership Transfers the original buffer or its replacement to the caller.
 */
static WCHAR *storage_path(WCHAR *path)
{
  size_t length = wcslen(path);
  if (length > 32760) return path;
  int odd = 0, unc = path[0] == L'\\' && path[1] == L'\\';
  if (unc) {
    if (path[2] == L'?' || path[2] == L'.') return path;
  } else if (!((path[0] >= L'A' && path[0] <= L'Z') || (path[0] >= L'a' && path[0] <= L'z')) ||
             path[1] != L':' || path[2] != L'\\') return path;
  const WCHAR *part = path + (unc ? 2 : 3);
  int count = 0;
  while (*part) {
    size_t n = 0;
    while (part[n] && part[n] != L'\\') {
      if (part[n] < 32 || wcschr(L"/:*?\"<>|", part[n])) return path;
      n++;
    }
    if (!n) return path;
    if (part[n - 1] == L'.' || part[n - 1] == L' ') odd = 1;
    size_t stem = 0;
    while (stem < n && part[stem] != L'.' && part[stem] != L' ') stem++;
    if (stem >= 3 && stem <= 7) {
      WCHAR name[8];
      memcpy(name, part, stem * sizeof(WCHAR));
      name[stem] = 0;
      if (!lstrcmpiW(name, L"CON") || !lstrcmpiW(name, L"AUX") || !lstrcmpiW(name, L"NUL") ||
          !lstrcmpiW(name, L"PRN") || !lstrcmpiW(name, L"CONIN$") || !lstrcmpiW(name, L"CONOUT$") ||
          !lstrcmpiW(name, L"CLOCK$")) odd = 1;
      if (stem == 4 && wcschr(L"0123456789\xB9\xB2\xB3", name[3])) {
        name[3] = 0;
        if (!lstrcmpiW(name, L"COM") || !lstrcmpiW(name, L"LPT")) odd = 1;
      }
    }
    count++;
    part += n;
    if (*part) part++;
  }
  if ((unc && count < 2) || (!odd && length < MAX_PATH - 28) || (odd && !yaca_reachable(path))) return path;
  WCHAR *result = malloc((length + 7) * sizeof(WCHAR));
  if (!result) return path;
  wcscpy(result, unc ? L"\\\\?\\UNC\\" : L"\\\\?\\");
  wcscat(result, path + (unc ? 2 : 0));
  if (odd && GetFileAttributesW(result) == INVALID_FILE_ATTRIBUTES) {
    free(result);
    return path;
  }
  free(path);
  return result;
}

/* Take the path argument of a function that looks at files or creates a folder, unless the server of that path does not answer.
 * @param L lua_State* Path as the first argument.
 * @return WCHAR* path Path for the Windows call, or NULL for a server that is gone.
 * @effect May wait a few seconds for a network folder.
 * @ownership The caller frees the path.
 * @error Raises on an invalid UTF-8 path.
 */
static WCHAR *look_path(lua_State *L)
{
  WCHAR *path = storage_path(yaca_check_wide(L, 1));
  if (yaca_reachable(path)) return path;
  free(path);
  return NULL;
}

/* What NtQueryVolumeInformationFile returns for class 5.
 * @struct volume_kind
 * @field attributes ULONG Abilities of the file system.
 * @field longest LONG Longest name of a file.
 * @field bytes ULONG Length of the name that follows, in bytes.
 * @field name WCHAR[] Name of the file system without a terminator.
 */
typedef struct {
  ULONG attributes;
  LONG longest;
  ULONG bytes;
  WCHAR name[16];
} volume_kind;

/* Signature of ntdll!NtQueryVolumeInformationFile. Its counterpart in kernel32 came with Windows Vista.
 * @param file HANDLE Any open file or folder of the volume.
 * @param status void* Receives two words about the outcome.
 * @param data void* Receives the information.
 * @param size ULONG Room at data in bytes.
 * @param kind int Class of the information.
 * @return LONG result Negative on failure. The status for a name that did not fit is negative, too.
 */
typedef LONG (NTAPI *query_volume_fn)(HANDLE file, void *status, void *data, ULONG size, int kind);

/* Describe which file this is, whatever it is called. FAT and exFAT have no lasting number for a file: theirs is the place
 * of the entry in its folder, which changes with the name. There the time of creation has to do, and callers that need more
 * compare the content as well.
 * @param file HANDLE Open file or folder.
 * @param info const_BY_HANDLE_FILE_INFORMATION* Its metadata.
 * @param key DWORD* Receives volume, number and time of creation in five words. The number is zero on such a disk.
 * @return void result Always fills in the key.
 * @effect Asks the volume for the name of its file system.
 */
static void file_key(HANDLE file, const BY_HANDLE_FILE_INFORMATION *info, DWORD key[5])
{
  static query_volume_fn query;
  volume_kind kind;
  ULONG_PTR status[2] = {0, 0};
  if (!query) query = (query_volume_fn)(void *)GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "NtQueryVolumeInformationFile");
  memset(&kind, 0, sizeof(kind));
  int moving = query && query(file, status, &kind, sizeof(kind), 5) >= 0
               && ((kind.bytes >= 6 && !wcsncmp(kind.name, L"FAT", 3)) || (kind.bytes >= 10 && !wcsncmp(kind.name, L"exFAT", 5)));
  key[0] = info->dwVolumeSerialNumber;
  key[1] = moving ? 0 : info->nFileIndexHigh;
  key[2] = moving ? 0 : info->nFileIndexLow;
  key[3] = info->ftCreationTime.dwHighDateTime;
  key[4] = info->ftCreationTime.dwLowDateTime;
}

/* Read what identifies a file or directory, without opening its content.
 * @param L lua_State* State holding the UTF-8 name at index 1.
 * @param names int Nonzero to push the number of names in front of the identity.
 * @return int result The values, or nil and the Windows error.
 * @effect Follows mount points to the actual storage object.
 * @ownership Closes the handle before pushing Lua values.
 * @error Raises on invalid path encoding.
 */
static int push_identity(lua_State *L, int names)
{
  WCHAR *path = look_path(L);
  if (!path) return yaca_push_win_error(L, "identify", ERROR_BAD_NETPATH);
  HANDLE file = CreateFileW(path, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                            NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  BY_HANDLE_FILE_INFORMATION info;
  DWORD key[5];
  DWORD code = file == INVALID_HANDLE_VALUE || !GetFileInformationByHandle(file, &info) ? GetLastError() : 0;
  if (!code) file_key(file, &info, key);
  if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
  free(path);
  if (code) return yaca_push_win_error(L, "identify", code);
  if (names) lua_pushinteger(L, info.nNumberOfLinks);
  lua_pushlstring(L, (const char *)key, sizeof(key));
  return names ? 2 : 1;
}

/* Lua: fs_identity(path) identifies the resolved file or directory across drive-letter reuse.
 * @param L lua_State* UTF-8 file or directory name, including an absolute volume root.
 * @return int result Binary volume, number and creation time, or nil and the Windows error.
 * @effect Opens only for metadata and follows mount points to the actual storage object.
 * @ownership Closes the handle before pushing Lua values.
 * @error Raises on invalid path encoding.
 */
static int l_fs_identity(lua_State *L)
{
  return push_identity(L, 0);
}

/* Lua: fs_links(path) counts the names under which a file can be opened, for the question of what deleting one frees.
 * @param L lua_State* UTF-8 file name.
 * @return int result Number of names and the binary identity, which all of them share, or nil and the Windows error.
 * @effect Opens only for metadata.
 * @error Raises on invalid path encoding.
 */
static int l_fs_links(lua_State *L)
{
  return push_identity(L, 1);
}

/* Lua: fs_read_at(path, offset, count) reads one part of a file, for viewing large files in pages.
 * @param L lua_State* Path, zero-based byte offset and the number of bytes wanted (at most 16 MiB).
 * @return int result Bytes, size, binary identity and write stamp from one handle, or nil and an error.
 * @effect Reads one page and rejects a size or write-time change during that read.
 * @error Raises for an invalid path, offset or count, or insufficient memory for the buffer.
 */
static int l_fs_read_at(lua_State *L)
{
  lua_Integer offset = luaL_checkinteger(L, 2);
  lua_Integer count = luaL_checkinteger(L, 3);
  luaL_argcheck(L, offset >= 0, 2, "offset");
  luaL_argcheck(L, count >= 0 && count <= 16 * 1024 * 1024, 3, "count");
  WCHAR *path = look_path(L);
  if (!path) return yaca_push_win_error(L, "open", ERROR_BAD_NETPATH);
  HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                            NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_SEQUENTIAL_SCAN, NULL);
  free(path);
  if (file == INVALID_HANDLE_VALUE) return yaca_push_win_error(L, "open", GetLastError());
  LARGE_INTEGER size, at;
  BY_HANDLE_FILE_INFORMATION before, after;
  if (!GetFileInformationByHandle(file, &before)) {
    DWORD code = GetLastError();
    CloseHandle(file);
    return yaca_push_win_error(L, "stat", code);
  }
  size.LowPart = before.nFileSizeLow;
  size.HighPart = (LONG)before.nFileSizeHigh;
  at.QuadPart = offset;
  if (offset > size.QuadPart) at.QuadPart = size.QuadPart;
  if (!SetFilePointerEx(file, at, NULL, FILE_BEGIN)) {
    DWORD code = GetLastError();
    CloseHandle(file);
    return yaca_push_win_error(L, "seek", code);
  }
  DWORD want = (DWORD)min((LONGLONG)count, size.QuadPart - at.QuadPart), got = 0;
  char *buffer = (char *)malloc(want > 0 ? want : 1);
  if (!buffer) {
    CloseHandle(file);
    return luaL_error(L, "out of memory reading file");
  }
  while (got < want) {
    DWORD chunk = 0;
    if (!ReadFile(file, buffer + got, want - got, &chunk, NULL)) {
      DWORD code = GetLastError();
      free(buffer);
      CloseHandle(file);
      return yaca_push_win_error(L, "read", code);
    }
    if (chunk == 0) break;
    got += chunk;
  }
  if (!GetFileInformationByHandle(file, &after) || before.nFileSizeHigh != after.nFileSizeHigh ||
      before.nFileSizeLow != after.nFileSizeLow || CompareFileTime(&before.ftLastWriteTime, &after.ftLastWriteTime)) {
    free(buffer);
    CloseHandle(file);
    return yaca_push_win_error(L, "file changed during read", ERROR_RETRY);
  }
  DWORD identity[5];
  file_key(file, &before, identity);
  CloseHandle(file);
  lua_pushlstring(L, buffer, got);
  free(buffer);
  lua_pushinteger(L, (lua_Integer)size.QuadPart);
  lua_pushlstring(L, (const char *)identity, sizeof(identity));
  lua_pushlstring(L, (const char *)&before.ftLastWriteTime, sizeof(FILETIME));
  return 4;
}

/* Lua: fs_read(path, max_bytes?) reads a whole file or its first max_bytes bytes.
 * @param L lua_State* Lua state holding the path and optional byte limit.
 * @return int result 2 values: bytes and a truncated flag, or nil and an error message.
 * @error Raises for an invalid path or byte limit, or insufficient memory for the read buffer.
 */
static int l_fs_read(lua_State *L)
{
  lua_Integer limit = luaL_optinteger(L, 2, -1);
  WCHAR *path = look_path(L);
  HANDLE file;
  LARGE_INTEGER size;
  DWORD want, got = 0;
  char *buffer;
  int truncated = 0;
  if (!path) return yaca_push_win_error(L, "open", ERROR_BAD_NETPATH);
  file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                     NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  free(path);
  if (file == INVALID_HANDLE_VALUE) return yaca_push_win_error(L, "open", GetLastError());
  SetLastError(ERROR_SUCCESS);
  size.LowPart = GetFileSize(file, (DWORD *)&size.HighPart);
  if (size.LowPart == INVALID_FILE_SIZE && GetLastError() != ERROR_SUCCESS) {
    DWORD code = GetLastError();
    CloseHandle(file);
    return yaca_push_win_error(L, "stat", code);
  }
  if (size.QuadPart > 0x7fffffffLL && (limit < 0 || limit > 0x7fffffffLL)) {
    CloseHandle(file);
    lua_pushnil(L);
    lua_pushliteral(L, "file is too large to read at once");
    return 2;
  }
  want = (DWORD)size.QuadPart;
  if (limit >= 0 && (LONGLONG)limit < size.QuadPart) {
    want = (DWORD)limit;
    truncated = 1;
  }
  buffer = (char *)malloc(want > 0 ? want : 1);
  if (buffer == NULL) {
    CloseHandle(file);
    return luaL_error(L, "out of memory reading file");
  }
  while (got < want) {
    DWORD chunk = 0;
    if (!ReadFile(file, buffer + got, want - got, &chunk, NULL)) {
      DWORD code = GetLastError();
      free(buffer);
      CloseHandle(file);
      return yaca_push_win_error(L, "read", code);
    }
    if (chunk == 0) break;
    got += chunk;
  }
  CloseHandle(file);
  lua_pushlstring(L, buffer, got);
  free(buffer);
  lua_pushboolean(L, truncated);
  return 2;
}

/* Close a read stream through Lua's standard file finalizer.
 * @param L lua_State* State with the file userdata at index 1.
 * @return int result One true value, or nil, the error message and errno.
 * @ownership The io library clears closef before invoking us; fclose releases the stream.
 */
static int close_reader(lua_State *L)
{
  luaL_Stream *reader = (luaL_Stream *)luaL_checkudata(L, 1, LUA_FILEHANDLE);
  errno = 0;
  return luaL_fileresult(L, fclose(reader->f) == 0, NULL);
}

/* Open a Unicode path as a standard Lua file.
 * @param L lua_State* State holding the UTF-8 file name.
 * @param mode const_WCHAR* Open mode of the C library.
 * @return int result One Lua file handle, or nil, an error message and errno.
 * @effect Opens the file, creating or emptying it when the mode says so. Leaves the Windows error of a failure in place.
 * @ownership The returned file closes explicitly, at Lua scope exit or during collection.
 * @error Raises for an invalid path or userdata allocation failure.
 */
static int open_stream(lua_State *L, const WCHAR *mode)
{
  luaL_Stream *reader = (luaL_Stream *)lua_newuserdatauv(L, sizeof(*reader), 0);
  WCHAR *path;
  int code;
  reader->f = NULL;
  reader->closef = NULL;
  /* @metatable LUA_FILEHANDLE Standard Lua I/O operations for this stream.
   * @field __index table File methods, including read, write and close.
   * @field __close function Releases the stream at the end of a to-be-closed scope.
   * @field __gc function Releases a still-open stream when collected.
   * @field __tostring function Reports the file's identity or closed state.
   */
  luaL_setmetatable(L, LUA_FILEHANDLE);
  path = storage_path(yaca_check_wide(L, 1));
  reader->f = _wfopen(path, mode);
  code = errno;
  DWORD windows = GetLastError();
  free(path);
  if (reader->f == NULL) {
    SetLastError(windows);
    errno = code;
    return luaL_fileresult(L, 0, NULL);
  }
  reader->closef = close_reader;
  return 1;
}

/* Lua: fs_open_read(path) opens a Unicode path for bounded sequential binary reads.
 * @param L lua_State* State holding the UTF-8 file name.
 * @return int result One Lua file handle, or nil, an error message and errno.
 * @effect Opens the file read-only without translating CRLF or treating Ctrl-Z as EOF. The C library reports a file that
 *         another program holds as a missing permission, so the message names the Windows error behind it.
 * @error Raises for an invalid path or userdata allocation failure.
 */
static int l_fs_open_read(lua_State *L)
{
  SetLastError(ERROR_SUCCESS);
  int count = open_stream(L, L"rb");
  DWORD code = count > 1 ? GetLastError() : ERROR_SUCCESS;
  if (code == ERROR_SUCCESS) return count;
  lua_Integer number = lua_tointeger(L, -1);
  yaca_push_win_error(L, "open", code);
  lua_pushinteger(L, number);
  return 3;
}

/* Lua: fs_open(path, mode) opens a Unicode path like io.open, which reads names in the ANSI code page.
 * @param L lua_State* State holding the UTF-8 file name and one of the modes r, w, a, optionally with + and b.
 * @return int result One Lua file handle, or nil, an error message and errno.
 * @effect Opens the file, creating or emptying it when the mode says so.
 * @error Raises for an invalid path or mode.
 */
static int l_fs_open(lua_State *L)
{
  const char *mode = luaL_checkstring(L, 2);
  size_t length = strlen(mode);
  WCHAR wide[4] = {0};
  size_t index;
  luaL_argcheck(L, length > 0 && length < 4 && strchr("rwa", mode[0]) != NULL
    && strspn(mode + 1, "+") + strspn(mode + 1 + strspn(mode + 1, "+"), "b") == length - 1, 2, "invalid mode");
  for (index = 0; index < length; index++) wide[index] = (WCHAR)mode[index];
  return open_stream(L, wide);
}

/* Writes all bytes to an open handle.
 * @param file HANDLE Writable file handle.
 * @param bytes const_void* Bytes to write.
 * @param size size_t Number of bytes.
 * @return int result 1 on success, 0 on failure with GetLastError() set.
 * @effect Writes to the caller's handle without closing it.
 */
int yaca_write_all(HANDLE file, const void *bytes, size_t size)
{
  const char *data = (const char *)bytes;
  while (size > 0) {
    DWORD chunk = size > 0x100000 ? 0x100000 : (DWORD)size;
    DWORD written = 0;
    if (!WriteFile(file, data, chunk, &written, NULL)) return 0;
    if (written == 0) {
      SetLastError(ERROR_WRITE_FAULT);
      return 0;
    }
    data += written;
    size -= written;
  }
  return 1;
}

/* Reserves a new file in the destination directory for one atomic write.
 * @param path const_WCHAR* Destination file path.
 * @param temporary WCHAR* Caller buffer with room for wcslen(path) + 40 WCHARs.
 * @return HANDLE result Open file handle, or INVALID_HANDLE_VALUE with GetLastError() set.
 * @effect Creates an unused sibling name exclusively; existing files are skipped.
 * @ownership On success the caller closes the handle and renames or removes temporary.
 */
static HANDLE create_sibling_temp(const WCHAR *path, WCHAR *temporary)
{
  static LONG sequence;
  size_t prefix = wcslen(path);
  DWORD code = ERROR_FILE_EXISTS;
  int attempt;
  while (prefix && path[prefix - 1] != L'\\' && path[prefix - 1] != L'/') prefix--;
  if (prefix == 0 && path[0] && path[1] == L':') prefix = 2;
  memcpy(temporary, path, prefix * sizeof(WCHAR));
  for (attempt = 0; attempt < 64; attempt++) {
    HANDLE file;
    wsprintfW(temporary + prefix, L"~yaca-%08lx-%08lx.tmp",
              GetCurrentProcessId(), (DWORD)InterlockedIncrement(&sequence));
    if (lstrcmpiW(path + prefix, temporary + prefix) == 0) continue;
    file = CreateFileW(temporary, GENERIC_WRITE | DELETE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE && GetLastError() == ERROR_ACCESS_DENIED)
      file = CreateFileW(temporary, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file != INVALID_HANDLE_VALUE) return file;
    code = GetLastError();
    if (code != ERROR_FILE_EXISTS && code != ERROR_ALREADY_EXISTS) break;
  }
  SetLastError(code);
  return INVALID_HANDLE_VALUE;
}

/* Optional Vista file disposition setter, looked up at runtime on every supported system.
 * @param handle HANDLE Exclusive temporary output handle.
 * @param kind int FileDispositionInfo (4).
 * @param data void* FILE_DISPOSITION_INFO containing one BOOLEAN.
 * @param size DWORD Size in bytes of the disposition record.
 * @return BOOL result True when the disposition was applied.
 * @effect Changes whether closing the last handle deletes this temporary file.
 */
typedef BOOL (WINAPI *set_disposition_fn)(HANDLE handle, int kind, void *data, DWORD size);

/* Compare the open output with its original directory entry after a possibly slow write.
 * @param path const_WCHAR* Temporary name on the currently mapped drive.
 * @param original const_BY_HANDLE_FILE_INFORMATION* Identity captured before the write.
 * @return BOOL result True only if the same file or directory still owns this name.
 * @ownership Opens and closes a metadata handle.
 */
static BOOL same_output(const WCHAR *path, const BY_HANDLE_FILE_INFORMATION *original)
{
  HANDLE file = CreateFileW(path, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                            NULL, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS, NULL);
  if (file == INVALID_HANDLE_VALUE) return FALSE;
  BY_HANDLE_FILE_INFORMATION current;
  BOOL same = GetFileInformationByHandle(file, &current) &&
              !(current.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) &&
              !((current.dwFileAttributes ^ original->dwFileAttributes) & FILE_ATTRIBUTE_DIRECTORY) &&
              current.dwVolumeSerialNumber == original->dwVolumeSerialNumber &&
              current.nFileIndexHigh == original->nFileIndexHigh && current.nFileIndexLow == original->nFileIndexLow &&
              !CompareFileTime(&current.ftCreationTime, &original->ftCreationTime);
  CloseHandle(file);
  return same;
}

/* Signature of ReplaceFileW, looked up at run time because a missing export must not stop the program.
 * @param replaced LPCWSTR Existing file whose identity is kept.
 * @param replacement LPCWSTR New content under a sibling name.
 * @param backup LPCWSTR Unused backup name, NULL.
 * @param flags DWORD Zero, so a metadata error fails the call instead of being ignored.
 * @param exclude LPVOID Reserved, NULL.
 * @param reserved LPVOID Reserved, NULL.
 * @return BOOL result Nonzero when the replacement carries the original's name and metadata.
 */
typedef BOOL (WINAPI *replace_file_fn)(LPCWSTR replaced, LPCWSTR replacement, LPCWSTR backup, DWORD flags,
                                       LPVOID exclude, LPVOID reserved);

/* Install new content while keeping the permissions, attributes, creation time and named streams of a user's file.
 * @param path const_WCHAR* Existing ordinary file.
 * @param temporary const_WCHAR* Flushed sibling holding the new content.
 * @return int result Nonzero on success. On zero the sibling still exists and a plain move may follow.
 * @effect Replaces the file in one step on systems and volumes that support it.
 */
static int replace_keeping(const WCHAR *path, const WCHAR *temporary)
{
  DWORD attributes = GetFileAttributesW(path);
  if (attributes == INVALID_FILE_ATTRIBUTES ||
      (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) return 0;
  replace_file_fn replace = (replace_file_fn)(void *)GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "ReplaceFileW");
  return replace && replace(path, temporary, NULL, 0, NULL, NULL);
}

/* Tell a file that another program holds for a moment from one that cannot be replaced at all.
 * @param code DWORD Failure of the replacement.
 * @param path const_WCHAR* Destination.
 * @return int result Nonzero when the same call may succeed once the other program has closed the file.
 */
static int held_elsewhere(DWORD code, const WCHAR *path)
{
  if (code == ERROR_SHARING_VIOLATION || code == ERROR_LOCK_VIOLATION || code == ERROR_USER_MAPPED_FILE) return 1;
  if (code != ERROR_ACCESS_DENIED) return 0;
  /* An open reader that does not share deletion is reported as a denied access, like a read-only file. */
  DWORD attributes = GetFileAttributesW(path);
  return attributes != INVALID_FILE_ATTRIBUTES && !(attributes & (FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_DIRECTORY));
}

/* Publish a full file on either the Lua thread or a checkpoint worker.
 * @param path const_WCHAR* Final file name.
 * @param data const_char* Immutable content for the duration of the call.
 * @param size size_t Number of bytes to write.
 * @param exclusive int Nonzero to require an unused destination name.
 * @param keep int Nonzero to retain the metadata of an existing user file.
 * @param expected const_unsigned_char* Optional digest of the destination being replaced.
 * @param selection const_char* Optional file identity and write time for the expected version.
 * @param created DWORD* Optional output of five identity words for an exclusive creation, valid after success.
 * @param patience DWORD Milliseconds to wait for a scanner, an indexer or a backup that has the destination open.
 * @param stage const_char** Receives the failed operation for diagnostics.
 * @return DWORD result Zero if committed, otherwise a Windows error code.
 * @effect Flushes a new sibling file before renaming it into place.
 * @ownership Releases the temporary path and closes the output handle on all paths.
 */
static DWORD publish_bytes(const WCHAR *path, const char *data, size_t size, int exclusive, int keep,
                           const unsigned char *expected, const char *selection, DWORD *created,
                           DWORD patience, const char **stage)
{
  size_t length = wcslen(path);
  WCHAR *temporary = (WCHAR *)malloc((length + 40) * sizeof(WCHAR));
  *stage = "create";
  if (!temporary) return ERROR_NOT_ENOUGH_MEMORY;
  HANDLE file = create_sibling_temp(path, temporary);
  if (file == INVALID_HANDLE_VALUE) {
    DWORD code = GetLastError();
    free(temporary);
    return code;
  }
  *stage = "write";
  BY_HANDLE_FILE_INFORMATION identity;
  set_disposition_fn disposition = (set_disposition_fn)(void *)GetProcAddress(
      GetModuleHandleW(L"kernel32.dll"), "SetFileInformationByHandle");
  BOOLEAN remove = TRUE;
  BOOL armed = disposition && disposition(file, 4, &remove, sizeof(remove));
  if (!GetFileInformationByHandle(file, &identity)) {
    DWORD code = GetLastError();
    CloseHandle(file);
    free(temporary);
    return code;
  }
  if (created) file_key(file, &identity, created);
  remove = FALSE;
  if (!yaca_write_all(file, data, size) || !FlushFileBuffers(file) ||
      (armed && !disposition(file, 4, &remove, sizeof(remove)))) {
    DWORD code = GetLastError();
    CloseHandle(file);
    if (!armed && same_output(temporary, &identity)) DeleteFileW(temporary);
    free(temporary);
    return code ? code : ERROR_WRITE_FAULT;
  }
  CloseHandle(file);
  *stage = "replace";
  if (!same_output(temporary, &identity)) {
    free(temporary);
    return ERROR_FILE_INVALID;
  }
  /* Do all lengthy work before opening the old version. Deny writes and renames
   * throughout verification. MoveFileEx requires releasing that handle first. */
  DWORD code, pause = 20, waited = 0;
again:
  code = ERROR_SUCCESS;
  if (expected) {
    *stage = "verify";
    HANDLE previous = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
                           FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    BY_HANDLE_FILE_INFORMATION prior;
    code = previous == INVALID_HANDLE_VALUE ? GetLastError() : yaca_check_revision(previous, expected, selection, &prior);
    if (!code && !same_output(path, &prior)) code = ERROR_REVISION_MISMATCH;
    if (previous != INVALID_HANDLE_VALUE) CloseHandle(previous);
  }
  if (!code) {
    *stage = "replace";
    DWORD flags = MOVEFILE_WRITE_THROUGH | (exclusive ? 0 : MOVEFILE_REPLACE_EXISTING);
    if ((exclusive || !keep || !replace_keeping(path, temporary)) && !MoveFileExW(temporary, path, flags))
      code = GetLastError();
    /* FAT reports a read-only destination as an existing file, although replacing it was asked for. */
    if (!exclusive && (code == ERROR_ALREADY_EXISTS || code == ERROR_FILE_EXISTS)) code = ERROR_ACCESS_DENIED;
  }
  if (code && waited < patience && held_elsewhere(code, path)) {
    /* The new content stays complete beside the old one, and the revision is checked again after each pause. */
    Sleep(pause);
    waited += pause;
    if (pause < 160) pause *= 2;
    goto again;
  }
  if (code && same_output(temporary, &identity)) DeleteFileW(temporary);
  free(temporary);
  return code;
}

/* Commit a file through a sibling temporary file, optionally checking the destination revision.
 * @param L lua_State* Path, bytes, exclusive flag, optional SHA-256 or true for creation identity, optional
 *          selection, and true to keep the permissions, attributes and named streams of a user's file.
 * @return int result True and optionally the new identity, or nil and a diagnostic.
 * @effect Publishes only after flush and any requested revision check.
 * @error Raises for invalid fingerprints or failure to convert the path.
 */
static int l_fs_write(lua_State *L)
{
  size_t size;
  const char *data = luaL_checklstring(L, 2, &size), *stage;
  int exclusive = lua_isboolean(L, 3) && lua_toboolean(L, 3);
  int track = exclusive && lua_isboolean(L, 4) && lua_toboolean(L, 4);
  size_t length = 0, bytes = 0;
  const unsigned char *expected = !exclusive && !lua_isnoneornil(L, 4) ?
      (const unsigned char *)luaL_checklstring(L, 4, &length) : NULL;
  const char *selection = expected ? luaL_optlstring(L, 5, NULL, &bytes) : NULL;
  DWORD created[5];
  luaL_argcheck(L, !expected || length == 32, 4, "expected SHA-256");
  luaL_argcheck(L, !selection || bytes == sizeof(created) + sizeof(FILETIME), 5, "invalid file selection");
  WCHAR *path = storage_path(yaca_check_wide(L, 1));
  DWORD code = publish_bytes(path, data, size, exclusive, lua_toboolean(L, 6), expected, selection,
                             track ? created : NULL, 400, &stage);
  DWORD marks = code == ERROR_ACCESS_DENIED ? GetFileAttributesW(path) : INVALID_FILE_ATTRIBUTES;
  free(path);
  if (code) {
    yaca_push_win_error(L, stage, code);
    /* Windows gives the same error for a missing permission. */
    if (marks != INVALID_FILE_ATTRIBUTES && (marks & FILE_ATTRIBUTE_READONLY) && !(marks & FILE_ATTRIBUTE_DIRECTORY)) {
      lua_pushliteral(L, " (the file is marked read-only)");
      lua_concat(L, 2);
    }
    return 2;
  }
  lua_pushboolean(L, 1);
  if (track) {
    lua_pushlstring(L, (const char *)created, sizeof(created));
    return 2;
  }
  return 1;
}

/* @struct checkpoint_job One existing conversation being replaced under its exclusive XML lock.
 * @field id LONG Scheduler key independent of window handles.
 * @field path WCHAR* Owned absolute XML path validated by the mirror resolver.
 * @field lock HANDLE Exclusive writer lock acquired under the workspace lock.
 * @field expected unsigned_char[32] Last published SHA-256 from the caller.
 * @field size size_t Bounded serialized XML length.
 * @field bytes char[] Private snapshot with no references into the Lua heap.
 */
typedef struct checkpoint_job {
  LONG id;
  WCHAR *path;
  HANDLE lock;
  unsigned char expected[32];
  size_t size;
  char bytes[];
} checkpoint_job;

/* Hash an open ordinary file, including profile logs larger than the XML limit.
 * @param file HANDLE Borrowed read handle positioned at zero with writers excluded.
 * @param digest unsigned_char* Receives exactly 32 bytes on success.
 * @return DWORD result Zero after reaching EOF, otherwise an I/O or hash error.
 * @effect Advances the handle without retaining the file contents.
 * @ownership Releases the incremental hash context on every path.
 */
static DWORD file_digest(HANDLE file, unsigned char *digest)
{
  DWORD error = ERROR_INVALID_DATA;
  unsigned char block[65536];
  mbedtls_sha256_context hash;
  mbedtls_sha256_init(&hash);
  if (!mbedtls_sha256_starts(&hash, 0)) {
    DWORD n;
    for (;;) {
      if (!ReadFile(file, block, sizeof(block), &n, NULL)) { error = GetLastError(); break; }
      if (!n) {
        if (!mbedtls_sha256_finish(&hash, digest)) error = 0;
        break;
      }
      if (mbedtls_sha256_update(&hash, block, n)) break;
    }
  }
  mbedtls_sha256_free(&hash);
  return error;
}

/* Verify the exact file opened by a reader, including malformed Context documents.
 * @param file HANDLE Borrowed snapshot positioned at the beginning of the file.
 * @param expected const_unsigned_char* Optional 32-byte SHA-256 for content verification.
 * @param selection const_char* Optional five-DWORD identity followed by the last-write FILETIME.
 * @param info BY_HANDLE_FILE_INFORMATION* Output metadata of the same snapshot.
 * @return DWORD result Zero on success, a Windows error for changed, unreadable or oversized data.
 * @effect Reads at most 32 MiB when verifying content, leaving the handle at EOF on success.
 * @ownership Releases the incremental hash context without closing the caller's handle.
 */
DWORD yaca_check_revision(HANDLE file, const unsigned char *expected, const char *selection, BY_HANDLE_FILE_INFORMATION *info)
{
  if (!GetFileInformationByHandle(file, info)) return GetLastError();
  if (info->nFileSizeHigh || info->nFileSizeLow > 32u * 1024 * 1024 ||
      (info->dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) return ERROR_INVALID_DATA;
  if (selection) {
    DWORD key[5];
    file_key(file, info, key);
    if (memcmp(selection, key, sizeof(key)) ||
        memcmp(selection + sizeof(key), &info->ftLastWriteTime, sizeof(FILETIME))) return ERROR_REVISION_MISMATCH;
  }
  if (!expected) return ERROR_SUCCESS;
  unsigned char digest[32];
  DWORD error = file_digest(file, digest);
  if (!error && memcmp(digest, expected, sizeof(digest))) error = ERROR_REVISION_MISMATCH;
  return error;
}

/* Signature of kernel32!GetLongPathNameW, loaded dynamically to expand 8.3 short aliases without new imports.
 * @param short_path LPCWSTR Input path possibly containing 8.3 aliases.
 * @param long_path LPWSTR Output buffer receiving the expanded path.
 * @param capacity DWORD Capacity of long_path in UTF-16 code units.
 * @return DWORD result Expanded length or zero on failure.
 */
typedef DWORD (WINAPI *long_path_fn)(LPCWSTR short_path, LPWSTR long_path, DWORD capacity);

/* Remove the verified object using the open handle when the OS supports disposition.
 * @param file HANDLE Owned handle opened with DELETE access.
 * @param path const_WCHAR* Original name for the NT 5 fallback.
 * @param info const_BY_HANDLE_FILE_INFORMATION* Metadata of the verified object.
 * @return DWORD result Zero on removal, otherwise a conflict or Windows error.
 * @effect Clears FILE_ATTRIBUTE_READONLY on verified regular files and deletes the object.
 * @ownership Always closes the supplied handle, including on failure.
 */
static DWORD dispose_verified(HANDLE file, const WCHAR *path, const BY_HANDLE_FILE_INFORMATION *info)
{
  if (!(info->dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) &&
      (info->dwFileAttributes & FILE_ATTRIBUTE_READONLY)) {
    SetFileAttributesW(path, info->dwFileAttributes & ~FILE_ATTRIBUTE_READONLY);
  }
  set_disposition_fn disposition = (set_disposition_fn)(void *)GetProcAddress(
      GetModuleHandleW(L"kernel32.dll"), "SetFileInformationByHandle");
  if (disposition) {
    BOOLEAN remove = TRUE;
    DWORD error = disposition(file, 4, &remove, sizeof(remove)) ? 0 : GetLastError();
    CloseHandle(file);
    return error;
  }
  CloseHandle(file);
  if (!same_output(path, info)) return ERROR_REVISION_MISMATCH;
  BOOL removed = (info->dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? RemoveDirectoryW(path) : DeleteFileW(path);
  return removed ? ERROR_SUCCESS : GetLastError();
}

/* Capture or discard one profile copy. Directory timestamps change as children are removed.
 * @param L lua_State* Path, and on rollback a binary identity plus optional file digest.
 * @param erase int Nonzero for rollback, zero for read-only file fingerprinting.
 * @return int result Digest and identity with stamp, true after removal, or nil and an error.
 * @effect Reads the regular file from a single handle and deletes only a verified journal entry.
 * @ownership Closes the handle and frees the converted path before returning to Lua.
 * @error Raises on a malformed journal key or invalid path.
 */
static int profile_copy(lua_State *L, int erase)
{
  size_t length = 0, bytes = 0;
  int directory = erase && lua_isnoneornil(L, 3);
  const char *selection = erase ? luaL_checklstring(L, 2, &length) : NULL;
  const char *expected = erase && !directory ? luaL_checklstring(L, 3, &bytes) : NULL;
  char identity[5 * sizeof(DWORD) + sizeof(FILETIME)];
  unsigned char digest[32];
  if (erase) luaL_argcheck(L, length == (directory ? 5 * sizeof(DWORD) : sizeof(identity)), 2, "invalid copy identity");
  if (expected) luaL_argcheck(L, bytes == sizeof(digest), 3, "invalid copy digest");
  WCHAR *path = storage_path(yaca_check_wide(L, 1));
  DWORD flags = FILE_FLAG_OPEN_REPARSE_POINT | (directory ? FILE_FLAG_BACKUP_SEMANTICS : FILE_FLAG_SEQUENTIAL_SCAN);
  HANDLE file = CreateFileW(path, (directory ? FILE_READ_ATTRIBUTES : GENERIC_READ) | (erase ? DELETE : 0),
                            FILE_SHARE_READ, NULL, OPEN_EXISTING, flags, NULL);
  BY_HANDLE_FILE_INFORMATION info;
  DWORD error = file == INVALID_HANDLE_VALUE || !GetFileInformationByHandle(file, &info) ? GetLastError() : 0;
  if (!error) {
    DWORD key[5];
    file_key(file, &info, key);
    memcpy(identity, key, sizeof(key));
    memcpy(identity + sizeof(key), &info.ftLastWriteTime, sizeof(FILETIME));
    if ((info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) ||
        !!(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != directory ||
        (selection && memcmp(selection, identity, length))) error = ERROR_REVISION_MISMATCH;
  }
  if (!error && !directory) {
    error = file_digest(file, digest);
    if (!error && expected && memcmp(expected, digest, sizeof(digest))) error = ERROR_REVISION_MISMATCH;
  }
  if (!error && erase) error = dispose_verified(file, path, &info);
  else if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
  free(path);
  if (error) return yaca_push_win_error(L, erase ? "rollback copy" : "snapshot file", error);
  if (erase) { lua_pushboolean(L, 1); return 1; }
  lua_pushlstring(L, (const char *)digest, sizeof(digest));
  lua_pushlstring(L, identity, sizeof(identity));
  return 2;
}

/* Capture a regular file's digest and metadata for a profile transaction.
 * @param L lua_State* UTF-8 path to an ordinary file.
 * @return int result Digest and selection, or nil and a diagnostic.
 * @effect Streams the file while excluding writers.
 * @error Raises on invalid path encoding.
 */
static int l_fs_snapshot(lua_State *L)
{
  return profile_copy(L, 0);
}

/* Remove an unchanged copy or an empty directory still owned by the transaction.
 * @param L lua_State* Path, journal identity and, for a file, its raw SHA-256.
 * @return int result True on success, otherwise nil and a diagnostic.
 * @effect Deletes only a verified journal entry.
 * @error Raises for invalid arguments.
 */
static int l_fs_discard_copy(lua_State *L)
{
  return profile_copy(L, 1);
}

/* Verify a locked XML revision and optionally delete that exact file.
 * @param path const_WCHAR* Validated mirror path protected by the caller's locks.
 * @param expected const_unsigned_char* Exact 32-byte SHA-256.
 * @param selection const_char* Object identity and write stamp, NULL for checkpoint comparisons.
 * @param erase int Nonzero only for a confirmed removal with a selection.
 * @return DWORD result Zero on success, otherwise a Windows error.
 * @effect Reads a regular file and optionally marks it for deletion after verification.
 * @ownership Closes the input handle before returning.
 */
static DWORD verify_revision(const WCHAR *path, const unsigned char *expected, const char *selection, int erase)
{
  HANDLE file = CreateFileW(path, GENERIC_READ | (erase ? DELETE : 0), FILE_SHARE_READ, NULL, OPEN_EXISTING,
                            FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN, NULL);
  if (file == INVALID_HANDLE_VALUE) return GetLastError();
  BY_HANDLE_FILE_INFORMATION info;
  DWORD error = yaca_check_revision(file, expected, selection, &info);
  if (!error && erase && selection) return dispose_verified(file, path, &info);
  CloseHandle(file);
  return error;
}

/* Compare a Lua selection with the locked file and optionally remove it.
 * @param L lua_State* UTF-8 mirror path, raw SHA-256 and concatenated object identity and write time.
 * @param erase int Nonzero to remove a verified selection.
 * @return int result True on success, or nil and a reason on conflict or I/O failure.
 * @effect Verifies original bytes and, for removal, requests deletion under both storage locks.
 * @ownership Releases the converted path before returning to Lua.
 * @error Raises on an invalid argument or path conversion failure.
 */
static int selected_revision(lua_State *L, int erase)
{
  size_t length, bytes;
  const char *digest = luaL_checklstring(L, 2, &length);
  const char *selection = luaL_checklstring(L, 3, &bytes);
  luaL_argcheck(L, length == 32, 2, "expected SHA-256");
  luaL_argcheck(L, bytes == 5 * sizeof(DWORD) + sizeof(FILETIME), 3, "expected file identity and timestamp");
  WCHAR *path = storage_path(yaca_check_wide(L, 1));
  DWORD code = verify_revision(path, (const unsigned char *)digest, selection, erase);
  free(path);
  if (code == ERROR_REVISION_MISMATCH) {
    lua_pushnil(L);
    lua_pushliteral(L, "delete_changed");
    return 2;
  }
  if (code) return yaca_push_win_error(L, erase ? "remove Context" : "verify Context", code);
  lua_pushboolean(L, 1);
  return 1;
}

/* Check the identity, timestamp and contents of a file without modifying it.
 * @param L lua_State* Path, raw digest and file selection returned by the storage layer.
 * @return int result True on a match, otherwise nil and an error.
 * @effect Reads the selected file and releases the handle.
 * @error Raises on invalid paths or malformed fingerprints.
 */
static int l_fs_check_revision(lua_State *L)
{
  return selected_revision(L, 0);
}

/* Delete only the exact confirmed Context revision.
 * @param L lua_State* Path, raw digest and file selection returned by the storage layer.
 * @return int result True after removal, otherwise nil and an error.
 * @effect Deletes only a matching file under its caller's locks.
 * @error Raises on invalid paths or malformed fingerprints.
 */
static int l_fs_remove_revision(lua_State *L)
{
  return selected_revision(L, 1);
}

/* Commit an immutable snapshot and notify the waiting turn only after releasing its lock.
 * @param argument LPVOID Owned checkpoint_job, never a Lua object.
 * @return DWORD result Thread exit status zero. The event carries the actual result.
 * @effect Checks both digests and atomically replaces the XML only on a revision match.
 * @ownership Disposes of the snapshot, path and writer handle on every exit.
 */
static DWORD WINAPI checkpoint_worker(LPVOID argument)
{
  checkpoint_job *job = argument;
  unsigned char digest[32];
  const char *stage = "verify";
  DWORD code = ERROR_SUCCESS;
  if (mbedtls_sha256((const unsigned char *)job->bytes, job->size, digest, 0)) code = ERROR_INVALID_DATA;
  if (!code) code = publish_bytes(job->path, job->bytes, job->size, 0, 0, job->expected, NULL, NULL, 4000, &stage);
  LONG id = job->id;
  CloseHandle(job->lock);
  free(job->path);
  free(job);
  yaca_event_push("commit", id, code ? stage : "saved", code, code ? NULL : (const char *)digest, code ? 0 : 32);
  return 0;
}

/* Acquire a fresh lock or exclusively reuse an empty orphan left by a lost volume.
 * @param path const_WCHAR* Reserved lock filename in a checked storage directory.
 * @return HANDLE result Exclusive handle or INVALID_HANDLE_VALUE on contention or unsafe content.
 * @effect New locks disappear on close. A preexisting empty lock is never truncated or deleted.
 * @ownership Caller closes the successful handle to release the lock.
 */
static HANDLE writer_lock(const WCHAR *path)
{
  HANDLE lock = CreateFileW(path, GENERIC_WRITE | DELETE, 0, NULL, CREATE_NEW,
                            FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, NULL);
  if (lock != INVALID_HANDLE_VALUE || GetLastError() != ERROR_FILE_EXISTS) return lock;
  lock = CreateFileW(path, GENERIC_WRITE, 0, NULL, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
  if (lock == INVALID_HANDLE_VALUE) return lock;
  BY_HANDLE_FILE_INFORMATION info;
  if (!GetFileInformationByHandle(lock, &info) || info.nFileSizeHigh || info.nFileSizeLow ||
      info.nNumberOfLinks != 1 || (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
    CloseHandle(lock);
    SetLastError(ERROR_FILE_EXISTS);
    return INVALID_HANDLE_VALUE;
  }
  return lock;
}

/* Lua: fs_checkpoint(path, bytes, revision) transfers an existing-file write to a worker.
 * @param L lua_State* Absolute path, XML string or dense array of lines, and previous raw SHA-256 under the workspace lock.
 * @return int result One job id on success, or nil and an error message on failure.
 * @effect Acquires the per-file lock before returning control to the Lua scheduler.
 * @ownership Joins immutable lines directly into the worker-owned buffer. No Lua value escapes the caller.
 * @error Raises for malformed arguments, excessive length or an invalid digest.
 */
static int l_fs_checkpoint(lua_State *L)
{
  static LONG sequence;
  size_t size = 0, length;
  const char *bytes = NULL;
  size_t lines = lua_istable(L, 2) ? lua_rawlen(L, 2) : 0;
  if (!lines) bytes = luaL_checklstring(L, 2, &size);
  for (size_t i = 1; i <= lines; ++i) {
    lua_rawgeti(L, 2, (lua_Integer)i);
    luaL_argcheck(L, lua_type(L, -1) == LUA_TSTRING, 2, "expected XML lines");
    if (i > 1) size += 2;
    size_t part = lua_rawlen(L, -1);
    luaL_argcheck(L, size <= 32u * 1024 * 1024 && part <= 32u * 1024 * 1024 - size, 2, "invalid checkpoint length");
    size += part;
    lua_pop(L, 1);
  }
  const char *revision = luaL_checklstring(L, 3, &length);
  luaL_argcheck(L, size && size <= 32u * 1024 * 1024, 2, "invalid checkpoint length");
  luaL_argcheck(L, length == 32, 3, "invalid checkpoint revision");
  WCHAR *path = storage_path(yaca_check_wide(L, 1));
  WCHAR *side = malloc((wcslen(path) + 12) * sizeof(WCHAR));
  checkpoint_job *job = malloc(sizeof(*job) + size);
  DWORD code = ERROR_NOT_ENOUGH_MEMORY;
  if (side && job) {
    wcscpy(side, path);
    wcscat(side, L".yaca-lock");
    job->lock = writer_lock(side);
    code = GetLastError();
    if (job->lock != INVALID_HANDLE_VALUE) {
      LONG id = InterlockedIncrement(&sequence);
      job->id = id;
      job->path = path;
      job->size = size;
      if (bytes) memcpy(job->bytes, bytes, size);
      else {
        char *at = job->bytes;
        for (size_t i = 1; i <= lines; ++i) {
          lua_rawgeti(L, 2, (lua_Integer)i);
          const char *line = lua_tolstring(L, -1, &length);
          if (i > 1) { *at++ = '\r'; *at++ = '\n'; }
          memcpy(at, line, length);
          at += length;
          lua_pop(L, 1);
        }
      }
      memcpy(job->expected, revision, 32);
      HANDLE thread = CreateThread(NULL, 0, checkpoint_worker, job, 0, NULL);
      if (thread) {
        CloseHandle(thread);
        free(side);
        lua_pushinteger(L, id);
        return 1;
      }
      code = GetLastError();
      CloseHandle(job->lock);
    }
  }
  free(side);
  free(job);
  free(path);
  return yaca_push_win_error(L, "start checkpoint", code);
}

/* Run a non-yielding storage transaction while holding an exclusive temporary file.
 * @param L lua_State* UTF-8 lock path and callback taking no arguments.
 * @return int result All callback results, or nil and a Windows diagnostic on lock conflict.
 * @effect Creates a delete-on-close lock or exclusively reuses an empty regular orphan.
 * @ownership Closes the native handle before returning or rethrowing a Lua exception.
 * @error Raises for invalid arguments and propagates callback errors after unlocking.
 */
static int l_fs_locked(lua_State *L)
{
  WCHAR *path;
  HANDLE lock;
  int status;
  luaL_checktype(L, 2, LUA_TFUNCTION);
  lua_settop(L, 2);
  path = storage_path(yaca_check_wide(L, 1));
  lock = writer_lock(path);
  DWORD error = GetLastError();
  free(path);
  if (lock == INVALID_HANDLE_VALUE) return yaca_push_win_error(L, "context lock", error);
  status = lua_pcall(L, 0, LUA_MULTRET, 0);
  CloseHandle(lock);
  if (status != LUA_OK) return lua_error(L);
  return lua_gettop(L) - 1;
}

/* Compute a revision fingerprint without retaining another copy of the document.
 * @param L lua_State* Byte string to hash.
 * @return int result A single 32-byte SHA-256 digest.
 * @error Raises on invalid input or a failed SHA-256 computation.
 */
static int l_sha256(lua_State *L)
{
  size_t size;
  const char *data = luaL_checklstring(L, 1, &size);
  unsigned char digest[32];
  if (mbedtls_sha256((const unsigned char *)data, size, digest, 0))
    return luaL_error(L, "SHA-256 failed");
  lua_pushlstring(L, (const char *)digest, sizeof(digest));
  return 1;
}

/* Preserve XML-incompatible text and read binary fields from earlier Context files.
 * @param L lua_State* Source string and a boolean set when decoding Base64.
 * @return int result One converted string.
 * @error Raises on malformed input, excessive length or allocation failure.
 */
static int l_base64(lua_State *L)
{
  size_t size, capacity, written;
  const unsigned char *data = (const unsigned char *)luaL_checklstring(L, 1, &size);
  int decode = lua_toboolean(L, 2);
  luaL_Buffer buffer;
  if (size > 0x1fffffff) return luaL_error(L, "Base64 input too large");
  capacity = decode ? size + 1 : ((size + 2) / 3) * 4 + 1;
  unsigned char *dest = (unsigned char *)luaL_buffinitsize(L, &buffer, capacity);
  int status = decode ? mbedtls_base64_decode(dest, capacity, &written, data, size)
                      : mbedtls_base64_encode(dest, capacity, &written, data, size);
  if (status) return luaL_error(L, "invalid Base64 field");
  luaL_pushresultsize(&buffer, written);
  return 1;
}

/* Lua: fs_append(path, bytes) appends bytes, creating the file when needed.
 * @param L lua_State* Lua state holding the path and bytes.
 * @return int result 1 on success (true), 2 on failure (nil, message).
 * @effect Writes to the file.
 */
static int l_fs_append(lua_State *L)
{
  size_t size = 0;
  const char *data = luaL_checklstring(L, 2, &size);
  WCHAR *path = storage_path(yaca_check_wide(L, 1));
  HANDLE file = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ, NULL, OPEN_ALWAYS,
                            FILE_ATTRIBUTE_NORMAL, NULL);
  free(path);
  if (file == INVALID_HANDLE_VALUE) return yaca_push_win_error(L, "open", GetLastError());
  /* Not every file system or server keeps to the end by itself when a file is opened for appending only. */
  LARGE_INTEGER end = {0};
  if (!SetFilePointerEx(file, end, NULL, FILE_END) || !yaca_write_all(file, data, size)) {
    DWORD code = GetLastError();
    CloseHandle(file);
    return yaca_push_win_error(L, "append", code);
  }
  CloseHandle(file);
  lua_pushboolean(L, 1);
  return 1;
}

/* Adds the attributes that matter here to the table at the top of the stack.
 * @param L lua_State* Lua state with the table at the top.
 * @param attributes DWORD Attributes of a file or folder.
 * @return void result Sets dir and reparse, and readonly for a file with this mark. For a folder it has another meaning.
 */
static void push_marks(lua_State *L, DWORD attributes)
{
  int folder = (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
  lua_pushboolean(L, folder);
  lua_setfield(L, -2, "dir");
  lua_pushboolean(L, (attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0);
  lua_setfield(L, -2, "reparse");
  if (folder || !(attributes & FILE_ATTRIBUTE_READONLY)) return;
  lua_pushboolean(L, 1);
  lua_setfield(L, -2, "readonly");
}

/* Pushes a table describing one file from its find data.
 * @param L lua_State* Lua state receiving the table.
 * @param data const_WIN32_FIND_DATAW* Directory entry information.
 * @return void result Pushes one table with name, dir, reparse, readonly, size, mtime and full-resolution stamp fields.
 */
static void push_entry(lua_State *L, const WIN32_FIND_DATAW *data)
{
  ULARGE_INTEGER size;
  size.LowPart = data->nFileSizeLow;
  size.HighPart = data->nFileSizeHigh;
  lua_createtable(L, 0, 7);
  lua_pushlstring(L, (const char *)&data->ftLastWriteTime, sizeof(FILETIME));
  lua_setfield(L, -2, "stamp");
  yaca_push_wide(L, data->cFileName, -1);
  lua_setfield(L, -2, "name");
  push_marks(L, data->dwFileAttributes);
  lua_pushinteger(L, (lua_Integer)size.QuadPart);
  lua_setfield(L, -2, "size");
  lua_pushinteger(L, unix_seconds(&data->ftLastWriteTime));
  lua_setfield(L, -2, "mtime");
}

/* Lua: fs_list(path) lists one directory without recursion.
 * @param L lua_State* Lua state holding the directory path.
 * @return int result 1 on success (array of entry tables), 2 on failure (nil, message).
 * @error Raises for an invalid path or insufficient memory for the search pattern.
 */
static int l_fs_list(lua_State *L)
{
  WCHAR *path = look_path(L);
  if (!path) return yaca_push_win_error(L, "list", ERROR_BAD_NETPATH);
  size_t length = wcslen(path);
  WCHAR *pattern = (WCHAR *)malloc((length + 3) * sizeof(WCHAR));
  WIN32_FIND_DATAW data;
  HANDLE find;
  int index = 0;
  if (pattern == NULL) {
    free(path);
    return luaL_error(L, "out of memory");
  }
  memcpy(pattern, path, length * sizeof(WCHAR));
  if (length > 0 && pattern[length - 1] != L'\\' && pattern[length - 1] != L'/') pattern[length++] = L'\\';
  pattern[length++] = L'*';
  pattern[length] = 0;
  free(path);
  find = FindFirstFileW(pattern, &data);
  free(pattern);
  if (find == INVALID_HANDLE_VALUE) {
    DWORD code = GetLastError();
    if (code == ERROR_FILE_NOT_FOUND) {
      lua_newtable(L);
      return 1;
    }
    return yaca_push_win_error(L, "list", code);
  }
  lua_newtable(L);
  do {
    if (wcscmp(data.cFileName, L".") == 0 || wcscmp(data.cFileName, L"..") == 0) continue;
    push_entry(L, &data);
    lua_rawseti(L, -2, ++index);
  } while (FindNextFileW(find, &data));
  {
    DWORD code = GetLastError();
    FindClose(find);
    if (code != ERROR_NO_MORE_FILES) return yaca_push_win_error(L, "list", code);
  }
  return 1;
}

/* Lua: fs_stat(path, spelling?) describes a file or directory.
 * @param L lua_State* Path and optional request for the actual stored leaf name on a literal mirror component.
 * @return int result One table with metadata and optional name, or nil and a diagnostic.
 * @ownership Closes a successful find handle before creating the entry table.
 * @error Raises on an invalid UTF-8 path.
 */
static int l_fs_stat(lua_State *L)
{
  WCHAR *path = look_path(L);
  if (!path) return yaca_push_win_error(L, "stat", ERROR_BAD_NETPATH);
  if (lua_toboolean(L, 2)) {
    WIN32_FIND_DATAW entry;
    HANDLE search = FindFirstFileW(path, &entry);
    DWORD error = GetLastError();
    free(path);
    if (search == INVALID_HANDLE_VALUE) return yaca_push_win_error(L, "find entry", error);
    FindClose(search);
    push_entry(L, &entry);
    return 1;
  }
  WIN32_FILE_ATTRIBUTE_DATA data;
  ULARGE_INTEGER size;
  BOOL ok = GetFileAttributesExW(path, GetFileExInfoStandard, &data);
  free(path);
  if (!ok) return yaca_push_win_error(L, "stat", GetLastError());
  size.LowPart = data.nFileSizeLow;
  size.HighPart = data.nFileSizeHigh;
  lua_createtable(L, 0, 6);
  lua_pushlstring(L, (const char *)&data.ftLastWriteTime, sizeof(FILETIME));
  lua_setfield(L, -2, "stamp");
  push_marks(L, data.dwFileAttributes);
  lua_pushinteger(L, (lua_Integer)size.QuadPart);
  lua_setfield(L, -2, "size");
  lua_pushinteger(L, unix_seconds(&data.ftLastWriteTime));
  lua_setfield(L, -2, "mtime");
  return 1;
}

/* Lua: fs_mkdir(path, exclusive?) creates one directory level.
 * @param L lua_State* Directory path and optional flag to reject an existing directory.
 * @return int result 1 on success (true), 2 on failure (nil, message).
 * @effect Creates a directory.
 */
static int l_fs_mkdir(lua_State *L)
{
  WCHAR *path = look_path(L);
  if (!path) return yaca_push_win_error(L, "mkdir", ERROR_BAD_NETPATH);
  BOOL ok = CreateDirectoryW(path, NULL);
  DWORD code = GetLastError();
  if (!ok && code == ERROR_ALREADY_EXISTS && !lua_toboolean(L, 2)) {
    DWORD attributes = GetFileAttributesW(path);
    ok = attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY);
  }
  free(path);
  if (!ok) return yaca_push_win_error(L, "mkdir", code);
  lua_pushboolean(L, 1);
  return 1;
}

/* Lua: fs_remove(path) deletes a file or an empty directory.
 * @param L lua_State* Lua state holding the path.
 * @return int result 1 on success (true), 2 on failure (nil, message).
 * @effect Clears a read-only attribute if necessary and removes the object.
 * Attempts to restore cleared attributes if removal fails.
 */
static int l_fs_remove(lua_State *L)
{
  WCHAR *path = storage_path(yaca_check_wide(L, 1));
  DWORD attributes = GetFileAttributesW(path);
  BOOL cleared = FALSE;
  BOOL ok;
  if (attributes == INVALID_FILE_ATTRIBUTES) {
    DWORD code = GetLastError();
    free(path);
    return yaca_push_win_error(L, "remove", code);
  }
  if (attributes & FILE_ATTRIBUTE_READONLY) cleared = SetFileAttributesW(path, attributes & ~FILE_ATTRIBUTE_READONLY);
  ok = (attributes & FILE_ATTRIBUTE_DIRECTORY) ? RemoveDirectoryW(path) : DeleteFileW(path);
  if (!ok) {
    DWORD code = GetLastError();
    if (cleared) SetFileAttributesW(path, attributes);
    free(path);
    return yaca_push_win_error(L, "remove", code);
  }
  free(path);
  lua_pushboolean(L, 1);
  return 1;
}

/* Lua: fs_rename(from, to, report_code?) moves a file or directory without replacing an existing target.
 * @param L lua_State* Source, destination and optional request for a numeric error on failure.
 * @return int result True, or nil and a diagnostic followed by the optional Windows error code.
 * @effect Renames the file system object without overwriting another entry.
 * @error Raises on an invalid UTF-8 path.
 */
static int l_fs_rename(lua_State *L)
{
  WCHAR *to;
  WCHAR *from = storage_path(yaca_check_wide_pair(L, 1, 2, &to));
  to = storage_path(to);
  BOOL ok = MoveFileExW(from, to, MOVEFILE_COPY_ALLOWED | MOVEFILE_WRITE_THROUGH);
  DWORD code = GetLastError();
  free(from);
  free(to);
  if (!ok) {
    int report = lua_toboolean(L, 3);
    int count = yaca_push_win_error(L, "rename", code);
    if (report) lua_pushinteger(L, code);
    return count + report;
  }
  lua_pushboolean(L, 1);
  return 1;
}

/* Allow a short-lived directory user to release its handle before a profile retirement retry.
 * @param L lua_State* Delay in milliseconds, limited to 150 per invocation.
 * @return int result No results.
 * @effect Suspends the current thread without re-entering application callbacks during the move.
 * @error Rejects a delay outside the bounded range.
 */
static int l_fs_retry_wait(lua_State *L)
{
  lua_Integer ms = luaL_checkinteger(L, 1);
  luaL_argcheck(L, ms >= 0 && ms <= 150, 1, "invalid retry delay");
  Sleep((DWORD)ms);
  return 0;
}

/* Copy one ordinary file exclusively, with a bounded memory footprint even for large logs.
 * @param L lua_State* UTF-8 source and new private staging path.
 * @return int result True on success, otherwise nil and a diagnostic.
 * @effect Writes only to an unused path. The caller verifies the bytes before publication.
 * @ownership Releases both converted paths before returning.
 * @error Raises for invalid paths or an allocation failure.
 */
static int l_fs_copy_new(lua_State *L)
{
  WCHAR *to;
  WCHAR *from = storage_path(yaca_check_wide_pair(L, 1, 2, &to));
  to = storage_path(to);
  DWORD attributes = GetFileAttributesW(from);
  DWORD code = attributes == INVALID_FILE_ATTRIBUTES ? GetLastError() : ERROR_ACCESS_DENIED;
  if (attributes != INVALID_FILE_ATTRIBUTES && !(attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)))
    code = CopyFileW(from, to, TRUE) ? ERROR_SUCCESS : GetLastError();
  free(from);
  free(to);
  if (code) return yaca_push_win_error(L, "copy", code);
  lua_pushboolean(L, 1);
  return 1;
}

/* Query the physical volume serial and file index for a path, following reparse points and aliases.
 * @param path const_WCHAR* Candidate file or directory path.
 * @param id DWORD* Three-element output array receiving volume serial, high index and low index.
 * @return int result Nonzero when the target exists and its file identity was read.
 * @ownership Opens and immediately closes a metadata-only handle.
 */
static int object_identity(const WCHAR *path, DWORD id[3])
{
  HANDLE handle = CreateFileW(path, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                              OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  if (handle == INVALID_HANDLE_VALUE) return 0;
  BY_HANDLE_FILE_INFORMATION info;
  int ok = GetFileInformationByHandle(handle, &info) != 0;
  CloseHandle(handle);
  if (!ok) return 0;
  id[0] = info.dwVolumeSerialNumber;
  id[1] = info.nFileIndexHigh;
  id[2] = info.nFileIndexLow;
  return 1;
}

/* Normalize a Windows path for containment checks by removing device prefixes, short aliases and segment dots.
 * @param raw const_WCHAR* Input path supplied by Lua.
 * @param out WCHAR* Output buffer of at least cap code units.
 * @param cap size_t Output capacity in UTF-16 code units.
 * @return size_t result Normalized length in UTF-16 code units, or zero on overflow.
 * @effect Resolves relative paths and existing 8.3 components without creating or modifying files.
 */
static size_t normalize_win_path(const WCHAR *raw, WCHAR *out, size_t cap)
{
  WCHAR *full = (WCHAR *)malloc(32768 * sizeof(WCHAR));
  WCHAR *expanded = (WCHAR *)malloc(32768 * sizeof(WCHAR));
  if (!full || !expanded) {
    free(full);
    free(expanded);
    return 0;
  }
  const WCHAR *src = raw;
  if (!wcsncmp(src, L"\\\\?\\UNC\\", 8) || !wcsncmp(src, L"\\\\.\\UNC\\", 8)) {
    full[0] = L'\\';
    full[1] = L'\\';
    lstrcpynW(full + 2, src + 8, 32766);
    src = full;
  } else if ((!wcsncmp(src, L"\\\\?\\", 4) || !wcsncmp(src, L"\\\\.\\", 4)) &&
             src[4] && src[5] == L':') {
    src += 4;
  }
  DWORD len = GetFullPathNameW(src, 32768, expanded, NULL);
  if (!len || len >= 32768) {
    free(full);
    free(expanded);
    return 0;
  }
  long_path_fn to_long = (long_path_fn)(void *)GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "GetLongPathNameW");
  const WCHAR *chosen = expanded;
  if (to_long) {
    DWORD llen = to_long(expanded, full, 32768);
    if (llen && llen < 32768) chosen = full;
  }
  /* Copy prefix verbatim, then strip Windows-ignored trailing dots and spaces from every subsequent segment. */
  size_t pos = 0, i = 0;
  if (chosen[0] && chosen[1] == L':' && chosen[2] == L'\\') {
    if (cap < 4) { free(full); free(expanded); return 0; }
    out[pos++] = chosen[0];
    out[pos++] = L':';
    out[pos++] = L'\\';
    i = 3;
  } else if (chosen[0] == L'\\' && chosen[1] == L'\\') {
    const WCHAR *s1 = wcschr(chosen + 2, L'\\');
    const WCHAR *s2 = s1 ? wcschr(s1 + 1, L'\\') : NULL;
    size_t pfx = s2 ? (size_t)(s2 - chosen + 1) : wcslen(chosen);
    if (pfx >= cap) { free(full); free(expanded); return 0; }
    memcpy(out, chosen, pfx * sizeof(WCHAR));
    pos = pfx;
    i = pfx;
  }
  size_t prefix_end = pos;
  while (chosen[i]) {
    while (chosen[i] == L'\\' || chosen[i] == L'/') ++i;
    if (!chosen[i]) break;
    size_t seg_start = i;
    while (chosen[i] && chosen[i] != L'\\' && chosen[i] != L'/') ++i;
    size_t seg_end = i;
    while (seg_end > seg_start && (chosen[seg_end - 1] == L'.' || chosen[seg_end - 1] == L' ')) --seg_end;
    if (seg_end == seg_start) continue;
    if (pos > prefix_end) {
      if (pos + 1 >= cap) { free(full); free(expanded); return 0; }
      out[pos++] = L'\\';
    }
    size_t seg_len = seg_end - seg_start;
    if (pos + seg_len >= cap) { free(full); free(expanded); return 0; }
    memcpy(out + pos, chosen + seg_start, seg_len * sizeof(WCHAR));
    pos += seg_len;
  }
  while (pos > prefix_end && out[pos - 1] == L'\\') --pos;
  out[pos] = 0;
  free(full);
  free(expanded);
  return pos;
}

/* Lua: fs_within(path, root) checks whether path equals or lies inside root across Windows path aliases.
 * @param L lua_State* Candidate path and protected root directory in UTF-8.
 * @return int result One boolean: true when lexical normalization or physical ancestor identity matches root.
 * @effect Performs read-only metadata queries on existing ancestors without modifying the filesystem.
 * @error Raises on invalid UTF-8 arguments.
 */
static int l_fs_within(lua_State *L)
{
  WCHAR *raw_path, *raw_root;
  raw_path = yaca_check_wide_pair(L, 1, 2, &raw_root);
  WCHAR *norm_path = (WCHAR *)malloc(32768 * sizeof(WCHAR));
  WCHAR *norm_root = (WCHAR *)malloc(32768 * sizeof(WCHAR));
  int inside = 0;
  if (norm_path && norm_root) {
    size_t plen = normalize_win_path(raw_path, norm_path, 32768);
    size_t rlen = normalize_win_path(raw_root, norm_root, 32768);
    if (plen && rlen) {
      size_t cmp_len = rlen;
      if (cmp_len > 3 && norm_root[cmp_len - 1] == L'\\') --cmp_len;
      if (plen >= cmp_len && (plen == cmp_len || norm_path[cmp_len] == L'\\' ||
          (cmp_len == 3 && norm_root[2] == L'\\'))) {
        WCHAR saved = norm_path[cmp_len];
        norm_path[cmp_len] = 0;
        if (lstrcmpiW(norm_path, norm_root) == 0) inside = 1;
        norm_path[cmp_len] = saved;
      }
    }
  }
  if (!inside) {
    DWORD root_id[3], cur_id[3];
    if (object_identity(raw_root, root_id)) {
      WCHAR *walk = (WCHAR *)malloc((wcslen(raw_path) + 1) * sizeof(WCHAR));
      if (walk) {
        wcscpy(walk, raw_path);
        for (;;) {
          if (object_identity(walk, cur_id) && memcmp(cur_id, root_id, sizeof(root_id)) == 0) {
            inside = 1;
            break;
          }
          WCHAR *slash = wcsrchr(walk, L'\\');
          if (!slash || slash <= walk + 2) break;
          if (slash == walk + 2 && walk[1] == L':') {
            if (walk[3] == 0) break;
            walk[3] = 0;
          } else {
            *slash = 0;
          }
        }
        free(walk);
      }
    }
  }
  free(norm_path);
  free(norm_root);
  free(raw_path);
  free(raw_root);
  lua_pushboolean(L, inside);
  return 1;
}

/* Lua: fs_full_path(path) resolves a path against the current directory.
 * @param L lua_State* Lua state holding the path.
 * @return int result 1 on success (absolute path), 2 on failure (nil, message).
 */
static int l_fs_full_path(lua_State *L)
{
  WCHAR *path = yaca_check_wide(L, 1);
  WCHAR buffer[32768];
  DWORD length = GetFullPathNameW(path, 32768, buffer, NULL);
  free(path);
  if (length == 0 || length >= 32768) return yaca_push_win_error(L, "full path", GetLastError());
  yaca_push_wide(L, buffer, (int)length);
  return 1;
}

/* Lua: fs_exe_path() returns the absolute path of the running executable.
 * @param L lua_State* Lua state receiving the path.
 * @return int result 1 on success (executable path), 2 on failure (nil, message).
 */
static int l_fs_exe_path(lua_State *L)
{
  WCHAR buffer[32768];
  DWORD length = GetModuleFileNameW(NULL, buffer, 32768);
  if (length == 0 || length >= 32768) return yaca_push_win_error(L, "module path", GetLastError());
  yaca_push_wide(L, buffer, (int)length);
  return 1;
}

/* Lua: fs_cwd() returns the current working directory.
 * @param L lua_State* Lua state receiving the path.
 * @return int result 1 on success (directory path), 2 on failure (nil, message).
 */
static int l_fs_cwd(lua_State *L)
{
  WCHAR buffer[32768];
  DWORD length = GetCurrentDirectoryW(32768, buffer);
  if (length == 0 || length >= 32768) return yaca_push_win_error(L, "current directory", GetLastError());
  yaca_push_wide(L, buffer, (int)length);
  return 1;
}

/* Lua: fs_leave_cwd() makes the system folder the current one. A current folder keeps its disk in use, also for every
 * program started from here that outlives this one, such as an editor or the input service of Windows. A memory stick
 * could not be removed safely then.
 * @param L lua_State* No arguments.
 * @return int result 1 on success (true), 2 on failure (nil, message).
 * @effect Changes the current directory of the process.
 */
static int l_fs_leave_cwd(lua_State *L)
{
  WCHAR buffer[MAX_PATH];
  UINT length = GetSystemDirectoryW(buffer, MAX_PATH);
  if (length == 0 || length >= MAX_PATH || !SetCurrentDirectoryW(buffer))
    return yaca_push_win_error(L, "leave directory", GetLastError());
  lua_pushboolean(L, 1);
  return 1;
}

/* Lua: fs_drives() lists logical drive roots such as "C:\\".
 * @param L lua_State* Lua state receiving the list.
 * @return int result 1 value: array of drive root strings.
 */
static int l_fs_drives(lua_State *L)
{
  WCHAR buffer[512];
  DWORD length = GetLogicalDriveStringsW(511, buffer);
  WCHAR *cursor = buffer;
  int index = 0;
  lua_newtable(L);
  if (length == 0 || length > 511) return 1;
  while (*cursor) {
    yaca_push_wide(L, cursor, -1);
    lua_rawseti(L, -2, ++index);
    cursor += wcslen(cursor) + 1;
  }
  return 1;
}

/* Tell whether a disk that Windows reports as fixed can be unplugged: one on USB or FireWire, or an attached disk image.
 * @param root const_WCHAR* Drive root such as "E:\\".
 * @return int result Nonzero for such a disk, zero for any other or when the driver does not say.
 * @effect Asks the storage driver for its description. This needs no special rights and does not touch the medium.
 */
static int outside_disk(const WCHAR *root)
{
  WCHAR device[] = L"\\\\.\\X:";
  device[4] = root[0];
  HANDLE disk = CreateFileW(device, 0, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
  if (disk == INVALID_HANDLE_VALUE) return 0;
  STORAGE_PROPERTY_QUERY question;
  /* The strings of the device follow its description. */
  DWORD room[256];
  const STORAGE_DEVICE_DESCRIPTOR *answer = (const STORAGE_DEVICE_DESCRIPTOR *)room;
  DWORD size = 0;
  memset(&question, 0, sizeof(question));
  memset(room, 0, sizeof(room));
  question.PropertyId = StorageDeviceProperty;
  question.QueryType = PropertyStandardQuery;
  BOOL ok = DeviceIoControl(disk, IOCTL_STORAGE_QUERY_PROPERTY, &question, sizeof(question), room, sizeof(room), &size, NULL);
  CloseHandle(disk);
  if (!ok || size < offsetof(STORAGE_DEVICE_DESCRIPTOR, RawPropertiesLength)) return 0;
  /* 14 and 15 are the types that Windows 7 and later give to disk images. */
  int bus = (int)answer->BusType;
  return bus == BusTypeUsb || bus == BusType1394 || bus == 14 || bus == 15;
}

/* Lua: fs_drive_info(root) describes one drive without waiting for media that is not there.
 * Floppy drives are never probed, and Windows is told not to ask for a missing disk.
 * @param L lua_State* Drive root such as "C:\\".
 * @return int result One table: kind (fixed, removable, remote, cdrom, ramdisk or unknown),
 *                    label and format (such as NTFS or FAT32) when the volume answered, ready when it did, and
 *                    external for a fixed disk that can be unplugged.
 * @error Raises for invalid text.
 */
static int l_fs_drive_info(lua_State *L)
{
  WCHAR *root = yaca_check_wide(L, 1);
  UINT type = GetDriveTypeW(root);
  const char *kind = type == DRIVE_FIXED ? "fixed" : type == DRIVE_REMOVABLE ? "removable" :
      type == DRIVE_REMOTE ? "remote" : type == DRIVE_CDROM ? "cdrom" : type == DRIVE_RAMDISK ? "ramdisk" : "unknown";
  WCHAR letter = (WCHAR)(root[0] & ~0x20);
  int floppy = type == DRIVE_REMOVABLE && (letter == L'A' || letter == L'B');
  lua_createtable(L, 0, 5);
  lua_pushstring(L, kind);
  lua_setfield(L, -2, "kind");
  if (type == DRIVE_FIXED && root[0] && root[1] == L':' && outside_disk(root)) {
    lua_pushboolean(L, 1);
    lua_setfield(L, -2, "external");
  }
  if ((type == DRIVE_FIXED || type == DRIVE_REMOVABLE || type == DRIVE_RAMDISK) && !floppy) {
    WCHAR label[MAX_PATH + 1], format[MAX_PATH + 1];
    if (GetVolumeInformationW(root, label, MAX_PATH + 1, NULL, NULL, NULL, format, MAX_PATH + 1)) {
      yaca_push_wide(L, label, -1);
      lua_setfield(L, -2, "label");
      yaca_push_wide(L, format, -1);
      lua_setfield(L, -2, "format");
      lua_pushboolean(L, 1);
      lua_setfield(L, -2, "ready");
    }
  }
  free(root);
  return 1;
}

/* Signature of SHGetFolderPathW, looked up at run time from shell32.dll.
 * @param owner HWND Unused owner window.
 * @param folder int CSIDL value.
 * @param token HANDLE Access token, NULL for the current user.
 * @param flags DWORD SHGFP_TYPE_CURRENT.
 * @param path LPWSTR Receives the folder, MAX_PATH characters.
 * @return HRESULT result S_OK on success.
 */
typedef HRESULT (WINAPI *folder_path_fn)(HWND owner, int folder, HANDLE token, DWORD flags, LPWSTR path);

/* Lua: fs_known(name) returns a standard folder of the current user.
 * @param L lua_State* One of desktop, documents, local_appdata, appdata or profile.
 * @return int result The absolute folder, or nil when Windows cannot provide it.
 * @error Raises for an unknown name.
 */
static int l_fs_known(lua_State *L)
{
  static const char *const names[] = {"desktop", "documents", "local_appdata", "appdata", "profile", NULL};
  static const int folders[] = {0x0010, 0x0005, 0x001c, 0x001a, 0x0028};
  int which = luaL_checkoption(L, 1, NULL, names);
  HMODULE shell = GetModuleHandleW(L"shell32.dll");
  folder_path_fn get = shell ? (folder_path_fn)(void *)GetProcAddress(shell, "SHGetFolderPathW") : NULL;
  WCHAR path[MAX_PATH];
  if (get && SUCCEEDED(get(NULL, folders[which], NULL, 0, path)) && path[0]) yaca_push_wide(L, path, -1);
  else lua_pushnil(L);
  return 1;
}

/* Lua: fs_link(path) tells where a folder link or a symbolic link leads, without following it.
 * @param L lua_State* Path as the first argument.
 * @return int result 1 value: the target as the link names it, or nil for anything that is no such link, as a file that a
 * cloud service keeps elsewhere.
 * @effect Opens the link itself for a moment.
 * @error Raises on an invalid UTF-8 path or when memory runs out.
 */
static int l_fs_link(lua_State *L)
{
  WCHAR *path = look_path(L);
  HANDLE file;
  DWORD got = 0;
  /* Tag, two lengths, then offset and length in bytes of the full and of the readable name. A symbolic link adds flags. */
  DWORD *data = (DWORD *)calloc(1, 16384 + sizeof(DWORD));
  if (!data) {
    free(path);
    return luaL_error(L, "out of memory");
  }
  file = path ? CreateFileW(path, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                            FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL) : INVALID_HANDLE_VALUE;
  free(path);
  if (file != INVALID_HANDLE_VALUE) {
    if (!DeviceIoControl(file, 0x000900A8, NULL, 0, data, 16384, &got, NULL)) got = 0;
    CloseHandle(file);
  }
  size_t start = data[0] == 0xA0000003 ? 16 : data[0] == 0xA000000C ? 20 : 0;
  const USHORT *names = (const USHORT *)((const char *)data + 8);
  int readable = got > 20 && names[3] > 0;
  size_t offset = start + (readable ? names[2] : names[0]), length = readable ? names[3] : names[1];
  if (!start || got <= start || !length || offset + length > got || offset % 2) lua_pushnil(L);
  else {
    WCHAR *name = (WCHAR *)((char *)data + offset);
    name[length / sizeof(WCHAR)] = 0;
    yaca_push_wide(L, wcsncmp(name, L"\\??\\", 4) ? name : name + 4, -1);
  }
  free(data);
  return 1;
}

/* Lua: env_get(name) reads an environment variable.
 * @param L lua_State* Lua state holding the variable name.
 * @return int result 1 value: the value, or nil when unset.
 */
static int l_env_get(lua_State *L)
{
  WCHAR *name = yaca_check_wide(L, 1);
  WCHAR buffer[32768];
  DWORD length = GetEnvironmentVariableW(name, buffer, 32768);
  free(name);
  if (length == 0 || length >= 32768) {
    lua_pushnil(L);
    return 1;
  }
  yaca_push_wide(L, buffer, (int)length);
  return 1;
}

/* Check whether the effective Windows token has the local Administrators group enabled.
 * @param L lua_State* State receiving a boolean, or nil when Windows cannot answer.
 * @return int result One value. No operation requests elevation.
 * @ownership The allocated group SID is freed before returning to Lua.
 */
static int l_sys_admin(lua_State *L)
{
  SID_IDENTIFIER_AUTHORITY authority = SECURITY_NT_AUTHORITY;
  PSID group = NULL;
  BOOL enabled = FALSE, checked = FALSE;
  if (AllocateAndInitializeSid(&authority, 2, SECURITY_BUILTIN_DOMAIN_RID, DOMAIN_ALIAS_RID_ADMINS,
                               0, 0, 0, 0, 0, 0, &group)) {
    checked = CheckTokenMembership(NULL, group, &enabled);
    FreeSid(group);
  }
  if (checked) lua_pushboolean(L, enabled);
  else lua_pushnil(L);
  return 1;
}

/* Dynamic time-zone conversion on systems with historical daylight-saving rules.
 * @param zone const_void* NULL selects the active Windows zone without new SDK header dependencies.
 * @param utc const_SYSTEMTIME* Absolute input in UTC.
 * @param local SYSTEMTIME* Receives the corresponding wall clock.
 * @return BOOL result Nonzero when the system converted the timestamp.
 */
typedef BOOL (WINAPI *zone_local_fn)(const void *zone, const SYSTEMTIME *utc, SYSTEMTIME *local);

/* Lua: sys_local_time(epoch) displays the time of an event using the active Windows time zone.
 * @param L lua_State* UTC seconds since 1970, limited to years supported by the release parser.
 * @return int result One local timestamp with UTC offset, or explicitly labelled UTC if conversion fails.
 * @error Rejects out-of-range timestamps.
 */
static int l_sys_local_time(lua_State *L)
{
  lua_Integer epoch = luaL_checkinteger(L, 1);
  luaL_argcheck(L, epoch >= 0 && epoch <= 32503679999LL, 1, "expected a timestamp in 1970..2999");
  ULARGE_INTEGER ticks;
  ticks.QuadPart = ((ULONGLONG)epoch + 11644473600ULL) * 10000000ULL;
  FILETIME instant = { ticks.LowPart, ticks.HighPart }, civil;
  SYSTEMTIME utc, local;
  if (!FileTimeToSystemTime(&instant, &utc)) return luaL_error(L, "invalid UTC time");
  HMODULE kernel = GetModuleHandleW(L"kernel32.dll");
  zone_local_fn convert = (zone_local_fn)(void *)GetProcAddress(kernel, "SystemTimeToTzSpecificLocalTimeEx");
  BOOL converted = convert && convert(NULL, &utc, &local);
  if (!converted) {
    convert = (zone_local_fn)(void *)GetProcAddress(kernel, "SystemTimeToTzSpecificLocalTime");
    converted = convert && convert(NULL, &utc, &local);
  }
  int offset = 0;
  if (converted && SystemTimeToFileTime(&local, &civil)) {
    /* Interpret the wall-clock fields on the same scale to obtain the offset at the event. */
    ULARGE_INTEGER wall;
    wall.LowPart = civil.dwLowDateTime;
    wall.HighPart = civil.dwHighDateTime;
    offset = (int)(((LONGLONG)wall.QuadPart - (LONGLONG)ticks.QuadPart) / 600000000LL);
  } else local = utc;
  char text[72];
  snprintf(text, sizeof(text), "%04u-%02u-%02u %02u:%02u:%02u UTC%c%02d:%02d",
           local.wYear, local.wMonth, local.wDay, local.wHour, local.wMinute, local.wSecond,
           offset < 0 ? '-' : '+', abs(offset) / 60, abs(offset) % 60);
  lua_pushstring(L, text);
  return 1;
}

/* Lua: sys_info() reports the real Windows version and machine facts.
 * @param L lua_State* Lua state receiving the table.
 * @return int result 1 value: table with major, minor, build, service_pack, server, wow64, computer, user and ui_language.
 */
static int l_sys_info(lua_State *L)
{
  OSVERSIONINFOEXW version;
  rtl_get_version_fn rtl_get_version;
  is_wow64_process_fn is_wow64_process;
  BOOL wow64 = FALSE;
  WCHAR name[256];
  DWORD length;
  memset(&version, 0, sizeof(version));
  version.dwOSVersionInfoSize = sizeof(version);
  rtl_get_version = (rtl_get_version_fn)(void *)GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion");
  if (rtl_get_version == NULL || rtl_get_version(&version) != 0) {
    version.dwOSVersionInfoSize = sizeof(version);
    GetVersionExW((OSVERSIONINFOW *)&version);
  }
  is_wow64_process = (is_wow64_process_fn)(void *)GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "IsWow64Process");
  if (is_wow64_process != NULL) is_wow64_process(GetCurrentProcess(), &wow64);
  lua_createtable(L, 0, 9);
  lua_pushinteger(L, (lua_Integer)version.dwMajorVersion);
  lua_setfield(L, -2, "major");
  lua_pushinteger(L, (lua_Integer)version.dwMinorVersion);
  lua_setfield(L, -2, "minor");
  lua_pushinteger(L, (lua_Integer)version.dwBuildNumber);
  lua_setfield(L, -2, "build");
  yaca_push_wide(L, version.szCSDVersion, -1);
  lua_setfield(L, -2, "service_pack");
  lua_pushboolean(L, version.wProductType != VER_NT_WORKSTATION);
  lua_setfield(L, -2, "server");
  lua_pushboolean(L, wow64);
  lua_setfield(L, -2, "wow64");
  length = 256;
  if (GetComputerNameW(name, &length)) yaca_push_wide(L, name, (int)length);
  else lua_pushliteral(L, "");
  lua_setfield(L, -2, "computer");
  length = 256;
  if (GetUserNameW(name, &length)) yaca_push_wide(L, name, -1);
  else lua_pushliteral(L, "");
  lua_setfield(L, -2, "user");
  lua_pushinteger(L, (lua_Integer)GetUserDefaultUILanguage());
  lua_setfield(L, -2, "ui_language");
  /* Present since Windows 2000: physical memory in MiB, both code pages and CPUs. The older GlobalMemoryStatus stops at 4 GB. */
  MEMORYSTATUSEX memory;
  memset(&memory, 0, sizeof(memory));
  memory.dwLength = sizeof(memory);
  GlobalMemoryStatusEx(&memory);
  lua_pushinteger(L, (lua_Integer)(memory.ullTotalPhys / (1024 * 1024)));
  lua_setfield(L, -2, "memory_mb");
  lua_pushinteger(L, (lua_Integer)GetACP());
  lua_setfield(L, -2, "acp");
  lua_pushinteger(L, (lua_Integer)GetOEMCP());
  lua_setfield(L, -2, "oemcp");
  SYSTEM_INFO system;
  GetSystemInfo(&system);
  lua_pushinteger(L, (lua_Integer)system.dwNumberOfProcessors);
  lua_setfield(L, -2, "cpus");
  return 1;
}

/* Bytes of the program that are locked in memory so far, and whether the work has begun. */
static volatile LONG image_held, image_asked;

/* Load every page of the program and lock it in memory. Windows reads the pages of a program from its file when they are
 * needed, and ends the process when the file is gone by then.
 * @param unused void* Not used.
 * @return DWORD result Zero.
 * @effect Raises the smallest working set of the process by the size of the image. Without the right to do so the pages are
 * only read once, which keeps them for as long as Windows does not need the memory.
 */
static DWORD WINAPI hold_image(void *unused)
{
  BYTE *image = (BYTE *)GetModuleHandleW(NULL);
  const IMAGE_NT_HEADERS *headers = (const IMAGE_NT_HEADERS *)(image + ((const IMAGE_DOS_HEADER *)image)->e_lfanew);
  SIZE_T size = headers->OptionalHeader.SizeOfImage, low, high, step = 65536;
  HANDLE process = GetCurrentProcess();
  (void)unused;
  if (GetProcessWorkingSetSize(process, &low, &high))
    SetProcessWorkingSetSize(process, low + size + 1048576, high + size + 1048576);
  for (SIZE_T at = 0; at < size; at += step) {
    SIZE_T part = size - at < step ? size - at : step;
    /* Small steps, because the other threads cannot load a page of their own meanwhile. Both calls return when a page
     * cannot be read, where an ordinary access would end the process. */
    if (VirtualLock(image + at, part)) InterlockedExchangeAdd(&image_held, (LONG)part);
    else IsBadReadPtr(image + at, part);
  }
  return 0;
}

/* Lua: sys_hold_image() keeps the whole program in memory, for a program on a disk that can be unplugged.
 * @param L lua_State* No arguments.
 * @return int result Bytes locked so far. The work goes on in the background after the first call.
 * @effect The first call starts a thread that ends by itself.
 */
static int l_sys_hold_image(lua_State *L)
{
  if (!InterlockedExchange(&image_asked, 1)) {
    HANDLE thread = CreateThread(NULL, 0, hold_image, NULL, 0, NULL);
    if (thread) CloseHandle(thread);
  }
  lua_pushinteger(L, image_held);
  return 1;
}

static const luaL_Reg fs_functions[] = {
  {"fs_identity", l_fs_identity}, {"fs_links", l_fs_links},
  {"fs_read", l_fs_read},
  {"fs_read_at", l_fs_read_at},
  {"fs_open_read", l_fs_open_read},
  {"fs_open", l_fs_open},
  {"fs_write", l_fs_write},
  {"fs_checkpoint", l_fs_checkpoint},
  {"fs_locked", l_fs_locked},
  {"sha256", l_sha256},
  {"base64", l_base64},
  {"fs_append", l_fs_append},
  {"fs_list", l_fs_list},
  {"fs_stat", l_fs_stat},
  {"fs_mkdir", l_fs_mkdir},
  {"fs_remove", l_fs_remove},
  {"fs_remove_revision", l_fs_remove_revision},
  {"fs_snapshot", l_fs_snapshot},
  {"fs_discard_copy", l_fs_discard_copy},
  {"fs_check_revision", l_fs_check_revision},
  {"fs_rename", l_fs_rename},
  {"fs_retry_wait", l_fs_retry_wait},
  {"fs_copy_new", l_fs_copy_new},
  {"fs_within", l_fs_within},
  {"fs_full_path", l_fs_full_path},
  {"fs_link", l_fs_link},
  {"fs_exe_path", l_fs_exe_path},
  {"fs_cwd", l_fs_cwd},
  {"fs_leave_cwd", l_fs_leave_cwd},
  {"fs_drives", l_fs_drives},
  {"fs_drive_info", l_fs_drive_info},
  {"fs_known", l_fs_known},
  {"env_get", l_env_get},
  {"sys_info", l_sys_info},
  {"sys_local_time", l_sys_local_time},
  {"sys_admin", l_sys_admin},
  {"sys_hold_image", l_sys_hold_image},
  {NULL, NULL}
};

/* Registers the file system and system information functions into the module table.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions in place.
 */
void yaca_open_fs(lua_State *L)
{
  luaL_setfuncs(L, fs_functions, 0);
}
