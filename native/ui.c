/*
Author: WaterRun
Date: 2026-12-10
File: ui.c
Description: Thin Win32 user interface binding for Lua: top-level windows, dialogs, standard controls, a RichEdit transcript, menus, message boxes, a folder picker and window capture. Layout and behaviour live in Lua; this file only creates, moves and reports.
*/

#include "yaca.h"

#include <commctrl.h>
#include <richedit.h>
#include <shlobj.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define UI_MAX_HANDLES 1024
#define UI_FIRST_ID 100

/* @enum ui_kind Control categories that need kind-specific behaviour.
 * @field UI_WINDOW int Resizable top-level main window.
 * @field UI_DIALOG int Fixed-size owned top-level dialog window.
 * @field UI_BUTTON int Push button.
 * @field UI_LABEL int Static text.
 * @field UI_EDIT int Single-line edit box.
 * @field UI_INPUT int Multi-line chat input that reports Enter as submit.
 * @field UI_MULTILINE int Multi-line edit box with scroll bars.
 * @field UI_RICH int Read-only RichEdit transcript.
 * @field UI_COMBO int Drop-down list.
 * @field UI_CHECK int Check box.
 * @field UI_STATUS int Status bar.
 * @field UI_GROUP int Group box frame.
 */
typedef enum ui_kind {
  UI_WINDOW,
  UI_DIALOG,
  UI_BUTTON,
  UI_LABEL,
  UI_EDIT,
  UI_INPUT,
  UI_MULTILINE,
  UI_RICH,
  UI_COMBO,
  UI_CHECK,
  UI_STATUS,
  UI_GROUP
} ui_kind;

/* @struct ui_handle Registry entry mapping a Lua handle id to its window.
 * @field window HWND Window handle, or NULL for a free slot.
 * @field kind int One of the ui_kind values.
 * @field min_width int Minimum outer width in pixels for top-level windows.
 * @field min_height int Minimum outer height in pixels for top-level windows.
 */
typedef struct ui_handle {
  HWND window;
  int kind;
  int min_width;
  int min_height;
} ui_handle;

/* GDI and common-control entry points are resolved at run time. luainstaller's
 * static-runtime check accepts only a small set of system DLL imports, and
 * gdi32/comctl32 exist on every Windows version, so nothing is lost. */

/* GetDeviceCaps from gdi32.
 * @param dc HDC Device context.
 * @param index int Capability index.
 * @return int result Capability value.
 */
typedef int (WINAPI *get_device_caps_fn)(HDC dc, int index);
/* CreateFontIndirectW from gdi32.
 * @param font const_LOGFONTW* Logical font description.
 * @return HFONT result New font, or NULL.
 */
typedef HFONT (WINAPI *create_font_fn)(const LOGFONTW *font);
/* EnumFontFamiliesExW from gdi32.
 * @param dc HDC Device context.
 * @param font LPLOGFONTW Enumeration filter.
 * @param proc FONTENUMPROCW Callback.
 * @param parameter LPARAM Callback data.
 * @param flags DWORD Reserved, zero.
 * @return int result Last callback result.
 */
typedef int (WINAPI *enum_fonts_fn)(HDC dc, LPLOGFONTW font, FONTENUMPROCW proc, LPARAM parameter, DWORD flags);
/* CreateCompatibleDC from gdi32.
 * @param dc HDC Reference device context.
 * @return HDC result Memory device context, or NULL.
 */
typedef HDC (WINAPI *create_dc_fn)(HDC dc);
/* CreateDIBSection from gdi32.
 * @param dc HDC Reference device context.
 * @param info const_BITMAPINFO* Bitmap format.
 * @param usage UINT Color table usage.
 * @param bits void** Receives the pixel pointer.
 * @param section HANDLE File mapping, or NULL.
 * @param offset DWORD Offset into the mapping.
 * @return HBITMAP result New bitmap, or NULL.
 */
typedef HBITMAP (WINAPI *create_dib_fn)(HDC dc, const BITMAPINFO *info, UINT usage, void **bits, HANDLE section, DWORD offset);
/* SelectObject from gdi32.
 * @param dc HDC Device context.
 * @param object HGDIOBJ Object to select.
 * @return HGDIOBJ result Previously selected object.
 */
typedef HGDIOBJ (WINAPI *select_object_fn)(HDC dc, HGDIOBJ object);
/* BitBlt from gdi32.
 * @param target HDC Destination context.
 * @param x int Destination left.
 * @param y int Destination top.
 * @param width int Width in pixels.
 * @param height int Height in pixels.
 * @param source HDC Source context.
 * @param source_x int Source left.
 * @param source_y int Source top.
 * @param rop DWORD Raster operation.
 * @return BOOL result Non-zero on success.
 */
typedef BOOL (WINAPI *bit_blt_fn)(HDC target, int x, int y, int width, int height, HDC source, int source_x, int source_y, DWORD rop);
/* GdiFlush from gdi32.
 * @param none No arguments.
 * @return BOOL result Non-zero when the batch was flushed.
 */
typedef BOOL (WINAPI *gdi_flush_fn)(void);
/* DeleteObject from gdi32.
 * @param object HGDIOBJ Object to delete.
 * @return BOOL result Non-zero on success.
 */
typedef BOOL (WINAPI *delete_object_fn)(HGDIOBJ object);
/* DeleteDC from gdi32.
 * @param dc HDC Memory device context.
 * @return BOOL result Non-zero on success.
 */
typedef BOOL (WINAPI *delete_dc_fn)(HDC dc);
/* InitCommonControlsEx from comctl32.
 * @param controls const_INITCOMMONCONTROLSEX* Control classes to register.
 * @return BOOL result Non-zero on success.
 */
typedef BOOL (WINAPI *init_controls_fn)(const INITCOMMONCONTROLSEX *controls);

/* @struct gdi_api Run-time resolved GDI and common-control functions.
 * @field get_device_caps get_device_caps_fn GetDeviceCaps.
 * @field create_font create_font_fn CreateFontIndirectW.
 * @field enum_fonts enum_fonts_fn EnumFontFamiliesExW.
 * @field create_dc create_dc_fn CreateCompatibleDC.
 * @field create_dib create_dib_fn CreateDIBSection.
 * @field select_object select_object_fn SelectObject.
 * @field bit_blt bit_blt_fn BitBlt.
 * @field gdi_flush gdi_flush_fn GdiFlush.
 * @field delete_object delete_object_fn DeleteObject.
 * @field delete_dc delete_dc_fn DeleteDC.
 * @field init_controls init_controls_fn InitCommonControlsEx.
 */
typedef struct gdi_api {
  get_device_caps_fn get_device_caps;
  create_font_fn create_font;
  enum_fonts_fn enum_fonts;
  create_dc_fn create_dc;
  create_dib_fn create_dib;
  select_object_fn select_object;
  bit_blt_fn bit_blt;
  gdi_flush_fn gdi_flush;
  delete_object_fn delete_object;
  delete_dc_fn delete_dc;
  init_controls_fn init_controls;
} gdi_api;

static gdi_api g_gdi;

/* Resolves the GDI and common-control functions once.
 * @param none No arguments.
 * @return int result 1 when every function was found, 0 otherwise.
 * @effect Loads gdi32.dll and comctl32.dll into the process.
 */
