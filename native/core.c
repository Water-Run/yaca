/*
Author: WaterRun
Date: 2026-12-30
File: core.c
Description: Implements text conversion helpers, the thread-safe event queue that feeds Lua on the UI thread, and the yaca.native module entry point.
*/

#include "yaca.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>
#include "mbedtls/platform_util.h"

/* @struct yaca_event One queued event waiting for delivery to Lua on the UI thread.
 * @field next struct_yaca_event* Next event in FIFO order, or NULL at the tail.
 * @field source char[8] NUL-terminated event source name.
 * @field type char[16] NUL-terminated event type name.
 * @field id int Handle id the event belongs to.
 * @field number long_long Numeric payload.
 * @field data char* Owned payload bytes, or NULL.
 * @field size size_t Payload byte count.
 */
typedef struct yaca_event {
  struct yaca_event *next;
  char source[8];
  char type[16];
  int id;
  long long number;
  char *data;
  size_t size;
} yaca_event;

static CRITICAL_SECTION g_queue_lock;
static yaca_event *g_queue_head;
static yaca_event *g_queue_tail;
/* Payload bytes of all queued events, guarded by g_queue_lock. */
static size_t g_queue_bytes;
static int g_wake_posted;
static int g_dispatching;
/* Non-zero while a script worker collects its events. It has no user to show a message box to. */
static int g_worker_wait;
static HWND g_notify_window;
/* Tickets of cooperative work waiting for a moment without window messages, oldest first. Lua's own timers count
 * up from 1001, so the timer that backs the tickets cannot meet one of them. */
#define IDLE_SLOTS 64
#define IDLE_TIMER 1
static int g_idle[IDLE_SLOTS];
static unsigned g_idle_first, g_idle_count;
static lua_State *g_main_state;
static int g_handler_ref = LUA_NOREF;

/* Converts UTF-8 to UTF-16 in the same way on every Windows. Older versions let damaged text pass.
 * @param text const_char* UTF-8 input.
 * @param bytes int Number of input bytes.
 * @param out WCHAR* Receives the units without a terminator, or NULL to count them.
 * @param room int Units that fit into out.
 * @return int result Number of units, 0 for empty or invalid text or too little room.
 */
int yaca_from_utf8(const char *text, int bytes, WCHAR *out, int room)
{
  const unsigned char *p = (const unsigned char *)text, *end = p + bytes;
  int units = 0;
  if (bytes <= 0 || !yaca_valid_utf8(text, (size_t)bytes)) return 0;
  while (p < end) {
    unsigned code = *p++;
    int extra = code < 0x80 ? 0 : code < 0xE0 ? 1 : code < 0xF0 ? 2 : 3;
    if (extra) code &= 0x3Fu >> extra;
    for (; extra > 0; --extra) code = code << 6 | (*p++ & 0x3Fu);
    if (out) {
      if (units + (code > 0xFFFF) >= room) return 0;
      if (code > 0xFFFF) {
        out[units] = (WCHAR)(0xD7C0 + (code >> 10));
        out[units + 1] = (WCHAR)(0xDC00 | (code & 0x3FF));
      } else out[units] = (WCHAR)code;
    }
    units += code > 0xFFFF ? 2 : 1;
  }
  return units;
}

/* Converts UTF-16 to UTF-8 in the same way on every Windows. A surrogate without its partner becomes U+FFFD, since older
 * versions make invalid UTF-8 of it.
 * @param wide const_WCHAR* UTF-16 input.
 * @param length int Number of units, or -1 for terminated input, whose terminator is converted and counted as well.
 * @param out char* Receives the bytes, or NULL to count them.
 * @param room int Bytes that fit into out.
 * @return int result Number of bytes, 0 for empty input or too little room.
 */
int yaca_to_utf8(const WCHAR *wide, int length, char *out, int room)
{
  int bytes = 0;
  if (length < 0) length = (int)wcslen(wide) + 1;
  for (int i = 0; i < length; ++i) {
    unsigned code = wide[i];
    if (code >= 0xD800 && code <= 0xDFFF) {
      if (code <= 0xDBFF && i + 1 < length && wide[i + 1] >= 0xDC00 && wide[i + 1] <= 0xDFFF)
        code = 0x10000 + ((code - 0xD800) << 10) + (wide[++i] - 0xDC00);
      else code = 0xFFFD;
    }
    int size = code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;
    if (bytes > 0x7fffffff - size) return 0;
    if (out) {
      if (bytes + size > room) return 0;
      for (int k = size - 1; k > 0; --k, code >>= 6) out[bytes + k] = (char)(0x80 | (code & 0x3F));
      out[bytes] = (char)(size == 1 ? code : (0xF00u >> size & 0xFF) | code);
    }
    bytes += size;
  }
  return bytes;
}

/* Converts UTF-8 bytes to a newly allocated NUL-terminated UTF-16 string.
 * @param text const_char* UTF-8 input bytes.
 * @param length size_t Number of input bytes to convert.
 * @return WCHAR*|NULL result Caller-owned string, or NULL on invalid UTF-8 or allocation failure.
 * @ownership The caller frees the returned buffer.
 */
WCHAR *yaca_wide(const char *text, size_t length)
{
  int units;
  WCHAR *wide;
  if (text == NULL || length > 0x3fffffff) return NULL;
  if (length == 0) {
    wide = (WCHAR *)malloc(sizeof(WCHAR));
    if (wide != NULL) wide[0] = 0;
    return wide;
  }
  units = yaca_from_utf8(text, (int)length, NULL, 0);
  if (units <= 0) return NULL;
  wide = (WCHAR *)malloc(((size_t)units + 1) * sizeof(WCHAR));
  if (wide == NULL) return NULL;
  if (yaca_from_utf8(text, (int)length, wide, units) != units) {
    free(wide);
    return NULL;
  }
  wide[units] = 0;
  return wide;
}

/* Converts a UTF-16 string to newly allocated UTF-8 bytes.
 * @param wide const_WCHAR* UTF-16 input.
 * @param length int Number of WCHAR units, or -1 for a NUL-terminated input.
 * @param out_length size_t* Receives the byte count excluding the terminator; may be NULL.
 * @return char*|NULL result Caller-owned NUL-terminated UTF-8, or NULL on failure.
 * @ownership The caller frees the returned buffer.
 */
char *yaca_utf8(const WCHAR *wide, int length, size_t *out_length)
{
  int bytes;
  char *text;
  if (out_length != NULL) *out_length = 0;
  if (wide == NULL) return NULL;
  if (length == 0 || (length < 0 && wide[0] == 0)) {
    text = (char *)malloc(1);
    if (text != NULL) text[0] = 0;
    return text;
  }
  bytes = yaca_to_utf8(wide, length, NULL, 0);
  if (bytes <= 0) return NULL;
  text = (char *)malloc((size_t)bytes + 1);
  if (text == NULL) return NULL;
  if (yaca_to_utf8(wide, length, text, bytes) != bytes) {
    free(text);
    return NULL;
  }
  if (length < 0) bytes -= 1; /* the converted terminator is not payload */
  text[bytes] = 0;
  if (out_length != NULL) *out_length = (size_t)bytes;
  return text;
}

