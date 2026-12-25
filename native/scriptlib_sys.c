/*
Author: WaterRun
Date: 2026-12-25
File: scriptlib_sys.c
Description: Read-only system inspection for the lua tool: registry values, processes, services, classic event logs, memory and drives, plus DNS lookup, a TCP reachability check and a streaming archive reader over the bundled libarchive. Only Windows 2000 era APIs are imported; newer ones are looked up at run time.
*/

#include "yaca.h"
#include <tlhelp32.h>
#include <psapi.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#define LIBARCHIVE_STATIC
#include <archive.h>
#include <archive_entry.h>

#define ARCHIVE_TYPE "yaca.script.archive"
#define ARCHIVE_BLOCK 65536
#define EVENT_INSERTS 200
#define MODULE_CACHE 16

#ifndef PROCESS_QUERY_LIMITED_INFORMATION
#define PROCESS_QUERY_LIMITED_INFORMATION 0x1000
#endif
#ifndef KEY_WOW64_64KEY
#define KEY_WOW64_64KEY 0x0100
#endif
#ifndef KEY_WOW64_32KEY
#define KEY_WOW64_32KEY 0x0200
#endif

/* Signature of IsWow64Process, absent from early XP.
 * @param process HANDLE Process to query.
 * @param result BOOL* Receives TRUE for a 32-bit process on 64-bit Windows.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *wow64_query_fn)(HANDLE process, BOOL *result);

/* Signature of Wow64DisableWow64FsRedirection (XP x64 and later).
 * @param state PVOID* Receives the previous redirection state.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *wow64_disable_fn)(PVOID *state);

/* Signature of Wow64RevertWow64FsRedirection (XP x64 and later).
 * @param state PVOID Previous redirection state passed by value.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *wow64_revert_fn)(PVOID state);

/* Signature of QueryFullProcessImageNameW (Vista and later).
 * @param process HANDLE Process opened with query rights.
 * @param flags DWORD Zero for a Win32 path.
 * @param name LPWSTR Receives the path.
 * @param size PDWORD Buffer size in characters, updated with the length.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *image_name_fn)(HANDLE process, DWORD flags, LPWSTR name, PDWORD size);

/* Signature of GetModuleFileNameExW from psapi.dll.
 * @param process HANDLE Process opened with query and read rights.
 * @param module HMODULE NULL for the main executable.
 * @param name LPWSTR Receives the path.
 * @param size DWORD Buffer size in characters.
 * @return DWORD result Length copied, zero on failure.
 */
typedef DWORD (WINAPI *module_name_fn)(HANDLE process, HMODULE module, LPWSTR name, DWORD size);

/* Signature of GetProcessMemoryInfo from psapi.dll or K32GetProcessMemoryInfo from kernel32.
 * @param process HANDLE Process opened with query rights.
 * @param counters PPROCESS_MEMORY_COUNTERS Receives the counters.
 * @param size DWORD Structure size.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *memory_info_fn)(HANDLE process, PPROCESS_MEMORY_COUNTERS counters, DWORD size);

/* Signature of GetTickCount64 (Vista and later).
 * @param none No arguments.
 * @return ULONGLONG result Milliseconds since the system started.
 */
typedef ULONGLONG (WINAPI *tick64_fn)(void);

/* @struct script_archive One archive file opened for streaming reads.
 * @field archive struct_archive* libarchive reader, or NULL after close.
 * @field entry struct_archive_entry* Header of the current member, owned by the reader; NULL before the first.
 * @field file HANDLE Archive file, or INVALID_HANDLE_VALUE after close.
 * @field block unsigned_char[ARCHIVE_BLOCK] Buffer lent to libarchive by the read callback.
 */
typedef struct script_archive {
  struct archive *archive;
  struct archive_entry *entry;
  HANDLE file;
  unsigned char block[ARCHIVE_BLOCK];
} script_archive;

/* @struct registry_name One accepted spelling of a predefined registry root.
 * @field name const_char* Abbreviated or full root name.
 * @field key HKEY Predefined key handle.
 */
typedef struct registry_name {
  const char *name;
  HKEY key;
} registry_name;

/* @struct message_module One loaded event message file for the current events call.
 * @field source WCHAR[256] Event source the module belongs to.
 * @field modules HMODULE[4] Message files listed by the source, NULL when absent.
 */
typedef struct message_module {
  WCHAR source[256];
  HMODULE modules[4];
} message_module;

/* Tell whether this 32-bit process runs on 64-bit Windows.
 * @param none No arguments.
 * @return int result Nonzero under WOW64.
 */
static int under_wow64(void)
{
  static int known = 0, wow64 = 0;
  if (!known) {
    BOOL value = FALSE;
    wow64_query_fn query = (wow64_query_fn)(void *)GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "IsWow64Process");
    if (query && query(GetCurrentProcess(), &value)) wow64 = value != FALSE;
    known = 1;
  }
  return wow64;
}

/* Load a DLL from the system directory only, never from the search path.
 * @param name const_WCHAR* File name such as L"psapi.dll".
 * @return HMODULE result Module handle kept for the process lifetime, or NULL.
 * @effect Loads the module on first use.
 */
