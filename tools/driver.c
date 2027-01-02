/*
Author: WaterRun
Date: 2027-01-02
File: driver.c
Description: Test-host-only Win32 bridge for disposable yaca builds. Drives only the child started here and listens only on an ephemeral IPv4 loopback address. Not linked into the GUI.
*/

#include "yaca.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>
#include <richedit.h>
#include <commctrl.h>
#include <oleacc.h>
#include <tlhelp32.h>
#include <winhttp.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/ecp.h>
#include <mbedtls/entropy.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/pk.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>

static HANDLE child;
static DWORD pid;
static SOCKET listener = INVALID_SOCKET;
static SOCKET peers[8];
static int sockets_ready;
static WCHAR desktop_name[320];
static HDESK private_desktop;
static HWINSTA image_station;
static HANDLE station_guard;
static DWORD fixture_sequence;

/* Use a noninteractive window station, even for a standard user who cannot name a station.
 * @param L lua_State* Test host reporting setup failures.
 * @return void result The desktop path includes the verified station's actual name.
 * @effect Selects a nonvisible station before creating any windows. Refuses an occupied fallback clipboard.
 * @ownership The process retains the station and the single-fixture mutex until exit.
 * @error Raises before clipboard use if isolation, exclusivity or desktop naming cannot be established.
 */
static void select_station(lua_State *L)
{
  DWORD access = WINSTA_ACCESSCLIPBOARD | WINSTA_ACCESSGLOBALATOMS | WINSTA_CREATEDESKTOP |
                 WINSTA_READATTRIBUTES | WINSTA_ENUMDESKTOPS;
  HWINSTA original = GetProcessWindowStation();
  WCHAR name[240], suffix[64];
  USEROBJECTFLAGS flags = {0};
  DWORD needed;
  lstrcpyW(suffix, desktop_name);
  SetLastError(0);
  image_station = CreateWindowStationW(desktop_name, 0, access, NULL);
  DWORD code = GetLastError();
  int fallback = !image_station && code == ERROR_ACCESS_DENIED;
  if (fallback) {
    station_guard = CreateMutexW(NULL, TRUE, L"Local\\Yaca.Noninteractive.Clipboard.Test");
    if (!station_guard || GetLastError() == ERROR_ALREADY_EXISTS)
      luaL_error(L, "another private clipboard fixture is active");
    image_station = CreateWindowStationW(NULL, 0, access, NULL);
    code = GetLastError();
  }
  if (!image_station || (!fallback && code == ERROR_ALREADY_EXISTS) || image_station == original)
    luaL_error(L, "private station creation failed (%d)", (int)code);
  if (!GetUserObjectInformationW(image_station, UOI_FLAGS, &flags, sizeof(flags), &needed) ||
      (flags.dwFlags & WSF_VISIBLE) ||
      !GetUserObjectInformationW(image_station, UOI_NAME, name, sizeof(name), &needed) ||
      !name[0] || !lstrcmpiW(name, L"WinSta0") || wcschr(name, L'\\'))
    luaL_error(L, "noninteractive station required");
  if (!SetProcessWindowStation(image_station) || GetProcessWindowStation() != image_station)
    luaL_error(L, "private station binding failed (%d)", (int)GetLastError());
  if (fallback && (CountClipboardFormats() || GetClipboardOwner() || GetOpenClipboardWindow()))
    luaL_error(L, "noninteractive clipboard in use");
  lstrcpyW(desktop_name, name);
  lstrcatW(desktop_name, L"\\");
  lstrcatW(desktop_name, suffix);
  printf("Noninteractive clipboard station: %s\n", fallback ? "system assigned" : "dedicated");
}

/* Release only generated data still bearing the clipboard sequence captured from our child.
 * @param none Uses the current fixture's station and recorded sequence.
 * @return void result Preserves any subsequent writer's contents.
 * @effect Clears test data from the noninteractive station on release.
 * @ownership Closes the clipboard after a successful open.
 */
static void clear_fixture_clipboard(void)
{
  if (fixture_sequence && image_station && GetProcessWindowStation() == image_station && OpenClipboard(NULL)) {
    if (GetClipboardSequenceNumber() == fixture_sequence) EmptyClipboard();
    CloseClipboard();
  }
  fixture_sequence = 0;
}

/* Set the checkout directory for a scheduler-launched test and isolate its GUI from the user's desktop.
 * @param L lua_State* Absolute test checkout path and optional private clipboard request.
 * @return int result No return values.
 * @effect Creates a separate desktop without switching the visible session to it.
 * @ownership The test process retains its desktop and optional window station until termination.
 * @error Raises if directory setup, desktop allocation or binding fails.
 */
static int isolate(lua_State *L)
{
  WCHAR *path = yaca_check_wide(L, 1);
  BOOL ok = SetCurrentDirectoryW(path);
  free(path);
  if (!ok || private_desktop || child) return luaL_error(L, "invalid test desktop initialization");
  wsprintfW(desktop_name, L"YacaFixture%08lx%08lx", GetCurrentProcessId(), GetTickCount());
  if (lua_toboolean(L, 2)) select_station(L);
  const WCHAR *desktop = image_station ? wcsrchr(desktop_name, L'\\') + 1 : desktop_name;
  private_desktop = CreateDesktopW(desktop, NULL, NULL, 0, GENERIC_ALL, NULL);
  if (!private_desktop || !SetThreadDesktop(private_desktop)) return luaL_error(L, "test desktop unavailable");
  return 0;
}

/* Stop and release the still-owned test child, never an arbitrary process.
 * @param none No arguments.
 * @return void result No return value.
 * @effect Terminates a timed-out test and waits for file handles to be released.
 */
static void release_child(void)
{
  if (child) {
    if (WaitForSingleObject(child, 0) == WAIT_TIMEOUT) {
      TerminateProcess(child, 64);
      WaitForSingleObject(child, 5000);
    }
    clear_fixture_clipboard();
    CloseHandle(child);
    child = NULL;
    pid = 0;
  }
}

/* Launch a test copy on the fixture desktop, optionally checking a repeat launch there.
 * @param L lua_State* Full path to yaca.exe, working directory, argument string and optional repeat flag.
 * @return int result One child process id. A repeat process has already exited successfully.
 * @ownership Retains the original process handle for the driver. Closes both secondary handles locally.
 * @effect Starts the application without a shell. A stalled secondary test process is retired after 15 seconds.
 * @error Raises on invalid parameters, unexpected concurrent use, failed handoff or startup failure.
 */
static int start(lua_State *L)
{
  int repeat = lua_toboolean(L, 4);
  luaL_argcheck(L, repeat ? child && private_desktop : !child, 1, "unexpected test instance or desktop");
  const char *file = luaL_checkstring(L, 1);
  const char *args = luaL_checkstring(L, 3);
  luaL_argcheck(L, strlen(file) >= 8 && !lstrcmpiA(file + strlen(file) - 8, "yaca.exe"), 1, "expected staged yaca.exe");
  lua_pushfstring(L, "\"%s\" %s", file, args);
  WCHAR *cwd;
  WCHAR *command = yaca_check_wide_pair(L, -1, 2, &cwd);
  STARTUPINFOW si;
  PROCESS_INFORMATION process;
  ZeroMemory(&si, sizeof(si));
  si.cb = sizeof(si);
  if (private_desktop) si.lpDesktop = desktop_name;
  BOOL ok = CreateProcessW(NULL, command, NULL, NULL, FALSE, 0, NULL, cwd, &si, &process);
  DWORD error = GetLastError();
  free(command);
  free(cwd);
  if (!ok) return luaL_error(L, "test launch failed %d", (int)error);
  CloseHandle(process.hThread);
  if (repeat) {
    DWORD code = 1;
    DWORD state = WaitForSingleObject(process.hProcess, 15000);
    if (state == WAIT_OBJECT_0) GetExitCodeProcess(process.hProcess, &code);
    else {
      TerminateProcess(process.hProcess, 1);
      WaitForSingleObject(process.hProcess, 5000);
    }
    CloseHandle(process.hProcess);
    if (state != WAIT_OBJECT_0 || code != 0) return luaL_error(L, "repeat launch did not hand off successfully");
    lua_pushinteger(L, process.dwProcessId);
    return 1;
  }
  child = process.hProcess;
  pid = process.dwProcessId;
  lua_pushinteger(L, pid);
  return 1;
}

/* Wait briefly for the owned application or sleep between test assertions.
 * @param L lua_State* Timeout in milliseconds.
 * @return int result Exit code or nil while still running.
 * @effect Waits for at most one minute and releases a finished child handle.
 * @error Raises for a malformed timeout.
 */
static int wait_child(lua_State *L)
{
  DWORD wait = (DWORD)luaL_checkinteger(L, 1);
  luaL_argcheck(L, wait <= 60000, 1, "timeout out of range");
  if (!child) { Sleep(wait); return 0; }
  if (WaitForSingleObject(child, wait) != WAIT_OBJECT_0) return 0;
  DWORD code = 1;
  GetExitCodeProcess(child, &code);
  release_child();
  lua_pushinteger(L, code);
  return 1;
}

/* Attach the host's own UI to the private validation desktop for simulated DPI changes.
 * @param L lua_State* Test interpreter without a running external fixture.
 * @return int result No Lua values.
 * @effect Restricts subsequent queries to window handles belonging to this test host.
 * @error Refuses a shared desktop or an active child.
 */
static int observe_self(lua_State *L)
{
  if (!private_desktop || child) return luaL_error(L, "a private in-process desktop is required");
  pid = GetCurrentProcessId();
  return 0;
}

/* Test whether a native window belongs to the child or an explicitly isolated in-process UI.
 * @param window HWND Possible child window.
 * @return int result Nonzero only for an owned window in a live test process.
 */
static int owned(HWND window)
{
  DWORD owner = 0;
  int running = child ? WaitForSingleObject(child, 0) == WAIT_TIMEOUT : private_desktop && pid == GetCurrentProcessId();
  return running && GetWindowThreadProcessId(window, &owner) && owner == pid;
}

/* Signature of GetModuleFileNameExW from psapi.dll.
 * @param process HANDLE Process with query and read access.
 * @param module HMODULE NULL for the program itself.
 * @param name LPWSTR Receives the path.
 * @param size DWORD Capacity in UTF-16 units.
 * @return DWORD result Length, or 0 on failure.
 */
typedef DWORD(WINAPI *module_name_fn)(HANDLE process, HMODULE module, LPWSTR name, DWORD size);

/* Take over the program that the ended test instance started in its place.
 * @param L lua_State* Path of the staged yaca.exe.
 * @return int result Process identifier, or nil while no window of a program with exactly this path exists.
 * @effect Makes the new process the child, so it is observed and ended like the first one.
 * @ownership Keeps the process handle until the child is released.
 * @error Raises while another child is watched or without a private desktop.
 */
