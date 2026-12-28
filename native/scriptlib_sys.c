/*
Author: WaterRun
Date: 2026-12-28
File: scriptlib_sys.c
Description: Read-only system inspection for the lua tool: registry values, processes, open windows, services, classic event logs, memory and drives, plus DNS lookup, a TCP reachability check and a streaming archive reader over the bundled libarchive. Only Windows 2000 era APIs are imported; newer ones are looked up at run time.
*/

#include "yaca.h"
#include <tlhelp32.h>
#include <psapi.h>
#include <winioctl.h>
#include <setupapi.h>
#include <poclass.h>
#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#define LIBARCHIVE_STATIC
#include <archive.h>
#include <archive_entry.h>

#define ARCHIVE_TYPE "yaca.script.archive"
#define ARCHIVE_BLOCK 65536
#define EVENT_INSERTS 200
#define MODULE_CACHE 16
#define PUBLISHER_CACHE 64
#define EVENT_IDS 64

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

/* Signature of SetupDiGetClassDevsW from setupapi.dll, which is loaded only when it is needed.
 * @param kind const_GUID* Device interface class.
 * @param enumerator PCWSTR NULL for every enumerator.
 * @param parent HWND NULL, since nothing is shown.
 * @param flags DWORD Which devices to list.
 * @return HDEVINFO result Device list, or INVALID_HANDLE_VALUE.
 */
typedef HDEVINFO (WINAPI *device_list_fn)(const GUID *kind, PCWSTR enumerator, HWND parent, DWORD flags);

/* Signature of SetupDiEnumDeviceInterfaces.
 * @param list HDEVINFO Device list.
 * @param device PSP_DEVINFO_DATA NULL for every device.
 * @param kind const_GUID* Device interface class.
 * @param index DWORD Zero-based position.
 * @param item PSP_DEVICE_INTERFACE_DATA Receives the interface.
 * @return BOOL result Zero after the last interface.
 */
typedef BOOL (WINAPI *device_next_fn)(HDEVINFO list, PSP_DEVINFO_DATA device, const GUID *kind, DWORD index,
                                      PSP_DEVICE_INTERFACE_DATA item);

/* Signature of SetupDiGetDeviceInterfaceDetailW.
 * @param list HDEVINFO Device list.
 * @param item PSP_DEVICE_INTERFACE_DATA Interface from the list.
 * @param detail PSP_DEVICE_INTERFACE_DETAIL_DATA_W Receives the path to open.
 * @param size DWORD Size of the buffer in bytes.
 * @param needed PDWORD NULL, or receives the size of the answer.
 * @param device PSP_DEVINFO_DATA NULL, or receives the device.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *device_path_fn)(HDEVINFO list, PSP_DEVICE_INTERFACE_DATA item, PSP_DEVICE_INTERFACE_DETAIL_DATA_W detail,
                                      DWORD size, PDWORD needed, PSP_DEVINFO_DATA device);

/* Signature of SetupDiDestroyDeviceInfoList.
 * @param list HDEVINFO Device list.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *device_close_fn)(HDEVINFO list);

/* @struct event_data Content of an event value, a number or a pointer into the same buffer.
 * @field number ULONGLONG Unsigned number, flags or a FILETIME.
 * @field integer LONGLONG Signed number.
 * @field real double Number of double precision.
 * @field single float Number of single precision.
 * @field truth BOOL Truth value.
 * @field text const_WCHAR* Text.
 * @field guid const_GUID* Identifier.
 */
typedef union event_data {
  ULONGLONG number;
  LONGLONG integer;
  double real;
  float single;
  BOOL truth;
  const WCHAR *text;
  const GUID *guid;
} event_data;

/* @struct event_value Value of an event as Windows Vista and later return it (EVT_VARIANT).
 * @field data event_data The value itself, or a pointer into the same buffer.
 * @field count DWORD Number of elements of an array.
 * @field type DWORD Type of the value, with bit 7 set for an array.
 */
typedef struct event_value {
  event_data data;
  DWORD count;
  DWORD type;
} event_value;

/* Signature of EvtQuery from wevtapi.dll (Vista and later), like all functions that follow here.
 * @param session HANDLE NULL for this computer.
 * @param path LPCWSTR Name of a log or path of a file.
 * @param query LPCWSTR Filter in XPath.
 * @param flags DWORD Kind of the path and the direction.
 * @return HANDLE result Result set, or NULL.
 */
typedef HANDLE (WINAPI *event_query_fn)(HANDLE session, LPCWSTR path, LPCWSTR query, DWORD flags);

/* Signature of EvtNext.
 * @param result HANDLE Result set.
 * @param size DWORD Number of places for events.
 * @param events HANDLE* Receives the events.
 * @param timeout DWORD Time limit in milliseconds.
 * @param flags DWORD Zero.
 * @param returned DWORD* Receives the number of events.
 * @return BOOL result Zero at the end or on failure.
 */
typedef BOOL (WINAPI *event_next_fn)(HANDLE result, DWORD size, HANDLE *events, DWORD timeout, DWORD flags, DWORD *returned);

/* Signature of EvtClose.
 * @param object HANDLE Any object of this interface.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *event_close_fn)(HANDLE object);

/* Signature of EvtCreateRenderContext.
 * @param count DWORD Number of paths.
 * @param paths LPCWSTR* Values to read, NULL for all values of the program.
 * @param flags DWORD Zero for the given paths, 2 for all values of the program.
 * @return HANDLE result Context, or NULL.
 */
typedef HANDLE (WINAPI *event_context_fn)(DWORD count, LPCWSTR *paths, DWORD flags);

/* Signature of EvtRender.
 * @param context HANDLE Selects the values.
 * @param event HANDLE Event.
 * @param flags DWORD Zero for values.
 * @param size DWORD Size of the buffer in bytes.
 * @param buffer PVOID Receives the values and what they point to.
 * @param used DWORD* Receives the bytes used or needed.
 * @param count DWORD* Receives the number of values.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *event_render_fn)(HANDLE context, HANDLE event, DWORD flags, DWORD size, PVOID buffer, DWORD *used,
                                       DWORD *count);

/* Signature of EvtOpenPublisherMetadata.
 * @param session HANDLE NULL for this computer.
 * @param name LPCWSTR Name of the source.
 * @param file LPCWSTR NULL to use this computer's description of the source.
 * @param locale LCID Zero for the language of the user.
 * @param flags DWORD Zero.
 * @return HANDLE result Description of the source, or NULL.
 */
typedef HANDLE (WINAPI *event_publisher_fn)(HANDLE session, LPCWSTR name, LPCWSTR file, LCID locale, DWORD flags);

