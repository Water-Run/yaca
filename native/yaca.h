/*
Author: WaterRun
Date: 2026-12-30
File: yaca.h
Description: Shared declarations for the yaca native layer: UTF-8/UTF-16 helpers, the cross-thread event queue and per-subsystem Lua registration.
*/

#ifndef YACA_H
#define YACA_H

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0501
#endif
#ifndef WINVER
#define WINVER 0x0501
#endif
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif

#define INCL_WINSOCK_API_TYPEDEFS 1
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <stddef.h>
#include "clock64.h"

#include "lua.h"
#include "lauxlib.h"

/* Private window message posted to the hidden notify window whenever the event queue becomes non-empty. */
#define YACA_WM_WAKE (WM_APP + 0x51)

/* Converts UTF-8 to UTF-16 in the same way on every Windows. Older versions let damaged text pass.
 * @param text const_char* UTF-8 input.
 * @param bytes int Number of input bytes.
 * @param out WCHAR* Receives the units without a terminator, or NULL to count them.
 * @param room int Units that fit into out.
 * @return int result Number of units, 0 for empty or invalid text or too little room.
 */
int yaca_from_utf8(const char *text, int bytes, WCHAR *out, int room);

/* Converts UTF-16 to UTF-8 in the same way on every Windows. A surrogate without its partner becomes U+FFFD, since older
 * versions make invalid UTF-8 of it.
 * @param wide const_WCHAR* UTF-16 input.
 * @param length int Number of units, or -1 for terminated input, whose terminator is converted and counted as well.
 * @param out char* Receives the bytes, or NULL to count them.
 * @param room int Bytes that fit into out.
 * @return int result Number of bytes, 0 for empty input or too little room.
 */
int yaca_to_utf8(const WCHAR *wide, int length, char *out, int room);

/* Converts UTF-8 bytes to a newly allocated NUL-terminated UTF-16 string.
 * @param text const_char* UTF-8 input bytes; Win32 string callers require NUL-free text.
 * @param length size_t Number of input bytes to convert.
 * @return WCHAR*|NULL result Caller-owned string released with free(), or NULL on invalid UTF-8 or allocation failure.
 * @ownership The caller frees the returned buffer.
 */
WCHAR *yaca_wide(const char *text, size_t length);

/* Converts a UTF-16 string to newly allocated UTF-8 bytes.
 * @param wide const_WCHAR* UTF-16 input.
 * @param length int Number of WCHAR units, or -1 for a NUL-terminated input.
 * @param out_length size_t* Receives the UTF-8 byte count excluding the terminator; may be NULL.
 * @return char*|NULL result Caller-owned NUL-terminated UTF-8 released with free(), or NULL on failure.
 * @ownership The caller frees the returned buffer.
 */
char *yaca_utf8(const WCHAR *wide, int length, size_t *out_length);

/* Tells whether bytes form valid UTF-8 as PCRE2 and utf8.len define it, without overlong forms, surrogates or values
 * above U+10FFFF.
 * @param text const_char* Bytes to check.
 * @param size size_t Number of bytes.
 * @return int result Non-zero for valid text.
 */
int yaca_valid_utf8(const char *text, size_t size);
/* Tells whether valid UTF-8 is more likely text in a double-byte code page.
 * @param text const_char* Valid UTF-8.
 * @param size size_t Number of bytes.
 * @param page UINT Code page of the computer.
 * @return int result Non-zero for such text.
 */
int yaca_double_byte(const char *text, size_t size, UINT page);
/* Pushes a file name from an archive that does not say in which encoding the name is.
 * @param L lua_State* Lua state receiving the value.
 * @param name const_char* Stored bytes.
 * @param size size_t Number of bytes.
 * @param ansi UINT Code page of the computer.
 * @param single UINT Code page for a name of single-byte characters.
 * @return void result Pushes exactly one string.
 */
void yaca_push_stored_name(lua_State *L, const char *name, size_t size, UINT ansi, UINT single);
/* Pushes the name of an archive member as it was meant.
 * @param L lua_State* Lua state receiving the value.
 * @param name const_WCHAR* Name from libarchive.
 * @param format int Format code of the archive.
 * @return void result Pushes exactly one string.
 */
void yaca_push_member_name(lua_State *L, const WCHAR *name, int format);