/* Tells whether bytes form valid UTF-8 as PCRE2 and utf8.len define it, without overlong forms, surrogates or values
 * above U+10FFFF.
 * @param text const_char* Bytes to check.
 * @param size size_t Number of bytes.
 * @return int result Non-zero for valid text.
 */
int yaca_valid_utf8(const char *text, size_t size)
{
  const unsigned char *p = (const unsigned char *)text, *end = p + size;
  while (p < end) {
    unsigned char lead = *p;
    if (lead < 0x80) { ++p; continue; }
    int extra = lead >= 0xC2 && lead <= 0xDF ? 1 : lead >= 0xE0 && lead <= 0xEF ? 2 : lead >= 0xF0 && lead <= 0xF4 ? 3 : 0;
    if (!extra || end - p <= extra) return 0;
    if ((lead == 0xE0 && p[1] < 0xA0) || (lead == 0xED && p[1] > 0x9F) || (lead == 0xF0 && p[1] < 0x90)
        || (lead == 0xF4 && p[1] > 0x8F)) return 0;
    for (int i = 1; i <= extra; ++i) if ((p[i] & 0xC0) != 0x80) return 0;
    p += extra + 1;
  }
  return 1;
}

/* Tells whether bytes that are valid UTF-8 are more likely words in a double-byte code page. Some common Chinese and
 * Korean characters have codes that are also a character of two bytes in UTF-8, of a script that is rarely found on
 * such a computer.
 * @param text const_char* Bytes that yaca_valid_utf8 accepts.
 * @param size size_t Number of bytes.
 * @param page UINT Code page of the computer.
 * @return int result Non-zero when every character outside ASCII is also a common one of the code page. Zero when one
 *         has another length or no such meaning, or when only signs of Latin-1 such as a degree sign occur.
 */
int yaca_double_byte(const char *text, size_t size, UINT page)
{
  int sure = 0;
  for (size_t at = 0; at < size; ++at) {
    unsigned char lead = (unsigned char)text[at];
    WCHAR wide[2];
    if (lead < 0x80) continue;
    if (lead > 0xD7 || at + 1 >= size || (unsigned char)text[at + 1] < 0xA1) return 0;
    if (MultiByteToWideChar(page, MB_ERR_INVALID_CHARS, text + at, 2, wide, 2) != 1) return 0;
    if (page == 949 ? wide[0] < 0xAC00 || wide[0] > 0xD7A3 : wide[0] < 0x4E00 || wide[0] > 0x9FFF) return 0;
    if (lead > 0xC3) sure = 1;
    ++at;
  }
  return sure;
}

/* Pushes a UTF-16 string onto the Lua stack as UTF-8.
 * @param L lua_State* Lua state receiving the value.
 * @param wide const_WCHAR* UTF-16 input.
 * @param length int Number of WCHAR units, or -1 for a NUL-terminated input.
 * @return void result Pushes exactly one string, empty when conversion fails.
 */
void yaca_push_wide(lua_State *L, const WCHAR *wide, int length)
{
  size_t size = 0;
  char *text, line[1536];
  if (length > 0 && length <= 512) {
    /* A unit needs three bytes at most, so one call is enough for a name or a line of text. */
    int bytes = yaca_to_utf8(wide, length, line, sizeof(line));
    if (bytes > 0) {
      lua_pushlstring(L, line, (size_t)bytes);
      return;
    }
  }
  text = yaca_utf8(wide, length, &size);
  if (text == NULL) {
    lua_pushliteral(L, "");
    return;
  }
  lua_pushlstring(L, text, size);
  free(text);
}

/* Reads a required Lua string argument as a caller-owned UTF-16 copy.
 * @param L lua_State* Lua state holding the argument.
 * @param index int Stack index of the UTF-8 string argument.
 * @return WCHAR* result Caller-owned string released with free().
 * @ownership The caller frees the returned buffer.
 * @error Raises for a missing argument, embedded NUL, invalid UTF-8 or allocation failure.
 */
WCHAR *yaca_check_wide(lua_State *L, int index)
{
  size_t length = 0;
  const char *text = luaL_checklstring(L, index, &length);
  WCHAR *wide;
  luaL_argcheck(L, memchr(text, 0, length) == NULL, index, "embedded NUL in Windows string");
  wide = yaca_wide(text, length);
  if (wide == NULL) luaL_argerror(L, index, "expected valid UTF-8 text");
  return wide;
}

/* Converts two required Win32 string arguments without leaking the first on a second-argument error.
 * @param L lua_State* Lua state holding both UTF-8 strings.
 * @param first int Stack index of the first argument.
 * @param second int Stack index of the second argument.
 * @param other WCHAR** Receives the second UTF-16 buffer on success.
 * @return WCHAR* result First UTF-16 buffer.
 * @ownership The caller frees both buffers on success.
 * @error Raises on invalid text, embedded NUL or allocation failure before transferring ownership.
 */
WCHAR *yaca_check_wide_pair(lua_State *L, int first, int second, WCHAR **other)
{
  size_t length;
  const char *text = luaL_checklstring(L, second, &length);
  WCHAR *wide;
  luaL_argcheck(L, memchr(text, 0, length) == NULL, second, "embedded NUL in Windows string");
  wide = yaca_check_wide(L, first);
  *other = yaca_wide(text, length);
  if (*other == NULL) {
    free(wide);
    luaL_argerror(L, second, "expected valid UTF-8 text");
  }
  return wide;
}

/* Pushes what Windows says about an error, in the language of the system.
 * @param L lua_State* Lua state receiving the string.
 * @param code DWORD Windows error code.
 * @return void result Pushes one string without the closing full stop, empty for an unknown code.
 */
static void push_error_text(lua_State *L, DWORD code)
{
  WCHAR buffer[512];
  DWORD length = FormatMessageW(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS,
                                NULL, code, 0, buffer, 512, NULL);
  while (length > 0 && (buffer[length - 1] == L'\r' || buffer[length - 1] == L'\n' || buffer[length - 1] == L' '
                        || buffer[length - 1] == L'.' || buffer[length - 1] == 0x3002)) {
    length--;
  }
  yaca_push_wide(L, buffer, (int)length);
}

/* Lua: text_error(code) explains a Windows error code.
 * @param L lua_State* Lua state; argument 1 is the code.
 * @return int result 1 value: the message of the system, empty for an unknown code.
 */
static int l_text_error(lua_State *L)
{
  push_error_text(L, (DWORD)luaL_checkinteger(L, 1));
  return 1;
}

/* Pushes nil and a readable Windows error message.
 * @param L lua_State* Lua state receiving the two values.
 * @param what const_char* Short description of the failed operation.
 * @param code DWORD Windows error code.
 * @return int result Always 2.
 */
int yaca_push_win_error(lua_State *L, const char *what, DWORD code)
{
  lua_pushnil(L);
  lua_pushfstring(L, "%s failed (Windows error %d): ", what, (int)code);
  push_error_text(L, code);
  lua_concat(L, 2);
  return 2;
}

/* Stores the Lua state used by the UI thread for event delivery.
 * @param L lua_State* Main Lua state, or NULL to detach.
 * @return void result Replaces the stored state.
 */