/* Signature of EvtFormatMessage.
 * @param publisher HANDLE Description of the source.
 * @param event HANDLE Event.
 * @param id DWORD Zero, since the event names its message.
 * @param count DWORD Zero.
 * @param values PVOID NULL, since the event has its values.
 * @param flags DWORD 1 for the message of the event.
 * @param size DWORD Size of the buffer in characters.
 * @param buffer LPWSTR Receives the text.
 * @param used DWORD* Receives the characters used or needed.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *event_format_fn)(HANDLE publisher, HANDLE event, DWORD id, DWORD count, PVOID values, DWORD flags,
                                       DWORD size, LPWSTR buffer, DWORD *used);

/* Signature of OpenBackupEventLogW from advapi32.dll, looked up because only a saved log needs it.
 * @param server LPCWSTR NULL for this computer.
 * @param path LPCWSTR Path of the file.
 * @return HANDLE result Open log, or NULL.
 */
typedef HANDLE (WINAPI *backup_log_fn)(LPCWSTR server, LPCWSTR path);

/* @struct event_api Functions of wevtapi.dll.
 * @field query event_query_fn EvtQuery, or NULL before Vista.
 * @field next event_next_fn EvtNext.
 * @field close event_close_fn EvtClose.
 * @field context event_context_fn EvtCreateRenderContext.
 * @field render event_render_fn EvtRender.
 * @field publisher event_publisher_fn EvtOpenPublisherMetadata.
 * @field format event_format_fn EvtFormatMessage.
 */
typedef struct event_api {
  event_query_fn query;
  event_next_fn next;
  event_close_fn close;
  event_context_fn context;
  event_render_fn render;
  event_publisher_fn publisher;
  event_format_fn format;
} event_api;

/* @struct event_publisher Description of an event source, kept during one call.
 * @field name WCHAR[256] Name of the source.
 * @field handle HANDLE Description, or NULL when Windows has none.
 */
typedef struct event_publisher {
  WCHAR name[256];
  HANDLE handle;
} event_publisher;

/* @struct event_filter What a script wants to see of a log.
 * @field log WCHAR* Name of a log or path of a saved one, owned by the caller.
 * @field file int Nonzero for a path.
 * @field source WCHAR* Source name, or NULL for all.
 * @field levels const_char* Comma-separated level names, or NULL for all.
 * @field max lua_Integer Largest number of events returned.
 * @field scan lua_Integer Largest number of events looked at through the older interface.
 * @field since lua_Integer First second, or zero.
 * @field before lua_Integer Second at which the period ends, or zero.
 * @field limit DWORD Milliseconds after which the search ends, INFINITE for none.
 * @field ids lua_Integer[EVENT_IDS] Event ids.
 * @field id_count int Number of ids, zero for all.
 */
typedef struct event_filter {
  WCHAR *log;
  int file;
  WCHAR *source;
  const char *levels;
  lua_Integer max;
  lua_Integer scan;
  lua_Integer since;
  lua_Integer before;
  DWORD limit;
  lua_Integer ids[EVENT_IDS];
  int id_count;
} event_filter;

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

/* Take the name of the 32-bit part out of a key path. Windows before 7 ignores that name when a 32-bit process asks for the
 * 64-bit view, and answers with the 64-bit key.
 * @param path WCHAR* Path below the root, shortened in place.
 * @return int result Nonzero when the path named the 32-bit part.
 */
static int strip_wow_node(WCHAR *path)
{
  static const WCHAR node[] = L"Wow6432Node";
  const size_t length = sizeof(node) / sizeof(node[0]) - 1;
  for (WCHAR *part = path; part; part = wcschr(part, L'\\')) {
    if (*part == L'\\') ++part;
    WCHAR *end = wcschr(part, L'\\');
    if (!end) end = part + wcslen(part);
    WCHAR kept = *end;
    *end = 0;
    int found = (size_t)(end - part) == length && !lstrcmpiW(part, node);
    *end = kept;
    if (!found) continue;
    if (kept) memmove(part, end + 1, (wcslen(end + 1) + 1) * sizeof(WCHAR));
    else part[part > path ? -1 : 0] = 0;
    return 1;
  }
  return 0;
}

/* Lua: script_reg(path, name, view) reads one value, or lists a key.
 * @param L lua_State* Key path, optional value name ("" is the default value) and view: nil or "64"
 *          for the native view (64-bit keys on 64-bit Windows), "32" for the 32-bit view. A path through
 *          Wow6432Node means the 32-bit view as well.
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
  if (under_wow64()) sam |= strip_wow_node(subkey) || view[0] == '3' ? KEY_WOW64_32KEY : KEY_WOW64_64KEY;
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

/* Add start type, executable path, account and dependencies of one service to the table on top of the stack.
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
    lua_newtable(L);
    lua_Integer count = 0;
    for (const WCHAR *other = config->lpDependencies; other && *other; other += wcslen(other) + 1) {
      yaca_push_wide(L, other, -1);
      lua_rawseti(L, -2, ++count);
    }
    lua_setfield(L, -2, "depends");
  }
  free(config);
  CloseServiceHandle(service);
}

/* Lua: script_services(drivers) lists Win32 services, optionally with drivers.
 * @param L lua_State* Optional flag that also lists kernel and file system drivers.
 * @return int result 1: array of {name, display, state, pid, kind, start, path, account, depends}, where depends lists
 *         the names of services, and of groups with a plus sign, that have to run first; or 2: nil and a message.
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
      lua_createtable(L, 0, 9);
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
  default: return "information";
  }
}

/* Tell whether a script asked for an event id.
 * @param filter const_event_filter* Request.
 * @param id lua_Integer Id of the event.
 * @return int result Nonzero for a listed id, or without a list.
 */
static int event_id_listed(const event_filter *filter, lua_Integer id)
{
  for (int i = 0; i < filter->id_count; ++i) if (filter->ids[i] == id) return 1;
  return filter->id_count == 0;
}

/* Tell whether the registry knows a classic log. Windows opens the Application log in place of an unknown one.
 * @param name const_WCHAR* Name of the log.
 * @return int result Nonzero for a known log.
 */
static int classic_log_known(const WCHAR *name)
{
  WCHAR path[320];
  HKEY key;
  if (wcslen(name) > 255) return 0;
  wsprintfW(path, L"SYSTEM\\CurrentControlSet\\Services\\EventLog\\%s", name);
  if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, path, 0, KEY_QUERY_VALUE, &key) != ERROR_SUCCESS) return 0;
  RegCloseKey(key);
  return 1;
}