/* Pushes a UTF-16 string onto the Lua stack as UTF-8.
 * @param L lua_State* Lua state receiving the value.
 * @param wide const_WCHAR* UTF-16 input.
 * @param length int Number of WCHAR units, or -1 for a NUL-terminated input.
 * @return void result Pushes exactly one string (empty on conversion failure).
 */
void yaca_push_wide(lua_State *L, const WCHAR *wide, int length);

/* Reads a required Lua string argument as a caller-owned UTF-16 copy.
 * @param L lua_State* Lua state holding the argument.
 * @param index int Stack index of the UTF-8 string argument.
 * @return WCHAR* result Caller-owned string released with free().
 * @ownership The caller frees the returned buffer.
 * @error Raises for a missing argument, embedded NUL, invalid UTF-8 or allocation failure.
 */
WCHAR *yaca_check_wide(lua_State *L, int index);

/* Converts two required NUL-free Lua string arguments to Win32 strings.
 * @param L lua_State* Lua state holding both UTF-8 arguments.
 * @param first int Stack index of the first argument.
 * @param second int Stack index of the second argument.
 * @param other WCHAR** Receives the second buffer on success.
 * @return WCHAR* result First UTF-16 buffer.
 * @ownership The caller frees both buffers on success.
 * @error Raises on invalid arguments or allocation failure before transferring either buffer.
 */
WCHAR *yaca_check_wide_pair(lua_State *L, int first, int second, WCHAR **other);

/* Pushes nil and a formatted Windows error message for the given code.
 * @param L lua_State* Lua state receiving the two values.
 * @param what const_char* Short ASCII description of the failed operation.
 * @param code DWORD Windows error code, usually from GetLastError().
 * @return int result Always 2, the number of pushed values.
 */
int yaca_push_win_error(lua_State *L, const char *what, DWORD code);

/* Writes exactly size bytes, including on a short successful Win32 write.
 * @param file HANDLE Open writable file.
 * @param bytes const_void* Input buffer, borrowed for this call.
 * @param size size_t Byte length.
 * @return int result 1 on completion, 0 on error with GetLastError() set.
 * @effect Writes to the caller's handle without closing it.
 */
int yaca_write_all(HANDLE file, const void *bytes, size_t size);

/* Match a regular Context file on a single open handle before copying, moving or deleting.
 * @param file HANDLE Borrowed read handle at offset zero, opened without following a reparse point.
 * @param expected const_unsigned_char* Optional raw 32-byte digest.
 * @param selection const_char* Optional five-DWORD identity and last-write FILETIME.
 * @param info BY_HANDLE_FILE_INFORMATION* Receives the metadata of the checked handle.
 * @return DWORD result Zero on a match, a Windows error on mismatch or I/O failure.
 * @effect Consumes the file from offset zero when a digest is supplied.
 */
DWORD yaca_check_revision(HANDLE file, const unsigned char *expected, const char *selection, BY_HANDLE_FILE_INFORMATION *info);

/* Initializes the event queue and its hidden notify window on the UI thread.
 * @param none No arguments.
 * @return int result 1 on success, 0 when the window class or window cannot be created.
 * @effect Creates a message-only window owned by the calling thread.
 */
int yaca_events_init(void);

/* Appends one event to the cross-thread queue and wakes the UI thread when needed.
 * @param source const_char* Event source name such as "ui", "http", "proc", "timer" or "tick".
 * @param id int Handle id the event belongs to.
 * @param type const_char* Event type within the source, such as "data" or "exit".
 * @param number long_long Numeric payload (status, exit code, size); 0 when unused.
 * @param data const_char* Optional payload bytes copied into the queue; may be NULL.
 * @param size size_t Payload byte count.
 * @return void result Drops the event before initialization or when allocation fails.
 * @effect Thread-safe; may post YACA_WM_WAKE to the notify window.
 */
void yaca_event_push(const char *source, int id, const char *type, long long number,
                     const char *data, size_t size);

/* Delivers all queued events to the registered Lua handler unless a delivery is already running.
 * @param none No arguments.
 * @return void result Lua errors raised by the handler are reported with a message box.
 * @effect Calls into Lua on the UI thread.
 */
void yaca_events_dispatch(void);

/* Tells how much data waits for the Lua handler.
 * @param none No arguments.
 * @return size_t result Payload bytes of all queued events.
 */
size_t yaca_events_backlog(void);