void yaca_set_main_state(lua_State *L)
{
  g_main_state = L;
}

/* Returns the Lua state used by the UI thread for event delivery.
 * @param none No arguments.
 * @return lua_State* result Stored main state, or NULL.
 */
lua_State *yaca_main_state(void)
{
  return g_main_state;
}

/* Handles messages for the hidden notify window: queue wake-ups and timers.
 * @param window HWND Notify window receiving the message.
 * @param message UINT Window message identifier.
 * @param wparam WPARAM Message-specific value; the timer id for WM_TIMER.
 * @param lparam LPARAM Message-specific value.
 * @return LRESULT result Zero for handled messages, otherwise the default procedure result.
 */
static LRESULT CALLBACK notify_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  if (message == YACA_WM_WAKE) {
    yaca_events_dispatch();
    return 0;
  }
  if (message == WM_TIMER && wparam == IDLE_TIMER) {
    yaca_events_idle();
    return 0;
  }
  if (message == WM_TIMER) {
    yaca_event_push("timer", (int)wparam, "tick", 0, NULL, 0);
    return 0;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

/* Initializes the event queue and its hidden notify window on the UI thread.
 * @param none No arguments.
 * @return int result 1 on success or when already initialized, 0 on failure.
 * @effect Registers a window class and creates a message-only window.
 */
int yaca_events_init(void)
{
  WNDCLASSW window_class;
  if (g_notify_window != NULL) return 1;
  InitializeCriticalSection(&g_queue_lock);
  memset(&window_class, 0, sizeof(window_class));
  window_class.lpfnWndProc = notify_proc;
  window_class.hInstance = GetModuleHandleW(NULL);
  window_class.lpszClassName = L"YacaNotify";
  if (!RegisterClassW(&window_class) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
    DeleteCriticalSection(&g_queue_lock);
    return 0;
  }
  g_notify_window = CreateWindowExW(0, L"YacaNotify", L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
                                    NULL, GetModuleHandleW(NULL), NULL);
  if (g_notify_window == NULL) DeleteCriticalSection(&g_queue_lock);
  return g_notify_window != NULL;
}

/* Returns the hidden notify window used for wake-ups and timers.
 * @param none No arguments.
 * @return HWND result Notify window, or NULL before initialization.
 */
HWND yaca_events_window(void)
{
  return g_notify_window;
}

/* Appends one event to the cross-thread queue and wakes the UI thread when needed.
 * @param source const_char* Event source name.
 * @param id int Handle id the event belongs to.
 * @param type const_char* Event type within the source.
 * @param number long_long Numeric payload.
 * @param data const_char* Optional payload bytes copied into the queue.
 * @param size size_t Payload byte count.
 * @return void result Drops the event before initialization or when allocation fails.
 * @effect Coalesces adjacent geometry and selection events for the same control. May post YACA_WM_WAKE.
 */
void yaca_event_push(const char *source, int id, const char *type, long long number,
                     const char *data, size_t size)
{
  yaca_event *event;
  int post = 0;
  if (g_notify_window == NULL) return;
  if (!size && !strcmp(source, "ui") && (!strcmp(type, "resize") || !strcmp(type, "drag") ||
      !strcmp(type, "fold") || !strcmp(type, "mode_frame") || !strcmp(type, "interval") ||
      /* With an arrow key held down only the row where it stops matters. */
      !strcmp(type, "select") || !strcmp(type, "activate"))) {
    EnterCriticalSection(&g_queue_lock);
    if (g_queue_tail && g_queue_tail->id == id && !strcmp(g_queue_tail->source, source) &&
        !strcmp(g_queue_tail->type, type) && !g_queue_tail->size) {
      g_queue_tail->number = number;
      LeaveCriticalSection(&g_queue_lock);
      return;
    }
    LeaveCriticalSection(&g_queue_lock);
  }
  event = (yaca_event *)calloc(1, sizeof(yaca_event));
  if (event == NULL) return;
  strncpy(event->source, source, sizeof(event->source) - 1);
  strncpy(event->type, type, sizeof(event->type) - 1);
  event->id = id;
  event->number = number;
  if (data != NULL && size > 0) {
    event->data = (char *)malloc(size);
    if (event->data == NULL) {
      free(event);
      return;
    }
    memcpy(event->data, data, size);
    event->size = size;
  }
  EnterCriticalSection(&g_queue_lock);
  if (g_queue_tail != NULL) g_queue_tail->next = event;
  else g_queue_head = event;
  g_queue_tail = event;
  g_queue_bytes += event->size;
  if (!g_wake_posted) {
    g_wake_posted = 1;
    post = 1;
  }
  LeaveCriticalSection(&g_queue_lock);
  if (post && !PostMessageW(g_notify_window, YACA_WM_WAKE, 0, 0)) {
    EnterCriticalSection(&g_queue_lock);
    g_wake_posted = 0;
    LeaveCriticalSection(&g_queue_lock);
  }
}

/* Removes the oldest queued event.
 * @param none No arguments.
 * @return yaca_event*|NULL result Caller-owned event, or NULL when the queue is empty.
 * @ownership The dispatcher frees the payload and its containing event.
 */
static yaca_event *pop_event(void)
{
  yaca_event *event;
  EnterCriticalSection(&g_queue_lock);
  event = g_queue_head;
  if (event != NULL) {
    g_queue_bytes -= event->size;
    g_queue_head = event->next;
    if (g_queue_head == NULL) g_queue_tail = NULL;
  } else {
    g_wake_posted = 0;
  }
  LeaveCriticalSection(&g_queue_lock);
  return event;
}

/* Tells how much data waits for the Lua handler, so that a fast producer can pause.
 * @param none No arguments.
 * @return size_t result Payload bytes of all queued events.
 */
size_t yaca_events_backlog(void)
{
  size_t bytes;
  EnterCriticalSection(&g_queue_lock);
  bytes = g_queue_bytes;
  LeaveCriticalSection(&g_queue_lock);
  return bytes;
}

/* Drops queued UI messages for controls that have been destroyed before their ids can be reused.
 * @param retired const_unsigned_char* Map indexed by the retired handle ids.
 * @param count size_t Number of entries in the map.
 * @return void result Leaves other events in FIFO order.
 * @effect Removes matching UI events under the queue lock and frees their payloads.
 */
void yaca_discard_ui_events(const unsigned char *retired, size_t count)
{
  yaca_event *event, *previous = NULL;
  EnterCriticalSection(&g_queue_lock);
  event = g_queue_head;
  while (event != NULL) {
    yaca_event *next = event->next;
    if (event->id >= 0 && (size_t)event->id < count && retired[event->id] && strcmp(event->source, "ui") == 0) {
      if (previous != NULL) previous->next = next;
      else g_queue_head = next;
      if (g_queue_tail == event) g_queue_tail = previous;
      g_queue_bytes -= event->size;
      free(event->data);
      free(event);
    } else {
      previous = event;
    }
    event = next;
  }
  LeaveCriticalSection(&g_queue_lock);
}

/* Adds a traceback to a Lua error raised by the event handler.
 * @param L lua_State* Lua state whose top value is the error object.
 * @return int result Always 1: the traceback string.
 */
static int handler_traceback(lua_State *L)
{
  const char *message = lua_tostring(L, 1);
  luaL_traceback(L, L, message != NULL ? message : "(non-string error)", 1);
  return 1;
}

/* Deliver queued events in order, yielding to Windows between bursts of network or process output.
 * @param none No arguments.
 * @return void result Handler errors are shown in a message box, or printed by a script worker, and delivery continues.
 * @effect Calls into Lua on the UI thread.
 */
void yaca_events_dispatch(void)
{
  lua_State *L = g_main_state;
  yaca_event *event;
  if (L == NULL || g_handler_ref == LUA_NOREF || g_dispatching) return;
  g_dispatching = 1;
  DWORD began = GetTickCount();
  unsigned delivered = 0;
  while ((event = pop_event()) != NULL) {
    int base = lua_gettop(L);
    if (!lua_checkstack(L, 6)) {
      free(event->data);
      free(event);
      continue;
    }
    lua_pushcfunction(L, handler_traceback);
    lua_rawgeti(L, LUA_REGISTRYINDEX, g_handler_ref);
    lua_createtable(L, 0, 5);
    lua_pushstring(L, event->source);
    lua_setfield(L, -2, "source");
    lua_pushstring(L, event->type);
    lua_setfield(L, -2, "type");
    lua_pushinteger(L, event->id);
    lua_setfield(L, -2, "id");
    lua_pushinteger(L, (lua_Integer)event->number);
    lua_setfield(L, -2, "number");
    if (event->data != NULL) {
      lua_pushlstring(L, event->data, event->size);
      lua_setfield(L, -2, "data");
      if (!strcmp(event->source, "secret")) mbedtls_platform_zeroize(event->data, event->size);
    }
    int dropped = !strcmp(event->source, "ui") &&
        (!strcmp(event->type, "drop") || !strcmp(event->type, "tabdrop")) ? event->id : 0;
    free(event->data);
    free(event);
    int status = lua_pcall(L, 1, 0, base + 1);
    if (dropped) yaca_ui_finish_drop(dropped);
    if (status != LUA_OK) {
      WCHAR *wide;
      size_t length = 0;
      const char *message = lua_tolstring(L, -1, &length);
      if (g_worker_wait) {
        printf("%s\n", message != NULL ? message : "Unknown error");
      } else {
        wide = message != NULL ? yaca_wide(message, length) : NULL;
        MessageBoxW(NULL, wide != NULL ? wide : L"Unknown error", L"yaca", MB_ICONERROR | MB_OK);
        free(wide);
      }
    }
    lua_settop(L, base);
    if (++delivered >= 96 || GetTickCount() - began >= 10) {
      /* Reserve the next delivery before yielding, including when a producer appends concurrently. */
      if (PostMessageW(g_notify_window, YACA_WM_WAKE, 0, 0)) break;
    }
  }
  g_dispatching = 0;
}

/* Tells whether cooperative work waits for a moment without window messages.
 * @param none No arguments.
 * @return int result Nonzero while at least one ticket is waiting.
 */
int yaca_events_waiting(void)
{
  return g_idle_count != 0;
}

/* Delivers the oldest ticket, one per call, so that input and painting come first again.
 * @param none No arguments.
 * @return void result Does nothing without a ticket or inside an event handler.
 * @effect Releases the timer with the last ticket and calls into Lua on the UI thread.
 */
void yaca_events_idle(void)
{
  if (!g_idle_count || g_dispatching) return;
  int id = g_idle[g_idle_first];
  g_idle_first = (g_idle_first + 1) % IDLE_SLOTS;
  if (!--g_idle_count) KillTimer(g_notify_window, IDLE_TIMER);
  yaca_event_push("tick", id, "idle", 0, NULL, 0);
  yaca_events_dispatch();
}

/* Lua: events_idle(id) asks for one "tick" event as soon as this thread has no window message left.
 * Win32 timers fire about every 16 ms at best, which would leave long work waiting most of the time.
 * @param L lua_State* Lua state holding the ticket number returned with the event.
 * @return int result 1 value: true, or false when no ticket can be taken.
 * @effect Arms a slow timer too: message boxes, menus and window moves run loops of their own.
 */
static int l_events_idle(lua_State *L)
{
  int id = (int)luaL_checkinteger(L, 1);
  int taken = g_notify_window != NULL && g_idle_count < IDLE_SLOTS && SetTimer(g_notify_window, IDLE_TIMER, 10, NULL) != 0;
  if (taken) g_idle[(g_idle_first + g_idle_count++) % IDLE_SLOTS] = id;
  lua_pushboolean(L, taken);
  return 1;
}

/* Lua: events_set_handler(fn) registers the single function receiving every event table.
 * @param L lua_State* Lua state; argument 1 is the handler function.
 * @return int result 0 values.
 * @effect Replaces any previous handler reference in the registry.
 */
static int l_events_set_handler(lua_State *L)
{
  luaL_checktype(L, 1, LUA_TFUNCTION);
  if (g_handler_ref != LUA_NOREF) luaL_unref(L, LUA_REGISTRYINDEX, g_handler_ref);
  lua_pushvalue(L, 1);
  g_handler_ref = luaL_ref(L, LUA_REGISTRYINDEX);
  yaca_set_main_state(L);
  return 0;
}

/* Lua: events_wait(ms) lets a script worker, which has no message loop, receive its network events and timers.
 * @param L lua_State* Lua state holding the longest wait in milliseconds. The event handler runs on this state.
 * @return int result No values.
 * @effect Waits for a window message or the time limit, then delivers everything queued so far.
 * @error Raises without a free timer, or when called from an event handler, which could never be entered again.
 */
static int l_events_wait(lua_State *L)
{
  lua_Integer limit = luaL_checkinteger(L, 1);
  lua_State *previous = g_main_state;
  MSG message;
  UINT_PTR timer;
  if (g_dispatching) return luaL_error(L, "events_wait is not available inside an event handler");
  timer = SetTimer(NULL, 0, limit < 10 ? 10 : limit > 60000 ? 60000 : (UINT)limit, NULL);
  if (timer == 0) return luaL_error(L, "could not start a timer");
  g_main_state = L;
  g_worker_wait = 1;
  /* The timer has no window, so its message only ends the wait. */
  if (GetMessageW(&message, NULL, 0, 0) > 0) DispatchMessageW(&message);
  KillTimer(NULL, timer);
  while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) DispatchMessageW(&message);
  yaca_events_dispatch();
  g_worker_wait = 0;
  g_main_state = previous;
  return 0;
}