/* Read events through the interface that every Windows has. It knows the classic logs only.
 * @param L lua_State* Lua state.
 * @param filter const_event_filter* Request.
 * @return int result 1: array of events, 2: such an array and the second reached when time ran out, or nil and a message.
 * @effect Loads the sources' message files as data while formatting.
 */
static int classic_events(lua_State *L, const event_filter *filter)
{
  HANDLE handle;
  DWORD begun = GetTickCount(), reached = 0;
  int late = 0;
  if (!filter->file && !classic_log_known(filter->log)) return yaca_push_win_error(L, "OpenEventLog", ERROR_FILE_NOT_FOUND);
  if (filter->file) {
    backup_log_fn open_file = (backup_log_fn)(void *)GetProcAddress(GetModuleHandleW(L"advapi32.dll"), "OpenBackupEventLogW");
    handle = open_file ? open_file(NULL, filter->log) : NULL;
  } else {
    handle = OpenEventLogW(NULL, filter->log);
  }
  if (!handle) return yaca_push_win_error(L, "OpenEventLog", GetLastError());
  const WCHAR *home = filter->file ? L"System" : filter->log;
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
    if (filter->limit != INFINITE && GetTickCount() - begun >= filter->limit) {
      late = 1;
      break;
    }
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
      reached = record->TimeGenerated;
      if (++examined > filter->scan || (filter->since > 0 && (lua_Integer)record->TimeGenerated < filter->since)) {
        finished = 1;
        break;
      }
      const WCHAR *name = (const WCHAR *)(record + 1);
      const char *kind = event_type(record->EventType);
      if (filter->before > 0 && (lua_Integer)record->TimeGenerated >= filter->before) continue;
      if (filter->levels && !event_type_listed(filter->levels, kind)) continue;
      if (!event_id_listed(filter, (lua_Integer)(record->EventID & 0xffff))) continue;
      if (filter->source && lstrcmpiW(name, filter->source)) continue;
      const WCHAR *computer = name + wcslen(name) + 1;
      lua_createtable(L, 0, 10);
      lua_pushinteger(L, (lua_Integer)record->RecordNumber);
      lua_setfield(L, -2, "record");
      lua_pushinteger(L, (lua_Integer)record->TimeGenerated);
      lua_setfield(L, -2, "time");
      lua_pushstring(L, kind);
      lua_setfield(L, -2, "level");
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
      push_event_message(L, message_modules(cache, &used, home, name), record->EventID, inserts);
      lua_setfield(L, -2, "message");
      lua_rawseti(L, -2, ++count);
      if (count >= filter->max) finished = 1;
    }
  }
  CloseEventLog(handle);
  for (int i = 0; cache && i < used; ++i)
    for (int j = 0; j < 4; ++j) if (cache[i].modules[j]) FreeLibrary(cache[i].modules[j]);
  free(cache);
  free(buffer);
  if (error != ERROR_SUCCESS && count == 0) {
    lua_pop(L, 1);
    return yaca_push_win_error(L, "ReadEventLog", error);
  }
  if (late) lua_pushinteger(L, (lua_Integer)reached);
  return late ? 2 : 1;
}

/* Load the event interface of Vista and later.
 * @param none No arguments.
 * @return const_event_api* result Functions, or NULL on older systems.
 * @effect Loads wevtapi.dll on first use and keeps it.
 */
static const event_api *newer_events(void)
{
  static event_api api;
  static int state = 0;
  if (!state) {
    HMODULE module = system_module(L"wevtapi.dll");
    state = -1;
    if (module) {
      api.query = (event_query_fn)(void *)GetProcAddress(module, "EvtQuery");
      api.next = (event_next_fn)(void *)GetProcAddress(module, "EvtNext");
      api.close = (event_close_fn)(void *)GetProcAddress(module, "EvtClose");
      api.context = (event_context_fn)(void *)GetProcAddress(module, "EvtCreateRenderContext");
      api.render = (event_render_fn)(void *)GetProcAddress(module, "EvtRender");
      api.publisher = (event_publisher_fn)(void *)GetProcAddress(module, "EvtOpenPublisherMetadata");
      api.format = (event_format_fn)(void *)GetProcAddress(module, "EvtFormatMessage");
      if (api.query && api.next && api.close && api.context && api.render && api.publisher && api.format) state = 1;
    }
  }
  return state > 0 ? &api : NULL;
}

/* Read values of an event into a buffer that grows as needed.
 * @param api const_event_api* Event interface.
 * @param context HANDLE Selects the values.
 * @param event HANDLE Event.
 * @param buffer event_value** Buffer from malloc, replaced when it is too small. The caller frees it.
 * @param size DWORD* Size of the buffer in bytes, updated with it.
 * @return DWORD result Number of values, zero on failure.
 */
static DWORD event_values(const event_api *api, HANDLE context, HANDLE event, event_value **buffer, DWORD *size)
{
  DWORD used = 0, count = 0;
  if (api->render(context, event, 0, *size, *buffer, &used, &count)) return count;
  if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || used <= *size) return 0;
  event_value *larger = realloc(*buffer, used);
  if (!larger) return 0;
  *buffer = larger;
  *size = used;
  return api->render(context, event, 0, *size, *buffer, &used, &count) ? count : 0;
}

/* Push a value of an event as text.
 * @param L lua_State* Lua state receiving a string.
 * @param value const_event_value* Value.
 * @return void result Pushes the text, empty for binary data, arrays and missing values.
 */
static void push_event_value(lua_State *L, const event_value *value)
{
  char text[64];
  text[0] = 0;
  switch (value->type) {
  case 1:
    if (value->data.text) { yaca_push_wide(L, value->data.text, -1); return; }
    break;
  case 3: snprintf(text, sizeof(text), "%d", (int)(signed char)value->data.number); break;
  case 4: snprintf(text, sizeof(text), "%u", (unsigned)(BYTE)value->data.number); break;
  case 5: snprintf(text, sizeof(text), "%d", (int)(SHORT)value->data.number); break;
  case 6: snprintf(text, sizeof(text), "%u", (unsigned)(WORD)value->data.number); break;
  case 7: snprintf(text, sizeof(text), "%ld", (long)(LONG)value->data.number); break;
  case 8: case 16: snprintf(text, sizeof(text), "%lu", (unsigned long)(DWORD)value->data.number); break;
  case 9: snprintf(text, sizeof(text), "%" PRId64, (int64_t)value->data.integer); break;
  case 10: snprintf(text, sizeof(text), "%" PRIu64, (uint64_t)value->data.number); break;
  case 11: snprintf(text, sizeof(text), "%g", (double)value->data.single); break;
  case 12: snprintf(text, sizeof(text), "%g", value->data.real); break;
  case 13: snprintf(text, sizeof(text), "%s", value->data.truth ? "true" : "false"); break;
  case 15:
    if (value->data.guid) {
      const GUID *g = value->data.guid;
      snprintf(text, sizeof(text), "{%08lx-%04x-%04x-%02x%02x-%02x%02x%02x%02x%02x%02x}", (unsigned long)g->Data1,
               g->Data2, g->Data3, g->Data4[0], g->Data4[1], g->Data4[2], g->Data4[3], g->Data4[4], g->Data4[5],
               g->Data4[6], g->Data4[7]);
    }
    break;
  case 17: {
    FILETIME time = { (DWORD)value->data.number, (DWORD)(value->data.number >> 32) };
    SYSTEMTIME parts;
    if (FileTimeToSystemTime(&time, &parts))
      snprintf(text, sizeof(text), "%04u-%02u-%02uT%02u:%02u:%02uZ", parts.wYear, parts.wMonth, parts.wDay, parts.wHour,
               parts.wMinute, parts.wSecond);
    break;
  }
  case 20: snprintf(text, sizeof(text), "0x%lx", (unsigned long)(DWORD)value->data.number); break;
  case 21: snprintf(text, sizeof(text), "0x%" PRIx64, (uint64_t)value->data.number); break;
  default: break;
  }
  lua_pushstring(L, text);
}