static HMODULE system_module(const WCHAR *name)
{
  WCHAR path[MAX_PATH + 32];
  UINT length = GetSystemDirectoryW(path, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return NULL;
  path[length] = L'\\';
  lstrcpynW(path + length + 1, name, 31);
  return LoadLibraryW(path);
}

/* Push FILETIME as seconds since 1970-01-01 UTC.
 * @param L lua_State* Lua state receiving the integer.
 * @param time const_FILETIME* Windows timestamp.
 * @return void result Pushes one integer.
 */
static void push_filetime(lua_State *L, const FILETIME *time)
{
  ULARGE_INTEGER value;
  value.LowPart = time->dwLowDateTime;
  value.HighPart = time->dwHighDateTime;
  lua_pushinteger(L, (lua_Integer)(value.QuadPart / 10000000ULL) - (lua_Integer)11644473600LL);
}

/* Registry ---------------------------------------------------------------------------------------- */

/* Split a registry path into its root key and the remaining subkey.
 * @param L lua_State* Lua state for errors.
 * @param path const_char* Path such as "HKLM\\SOFTWARE\\Microsoft"; slashes are accepted.
 * @param rest const_char** Receives the subkey text after the root and its separator.
 * @return HKEY result Predefined root key.
 * @error Raises for an unknown root.
 */
static HKEY registry_root(lua_State *L, const char *path, const char **rest)
{
  static const registry_name roots[] = {
    {"HKLM", HKEY_LOCAL_MACHINE}, {"HKEY_LOCAL_MACHINE", HKEY_LOCAL_MACHINE},
    {"HKCU", HKEY_CURRENT_USER}, {"HKEY_CURRENT_USER", HKEY_CURRENT_USER},
    {"HKCR", HKEY_CLASSES_ROOT}, {"HKEY_CLASSES_ROOT", HKEY_CLASSES_ROOT},
    {"HKU", HKEY_USERS}, {"HKEY_USERS", HKEY_USERS},
    {"HKCC", HKEY_CURRENT_CONFIG}, {"HKEY_CURRENT_CONFIG", HKEY_CURRENT_CONFIG},
  };
  size_t length = strcspn(path, "\\/");
  for (size_t i = 0; i < sizeof(roots) / sizeof(roots[0]); ++i) {
    if (strlen(roots[i].name) == length && !_strnicmp(path, roots[i].name, length)) {
      *rest = path + length + (path[length] ? 1 : 0);
      return roots[i].key;
    }
  }
  luaL_error(L, "registry: unknown root in '%s' (use HKLM, HKCU, HKCR, HKU or HKCC)", path);
  return NULL;
}

/* Push one registry value converted to Lua.
 * @param L lua_State* Lua state receiving the value.
 * @param type DWORD Registry type.
 * @param data const_BYTE* Value bytes.
 * @param size DWORD Byte length.
 * @return void result Strings become UTF-8, REG_MULTI_SZ a list, DWORD and QWORD integers, other types raw bytes.
 */
static void push_registry_value(lua_State *L, DWORD type, const BYTE *data, DWORD size)
{
  const WCHAR *text = (const WCHAR *)data;
  int units = (int)(size / sizeof(WCHAR));
  if (type == REG_SZ || type == REG_EXPAND_SZ || type == REG_LINK) {
    while (units > 0 && text[units - 1] == 0) --units;
    yaca_push_wide(L, text, units);
  } else if (type == REG_MULTI_SZ) {
    lua_newtable(L);
    int start = 0, count = 0;
    for (int i = 0; i <= units; ++i) {
      if (i == units || text[i] == 0) {
        if (i > start) {
          yaca_push_wide(L, text + start, i - start);
          lua_rawseti(L, -2, ++count);
        } else if (i < units) break;
        start = i + 1;
      }
    }
  } else if (type == REG_DWORD && size >= 4) {
    lua_pushinteger(L, (lua_Integer)(data[0] | (data[1] << 8) | (data[2] << 16) | ((DWORD)data[3] << 24)));
  } else if (type == REG_DWORD_BIG_ENDIAN && size >= 4) {
    lua_pushinteger(L, (lua_Integer)(data[3] | (data[2] << 8) | (data[1] << 16) | ((DWORD)data[0] << 24)));
  } else if (type == REG_QWORD && size >= 8) {
    unsigned long long value = 0;
    for (int i = 7; i >= 0; --i) value = (value << 8) | data[i];
    lua_pushinteger(L, (lua_Integer)value);
  } else {
    lua_pushlstring(L, (const char *)data, size);
  }
}

/* Name a registry value type.
 * @param type DWORD Registry type.
 * @return const_char* result Name such as "REG_SZ", or "REG_UNKNOWN" for other numbers.
 */
static const char *registry_type(DWORD type)
{
  static const char *const names[] = { "REG_NONE", "REG_SZ", "REG_EXPAND_SZ", "REG_BINARY", "REG_DWORD",
    "REG_DWORD_BIG_ENDIAN", "REG_LINK", "REG_MULTI_SZ", "REG_RESOURCE_LIST", "REG_FULL_RESOURCE_DESCRIPTOR",
    "REG_RESOURCE_REQUIREMENTS_LIST", "REG_QWORD" };
  return type < sizeof(names) / sizeof(names[0]) ? names[type] : "REG_UNKNOWN";
}

/* Lua: script_reg(path, name, view) reads one value, or lists a key.
 * @param L lua_State* Key path, optional value name ("" is the default value) and view: nil or "64"
 *          for the native view (64-bit keys on 64-bit Windows), "32" for the 32-bit view.
 * @return int result With a name, 2: value and type name. Without, 1: {keys = {...}, values = {name = value},
 *         types = {name = type}}. On failure, 2: nil and a message.
 * @error Raises for an unknown root, view or invalid text.
 */
static int l_registry(lua_State *L)
{
  const char *rest = NULL;
  HKEY root = registry_root(L, luaL_checkstring(L, 1), &rest);
  int has_name = !lua_isnoneornil(L, 2);
  const char *view = luaL_optstring(L, 3, "64");
  luaL_argcheck(L, !strcmp(view, "64") || !strcmp(view, "32"), 3, "view must be \"64\" or \"32\"");
  REGSAM sam = KEY_QUERY_VALUE | (has_name ? 0 : KEY_ENUMERATE_SUB_KEYS);
  if (under_wow64()) sam |= view[0] == '6' ? KEY_WOW64_64KEY : KEY_WOW64_32KEY;
  size_t name_size = 0;
  const char *name_text = has_name ? luaL_checklstring(L, 2, &name_size) : NULL;
  WCHAR *name = has_name ? yaca_wide(name_text, name_size) : NULL;
  WCHAR *subkey = yaca_wide(rest, strlen(rest));
  if (!subkey || (has_name && (!name || strlen(name_text) != name_size))) {
    free(subkey);
    free(name);
    return luaL_error(L, "registry: invalid key or value name text");
  }
  for (WCHAR *c = subkey; *c; ++c) if (*c == L'/') *c = L'\\';
  HKEY key;
  LONG status = RegOpenKeyExW(root, subkey, 0, sam, &key);
  free(subkey);
  if (status != ERROR_SUCCESS) {
    free(name);
    return yaca_push_win_error(L, "RegOpenKeyEx", (DWORD)status);
  }
  if (has_name) {
    DWORD type = 0, size = 0;
    status = RegQueryValueExW(key, name, NULL, &type, NULL, &size);
    BYTE *data = status == ERROR_SUCCESS ? malloc((size_t)size + 4) : NULL;
    if (status == ERROR_SUCCESS && !data) status = ERROR_NOT_ENOUGH_MEMORY;
    if (data) {
      DWORD capacity = size + 2;
      status = RegQueryValueExW(key, name, NULL, &type, data, &capacity);
      size = capacity;
    }
    free(name);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS) {
      free(data);
      return yaca_push_win_error(L, "RegQueryValueEx", (DWORD)status);
    }
    push_registry_value(L, type, data, size);
    free(data);
    lua_pushstring(L, registry_type(type));
    return 2;
  }
  DWORD subkeys = 0, longest_key = 0, values = 0, longest_name = 0, longest_data = 0;
  status = RegQueryInfoKeyW(key, NULL, NULL, NULL, &subkeys, &longest_key, NULL, &values, &longest_name, &longest_data,
                            NULL, NULL);
  WCHAR *entry = status == ERROR_SUCCESS ? malloc(((size_t)(longest_key > longest_name ? longest_key : longest_name) + 2) * sizeof(WCHAR)) : NULL;
  BYTE *data = entry ? malloc((size_t)longest_data + 4) : NULL;
  if (!data) {
    free(entry);
    RegCloseKey(key);
    return yaca_push_win_error(L, "RegQueryInfoKey", status == ERROR_SUCCESS ? ERROR_NOT_ENOUGH_MEMORY : (DWORD)status);
  }
  lua_createtable(L, 0, 3);
  lua_createtable(L, (int)subkeys, 0);
  for (DWORD i = 0, count = 0;; ++i) {
    DWORD length = longest_key + 1;
    status = RegEnumKeyExW(key, i, entry, &length, NULL, NULL, NULL, NULL);
    if (status != ERROR_SUCCESS) break;
    yaca_push_wide(L, entry, (int)length);
    lua_rawseti(L, -2, (lua_Integer)++count);
  }
  lua_setfield(L, -2, "keys");
  lua_createtable(L, 0, (int)values);
  lua_createtable(L, 0, (int)values);
  for (DWORD i = 0;; ++i) {
    DWORD length = longest_name + 1, type = 0, size = longest_data + 2;
    status = RegEnumValueW(key, i, entry, &length, NULL, &type, data, &size);
    if (status != ERROR_SUCCESS) break;
    yaca_push_wide(L, entry, (int)length);
    lua_pushvalue(L, -1);
    push_registry_value(L, type, data, size);
    lua_rawset(L, -5);
    lua_pushstring(L, registry_type(type));
    lua_rawset(L, -3);
  }
  lua_setfield(L, -3, "types");
  lua_setfield(L, -2, "values");
  free(entry);
  free(data);
  RegCloseKey(key);
  return 1;
}

/* Processes and services ---------------------------------------------------------------------------- */

/* Lua: script_processes() lists running processes.
 * @param L lua_State* No arguments.
 * @return int result 1: array of {pid, ppid, name, threads, priority, path, memory, private, start, cpu};
 *         path, memory (working set bytes), private (commit bytes), start (epoch seconds) and cpu (seconds)
 *         appear only when the process can be opened. Or 2: nil and a message.
 */