/* Lua: events_post(source, id, type, number?, data?) queues an event from Lua itself.
 * @param L lua_State* Lua state holding the event fields.
 * @return int result 0 values.
 * @effect Wakes the message loop so the event is delivered on a later dispatch.
 */
static int l_events_post(lua_State *L)
{
  size_t size = 0;
  const char *source = luaL_checkstring(L, 1);
  int id = (int)luaL_checkinteger(L, 2);
  const char *type = luaL_checkstring(L, 3);
  long long number = (long long)luaL_optinteger(L, 4, 0);
  const char *data = luaL_optlstring(L, 5, NULL, &size);
  yaca_event_push(source, id, type, number, data, size);
  return 0;
}

/* Lua: timer_start(id, milliseconds) starts or restarts a repeating timer event.
 * @param L lua_State* Lua state holding the timer id and interval.
 * @return int result 1 value: true on success, false otherwise.
 * @effect Arms a Win32 timer on the notify window.
 */
static int l_timer_start(lua_State *L)
{
  UINT_PTR id = (UINT_PTR)luaL_checkinteger(L, 1);
  UINT interval = (UINT)luaL_checkinteger(L, 2);
  lua_pushboolean(L, g_notify_window != NULL && SetTimer(g_notify_window, id, interval, NULL) != 0);
  return 1;
}