/* Name the level of an event.
 * @param level const_event_value* Level number.
 * @param keywords const_event_value* Keywords, which tell the result of an audit.
 * @return const_char* result "critical", "error", "warning", "information", "verbose", "audit_success" or "audit_failure".
 */
static const char *event_level(const event_value *level, const event_value *keywords)
{
  ULONGLONG marks = keywords->type ? keywords->data.number : 0;
  if (marks & 0x0010000000000000ULL) return "audit_failure";
  if (marks & 0x0020000000000000ULL) return "audit_success";
  switch (level->type ? (BYTE)level->data.number : 0) {
  case 1: return "critical";
  case 2: return "error";
  case 3: return "warning";
  case 5: return "verbose";
  default: return "information";
  }
}

/* Add a point in time to a query.
 * @param query WCHAR* Query so far.
 * @param size int Size of the buffer in characters.
 * @param relation const_WCHAR* Comparison as XPath writes it.
 * @param seconds lua_Integer Seconds since 1970-01-01 UTC, or zero for no condition.
 * @return void result Appends one condition with " and " before it.
 */
static void add_event_time(WCHAR *query, int size, const WCHAR *relation, lua_Integer seconds)
{
  ULARGE_INTEGER ticks;
  FILETIME time;
  SYSTEMTIME parts;
  int length = (int)wcslen(query);
  if (seconds <= 0 || seconds > 32503680000LL || length + 128 > size) return;
  ticks.QuadPart = ((ULONGLONG)seconds + 11644473600ULL) * 10000000ULL;
  time.dwLowDateTime = ticks.LowPart;
  time.dwHighDateTime = ticks.HighPart;
  if (!FileTimeToSystemTime(&time, &parts)) return;
  wsprintfW(query + length, L" and TimeCreated[@SystemTime%s'%04u-%02u-%02uT%02u:%02u:%02u.000Z']", relation, parts.wYear,
            parts.wMonth, parts.wDay, parts.wHour, parts.wMinute, parts.wSecond);
}

/* Write the query for a request. Windows finds the events much faster than this process, which checks them again.
 * @param filter const_event_filter* Request.
 * @param plain int Nonzero to select by time only, because Windows accepts a limited number of conditions.
 * @param query WCHAR[1024] Receives the query.
 * @return void result Replaces the buffer.
 */
static void write_event_query(const event_filter *filter, int plain, WCHAR *query)
{
  static const char *const names[] = { "critical", "error", "warning", "information", "verbose" };
  static const WCHAR *const numbers[] = { L"Level=1", L"Level=1 or Level=2", L"Level=3", L"Level=0 or Level=4", L"Level=5" };
  int started = 0;
  lstrcpyW(query, L"*[System[EventID>=0");
  add_event_time(query, 1024, L">=", filter->since);
  add_event_time(query, 1024, L"<", filter->before);
  if (!plain && filter->id_count > 0 && filter->id_count <= 10) {
    for (int i = 0; i < filter->id_count; ++i)
      wsprintfW(query + wcslen(query), L"%sEventID=%u", i ? L" or " : L" and (", (unsigned)(WORD)filter->ids[i]);
    lstrcatW(query, L")");
  }
  /* The result of an audit is not a level. */
  if (!plain && filter->levels && !strstr(filter->levels, "audit")) {
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
      if (!event_type_listed(filter->levels, names[i])) continue;
      lstrcatW(query, started ? L" or " : L" and (");
      lstrcatW(query, numbers[i]);
      started = 1;
    }
    if (started) lstrcatW(query, L")");
  }
  lstrcatW(query, L"]]");
}

/* Find or open the description of an event source.
 * @param api const_event_api* Event interface.
 * @param cache event_publisher* PUBLISHER_CACHE places, zeroed before the first call.
 * @param used int* Number of sources opened so far, updated. The oldest one gives way when the cache is full.
 * @param name const_WCHAR* Name of the source.
 * @return HANDLE result Description, or NULL when Windows has none.
 * @effect Opens the description. The caller closes what the cache holds.
 */
static HANDLE event_source(const event_api *api, event_publisher *cache, int *used, const WCHAR *name)
{
  int filled = *used < PUBLISHER_CACHE ? *used : PUBLISHER_CACHE;
  for (int i = 0; i < filled; ++i) if (!wcsncmp(cache[i].name, name, 255)) return cache[i].handle;
  event_publisher *slot = &cache[(*used)++ % PUBLISHER_CACHE];
  if (slot->handle) api->close(slot->handle);
  lstrcpynW(slot->name, name, 256);
  slot->handle = api->publisher(NULL, name, NULL, 0, 0);
  return slot->handle;
}

/* Read events through the interface of Vista and later, which knows every log and the message of every source.
 * @param L lua_State* Lua state.
 * @param filter const_event_filter* Request.
 * @param api const_event_api* Event interface.
 * @return int result 1: array of events, 2: such an array and the second reached when time ran out, or nil and a message.
 */