static int follow(lua_State *L)
{
  luaL_argcheck(L, !child && private_desktop, 1, "the first instance must have ended on a private desktop");
  WCHAR *wanted = yaca_check_wide(L, 1);
  HMODULE library = LoadLibraryW(L"psapi.dll");
  module_name_fn module_name = library ?
      (module_name_fn)(void *)GetProcAddress(library, "GetModuleFileNameExW") : NULL;
  HWND window = NULL;
  while (module_name && !child && (window = FindWindowExW(NULL, window, L"YacaWindow", NULL))) {
    WCHAR path[1024];
    DWORD owner = 0;
    GetWindowThreadProcessId(window, &owner);
    if (!owner || owner == GetCurrentProcessId()) continue;
    HANDLE process = OpenProcess(SYNCHRONIZE | PROCESS_TERMINATE | PROCESS_QUERY_INFORMATION | PROCESS_VM_READ,
        FALSE, owner);
    if (!process) continue;
    if (module_name(process, NULL, path, 1024) && !lstrcmpiW(path, wanted)) {
      child = process;
      pid = owner;
    } else CloseHandle(process);
  }
  if (library) FreeLibrary(library);
  free(wanted);
  if (!child) return 0;
  lua_pushinteger(L, pid);
  return 1;
}

/* Find a visible control, skipping all hidden subtrees and unrelated applications.
 * @param parent HWND Parent handle or NULL for desktop windows.
 * @param kind const_WCHAR* Requested class.
 * @param title const_WCHAR* Exact caption or NULL.
 * @param remaining int* One-based occurrence within this subtree.
 * @return HWND result Owned matching handle or NULL.
 */
static HWND locate(HWND parent, const WCHAR *kind, const WCHAR *title, int *remaining)
{
  HWND candidate = NULL;
  while ((candidate = FindWindowExW(parent, candidate, kind, title))) {
    if (owned(candidate) && (GetWindowLongW(candidate, GWL_STYLE) & WS_VISIBLE) && !--*remaining) return candidate;
  }
  /* A newly shown frame may appear between passes. Never return a nested page for a root lookup. */
  if (!parent && !title && !lstrcmpW(kind, L"YacaWindow")) return NULL;
  candidate = NULL;
  while ((candidate = FindWindowExW(parent, candidate, L"YacaWindow", NULL))) {
    if (!owned(candidate) || !(GetWindowLongW(candidate, GWL_STYLE) & WS_VISIBLE)) continue;
    HWND nested = locate(candidate, kind, title, remaining);
    if (nested) return nested;
  }
  return NULL;
}

/* Look up a child window by its real class and caption.
 * @param L lua_State* Parent or zero, class, optional caption and one-based match number.
 * @return int result One numeric window handle or nil when unavailable.
 * @ownership Releases both temporary UTF-16 strings.
 * @error Raises on non-string search arguments or an invalid occurrence.
 */
static int find_control(lua_State *L)
{
  HWND parent = (HWND)(INT_PTR)luaL_checkinteger(L, 1);
  int which = (int)luaL_optinteger(L, 4, 1);
  luaL_argcheck(L, which > 0, 4, "expected occurrence");
  if (parent && !owned(parent)) return 0;
  WCHAR *title = NULL;
  WCHAR *kind = lua_isnoneornil(L, 3) ? yaca_check_wide(L, 2) : yaca_check_wide_pair(L, 2, 3, &title);
  HWND match = locate(parent, kind, title, &which);
  free(kind);
  free(title);
  if (!match) return 0;
  lua_pushinteger(L, (lua_Integer)(INT_PTR)match);
  return 1;
}

/* Exchange one bounded message with a test-owned control.
 * @param window HWND Window belonging to the test process.
 * @param message UINT Control message.
 * @param w WPARAM First message parameter.
 * @param l LPARAM Second message parameter.
 * @return LRESULT result Native message result, or -1 on timeout.
 * @effect Waits at most three seconds for a reply.
 */
static LRESULT send_control(HWND window, UINT message, WPARAM w, LPARAM l)
{
  DWORD_PTR out = 0;
  return SendMessageTimeoutW(window, message, w, l, SMTO_ABORTIFHUNG, 3000, &out) ? (LRESULT)out : -1;
}

/* Check both the selected station and its non-interactive visibility before clipboard tests.
 * @param none Uses only handles retained by this driver.
 * @return int result Nonzero for the private station used by the current test child.
 */
static int private_clipboard(void)
{
  USEROBJECTFLAGS flags = {0};
  DWORD needed;
  return image_station && private_desktop && child && GetProcessWindowStation() == image_station &&
      GetUserObjectInformationW(image_station, UOI_FLAGS, &flags, sizeof(flags), &needed) &&
      !(flags.dwFlags & WSF_VISIBLE);
}

/* Probe the private clipboard and optionally paste into an owned test edit.
 * @param L lua_State* Optional destination control in this fixture's child.
 * @return int result One boolean reporting whether the test station is active.
 * @effect Sends WM_PASTE only for a specified target on the private station.
 * @error Rejects any attempted paste outside the private test or to a foreign control.
 */
static int private_paste(lua_State *L)
{
  int available = private_clipboard();
  if (available && !lua_gettop(L)) {
    DWORD source = 0;
    HWND owner = GetClipboardOwner();
    if (owner) GetWindowThreadProcessId(owner, &source);
    if (source == pid) fixture_sequence = GetClipboardSequenceNumber();
  }
  if (lua_gettop(L)) {
    HWND input = (HWND)(INT_PTR)luaL_checkinteger(L, 1);
    if (!available || !owned(input)) return luaL_error(L, "private test paste failed");
    HWND owner = GetClipboardOwner();
    DWORD source = 0;
    if (owner) GetWindowThreadProcessId(owner, &source);
    if ((source != pid && (owner || !fixture_sequence || GetClipboardSequenceNumber() != fixture_sequence)) ||
        send_control(input, WM_PASTE, 0, 0) < 0)
      return luaL_error(L, "private test paste failed");
    clear_fixture_clipboard();
  }
  lua_pushboolean(L, available);
  return 1;
}

/* Paste generated RGB pixels only on the station created for this particular test.
 * @param L lua_State* Fixture-owned composer receiving WM_PASTE.
 * @return int result No values.
 * @effect Exercises clipboard conversion without accessing the interactive station's clipboard.
 * @ownership Transfers the DIB to the test clipboard on success and frees it on failure.
 * @error Refuses the interactive station, missing private station, foreign window or invalid DIB.
 */
static int paste_sample(lua_State *L)
{
  HWND input = (HWND)(INT_PTR)luaL_checkinteger(L, 1);
  if (!private_clipboard() || !owned(input)) return luaL_error(L, "a private test window station is required");
  const int width = 91, height = 56, stride = (width * 3 + 3) & ~3;
  HGLOBAL dib = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, sizeof(BITMAPINFOHEADER) + stride * height);
  BITMAPINFOHEADER *header = dib ? GlobalLock(dib) : NULL;
  if (!header) { if (dib) GlobalFree(dib); return luaL_error(L, "test image allocation failed"); }
  header->biSize = sizeof(*header);
  header->biWidth = width;
  header->biHeight = height;
  header->biPlanes = 1;
  header->biBitCount = 24;
  BYTE *rows = (BYTE *)(header + 1);
  for (int y = 0; y < height; ++y)
    for (int x = 0; x < width; ++x) rows[y * stride + x * 3 + (y < 28 ? 1 : 2)] = 210;
  GlobalUnlock(dib);
  if (OpenClipboard(input)) {
    if (!CountClipboardFormats() && EmptyClipboard() && SetClipboardData(CF_DIB, dib)) dib = NULL;
    CloseClipboard();
  }
  if (dib) { GlobalFree(dib); return luaL_error(L, "test clipboard unavailable"); }
  fixture_sequence = GetClipboardSequenceNumber();
  if (send_control(input, WM_PASTE, 0, 0) < 0) return luaL_error(L, "paste failed");
  return 0;
}

/* Verify a point against every visible ancestor, including covered and scrolled-out children.
 * @param window HWND Candidate control in the fixture process.
 * @param point POINT Target pixel in candidate client coordinates.
 * @return int result One when the point reaches this control, or zero for clipping or occlusion.
 * @effect Uses the test window's own hierarchy, without moving a system pointer or activating another application.
 */
static int reachable(HWND window, POINT point)
{
  HWND current = window;
  while (current && owned(current)) {
    RECT bounds;
    LONG style = GetWindowLongW(current, GWL_STYLE);
    if (!(style & WS_VISIBLE) || (style & WS_DISABLED) ||
        !GetClientRect(current, &bounds) || !PtInRect(&bounds, point)) return 0;
    if (!(style & WS_CHILD)) return !IsIconic(current);
    HWND parent = GetParent(current);
    if (!parent || !owned(parent)) return 0;
    MapWindowPoints(current, parent, &point, 1);
    HWND hit = ChildWindowFromPointEx(parent, point, CWP_SKIPINVISIBLE | CWP_SKIPTRANSPARENT);
    if (hit != current) {
      POINT screen = point;
      ClientToScreen(parent, &screen);
      /* Classic message boxes put a non-interactive panel in front of the command row.
       * Only skip a sibling if its own hit test explicitly passes the pointer through. */
      while (hit && hit != parent && hit != current) {
        if (!owned(hit)) return 0;
        if ((GetWindowLongW(hit, GWL_STYLE) & WS_VISIBLE) && GetWindowRect(hit, &bounds) && PtInRect(&bounds, screen)) {
          DWORD_PTR test = 0;
          if (!SendMessageTimeoutW(hit, WM_NCHITTEST, 0, MAKELPARAM(screen.x, screen.y),
              SMTO_ABORTIFHUNG, 1000, &test) || (LRESULT)test != HTTRANSPARENT) return 0;
        }
        hit = GetWindow(hit, GW_HWNDNEXT);
      }
      if (hit != current) return 0;
    }
    current = parent;
  }
  return 0;
}

/* Observe a choice control in the private display host without triggering a repaint.
 * @param window HWND Test-owned control that already has the production choice procedure.
 * @param message UINT Original window message.
 * @param wparam WPARAM Unmodified first parameter.
 * @param lparam LPARAM Unmodified second parameter.
 * @return LRESULT result Production procedure's result.
 * @effect Counts caption writes and real paints. WM_PRINTCLIENT does not settle a pending paint.
 * @ownership Observation properties are local to this control and removed at destruction.
 */