static int load_gdi(void)
{
  HMODULE gdi, controls;
  if (g_gdi.init_controls != NULL) return 1;
  gdi = LoadLibraryW(L"gdi32.dll");
  controls = LoadLibraryW(L"comctl32.dll");
  if (gdi == NULL || controls == NULL) goto failed;
  g_gdi.get_device_caps = (get_device_caps_fn)(void *)GetProcAddress(gdi, "GetDeviceCaps");
  g_gdi.create_font = (create_font_fn)(void *)GetProcAddress(gdi, "CreateFontIndirectW");
  g_gdi.enum_fonts = (enum_fonts_fn)(void *)GetProcAddress(gdi, "EnumFontFamiliesExW");
  g_gdi.create_dc = (create_dc_fn)(void *)GetProcAddress(gdi, "CreateCompatibleDC");
  g_gdi.create_dib = (create_dib_fn)(void *)GetProcAddress(gdi, "CreateDIBSection");
  g_gdi.select_object = (select_object_fn)(void *)GetProcAddress(gdi, "SelectObject");
  g_gdi.bit_blt = (bit_blt_fn)(void *)GetProcAddress(gdi, "BitBlt");
  g_gdi.gdi_flush = (gdi_flush_fn)(void *)GetProcAddress(gdi, "GdiFlush");
  g_gdi.delete_object = (delete_object_fn)(void *)GetProcAddress(gdi, "DeleteObject");
  g_gdi.delete_dc = (delete_dc_fn)(void *)GetProcAddress(gdi, "DeleteDC");
  g_gdi.init_controls = (init_controls_fn)(void *)GetProcAddress(controls, "InitCommonControlsEx");
  if (g_gdi.get_device_caps && g_gdi.create_font && g_gdi.enum_fonts && g_gdi.create_dc
         && g_gdi.create_dib && g_gdi.select_object && g_gdi.bit_blt && g_gdi.gdi_flush
         && g_gdi.delete_object && g_gdi.delete_dc && g_gdi.init_controls) return 1;
failed:
  memset(&g_gdi, 0, sizeof(g_gdi));
  if (controls != NULL) FreeLibrary(controls);
  if (gdi != NULL) FreeLibrary(gdi);
  return 0;
}

static ui_handle g_handles[UI_MAX_HANDLES];
static int g_ui_ready;
static int g_dpi = 96;
static HFONT g_font_ui;
static HFONT g_font_mono;
static LOGFONTW g_logfont_ui;
static WCHAR g_mono_face[LF_FACESIZE];
static const WCHAR *g_rich_class = L"RichEdit20W";
static WNDPROC g_edit_proc;
static HWND g_active_top;

/* Finds the registry id of a window.
 * @param window HWND Window to look up.
 * @return int result Handle id, or 0 when the window is not registered.
 */
static int handle_id(HWND window)
{
  int index;
  if (window == NULL) return 0;
  for (index = UI_FIRST_ID; index < UI_MAX_HANDLES; index++) {
    if (g_handles[index].window == window) return index;
  }
  return 0;
}

/* Reads a required handle id argument and returns its registry entry.
 * @param L lua_State* Lua state holding the id.
 * @param index int Stack index of the id.
 * @return ui_handle* result Live registry entry.
 * @error Raises a Lua error for an unknown or destroyed handle.
 */
static ui_handle *check_handle(lua_State *L, int index)
{
  lua_Integer id = luaL_checkinteger(L, index);
  if (id < UI_FIRST_ID || id >= UI_MAX_HANDLES || g_handles[id].window == NULL) {
    luaL_argerror(L, index, "unknown window handle");
  }
  return &g_handles[id];
}

/* Scales a 96-DPI design value to the current DPI.
 * @param value int Length in device-independent pixels.
 * @return int result Length in physical pixels.
 */
static int scale(int value)
{
  return MulDiv(value, g_dpi, 96);
}

/* Records which font families exist so the monospace face can fall back gracefully.
 * @param font const_LOGFONTW* Enumerated logical font.
 * @param metric const_TEXTMETRICW* Enumerated metrics (unused).
 * @param type DWORD Font type flags (unused).
 * @param parameter LPARAM Pointer to an int set to 1 when the family exists.
 * @return int result 0 to stop enumeration after the first match.
 */
static int CALLBACK font_exists_proc(const LOGFONTW *font, const TEXTMETRICW *metric, DWORD type, LPARAM parameter)
{
  (void)font;
  (void)metric;
  (void)type;
  *(int *)parameter = 1;
  return 0;
}

/* Tests whether a font family is installed.
 * @param face const_WCHAR* Font family name.
 * @return int result 1 when installed, 0 otherwise.
 */
static int font_exists(const WCHAR *face)
{
  LOGFONTW query;
  HDC screen = GetDC(NULL);
  int found = 0;
  memset(&query, 0, sizeof(query));
  query.lfCharSet = DEFAULT_CHARSET;
  wcsncpy(query.lfFaceName, face, LF_FACESIZE - 1);
  g_gdi.enum_fonts(screen, &query, (FONTENUMPROCW)font_exists_proc, (LPARAM)&found, 0);
  ReleaseDC(NULL, screen);
  return found;
}

/* Creates the shared UI and monospace fonts from the system message or icon title font.
 * @param none No arguments.
 * @return void result Sets g_font_ui, g_font_mono, g_logfont_ui and g_mono_face.
 */
static void create_fonts(void)
{
  NONCLIENTMETRICSW metrics;
  LOGFONTW mono;
  static const WCHAR *mono_faces[] = {L"Consolas", L"Lucida Console", L"Courier New"};
  size_t index;
  memset(&metrics, 0, sizeof(metrics));
  /* WINVER=0x0501 selects the layout ending at lfMessageFont, also accepted on later systems. */
  metrics.cbSize = sizeof(metrics);
  if (!SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, metrics.cbSize, &metrics, 0)) {
    SystemParametersInfoW(SPI_GETICONTITLELOGFONT, sizeof(metrics.lfMessageFont),
                          &metrics.lfMessageFont, 0);
  }
  g_logfont_ui = metrics.lfMessageFont;
  if (g_logfont_ui.lfHeight == 0) g_logfont_ui.lfHeight = -MulDiv(9, g_dpi, 72);
  g_font_ui = g_gdi.create_font(&g_logfont_ui);
  wcscpy(g_mono_face, L"Courier New");
  for (index = 0; index < sizeof(mono_faces) / sizeof(mono_faces[0]); index++) {
    if (font_exists(mono_faces[index])) {
      wcscpy(g_mono_face, mono_faces[index]);
      break;
    }
  }
  mono = g_logfont_ui;
  mono.lfPitchAndFamily = FIXED_PITCH | FF_MODERN;
  wcscpy(mono.lfFaceName, g_mono_face);
  g_font_mono = g_gdi.create_font(&mono);
}

/* Subclass procedure for the chat input: Enter submits, Shift+Enter inserts a line, Ctrl+A selects all.
 * @param window HWND Input edit control.
 * @param message UINT Window message identifier.
 * @param wparam WPARAM Message-specific value; the virtual key or character.
 * @param lparam LPARAM Message-specific value.
 * @return LRESULT result Zero for swallowed keys, otherwise the original edit procedure result.
 */
static LRESULT CALLBACK input_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  int shift = GetKeyState(VK_SHIFT) < 0;
  int control = GetKeyState(VK_CONTROL) < 0;
  if (message == WM_KEYDOWN && wparam == VK_RETURN && !shift && !control) {
    yaca_event_push("ui", handle_id(window), "submit", 0, NULL, 0);
    return 0;
  }
  if (message == WM_CHAR && (wparam == L'\r' || wparam == L'\n') && !shift) return 0;
  if (message == WM_KEYDOWN && wparam == VK_ESCAPE) {
    yaca_event_push("ui", handle_id(window), "escape", 0, NULL, 0);
    return 0;
  }
  if (message == WM_KEYDOWN && control && wparam == 'A') {
    SendMessageW(window, EM_SETSEL, 0, -1);
    return 0;
  }
  if (message == WM_CHAR && control && wparam == 1) return 0; /* Ctrl+A beep suppression */
  return CallWindowProcW(g_edit_proc, window, message, wparam, lparam);
}