static int modern_events(lua_State *L, const event_filter *filter, const event_api *api)
{
  static LPCWSTR paths[] = { L"Event/System/Provider/@Name", L"Event/System/Provider/@EventSourceName", L"Event/System/EventID",
                             L"Event/System/Level", L"Event/System/Task", L"Event/System/Keywords",
                             L"Event/System/TimeCreated/@SystemTime", L"Event/System/EventRecordID", L"Event/System/Computer" };
  WCHAR query[1024];
  HANDLE result = NULL;
  DWORD begun = GetTickCount();
  lua_Integer reached = 0;
  int late = 0;
  for (int plain = 0; plain < 2 && !result && (!plain || GetLastError() == 15001); ++plain) {
    write_event_query(filter, plain, query);
    result = api->query(NULL, filter->log, query, (filter->file ? 2u : 1u) | 0x200u);
  }
  if (!result) return yaca_push_win_error(L, "EvtQuery", GetLastError());
  HANDLE head = api->context(sizeof(paths) / sizeof(paths[0]), paths, 0), body = api->context(0, NULL, 2);
  event_publisher *cache = calloc(PUBLISHER_CACHE, sizeof(*cache));
  DWORD head_size = 4096, body_size = 8192, text_size = 4096, error = ERROR_SUCCESS;
  event_value *system = malloc(head_size), *values = malloc(body_size);
  WCHAR *text = malloc(text_size * sizeof(WCHAR));
  int used = 0;
  lua_Integer count = 0;
  lua_newtable(L);
  if (!head || !body || !cache || !system || !values || !text) error = ERROR_NOT_ENOUGH_MEMORY;
  while (error == ERROR_SUCCESS && count < filter->max) {
    HANDLE events[32];
    DWORD returned = 0, spent = GetTickCount() - begun;
    if (filter->limit != INFINITE && spent >= filter->limit) {
      late = 1;
      break;
    }
    if (!api->next(result, 32, events, filter->limit == INFINITE ? INFINITE : filter->limit - spent, 0, &returned)) {
      error = GetLastError();
      if (error == ERROR_TIMEOUT) {
        error = ERROR_SUCCESS;
        late = 1;
      }
      break;
    }
    for (DWORD i = 0; i < returned; ++i) {
      HANDLE event = events[i];
      if (count < filter->max && event_values(api, head, event, &system, &head_size) == 9 && system[0].type == 1) {
        const WCHAR *name = system[0].data.text;
        const WCHAR *alias = system[1].type == 1 ? system[1].data.text : NULL;
        const char *level = event_level(&system[3], &system[5]);
        lua_Integer id = system[2].type ? (WORD)system[2].data.number : 0;
        int wanted = event_id_listed(filter, id);
        reached = (lua_Integer)(system[6].data.number / 10000000ULL) - 11644473600LL;
        if (wanted && filter->levels)
          wanted = event_type_listed(filter->levels, level) || (!strcmp(level, "critical") && event_type_listed(filter->levels, "error"));
        if (wanted && filter->source)
          wanted = !lstrcmpiW(name, filter->source) || (alias && !lstrcmpiW(alias, filter->source));
        if (wanted) {
          lua_createtable(L, 0, 10);
          lua_pushinteger(L, (lua_Integer)system[7].data.integer);
          lua_setfield(L, -2, "record");
          FILETIME time = { (DWORD)system[6].data.number, (DWORD)(system[6].data.number >> 32) };
          push_filetime(L, &time);
          lua_setfield(L, -2, "time");
          lua_pushstring(L, level);
          lua_setfield(L, -2, "level");
          yaca_push_wide(L, name, -1);
          lua_setfield(L, -2, "source");
          lua_pushinteger(L, id);
          lua_setfield(L, -2, "id");
          lua_pushinteger(L, system[4].type ? (lua_Integer)(WORD)system[4].data.number : 0);
          lua_setfield(L, -2, "category");
          push_event_value(L, &system[8]);
          lua_setfield(L, -2, "computer");
          HANDLE source = event_source(api, cache, &used, name);
          DWORD strings = event_values(api, body, event, &values, &body_size);
          lua_createtable(L, (int)strings, 0);
          for (DWORD j = 0; j < strings; ++j) {
            push_event_value(L, &values[j]);
            lua_rawseti(L, -2, (lua_Integer)j + 1);
          }
          lua_setfield(L, -2, "strings");
          DWORD length = 0;
          BOOL ok = source && api->format(source, event, 0, 0, NULL, 1, text_size, text, &length);
          DWORD problem = ok ? ERROR_SUCCESS : GetLastError();
          if (source && !ok && length > text_size) {
            WCHAR *larger = realloc(text, (size_t)length * sizeof(WCHAR));
            if (larger) {
              text = larger;
              text_size = length;
              ok = api->format(source, event, 0, 0, NULL, 1, text_size, text, &length);
              problem = ok ? ERROR_SUCCESS : GetLastError();
            }
          }
          /* The text is there although a value or parameter in it could not be resolved. */
          if (source && (ok || (problem >= 15029 && problem <= 15031)) && length > 1 && length <= text_size) {
            while (length > 0 && (!text[length - 1] || text[length - 1] == L'\r' || text[length - 1] == L'\n' || text[length - 1] == L' '))
              --length;
            yaca_push_wide(L, text, (int)length);
            lua_setfield(L, -2, "message");
          }
          lua_rawseti(L, -2, ++count);
        }
      }
      api->close(event);
    }
  }
  for (int i = 0; cache && i < PUBLISHER_CACHE; ++i) if (cache[i].handle) api->close(cache[i].handle);
  if (head) api->close(head);
  if (body) api->close(body);
  api->close(result);
  free(cache);
  free(system);
  free(values);
  free(text);
  if (error != ERROR_SUCCESS && error != ERROR_NO_MORE_ITEMS && count == 0) {
    lua_pop(L, 1);
    return yaca_push_win_error(L, "EvtNext", error);
  }
  if (late) lua_pushinteger(L, reached);
  return late ? 2 : 1;
}

/* Read a whole number from a table of options.
 * @param L lua_State* Lua state.
 * @param index int Position of the table.
 * @param name const_char* Field.
 * @param fallback lua_Integer Value of a missing field.
 * @return lua_Integer result The number.
 */
static lua_Integer option_integer(lua_State *L, int index, const char *name, lua_Integer fallback)
{
  int known = 0;
  lua_getfield(L, index, name);
  lua_Integer value = lua_tointegerx(L, -1, &known);
  lua_pop(L, 1);
  return known ? value : fallback;
}

/* Lua: script_events(log, options) reads an event log, newest first.
 * @param L lua_State* Name of a log or path of a saved one, and a table with max (50), scan (20000), since and before in
 *          epoch seconds, levels (comma-separated names), source, ids (list), limit (milliseconds), file (true for a path) and
 *          classic (true to use the older interface on any system).
 * @return int result 1: array of {record, time, level, source, id, category, computer, strings, message}, where message is
 *         missing if Windows has no text; 2: such an array and the second reached when the limit ended the search, zero if
 *         unknown; or 2: nil and a message.
 * @error Raises for invalid text or a missing table.
 */