/* Tells whether cooperative work waits for a moment without window messages.
 * @param none No arguments.
 * @return int result Nonzero while at least one ticket of events_idle is waiting.
 */
int yaca_events_waiting(void);

/* Delivers the oldest ticket of events_idle. The message loop calls it once it has nothing else to do.
 * @param none No arguments.
 * @return void result Does nothing without a ticket or inside an event handler.
 * @effect Calls into Lua on the UI thread.
 */
void yaca_events_idle(void);

/* Removes queued UI events for handles retired by ui_destroy.
 * @param retired const_unsigned_char* Borrowed map with a nonzero entry for each retired id.
 * @param count size_t Number of entries in the map.
 * @return void result Other queued events keep their order.
 * @effect Removes matching events and releases the copies of their payloads.
 */
void yaca_discard_ui_events(const unsigned char *retired, size_t count);

/* Retire drag previews once the application has committed or declined the drop.
 * @param id int Source handle from a divider or tab drop event.
 * @return void result No return value.
 * @effect Restores the committed geometry and releases a matching tab overlay.
 */
void yaca_ui_finish_drop(int id);

/* Returns the hidden notify window used for wake-ups and timers.
 * @param none No arguments.
 * @return HWND result Notify window, or NULL before yaca_events_init succeeded.
 */
HWND yaca_events_window(void);

/* Registers the event queue Lua functions into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions to the table in place.
 */
void yaca_open_events(lua_State *L);

/* Registers the Win32 user interface functions into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions to the table in place.
 */
void yaca_open_ui(lua_State *L);

/* Retry a blank application self-test frame through the window's native print handler.
 * @param window HWND Self-test window or private fixture owned by the test caller.
 * @param memory HDC Destination device context with its bitmap selected.
 * @param pixels const_BYTE* DIB backing storage owned by the caller.
 * @param width int Image width in pixels.
 * @param height int Image height in pixels.
 * @param channels int Bytes per pixel in the DIB, three or four.
 * @return int result Nonzero when the middle of the image contains more than a single flat color.
 * @effect Flushes GDI and retries only a blank frame, without changing window activation.
 */
int yaca_check_capture(HWND window, HDC memory, const BYTE *pixels, int width, int height, int channels);

/* Print nonempty RichEdit controls missed by the Windows capture of this process.
 * @param owner HWND Private in-process frame or settings page.
 * @param bounds RECT Screen bounds used by the captured image.
 * @param memory HDC Destination context with the captured bitmap already selected.
 * @param pixels const_BYTE* Captured bitmap storage owned by the caller.
 * @param channels int Three for bottom-up BGR or four for top-down BGRX.
 * @param editors int Nonzero to include the test script editor.
 * @return int result Extra native print passes, or -1 if text remains absent.
 * @effect Draws only on the capture, restoring the caller's context after printing.
 */
int yaca_capture_documents(HWND owner, RECT bounds, HDC memory, const BYTE *pixels, int channels, int editors);

/* @struct yaca_menu_colors Per-window menu colors and metrics supplied by the UI thread.
 * @field font HFONT Shared user interface font.
 * @field dpi int Pixels per inch for this window.
 * @field system int Preserve the native system high-contrast presentation.
 * @field base COLORREF Main menu and item face.
 * @field text COLORREF Normal text color.
 * @field muted COLORREF Shortcut and disabled text.
 * @field hover COLORREF Selection background.
 * @field accent COLORREF Active label and check mark.
 */
typedef struct yaca_menu_colors {
  HFONT font;
  int dpi, system;
  COLORREF base, text, muted, hover, accent;
} yaca_menu_colors;

/* Attach a freshly installed menu to the frame palette or refresh the palette in place.
 * @param window HWND Top-level application window.
 * @param theme const_yaca_menu_colors* Live shared font and palette.
 * @return void result No return value.
 * @effect Retains the native menu for system high contrast. Rebuilds measured captions when DPI changes.
 * @ownership Borrows the font and menu. Owns one solid menu brush while installed.
 */
void yaca_menu_theme(HWND window, const yaca_menu_colors *theme);

/* Drop non-window resources after the owning frame has been destroyed.
 * @param window HWND Owner being retired, ignored if another window is active.
 * @return void result No return value.
 * @effect Clears stale command identities and releases the menu background brush.
 */
void yaca_menu_release(HWND window);