static LRESULT CALLBACK watch_choice(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  WNDPROC inner = (WNDPROC)GetPropW(window, L"YacaTestChoice");
  if (message == WM_SETTEXT) {
    UINT_PTR count = (UINT_PTR)GetPropW(window, L"YacaTestWrites");
    SetPropW(window, L"YacaTestWrites", (HANDLE)(count + 1));
    SetPropW(window, L"YacaTestPending", (HANDLE)1);
  } else if (message == WM_PAINT) {
    UINT_PTR count = (UINT_PTR)GetPropW(window, L"YacaTestPaints");
    SetPropW(window, L"YacaTestPaints", (HANDLE)(count + 1));
    RemovePropW(window, L"YacaTestPending");
  } else if (message == WM_NCDESTROY) {
    RemovePropW(window, L"YacaTestWrites");
    RemovePropW(window, L"YacaTestPaints");
    RemovePropW(window, L"YacaTestPending");
    RemovePropW(window, L"YacaTestChoice");
  }
  return CallWindowProcW(inner, window, message, wparam, lparam);
}

/* Read the reason that a window has registered for holding up a logoff. Available since Windows Vista.
 * @param window HWND Top-level window of any process on this desktop.
 * @param buffer LPWSTR Receives the terminated text.
 * @param count DWORD* Buffer size on entry, text length on return.
 * @return BOOL result Nonzero when a reason is registered.
 */
typedef BOOL (WINAPI *query_reason_fn)(HWND window, LPWSTR buffer, DWORD *count);

/* @struct accessible_iid Identifier of the IAccessible interface, which the XP-targeted headers only declare.
 * @field Data1 unsigned_long First eight hexadecimal digits of the identifier.
 * @field Data2 unsigned_short Next four hexadecimal digits.
 * @field Data3 unsigned_short Next four hexadecimal digits.
 * @field Data4 unsigned_char[8] Remaining eight bytes in order.
 */