static int l_events(lua_State *L)
{
  size_t log_size = 0, source_size = 0;
  const char *log = luaL_checklstring(L, 1, &log_size);
  luaL_checktype(L, 2, LUA_TTABLE);
  lua_settop(L, 2);
  event_filter filter;
  memset(&filter, 0, sizeof(filter));
  filter.max = option_integer(L, 2, "max", 50);
  filter.scan = option_integer(L, 2, "scan", 20000);
  filter.since = option_integer(L, 2, "since", 0);
  filter.before = option_integer(L, 2, "before", 0);
  lua_Integer limit = option_integer(L, 2, "limit", -1);
  filter.limit = limit < 0 || limit >= 0x7fffffff ? INFINITE : (DWORD)limit;
  lua_getfield(L, 2, "ids");
  for (int i = 1; lua_istable(L, -1) && filter.id_count < EVENT_IDS; ++i) {
    if (lua_rawgeti(L, -1, i) == LUA_TNIL) { lua_pop(L, 1); break; }
    filter.ids[filter.id_count++] = lua_tointeger(L, -1);
    lua_pop(L, 1);
  }
  lua_getfield(L, 2, "file");
  filter.file = lua_toboolean(L, -1);
  lua_getfield(L, 2, "classic");
  int classic = lua_toboolean(L, -1);
  lua_getfield(L, 2, "levels");
  filter.levels = lua_tostring(L, -1);
  lua_getfield(L, 2, "source");
  const char *source = lua_tolstring(L, -1, &source_size);
  filter.log = yaca_wide(log, log_size);
  filter.source = source ? yaca_wide(source, source_size) : NULL;
  int results = 0;
  if (filter.log && (!source || filter.source) && strlen(log) == log_size) {
    const event_api *api = classic ? NULL : newer_events();
    results = api ? modern_events(L, &filter, api) : classic_events(L, &filter);
  }
  free(filter.log);
  free(filter.source);
  return results ? results : luaL_error(L, "events: invalid log or source name text");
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

/* Signature of DeviceIoControl from kernel32.dll.
 * @param device HANDLE Open device.
 * @param code DWORD Request.
 * @param question void* Input of the request.
 * @param question_size DWORD Size of the input in bytes.
 * @param answer void* Receives the output.
 * @param answer_size DWORD Size of the output in bytes.
 * @param length DWORD* Receives the number of bytes written.
 * @param later OVERLAPPED* NULL to wait for the end.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *device_control_fn)(HANDLE device, DWORD code, void *question, DWORD question_size, void *answer,
                                         DWORD answer_size, DWORD *length, OVERLAPPED *later);

/* Signature of GetSystemPowerStatus from kernel32.dll.
 * @param status SYSTEM_POWER_STATUS* Receives the state of the power supply.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *power_status_fn)(SYSTEM_POWER_STATUS *status);

/* Send a request to the driver of a device and wait for its answer.
 * @param device HANDLE Open device.
 * @param code DWORD Request.
 * @param question void* Input of the request.
 * @param question_size DWORD Size of the input in bytes.
 * @param answer void* Receives the output.
 * @param answer_size DWORD Size of the output in bytes.
 * @return DWORD length Bytes written, or 0 on failure.
 */
static DWORD device_ask(HANDLE device, DWORD code, void *question, DWORD question_size, void *answer, DWORD answer_size)
{
  DWORD length = 0;
  device_control_fn control = (device_control_fn)(void *)GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "DeviceIoControl");
  if (!control || !control(device, code, question, question_size, answer, answer_size, &length, NULL)) return 0;
  return length;
}

/* Ask a battery for one part of its description.
 * @param device HANDLE Open battery device.
 * @param tag ULONG Number of the battery that is in the device now.
 * @param level BATTERY_QUERY_INFORMATION_LEVEL Part wanted.
 * @param answer void* Receives the answer after it was cleared.
 * @param size DWORD Size of the answer in bytes.
 * @return int result Nonzero when the battery has an answer.
 */
static int battery_ask(HANDLE device, ULONG tag, BATTERY_QUERY_INFORMATION_LEVEL level, void *answer, DWORD size)
{
  BATTERY_QUERY_INFORMATION question;
  memset(&question, 0, sizeof(question));
  memset(answer, 0, size);
  question.BatteryTag = tag;
  question.InformationLevel = level;
  return device_ask(device, IOCTL_BATTERY_QUERY_INFORMATION, &question, sizeof(question), answer, size) > 0;
}

/* Set a field to a value that the battery may not know.
 * @param L lua_State* Lua state with the table on top.
 * @param name const_char* Field name.
 * @param value ULONG Value, BATTERY_UNKNOWN_CAPACITY for an unknown one.
 * @return void result Leaves an unknown value out.
 */
static void battery_field(lua_State *L, const char *name, ULONG value)
{
  if (value == BATTERY_UNKNOWN_CAPACITY) return;
  lua_pushinteger(L, (lua_Integer)value);
  lua_setfield(L, -2, name);
}

/* Describe one battery.
 * @param L lua_State* Receives a table with what the battery tells about itself.
 * @param device HANDLE Open battery device.
 * @return int result Zero without a battery in the device, when nothing is pushed.
 */