/* Measure a header or popup command in the frame's actual UI font.
 * @param window HWND Active menu owner.
 * @param item MEASUREITEMSTRUCT* Native request with application item data.
 * @return int result Nonzero when the request belongs to this frame menu.
 * @effect Sets item dimensions and restores the leased frame device context.
 */
int yaca_menu_measure(HWND window, MEASUREITEMSTRUCT *item);

/* Paint a single native command, including disabled state, shortcuts and the current option.
 * @param window HWND Current menu frame.
 * @param item const_DRAWITEMSTRUCT* Borrowed geometry and device context.
 * @return int result Nonzero for a fully painted frame item, otherwise zero.
 * @effect Never dispatches or changes a command during a paint.
 */
int yaca_menu_paint(HWND window, const DRAWITEMSTRUCT *item);

/* Resolve the mnemonic of an owner-drawn item through normal menu navigation.
 * @param menu HMENU Current popup or menu bar.
 * @param letter WCHAR Access key from Windows.
 * @return LRESULT result Native MNC_EXECUTE response for an enabled item, or zero for system fallback.
 */
LRESULT yaca_menu_access(HMENU menu, WCHAR letter);

/* @struct yaca_text_run One internal RichEdit span. Text is always data, never markup.
 * @field text const_char* Borrowed UTF-8 bytes held by the caller's Lua table.
 * @field bytes int Byte length within the bounded batch.
 * @field effects DWORD Character effects restricted to bold, italic, strike and underline.
 * @field fore COLORREF Text color or CLR_INVALID for automatic.
 * @field back COLORREF Highlight color or CLR_INVALID for no highlight.
 * @field mono int Nonzero to use the second font.
 * @field size int Character height in half points.
 * @field indent int Paragraph offset in twips.
 * @field first LONG First styled UTF-16 unit relative to the batch.
 * @field last LONG Exclusive UTF-16 end, including paragraph marks.
 * @field column int One-based first run of a cell, zero for ordinary text or continuation.
 * @field align int MD4C alignment of a cell, zero for the default.
 */
typedef struct yaca_text_run {
  const char *text;
  int bytes;
  DWORD effects;
  COLORREF fore, back;
  int mono, size, indent;
  LONG first, last;
  int column, align;
} yaca_text_run;

/* Insert escaped runs into the current selection of an application-owned read-only view.
 * @param L lua_State* Temporary storage and font conversion buffers.
 * @param window HWND Native RichEdit.
 * @param runs yaca_text_run* Validated internal styles and text.
 * @param count int Number of spans.
 * @param body const_WCHAR* Preferred body font.
 * @param mono const_WCHAR* Preferred code font.
 * @param stops const_int* Optional zero-terminated right edges of the cells in twips.
 * @param border COLORREF Native grid rule color.
 * @param panel COLORREF Code cell background or CLR_INVALID for ordinary runs and data tables.
 * @return int result One on a completed stream, zero if the caller must undo a partial insertion.
 * @ownership Borrows all inputs and releases its temporary Lua storage before returning.
 * @effect Sets relative positions and streams a document fragment through the native control.
 * @error Lua may raise on allocation failure.
 */
int yaca_insert_runs(lua_State *L, HWND window, yaca_text_run *runs, int count, const WCHAR *body, const WCHAR *mono,
                     const int *stops, COLORREF border, COLORREF panel);

/* @struct yaca_placement Final requested size and position of one child window.
 * @field child HWND Window owned by the current layout's parent.
 * @field x int Left edge in client pixels.
 * @field y int Top edge in client pixels.
 * @field width int Requested width in pixels.
 * @field height int Requested height, including popup space for a combo box.
 * @field fresh int Repaint when a control moves across siblings or a width-dependent caption changes bounds.
 * @field visible int One to show, minus one to hide, zero to keep the current visibility.
 * @field still int Nonzero when only the visibility changes and the bounds are kept.
 */
typedef struct yaca_placement {
  HWND child;
  int x, y, width, height, fresh, visible, still;
} yaca_placement;

/* Commit the positions of siblings with no activation or z-order changes.
 * @param moves const_yaca_placement* Borrowed list of children with the same parent.
 * @param count int Number of positions.
 * @return int result Nonzero when all positions were committed.
 * @effect Defers the moves when possible.
 */
int yaca_place_siblings(const yaca_placement *moves, int count);