/* Window procedure for yaca top-level windows and dialogs; forwards user actions to the event queue.
 * @param window HWND Top-level window receiving the message.
 * @param message UINT Window message identifier.
 * @param wparam WPARAM Message-specific value.
 * @param lparam LPARAM Message-specific value.
 * @return LRESULT result Message-specific result.
 */
static LRESULT CALLBACK top_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  int id = handle_id(window);
  switch (message) {
  case WM_COMMAND: {
    int control = LOWORD(wparam);
    int code = HIWORD(wparam);
    if (lparam != 0) {
      if (code == BN_CLICKED) yaca_event_push("ui", control, "click", 0, NULL, 0);
      else if (code == CBN_SELCHANGE) yaca_event_push("ui", control, "select", 0, NULL, 0);
      else if (code == EN_CHANGE) yaca_event_push("ui", control, "change", 0, NULL, 0);
    } else if (control == IDOK || control == IDCANCEL) {
      yaca_event_push("ui", id, control == IDOK ? "ok" : "cancel", 0, NULL, 0);
    } else {
      yaca_event_push("ui", id, "menu", control, NULL, 0);
    }
    return 0;
  }
  case WM_SIZE:
    if (wparam != SIZE_MINIMIZED) {
      yaca_event_push("ui", id, "resize", (long long)LOWORD(lparam) * 65536 + HIWORD(lparam), NULL, 0);
    }
    return 0;
  case WM_GETMINMAXINFO:
    if (id != 0) {
      MINMAXINFO *info = (MINMAXINFO *)lparam;
      if (g_handles[id].min_width > 0) info->ptMinTrackSize.x = g_handles[id].min_width;
      if (g_handles[id].min_height > 0) info->ptMinTrackSize.y = g_handles[id].min_height;
    }
    return 0;
  case WM_ACTIVATE:
    if (LOWORD(wparam) != WA_INACTIVE) g_active_top = window;
    break;
  case WM_CLOSE:
    yaca_event_push("ui", id, "close", 0, NULL, 0);
    return 0;
  case WM_DESTROY:
    if (g_active_top == window) g_active_top = NULL;
    break;
  default:
    break;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

/* Lua: ui_init() prepares fonts, window classes, common controls and RichEdit.
 * @param L lua_State* Lua state receiving the result.
 * @return int result 1 value: table with dpi, ui_font, mono_font, rich_class and line height in pixels.
 * @effect Loads msftedit.dll or riched20.dll and initializes OLE for shell dialogs.
 * @error Raises if required entry points or RichEdit are unavailable or the window class cannot be registered.
 */
static int l_ui_init(lua_State *L)
{
  if (!g_ui_ready) {
    INITCOMMONCONTROLSEX controls;
    WNDCLASSEXW window_class;
    HDC screen;
    if (!load_gdi()) return luaL_error(L, "cannot load gdi32.dll or comctl32.dll");
    screen = GetDC(NULL);
    g_dpi = g_gdi.get_device_caps(screen, LOGPIXELSY);
    ReleaseDC(NULL, screen);
    if (g_dpi <= 0) g_dpi = 96;
    controls.dwSize = sizeof(controls);
    controls.dwICC = ICC_BAR_CLASSES | ICC_STANDARD_CLASSES;
    if (!g_gdi.init_controls(&controls)) {
      controls.dwICC = ICC_BAR_CLASSES;
      g_gdi.init_controls(&controls);
    }
    memset(&window_class, 0, sizeof(window_class));
    window_class.cbSize = sizeof(window_class);
    window_class.lpfnWndProc = top_proc;
    window_class.hInstance = GetModuleHandleW(NULL);
    window_class.hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW);
    window_class.hbrBackground = (HBRUSH)(COLOR_BTNFACE + 1);
    window_class.lpszClassName = L"YacaWindow";
    /* Icon resource 1 is the logo; the stock icon is only a fallback. */
    window_class.hIcon = LoadIconW(GetModuleHandleW(NULL), MAKEINTRESOURCEW(1));
    if (window_class.hIcon == NULL) window_class.hIcon = LoadIconW(NULL, (LPCWSTR)IDI_APPLICATION);
    if (!RegisterClassExW(&window_class) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS)
      return luaL_error(L, "cannot register yaca window class (Windows error %d)", (int)GetLastError());
    if (LoadLibraryW(L"msftedit.dll") != NULL) g_rich_class = L"RICHEDIT50W";
    else if (LoadLibraryW(L"riched20.dll") == NULL) return luaL_error(L, "cannot load RichEdit");
    OleInitialize(NULL);
    create_fonts();
    g_ui_ready = 1;
  }
  lua_createtable(L, 0, 5);
  lua_pushinteger(L, g_dpi);
  lua_setfield(L, -2, "dpi");
  yaca_push_wide(L, g_logfont_ui.lfFaceName, -1);
  lua_setfield(L, -2, "ui_font");
  yaca_push_wide(L, g_mono_face, -1);
  lua_setfield(L, -2, "mono_font");
  yaca_push_wide(L, g_rich_class, -1);
  lua_setfield(L, -2, "rich_class");
  lua_pushinteger(L, g_logfont_ui.lfHeight < 0 ? -g_logfont_ui.lfHeight : g_logfont_ui.lfHeight);
  lua_setfield(L, -2, "font_px");
  return 1;
}

/* Reads an optional boolean field from the options table at stack index 3.
 * @param L lua_State* Lua state holding the options table.
 * @param name const_char* Field name.
 * @return int result 1 when the field is truthy, 0 otherwise.
 */
static int option_flag(lua_State *L, const char *name)
{
  int value;
  if (lua_type(L, 3) != LUA_TTABLE) return 0;
  lua_getfield(L, 3, name);
  value = lua_toboolean(L, -1);
  lua_pop(L, 1);
  return value;
}

/* Reads an optional integer field from the options table at stack index 3.
 * @param L lua_State* Lua state holding the options table.
 * @param name const_char* Field name.
 * @param fallback int Value when the field is absent.
 * @return int result Field value or fallback.
 */
static int option_int(lua_State *L, const char *name, int fallback)
{
  int value = fallback;
  if (lua_type(L, 3) != LUA_TTABLE) return fallback;
  lua_getfield(L, 3, name);
  if (lua_isinteger(L, -1)) value = (int)lua_tointeger(L, -1);
  lua_pop(L, 1);
  return value;
}

/* Reads the optional "text" field from the options table as UTF-16.
 * @param L lua_State* Lua state holding the options table at index 3.
 * @return WCHAR*|NULL result UTF-16 text, empty when absent, or NULL if allocation fails.
 * @ownership The caller frees the returned buffer.
 */
static WCHAR *option_text(lua_State *L)
{
  WCHAR *text = NULL;
  if (lua_type(L, 3) == LUA_TTABLE) {
    size_t length = 0;
    const char *value;
    lua_getfield(L, 3, "text");
    value = lua_tolstring(L, -1, &length);
    if (value != NULL) text = yaca_wide(value, length);
    lua_pop(L, 1);
  }
  if (text == NULL) text = yaca_wide("", 0);
  return text;
}

/* Lua: ui_create(kind, parent_id, options) creates a hidden top-level window or a visible child.
 * @param L lua_State* Lua state holding the kind name, parent id (0 for none) and options table.
 * @return int result 1 value: the new handle id.
 * @error Raises a Lua error for an unknown kind, a full registry or a failed creation.
 */