static const IID accessible_iid = {0x618736e0, 0x3c3d, 0x11cf, {0x81, 0x0c, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

/* Signature of oleacc!AccessibleObjectFromWindow, loaded on first use so that the host needs no import library.
 * @param window HWND Window that exposes the object.
 * @param object DWORD Object identifier, OBJID_CLIENT for the menu itself.
 * @param iid REFIID Requested interface, always IAccessible here.
 * @param result void** Receives the interface pointer.
 * @return HRESULT result S_OK on success.
 */
typedef HRESULT (WINAPI *accessible_fn)(HWND window, DWORD object, REFIID iid, void **result);

/* Signature of oleaut32!SysFreeString.
 * @param text BSTR String that an accessibility method returned.
 * @return void result No return value.
 */
typedef void (WINAPI *free_bstr_fn)(BSTR text);

/* Release a string that an accessibility method returned.
 * @param text BSTR String to release, or NULL.
 * @return void result No return value.
 */
static void free_bstr(BSTR text)
{
  static free_bstr_fn entry;
  if (!entry) {
    HMODULE library = GetModuleHandleW(L"oleaut32.dll");
    entry = library ? (free_bstr_fn)(void *)GetProcAddress(library, "SysFreeString") : NULL;
  }
  if (entry) entry(text);
}

/* Open the accessibility object of a window, which lists the items of a menu.
 * @param window HWND Open menu.
 * @return IAccessible* result Interface to release, or NULL when the system exposes none.
 * @ownership The caller releases the returned interface. The library stays loaded for the life of the host.
 */
static IAccessible *window_accessible(HWND window)
{
  static accessible_fn entry;
  if (!entry) {
    HMODULE library = LoadLibraryW(L"oleacc.dll");
    entry = library ? (accessible_fn)(void *)GetProcAddress(library, "AccessibleObjectFromWindow") : NULL;
  }
  if (!entry) return NULL;
  CoInitialize(NULL);
  IAccessible *menu = NULL;
  if (FAILED(entry(window, (DWORD)OBJID_CLIENT, &accessible_iid, (void **)&menu))) return NULL;
  return menu;
}

/* Exercise a fixed set of control operations without system-wide keyboard or pointer input.
 * @param L lua_State* Owned handle, action and optional numeric or text argument.
 * @return int result A scalar or no value for ordinary actions. A sweep returns samples and the selected row.
 *   Viewport returns the full 32-bit position, last valid offset and visible page size.
 *   Highlighted returns the selection endpoints. Bounds returns the four screen edges.
 *   Split_drag returns the preview and immediate release coordinates. A true fourth argument cancels.
 *   Slide sends one down, move, up or cancel message at a client x coordinate in a private window.
 *   Point checks or clicks an unobscured client point and returns success as an integer.
 *   Children returns a table of direct visible window identifiers. Class returns a control class.
 *   Option reads a bounded fixture list or combo caption. Expanded checks a combo's native popup state.
 *   Focus reports keyboard focus in the target thread. Readonly checks the live text control style.
 *   Replace enters Unicode text at the current selection through the ordinary edit message.
 *   End_session asks a window whether Windows may log off, passing the given reason flags. Zero refuses.
 *   End_reason returns the text that Windows would show for a refusal, or nil when none is registered.
 *   Context right-clicks a list row, a character of an edit or the center of another control, at a position or
 *   with the keyboard menu key when the fourth argument is true.
 *   Clipboard reads the text, the files of a drop list, its preferred effect and the bitmap formats of the private clipboard.
 *   Char sends one character code to the window, such as the mnemonic of an open menu.
 *   Items lists the items of an open menu with their accessible name and whether they can be chosen.
 *   Choice_watch starts observation and returns caption writes, paints and any unpainted change.
 * @effect Exercises only the child frame and measures synchronized pointer, CPU and GDI work.
 * @ownership Releases temporary text buffers.
 * @error Raises for stale controls, unrecognized actions or hung windows.
 */
static int operate(lua_State *L)
{
  HWND window = (HWND)(INT_PTR)luaL_checkinteger(L, 1);
  const char *action = luaL_checkstring(L, 2);
  if (!strcmp(action, "exists")) { lua_pushboolean(L, owned(window)); return 1; }
  luaL_argcheck(L, owned(window), 1, "control no longer belongs to the test");
  int arg = (int)lua_tointeger(L, 3);
  LRESULT result = 0;
  if (!strcmp(action, "class")) {
    WCHAR name[128] = {0};
    int length = GetClassNameW(window, name, 128);
    yaca_push_wide(L, name, length);
    return 1;
  }
  if (!strcmp(action, "children")) {
    int count = 0;
    lua_newtable(L);
    for (HWND next = GetWindow(window, GW_CHILD); next; next = GetWindow(next, GW_HWNDNEXT)) {
      if (owned(next) && (GetWindowLongW(next, GWL_STYLE) & WS_VISIBLE)) {
        lua_pushinteger(L, (lua_Integer)(INT_PTR)next);
        lua_rawseti(L, -2, ++count);
      }
    }
    return 1;
  }
  if (!strcmp(action, "choice_watch")) {
    luaL_argcheck(L, !child && private_desktop && pid == GetCurrentProcessId() &&
                  GetPropW(window, L"YacaChoiceProc"), 1, "expected private choice control");
    if (!GetPropW(window, L"YacaTestChoice")) {
      WNDPROC inner = (WNDPROC)GetWindowLongPtrW(window, GWLP_WNDPROC);
      if (!inner || !SetPropW(window, L"YacaTestChoice", (HANDLE)inner) ||
          !SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)watch_choice))
        return luaL_error(L, "could not observe choice painting");
    }
    lua_pushinteger(L, (INT_PTR)GetPropW(window, L"YacaTestWrites"));
    lua_pushinteger(L, (INT_PTR)GetPropW(window, L"YacaTestPaints"));
    lua_pushboolean(L, GetPropW(window, L"YacaTestPending") != NULL);
    return 3;
  }
  if (!strcmp(action, "scale_test")) {
    luaL_argcheck(L, !child && private_desktop && pid == GetCurrentProcessId() &&
                  GetAncestor(window, GA_ROOT) == window, 1, "expected private host frame");
    int width = (int)luaL_checkinteger(L, 4), height = (int)luaL_checkinteger(L, 5);
    luaL_argcheck(L, arg >= 96 && arg <= 384 && width >= 400 && width <= 1400 && height >= 320 && height <= 1000,
                  3, "invalid display scenario");
    RECT target = {0, 0, MulDiv(width, arg, 96), MulDiv(height, arg, 96)};
    SendMessageW(window, 0x02e0, MAKEWPARAM(arg, arg), (LPARAM)&target);
    return 0;
  }
  if (!strcmp(action, "replace")) {
    WCHAR *text = yaca_check_wide(L, 3);
    send_control(window, EM_REPLACESEL, TRUE, (LPARAM)text);
    free(text);
    return 0;
  }
  if (!strcmp(action, "end_reason")) {
    query_reason_fn query = (query_reason_fn)(void *)GetProcAddress(GetModuleHandleW(L"user32.dll"), "ShutdownBlockReasonQuery");
    WCHAR reason[257];
    DWORD count = 257;
    if (!query || !query(window, reason, &count)) return 0;
    yaca_push_wide(L, reason, -1);
    return 1;
  }
  if (!strcmp(action, "text")) {
    if (lua_type(L, 3) == LUA_TSTRING) {
      WCHAR *value = yaca_check_wide(L, 3);
      result = send_control(window, WM_SETTEXT, 0, (LPARAM)value);
      free(value);
      if (result <= 0) return luaL_error(L, "text replacement failed");
      if (GetWindowLongW(window, GWL_STYLE) & ES_MULTILINE)
        PostMessageW(GetParent(window), WM_COMMAND, MAKEWPARAM(GetDlgCtrlID(window), EN_CHANGE), (LPARAM)window);
      return 0;
    }
    WCHAR buffer[8192];
    result = send_control(window, WM_GETTEXT, 8192, (LPARAM)buffer);
    if (result < 0) return luaL_error(L, "text query failed");
    if (result >= 8190) {
      /* A chat with earlier messages loaded can be long. Size the buffer to the text, within a limit. A RichEdit returns
       * one character less where the buffer ends inside a line break. */
      LRESULT units = send_control(window, WM_GETTEXTLENGTH, 0, 0);
      if (units < 0 || units > 4 * 1024 * 1024) return luaL_error(L, "page text is out of range");
      WCHAR *page = lua_newuserdatauv(L, (size_t)(units + 1) * sizeof(WCHAR), 0);
      result = send_control(window, WM_GETTEXT, (WPARAM)(units + 1), (LPARAM)page);
      if (result < 0) return luaL_error(L, "page text query failed");
      yaca_push_wide(L, page, (int)result);
      return 1;
    }
    yaca_push_wide(L, buffer, (int)result);
    return 1;
  }
  if (!strcmp(action, "bounds")) {
    RECT rect;
    if (!GetWindowRect(window, &rect)) return luaL_error(L, "missing control bounds");
    lua_pushinteger(L, rect.left);
    lua_pushinteger(L, rect.top);
    lua_pushinteger(L, rect.right);
    lua_pushinteger(L, rect.bottom);
    return 4;
  }
  if (!strcmp(action, "point")) {
    RECT rect;
    if (!GetClientRect(window, &rect)) return luaL_error(L, "missing client bounds");
    POINT at = { (int)luaL_optinteger(L, 4, rect.right / 2), (int)luaL_optinteger(L, 5, rect.bottom / 2) };
    int hit = reachable(window, at);
    if (hit && arg) {
      LPARAM position = MAKELPARAM(at.x, at.y);
      send_control(window, WM_MOUSEMOVE, 0, position);
      send_control(window, WM_LBUTTONDOWN, MK_LBUTTON, position);
      send_control(window, WM_LBUTTONUP, 0, position);
    }
    lua_pushinteger(L, hit);
    return 1;
  }
  if (!strcmp(action, "cpu")) {
    FILETIME created, ended, kernel, user;
    if (!GetProcessTimes(child ? child : GetCurrentProcess(), &created, &ended, &kernel, &user)) return luaL_error(L, "process timing");
    ULARGE_INTEGER k, u;
    k.LowPart = kernel.dwLowDateTime;
    k.HighPart = kernel.dwHighDateTime;
    u.LowPart = user.dwLowDateTime;
    u.HighPart = user.dwHighDateTime;
    lua_pushinteger(L, (lua_Integer)(k.QuadPart + u.QuadPart));
    return 1;
  }
  if (!strcmp(action, "gdi")) result = GetGuiResources(child ? child : GetCurrentProcess(), GR_GDIOBJECTS);
  else if (!strcmp(action, "dpi")) {
    HDC dc = GetDC(window);
    if (!dc) return luaL_error(L, "window DC unavailable");
    result = GetDeviceCaps(dc, LOGPIXELSX);
    ReleaseDC(window, dc);
  } else if (!strcmp(action, "sync")) {
    result = send_control(window, WM_NULL, 0, 0) == 0;
  } else if (!strcmp(action, "scrollbar")) result = send_control(window, WM_VSCROLL, arg, 0);
  else if (!strcmp(action, "property")) result = send_control(window, TCM_SETCURFOCUS, arg - 1, 0);
  else if (!strcmp(action, "categories")) result = send_control(window, TCM_GETITEMCOUNT, 0, 0);
  else if (!strcmp(action, "ticks")) result = send_control(window, TBM_GETNUMTICS, 0, 0);
  else if (!strcmp(action, "pointer"))
    result = PostMessageW(window, WM_MOUSEMOVE, 0, MAKELPARAM(arg, luaL_checkinteger(L, 4)));
  else if (!strcmp(action, "position")) result = send_control(window, TBM_GETPOS, 0, 0);
  else if (!strcmp(action, "slide")) {
    RECT rect;
    const char *phase = luaL_checkstring(L, 4);
    UINT message = !strcmp(phase, "down") ? WM_LBUTTONDOWN : !strcmp(phase, "move") ? WM_MOUSEMOVE :
        !strcmp(phase, "up") ? WM_LBUTTONUP : !strcmp(phase, "cancel") ? WM_CANCELMODE : 0;
    luaL_argcheck(L, message && GetClientRect(window, &rect), 4, "invalid drag phase or control");
    result = send_control(window, message, message == WM_MOUSEMOVE || message == WM_LBUTTONDOWN ? MK_LBUTTON : 0,
        MAKELPARAM(arg, rect.bottom / 2));
  }
  else if (!strcmp(action, "slider")) {
    send_control(window, TBM_SETPOS, TRUE, arg);
    result = PostMessageW(GetParent(window), WM_HSCROLL, TB_ENDTRACK, (LPARAM)window);
  }
  else if (!strcmp(action, "click")) result = PostMessageW(window, BM_CLICK, 0, 0);
  else if (!strcmp(action, "close")) result = PostMessageW(window, WM_CLOSE, 0, 0);
  else if (!strcmp(action, "end_session")) result = send_control(window, WM_QUERYENDSESSION, 0, (LPARAM)arg);
  else if (!strcmp(action, "menu")) result = PostMessageW(window, WM_COMMAND, arg, 0);
  else if (!strcmp(action, "context")) {
    /* Right-click a visible control: a list at its one-based row, an edit at its zero-based character, anything
       else at its center. The menu runs its own loop, so the message is posted. */
    WCHAR kind[32];
    luaL_argcheck(L, GetClassNameW(window, kind, 32), 1, "missing class name");
    POINT at;
    if (!lstrcmpiW(kind, L"ListBox")) {
      RECT row;
      if (SendMessageW(window, LB_GETITEMRECT, arg - 1, (LPARAM)&row) == LB_ERR) return luaL_error(L, "missing list row");
      at.x = row.left + 20;
      at.y = (row.top + row.bottom) / 2;
    } else if (!lstrcmpiW(kind, L"Edit")) {
      LRESULT origin = SendMessageW(window, EM_POSFROMCHAR, arg, 0);
      at.x = (short)LOWORD(origin) + 2;
      at.y = (short)HIWORD(origin) + 4;
    } else {
      RECT area;
      luaL_argcheck(L, GetClientRect(window, &area), 1, "missing client area");
      at.x = (area.left + area.right) / 2;
      at.y = (area.top + area.bottom) / 2;
    }
    ClientToScreen(window, &at);
    result = PostMessageW(window, WM_CONTEXTMENU, (WPARAM)window, lua_toboolean(L, 4) ? -1 : MAKELPARAM(at.x, at.y));
  }
  else if (!strcmp(action, "clipboard")) {
    /* Read the clipboard of the private station only. Data written by the child is released with the fixture. */
    if (!private_clipboard()) return luaL_error(L, "a private test window station is required");
    HWND writer = GetClipboardOwner();
    DWORD writer_process = 0;
    if (writer) GetWindowThreadProcessId(writer, &writer_process);
    if (writer_process == pid) fixture_sequence = GetClipboardSequenceNumber();
    lua_newtable(L);
    if (OpenClipboard(window)) {
      HANDLE text = GetClipboardData(CF_UNICODETEXT);
      const WCHAR *wide = text ? (const WCHAR *)GlobalLock(text) : NULL;
      if (wide) {
        yaca_push_wide(L, wide, (int)lstrlenW(wide));
        lua_setfield(L, -2, "text");
        GlobalUnlock(text);
      }
      UINT format = RegisterClipboardFormatW(L"Preferred DropEffect");
      HANDLE effect = format ? GetClipboardData(format) : NULL;
      const DWORD *mark = effect ? (const DWORD *)GlobalLock(effect) : NULL;
      if (mark) {
        lua_pushinteger(L, (lua_Integer)*mark);
        lua_setfield(L, -2, "effect");
        GlobalUnlock(effect);
      }
      HDROP files = (HDROP)GetClipboardData(CF_HDROP);
      if (files) {
        UINT count = DragQueryFileW(files, 0xffffffff, NULL, 0);
        lua_createtable(L, (int)count, 0);
        for (UINT i = 0; i < count; ++i) {
          WCHAR path[32768];
          UINT length = DragQueryFileW(files, i, path, 32768);
          if (!length || length >= 32768) return luaL_error(L, "clipboard path unavailable");
          yaca_push_wide(L, path, (int)length);
          lua_rawseti(L, -2, i + 1);
        }
        lua_setfield(L, -2, "files");
      }
      lua_pushboolean(L, IsClipboardFormatAvailable(CF_DIB) != 0);
      lua_setfield(L, -2, "dib");
      lua_pushboolean(L, IsClipboardFormatAvailable(CF_BITMAP) != 0);
      lua_setfield(L, -2, "bitmap");
      CloseClipboard();
    }
    return 1;
  }
  else if (!strcmp(action, "pick") || !strcmp(action, "press") || !strcmp(action, "release")) {
    /* Click a list row as a person does, or only push or let go of the button. The list itself selects the row and
       reports it in one step. */
    RECT row, area;
    GetClientRect(window, &area);
    if (SendMessageW(window, LB_GETITEMRECT, arg - 1, (LPARAM)&row) == LB_ERR) return luaL_error(L, "missing list row");
    if (row.top < 0 || row.bottom > area.bottom) {
      send_control(window, LB_SETTOPINDEX, arg - 1, 0);
      SendMessageW(window, LB_GETITEMRECT, arg - 1, (LPARAM)&row);
    }
    LPARAM at = MAKELPARAM(row.left + 40, (row.top + row.bottom) / 2);
    if (action[0] == 'p') {
      send_control(window, WM_MOUSEMOVE, 0, at);
      result = send_control(window, WM_LBUTTONDOWN, MK_LBUTTON, at);
    }
    if (strcmp(action, "press")) result = send_control(window, WM_LBUTTONUP, 0, at);
  }
  else if (!strcmp(action, "enabled")) result = IsWindowEnabled(window);
  else if (!strcmp(action, "menu_state")) result = GetMenuState(GetMenu(window), arg, MF_BYCOMMAND);
  else if (!strcmp(action, "visible")) result = !!(GetWindowLongW(window, GWL_STYLE) & WS_VISIBLE);
  else if (!strcmp(action, "minimized")) result = IsIconic(window);
  else if (!strcmp(action, "freeze") || !strcmp(action, "thaw")) {
    /* Hold the thread of a window, so that a click and a network answer both wait for it in a known order. */
    HANDLE thread = OpenThread(THREAD_SUSPEND_RESUME, FALSE, GetWindowThreadProcessId(window, NULL));
    if (!thread) return luaL_error(L, "window thread unavailable");
    result = (!strcmp(action, "freeze") ? SuspendThread(thread) : ResumeThread(thread)) != (DWORD)-1;
    CloseHandle(thread);
  }
  else if (!strcmp(action, "minimize")) result = PostMessageW(window, WM_SYSCOMMAND, SC_MINIMIZE, 0);
  else if (!strcmp(action, "restore")) result = PostMessageW(window, WM_SYSCOMMAND, SC_RESTORE, 0);
  else if (!strcmp(action, "tray")) result = PostMessageW(window, WM_APP + 23, 1, WM_LBUTTONUP);
  else if (!strcmp(action, "resize")) result = MoveWindow(window, 10, 10, arg, (int)luaL_checkinteger(L, 4), TRUE);
  else if (!strcmp(action, "resize_end")) {
    send_control(window, WM_EXITSIZEMOVE, 0, 0);
    result = RedrawWindow(window, NULL, NULL, RDW_UPDATENOW | RDW_ALLCHILDREN);
  }
  else if (!strcmp(action, "client")) {
    RECT rect;
    if (!GetClientRect(window, &rect)) return luaL_error(L, "missing client area");
    MapWindowPoints(window, NULL, (POINT *)&rect, 2);
    lua_pushinteger(L, rect.left);
    lua_pushinteger(L, rect.top);
    lua_pushinteger(L, rect.right);
    lua_pushinteger(L, rect.bottom);
    return 4;
  }
  else if (!strcmp(action, "checked")) result = send_control(window, BM_GETCHECK, 0, 0);
  else if (!strcmp(action, "masked")) result = send_control(window, EM_GETPASSWORDCHAR, 0, 0);
  else if (!strcmp(action, "readonly")) result = !!(GetWindowLongW(window, GWL_STYLE) & ES_READONLY);
  else if (!strcmp(action, "count")) result = send_control(window, LB_GETCOUNT, 0, 0);
  else if (!strcmp(action, "selected_count")) result = send_control(window, LB_GETSELCOUNT, 0, 0);
  else if (!strcmp(action, "select_more")) {
    send_control(window, LB_SETSEL, TRUE, arg - 1);
    result = PostMessageW(GetParent(window), WM_COMMAND, MAKEWPARAM(GetDlgCtrlID(window), LBN_SELCHANGE), (LPARAM)window);
  }
  else if (!strcmp(action, "trees")) result = send_control(window, 0x1105, 0, 0);
  else if (!strcmp(action, "selected_icon")) {
    TVITEMW item = {0};
    item.mask = TVIF_IMAGE | TVIF_SELECTEDIMAGE;
    item.hItem = (HTREEITEM)send_control(window, TVM_GETNEXTITEM, TVGN_CARET, 0);
    luaL_argcheck(L, GetWindowThreadProcessId(window, NULL) == GetCurrentThreadId(), 1, "private tree required");
    result = item.hItem && send_control(window, TVM_GETITEMW, 0, (LPARAM)&item) &&
        item.iImage == item.iSelectedImage ? item.iImage : -1;
  }
  else if (!strcmp(action, "selection")) result = send_control(window, LB_GETCURSEL, 0, 0) + 1;
  else if (!strcmp(action, "top")) result = send_control(window, LB_GETTOPINDEX, 0, 0) + 1;
  else if (!strcmp(action, "choices")) result = send_control(window, CB_GETCOUNT, 0, 0);
  else if (!strcmp(action, "expanded")) result = send_control(window, CB_GETDROPPEDSTATE, 0, 0);
  else if (!strcmp(action, "option")) {
    WCHAR kind[32], caption[4096] = {0};
    luaL_argcheck(L, GetClassNameW(window, kind, 32), 1, "missing class name");
    const int list = !lstrcmpiW(kind, L"ListBox");
    luaL_argcheck(L, list || !lstrcmpiW(kind, L"ComboBox"), 1, "expected a list or combo");
    LRESULT length = send_control(window, list ? LB_GETTEXTLEN : CB_GETLBTEXTLEN, arg - 1, 0);
    if (length < 0 || length >= 4096) return luaL_error(L, "invalid fixture option");
    LRESULT got = send_control(window, list ? LB_GETTEXT : CB_GETLBTEXT, arg - 1, (LPARAM)caption);
    if (got < 0 || got > length) return luaL_error(L, "fixture caption unavailable");
    yaca_push_wide(L, caption, (int)got);
    return 1;
  }
  else if (!strcmp(action, "focus")) {
    GUITHREADINFO info = {0};
    info.cbSize = sizeof(info);
    result = GetGUIThreadInfo(GetWindowThreadProcessId(window, NULL), &info) && info.hwndFocus == window;
  }
  else if (!strcmp(action, "index")) result = send_control(window, CB_GETCURSEL, 0, 0) + 1;
  else if (!strcmp(action, "length")) result = send_control(window, WM_GETTEXTLENGTH, 0, 0);
  else if (!strcmp(action, "highlight")) result = send_control(window, EM_SETSEL, arg, luaL_checkinteger(L, 4));
  else if (!strcmp(action, "highlighted")) {
    DWORD begin = 0, end = 0;
    send_control(window, EM_GETSEL, (WPARAM)&begin, (LPARAM)&end);
    lua_pushinteger(L, begin);
    lua_pushinteger(L, end);
    return 2;
  } else if (!strcmp(action, "viewport")) {
    SCROLLINFO info = { .cbSize = sizeof(info), .fMask = SIF_POS | SIF_PAGE | SIF_RANGE };
    if (!GetScrollInfo(window, arg ? SB_HORZ : SB_VERT, &info)) return 0;
    lua_pushinteger(L, info.nPos);
    lua_pushinteger(L, max(info.nMin, info.nMax - max(0, (int)info.nPage - 1)));
    lua_pushinteger(L, info.nPage);
    return 3;
  } else if (!strcmp(action, "wheel")) {
    RECT rect;
    if (!GetWindowRect(window, &rect)) return luaL_error(L, "missing wheel target");
    LPARAM point = MAKELPARAM((rect.left + rect.right) / 2, (rect.top + rect.bottom) / 2);
    result = send_control(window, WM_MOUSEWHEEL, MAKEWPARAM(lua_tointeger(L, 4), arg), point);
  } else if (!strcmp(action, "first_line")) result = send_control(window, EM_GETFIRSTVISIBLELINE, 0, 0);
  else if (!strcmp(action, "scroll")) result = send_control(window, EM_LINESCROLL, 0, arg);
  else if (!strcmp(action, "key")) result = PostMessageW(window, WM_KEYDOWN, arg, 0);
  else if (!strcmp(action, "char")) result = PostMessageW(window, WM_CHAR, arg, 0);
  else if (!strcmp(action, "items")) {
    /* Read what the system exposes about an open menu. Separators have no name. */
    IAccessible *menu = window_accessible(window);
    luaL_argcheck(L, menu != NULL, 1, "window without accessible items");
    long count = 0;
    menu->lpVtbl->get_accChildCount(menu, &count);
    lua_createtable(L, (int)count, 0);
    for (long i = 1; i <= count; ++i) {
      VARIANT id;
      id.vt = VT_I4;
      id.lVal = i;
      BSTR name = NULL;
      VARIANT state;
      state.vt = VT_EMPTY;
      menu->lpVtbl->get_accName(menu, id, &name);
      menu->lpVtbl->get_accState(menu, id, &state);
      long flags = state.vt == VT_I4 ? state.lVal : 0;
      lua_newtable(L);
      yaca_push_wide(L, name ? name : L"", name ? (int)lstrlenW(name) : 0);
      lua_setfield(L, -2, "name");
      lua_pushboolean(L, !(flags & STATE_SYSTEM_UNAVAILABLE) && !(flags & STATE_SYSTEM_INVISIBLE));
      lua_setfield(L, -2, "enabled");
      lua_rawseti(L, -2, i);
      if (name) free_bstr(name);
    }
    menu->lpVtbl->Release(menu);
    return 1;
  }
  else if (!strcmp(action, "double")) result = send_control(window, WM_LBUTTONDBLCLK, MK_LBUTTON, MAKELPARAM(25, 12));
  else if (!strcmp(action, "left")) {
    RECT rect;
    if (!GetWindowRect(window, &rect)) return luaL_error(L, "missing screen position");
    result = rect.left;
  }
  else if (!strcmp(action, "choose") || !strcmp(action, "row")) {
    int combo = action[0] == 'c';
    if (send_control(window, combo ? CB_SETCURSEL : LB_SETCURSEL, arg - 1, 0) < 0)
      return luaL_error(L, "invalid selection %d", arg);
    result = PostMessageW(GetParent(window), WM_COMMAND,
        MAKEWPARAM(GetDlgCtrlID(window), combo ? CBN_SELCHANGE : LBN_SELCHANGE), (LPARAM)window);
  } else if (!strcmp(action, "center")) {
    RECT rc;
    GetClientRect(window, &rc);
    LPARAM position = MAKELPARAM(rc.right / 2, rc.bottom / 2);
    send_control(window, WM_LBUTTONDOWN, MK_LBUTTON, position);
    result = send_control(window, WM_LBUTTONUP, 0, position);
  } else if (!strcmp(action, "sweep")) {
    int row = (int)send_control(window, LB_GETITEMHEIGHT, 0, 0);
    luaL_argcheck(L, row > 0 && send_control(window, LB_GETCOUNT, 0, 0) >= 3, 1, "expected three rows");
    int steps = min(240, max(12, arg));
    LARGE_INTEGER freq, begin, end;
    QueryPerformanceFrequency(&freq);
    int start = row / 2;
    send_control(window, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(12, start));
    lua_createtable(L, steps, 0);
    for (int i = 1; i <= steps; ++i) {
      int y = start + MulDiv(2 * row, i, steps);
      QueryPerformanceCounter(&begin);
      send_control(window, WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(12, y));
      UpdateWindow(window);
      send_control(window, WM_NULL, 0, 0);
      QueryPerformanceCounter(&end);
      lua_pushnumber(L, 1000.0 * (end.QuadPart - begin.QuadPart) / freq.QuadPart);
      lua_rawseti(L, -2, i);
      Sleep(8);
    }
    int selected = (int)send_control(window, LB_GETCURSEL, 0, 0) + 1;
    send_control(window, WM_LBUTTONUP, 0, MAKELPARAM(12, start + 2 * row));
    lua_pushinteger(L, selected);
    return 2;
  } else if (!strcmp(action, "hover") || !strcmp(action, "leave")) {
    result = send_control(window, action[0] == 'h' ? WM_MOUSEMOVE : WM_MOUSELEAVE, 0,
        MAKELPARAM((int)luaL_optinteger(L, 4, 8), (int)luaL_optinteger(L, 5, 8)));
  } else if (!strcmp(action, "bookmark")) {
    RECT rect;
    GetClientRect(window, &rect);
    int h = (int)send_control(window, LB_GETITEMHEIGHT, 0, 0);
    LPARAM hit = MAKELPARAM(rect.right - h / 3, h * (arg - 1) + h / 4);
    send_control(window, WM_MOUSEMOVE, 0, hit);
    send_control(window, WM_LBUTTONDOWN, MK_LBUTTON, hit);
    result = send_control(window, WM_LBUTTONUP, 0, hit);
  } else if (!strcmp(action, "width")) {
    RECT rect;
    GetWindowRect(window, &rect);
    result = rect.right - rect.left;
  } else if (!strcmp(action, "split_drag")) {
    RECT rc;
    GetWindowRect(window, &rc);
    int x = rc.left + 2;
    send_control(window, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(2, 15));
    for (int i = 1; i <= 32; ++i) {
      GetWindowRect(window, &rc);
      send_control(window, WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(x + MulDiv(arg,i,32) - rc.left,15));
    }
    GetWindowRect(window, &rc);
    int cancel = lua_toboolean(L, 4);
    lua_pushinteger(L, rc.left);
    if (cancel) send_control(window, WM_CANCELMODE, 0, 0);
    else send_control(window, WM_LBUTTONUP, 0, MAKELPARAM(x + arg - rc.left, 15));
    if (!GetWindowRect(window, &rc)) return luaL_error(L, "divider vanished on release");
    lua_pushinteger(L, rc.left);
    return 2;
  } else if (!strcmp(action, "tab_drop")) {
    HWND dest = (HWND)(INT_PTR)luaL_checkinteger(L, 3);
    luaL_argcheck(L, owned(dest) && GetParent(window) == GetParent(dest), 3, "invalid destination tab");
    RECT rect;
    GetClientRect(dest, &rect);
    POINT to = { lua_toboolean(L, 4) ? rect.right - 4 : 4, rect.bottom / 2 };
    MapWindowPoints(dest, window, &to, 1);
    send_control(window, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(12, to.y));
    send_control(window, WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(to.x, to.y));
    result = send_control(window, WM_LBUTTONUP, 0, MAKELPARAM(to.x, to.y));
  } else if (!strcmp(action, "drag")) {
    int row = (int)send_control(window, LB_GETITEMHEIGHT, 0, 0);
    int from = row * (arg - 1) + row / 2;
    int to = row * ((int)luaL_checkinteger(L, 4) - 1) + row / 2;
    send_control(window, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(25, from));
    Sleep(80);
    send_control(window, WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(25, to));
    Sleep(80);
    result = send_control(window, WM_LBUTTONUP, 0, MAKELPARAM(25, to));
  } else return luaL_error(L, "unknown test operation %s", action);
  lua_pushinteger(L, (lua_Integer)result);
  return 1;
}