static int l_processes(lua_State *L)
{
  static int loaded = 0;
  static image_name_fn image_name;
  static module_name_fn module_name;
  static memory_info_fn memory_info;
  if (!loaded) {
    HMODULE kernel = GetModuleHandleW(L"kernel32.dll");
    HMODULE psapi = system_module(L"psapi.dll");
    image_name = (image_name_fn)(void *)GetProcAddress(kernel, "QueryFullProcessImageNameW");
    memory_info = (memory_info_fn)(void *)GetProcAddress(kernel, "K32GetProcessMemoryInfo");
    if (psapi) {
      module_name = (module_name_fn)(void *)GetProcAddress(psapi, "GetModuleFileNameExW");
      if (!memory_info) memory_info = (memory_info_fn)(void *)GetProcAddress(psapi, "GetProcessMemoryInfo");
    }
    loaded = 1;
  }
  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return yaca_push_win_error(L, "CreateToolhelp32Snapshot", GetLastError());
  PROCESSENTRY32W entry;
  entry.dwSize = sizeof(entry);
  lua_newtable(L);
  lua_Integer count = 0;
  for (BOOL more = Process32FirstW(snapshot, &entry); more; more = Process32NextW(snapshot, &entry)) {
    lua_createtable(L, 0, 10);
    lua_pushinteger(L, (lua_Integer)entry.th32ProcessID);
    lua_setfield(L, -2, "pid");
    lua_pushinteger(L, (lua_Integer)entry.th32ParentProcessID);
    lua_setfield(L, -2, "ppid");
    yaca_push_wide(L, entry.szExeFile, -1);
    lua_setfield(L, -2, "name");
    lua_pushinteger(L, (lua_Integer)entry.cntThreads);
    lua_setfield(L, -2, "threads");
    lua_pushinteger(L, (lua_Integer)entry.pcPriClassBase);
    lua_setfield(L, -2, "priority");
    HANDLE process = entry.th32ProcessID ? OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, entry.th32ProcessID) : NULL;
    int limited = process != NULL;
    if (!process && entry.th32ProcessID)
      process = OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, FALSE, entry.th32ProcessID);
    if (process) {
      WCHAR path[MAX_PATH * 2];
      DWORD length = MAX_PATH * 2;
      if (image_name && image_name(process, 0, path, &length)) yaca_push_wide(L, path, (int)length);
      else if (!limited && module_name && (length = module_name(process, NULL, path, MAX_PATH * 2)) > 0)
        yaca_push_wide(L, path, (int)length);
      else lua_pushnil(L);
      lua_setfield(L, -2, "path");
      PROCESS_MEMORY_COUNTERS counters;
      memset(&counters, 0, sizeof(counters));
      counters.cb = sizeof(counters);
      if (memory_info && memory_info(process, &counters, sizeof(counters))) {
        lua_pushinteger(L, (lua_Integer)counters.WorkingSetSize);
        lua_setfield(L, -2, "memory");
        lua_pushinteger(L, (lua_Integer)counters.PagefileUsage);
        lua_setfield(L, -2, "private");
      }
      FILETIME created, exited, kernel_time, user_time;
      if (GetProcessTimes(process, &created, &exited, &kernel_time, &user_time)) {
        if (created.dwLowDateTime || created.dwHighDateTime) {
          push_filetime(L, &created);
          lua_setfield(L, -2, "start");
        }
        ULARGE_INTEGER k, u;
        k.LowPart = kernel_time.dwLowDateTime;
        k.HighPart = kernel_time.dwHighDateTime;
        u.LowPart = user_time.dwLowDateTime;
        u.HighPart = user_time.dwHighDateTime;
        lua_pushnumber(L, (lua_Number)(k.QuadPart + u.QuadPart) / 1e7);
        lua_setfield(L, -2, "cpu");
      }
      CloseHandle(process);
    }
    lua_rawseti(L, -2, ++count);
  }
  CloseHandle(snapshot);
  return 1;
}

/* Name a service state.
 * @param state DWORD SERVICE_STOPPED through SERVICE_PAUSED.
 * @return const_char* result State name such as "running".
 */
static const char *service_state(DWORD state)
{
  static const char *const names[] = { "unknown", "stopped", "start_pending", "stop_pending", "running",
                                       "continue_pending", "pause_pending", "paused" };
  return state < sizeof(names) / sizeof(names[0]) ? names[state] : "unknown";
}

/* Add start type, executable path and account of one service to the table on top of the stack.
 * @param L lua_State* Lua state with the service table on top.
 * @param manager SC_HANDLE Open service control manager.
 * @param name const_WCHAR* Service name.
 * @return void result Leaves the stack unchanged; fields stay absent when the service cannot be queried.
 */
static void service_config(lua_State *L, SC_HANDLE manager, const WCHAR *name)
{
  static const char *const starts[] = { "boot", "system", "auto", "demand", "disabled" };
  SC_HANDLE service = OpenServiceW(manager, name, SERVICE_QUERY_CONFIG);
  if (!service) return;
  DWORD needed = 0;
  QueryServiceConfigW(service, NULL, 0, &needed);
  QUERY_SERVICE_CONFIGW *config = needed ? malloc(needed) : NULL;
  if (config && QueryServiceConfigW(service, config, needed, &needed)) {
    lua_pushstring(L, config->dwStartType < 5 ? starts[config->dwStartType] : "unknown");
    lua_setfield(L, -2, "start");
    if (config->lpBinaryPathName) {
      yaca_push_wide(L, config->lpBinaryPathName, -1);
      lua_setfield(L, -2, "path");
    }
    if (config->lpServiceStartName && config->lpServiceStartName[0]) {
      yaca_push_wide(L, config->lpServiceStartName, -1);
      lua_setfield(L, -2, "account");
    }
  }
  free(config);
  CloseServiceHandle(service);
}

/* Lua: script_services(drivers) lists Win32 services, optionally with drivers.
 * @param L lua_State* Optional flag that also lists kernel and file system drivers.
 * @return int result 1: array of {name, display, state, pid, kind, start, path, account}, or 2: nil and a message.
 */
static int l_services(lua_State *L)
{
  DWORD types = lua_toboolean(L, 1) ? SERVICE_WIN32 | SERVICE_DRIVER : SERVICE_WIN32;
  SC_HANDLE manager = OpenSCManagerW(NULL, NULL, SC_MANAGER_CONNECT | SC_MANAGER_ENUMERATE_SERVICE);
  if (!manager) return yaca_push_win_error(L, "OpenSCManager", GetLastError());
  DWORD size = 0, needed = 0, returned = 0, resume = 0;
  BYTE *buffer = NULL;
  lua_newtable(L);
  lua_Integer count = 0;
  for (;;) {
    BOOL ok = EnumServicesStatusExW(manager, SC_ENUM_PROCESS_INFO, types, SERVICE_STATE_ALL, buffer, size, &needed,
                                    &returned, &resume, NULL);
    DWORD error = ok ? ERROR_SUCCESS : GetLastError();
    if (!ok && error != ERROR_MORE_DATA) {
      free(buffer);
      CloseServiceHandle(manager);
      return yaca_push_win_error(L, "EnumServicesStatusEx", error);
    }
    ENUM_SERVICE_STATUS_PROCESSW *items = (ENUM_SERVICE_STATUS_PROCESSW *)buffer;
    for (DWORD i = 0; buffer && i < returned; ++i) {
      lua_createtable(L, 0, 8);
      yaca_push_wide(L, items[i].lpServiceName, -1);
      lua_setfield(L, -2, "name");
      yaca_push_wide(L, items[i].lpDisplayName, -1);
      lua_setfield(L, -2, "display");
      lua_pushstring(L, service_state(items[i].ServiceStatusProcess.dwCurrentState));
      lua_setfield(L, -2, "state");
      lua_pushinteger(L, (lua_Integer)items[i].ServiceStatusProcess.dwProcessId);
      lua_setfield(L, -2, "pid");
      lua_pushstring(L, items[i].ServiceStatusProcess.dwServiceType & SERVICE_DRIVER ? "driver" : "service");
      lua_setfield(L, -2, "kind");
      service_config(L, manager, items[i].lpServiceName);
      lua_rawseti(L, -2, ++count);
    }
    if (ok) break;
    if (needed > size || !buffer) {
      BYTE *larger = realloc(buffer, (size_t)needed + 4096);
      if (!larger) {
        free(buffer);
        CloseServiceHandle(manager);
        return yaca_push_win_error(L, "EnumServicesStatusEx", ERROR_NOT_ENOUGH_MEMORY);
      }
      buffer = larger;
      size = needed + 4096;
    }
  }
  free(buffer);
  CloseServiceHandle(manager);
  return 1;
}