/* Lua: timer_stop(id) cancels a timer started with timer_start.
 * @param L lua_State* Lua state holding the timer id.
 * @return int result 0 values.
 * @effect Disarms the Win32 timer when it exists.
 */
static int l_timer_stop(lua_State *L)
{
  if (g_notify_window != NULL) KillTimer(g_notify_window, (UINT_PTR)luaL_checkinteger(L, 1));
  return 0;
}

/* Lua: text_decode(bytes, codepage) converts legacy code page bytes to UTF-8.
 * @param L lua_State* Lua state; argument 1 is the bytes, argument 2 is "oem", "ansi" or a number.
 * @return int result 1 value: the UTF-8 text, or the original bytes when conversion fails.
 */
static int l_text_decode(lua_State *L)
{
  size_t length = 0;
  const char *bytes = luaL_checklstring(L, 1, &length);
  UINT codepage = CP_OEMCP;
  int units;
  WCHAR *wide, line[512];
  if (lua_type(L, 2) == LUA_TNUMBER) codepage = (UINT)lua_tointeger(L, 2);
  else if (lua_type(L, 2) == LUA_TSTRING && strcmp(lua_tostring(L, 2), "ansi") == 0) codepage = CP_ACP;
  if (length == 0 || length > 0x3fffffff) {
    lua_pushvalue(L, 1);
    return 1;
  }
  /* Logs are converted line by line. A line this short never has more units than bytes. */
  units = length <= 512 ? MultiByteToWideChar(codepage, 0, bytes, (int)length, line, 512) : 0;
  if (units > 0) {
    yaca_push_wide(L, line, units);
    return 1;
  }
  units = MultiByteToWideChar(codepage, 0, bytes, (int)length, NULL, 0);
  wide = units > 0 ? (WCHAR *)malloc((size_t)units * sizeof(WCHAR)) : NULL;
  if (wide == NULL || MultiByteToWideChar(codepage, 0, bytes, (int)length, wide, units) != units) {
    free(wide);
    lua_pushvalue(L, 1);
    return 1;
  }
  yaca_push_wide(L, wide, units);
  free(wide);
  return 1;
}

/* Pushes a file name from an archive that does not say in which encoding the name is.
 * @param L lua_State* Lua state receiving the value.
 * @param name const_char* Stored bytes.
 * @param size size_t Number of bytes.
 * @param ansi UINT Code page of the computer.
 * @param single UINT Code page for a name of single-byte characters: that of the console in ZIP files, else ansi.
 * @return void result Pushes one string: valid UTF-8 as it is, else the name in the double-byte code page of the computer.
 *         On another computer Chinese names are recognized by their common characters, as no other language has them.
 */
void yaca_push_stored_name(lua_State *L, const char *name, size_t size, UINT ansi, UINT single)
{
  int asian = ansi == 932 || ansi == 936 || ansi == 949 || ansi == 950, chinese = 1, units;
  UINT page;
  WCHAR *wide;
  if (size == 0 || size > 0xFFFF || (yaca_valid_utf8(name, size) && !yaca_double_byte(name, size, ansi))) {
    lua_pushlstring(L, name, size);
    return;
  }
  for (size_t at = 0; at < size; ++at) {
    unsigned char lead = (unsigned char)name[at];
    if (lead < 0x80) continue;
    if (lead < 0xB0 || lead > 0xF7 || at + 1 >= size || (unsigned char)name[at + 1] < 0xA1) { chinese = 0; break; }
    ++at;
  }
  page = asian ? ansi : chinese ? 936 : single;
  wide = (WCHAR *)lua_newuserdatauv(L, (size + 1) * sizeof(WCHAR), 0);
  units = MultiByteToWideChar(page, MB_ERR_INVALID_CHARS, name, (int)size, wide, (int)size);
  if (units <= 0) units = MultiByteToWideChar(936, MB_ERR_INVALID_CHARS, name, (int)size, wide, (int)size);
  if (units <= 0) units = MultiByteToWideChar(page, 0, name, (int)size, wide, (int)size);
  if (units > 0) yaca_push_wide(L, wide, units);
  else lua_pushlstring(L, name, size);
  lua_remove(L, -2);
}

/* Lua: text_name(bytes) converts a file name from a ZIP file that does not mark it as UTF-8.
 * @param L lua_State* Lua state; argument 1 is the bytes, arguments 2 and 3 replace the code pages of the computer in a test.
 * @return int result 1 value: the name in UTF-8.
 */
static int l_text_name(lua_State *L)
{
  size_t length;
  const char *bytes = luaL_checklstring(L, 1, &length);
  yaca_push_stored_name(L, bytes, length, (UINT)luaL_optinteger(L, 2, GetACP()), (UINT)luaL_optinteger(L, 3, GetOEMCP()));
  return 1;
}

/* Lua: text_double(bytes, codepage) recognizes text in a double-byte code page that happens to be valid UTF-8.
 * @param L lua_State* Lua state; argument 1 is valid UTF-8, argument 2 is "oem" or "ansi".
 * @return int result 1 value: true when the bytes are more likely in the code page.
 */
static int l_text_double(lua_State *L)
{
  size_t length;
  const char *bytes = luaL_checklstring(L, 1, &length);
  lua_pushboolean(L, yaca_double_byte(bytes, length, strcmp(luaL_checkstring(L, 2), "ansi") == 0 ? GetACP() : GetOEMCP()));
  return 1;
}

/* Convert edited text to a Windows code page. The caller checks an exact round trip.
 * @param L lua_State* UTF-8 editor text and optional numeric code page, defaulting to the system ANSI page.
 * @return int result One byte string or nil when the conversion is unavailable.
 * @ownership Releases the UTF-16 conversion. Temporary output belongs to Lua.
 * @error Raises for invalid Unicode input.
 */
static int l_text_ansi(lua_State *L)
{
  UINT cp = (UINT)luaL_optinteger(L, 2, CP_ACP);
  WCHAR *text = yaca_check_wide(L, 1);
  int bytes = WideCharToMultiByte(cp, 0, text, -1, NULL, 0, NULL, NULL);
  char *output = bytes > 0 ? lua_newuserdatauv(L, bytes, 0) : NULL;
  if (output && WideCharToMultiByte(cp, 0, text, -1, output, bytes, NULL, NULL) == bytes)
    lua_pushlstring(L, output, bytes - 1);
  else lua_pushnil(L);
  free(text);
  return 1;
}