/* Settings that windows_proxy gives to the program: fixed proxy, its exceptions and the address of a script. */
static WCHAR g_proxy_texts[3][300];

/* Stands in for WinHttpGetIEProxyConfigForCurrentUser.
 * @param config WINHTTP_CURRENT_USER_IE_PROXY_CONFIG* Receives copies of the texts of the test.
 * @return BOOL result Always TRUE.
 * @ownership The caller releases the texts with GlobalFree.
 */
static BOOL WINAPI given_proxy(WINHTTP_CURRENT_USER_IE_PROXY_CONFIG *config)
{
  LPWSTR *targets[3] = {&config->lpszProxy, &config->lpszProxyBypass, &config->lpszAutoConfigUrl};
  for (int i = 0; i < 3; ++i) {
    if (!g_proxy_texts[i][0]) continue;
    *targets[i] = (LPWSTR)GlobalAlloc(GMEM_FIXED, (wcslen(g_proxy_texts[i]) + 1) * sizeof(WCHAR));
    if (*targets[i]) wcscpy(*targets[i], g_proxy_texts[i]);
  }
  return TRUE;
}

/* Lua: windows_proxy(proxy, exceptions, script) lets this process see other proxy settings than those of Windows.
 * @param L lua_State* Three optional texts of the settings. Without any the settings of Windows apply again.
 * @return int result Always 0.
 * @effect Changes no setting of the computer.
 * @error Raises for a text that is too long.
 */