static int l_ui_create(lua_State *L)
{
  const char *kind_name = luaL_checkstring(L, 1);
  lua_Integer parent_id = luaL_optinteger(L, 2, 0);
  HWND parent = NULL;
  HWND window = NULL;
  WCHAR *text;
  int id, kind;
  DWORD style = WS_CHILD | WS_VISIBLE, extended = 0;
  const WCHAR *class_name = NULL;
  for (id = UI_FIRST_ID; id < UI_MAX_HANDLES && g_handles[id].window != NULL; id++) {
  }
  if (id >= UI_MAX_HANDLES) return luaL_error(L, "too many windows");
  if (parent_id != 0) parent = check_handle(L, 2)->window;
  if (strcmp(kind_name, "window") == 0) kind = UI_WINDOW;
  else if (strcmp(kind_name, "dialog") == 0) kind = UI_DIALOG;
  else if (strcmp(kind_name, "button") == 0) kind = UI_BUTTON;
  else if (strcmp(kind_name, "label") == 0) kind = UI_LABEL;
  else if (strcmp(kind_name, "edit") == 0) kind = UI_EDIT;
  else if (strcmp(kind_name, "input") == 0) kind = UI_INPUT;
  else if (strcmp(kind_name, "multiline") == 0) kind = UI_MULTILINE;
  else if (strcmp(kind_name, "rich") == 0) kind = UI_RICH;
  else if (strcmp(kind_name, "combo") == 0) kind = UI_COMBO;
  else if (strcmp(kind_name, "check") == 0) kind = UI_CHECK;
  else if (strcmp(kind_name, "status") == 0) kind = UI_STATUS;
  else if (strcmp(kind_name, "group") == 0) kind = UI_GROUP;
  else return luaL_argerror(L, 1, "unknown control kind");
  if (kind != UI_WINDOW && kind != UI_DIALOG && parent == NULL) return luaL_argerror(L, 2, "controls need a parent");
  text = option_text(L);
  switch (kind) {
  case UI_WINDOW:
  case UI_DIALOG: {
    int width = scale(option_int(L, "width", 640));
    int height = scale(option_int(L, "height", 480));
    int x = CW_USEDEFAULT, y = CW_USEDEFAULT;
    RECT frame = {0, 0, 0, 0};
    style = kind == UI_WINDOW ? WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN
                              : WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_CLIPCHILDREN;
    extended = kind == UI_DIALOG ? WS_EX_DLGMODALFRAME : 0;
    frame.right = width;
    frame.bottom = height;
    AdjustWindowRectEx(&frame, style, FALSE, extended);
    width = frame.right - frame.left;
    height = frame.bottom - frame.top;
    if (kind == UI_DIALOG && parent != NULL) {
      RECT owner;
      GetWindowRect(parent, &owner);
      x = owner.left + ((owner.right - owner.left) - width) / 2;
      y = owner.top + ((owner.bottom - owner.top) - height) / 2;
      if (x < 0) x = 0;
      if (y < 0) y = 0;
    }
    window = CreateWindowExW(extended, L"YacaWindow", text, style, x, y, width, height,
                             parent, NULL, GetModuleHandleW(NULL), NULL);
    if (window != NULL) {
      g_handles[id].min_width = scale(option_int(L, "min_width", 0));
      g_handles[id].min_height = scale(option_int(L, "min_height", 0));
      if (g_handles[id].min_width > 0 || g_handles[id].min_height > 0) {
        frame.left = frame.top = 0;
        frame.right = g_handles[id].min_width;
        frame.bottom = g_handles[id].min_height;
        AdjustWindowRectEx(&frame, style, FALSE, extended);
        g_handles[id].min_width = frame.right - frame.left;
        g_handles[id].min_height = frame.bottom - frame.top;
      }
    }
    break;
  }
  case UI_BUTTON:
    class_name = L"BUTTON";
    style |= WS_TABSTOP | (option_flag(L, "default") ? BS_DEFPUSHBUTTON : BS_PUSHBUTTON);
    break;
  case UI_LABEL:
    class_name = L"STATIC";
    style |= SS_LEFT | SS_NOPREFIX | (option_flag(L, "ellipsis") ? SS_PATHELLIPSIS : 0);
    break;
  case UI_EDIT:
    class_name = L"EDIT";
    extended = WS_EX_CLIENTEDGE;
    style |= WS_TABSTOP | ES_AUTOHSCROLL | (option_flag(L, "password") ? ES_PASSWORD : 0)
             | (option_flag(L, "readonly") ? ES_READONLY : 0);
    break;
  case UI_INPUT:
  case UI_MULTILINE:
    class_name = L"EDIT";
    extended = WS_EX_CLIENTEDGE;
    style |= WS_TABSTOP | WS_VSCROLL | ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN
             | (option_flag(L, "readonly") ? ES_READONLY : 0);
    break;
  case UI_RICH:
    class_name = g_rich_class;
    extended = WS_EX_CLIENTEDGE;
    style |= WS_TABSTOP | WS_VSCROLL | ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL | ES_NOHIDESEL;
    break;
  case UI_COMBO:
    class_name = L"COMBOBOX";
    style |= WS_TABSTOP | WS_VSCROLL | CBS_DROPDOWNLIST;
    break;
  case UI_CHECK:
    class_name = L"BUTTON";
    style |= WS_TABSTOP | BS_AUTOCHECKBOX;
    break;
  case UI_STATUS:
    class_name = STATUSCLASSNAMEW;
    style |= SBARS_SIZEGRIP;
    break;
  case UI_GROUP:
    class_name = L"BUTTON";
    style |= BS_GROUPBOX;
    break;
  default:
    break;
  }
  if (class_name != NULL) {
    window = CreateWindowExW(extended, class_name, text, style, 0, 0,
                             kind == UI_COMBO ? 100 : 10, kind == UI_COMBO ? scale(200) : 10,
                             parent, (HMENU)(INT_PTR)id, GetModuleHandleW(NULL), NULL);
  }
  free(text);
  if (window == NULL) return luaL_error(L, "cannot create %s (Windows error %d)", kind_name, (int)GetLastError());
  g_handles[id].window = window;
  g_handles[id].kind = kind;
  SendMessageW(window, WM_SETFONT, (WPARAM)(option_flag(L, "mono") ? g_font_mono : g_font_ui), TRUE);
  if (kind == UI_INPUT) {
    g_edit_proc = (WNDPROC)GetWindowLongPtrW(window, GWLP_WNDPROC);
    SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)input_proc);
  }
  if (kind == UI_INPUT || kind == UI_MULTILINE || kind == UI_EDIT) {
    SendMessageW(window, EM_SETLIMITTEXT, kind == UI_EDIT ? 4096 : 0x7ffffffe, 0);
  }
  if (kind == UI_RICH) {
    CHARFORMAT2W format;
    SendMessageW(window, EM_EXLIMITTEXT, 0, 0x7ffffffe);
    SendMessageW(window, EM_SETBKGNDCOLOR, 0, (LPARAM)GetSysColor(COLOR_WINDOW));
    SendMessageW(window, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, MAKELONG(scale(8), scale(8)));
    memset(&format, 0, sizeof(format));
    format.cbSize = sizeof(format);
    format.dwMask = CFM_FACE | CFM_SIZE | CFM_CHARSET;
    format.bCharSet = DEFAULT_CHARSET;
    format.yHeight = MulDiv(g_logfont_ui.lfHeight < 0 ? -g_logfont_ui.lfHeight : g_logfont_ui.lfHeight, 1440, g_dpi);
    wcsncpy(format.szFaceName, g_logfont_ui.lfFaceName, LF_FACESIZE - 1);
    SendMessageW(window, EM_SETCHARFORMAT, SCF_ALL, (LPARAM)&format);
  }
  if (kind == UI_WINDOW || kind == UI_DIALOG) ShowWindow(window, SW_HIDE);
  lua_pushinteger(L, id);
  return 1;
}

/* Lua: ui_destroy(id) destroys a window and every child, freeing their handle ids.
 * @param L lua_State* Lua state holding the handle id.
 * @return int result 0 values.
 * @effect Destroys the window and its children, releasing their ids and queued UI notifications.
 */