/* Convert an editor buffer to or from UTF-16 without its byte order mark.
 * @param L lua_State* Bytes, true for encoding from UTF-8, true for big-endian words.
 * @return int result One byte string or nil for odd length, embedded NUL or invalid surrogate pairs.
 * @ownership Uses a bounded temporary array managed by Lua or frees the converted Windows text.
 * @error Rejects oversized buffers and invalid input types.
 */
static int l_text_utf16(lua_State *L)
{
  size_t length;
  const unsigned char *data = (const unsigned char *)luaL_checklstring(L, 1, &length);
  int encode = lua_toboolean(L, 2), be = lua_toboolean(L, 3);
  luaL_argcheck(L, length <= 8388608, 1, "text too large");
  if (!encode && (length & 1)) { lua_pushnil(L); return 1; }
  WCHAR *wide = encode ? yaca_check_wide(L, 1) : lua_newuserdatauv(L, length + 2, 0);
  if (encode) length = wcslen(wide) * 2;
  int pending = 0;
  for (size_t i = 0; i < length / 2; ++i) {
    unsigned u = encode ? wide[i] : data[2*i+be] | ((unsigned)data[2*i+1-be] << 8);
    if (!u || (pending != (u >= 0xdc00 && u <= 0xdfff))) {
      if (encode) free(wide);
      lua_pushnil(L);
      return 1;
    }
    pending = (u >= 0xd800 && u <= 0xdbff);
    wide[i] = encode && be ? (WCHAR)((u << 8) | (u >> 8)) : (WCHAR)u;
  }
  if (pending) lua_pushnil(L);
  else if (encode) lua_pushlstring(L, (const char *)wide, length);
  else yaca_push_wide(L, wide, (int)(length / 2));
  if (encode) free(wide);
  return 1;
}

/* Decode a bounded zlib stream from a loose object or the start of a packed Git entry.
 * @param L lua_State* Compressed bytes and maximum uncompressed size.
 * @return int result One uncompressed byte string or nil for a damaged, incomplete or oversized object.
 * @ownership The bounded scratch buffer is managed by Lua.
 * @error Rejects input or output bounds above four MiB.
 */
static int l_inflate(lua_State *L)
{
  size_t length;
  const unsigned char *bytes = (const unsigned char *)luaL_checklstring(L, 1, &length);
  lua_Integer limit = luaL_checkinteger(L, 2);
  luaL_argcheck(L, length <= 4194304 && limit > 0 && limit <= 4194304, 2, "invalid object size");
  uLongf count = (uLongf)limit;
  unsigned char *buffer = lua_newuserdatauv(L, count, 0);
  if (uncompress(buffer, &count, bytes, (uLong)length) == Z_OK) lua_pushlstring(L, (char *)buffer, count);
  else lua_pushnil(L);
  return 1;
}

/* Provide script-level zlib compression or CRC-32 for an already bounded memory buffer.
 * @param L lua_State* Source bytes and optional CRC-only flag.
 * @return int result Compressed bytes, checksum integer or nil on compression failure.
 * @ownership Output storage is owned by Lua.
 * @error Rejects buffers larger than four MiB.
 */
static int l_deflate(lua_State *L)
{
  size_t length;
  const Bytef *data = (const Bytef *)luaL_checklstring(L, 1, &length);
  luaL_argcheck(L, length <= 4194304, 1, "input too large");
  if (lua_toboolean(L, 2)) {
    lua_pushinteger(L, (lua_Integer)crc32(0, data, (uInt)length));
    return 1;
  }
  uLongf size = compressBound((uLong)length);
  Bytef *out = lua_newuserdatauv(L, size, 0);
  if (compress2(out, &size, data, (uLong)length, Z_DEFAULT_COMPRESSION) == Z_OK)
    lua_pushlstring(L, (const char *)out, size);
  else lua_pushnil(L);
  return 1;
}

/* Inflate one bounded ZIP member and verify its size, input consumption and CRC before any file write.
 * @param L lua_State* Member bytes, declared plain size, expected CRC and ZIP method (0 or 8).
 * @return int result Uncompressed bytes or nil for any stream, length or checksum failure.
 * @ownership Lua owns the output buffer. The inflater is closed before any Lua allocation.
 * @error Rejects sizes outside the limits of the portable archive reader.
 */
static int l_zip_member(lua_State *L)
{
  size_t length;
  const Bytef *input = (const Bytef *)luaL_checklstring(L, 1, &length);
  lua_Integer expected = luaL_checkinteger(L, 2);
  uLong checksum = (uLong)luaL_checkinteger(L, 3);
  int method = (int)luaL_checkinteger(L, 4);
  luaL_argcheck(L, length <= 67108864 && expected >= 0 && expected <= 33554432, 2, "invalid ZIP size");
  const Bytef *plain = input;
  int valid = method == 0 && length == (size_t)expected;
  if (method == 8) {
    z_stream stream = {0};
    Bytef *output = lua_newuserdatauv(L, (size_t)expected + 1, 0);
    stream.next_in = (Bytef *)input;
    stream.avail_in = (uInt)length;
    stream.next_out = output;
    stream.avail_out = (uInt)expected + 1;
    if (inflateInit2(&stream, -MAX_WBITS) == Z_OK) {
      valid = inflate(&stream, Z_FINISH) == Z_STREAM_END && stream.total_out == (uLong)expected && !stream.avail_in;
      inflateEnd(&stream);
    }
    plain = output;
  }
  if (valid && crc32(0, plain, (uInt)expected) == checksum) lua_pushlstring(L, (const char *)plain, (size_t)expected);
  else lua_pushnil(L);
  return 1;
}

/* Lua: now_ms() returns the low 32 bits of the system uptime in milliseconds.
 * @param L lua_State* Lua state receiving the value.
 * @return int result 1 value: milliseconds since system start (wraps after 49.7 days).
 */
static int l_now_ms(lua_State *L)
{
  lua_pushinteger(L, (lua_Integer)GetTickCount());
  return 1;
}

/* Lua: random_bytes(count) returns cryptographically random bytes.
 * @param L lua_State* Lua state holding the byte count (1..256).
 * @return int result 1 value: the bytes, or 2 values nil and an error message.
 * @error Raises if the requested byte count is not an integer from 1 through 256.
 */
static int l_random_bytes(lua_State *L)
{
  HCRYPTPROV provider;
  BYTE buffer[256];
  lua_Integer count = luaL_checkinteger(L, 1);
  luaL_argcheck(L, count >= 1 && count <= 256, 1, "count must be 1..256");
  if (!CryptAcquireContextW(&provider, NULL, NULL, PROV_RSA_FULL, CRYPT_VERIFYCONTEXT | CRYPT_SILENT)) {
    return yaca_push_win_error(L, "CryptAcquireContext", GetLastError());
  }
  if (!CryptGenRandom(provider, (DWORD)count, buffer)) {
    DWORD code = GetLastError();
    CryptReleaseContext(provider, 0);
    return yaca_push_win_error(L, "CryptGenRandom", code);
  }
  CryptReleaseContext(provider, 0);
  lua_pushlstring(L, (const char *)buffer, (size_t)count);
  return 1;
}