static int push_battery(lua_State *L, HANDLE device)
{
  ULONG wait = 0, tag = 0;
  WCHAR text[128];
  BATTERY_INFORMATION facts;
  BATTERY_WAIT_STATUS question;
  BATTERY_STATUS status;
  if (!device_ask(device, IOCTL_BATTERY_QUERY_TAG, &wait, sizeof(wait), &tag, sizeof(tag)) || !tag) return 0;
  lua_createtable(L, 0, 12);
  if (battery_ask(device, tag, BatteryDeviceName, text, sizeof(text) - sizeof(WCHAR))) {
    yaca_push_wide(L, text, -1);
    lua_setfield(L, -2, "name");
  }
  if (battery_ask(device, tag, BatteryManufactureName, text, sizeof(text) - sizeof(WCHAR))) {
    yaca_push_wide(L, text, -1);
    lua_setfield(L, -2, "maker");
  }
  /* Some batteries count in units of their own, which say nothing without the full charge. */
  int known = battery_ask(device, tag, BatteryInformation, &facts, sizeof(facts)), absolute = 0;
  if (known) {
    int letters = 0;
    while (letters < 4 && facts.Chemistry[letters] > ' ' && facts.Chemistry[letters] < 127) letters++;
    lua_pushlstring(L, (const char *)facts.Chemistry, (size_t)letters);
    lua_setfield(L, -2, "chemistry");
    if (facts.CycleCount) battery_field(L, "cycles", facts.CycleCount);
    absolute = !(facts.Capabilities & BATTERY_CAPACITY_RELATIVE);
    if (absolute) {
      battery_field(L, "designed_mwh", facts.DesignedCapacity);
      battery_field(L, "full_mwh", facts.FullChargedCapacity);
    }
  }
  memset(&question, 0, sizeof(question));
  question.BatteryTag = tag;
  if (!device_ask(device, IOCTL_BATTERY_QUERY_STATUS, &question, sizeof(question), &status, sizeof(status))) return 1;
  lua_pushstring(L, status.PowerState & BATTERY_CHARGING ? "charging" : status.PowerState & BATTERY_DISCHARGING ? "discharging" : "idle");
  lua_setfield(L, -2, "state");
  battery_field(L, "voltage_mv", status.Voltage);
  if (absolute) {
    battery_field(L, "remaining_mwh", status.Capacity);
    if ((ULONG)status.Rate != BATTERY_UNKNOWN_RATE) {
      lua_pushinteger(L, (lua_Integer)status.Rate);
      lua_setfield(L, -2, "rate_mw");
    }
  }
  if (known && facts.FullChargedCapacity && facts.FullChargedCapacity != BATTERY_UNKNOWN_CAPACITY
      && status.Capacity != BATTERY_UNKNOWN_CAPACITY) {
    lua_pushinteger(L, (lua_Integer)status.Capacity * 100 / facts.FullChargedCapacity);
    lua_setfield(L, -2, "percent");
  }
  return 1;
}

/* Windows ------------------------------------------------------------------------------------------- */

#define WINDOW_LIMIT 256
#define CONTROL_LIMIT 64

/* Signature of GetForegroundWindow, looked up at run time.
 * @param none No arguments.
 * @return HWND result Window the user works with, or NULL.
 */
typedef HWND (WINAPI *front_window_fn)(void);

/* Window handles collected before any Lua call, because a Lua error must not leave an enumeration.
 * @struct window_set
 * @field count int Handles stored.
 * @field limit int Capacity in use.
 * @field items HWND[] Handles from front to back.
 */
typedef struct {
  int count;
  int limit;
  HWND items[WINDOW_LIMIT];
} window_set;

/* Collect one visible window.
 * @param window HWND Candidate.
 * @param data LPARAM window_set to extend.
 * @return BOOL result FALSE once the set is full.
 * @effect Adds the handle to the set.
 */
static BOOL CALLBACK collect_window(HWND window, LPARAM data)
{
  window_set *set = (window_set *)data;
  if (IsWindowVisible(window) && set->count < set->limit) set->items[set->count++] = window;
  return set->count < set->limit;
}

/* Append the texts of the controls of a window as the field texts.
 * @param L lua_State* Stack with the window record on top.
 * @param window HWND Window of any process.
 * @param deadline DWORD Tick count after which nothing more is asked.
 * @return void result No return value.
 * @effect Asks the controls for their text and gives up on a program that does not answer. Password fields are left out.
 */
static void window_texts(lua_State *L, HWND window, DWORD deadline)
{
  window_set controls;
  controls.count = 0;
  controls.limit = CONTROL_LIMIT;
  EnumChildWindows(window, collect_window, (LPARAM)&controls);
  lua_newtable(L);
  lua_Integer count = 0;
  for (int i = 0; i < controls.count && (LONG)(GetTickCount() - deadline) < 0; i++) {
    WCHAR text[512], kind[32];
    DWORD_PTR length = 0;
    if (!GetClassNameW(controls.items[i], kind, 32)) continue;
    if (!lstrcmpiW(kind, L"Edit") && (GetWindowLongW(controls.items[i], GWL_STYLE) & ES_PASSWORD)) continue;
    text[0] = 0;
    if (!SendMessageTimeoutW(controls.items[i], WM_GETTEXT, 512, (LPARAM)text, SMTO_ABORTIFHUNG, 200, &length)) break;
    text[511] = 0;
    if (!text[0]) continue;
    yaca_push_wide(L, text, -1);
    lua_rawseti(L, -2, ++count);
  }
  if (count) lua_setfield(L, -2, "texts");
  else lua_pop(L, 1);
}

/* Lua: script_windows([pid]) lists the open windows of the desktop from front to back.
 * @param L lua_State* Optional process id, which selects its windows and reads the texts of all of them.
 * @return int result 1: array of {title, class, pid, x, y, width, height, minimized, enabled, foreground, texts}. Without a
 *         process id texts is read for message boxes only. Windows without a title are left out, message boxes excepted.
 * @effect Reads the titles of all programs. Asks controls for their text for at most three seconds altogether.
 * @error Raises on a process id that is no integer.
 */
static int l_windows(lua_State *L)
{
  DWORD wanted = (DWORD)luaL_optinteger(L, 1, 0), deadline = GetTickCount() + 3000;
  window_set set;
  set.count = 0;
  set.limit = WINDOW_LIMIT;
  EnumChildWindows(NULL, collect_window, (LPARAM)&set); /* Without a parent this lists the top-level windows. */
  front_window_fn foreground = (front_window_fn)(void *)GetProcAddress(GetModuleHandleW(L"user32.dll"), "GetForegroundWindow");
  HWND front = foreground ? foreground() : NULL;
  lua_newtable(L);
  lua_Integer count = 0;
  for (int i = 0; i < set.count; i++) {
    WCHAR title[512], kind[64];
    DWORD pid = 0;
    RECT place;
    HWND window = set.items[i];
    GetWindowThreadProcessId(window, &pid);
    if (!pid || (wanted && pid != wanted) || !GetClassNameW(window, kind, 64) || !GetWindowRect(window, &place)) continue;
    int box = !lstrcmpW(kind, L"#32770");
    if (!GetWindowTextW(window, title, 512)) title[0] = 0;
    if (!title[0] && !box) continue;
    lua_createtable(L, 0, 11);
    yaca_push_wide(L, title, -1);
    lua_setfield(L, -2, "title");
    yaca_push_wide(L, kind, -1);
    lua_setfield(L, -2, "class");
    lua_pushinteger(L, (lua_Integer)pid);
    lua_setfield(L, -2, "pid");
    lua_pushinteger(L, place.left);
    lua_setfield(L, -2, "x");
    lua_pushinteger(L, place.top);
    lua_setfield(L, -2, "y");
    lua_pushinteger(L, place.right - place.left);
    lua_setfield(L, -2, "width");
    lua_pushinteger(L, place.bottom - place.top);
    lua_setfield(L, -2, "height");
    lua_pushboolean(L, IsIconic(window));
    lua_setfield(L, -2, "minimized");
    lua_pushboolean(L, IsWindowEnabled(window));
    lua_setfield(L, -2, "enabled");
    lua_pushboolean(L, window == front);
    lua_setfield(L, -2, "foreground");
    if ((wanted || box) && pid != GetCurrentProcessId()) window_texts(L, window, deadline);
    lua_rawseti(L, -2, ++count);
  }
  return 1;
}