/* Begin one clipped offscreen control paint.
 * @param dest HDC Destination for the completed control.
 * @param area RECT Rectangle in logical coordinates.
 * @return HDC result The temporary DC or dest for direct drawing.
 * @ownership Borrowed until yaca_surface_end.
 */
HDC yaca_surface_begin(HDC dest, RECT area);

/* Finish a control paint.
 * @param dest HDC Original destination.
 * @param paint HDC Borrowed drawing context.
 * @param area RECT Rectangle passed to the matching begin call.
 * @return void result No return value.
 * @effect Publishes any deferred pixels.
 */
void yaca_surface_end(HDC dest, HDC paint, RECT area);

/* Retire the UI thread's drawing resources.
 * @param none No arguments.
 * @return void result No return value.
 * @ownership Releases the reusable surface outside a paint callback.
 */
void yaca_surface_reset(void);

/* Drop cached coverage masks and restore the memory DC selection.
 * @param none Uses the current thread's glyph atlas.
 * @return void result No return value.
 * @effect Deletes the atlas' GDI objects and releases pixel buffers.
 */
void yaca_symbols_reset(void);

/* Paint a symbol at the requested physical resolution.
 * @param dc HDC Destination.
 * @param name const_char* Application symbol identifier.
 * @param x int Left pixel.
 * @param y int Top pixel.
 * @param side int Size in device pixels.
 * @param ink COLORREF Tint.
 * @return void result No return value.
 * @effect May cache the coverage for reuse.
 */
void yaca_symbol(HDC dc, const char *name, int x, int y, int side, COLORREF ink);

/* Composite a circular activity badge over an intact folder or drive.
 * @param dc HDC Destination containing the complete base icon.
 * @param x int Left edge of the icon box in pixels.
 * @param y int Top edge of the icon box in pixels.
 * @param side int Width of the icon grid in device pixels.
 * @param color COLORREF Badge color.
 * @param opacity BYTE Opacity of the circle alone, from zero to 255.
 * @return void result No return value.
 * @effect Blends the badge using cached coverage. Plain GDI retains the solid badge.
 */
void yaca_symbol_badge(HDC dc, int x, int y, int side, COLORREF color, BYTE opacity);

/* SetTimer replaces an existing timer with the same HWND and id, even with another callback. */
#define YACA_TIMER_RESIZE  0x593f
#define YACA_TIMER_EFFECTS 0x5941
#define YACA_TIMER_GAZE    0x5942
#if YACA_TIMER_EFFECTS == YACA_TIMER_GAZE || YACA_TIMER_EFFECTS == YACA_TIMER_RESIZE || YACA_TIMER_GAZE == YACA_TIMER_RESIZE
#error "The frame resize, animation and pointer timers must have distinct identifiers"
#endif

#define YACA_HOVER 1
#define YACA_SELECT 2
#define YACA_FOCUS 3
#define YACA_FOLD 4
#define YACA_SCROLL 5
#define YACA_REVEAL 6
#define YACA_REORDER 7
#define YACA_SETTLE 8
#define YACA_TAB_SHIFT 9
#define YACA_MODE 10

/* Attach the application clock or detach it when the top-level window is being destroyed.
 * @param window HWND Frame window or NULL at shutdown.
 * @return void result No return value.
 * @effect Retires the old timer and invalidates old channel identities.
 */
void yaca_fx_owner(HWND window);

/* Apply the effective preference and finish all active transitions immediately when disabled.
 * @param value int True only when system, accessibility and user settings permit animation.
 * @return void result No return value.
 * @effect Finishes deferred layout and scroll work, then stops the timer.
 */
void yaca_fx_enable(int value);

/* Start or retarget a reversible transition using the current sampled value.
 * @param window HWND Control to animate.
 * @param effect int Motion channel.
 * @param from int Initial value before the state change.
 * @param to int Final value.
 * @param duration DWORD Duration in milliseconds.
 * @param sink int Optional UI event id.
 * @param paint HWND Parent for a frame decoration, or NULL for the control itself.
 * @param area const_RECT* Optional affected decoration rectangle.
 * @return int result True if a timer is active. False tells the caller to present the final state immediately.
 * @effect Runs one hardware-independent UI timer only while visible effects are in flight.
 */
int yaca_fx_start(HWND window, int effect, int from, int to, DWORD duration, int sink, HWND paint, const RECT *area);