static int l_ui_destroy(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  HWND window = handle->window;
  unsigned char retired[UI_MAX_HANDLES] = {0};
  int index;
  for (index = UI_FIRST_ID; index < UI_MAX_HANDLES; index++) {
    HWND candidate = g_handles[index].window;
    if (candidate != NULL && (candidate == window || IsChild(window, candidate))) {
      retired[index] = 1;
      memset(&g_handles[index], 0, sizeof(ui_handle));
    }
  }
  DestroyWindow(window);
  yaca_discard_ui_events(retired, UI_MAX_HANDLES);
  return 0;
}

/* Lua: ui_move(id, x, y, width, height) positions a control in client pixels.
 * @param L lua_State* Lua state holding the handle id and geometry.
 * @return int result 0 values.
 * @effect Moves and repaints the window; status bars re-dock themselves.
 */
static int l_ui_move(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  if (handle->kind == UI_STATUS) {
    SendMessageW(handle->window, WM_SIZE, 0, 0);
    return 0;
  }
  MoveWindow(handle->window, (int)luaL_checkinteger(L, 2), (int)luaL_checkinteger(L, 3),
             (int)luaL_checkinteger(L, 4), (int)luaL_checkinteger(L, 5), TRUE);
  return 0;
}

/* Lua: ui_size(id) returns a window's client size, or a child's outer size.
 * @param L lua_State* Lua state holding the handle id.
 * @return int result 2 values: width and height in pixels.
 */
static int l_ui_size(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  RECT rect;
  if (handle->kind == UI_WINDOW || handle->kind == UI_DIALOG) GetClientRect(handle->window, &rect);
  else GetWindowRect(handle->window, &rect);
  lua_pushinteger(L, rect.right - rect.left);
  lua_pushinteger(L, rect.bottom - rect.top);
  return 2;
}

/* Lua: ui_scale(value) converts device-independent pixels to physical pixels.
 * @param L lua_State* Lua state holding the value.
 * @return int result 1 value: scaled integer.
 */
static int l_ui_scale(lua_State *L)
{
  lua_pushinteger(L, scale((int)luaL_checkinteger(L, 1)));
  return 1;
}

/* Lua: ui_text(id, text?) sets the window text when given, otherwise returns it.
 * @param L lua_State* Lua state holding the handle id and optional UTF-8 text.
 * @return int result 0 values when setting, 1 value (the text) when reading.
 * @effect Changes the window text when setting.
 * @error Raises for an invalid handle, invalid Win32 text or failure to allocate the read buffer.
 */
static int l_ui_text(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  if (!lua_isnoneornil(L, 2)) {
    WCHAR *text = yaca_check_wide(L, 2);
    SetWindowTextW(handle->window, text);
    free(text);
    return 0;
  } else {
    int length = GetWindowTextLengthW(handle->window);
    WCHAR *buffer = (WCHAR *)malloc(((size_t)length + 1) * sizeof(WCHAR));
    if (buffer == NULL) return luaL_error(L, "out of memory");
    length = GetWindowTextW(handle->window, buffer, length + 1);
    yaca_push_wide(L, buffer, length);
    free(buffer);
    return 1;
  }
}

/* Lua: ui_enable(id, enabled) enables or disables a window.
 * @param L lua_State* Lua state holding the handle id and a boolean.
 * @return int result 0 values.
 * @effect Changes input availability.
 */
static int l_ui_enable(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  EnableWindow(handle->window, lua_toboolean(L, 2));
  return 0;
}

/* Lua: ui_show(id, visible) shows or hides a window; top-level windows are activated when shown.
 * @param L lua_State* Lua state holding the handle id and a boolean.
 * @return int result 0 values.
 * @effect Changes visibility and may change the foreground window.
 */
static int l_ui_show(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  int visible = lua_toboolean(L, 2);
  ShowWindow(handle->window, visible ? SW_SHOW : SW_HIDE);
  if (visible && (handle->kind == UI_WINDOW || handle->kind == UI_DIALOG)) {
    UpdateWindow(handle->window);
    SetForegroundWindow(handle->window);
  }
  return 0;
}

/* Lua: ui_focus(id) moves keyboard focus to a control.
 * @param L lua_State* Lua state holding the handle id.
 * @return int result 0 values.
 * @effect Changes keyboard focus.
 */
static int l_ui_focus(lua_State *L)
{
  SetFocus(check_handle(L, 1)->window);
  return 0;
}

/* Lua: ui_items(id, list, selected?) fills a drop-down list.
 * @param L lua_State* Lua state holding the combo id, an array of strings and an optional 1-based selection.
 * @return int result 0 values.
 * @effect Replaces the list items.
 */
static int l_ui_items(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  lua_Integer count, index;
  luaL_checktype(L, 2, LUA_TTABLE);
  SendMessageW(handle->window, CB_RESETCONTENT, 0, 0);
  count = (lua_Integer)lua_rawlen(L, 2);
  for (index = 1; index <= count; index++) {
    WCHAR *text;
    lua_rawgeti(L, 2, index);
    text = yaca_check_wide(L, -1);
    SendMessageW(handle->window, CB_ADDSTRING, 0, (LPARAM)text);
    free(text);
    lua_pop(L, 1);
  }
  SendMessageW(handle->window, CB_SETCURSEL, (WPARAM)(luaL_optinteger(L, 3, 1) - 1), 0);
  return 0;
}

/* Lua: ui_index(id, index?) sets or returns the 1-based selection of a drop-down list.
 * @param L lua_State* Lua state holding the combo id and optional index.
 * @return int result 0 values when setting, 1 value (index, 0 for none) when reading.
 * @effect Changes the selected list item when an index is supplied.
 */
static int l_ui_index(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  if (!lua_isnoneornil(L, 2)) {
    SendMessageW(handle->window, CB_SETCURSEL, (WPARAM)(luaL_checkinteger(L, 2) - 1), 0);
    return 0;
  }
  lua_pushinteger(L, (lua_Integer)SendMessageW(handle->window, CB_GETCURSEL, 0, 0) + 1);
  return 1;
}

/* Lua: ui_checked(id, value?) sets or returns a check box state.
 * @param L lua_State* Lua state holding the check box id and optional boolean.
 * @return int result 0 values when setting, 1 boolean when reading.
 * @effect Changes the check mark when a value is supplied.
 */
static int l_ui_checked(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  if (!lua_isnoneornil(L, 2)) {
    SendMessageW(handle->window, BM_SETCHECK, lua_toboolean(L, 2) ? BST_CHECKED : BST_UNCHECKED, 0);
    return 0;
  }
  lua_pushboolean(L, SendMessageW(handle->window, BM_GETCHECK, 0, 0) == BST_CHECKED);
  return 1;
}

/* Lua: ui_status(id, widths, texts) configures status bar parts and their texts.
 * @param L lua_State* Lua state holding the status bar id, an array of right-edge pixel widths (-1 = to the end) and an array of strings.
 * @return int result 0 values.
 * @effect Repaints the status bar.
 */
static int l_ui_status(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  int edges[8];
  int count, index;
  luaL_checktype(L, 2, LUA_TTABLE);
  luaL_checktype(L, 3, LUA_TTABLE);
  count = (int)lua_rawlen(L, 2);
  if (count < 1) count = 1;
  if (count > 8) count = 8;
  for (index = 0; index < count; index++) {
    lua_rawgeti(L, 2, index + 1);
    edges[index] = lua_isinteger(L, -1) ? (int)lua_tointeger(L, -1) : -1;
    lua_pop(L, 1);
  }
  SendMessageW(handle->window, SB_SETPARTS, (WPARAM)count, (LPARAM)edges);
  for (index = 0; index < count; index++) {
    WCHAR *text;
    size_t length = 0;
    const char *value;
    lua_rawgeti(L, 3, index + 1);
    value = lua_tolstring(L, -1, &length);
    text = yaca_wide(value != NULL ? value : "", value != NULL ? length : 0);
    SendMessageW(handle->window, SB_SETTEXTW, (WPARAM)index, (LPARAM)(text != NULL ? text : L""));
    free(text);
    lua_pop(L, 1);
  }
  return 0;
}