/* Event logs ---------------------------------------------------------------------------------------- */

/* Return the message files registered for an event source, loading them once per events call.
 * @param cache message_module* Cache of MODULE_CACHE entries owned by the caller.
 * @param used int* Number of cache entries in use, updated when a source is added.
 * @param log const_WCHAR* Log name such as L"System".
 * @param source const_WCHAR* Event source name.
 * @return const_HMODULE* result Up to four modules, NULL entries for missing files, or NULL when the cache is full.
 * @effect Loads message DLLs as data files; the caller frees them.
 */
static const HMODULE *message_modules(message_module *cache, int *used, const WCHAR *log, const WCHAR *source)
{
  static wow64_disable_fn disable;
  static wow64_revert_fn revert;
  static int probed = 0;
  for (int i = 0; i < *used; ++i) if (!lstrcmpiW(cache[i].source, source)) return cache[i].modules;
  if (*used >= MODULE_CACHE) return NULL;
  if (!probed) {
    HMODULE kernel = GetModuleHandleW(L"kernel32.dll");
    disable = (wow64_disable_fn)(void *)GetProcAddress(kernel, "Wow64DisableWow64FsRedirection");
    revert = (wow64_revert_fn)(void *)GetProcAddress(kernel, "Wow64RevertWow64FsRedirection");
    probed = 1;
  }
  message_module *slot = &cache[(*used)++];
  memset(slot, 0, sizeof(*slot));
  lstrcpynW(slot->source, source, 256);
  static const WCHAR prefix[] = L"SYSTEM\\CurrentControlSet\\Services\\EventLog\\";
  WCHAR key_name[600], raw[2048], files[4096];
  if (wcslen(prefix) + wcslen(log) + wcslen(source) + 2 >= 600) return slot->modules;
  wcscpy(key_name, prefix);
  wcscat(key_name, log);
  wcscat(key_name, L"\\");
  wcscat(key_name, source);
  HKEY key;
  if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, key_name, 0, KEY_QUERY_VALUE, &key) != ERROR_SUCCESS) return slot->modules;
  DWORD type = 0, size = sizeof(raw) - sizeof(WCHAR);
  LONG status = RegQueryValueExW(key, L"EventMessageFile", NULL, &type, (BYTE *)raw, &size);
  RegCloseKey(key);
  if (status != ERROR_SUCCESS || (type != REG_SZ && type != REG_EXPAND_SZ)) return slot->modules;
  raw[size / sizeof(WCHAR)] = 0;
  DWORD expanded = ExpandEnvironmentStringsW(raw, files, 4096);
  if (!expanded || expanded > 4096) return slot->modules;
  WCHAR *cursor = files;
  for (int n = 0; n < 4 && cursor && *cursor;) {
    WCHAR *next = wcschr(cursor, L';');
    if (next) *next++ = 0;
    PVOID state = NULL;
    int redirected = under_wow64() && disable && revert && disable(&state);
    slot->modules[n] = LoadLibraryExW(cursor, NULL, LOAD_LIBRARY_AS_DATAFILE);
    if (redirected) revert(state);
    if (slot->modules[n]) ++n;
    cursor = next;
  }
  return slot->modules;
}

/* Check whether a FormatMessage template only uses safe string inserts within EVENT_INSERTS.
 * @param text const_WCHAR* Raw message template retrieved with FORMAT_MESSAGE_IGNORE_INSERTS.
 * @return int result Nonzero when it is safe to format with the string argument array.
 */
static int safe_event_template(const WCHAR *text)
{
  for (const WCHAR *p = text; *p; ++p) {
    if (*p != L'%') continue;
    ++p;
    if (!*p) break;
    if (*p >= L'1' && *p <= L'9') {
      int index = *p - L'0';
      if (p[1] >= L'0' && p[1] <= L'9') {
        index = index * 10 + (p[1] - L'0');
        ++p;
      }
      if (index > EVENT_INSERTS || p[1] == L'!') return 0;
    }
  }
  return 1;
}

/* Format the message text of one event record from its source's message files.
 * @param L lua_State* Lua state receiving the text or nil.
 * @param modules const_HMODULE* Up to four message modules, or NULL.
 * @param id DWORD Full event identifier including severity bits.
 * @param inserts const_WCHAR** EVENT_INSERTS insertion strings, unused ones pointing at an empty string.
 * @return void result Pushes the message without trailing line breaks, or nil when no file defines it.
 */
static void push_event_message(lua_State *L, const HMODULE *modules, DWORD id, const WCHAR **inserts)
{
  for (int i = 0; modules && i < 4; ++i) {
    if (!modules[i]) continue;
    WCHAR *raw = NULL;
    DWORD raw_len = FormatMessageW(FORMAT_MESSAGE_FROM_HMODULE | FORMAT_MESSAGE_ALLOCATE_BUFFER |
                                   FORMAT_MESSAGE_IGNORE_INSERTS, modules[i], id, 0, (LPWSTR)&raw, 0, NULL);
    if (!raw_len || !raw) continue;
    WCHAR *text = NULL;
    DWORD length = 0;
    if (safe_event_template(raw)) {
      length = FormatMessageW(FORMAT_MESSAGE_FROM_HMODULE | FORMAT_MESSAGE_ALLOCATE_BUFFER |
                              FORMAT_MESSAGE_ARGUMENT_ARRAY, modules[i], id, 0, (LPWSTR)&text, 0,
                              (va_list *)(void *)inserts);
    }
    if (length && text) {
      LocalFree(raw);
    } else {
      text = raw;
      length = raw_len;
    }
    while (length > 0 && (text[length - 1] == L'\r' || text[length - 1] == L'\n' || text[length - 1] == L' ')) --length;
    yaca_push_wide(L, text, (int)length);
    LocalFree(text);
    return;
  }
  lua_pushnil(L);
}

/* Match an exact comma-separated event type name without substring collisions.
 * @param list const_char* Comma-separated filter string.
 * @param kind const_char* Canonical event type name.
 * @return int result Nonzero when kind appears as a complete token in list.
 */
static int event_type_listed(const char *list, const char *kind)
{
  size_t klen = strlen(kind);
  const char *p = list;
  while (*p) {
    while (*p == ',' || *p == ' ' || *p == '\t') ++p;
    const char *start = p;
    while (*p && *p != ',' && *p != ' ' && *p != '\t') ++p;
    if ((size_t)(p - start) == klen && !strncmp(start, kind, klen)) return 1;
  }
  return 0;
}

/* Name an event type.
 * @param type WORD EVENTLOG_* type value.
 * @return const_char* result "error", "warning", "information", "audit_success", "audit_failure" or "success".
 */
static const char *event_type(WORD type)
{
  switch (type) {
  case EVENTLOG_ERROR_TYPE: return "error";
  case EVENTLOG_WARNING_TYPE: return "warning";
  case EVENTLOG_INFORMATION_TYPE: return "information";
  case EVENTLOG_AUDIT_SUCCESS: return "audit_success";
  case EVENTLOG_AUDIT_FAILURE: return "audit_failure";
  default: return "success";
  }
}