/* @struct power_reason Layout of the Windows REASON_CONTEXT with a simple text, absent from the XP headers.
 * @field version ULONG Always 0.
 * @field flags DWORD 1 when text holds the reason.
 * @field text WCHAR* Reason shown by "powercfg /requests".
 * @field unused void*[3] Room of the larger alternative in the same union.
 */
typedef struct power_reason {
  ULONG version;
  DWORD flags;
  WCHAR *text;
  void *unused[3];
} power_reason;

/* PowerCreateRequest, available since Windows 7.
 * @param reason power_reason* Reason of the new request.
 * @return HANDLE result Request, or NULL or INVALID_HANDLE_VALUE on failure.
 */
typedef HANDLE (WINAPI *power_create_fn)(power_reason *reason);
/* PowerSetRequest and PowerClearRequest, available since Windows 7.
 * @param request HANDLE Request from PowerCreateRequest.
 * @param type int 1 keeps the system on; 3 also keeps the process running in connected standby, since Windows 8.
 * @return BOOL result Non-zero on success.
 */
typedef BOOL (WINAPI *power_change_fn)(HANDLE request, int type);
/* SetThreadExecutionState, the only choice before Windows 7.
 * @param state DWORD ES_CONTINUOUS, alone or with ES_SYSTEM_REQUIRED.
 * @return DWORD result Previous state, or 0 on failure.
 */
typedef DWORD (WINAPI *execution_state_fn)(DWORD state);

/* Lua: power_hold(active) keeps the computer from falling asleep by itself while a task runs.
 * @param L lua_State* One boolean: true to hold, false to release. The display may still turn off.
 * @return int result One boolean: true when Windows accepted the change.
 * @effect Changes the power request of this process. Windows withdraws it when the process ends.
 */
static int l_power_hold(lua_State *L)
{
  static HANDLE request;
  static WCHAR reason_text[] = L"yaca is running a task";
  HMODULE kernel = GetModuleHandleW(L"kernel32.dll");
  power_create_fn create = (power_create_fn)(void *)GetProcAddress(kernel, "PowerCreateRequest");
  power_change_fn hold = (power_change_fn)(void *)GetProcAddress(kernel, "PowerSetRequest");
  power_change_fn release = (power_change_fn)(void *)GetProcAddress(kernel, "PowerClearRequest");
  int active = lua_toboolean(L, 1), done = 0;
  if (create && hold && release) {
    if (!request) {
      power_reason reason;
      memset(&reason, 0, sizeof(reason));
      reason.flags = 1;
      reason.text = reason_text;
      request = create(&reason);
      if (request == INVALID_HANDLE_VALUE) request = NULL;
    }
    if (request) {
      power_change_fn change = active ? hold : release;
      done = change(request, 1) != 0;
      change(request, 3); /* Unknown to Windows 7, which needs nothing more. */
    }
  }
  if (!done) {
    execution_state_fn state = (execution_state_fn)(void *)GetProcAddress(kernel, "SetThreadExecutionState");
    done = state && state(0x80000000u | (active ? 1u : 0u)) != 0;
  }
  lua_pushboolean(L, done);
  return 1;
}

/* Lua: text_breaks(bytes[, after_cr]) counts the line ends in a block of text: LF, CR, or both together as one.
 * @param L lua_State* Lua state; argument 2 is true when the byte before the block was a CR.
 * @return int result 3 values: the number of line ends, the length of the block up to the last complete one, and whether
 * the block has any byte above ASCII. A CR in the last place is counted, but its LF may follow in the next block, so the
 * length leaves it out.
 */
static int l_text_breaks(lua_State *L)
{
  size_t length, last = 0;
  const unsigned char *bytes = (const unsigned char *)luaL_checklstring(L, 1, &length);
  int after_cr = lua_toboolean(L, 2);
  unsigned char bits = 0;
  lua_Integer count = 0;
  for (size_t i = 0; i < length; ++i) {
    unsigned char c = bytes[i];
    bits |= c;
    if (c > '\r') { after_cr = 0; continue; }
    if (c == '\n') { count += !after_cr; last = i + 1; }
    else if (c == '\r') { ++count; if (i + 1 < length) last = i + 1; }
    after_cr = c == '\r';
  }
  lua_pushinteger(L, count);
  lua_pushinteger(L, (lua_Integer)last);
  lua_pushboolean(L, bits > 127);
  return 3;
}

/* Lua: text_lf(bytes) makes every line end a single LF. A replacement by a Lua pattern looks at each byte on its own and
 * takes several times as long.
 * @param L lua_State* Lua state holding the text.
 * @return int result 1 value: the same string when it has no CR, otherwise a converted copy.
 */
static int l_text_lf(lua_State *L)
{
  size_t length;
  const char *from = luaL_checklstring(L, 1, &length), *end = from + length;
  const char *cr = memchr(from, '\r', length);
  if (!cr) {
    lua_settop(L, 1);
    return 1;
  }
  luaL_Buffer buffer;
  char *start = luaL_buffinitsize(L, &buffer, length), *to = start;
  while (cr) {
    memcpy(to, from, (size_t)(cr - from));
    to += cr - from;
    *to++ = '\n';
    from = cr + 1;
    if (from < end && *from == '\n') ++from;
    cr = memchr(from, '\r', (size_t)(end - from));
  }
  memcpy(to, from, (size_t)(end - from));
  luaL_pushresultsize(&buffer, (size_t)(to - start) + (size_t)(end - from));
  return 1;
}

/* Measures the character that begins with a byte above ASCII.
 * @param p const_unsigned_char* First byte.
 * @param end const_unsigned_char* End of the text.
 * @param need int* Receives the length announced by the first byte, or 1 when it cannot begin a character.
 * @return int have Bytes present of a well-formed character, at least 1.
 */
static int utf8_piece(const unsigned char *p, const unsigned char *end, int *need)
{
  unsigned char lead = *p;
  int have = 1;
  *need = lead >= 0xC2 && lead <= 0xDF ? 2 : lead >= 0xE0 && lead <= 0xEF ? 3 : lead >= 0xF0 && lead <= 0xF4 ? 4 : 1;
  while (have < *need && p + have < end && (p[have] & 0xC0) == 0x80) ++have;
  if (have > 1 && ((lead == 0xE0 && p[1] < 0xA0) || (lead == 0xED && p[1] > 0x9F) || (lead == 0xF0 && p[1] < 0x90)
      || (lead == 0xF4 && p[1] > 0x8F))) have = 1;
  return have;
}

/* Writes a line of UTF-8 in which single characters were cut, as by a program that shortens text by its bytes. Text in a
 * code page takes this form only by a rare accident: what is left of a cut character is the beginning or the end of one,
 * whole characters stand on both sides of it, and there are at least two of them for each cut. One is enough when the line
 * is no text of a double-byte page either, because a character of that page would be cut as well.
 * @param text const_char* Line that is not valid UTF-8.
 * @param size size_t Number of bytes.
 * @param page UINT Code page the line would otherwise be read with. A double-byte page often forms two-byte characters
 * of UTF-8 by chance, so these count only beside a single-byte page.
 * @param out char* Receives the line with U+FFFD for each cut. Holds at least three times as many bytes.
 * @return size_t length Bytes written, or 0 when the line has another form.
 */