/* Returns the number of characters in a RichEdit control, counting each paragraph mark once.
 * @param window HWND RichEdit control.
 * @return LONG result Character count usable with EM_EXSETSEL.
 */
static LONG rich_length(HWND window)
{
  GETTEXTLENGTHEX query;
  query.flags = GTL_NUMCHARS | GTL_PRECISE;
  query.codepage = 1200;
  return (LONG)SendMessageW(window, EM_GETTEXTLENGTHEX, (WPARAM)&query, 0);
}

/* Reads an integer style field from the table at stack index 3.
 * @param L lua_State* Lua state holding the style table.
 * @param name const_char* Field name.
 * @param fallback int Value used when the field is absent.
 * @return int result Field value or fallback.
 */
static int style_int(lua_State *L, const char *name, int fallback)
{
  return option_int(L, name, fallback);
}

/* Lua: ui_rich_append(id, text, style?) appends styled text to a RichEdit transcript.
 * @param L lua_State* Lua state holding the RichEdit id, UTF-8 text and a style table with optional bold, italic, mono, color, back, scale (percent) and indent (pixels).
 * @return int result 0 values.
 * @effect Inserts text; keeps the view pinned to the bottom when it already was.
 * @error Raises for an invalid control or text that cannot be converted to UTF-16.
 */
static int l_ui_rich_append(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  size_t length = 0;
  const char *source = luaL_checklstring(L, 2, &length);
  WCHAR *wide = yaca_wide(source, length);
  CHARFORMAT2W format;
  PARAFORMAT2 paragraph;
  SCROLLINFO scroll;
  POINT position;
  CHARRANGE range;
  LONG start;
  int at_bottom, color, back, percent, base_twips;
  WCHAR *cursor;
  if (wide == NULL) return luaL_argerror(L, 2, "expected valid UTF-8 text");
  /* Callers pass LF line ends (Lua normalizes CRLF); RichEdit's paragraph mark is CR. */
  for (cursor = wide; *cursor; cursor++) {
    if (*cursor == L'\n') *cursor = L'\r';
  }
  memset(&scroll, 0, sizeof(scroll));
  scroll.cbSize = sizeof(scroll);
  scroll.fMask = SIF_ALL;
  GetScrollInfo(handle->window, SB_VERT, &scroll);
  at_bottom = scroll.nMax <= (int)scroll.nPage || scroll.nPos + (int)scroll.nPage >= scroll.nMax - scale(4);
  SendMessageW(handle->window, EM_GETSCROLLPOS, 0, (LPARAM)&position);
  SendMessageW(handle->window, WM_SETREDRAW, FALSE, 0);
  start = rich_length(handle->window);
  range.cpMin = range.cpMax = start;
  SendMessageW(handle->window, EM_EXSETSEL, 0, (LPARAM)&range);
  memset(&format, 0, sizeof(format));
  format.cbSize = sizeof(format);
  format.dwMask = CFM_BOLD | CFM_ITALIC | CFM_COLOR | CFM_FACE | CFM_SIZE | CFM_BACKCOLOR | CFM_CHARSET;
  format.bCharSet = DEFAULT_CHARSET;
  if (option_flag(L, "bold")) format.dwEffects |= CFE_BOLD;
  if (option_flag(L, "italic")) format.dwEffects |= CFE_ITALIC;
  color = style_int(L, "color", -1);
  back = style_int(L, "back", -1);
  percent = style_int(L, "scale", 100);
  if (color >= 0) format.crTextColor = RGB((color >> 16) & 255, (color >> 8) & 255, color & 255);
  else format.dwEffects |= CFE_AUTOCOLOR;
  if (back >= 0) format.crBackColor = RGB((back >> 16) & 255, (back >> 8) & 255, back & 255);
  else format.dwEffects |= CFE_AUTOBACKCOLOR;
  base_twips = MulDiv(g_logfont_ui.lfHeight < 0 ? -g_logfont_ui.lfHeight : g_logfont_ui.lfHeight, 1440, g_dpi);
  format.yHeight = MulDiv(base_twips, percent, 100);
  wcsncpy(format.szFaceName, option_flag(L, "mono") ? g_mono_face : g_logfont_ui.lfFaceName, LF_FACESIZE - 1);
  SendMessageW(handle->window, EM_SETCHARFORMAT, SCF_SELECTION, (LPARAM)&format);
  SendMessageW(handle->window, EM_REPLACESEL, FALSE, (LPARAM)wide);
  /* Leading paragraph marks end the previous paragraph, which keeps its own indent. */
  for (cursor = wide; *cursor == L'\r'; cursor++) start++;
  free(wide);
  range.cpMin = start;
  range.cpMax = rich_length(handle->window);
  SendMessageW(handle->window, EM_EXSETSEL, 0, (LPARAM)&range);
  memset(&paragraph, 0, sizeof(paragraph));
  paragraph.cbSize = sizeof(paragraph);
  paragraph.dwMask = PFM_STARTINDENT;
  paragraph.dxStartIndent = MulDiv(style_int(L, "indent", 0), 1440, 96);
  SendMessageW(handle->window, EM_SETPARAFORMAT, 0, (LPARAM)&paragraph);
  range.cpMin = range.cpMax;
  SendMessageW(handle->window, EM_EXSETSEL, 0, (LPARAM)&range);
  if (!at_bottom) SendMessageW(handle->window, EM_SETSCROLLPOS, 0, (LPARAM)&position);
  SendMessageW(handle->window, WM_SETREDRAW, TRUE, 0);
  InvalidateRect(handle->window, NULL, TRUE);
  if (at_bottom) SendMessageW(handle->window, WM_VSCROLL, SB_BOTTOM, 0);
  return 0;
}

/* Lua: ui_rich_length(id) returns the transcript length in RichEdit character positions.
 * @param L lua_State* Lua state holding the RichEdit id.
 * @return int result 1 value: character count.
 */
static int l_ui_rich_length(lua_State *L)
{
  lua_pushinteger(L, rich_length(check_handle(L, 1)->window));
  return 1;
}

/* Lua: ui_rich_truncate(id, position) deletes everything from a character position to the end.
 * @param L lua_State* Lua state holding the RichEdit id and the 0-based position.
 * @return int result 0 values.
 * @effect Removes transcript text so a streamed message can be re-rendered.
 */
static int l_ui_rich_truncate(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  CHARRANGE range;
  POINT position;
  range.cpMin = (LONG)luaL_checkinteger(L, 2);
  range.cpMax = -1;
  SendMessageW(handle->window, EM_GETSCROLLPOS, 0, (LPARAM)&position);
  SendMessageW(handle->window, WM_SETREDRAW, FALSE, 0);
  SendMessageW(handle->window, EM_EXSETSEL, 0, (LPARAM)&range);
  SendMessageW(handle->window, EM_REPLACESEL, FALSE, (LPARAM)L"");
  SendMessageW(handle->window, EM_SETSCROLLPOS, 0, (LPARAM)&position);
  SendMessageW(handle->window, WM_SETREDRAW, TRUE, 0);
  InvalidateRect(handle->window, NULL, TRUE);
  return 0;
}

/* Populates a menu bar within the protected Lua call made by l_ui_menu.
 * @param L lua_State* Stack holds the menu specification and the caller-owned bar.
 * @return int result 0 values.
 * @effect Appends popup menus and their items to the bar.
 * @ownership Each attached popup belongs to the bar; a failed attachment is destroyed here.
 * @error Raises on an invalid specification, conversion failure or failed Win32 menu operation.
 */