/* Lua: script_events(log, max, scan, since, types, source, id) reads a classic event log, newest first.
 * @param L lua_State* Log name (Application, System, Security or another classic log), maximum records
 *          returned, maximum records examined, earliest epoch second (0 for none), comma-separated type
 *          names or nil, source name or nil (case-insensitive) and event id or nil.
 * @return int result 1: array of {record, time, type, source, id, category, computer, message, strings},
 *         or 2: nil and a message.
 * @effect Loads the sources' message files as data while formatting.
 * @error Raises for invalid text.
 */
static int l_events(lua_State *L)
{
  size_t log_size = 0, source_size = 0;
  const char *log_text = luaL_checklstring(L, 1, &log_size);
  lua_Integer max = luaL_optinteger(L, 2, 50), scan = luaL_optinteger(L, 3, 20000);
  lua_Integer since = luaL_optinteger(L, 4, 0);
  const char *types = luaL_optstring(L, 5, NULL);
  const char *source_text = luaL_optlstring(L, 6, NULL, &source_size);
  lua_Integer id = luaL_optinteger(L, 7, -1);
  WCHAR *log = yaca_wide(log_text, log_size);
  WCHAR *source = source_text ? yaca_wide(source_text, source_size) : NULL;
  if (!log || (source_text && !source) || strlen(log_text) != log_size) {
    free(log);
    free(source);
    return luaL_error(L, "events: invalid log or source name text");
  }
  HANDLE handle = OpenEventLogW(NULL, log);
  if (!handle) {
    DWORD error = GetLastError();
    free(log);
    free(source);
    return yaca_push_win_error(L, "OpenEventLog", error);
  }
  DWORD capacity = 65536, read = 0, needed = 0;
  BYTE *buffer = malloc(capacity);
  message_module *cache = calloc(MODULE_CACHE, sizeof(*cache));
  const WCHAR *inserts[EVENT_INSERTS];
  int used = 0;
  lua_newtable(L);
  lua_Integer count = 0, examined = 0;
  DWORD error = ERROR_SUCCESS;
  int finished = !buffer || !cache;
  if (finished) error = ERROR_NOT_ENOUGH_MEMORY;
  while (!finished) {
    if (!ReadEventLogW(handle, EVENTLOG_SEQUENTIAL_READ | EVENTLOG_BACKWARDS_READ, 0, buffer, capacity, &read, &needed)) {
      error = GetLastError();
      if (error == ERROR_INSUFFICIENT_BUFFER && needed > capacity) {
        BYTE *larger = realloc(buffer, needed);
        if (larger) {
          buffer = larger;
          capacity = needed;
          error = ERROR_SUCCESS;
          continue;
        }
        error = ERROR_NOT_ENOUGH_MEMORY;
      }
      if (error == ERROR_HANDLE_EOF) error = ERROR_SUCCESS;
      break;
    }
    for (DWORD offset = 0; offset + sizeof(EVENTLOGRECORD) <= read && !finished;) {
      EVENTLOGRECORD *record = (EVENTLOGRECORD *)(buffer + offset);
      if (record->Length < sizeof(EVENTLOGRECORD) || offset + record->Length > read) { finished = 1; break; }
      offset += record->Length;
      if (++examined > scan || (since > 0 && (lua_Integer)record->TimeGenerated < since)) { finished = 1; break; }
      const WCHAR *name = (const WCHAR *)(record + 1);
      const char *kind = event_type(record->EventType);
      if (types && !event_type_listed(types, kind)) continue;
      if (id >= 0 && (lua_Integer)(record->EventID & 0xffff) != id) continue;
      if (source && lstrcmpiW(name, source)) continue;
      const WCHAR *computer = name + wcslen(name) + 1;
      lua_createtable(L, 0, 9);
      lua_pushinteger(L, (lua_Integer)record->RecordNumber);
      lua_setfield(L, -2, "record");
      lua_pushinteger(L, (lua_Integer)record->TimeGenerated);
      lua_setfield(L, -2, "time");
      lua_pushstring(L, kind);
      lua_setfield(L, -2, "type");
      yaca_push_wide(L, name, -1);
      lua_setfield(L, -2, "source");
      lua_pushinteger(L, (lua_Integer)(record->EventID & 0xffff));
      lua_setfield(L, -2, "id");
      lua_pushinteger(L, (lua_Integer)record->EventCategory);
      lua_setfield(L, -2, "category");
      yaca_push_wide(L, computer, -1);
      lua_setfield(L, -2, "computer");
      lua_createtable(L, record->NumStrings, 0);
      const WCHAR *text = (const WCHAR *)((const BYTE *)record + record->StringOffset);
      const WCHAR *end = (const WCHAR *)((const BYTE *)record + record->Length);
      for (int i = 0; i < EVENT_INSERTS; ++i) inserts[i] = L"";
      for (int i = 0; i < record->NumStrings && text < end; ++i) {
        if (i < EVENT_INSERTS) inserts[i] = text;
        yaca_push_wide(L, text, -1);
        lua_rawseti(L, -2, i + 1);
        text += wcslen(text) + 1;
      }
      lua_setfield(L, -2, "strings");
      push_event_message(L, message_modules(cache, &used, log, name), record->EventID, inserts);
      lua_setfield(L, -2, "message");
      lua_rawseti(L, -2, ++count);
      if (count >= max) finished = 1;
    }
  }
  CloseEventLog(handle);
  for (int i = 0; cache && i < used; ++i)
    for (int j = 0; j < 4; ++j) if (cache[i].modules[j]) FreeLibrary(cache[i].modules[j]);
  free(cache);
  free(buffer);
  free(log);
  free(source);
  if (error != ERROR_SUCCESS && count == 0) {
    lua_pop(L, 1);
    return yaca_push_win_error(L, "ReadEventLog", error);
  }
  return 1;
}

/* System ---------------------------------------------------------------------------------------------- */

/* Optional query of the system boot and current UTC times.
 * @param kind ULONG SystemTimeOfDayInformation (3).
 * @param data PVOID Aligned output buffer starting with two 64-bit timestamps.
 * @param size ULONG Buffer capacity in bytes.
 * @param used PULONG Receives the returned byte count.
 * @return LONG result NTSTATUS, zero for a successful query.
 */
typedef LONG (WINAPI *time_info_fn)(ULONG kind, PVOID data, ULONG size, PULONG used);

/* Read the time-of-day prefix common to Windows 2000 and XP, falling back to the
 * 32-bit counter with an explicit indication that complete uptime is unknown.
 * @param complete int* Receives one for boot-based time and zero for the tick remainder.
 * @return ULONGLONG result Seconds since boot or the low 32 tick bits converted to seconds.
 */
ULONGLONG yaca_legacy_uptime(int *complete)
{
  HMODULE module = GetModuleHandleW(L"ntdll.dll");
  time_info_fn query = module ? (time_info_fn)(void *)GetProcAddress(module, "NtQuerySystemInformation") : NULL;
  ULONGLONG times[6] = {0};
  ULONG used = 0;
  *complete = 0;
  if (query && (query(3, times, sizeof(times), &used) == 0 || query(3, times, 32, &used) == 0) &&
      used >= 16 && times[0] && times[1] >= times[0]) {
    *complete = 1;
    return (times[1] - times[0]) / 10000000ULL;
  }
  return GetTickCount() / 1000;
}

/* Lua: script_win_info() reports uptime, memory and the Windows, system and temporary folders.
 * @param L lua_State* No arguments.
 * @return int result 1: uptime in seconds, uptime_complete, memory statistics and three system paths.
 */