/* Obtain a state for painting without querying the timer or allocating a new track.
 * @param window HWND Control being painted.
 * @param effect int Motion channel.
 * @param fallback int Resting value for the logical state if idle.
 * @return int result Last sampled value, or fallback.
 */
int yaca_fx_value(HWND window, int effect, int fallback);

/* Drop a control's pending frames before destruction or a user's new input.
 * @param window HWND Control being retired.
 * @param effect int Specific channel, or zero for every channel.
 * @return void result No return value.
 * @effect Cancels without applying stale scroll or layout work.
 */
void yaca_fx_cancel(HWND window, int effect);

/* Interpolate the three GDI channels without allocating brushes.
 * @param start COLORREF Initial color.
 * @param end COLORREF Destination color.
 * @param weight int Position on a 0 to 256 scale.
 * @return COLORREF result Exact endpoints or a blended color.
 */
COLORREF yaca_fx_color(COLORREF start, COLORREF end, int weight);

/* @struct yaca_pose Animation state for the two agents in the application mark.
 * @field phase double Clockwise orbital travel in turns.
 * @field blink double Fraction of the planet's eye closed.
 * @field wink double Fraction of the satellite's eye closed.
 * @field glance double Additional gaze rotation in radians.
 * @field mouth double Planet mouth opening, zero when closed and one at rest.
 * @field companion double Satellite mouth opening, independent of the planet.
 * @field tone int Brief warning, failure or disconnected tint, zero for Lua blue.
 * @field side int True for the larger satellite in the side question window.
 */
typedef struct yaca_pose {
  double phase, blink, wink, glance, mouth, companion;
  int tone, side;
} yaca_pose;

/* Render one orbital frame in an owner-drawn logo control.
 * @param dc HDC Destination device context.
 * @param bounds RECT Destination rectangle after scaling the control edges.
 * @param pose const_yaca_pose* Position, eyelid and gaze values.
 * @param background COLORREF Solid background color.
 * @param pointer const_POINT* Mouse position relative to this mark, or NULL for the scripted gaze.
 * @return void result No return value.
 * @effect Copies the completed background and artwork to the supplied context in one operation.
 */
void yaca_draw_mark(HDC dc, RECT bounds, const yaca_pose *pose, COLORREF background, const POINT *pointer);

/* Resolve application motion without treating an RDP window optimization as a user opt-out.
 * @param enabled int Application animation preference.
 * @param contrast int System or application high contrast.
 * @param remote int Nonzero for a remote session.
 * @param local int Local system animation preference.
 * @return int result Nonzero when the application may animate.
 */
int yaca_motion_allowed(int enabled, int contrast, int remote, int local);

/* Discard the shared orbital background and animation buffers.
 * @param none No arguments.
 * @return void result No return value.
 * @ownership Frees the optional UI-thread mark cache.
 */
void yaca_release_mark(void);

/* Return user-pasted pixels as a PNG.
 * @param L lua_State* Receives the image string.
 * @param window HWND Target input control.
 * @return int result One string or nil on failure.
 * @effect Opens the clipboard for reading and closes it before encoding the PNG.
 * @ownership All returned storage belongs to Lua.
 * @error May raise on allocation failure.
 */
int yaca_clipboard_png(lua_State *L, HWND window);

/* Add one bitmap to the current RichEdit selection.
 * @param window HWND Native read-only document.
 * @param image HBITMAP Decoded picture to insert.
 * @param width int Available width in device pixels.
 * @param dpi int Current display resolution.
 * @return int result True when the stream was accepted.
 * @effect Inserts a static picture without using the clipboard or temporary files.
 * @ownership Consumes the bitmap even if insertion fails.
 */
int yaca_inline_picture(HWND window, HBITMAP image, int width, int dpi);

/* Recover uptime on systems without a 64-bit millisecond counter.
 * @param complete int* Receives zero when only the wrapped counter is available.
 * @return ULONGLONG result Elapsed seconds, modulo the tick cycle if incomplete.
 */
ULONGLONG yaca_legacy_uptime(int *complete);

/* Decode one bounded image in memory.
 * @param bytes const_void* Validated source.
 * @param length DWORD Number of encoded bytes.
 * @return HBITMAP result Owned bitmap or NULL on failure.
 * @ownership The caller deletes the returned bitmap.
 */