static int windows_proxy(lua_State *L)
{
  int given = 0;
  for (int i = 0; i < 3; ++i) {
    const char *text = luaL_optstring(L, i + 1, "");
    luaL_argcheck(L, strlen(text) < 300, i + 1, "text too long");
    MultiByteToWideChar(CP_UTF8, 0, text, -1, g_proxy_texts[i], 300);
    if (*text) given = 1;
  }
  yaca_proxy_source(given ? (FARPROC)(void *)given_proxy : NULL);
  return 0;
}

/* Start a private HTTP fixture listener on IPv4 loopback only.
 * @param L lua_State* Optional test port or zero for an ephemeral port.
 * @return int result Bound port number.
 * @effect Reserves the fixture listener until cleanup.
 * @error Raises on an unavailable port or Winsock initialization failure.
 */
static int listen_local(lua_State *L)
{
  WSADATA data;
  if (!sockets_ready) {
    if (WSAStartup(MAKEWORD(2, 2), &data)) return luaL_error(L, "Winsock");
    sockets_ready = 1;
    for (int i = 0; i < 8; ++i) peers[i] = INVALID_SOCKET;
  }
  if (listener != INVALID_SOCKET) return luaL_error(L, "listener in use");
  listener = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in addr;
  memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  addr.sin_port = htons((u_short)luaL_optinteger(L, 1, 0));
  int size = sizeof(addr);
  if (bind(listener, (struct sockaddr *)&addr, size) || listen(listener, 6) ||
      getsockname(listener, (struct sockaddr *)&addr, &size)) return luaL_error(L, "loopback bind %d", WSAGetLastError());
  lua_pushinteger(L, ntohs(addr.sin_port));
  return 1;
}

/* Close the fixture listener, so that new connections are refused as after a lost network. Accepted peers stay open.
 * @param L lua_State* Unused Lua stack.
 * @return int result No values.
 * @effect Frees the port, which listen can take again.
 */
static int unlisten(lua_State *L)
{
  (void)L;
  if (listener != INVALID_SOCKET) closesocket(listener);
  listener = INVALID_SOCKET;
  return 0;
}

/* Accept one bounded HTTP request from a test child, or read the next one on a connection kept open.
 * @param L lua_State* Timeout in milliseconds and an optional peer slot whose connection must carry the request.
 * @return int result Peer slot, HTTP headers and body, or no values when no peer arrived or the kept peer closed.
 * @effect Reads up to 2 MiB, using finite timeouts.
 * @ownership Retains the accepted socket until reply or fixture teardown. Lua owns the receive buffer.
 * @error Raises on truncated input, an oversized request or excessive simultaneous test peers.
 */
static int request(lua_State *L)
{
  int ms = (int)luaL_optinteger(L, 1, 8000);
  int slot = (int)luaL_optinteger(L, 2, 0) - 1;
  int kept = slot >= 0;
  luaL_argcheck(L, !kept || (slot < 8 && peers[slot] != INVALID_SOCKET), 2, "unknown test peer");
  fd_set readset;
  FD_ZERO(&readset);
  FD_SET(kept ? peers[slot] : listener, &readset);
  struct timeval wait = {ms / 1000, (ms % 1000) * 1000};
  if (select(0, &readset, NULL, NULL, &wait) <= 0) return 0;
  if (!kept) slot = 0;
  while (!kept && slot < 8 && peers[slot] != INVALID_SOCKET) ++slot;
  if (slot >= 8) return luaL_error(L, "all test peers busy");
  SOCKET client = kept ? peers[slot] : accept(listener, NULL, NULL);
  if (client == INVALID_SOCKET) return luaL_error(L, "accept failed");
  peers[slot] = client;
  DWORD timeout = 8000;
  setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, (const char *)&timeout, sizeof(timeout));
  setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, (const char *)&timeout, sizeof(timeout));
  const int cap = 2 * 1024 * 1024;
  char *bytes = lua_newuserdatauv(L, cap + 1, 0);
  int size = 0, header = 0, length = 0;
  while (!header || size < header + length) {
    int n = recv(client, bytes + size, cap - size, 0);
    if (n <= 0 && kept && !size) return 0;
    if (n <= 0) return luaL_error(L, "truncated HTTP fixture request");
    size += n;
    bytes[size] = 0;
    if (!header) {
      char *end = strstr(bytes, "\r\n\r\n");
      if (end) {
        header = (int)(end - bytes) + 4;
        for (char *p = bytes; p && p < end; p = strchr(p + 1, '\n'))
          if (!strnicmp(p + 1, "Content-Length:", 15)) length = atoi(p + 16);
        if (length < 0 || length > cap - header) return luaL_error(L, "invalid fixture request size");
      }
    }
  }
  lua_pushinteger(L, slot + 1);
  lua_pushlstring(L, bytes, header);
  lua_pushlstring(L, bytes + header, length);
  return 3;
}

/* Send a scripted response or partial stream to one test client.
 * @param L lua_State* Peer slot, response bytes and optional keep-open flag.
 * @return int result True on success, false when a cancelled client has gone away.
 * @effect Transmits only the fixture's caller-supplied bytes to the accepted loopback socket.
 * @ownership Closes the socket after the final fragment.
 * @error Raises for an unknown slot or non-string response.
 */
static int respond(lua_State *L)
{
  int i = (int)luaL_checkinteger(L, 1) - 1;
  luaL_argcheck(L, i >= 0 && i < 8 && peers[i] != INVALID_SOCKET, 1, "unknown test peer");
  size_t n;
  const char *body = luaL_checklstring(L, 2, &n);
  while (n) {
    int sent = send(peers[i], body, (int)n, 0);
    if (sent <= 0) break;
    body += sent;
    n -= sent;
  }
  if (!lua_toboolean(L, 3)) { closesocket(peers[i]); peers[i] = INVALID_SOCKET; }
  lua_pushboolean(L, n == 0);
  return 1;
}

/* Encode a raw byte string for a PNG using the console host's static zlib.
 * @param L lua_State* Raw scanlines or a chunk name and payload, plus optional checksum flag.
 * @return int result Compressed bytes or integer CRC-32.
 * @error Raises when input is too large or compression fails.
 */
static int deflate_data(lua_State *L)
{
  size_t len;
  const unsigned char *input = (const unsigned char *)luaL_checklstring(L, 1, &len);
  if (lua_toboolean(L, 2)) { lua_pushinteger(L, crc32(0, input, len)); return 1; }
  uLongf bound = compressBound(len);
  unsigned char *out = lua_newuserdatauv(L, bound, 0);
  if (compress2(out, &bound, input, len, 9) != Z_OK) return luaL_error(L, "compression failed");
  lua_pushlstring(L, (const char *)out, bound);
  return 1;
}

/* Record a real logo paint in memory. A final screenshot cannot expose a background fill
 * that Windows displayed before copying the finished mark.
 * @param L lua_State* Visible owner-drawn static on the private display thread.
 * @return int result Two counts: complete bitmap transfers and other writes to the destination.
 * @effect Requests a client paint including background erasure, without moving the pointer.
 * @ownership Releases the recording DC, its metafile and the copied records before returning.
 * @error Rejects a foreign window or an incomplete GDI recording.
 */