static int l_win_info(lua_State *L)
{
  tick64_fn tick64 = (tick64_fn)(void *)GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "GetTickCount64");
  lua_createtable(L, 0, 5);
  int complete = 1;
  lua_pushinteger(L, (lua_Integer)(tick64 ? tick64() / 1000 : yaca_legacy_uptime(&complete)));
  lua_setfield(L, -2, "uptime");
  lua_pushboolean(L, complete);
  lua_setfield(L, -2, "uptime_complete");
  MEMORYSTATUSEX memory;
  memset(&memory, 0, sizeof(memory));
  memory.dwLength = sizeof(memory);
  if (GlobalMemoryStatusEx(&memory)) {
    lua_createtable(L, 0, 5);
    lua_pushinteger(L, (lua_Integer)memory.ullTotalPhys);
    lua_setfield(L, -2, "total");
    lua_pushinteger(L, (lua_Integer)memory.ullAvailPhys);
    lua_setfield(L, -2, "available");
    lua_pushinteger(L, (lua_Integer)memory.dwMemoryLoad);
    lua_setfield(L, -2, "load");
    lua_pushinteger(L, (lua_Integer)memory.ullTotalPageFile);
    lua_setfield(L, -2, "commit_total");
    lua_pushinteger(L, (lua_Integer)memory.ullAvailPageFile);
    lua_setfield(L, -2, "commit_available");
    lua_setfield(L, -2, "memory");
  }
  WCHAR path[MAX_PATH + 1];
  UINT length = GetWindowsDirectoryW(path, MAX_PATH);
  if (length && length < MAX_PATH) { yaca_push_wide(L, path, (int)length); lua_setfield(L, -2, "windows"); }
  length = GetSystemDirectoryW(path, MAX_PATH);
  if (length && length < MAX_PATH) { yaca_push_wide(L, path, (int)length); lua_setfield(L, -2, "system"); }
  length = GetTempPathW(MAX_PATH, path);
  if (length && length < MAX_PATH) { yaca_push_wide(L, path, (int)length); lua_setfield(L, -2, "temp"); }
  return 1;
}

/* Lua: script_drives() describes each logical drive without waiting for missing media.
 * @param L lua_State* No arguments.
 * @return int result 1: array of {root, kind, label, fs, serial, total, free}; volume fields appear only
 *         for drives that answered. Floppy drives A: and B: are never probed.
 */
static int l_drives(lua_State *L)
{
  WCHAR roots[512];
  DWORD length = GetLogicalDriveStringsW(511, roots);
  lua_newtable(L);
  if (length == 0 || length > 511) return 1;
  lua_Integer count = 0;
  UINT mode = SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX);
  for (const WCHAR *root = roots; *root; root += wcslen(root) + 1) {
    UINT type = GetDriveTypeW(root);
    const char *kind = type == DRIVE_FIXED ? "fixed" : type == DRIVE_REMOVABLE ? "removable" : type == DRIVE_REMOTE
        ? "remote" : type == DRIVE_CDROM ? "cdrom" : type == DRIVE_RAMDISK ? "ramdisk" : "unknown";
    WCHAR letter = (WCHAR)(root[0] & ~0x20);
    lua_createtable(L, 0, 7);
    yaca_push_wide(L, root, -1);
    lua_setfield(L, -2, "root");
    lua_pushstring(L, kind);
    lua_setfield(L, -2, "kind");
    if (!(type == DRIVE_REMOVABLE && (letter == L'A' || letter == L'B')) && type != DRIVE_NO_ROOT_DIR) {
      WCHAR label[MAX_PATH + 1], fs[MAX_PATH + 1];
      DWORD serial = 0;
      if (GetVolumeInformationW(root, label, MAX_PATH + 1, &serial, NULL, NULL, fs, MAX_PATH + 1)) {
        yaca_push_wide(L, label, -1);
        lua_setfield(L, -2, "label");
        yaca_push_wide(L, fs, -1);
        lua_setfield(L, -2, "fs");
        char text[16];
        snprintf(text, sizeof(text), "%04X-%04X", (unsigned)(serial >> 16), (unsigned)(serial & 0xffff));
        lua_pushstring(L, text);
        lua_setfield(L, -2, "serial");
        ULARGE_INTEGER available, total, free_total;
        if (GetDiskFreeSpaceExW(root, &available, &total, &free_total)) {
          lua_pushinteger(L, (lua_Integer)total.QuadPart);
          lua_setfield(L, -2, "total");
          lua_pushinteger(L, (lua_Integer)available.QuadPart);
          lua_setfield(L, -2, "free");
        }
      }
    }
    lua_rawseti(L, -2, ++count);
  }
  SetErrorMode(mode);
  return 1;
}

/* Network ---------------------------------------------------------------------------------------------- */

/* Start Winsock once for the process.
 * @param none No arguments.
 * @return int result Nonzero when Winsock is available.
 * @effect Calls WSAStartup on first use; the reference is kept until the process exits.
 */
static int winsock_ready(void)
{
  static int state = 0;
  if (state == 0) {
    WSADATA data;
    state = WSAStartup(MAKEWORD(2, 2), &data) == 0 ? 1 : -1;
  }
  return state == 1;
}

/* Resolve a host into at most sixteen socket addresses, IPv6 included when the system supports it.
 * @param host const_char* Host name or address literal.
 * @param port int TCP port stored in each address.
 * @param out struct_sockaddr_storage[16] Receives the addresses.
 * @param lengths int[16] Receives each address length.
 * @return int result Number of addresses, or a negative Winsock error code.
 */
static int resolve_host(const char *host, int port, struct sockaddr_storage *out, int *lengths)
{
  HMODULE winsock = GetModuleHandleW(L"ws2_32.dll");
  LPFN_GETADDRINFO lookup = (LPFN_GETADDRINFO)(void *)GetProcAddress(winsock, "getaddrinfo");
  LPFN_FREEADDRINFO release = (LPFN_FREEADDRINFO)(void *)GetProcAddress(winsock, "freeaddrinfo");
  int count = 0;
  if (lookup && release) {
    struct addrinfo hints, *list = NULL;
    char service[16];
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;
    snprintf(service, sizeof(service), "%d", port);
    int status = lookup(host, service, &hints, &list);
    if (status != 0) return -status;
    for (struct addrinfo *item = list; item && count < 16; item = item->ai_next) {
      if (item->ai_addrlen > (int)sizeof(out[0])) continue;
      memset(&out[count], 0, sizeof(out[0]));
      memcpy(&out[count], item->ai_addr, (size_t)item->ai_addrlen);
      lengths[count++] = (int)item->ai_addrlen;
    }
    release(list);
    return count;
  }
  struct hostent *entry = gethostbyname(host);
  if (!entry) return -WSAGetLastError();
  for (int i = 0; entry->h_addrtype == AF_INET && entry->h_addr_list[i] && count < 16; ++i) {
    struct sockaddr_in *address = (struct sockaddr_in *)&out[count];
    memset(&out[count], 0, sizeof(out[0]));
    address->sin_family = AF_INET;
    address->sin_port = htons((u_short)port);
    memcpy(&address->sin_addr, entry->h_addr_list[i], 4);
    lengths[count++] = (int)sizeof(*address);
  }
  return count;
}

/* Push the numeric text of a socket address without its port.
 * @param L lua_State* Lua state receiving the text.
 * @param address const_struct_sockaddr_storage* IPv4 or IPv6 address.
 * @param length int Address length.
 * @return void result Pushes one string.
 */
static void push_address(lua_State *L, const struct sockaddr_storage *address, int length)
{
  struct sockaddr_storage copy = *address;
  char text[128];
  DWORD size = sizeof(text);
  if (copy.ss_family == AF_INET) ((struct sockaddr_in *)&copy)->sin_port = 0;
  else if (copy.ss_family == AF_INET6) ((struct sockaddr_in6 *)&copy)->sin6_port = 0;
  if (WSAAddressToStringA((struct sockaddr *)&copy, (DWORD)length, NULL, text, &size) == 0) lua_pushstring(L, text);
  else lua_pushliteral(L, "?");
}