HBITMAP yaca_picture_data(const void *bytes, DWORD length);

/* Decode one local guide picture.
 * @param id int Trusted RCDATA identifier.
 * @return HBITMAP result Decoded picture, or NULL when unavailable.
 * @ownership The caller deletes the bitmap.
 */
HBITMAP yaca_picture(int id);

/* Paint a decoded guide illustration at its original aspect ratio.
 * @param dc HDC Saved device context.
 * @param bounds RECT Available client area.
 * @param image HBITMAP Decoded illustration.
 * @return void result No return value.
 * @effect Draws the bitmap inside the bounds.
 */
void yaca_paint_picture(HDC dc, RECT bounds, HBITMAP image);

/* Register the embedded Markdown parser with the Lua module table.
 * @param L lua_State* Stack ending with the native module table.
 * @return void result Installs the parser on that table.
 */
void yaca_open_markdown(lua_State *L);

/* Register the bounded XML reader with the Lua module table.
 * @param L lua_State* Stack ending with the native module table.
 * @return void result Installs the Context parser on that table.
 */
void yaca_open_xml(lua_State *L);

/* Install nonblocking workspace navigation.
 * @param L lua_State* Stack ending in the native module table.
 * @return void result Adds the worker API to the table.
 */
void yaca_open_navigation(lua_State *L);

/* Install the bounded background backup operations.
 * @param L lua_State* Stack ending in the native module table.
 * @return void result Adds the copy, comparison and cancellation API.
 */
void yaca_open_backup(lua_State *L);

/* Register per-user and password-based API key protection.
 * @param L lua_State* Stack ending with the native module.
 * @return void result Registers the key protection functions.
 */
void yaca_open_secret(lua_State *L);

/* Registers the UTF-8 file system and system information functions into the module table.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions to the table in place.
 */
void yaca_open_fs(lua_State *L);

/* Register bounded, memory-only archive readers.
 * @param L lua_State* Lua state with the native module table on top.
 * @return void result No return value.
 * @effect Adds the archive reader functions and its collector.
 */
void yaca_open_archive(lua_State *L);

/* Asks whether the server of a path answers. Paths on this computer always count as reachable.
 * @param path const_WCHAR* Absolute path, also in the extended form.
 * @return int result Zero when the path is on the network and its server has not answered within a few seconds.
 * @effect Waits once for a server and remembers the outcome for some seconds. A background thread does the asking, so
 *         the caller, always the thread that owns the Lua state, gets control back. Without fs_guard_network it returns 1.
 */
int yaca_reachable(const WCHAR *path);

/* Reads server and share out of the target of a drive letter. Asks no server.
 * @param target const_WCHAR* Target as Windows keeps it.
 * @param share WCHAR* Receives the share without a backslash at the end, room for MAX_PATH characters.
 * @return int result Nonzero for a share, 0 for a local disk or a folder.
 */
int yaca_share_name(const WCHAR *target, WCHAR *share);

/* Names a file on a network drive by its share, which also programs of another logon session understand.
 * @param path WCHAR* Absolute path, replaced in place when its letter stands for a share.
 * @param capacity size_t Characters that fit.
 * @return void result Leaves any other path as it is.
 */
void yaca_share_path(WCHAR *path, size_t capacity);

/* Registers fs_answers, fs_guard_network and fs_remote into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions to the table in place.
 */
void yaca_open_reach(lua_State *L);

/* Registers the child process functions into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions to the table in place.
 */
void yaca_open_proc(lua_State *L);

/* Synthesize a named cue as 16-bit mono PCM including its WAVE header.
 * @param name const_char* Event identifier.
 * @param volume int Percentage of nominal level, clamped to 0 through 100.
 * @param out unsigned_char** Receives the wave or NULL on failure. Pass NULL to query size only.
 * @return size_t result WAVE size in bytes, zero for an unknown name.
 * @ownership Free a returned buffer when it is no longer in use.
 */
size_t yaca_sound_wave(const char *name, int volume, unsigned char **out);

/* Read the number of successful audio preview submissions for the test driver.
 * @param none Reads a process-wide counter.
 * @return LONG result Count of previews submitted to the output engine.
 */
LONG yaca_preview_writes(void);

/* Read the last observed start from the shared audio rendering queue.
 * @param micros LONG* Receives elapsed microseconds since the UI preview request.
 * @return LONG result Most recent cue number observed leaving the shared buffer, zero if unavailable.
 */