static int mark_paint(lua_State *L)
{
  HWND window = (HWND)(INT_PTR)luaL_checkinteger(L, 1);
  RECT bounds;
  luaL_argcheck(L, private_desktop && owned(window) && GetWindowThreadProcessId(window, NULL) == GetCurrentThreadId()
      && IsWindowVisible(window) && GetClientRect(window, &bounds), 1, "expected a private visible logo");
  HDC dc = CreateEnhMetaFileW(NULL, NULL, NULL, NULL);
  if (!dc) return luaL_error(L, "cannot record logo paint");
  SendMessageW(window, WM_PRINT, (WPARAM)dc, PRF_CLIENT | PRF_ERASEBKGND);
  HENHMETAFILE recording = CloseEnhMetaFile(dc);
  if (!recording) return luaL_error(L, "cannot finish logo recording");
  UINT size = GetEnhMetaFileBits(recording, 0, NULL);
  BYTE *data = size ? malloc(size) : NULL;
  int ok = data && GetEnhMetaFileBits(recording, size, data) == size;
  DeleteEnhMetaFile(recording);
  int frames = 0, writes = 0;
  for (UINT pos = 0; ok && pos < size;) {
    if (size - pos < sizeof(EMR)) { ok = 0; break; }
    const EMR *record = (const EMR *)(data + pos);
    if (record->nSize < sizeof(EMR) || record->nSize > size - pos) { ok = 0; break; }
    switch (record->iType) {
    case EMR_SETDIBITSTODEVICE: {
      const EMRSETDIBITSTODEVICE *copy = (const EMRSETDIBITSTODEVICE *)record;
      if (record->nSize >= sizeof(*copy) && copy->cxSrc == bounds.right && copy->cySrc == bounds.bottom
          && copy->xDest == 0 && copy->yDest == 0) ++frames;
      else ++writes;
      break;
    }
    case EMR_STRETCHDIBITS: {
      const EMRSTRETCHDIBITS *copy = (const EMRSTRETCHDIBITS *)record;
      if (record->nSize >= sizeof(*copy) && copy->cxDest == bounds.right && copy->cyDest == bounds.bottom
          && copy->xDest == 0 && copy->yDest == 0) ++frames;
      else ++writes;
      break;
    }
    case EMR_BITBLT: case EMR_STRETCHBLT: case EMR_RECTANGLE:
    case EMR_FILLRGN: case EMR_POLYGON: case EMR_POLYGON16: case EMR_EXTTEXTOUTW:
      ++writes;
      break;
    }
    pos += record->nSize;
  }
  free(data);
  if (!ok) return luaL_error(L, "invalid logo recording");
  lua_pushinteger(L, frames);
  lua_pushinteger(L, writes);
  return 2;
}

/* Capture one owned window with PrintWindow in top-down RGB scanlines.
 * @param L lua_State* Test window handle and optional request to verify in-process document output.
 * @return int result Pixel width, height and PNG-ready RGB rows with filter byte zero.
 * @ownership Deletes the capture bitmap, releases both DCs and transfers a copied string to Lua.
 * @effect Requests a synchronous paint of the specified private program window.
 * @error Raises for an unrelated window, an invalid rectangle or failed capture.
 */
static int capture(lua_State *L)
{
  HWND window = (HWND)(INT_PTR)luaL_checkinteger(L, 1);
  int documents = lua_toboolean(L, 2);
  luaL_argcheck(L, owned(window), 1, "expected child window");
  RECT bounds;
  GetWindowRect(window, &bounds);
  int w = bounds.right - bounds.left, h = bounds.bottom - bounds.top;
  if (w <= 0 || h <= 0 || w > 5000 || h > 5000) return luaL_error(L, "invalid window size");
  unsigned char *rgb = lua_newuserdatauv(L, (3 * w + 1) * h, 0);
  BITMAPINFO info;
  ZeroMemory(&info, sizeof(info));
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = w;
  info.bmiHeader.biHeight = -h;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  HDC screen = GetDC(NULL);
  HDC dc = CreateCompatibleDC(screen);
  DWORD *pixels = NULL;
  HBITMAP bitmap = CreateDIBSection(screen, &info, DIB_RGB_COLORS, (void **)&pixels, NULL, 0);
  HGDIOBJ old = bitmap && dc ? SelectObject(dc, bitmap) : NULL;
  if (old) PrintWindow(window, dc, 0);
  BOOL ok = old && yaca_check_capture(window, dc, (const BYTE *)pixels, w, h, 4);
  if (ok && documents && !child && private_desktop && pid == GetCurrentProcessId())
    ok = yaca_capture_documents(window, bounds, dc, (const BYTE *)pixels, 4, 1) >= 0;
  if (ok) {
    unsigned char *line = rgb;
    for (int y = 0; y < h; ++y) {
      *line++ = 0;
      for (int x = 0; x < w; ++x) {
        DWORD pixel = *pixels++;
        *line++ = pixel >> 16;
        *line++ = pixel >> 8;
        *line++ = pixel;
      }
    }
  }
  if (old) SelectObject(dc, old);
  if (bitmap) DeleteObject(bitmap);
  if (dc) DeleteDC(dc);
  if (screen) ReleaseDC(NULL, screen);
  if (!ok) return luaL_error(L, "window capture failed");
  lua_pushinteger(L, w);
  lua_pushinteger(L, h);
  lua_pushlstring(L, (const char *)rgb, (3 * w + 1) * h);
  return 3;
}

/* Probe local and remote motion decisions without changing any Windows parameters.
 * @param L lua_State* Application preference, high contrast, remote flag and system preference.
 * @return int result One boolean, the same decision used by the native renderer.
 */
static int motion_policy(lua_State *L)
{
  lua_pushboolean(L, yaca_motion_allowed(lua_toboolean(L, 1), lua_toboolean(L, 2),
                                       lua_toboolean(L, 3), lua_toboolean(L, 4)));
  return 1;
}

/* Observe asynchronous audio submissions without recording output or accessing a microphone.
 * @param L lua_State* Empty argument stack.
 * @return int result Submitted cue count, last cue consumed by the engine, and elapsed microseconds.
 */
static int preview_writes(lua_State *L)
{
  lua_pushinteger(L, yaca_preview_writes());
  LONG us;
  lua_pushinteger(L, yaca_preview_consumed(&us));
  lua_pushinteger(L, us);
  return 3;
}

/* Inspect a notification waveform in the test host without accessing the desktop audio device.
 * @param L lua_State* Event name and volume percentage.
 * @return int result One binary string with the same WAVE data passed to PlaySoundW.
 * @error Raises for invalid arguments, an unknown event or a failed allocation.
 */
static int sound_wave(lua_State *L)
{
  const char *name = luaL_checkstring(L, 1);
  int volume = (int)luaL_checkinteger(L, 2);
  unsigned char *wave;
  size_t bytes = yaca_sound_wave(name, volume, &wave);
  luaL_argcheck(L, bytes != 0, 1, "unknown sound");
  if (!wave) return luaL_error(L, "cannot allocate sound");
  lua_pushlstring(L, (const char *)wave, bytes);
  free(wave);
  return 1;
}

/* End the text service program of the private desktop. Windows before 10 starts one for each desktop with an input window,
 * and it would stay in the session of the user together with that desktop.
 * @param window HWND Window on the private desktop.
 * @param unused LPARAM Not used.
 * @return BOOL result TRUE to go on with the next window.
 * @effect Terminates ctfmon.exe when it owns the window, no other program.
 */
static BOOL CALLBACK retire_text_service(HWND window, LPARAM unused)
{
  (void)unused;
  DWORD owner = 0;
  GetWindowThreadProcessId(window, &owner);
  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  PROCESSENTRY32W entry;
  entry.dwSize = sizeof(entry);
  for (BOOL more = snapshot != INVALID_HANDLE_VALUE && Process32FirstW(snapshot, &entry); more;
       more = Process32NextW(snapshot, &entry)) {
    if (entry.th32ProcessID != owner || lstrcmpiW(entry.szExeFile, L"ctfmon.exe")) continue;
    HANDLE process = OpenProcess(PROCESS_TERMINATE, FALSE, owner);
    if (process) {
      TerminateProcess(process, 0);
      CloseHandle(process);
    }
  }
  if (snapshot != INVALID_HANDLE_VALUE) CloseHandle(snapshot);
  return TRUE;
}

static HANDLE held_file = INVALID_HANDLE_VALUE;

/* Keep one file open without sharing it, as a scanner, a backup or an editor may do, or let it go again.
 * @param L lua_State* UTF-8 path of an existing file, or nothing to close the file held before.
 * @return int result No values.
 * @effect Closes the previous file in either case.
 * @error Raises when the file cannot be opened exclusively.
 */