/* Describe a Winsock error code briefly.
 * @param code int Winsock error.
 * @return const_char* result Short English text.
 */
static const char *socket_problem(int code)
{
  switch (code) {
  case WSAECONNREFUSED: return "connection refused";
  case WSAETIMEDOUT: return "timed out";
  case WSAENETUNREACH: return "network unreachable";
  case WSAEHOSTUNREACH: return "host unreachable";
  case WSAHOST_NOT_FOUND: return "host not found";
  case WSATRY_AGAIN: return "temporary DNS failure";
  case WSANO_DATA: return "no address for host";
  case WSAEADDRNOTAVAIL: return "address not available";
  case WSAEACCES: return "access denied";
  default: return "socket error";
  }
}

/* Lua: script_resolve(host) looks up the addresses of a host name.
 * @param L lua_State* Host name or address literal.
 * @return int result 1: array of numeric address strings, or 2: nil and a message.
 * @effect Queries the system resolver.
 */
static int l_resolve(lua_State *L)
{
  const char *host = luaL_checkstring(L, 1);
  if (!winsock_ready()) return luaL_error(L, "net: Winsock is unavailable");
  struct sockaddr_storage addresses[16];
  int lengths[16];
  int count = resolve_host(host, 0, addresses, lengths);
  if (count < 0) {
    lua_pushnil(L);
    lua_pushfstring(L, "%s: %s (error %d)", host, socket_problem(-count), -count);
    return 2;
  }
  lua_createtable(L, count, 0);
  int stored = 0;
  for (int i = 0; i < count; ++i) {
    push_address(L, &addresses[i], lengths[i]);
    int duplicate = 0;
    for (int j = 1; j <= stored && !duplicate; ++j) {
      lua_rawgeti(L, -2, j);
      duplicate = lua_rawequal(L, -1, -2);
      lua_pop(L, 1);
    }
    if (duplicate) lua_pop(L, 1);
    else lua_rawseti(L, -2, ++stored);
  }
  return 1;
}

/* Lua: script_tcp(host, port, timeout) checks whether a TCP connection can be opened, then closes it.
 * @param L lua_State* Host, port 1..65535 and timeout in milliseconds per address (default 3000, at most 30000).
 * @return int result 2: elapsed milliseconds and the address that answered; 2: nil and a message when the
 *         host cannot be resolved; or 3: nil, a message and the last address tried.
 * @effect Opens and immediately closes outgoing connections; no data is sent.
 * @error Raises for an invalid port or timeout.
 */
static int l_tcp(lua_State *L)
{
  const char *host = luaL_checkstring(L, 1);
  lua_Integer port = luaL_checkinteger(L, 2);
  lua_Integer timeout = luaL_optinteger(L, 3, 3000);
  luaL_argcheck(L, port >= 1 && port <= 65535, 2, "port must be 1..65535");
  luaL_argcheck(L, timeout >= 1 && timeout <= 30000, 3, "timeout must be 1..30000 ms");
  if (!winsock_ready()) return luaL_error(L, "net: Winsock is unavailable");
  struct sockaddr_storage addresses[16];
  int lengths[16];
  int count = resolve_host(host, (int)port, addresses, lengths);
  if (count <= 0) {
    int code = count < 0 ? -count : WSAHOST_NOT_FOUND;
    lua_pushnil(L);
    lua_pushfstring(L, "%s: %s (error %d)", host, socket_problem(code), code);
    return 2;
  }
  int problem = 0;
  DWORD total_begin = GetTickCount();
  for (int i = 0; i < count; ++i) {
    DWORD elapsed = GetTickCount() - total_begin;
    lua_Integer remaining = timeout - (lua_Integer)elapsed;
    if (remaining <= 0) { problem = WSAETIMEDOUT; break; }
    SOCKET s = socket(addresses[i].ss_family, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) { problem = WSAGetLastError(); continue; }
    u_long nonblocking = 1;
    ioctlsocket(s, FIONBIO, &nonblocking);
    DWORD begin = GetTickCount();
    int connected = connect(s, (struct sockaddr *)&addresses[i], lengths[i]) == 0;
    if (!connected && WSAGetLastError() != WSAEWOULDBLOCK) problem = WSAGetLastError();
    else if (!connected) {
      fd_set writable, failed;
      FD_ZERO(&writable);
      FD_ZERO(&failed);
      FD_SET(s, &writable);
      FD_SET(s, &failed);
      struct timeval wait;
      wait.tv_sec = (long)(remaining / 1000);
      wait.tv_usec = (long)(remaining % 1000) * 1000;
      int ready = select(0, NULL, &writable, &failed, &wait);
      if (ready == 0) problem = WSAETIMEDOUT;
      else if (ready < 0) problem = WSAGetLastError();
      else if (FD_ISSET(s, &failed)) {
        int code = 0, size = sizeof(code);
        getsockopt(s, SOL_SOCKET, SO_ERROR, (char *)&code, &size);
        problem = code ? code : WSAECONNREFUSED;
      } else connected = 1;
    }
    closesocket(s);
    if (connected) {
      lua_pushinteger(L, (lua_Integer)(GetTickCount() - begin));
      push_address(L, &addresses[i], lengths[i]);
      return 2;
    }
  }
  lua_pushnil(L);
  lua_pushfstring(L, "%s port %d: %s (error %d)", host, (int)port, socket_problem(problem), problem);
  push_address(L, &addresses[count - 1], lengths[count - 1]);
  return 3;
}

/* Archives --------------------------------------------------------------------------------------------- */

/* libarchive read callback: lend the next block of the file.
 * @param a struct_archive* Reader.
 * @param data void* Owning script_archive.
 * @param buffer const_void** Receives the block address.
 * @return la_ssize_t result Bytes available, 0 at end of file, -1 on a read error.
 */
static la_ssize_t archive_fill(struct archive *a, void *data, const void **buffer)
{
  script_archive *s = data;
  DWORD got = 0;
  if (!ReadFile(s->file, s->block, ARCHIVE_BLOCK, &got, NULL)) {
    archive_set_error(a, EIO, "read error %lu", (unsigned long)GetLastError());
    return -1;
  }
  *buffer = s->block;
  return (la_ssize_t)got;
}

/* libarchive seek callback over the open file.
 * @param a struct_archive* Reader.
 * @param data void* Owning script_archive.
 * @param offset la_int64_t Distance to move.
 * @param whence int SEEK_SET, SEEK_CUR or SEEK_END.
 * @return la_int64_t result New position, or ARCHIVE_FATAL on failure.
 */
static la_int64_t archive_move(struct archive *a, void *data, la_int64_t offset, int whence)
{
  script_archive *s = data;
  LONG high = (LONG)(offset >> 32);
  DWORD method = whence == SEEK_SET ? FILE_BEGIN : whence == SEEK_CUR ? FILE_CURRENT : FILE_END;
  DWORD low = SetFilePointer(s->file, (LONG)(offset & 0xffffffff), &high, method);
  if (low == INVALID_SET_FILE_POINTER && GetLastError() != NO_ERROR) {
    archive_set_error(a, EIO, "seek error");
    return ARCHIVE_FATAL;
  }
  return ((la_int64_t)high << 32) | (la_int64_t)low;
}

/* Lua: closing method and finalizer of an archive reader; safe to call more than once.
 * @param L lua_State* Reader userdata at index one.
 * @return int result 0 values.
 * @effect Frees the reader and closes the file.
 */
static int archive_release(lua_State *L)
{
  script_archive *s = luaL_checkudata(L, 1, ARCHIVE_TYPE);
  if (s->archive) archive_read_free(s->archive);
  if (s->file != INVALID_HANDLE_VALUE) CloseHandle(s->file);
  s->archive = NULL;
  s->entry = NULL;
  s->file = INVALID_HANDLE_VALUE;
  return 0;
}