/* Lua: script_battery() reports the power supply and every battery, which takes WMI classes with little-known names otherwise.
 * @param L lua_State* No arguments.
 * @return int result 1: {ac, percent, batteries}. A battery has name, maker, chemistry, state ("charging", "discharging" or
 *         "idle"), percent, rate_mw (negative while discharging), voltage_mv, remaining_mwh, full_mwh, designed_mwh and cycles
 *         as far as it knows them.
 * @effect Loads setupapi.dll and opens the battery devices for reading.
 */
static int l_battery(lua_State *L)
{
  static const GUID kind = { 0x72631e54, 0x78a4, 0x11d0, { 0xbc, 0xf7, 0x00, 0xaa, 0x00, 0xb7, 0xb3, 0x2a } };
  SYSTEM_POWER_STATUS power;
  power_status_fn supply = (power_status_fn)(void *)GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "GetSystemPowerStatus");
  lua_createtable(L, 0, 3);
  if (supply && supply(&power)) {
    if (power.ACLineStatus <= 1) {
      lua_pushboolean(L, power.ACLineStatus);
      lua_setfield(L, -2, "ac");
    }
    if (power.BatteryLifePercent <= 100) {
      lua_pushinteger(L, power.BatteryLifePercent);
      lua_setfield(L, -2, "percent");
    }
  }
  lua_newtable(L);
  HMODULE module = system_module(L"setupapi.dll");
  device_list_fn open = module ? (device_list_fn)(void *)GetProcAddress(module, "SetupDiGetClassDevsW") : NULL;
  device_next_fn next = module ? (device_next_fn)(void *)GetProcAddress(module, "SetupDiEnumDeviceInterfaces") : NULL;
  device_path_fn detail = module ? (device_path_fn)(void *)GetProcAddress(module, "SetupDiGetDeviceInterfaceDetailW") : NULL;
  device_close_fn close = module ? (device_close_fn)(void *)GetProcAddress(module, "SetupDiDestroyDeviceInfoList") : NULL;
  HDEVINFO list = open && next && detail && close ? open(&kind, NULL, NULL, DIGCF_PRESENT | DIGCF_DEVICEINTERFACE)
      : INVALID_HANDLE_VALUE;
  if (list != INVALID_HANDLE_VALUE) {
    lua_Integer count = 0;
    SP_DEVICE_INTERFACE_DATA item;
    item.cbSize = sizeof(item);
    for (DWORD index = 0; index < 32 && next(list, NULL, &kind, index, &item); index++) {
      DWORD space[300];
      SP_DEVICE_INTERFACE_DETAIL_DATA_W *path = (SP_DEVICE_INTERFACE_DETAIL_DATA_W *)space;
      path->cbSize = sizeof(*path);
      if (!detail(list, &item, path, sizeof(space), NULL, NULL)) continue;
      HANDLE device = CreateFileW(path->DevicePath, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
      if (device == INVALID_HANDLE_VALUE) continue;
      if (push_battery(L, device)) lua_rawseti(L, -2, ++count);
      CloseHandle(device);
    }
    close(list);
  }
  lua_setfield(L, -2, "batteries");
  return 1;
}

/* Lua: script_drives([letter]) describes each logical drive, or a single one, without waiting for missing media.
 * @param L lua_State* Optional drive letter in upper case.
 * @return int result 1: array of {root, kind, label, fs, serial, total, free}; volume fields appear only
 *         for drives that answered. Floppy drives A: and B: are never probed.
 */
static int l_drives(lua_State *L)
{
  WCHAR roots[512];
  const char *only = luaL_optstring(L, 1, NULL);
  DWORD length = GetLogicalDriveStringsW(511, roots);
  lua_newtable(L);
  if (length == 0 || length > 511) return 1;
  lua_Integer count = 0;
  UINT mode = SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX);
  for (const WCHAR *root = roots; *root; root += wcslen(root) + 1) {
    if (only && (WCHAR)*only != (WCHAR)(root[0] & ~0x20)) continue;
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

/* Lua: script_archive_data(reader, limit, part) reads the contents of the current member.
 * @param L lua_State* Reader, a size in bytes (default 32 MiB, at most 256 MiB), and true to accept a larger member in part.
 * @return int result 1: the bytes. 2: the first bytes and true when more follow, or nil and a message for an encrypted,
 * oversized or damaged member.
 * @error Raises for a closed reader, a reader without a current member or an invalid limit.
 */
static int l_archive_data(lua_State *L)
{
  script_archive *s = luaL_checkudata(L, 1, ARCHIVE_TYPE);
  luaL_argcheck(L, s->archive != NULL && s->entry != NULL, 1, "no current archive member");
  lua_Integer limit = luaL_optinteger(L, 2, 33554432);
  luaL_argcheck(L, limit >= 0 && limit <= 268435456, 2, "limit must be 0..268435456");
  int part = lua_toboolean(L, 3);
  struct archive *a = s->archive;
  struct archive_entry *entry = s->entry;
  s->entry = NULL;
  if (archive_entry_is_encrypted(entry)) {
    lua_pushnil(L);
    lua_pushliteral(L, "archive: member is encrypted");
    return 2;
  }
  if (!part && archive_entry_size_is_set(entry) && archive_entry_size(entry) > limit) {
    lua_pushnil(L);
    lua_pushfstring(L, "archive: member is larger than %I bytes; ask for up to 268435456 bytes as the limit", limit);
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
    if (total + (size_t)n > (size_t)limit) {
      if (part) {
        luaL_addsize(&buffer, (size_t)limit - total);
        luaL_pushresult(&buffer);
        lua_pushboolean(L, 1);
        return 2;
      }
      lua_pushnil(L);
      lua_pushfstring(L, "archive: member is larger than %I bytes; ask for up to 268435456 bytes as the limit", limit);
      return 2;
    }
    total += (size_t)n;
    luaL_addsize(&buffer, (size_t)n);
  }
  luaL_pushresult(&buffer);
  return 1;
}

static const luaL_Reg sys_functions[] = {
  {"script_reg", l_registry},
  {"script_processes", l_processes},
  {"script_windows", l_windows},
  {"script_services", l_services},
  {"script_events", l_events},
  {"script_win_info", l_win_info},
  {"script_drives", l_drives},
  {"script_battery", l_battery},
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