static int populate_menu(lua_State *L)
{
  HMENU bar = (HMENU)lua_touserdata(L, 2);
  lua_Integer top, top_count = (lua_Integer)lua_rawlen(L, 1);
  for (top = 1; top <= top_count; top++) {
    HMENU popup;
    WCHAR *title;
    lua_Integer item, item_count;
    lua_rawgeti(L, 1, top);
    luaL_checktype(L, -1, LUA_TTABLE);
    lua_getfield(L, -1, "text");
    title = yaca_check_wide(L, -1);
    popup = CreatePopupMenu();
    if (popup == NULL || !AppendMenuW(bar, MF_POPUP | MF_STRING, (UINT_PTR)popup, title)) {
      if (popup != NULL) DestroyMenu(popup);
      free(title);
      return luaL_error(L, "cannot add popup menu");
    }
    free(title);
    lua_pop(L, 1);
    lua_getfield(L, -1, "items");
    item_count = lua_istable(L, -1) ? (lua_Integer)lua_rawlen(L, -1) : 0;
    for (item = 1; item <= item_count; item++) {
      BOOL ok;
      lua_rawgeti(L, -1, item);
      luaL_checktype(L, -1, LUA_TTABLE);
      lua_getfield(L, -1, "separator");
      if (lua_toboolean(L, -1)) {
        ok = AppendMenuW(popup, MF_SEPARATOR, 0, NULL);
      } else {
        UINT flags = MF_STRING;
        UINT_PTR id;
        WCHAR *label;
        lua_getfield(L, -2, "checked");
        if (lua_toboolean(L, -1)) flags |= MF_CHECKED;
        lua_pop(L, 1);
        lua_getfield(L, -2, "id");
        id = (UINT_PTR)luaL_checkinteger(L, -1);
        lua_pop(L, 1);
        lua_getfield(L, -2, "text");
        label = yaca_check_wide(L, -1);
        ok = AppendMenuW(popup, flags, id, label);
        free(label);
        lua_pop(L, 1);
      }
      if (!ok) return luaL_error(L, "cannot add menu item");
      lua_pop(L, 2);
    }
    lua_pop(L, 2);
  }
  return 0;
}

/* Lua: ui_menu(window_id, spec) installs a menu bar built from nested tables.
 * @param L lua_State* Lua state holding the window id and an array of {text, items} menu descriptions.
 * @return int result 0 values.
 * @effect Replaces the window's menu and disposes of the old bar only after successful installation.
 * @ownership The window owns the installed bar; failures destroy the entire uninstalled tree.
 * @error Raises for an invalid window or item, or failure to build or install the menu.
 */
static int l_ui_menu(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  HMENU previous, bar;
  luaL_checktype(L, 2, LUA_TTABLE);
  lua_pushcfunction(L, populate_menu);
  lua_pushvalue(L, 2);
  bar = CreateMenu();
  if (bar == NULL) return luaL_error(L, "cannot create menu bar");
  lua_pushlightuserdata(L, bar);
  if (lua_pcall(L, 2, 0, 0) != LUA_OK) {
    DestroyMenu(bar);
    return lua_error(L);
  }
  previous = GetMenu(handle->window);
  if (!SetMenu(handle->window, bar)) {
    DestroyMenu(bar);
    return luaL_error(L, "cannot install menu bar");
  }
  if (previous != NULL) DestroyMenu(previous);
  DrawMenuBar(handle->window);
  return 0;
}

/* Lua: ui_menu_check(window_id, item_id, checked) sets the check mark of a menu item.
 * @param L lua_State* Lua state holding the window id, menu item id and boolean.
 * @return int result 0 values.
 * @effect Changes the menu item state.
 */
static int l_ui_menu_check(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  CheckMenuItem(GetMenu(handle->window), (UINT)luaL_checkinteger(L, 2),
                MF_BYCOMMAND | (lua_toboolean(L, 3) ? MF_CHECKED : MF_UNCHECKED));
  return 0;
}

/* Lua: ui_menu_enable(window_id, item_id, enabled) enables or greys out a menu item.
 * @param L lua_State* Lua state holding the window id, menu item id and boolean.
 * @return int result 0 values.
 * @effect Changes the menu item state.
 */
static int l_ui_menu_enable(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  EnableMenuItem(GetMenu(handle->window), (UINT)luaL_checkinteger(L, 2),
                 MF_BYCOMMAND | (lua_toboolean(L, 3) ? MF_ENABLED : MF_GRAYED));
  return 0;
}

/* Lua: ui_message(owner_id, title, text, kind) shows a modal message box.
 * @param L lua_State* Lua state holding the owner id (0 for none), title, text and kind ("info", "warning", "error", "yesno", "yesnocancel", "okcancel").
 * @return int result 1 value: "ok", "yes", "no" or "cancel".
 * @effect Runs a nested modal loop; queued events wait until it returns.
 */
static int l_ui_message(lua_State *L)
{
  lua_Integer owner_id = luaL_optinteger(L, 1, 0);
  HWND owner = owner_id != 0 ? check_handle(L, 1)->window : NULL;
  const char *kind = luaL_optstring(L, 4, "info");
  WCHAR *text;
  WCHAR *title = yaca_check_wide_pair(L, 2, 3, &text);
  UINT flags = MB_OK | MB_ICONINFORMATION;
  int answer;
  if (strcmp(kind, "warning") == 0) flags = MB_OK | MB_ICONWARNING;
  else if (strcmp(kind, "error") == 0) flags = MB_OK | MB_ICONERROR;
  else if (strcmp(kind, "yesno") == 0) flags = MB_YESNO | MB_ICONQUESTION;
  else if (strcmp(kind, "yesnocancel") == 0) flags = MB_YESNOCANCEL | MB_ICONQUESTION;
  else if (strcmp(kind, "okcancel") == 0) flags = MB_OKCANCEL | MB_ICONQUESTION;
  answer = MessageBoxW(owner, text, title, flags);
  free(title);
  free(text);
  if (answer == IDYES) lua_pushliteral(L, "yes");
  else if (answer == IDNO) lua_pushliteral(L, "no");
  else if (answer == IDCANCEL) lua_pushliteral(L, "cancel");
  else lua_pushliteral(L, "ok");
  return 1;
}

/* Folder picker callback that preselects the initial directory.
 * @param window HWND Browse dialog window.
 * @param message UINT Browse notification code.
 * @param lparam LPARAM Notification value (unused).
 * @param data LPARAM Initial directory as a UTF-16 string pointer, or 0.
 * @return int result Always 0.
 */
static int CALLBACK browse_proc(HWND window, UINT message, LPARAM lparam, LPARAM data)
{
  (void)lparam;
  if (message == BFFM_INITIALIZED && data != 0) SendMessageW(window, BFFM_SETSELECTIONW, TRUE, data);
  return 0;
}

/* Lua: ui_browse_folder(owner_id, title, initial?) asks the user to pick a folder.
 * @param L lua_State* Lua state holding the owner id, prompt text and optional initial folder.
 * @return int result 1 value: chosen folder path, or nil on cancellation or conversion failure.
 * @effect Shows a modal shell dialog.
 */