static size_t write_cut(const char *text, size_t size, UINT page, char *out)
{
  const unsigned char *p = (const unsigned char *)text, *end = p + size;
  size_t whole = 0, cuts = 0, length = 0;
  CPINFO info;
  int narrow = GetCPInfo(page, &info) && info.MaxCharSize == 1, cut = 0;
  while (p < end) {
    int need, have;
    if (*p < 0x80) {
      out[length++] = (char)*p++;
      cut = 0;
      continue;
    }
    have = utf8_piece(p, end, &need);
    if (need > 1 && have == need) {
      memcpy(out + length, p, (size_t)need);
      length += (size_t)need;
      p += need;
      cut = 0;
      if (need > 2 || narrow) ++whole;
      continue;
    }
    if (cut || (need == 1 && *p > 0xBF) || (need == 2 && !narrow)) return 0;
    if (need == 1) while (have < 3 && p + have < end && (p[have] & 0xC0) == 0x80) ++have;
    memcpy(out + length, "\xEF\xBF\xBD", 3);
    length += 3;
    p += have;
    ++cuts;
    cut = 1;
  }
  if (whole >= 2 && whole >= 2 * cuts) return length;
  return !narrow && whole >= 1 && whole >= cuts && MultiByteToWideChar(page, MB_ERR_INVALID_CHARS, text, (int)size, NULL, 0) == 0
      ? length : 0;
}

/* Lua: text_cut(line) repairs a line of console output that is UTF-8 with single characters cut by their bytes.
 * @param L lua_State* Lua state holding a line that is not valid UTF-8.
 * @return int result 1 value: the line with U+FFFD for each cut, or nil when it is more likely text in the console page.
 * @error Raises when memory runs out.
 */
static int l_text_cut(lua_State *L)
{
  size_t size;
  const char *bytes = luaL_checklstring(L, 1, &size);
  luaL_Buffer out;
  char *room = luaL_buffinitsize(L, &out, size * 3);
  size_t length = write_cut(bytes, size, GetOEMCP(), room);
  luaL_pushresultsize(&out, length);
  if (length == 0) lua_pushnil(L);
  return 1;
}

/* Lua: text_lines(bytes) converts the lines that are not UTF-8 from the ANSI code page to UTF-8. Programs that write to
 * one log do not always agree on its encoding, so each line is taken for itself. A line of UTF-8 with cut characters
 * keeps its text.
 * @param L lua_State* Lua state holding whole lines with any line ends.
 * @return int result 1 value: the same string when every line was UTF-8, otherwise a converted copy.
 * @ownership Releases the UTF-16 form of a long line before the next call into Lua.
 * @error Raises when memory runs out.
 */
static int l_text_lines(lua_State *L)
{
  size_t size, at = 0, copied = 0;
  const char *bytes = luaL_checklstring(L, 1, &size);
  luaL_Buffer out;
  luaL_buffinit(L, &out);
  while (at < size) {
    size_t stop = at;
    int bits = 0;
    for (; stop < size && bytes[stop] != '\n' && bytes[stop] != '\r'; ++stop) bits |= (unsigned char)bytes[stop];
    int valid = bits <= 127 || yaca_valid_utf8(bytes + at, stop - at);
    if (!valid || (bits > 127 && yaca_double_byte(bytes + at, stop - at, GetACP()))) {
      /* A line has at most as many units as bytes, and a unit at most three bytes of UTF-8. */
      size_t length = stop - at;
      WCHAR line[512], *wide = line;
      if (length > 0x20000000) return luaL_error(L, "line too long");
      luaL_addlstring(&out, bytes + copied, at - copied);
      char *room = luaL_prepbuffsize(&out, length * 3);
      size_t repaired = valid ? 0 : write_cut(bytes + at, length, GetACP(), room);
      copied = stop;
      if (repaired > 0) {
        luaL_addsize(&out, repaired);
        at = stop + 1;
        continue;
      }
      if (length > 512) wide = (WCHAR *)malloc(length * sizeof(WCHAR));
      int units = wide != NULL ? MultiByteToWideChar(CP_ACP, 0, bytes + at, (int)length, wide, (int)length) : 0;
      int written = units > 0 ? yaca_to_utf8(wide, units, room, (int)length * 3) : 0;
      if (wide != line) free(wide);
      if (written <= 0) return luaL_error(L, "text conversion failed");
      luaL_addsize(&out, (size_t)written);
    }
    at = stop + 1;
  }
  if (copied == 0) lua_settop(L, 1);
  else {
    luaL_addlstring(&out, bytes + copied, size - copied);
    luaL_pushresult(&out);
  }
  return 1;
}

static const luaL_Reg core_functions[] = {
  {"events_set_handler", l_events_set_handler},
  {"events_post", l_events_post},
  {"events_wait", l_events_wait},
  {"events_idle", l_events_idle},
  {"timer_start", l_timer_start},
  {"timer_stop", l_timer_stop},
  {"text_decode", l_text_decode},
  {"text_ansi", l_text_ansi},
  {"text_utf16", l_text_utf16},
  {"text_breaks", l_text_breaks},
  {"text_lf", l_text_lf},
  {"text_lines", l_text_lines},
  {"text_double", l_text_double},
  {"text_error", l_text_error},
  {"text_name", l_text_name},
  {"text_cut", l_text_cut},
  {"inflate", l_inflate},
  {"deflate", l_deflate},
  {"zip_member", l_zip_member},
  {"now_ms", l_now_ms},
  {"power_hold", l_power_hold},
  {"random_bytes", l_random_bytes},
  {NULL, NULL}
};

/* Registers the event queue Lua functions into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions in place.
 */
void yaca_open_events(lua_State *L)
{
  luaL_setfuncs(L, core_functions, 0);
}

/* Opens the yaca.native module with every subsystem registered.
 * @param L lua_State* Lua state requiring the module.
 * @return int result Always 1: the module table.
 * @error Raises a Lua error when the notify window cannot be created.
 */
int luaopen_yaca_native(lua_State *L)
{
  if (!yaca_events_init()) return luaL_error(L, "cannot create the yaca notify window");
  /* A disk that is gone, empty or write-protected is an ordinary error here. By default Windows asks in a window of its
   * own whether to try again, and the thread that touched the disk waits for the answer. Commands started from here
   * inherit this. */
  const UINT quiet = SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX;
  SetErrorMode(quiet | SetErrorMode(quiet));
  lua_newtable(L);
  yaca_open_events(L);
  yaca_open_ui(L);
  yaca_open_markdown(L);
  yaca_open_xml(L);
  yaca_open_fs(L);
  yaca_open_archive(L);
  yaca_open_navigation(L);
  yaca_open_backup(L);
  yaca_open_secret(L);
  yaca_open_proc(L);
  yaca_open_reach(L);
  yaca_open_net(L);
  yaca_open_sound(L);
  yaca_open_scriptlib(L);
  lua_pushliteral(L, "yaca.native 1");
  lua_setfield(L, -2, "abi");
  lua_pushliteral(L, LUA_RELEASE);
  lua_setfield(L, -2, "lua_release");
  return 1;
}