/* Lua: script_archive_open(path) opens a ZIP, RAR, RAR5, TAR (plain or gzip), CAB or ISO 9660
 * archive, or a single gzip-compressed file, for streaming reads. The format is recognized when the
 * first member header is read.
 * @param L lua_State* Absolute UTF-8 path.
 * @return int result 1: closable reader, or 2: nil and a message.
 * @ownership The reader owns the file handle until closed or collected.
 * @error Raises for an invalid path or memory exhaustion.
 */
static int l_archive_open(lua_State *L)
{
  WCHAR *path = yaca_check_wide(L, 1);
  script_archive *s = lua_newuserdatauv(L, sizeof(*s), 0);
  s->archive = NULL;
  s->entry = NULL;
  s->file = INVALID_HANDLE_VALUE;
  /* @metatable yaca.script.archive Close the reader and file at scope exit or collection. */
  luaL_setmetatable(L, ARCHIVE_TYPE);
  s->file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING,
                        FILE_FLAG_SEQUENTIAL_SCAN, NULL);
  DWORD error = GetLastError();
  free(path);
  if (s->file == INVALID_HANDLE_VALUE) return yaca_push_win_error(L, lua_tostring(L, 1), error);
  struct archive *a = s->archive = archive_read_new();
  if (!a) return luaL_error(L, "archive: out of memory");
  archive_read_support_format_zip(a);
  archive_read_support_format_rar(a);
  archive_read_support_format_rar5(a);
  archive_read_support_format_tar(a);
  archive_read_support_format_cab(a);
  archive_read_support_format_iso9660(a);
  archive_read_support_format_raw(a);
  archive_read_support_filter_gzip(a);
  archive_read_set_seek_callback(a, archive_move);
  if (archive_read_open2(a, s, NULL, archive_fill, NULL, NULL) != ARCHIVE_OK) {
    const char *msg = archive_error_string(a);
    lua_pushnil(L);
    lua_pushfstring(L, "archive: %s", msg ? msg : "unrecognized format");
    archive_read_free(a);
    s->archive = NULL;
    if (s->file != INVALID_HANDLE_VALUE) {
      CloseHandle(s->file);
      s->file = INVALID_HANDLE_VALUE;
    }
    return 2;
  }
  return 1;
}

/* Lua: script_archive_next(reader) advances to the next member header.
 * @param L lua_State* Reader at index one.
 * @return int result nil at the end; otherwise 6: name, kind ("file", "dir", "link" or "other"), size or nil
 *         when unknown, mtime or nil, format name and link target or nil. On failure 2: nil and a message.
 * @error Raises for a closed reader.
 */
static int l_archive_next(lua_State *L)
{
  script_archive *s = luaL_checkudata(L, 1, ARCHIVE_TYPE);
  luaL_argcheck(L, s->archive != NULL, 1, "closed archive");
  struct archive *a = s->archive;
  struct archive_entry *entry = NULL;
  s->entry = NULL;
  int status = archive_read_next_header(a, &entry);
  if (status == ARCHIVE_EOF) {
    lua_pushnil(L);
    return 1;
  }
  if (status < ARCHIVE_WARN || !entry) {
    lua_pushnil(L);
    lua_pushfstring(L, "archive: %s", archive_error_string(a) ? archive_error_string(a) : "damaged archive");
    return 2;
  }
  if (archive_format(a) == ARCHIVE_FORMAT_RAW && archive_filter_count(a) <= 1) {
    lua_pushnil(L);
    lua_pushliteral(L, "archive: unrecognized format");
    return 2;
  }
  s->entry = entry;
  const wchar_t *wide = archive_entry_pathname_w(entry);
  if (wide) yaca_push_wide(L, wide, -1);
  else lua_pushstring(L, archive_entry_pathname(entry) ? archive_entry_pathname(entry) : "");
  int type = archive_entry_filetype(entry);
  const wchar_t *target = archive_entry_symlink_w(entry);
  if (!target) target = archive_entry_hardlink_w(entry);
  lua_pushstring(L, target ? "link" : type == AE_IFREG ? "file" : type == AE_IFDIR ? "dir" : "other");
  if (archive_entry_size_is_set(entry)) lua_pushinteger(L, (lua_Integer)archive_entry_size(entry));
  else lua_pushnil(L);
  if (archive_entry_mtime_is_set(entry)) lua_pushinteger(L, (lua_Integer)archive_entry_mtime(entry));
  else lua_pushnil(L);
  lua_pushstring(L, archive_format_name(a) ? archive_format_name(a) : "");
  if (target) yaca_push_wide(L, target, -1);
  else lua_pushnil(L);
  return 6;
}

/* Lua: script_archive_data(reader, limit) reads the contents of the current member.
 * @param L lua_State* Reader and the largest accepted size in bytes (default 32 MiB, at most 256 MiB).
 * @return int result 1: the bytes, or 2: nil and a message for an encrypted, oversized or damaged member.
 * @error Raises for a closed reader, a reader without a current member or an invalid limit.
 */
static int l_archive_data(lua_State *L)
{
  script_archive *s = luaL_checkudata(L, 1, ARCHIVE_TYPE);
  luaL_argcheck(L, s->archive != NULL && s->entry != NULL, 1, "no current archive member");
  lua_Integer limit = luaL_optinteger(L, 2, 33554432);
  luaL_argcheck(L, limit >= 0 && limit <= 268435456, 2, "limit must be 0..268435456");
  struct archive *a = s->archive;
  struct archive_entry *entry = s->entry;
  s->entry = NULL;
  if (archive_entry_is_encrypted(entry)) {
    lua_pushnil(L);
    lua_pushliteral(L, "archive: member is encrypted");
    return 2;
  }
  if (archive_entry_size_is_set(entry) && archive_entry_size(entry) > limit) {
    lua_pushnil(L);
    lua_pushfstring(L, "archive: member is larger than the limit of %I bytes", limit);
    return 2;
  }
  luaL_Buffer buffer;
  luaL_buffinit(L, &buffer);
  size_t total = 0;
  for (;;) {
    char *slot = luaL_prepbuffsize(&buffer, 65536);
    la_ssize_t n = archive_read_data(a, slot, 65536);
    if (n == 0) break;
    if (n < 0) {
      lua_pushnil(L);
      lua_pushfstring(L, "archive: %s", archive_error_string(a) ? archive_error_string(a) : "read error");
      return 2;
    }
    total += (size_t)n;
    if (total > (size_t)limit) {
      lua_pushnil(L);
      lua_pushfstring(L, "archive: member is larger than the limit of %I bytes", limit);
      return 2;
    }
    luaL_addsize(&buffer, (size_t)n);
  }
  luaL_pushresult(&buffer);
  return 1;
}

static const luaL_Reg sys_functions[] = {
  {"script_reg", l_registry},
  {"script_processes", l_processes},
  {"script_services", l_services},
  {"script_events", l_events},
  {"script_win_info", l_win_info},
  {"script_drives", l_drives},
  {"script_resolve", l_resolve},
  {"script_tcp", l_tcp},
  {"script_archive_open", l_archive_open},
  {"script_archive_next", l_archive_next},
  {"script_archive_data", l_archive_data},
  {NULL, NULL}
};

/* Registers the read-only Windows inspection, network and archive functions into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds the fields in place.
 * @effect Registers the archive reader metatable.
 */
void yaca_open_scriptlib_sys(lua_State *L)
{
  /* @metatable yaca.script.archive Owner of one streaming archive reader.
   * @field __close function Closes the reader and file at scope exit.
   * @field __gc function Closes a reader that was not closed explicitly.
   */
  luaL_newmetatable(L, ARCHIVE_TYPE);
  lua_pushcfunction(L, archive_release);
  lua_setfield(L, -2, "__close");
  lua_pushcfunction(L, archive_release);
  lua_setfield(L, -2, "__gc");
  lua_pop(L, 1);
  luaL_setfuncs(L, sys_functions, 0);
}