static int l_ui_browse_folder(lua_State *L)
{
  HWND owner = luaL_optinteger(L, 1, 0) != 0 ? check_handle(L, 1)->window : NULL;
  WCHAR *initial = NULL;
  WCHAR *title = lua_isnoneornil(L, 3) ? yaca_check_wide(L, 2) : yaca_check_wide_pair(L, 2, 3, &initial);
  WCHAR path[MAX_PATH];
  BROWSEINFOW browse;
  LPITEMIDLIST item;
  memset(&browse, 0, sizeof(browse));
  browse.hwndOwner = owner;
  browse.lpszTitle = title;
  browse.ulFlags = BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE;
  browse.lpfn = browse_proc;
  browse.lParam = (LPARAM)initial;
  item = SHBrowseForFolderW(&browse);
  free(title);
  free(initial);
  if (item == NULL) {
    lua_pushnil(L);
    return 1;
  }
  if (SHGetPathFromIDListW(item, path)) yaca_push_wide(L, path, -1);
  else lua_pushnil(L);
  CoTaskMemFree(item);
  return 1;
}

/* Writes a 24-bit bottom-up BMP file from a device-independent bitmap.
 * @param path const_WCHAR* Destination file path.
 * @param pixels const_BYTE* Pixel rows, bottom-up, each padded to 4 bytes.
 * @param width int Image width in pixels.
 * @param height int Image height in pixels.
 * @return int result 1 on success, 0 on failure.
 * @effect Creates or replaces the file.
 */
static int write_bmp(const WCHAR *path, const BYTE *pixels, int width, int height)
{
  BITMAPFILEHEADER file_header;
  BITMAPINFOHEADER info;
  DWORD row = ((DWORD)width * 3 + 3) & ~3u;
  DWORD size = row * (DWORD)height;
  HANDLE file = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (file == INVALID_HANDLE_VALUE) return 0;
  memset(&file_header, 0, sizeof(file_header));
  memset(&info, 0, sizeof(info));
  file_header.bfType = 0x4d42;
  file_header.bfOffBits = sizeof(file_header) + sizeof(info);
  file_header.bfSize = file_header.bfOffBits + size;
  info.biSize = sizeof(info);
  info.biWidth = width;
  info.biHeight = height;
  info.biPlanes = 1;
  info.biBitCount = 24;
  info.biCompression = BI_RGB;
  info.biSizeImage = size;
  if (!yaca_write_all(file, &file_header, sizeof(file_header)) || !yaca_write_all(file, &info, sizeof(info))
      || !yaca_write_all(file, pixels, size)) {
    DWORD code = GetLastError();
    CloseHandle(file);
    SetLastError(code);
    return 0;
  }
  return CloseHandle(file);
}

/* Lua: ui_capture(id, path) renders a window into a BMP file, for automated visual checks.
 * @param L lua_State* Lua state holding the window id and destination path.
 * @return int result 1 on success (true), 2 on failure (nil, message).
 * @effect Writes an image file.
 */
static int l_ui_capture(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  WCHAR *path = yaca_check_wide(L, 2);
  RECT rect;
  HDC screen = NULL, memory = NULL;
  HBITMAP bitmap = NULL;
  HGDIOBJ previous = NULL;
  BITMAPINFO info;
  BYTE *pixels = NULL;
  int width, height;
  BOOL rendered;
  DWORD code;
  const char *operation = "capture window";
  if (!GetWindowRect(handle->window, &rect)) goto failed;
  width = rect.right - rect.left;
  height = rect.bottom - rect.top;
  screen = GetDC(NULL);
  if (screen == NULL) goto failed;
  memory = g_gdi.create_dc(screen);
  if (memory == NULL) goto failed;
  memset(&info, 0, sizeof(info));
  info.bmiHeader.biSize = sizeof(info.bmiHeader);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = height;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 24;
  info.bmiHeader.biCompression = BI_RGB;
  bitmap = g_gdi.create_dib(screen, &info, DIB_RGB_COLORS, (void **)&pixels, NULL, 0);
  if (bitmap == NULL || pixels == NULL) goto failed;
  previous = g_gdi.select_object(memory, bitmap);
  if (previous == NULL || previous == HGDI_ERROR) goto failed;
  rendered = PrintWindow(handle->window, memory, 0);
  if (!rendered) {
    HDC window_dc = GetWindowDC(handle->window);
    if (window_dc == NULL) goto failed;
    rendered = g_gdi.bit_blt(memory, 0, 0, width, height, window_dc, 0, 0, SRCCOPY);
    code = GetLastError();
    ReleaseDC(handle->window, window_dc);
    if (!rendered) goto cleanup;
  }
  if (!g_gdi.gdi_flush()) goto failed;
  operation = "write capture";
  if (!write_bmp(path, pixels, width, height)) goto failed;
  operation = NULL;
  code = ERROR_SUCCESS;
  goto cleanup;
failed:
  code = GetLastError();
cleanup:
  if (previous != NULL && previous != HGDI_ERROR) g_gdi.select_object(memory, previous);
  if (bitmap != NULL) g_gdi.delete_object(bitmap);
  if (memory != NULL) g_gdi.delete_dc(memory);
  if (screen != NULL) ReleaseDC(NULL, screen);
  free(path);
  if (operation != NULL) return yaca_push_win_error(L, operation, code ? code : ERROR_GEN_FAILURE);
  lua_pushboolean(L, 1);
  return 1;
}

/* Lua: ui_run() runs the message loop until ui_quit is called.
 * @param L lua_State* Lua state used for event delivery.
 * @return int result 1 value: the exit code passed to ui_quit.
 * @effect Dispatches window messages and queued events on this thread.
 * @error Raises when GetMessageW fails.
 */
static int l_ui_run(lua_State *L)
{
  MSG message;
  BOOL received;
  yaca_set_main_state(L);
  yaca_events_dispatch();
  while ((received = GetMessageW(&message, NULL, 0, 0)) > 0) {
    HWND root = message.hwnd != NULL ? GetAncestor(message.hwnd, GA_ROOT) : NULL;
    if (root != NULL && root == g_active_top && handle_id(root) != 0
        && g_handles[handle_id(root)].kind == UI_DIALOG && IsDialogMessageW(root, &message)) {
      continue;
    }
    TranslateMessage(&message);
    DispatchMessageW(&message);
  }
  if (received == -1) return luaL_error(L, "GetMessageW failed (Windows error %d)", (int)GetLastError());
  lua_pushinteger(L, (lua_Integer)message.wParam);
  return 1;
}

/* Lua: ui_quit(code?) ends the message loop started by ui_run.
 * @param L lua_State* Lua state holding the optional exit code.
 * @return int result 0 values.
 * @effect Posts WM_QUIT to this thread.
 */
static int l_ui_quit(lua_State *L)
{
  PostQuitMessage((int)luaL_optinteger(L, 1, 0));
  return 0;
}

static const luaL_Reg ui_functions[] = {
  {"ui_init", l_ui_init},
  {"ui_create", l_ui_create},
  {"ui_destroy", l_ui_destroy},
  {"ui_move", l_ui_move},
  {"ui_size", l_ui_size},
  {"ui_scale", l_ui_scale},
  {"ui_text", l_ui_text},
  {"ui_enable", l_ui_enable},
  {"ui_show", l_ui_show},
  {"ui_focus", l_ui_focus},
  {"ui_items", l_ui_items},
  {"ui_index", l_ui_index},
  {"ui_checked", l_ui_checked},
  {"ui_status", l_ui_status},
  {"ui_rich_append", l_ui_rich_append},
  {"ui_rich_length", l_ui_rich_length},
  {"ui_rich_truncate", l_ui_rich_truncate},
  {"ui_menu", l_ui_menu},
  {"ui_menu_check", l_ui_menu_check},
  {"ui_menu_enable", l_ui_menu_enable},
  {"ui_message", l_ui_message},
  {"ui_browse_folder", l_ui_browse_folder},
  {"ui_capture", l_ui_capture},
  {"ui_run", l_ui_run},
  {"ui_quit", l_ui_quit},
  {NULL, NULL}
};

/* Registers the Win32 user interface functions into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions in place.
 */
void yaca_open_ui(lua_State *L)
{
  luaL_setfuncs(L, ui_functions, 0);
}