static int hold(lua_State *L)
{
  if (held_file != INVALID_HANDLE_VALUE) CloseHandle(held_file);
  held_file = INVALID_HANDLE_VALUE;
  if (lua_isnoneornil(L, 1)) return 0;
  WCHAR *path = yaca_check_wide(L, 1);
  held_file = CreateFileW(path, GENERIC_READ, 0, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  DWORD code = GetLastError();
  free(path);
  if (held_file == INVALID_HANDLE_VALUE) return luaL_error(L, "cannot hold the file, error %d", (int)code);
  return 0;
}

/* Retire test-owned sockets and the fixture child after normal completion or a failed assertion.
 * @param L lua_State* Unused Lua stack.
 * @return int result No values.
 * @effect Waits for child termination, ends the text service of the private desktop, closes a held file and releases
 *         Winsock resources.
 */
static int finish(lua_State *L)
{
  (void)L;
  release_child();
  if (held_file != INVALID_HANDLE_VALUE) CloseHandle(held_file);
  held_file = INVALID_HANDLE_VALUE;
  if (private_desktop) EnumDesktopWindows(private_desktop, retire_text_service, 0);
  if (sockets_ready) {
    for (int i = 0; i < 8; ++i) if (peers[i] != INVALID_SOCKET) closesocket(peers[i]);
    if (listener != INVALID_SOCKET) closesocket(listener);
    listener = INVALID_SOCKET;
    WSACleanup();
    sockets_ready = 0;
  }
  return 0;
}

/* Opt the private automation host into physical coordinates when supported.
 * @param none No arguments.
 * @return BOOL result True after DPI virtualization is disabled.
 * @effect Aligns mouse message coordinates with the manifest-aware target process.
 */
typedef BOOL (WINAPI *test_dpi_fn)(void);

/* Exercise the pre-Vista uptime provider even on a machine with GetTickCount64.
 * @param L lua_State* No arguments required.
 * @return int result Two values, elapsed seconds and whether full boot time was available.
 */
static int legacy_uptime(lua_State *L)
{
  int complete;
  lua_pushinteger(L, (lua_Integer)yaca_legacy_uptime(&complete));
  lua_pushboolean(L, complete);
  return 2;
}

/* Decode an attachment without opening a desktop window.
 * @param L lua_State* Encoded image bytes.
 * @return int result Width and height, or no results for invalid input.
 * @ownership Frees the decoded bitmap before returning to Lua.
 */
static int picture_size(lua_State *L)
{
  size_t length;
  const char *encoded = luaL_checklstring(L, 1, &length);
  HBITMAP image = yaca_picture_data(encoded, (DWORD)length);
  if (!image) return 0;
  BITMAP size;
  int ok = GetObjectW(image, sizeof(size), &size);
  DeleteObject(image);
  if (!ok) return 0;
  lua_pushinteger(L, size.bmWidth);
  lua_pushinteger(L, size.bmHeight);
  return 2;
}

/* State of the HTTPS server of a test: certificate, key and listening socket. One server exists at a time. */
static mbedtls_entropy_context tls_entropy;
static mbedtls_ctr_drbg_context tls_random;
static mbedtls_pk_context tls_key;
static mbedtls_x509_crt tls_certificate;
static SOCKET tls_listener = INVALID_SOCKET;
static HANDLE tls_worker;
/* Requests that the server has read, and questions that reached the verdict of the test. */
static volatile LONG tls_requests, tls_questions;
static int tls_verdict;

/* Sends encrypted bytes of the test server.
 * @param context void* Socket.
 * @param bytes const_unsigned_char* Bytes to send.
 * @param size size_t Number of bytes.
 * @return int result Number of bytes sent, or a library error.
 */
static int tls_send(void *context, const unsigned char *bytes, size_t size)
{
  int sent = send((SOCKET)(UINT_PTR)context, (const char *)bytes, (int)size, 0);
  return sent < 0 ? MBEDTLS_ERR_NET_SEND_FAILED : sent;
}

/* Receives encrypted bytes for the test server.
 * @param context void* Socket.
 * @param bytes unsigned_char* Receives the bytes.
 * @param size size_t Room.
 * @return int result Number of bytes, 0 at the end, or a library error.
 */
static int tls_receive(void *context, unsigned char *bytes, size_t size)
{
  int got = recv((SOCKET)(UINT_PTR)context, (char *)bytes, (int)size, 0);
  return got < 0 ? MBEDTLS_ERR_NET_RECV_FAILED : got;
}

/* Answers one request on each connection until the listening socket is closed.
 * @param unused LPVOID Not used.
 * @return DWORD result Always 0.
 * @effect Uses TLS 1.2, whose code shares no state with the client in the same process.
 */
static DWORD WINAPI tls_serve_all(LPVOID unused)
{
  static const char reply[] = "HTTP/1.1 200 OK\r\nContent-Length: 6\r\nConnection: close\r\n\r\nsecure";
  (void)unused;
  for (;;) {
    SOCKET peer = accept(tls_listener, NULL, NULL);
    if (peer == INVALID_SOCKET) return 0;
    DWORD limit = 5000;
    setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, (const char *)&limit, sizeof(limit));
    mbedtls_ssl_context session;
    mbedtls_ssl_config config;
    unsigned char bytes[4096];
    mbedtls_ssl_init(&session);
    mbedtls_ssl_config_init(&config);
    mbedtls_ssl_config_defaults(&config, MBEDTLS_SSL_IS_SERVER, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT);
    mbedtls_ssl_conf_max_tls_version(&config, MBEDTLS_SSL_VERSION_TLS1_2);
    mbedtls_ssl_conf_rng(&config, mbedtls_ctr_drbg_random, &tls_random);
    mbedtls_ssl_conf_own_cert(&config, &tls_certificate, &tls_key);
    if (mbedtls_ssl_setup(&session, &config) == 0) {
      mbedtls_ssl_set_bio(&session, (void *)(UINT_PTR)peer, tls_send, tls_receive, NULL);
      if (mbedtls_ssl_handshake(&session) == 0 && mbedtls_ssl_read(&session, bytes, sizeof(bytes)) > 0) {
        InterlockedIncrement(&tls_requests);
        mbedtls_ssl_write(&session, (const unsigned char *)reply, sizeof(reply) - 1);
        mbedtls_ssl_close_notify(&session);
      }
    }
    mbedtls_ssl_free(&session);
    mbedtls_ssl_config_free(&config);
    shutdown(peer, SD_SEND);
    while (recv(peer, (char *)bytes, sizeof(bytes), 0) > 0) {}
    closesocket(peer);
  }
}

/* Lua: tls_stop() ends the HTTPS server of the test.
 * @param L lua_State* Unused Lua stack.
 * @return int result Number of requests it has read.
 * @effect Closes the port, joins the worker and releases the certificate.
 */
static int tls_stop(lua_State *L)
{
  if (tls_worker) {
    closesocket(tls_listener);
    WaitForSingleObject(tls_worker, 10000);
    CloseHandle(tls_worker);
    tls_worker = NULL;
    mbedtls_x509_crt_free(&tls_certificate);
    mbedtls_pk_free(&tls_key);
    mbedtls_ctr_drbg_free(&tls_random);
    mbedtls_entropy_free(&tls_entropy);
  }
  lua_pushinteger(L, tls_requests);
  tls_requests = 0;
  return 1;
}

/* Lua: tls_serve(name, from, to) starts an HTTPS server on the loopback address with a certificate signed by itself.
 * @param L lua_State* Host name in the certificate and its validity as two texts of 14 digits in UTC.
 * @return int result Port and the certificate in PEM form.
 * @effect Runs one worker thread until tls_stop.
 * @error Raises when the certificate or the socket cannot be made.
 */
static int tls_serve(lua_State *L)
{
  const char *name = luaL_checkstring(L, 1), *from = luaL_checkstring(L, 2), *to = luaL_checkstring(L, 3);
  mbedtls_x509write_cert draft;
  mbedtls_x509_san_list names;
  unsigned char serial = 7, pem[2048];
  struct sockaddr_in address;
  int size = sizeof(address), code;
  WSADATA data;
  luaL_argcheck(L, !tls_worker, 1, "a server is running");
  if (WSAStartup(MAKEWORD(2, 2), &data)) return luaL_error(L, "Winsock");
  mbedtls_entropy_init(&tls_entropy);
  mbedtls_ctr_drbg_init(&tls_random);
  mbedtls_pk_init(&tls_key);
  mbedtls_x509_crt_init(&tls_certificate);
  mbedtls_x509write_crt_init(&draft);
  memset(&names, 0, sizeof(names));
  names.node.type = MBEDTLS_X509_SAN_DNS_NAME;
  names.node.san.unstructured_name.p = (unsigned char *)name;
  names.node.san.unstructured_name.len = strlen(name);
  code = mbedtls_ctr_drbg_seed(&tls_random, mbedtls_entropy_func, &tls_entropy, NULL, 0);
  if (!code) code = mbedtls_pk_setup(&tls_key, mbedtls_pk_info_from_type(MBEDTLS_PK_ECKEY));
  if (!code) code = mbedtls_ecp_gen_key(MBEDTLS_ECP_DP_SECP256R1, mbedtls_pk_ec(tls_key), mbedtls_ctr_drbg_random, &tls_random);
  mbedtls_x509write_crt_set_version(&draft, MBEDTLS_X509_CRT_VERSION_3);
  mbedtls_x509write_crt_set_md_alg(&draft, MBEDTLS_MD_SHA256);
  mbedtls_x509write_crt_set_subject_key(&draft, &tls_key);
  mbedtls_x509write_crt_set_issuer_key(&draft, &tls_key);
  if (!code) code = mbedtls_x509write_crt_set_serial_raw(&draft, &serial, 1);
  if (!code) code = mbedtls_x509write_crt_set_validity(&draft, from, to);
  if (!code) code = mbedtls_x509write_crt_set_subject_name(&draft, "CN=yaca test");
  if (!code) code = mbedtls_x509write_crt_set_issuer_name(&draft, "CN=yaca test");
  if (!code) code = mbedtls_x509write_crt_set_basic_constraints(&draft, 1, -1);
  if (!code) code = mbedtls_x509write_crt_set_subject_alternative_name(&draft, &names);
  if (!code) code = mbedtls_x509write_crt_pem(&draft, pem, sizeof(pem), mbedtls_ctr_drbg_random, &tls_random);
  mbedtls_x509write_crt_free(&draft);
  if (!code) code = mbedtls_x509_crt_parse(&tls_certificate, pem, strlen((char *)pem) + 1);
  if (code) return luaL_error(L, "test certificate %d", code);
  memset(&address, 0, sizeof(address));
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  tls_listener = socket(AF_INET, SOCK_STREAM, 0);
  if (bind(tls_listener, (struct sockaddr *)&address, size) || listen(tls_listener, 4) ||
      getsockname(tls_listener, (struct sockaddr *)&address, &size)) return luaL_error(L, "loopback bind %d", WSAGetLastError());
  tls_requests = 0;
  tls_worker = CreateThread(NULL, 0, tls_serve_all, NULL, 0, NULL);
  lua_pushinteger(L, ntohs(address.sin_port));
  lua_pushstring(L, (char *)pem);
  return 2;
}

/* Stands in for the judgement of Windows.
 * @param chain const_mbedtls_x509_crt* Certificates of a server.
 * @return int result Verdict chosen by the test.
 */
static int given_verdict(const mbedtls_x509_crt *chain)
{
  InterlockedIncrement(&tls_questions);
  return chain && chain->raw.len && tls_verdict;
}

/* Lua: authorities(pem, verdict) replaces the built-in list of authorities and the judgement of Windows.
 * @param L lua_State* Optional PEM text, empty for no authority, and optional boolean verdict. Without a verdict Windows
 * judges, without a text the built-in list applies.
 * @return int result Number of questions to the verdict since the last call.
 * @effect Applies to every later connection of this process.
 */
static int authorities(lua_State *L)
{
  tls_verdict = lua_toboolean(L, 2);
  yaca_net_authorities(luaL_optstring(L, 1, NULL), lua_isnoneornil(L, 2) ? NULL : (FARPROC)(void *)given_verdict);
  lua_pushinteger(L, InterlockedExchange(&tls_questions, 0));
  return 1;
}

/* Lua: crash() reads an address that is never valid.
 * @param L lua_State* No arguments.
 * @return int result Never reached.
 * @effect Ends the process the way a faulty program does.
 */
static int crash(lua_State *L)
{
  lua_pushinteger(L, *(volatile int *)(UINT_PTR)lua_gettop(L));
  return 1;
}

/* Register the private GUI and loopback driver in the development host.
 * @param L lua_State* Lua module stack.
 * @return int result One test module table, absent from the distributable.
 * @effect Publishes only restricted operations on a child launched by this driver.
 */
int luaopen_yaca_test(lua_State *L)
{
  test_dpi_fn aware = (test_dpi_fn)(void *)GetProcAddress(GetModuleHandleW(L"user32.dll"), "SetProcessDPIAware");
  if (aware) aware();
  static const luaL_Reg methods[] = {
    {"isolate", isolate}, {"crash", crash},
    {"legacy_uptime", legacy_uptime}, {"picture_size", picture_size},
    {"mark_paint", mark_paint},
    {"paste_sample", paste_sample},
    {"private_paste", private_paste},
    {"observe_self", observe_self},
    {"sound_wave", sound_wave},
    {"preview_writes", preview_writes},
    {"motion_policy", motion_policy},
    {"start", start}, {"follow", follow}, {"wait", wait_child}, {"find", find_control}, {"op", operate}, {"finish", finish}, {"hold", hold},
    {"listen", listen_local}, {"unlisten", unlisten}, {"request", request}, {"respond", respond}, {"capture", capture},
    {"deflate", deflate_data}, {"windows_proxy", windows_proxy},
    {"tls_serve", tls_serve}, {"tls_stop", tls_stop}, {"authorities", authorities}, {NULL, NULL}
  };
  luaL_newlib(L, methods);
  return 1;
}