LONG yaca_preview_consumed(LONG *micros);

/* Registers the notification sound function into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions to the table in place.
 */
void yaca_open_sound(lua_State *L);

/* Registers the lua tool libraries (SQLite, LPeg and the re source) into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions and strings to the table in place.
 * @effect Registers the SQLite connection and statement metatables.
 */
void yaca_open_scriptlib(lua_State *L);

/* Loads WinHTTP for yaca_windows_proxy, unless that has been done.
 * @param none No arguments.
 * @return void result No value.
 * @effect Must run before the first worker thread. Without WinHTTP no proxy is found.
 */
void yaca_proxy_prepare(void);

/* Replaces the source of the proxy settings for a test.
 * @param reader FARPROC Function in place of WinHttpGetIEProxyConfigForCurrentUser, or NULL for Windows.
 * @return void result No value.
 * @effect Applies to every later request.
 */
void yaca_proxy_source(FARPROC reader);

/* Finds the proxy that this account uses for a service: a fixed one or the answer of a configuration script.
 * @param host const_char* Host name or address literal of the service.
 * @param port int Port of the service.
 * @param tls int Nonzero for HTTPS.
 * @param name char* Receives the host name of the proxy.
 * @param size size_t Room for the host name.
 * @param proxy_port int* Receives the port of the proxy.
 * @return int result Nonzero when a proxy applies, 0 for a direct connection, always so in the local network.
 * @effect May fetch a configuration script. Call it on a worker thread.
 */
int yaca_windows_proxy(const char *host, int port, int tls, char *name, size_t size, int *proxy_port);

struct yaca_login;

/* Prepares a login at a proxy with the Windows account in use.
 * @param scheme const_char* Negotiate or NTLM.
 * @param host const_char* Host name of the proxy.
 * @return struct_yaca_login* login Conversation to be released with yaca_login_close, or NULL when the system has none.
 */
struct yaca_login *yaca_login_open(const char *scheme, const char *host);

/* Makes the next message of a login.
 * @param login struct_yaca_login* Conversation.
 * @param challenge const_char* Last message of the proxy in Base64, empty at the beginning.
 * @return char* reply Message in Base64 to be released with free, or NULL when the login cannot go on.
 */
char *yaca_login_step(struct yaca_login *login, const char *challenge);

/* Ends a login.
 * @param login struct_yaca_login* Conversation, or NULL.
 * @return void result The pointer is invalid afterwards.
 */
void yaca_login_close(struct yaca_login *login);

struct mbedtls_x509_crt;

/* Lets Windows judge the certificate of a server whose issuer the built-in list does not know. The name in it must have
 * been checked before.
 * @param chain const_struct_mbedtls_x509_crt* Certificates as sent, the one of the server first.
 * @return int result Nonzero when Windows accepts the chain for a server now.
 * @effect May take some seconds when Windows fetches a missing public authority. Call it on a worker thread.
 */
int yaca_windows_trusts(const struct mbedtls_x509_crt *chain);

/* Replaces the authorities known to the program and the judgement of Windows, for a test.
 * @param pem const_char* Certificates in PEM form, an empty text for none, or NULL for the built-in list.
 * @param judge FARPROC Function with the signature of yaca_windows_trusts, or NULL for that one.
 * @return void result No value.
 * @effect Applies to every later connection. No request may be running.
 */
void yaca_net_authorities(const char *pem, FARPROC judge);

/* Registers the HTTPS client functions into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions to the table in place.
 */
void yaca_open_net(lua_State *L);

/* Opens the yaca.native module with every subsystem registered.
 * @param L lua_State* Lua state requiring the module.
 * @return int result Always 1: the module table.
 * @error Raises if the event subsystem cannot be initialized.
 */
int luaopen_yaca_native(lua_State *L);

/* Stores the Lua state used by the UI thread for event delivery.
 * @param L lua_State* Main Lua state, or NULL to detach.
 * @return void result Replaces the stored state.
 */
void yaca_set_main_state(lua_State *L);

/* Returns the Lua state used by the UI thread for event delivery.
 * @param none No arguments.
 * @return lua_State* result Stored state, or NULL until a handler or message loop attaches it.
 */
lua_State *yaca_main_state(void);

#endif
