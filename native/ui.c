/*
Author: WaterRun
Date: 2027-01-02
File: ui.c
Description: Win32 UI binding, including DPI-scaled drawing for native buttons and history rows, keyboard navigation, Unicode clipboard access, attachment context menus and RichEdit rendering.
*/

#include "yaca.h"

#include <commctrl.h>
#include <commdlg.h>
#include <richedit.h>
#include <tom.h>
#include <shellapi.h>
#include <shlobj.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define UI_MAX_HANDLES 1024
/* Tree images share four fixed shapes. Activity affects only their tint. */
#define BREATH_LEVELS 5
#define TREE_SHAPES 4
#define TREE_ACTIVE 3
#define TREE_IMAGES (TREE_SHAPES * (TREE_ACTIVE + BREATH_LEVELS + 1))
#define BREATH_ITEMS 256
#define BREATH_TIMER 0x5a11
#define UI_FIRST_ID 100
#ifndef WM_DPICHANGED
#define WM_DPICHANGED 0x02E0
#endif

/* @enum ui_kind Control categories that need kind-specific behaviour.
 * @field UI_WINDOW int Resizable top-level main window.
 * @field UI_DIALOG int Owned modal or side window.
 * @field UI_PAGE int Child document page or scrollable form viewport.
 * @field UI_FORM int Native form embedded inside a page.
 * @field UI_BUTTON int Push button.
 * @field UI_LABEL int Static text.
 * @field UI_EDIT int Single-line edit box.
 * @field UI_INPUT int Multi-line chat input that reports Enter as submit.
 * @field UI_MULTILINE int Multi-line edit box with scroll bars.
 * @field UI_RICH int Read-only RichEdit transcript.
 * @field UI_COMBO int Drop-down list.
 * @field UI_CHECK int Check box.
 * @field UI_LIST int Single-selection history list with title and detail rows.
 * @field UI_TREE int Lazy workspace tree view.
 * @field UI_BOOK int Native multiline property selector.
 * @field UI_SLIDER int Horizontal trackbar with a per-control range, tick spacing and default.
 * @field UI_STEPPER int Native up-down buddy for a range-checked integer edit.
 * @field UI_GUTTER int Read-only line numbers adjacent to a native source editor.
 * @field UI_LOGO int Owner-drawn orbital mark with its own complete frame buffer.
 */
typedef enum ui_kind {
  UI_WINDOW,
  UI_DIALOG,
  UI_PAGE,
  UI_FORM,
  UI_BUTTON,
  UI_LABEL,
  UI_EDIT,
  UI_INPUT,
  UI_MULTILINE,
  UI_RICH,
  UI_COMBO,
  UI_CHECK,
  UI_LIST,
  UI_TREE,
  UI_BOOK,
  UI_SLIDER,
  UI_STEPPER,
  UI_GUTTER,
  UI_LOGO
} ui_kind;

/* @struct property_group Passive fieldset painted by an existing property page, never another window.
 * @field box RECT Bounds in physical page pixels.
 * @field title WCHAR[96] Localized group name.
 */
typedef struct property_group {
  RECT box;
  WCHAR title[96];
} property_group;

/* @struct ui_span Presentation metadata used for color changes and message hit testing.
 * @field first LONG Inclusive UTF-16 position.
 * @field last LONG Exclusive UTF-16 position.
 * @field color int[2] Foreground RGB on light and dark surfaces, -1 for normal text.
 * @field back int[2] Background RGB on light and dark surfaces, -1 for the control background.
 * @field rail int[2] Message rule RGB painted in the left margin on light and dark surfaces, -1 for none.
 * @field bar int[2] Quotation rule RGB painted before the paragraph indent, -1 for none.
 * @field mono int This run uses the preferred fixed-width family.
 * @field action int Positive speaker index or negative reasoning disclosure index, otherwise zero.
 */
typedef struct ui_span {
  LONG first, last;
  int color[2], back[2], rail[2], bar[2];
  int mono, action;
} ui_span;

/* @struct ui_head Start of one speaker block, recorded in document order for hover hit testing.
 * @field first LONG UTF-16 position of the speaker label.
 * @field action int Positive speaker index shared with the Lua view.
 * @field stamp WCHAR[24] Time painted at the right end of the speaker line, empty when shown as text.
 */
typedef struct ui_head {
  LONG first;
  int action;
  WCHAR stamp[24];
} ui_head;

/* @struct ui_above Transcript state set aside while earlier messages are inserted at the start.
 * @field below LONG Characters after the insertion point. They stay unchanged until the insertion ends.
 * @field anchor LONG Distance from the document end to the character that keeps its place on screen.
 * @field offset LONG Vertical client position of that character before the insertion.
 * @field cut LONG Characters removed from the start before the insertion.
 * @field held int Whether painting was suspended.
 * @field selection CHARRANGE Text selection before the insertion.
 * @field spans ui_span* Color runs of the text below, owned while set aside.
 * @field used size_t Number of those runs.
 * @field heads ui_head* Speaker starts of the text below, owned while set aside.
 * @field head_count size_t Number of those speaker starts.
 * @field codes LONG* Code block ranges of the text below, owned while set aside.
 * @field code_count int Number of those ranges.
 * @field figures LONG* Picture positions of the text below, owned while set aside.
 * @field figure_count int Number of those positions.
 */
typedef struct ui_above {
  LONG below, anchor, offset, cut;
  int held;
  CHARRANGE selection;
  ui_span *spans;
  size_t used;
  ui_head *heads;
  size_t head_count;
  LONG *codes;
  int code_count;
  LONG *figures;
  int figure_count;
} ui_above;

/* @struct ui_handle Registry entry mapping a Lua handle id to its window.
 * @field window HWND Window handle, or NULL for a free slot.
 * @field parent int Parent registry id fixed at creation.
 * @field requested RECT Last outer box requested by the layout, including combo popup height.
 * @field placed int Whether requested is valid for this control instance.
 * @field groups property_group* Optional group decorations, owned by the property page.
 * @field kind int One of the ui_kind values.
 * @field min_width int Minimum top-level width or fixed child form width in pixels.
 * @field min_height int Minimum top-level height or fixed child form height in pixels.
 * @field flag int Test status, split drag state, stationary approval mark, review time or completion count.
 * @field approval int Conversation-owned authorization panel with a thin time indicator.
 * @field dropping int Combo navigation in progress, negative after native cancellation.
 * @field selection int Last committed one-based combo selection, zero for no selection.
 * @field density int Logical list row height.
 * @field picture HBITMAP Optional decoded illustration owned by this control.
 * @field figures LONG* Owned offsets allocated only for an illustrated document.
 * @field figure_count int Number of valid offsets in the current chapter.
 * @field tip HWND Shared tooltip owned by a top-level frame, borrowed by registered controls.
 * @field hint WCHAR* Retained tooltip text.
 * @field detail WCHAR* Service preset caption, or owned tooltip for the current history row.
 * @field peer int Other half of a tab header for the shared hover surface.
 * @field tab int Button role in the strip: caption, close or command.
 * @field context int Whether a right-click on this button is routed to Lua as a context event.
 * @field form HWND Optional settings form managed by a page viewport.
 * @field sizing int Guard against recursive scrollbar layout.
 * @field iconic int Last reported minimize state of the main window.
 * @field resize_tick DWORD Last delivered top-level layout tick.
 * @field resize_queued int Whether an outstanding frame-size update still needs delivery.
 * @field paused int Chat reader has scrolled away from the live end.
 * @field wheel int Fractional wheel motion accumulated separately for each document or draft.
 * @field input_line int Cached height in physical pixels of a wrapped input line.
 * @field input_height int Last requested primary draft height in logical pixels.
 * @field magnification int Optional local reading zoom percentage on top of the global text size.
 * @field theme_due int Deferred palette change for an inactive read-only view, two if fonts changed too.
 * @field zoom_wheel int Fractional Ctrl+wheel motion for the local reader.
 * @field chapter_check int Sibling checkbox controlling wheel navigation at guide boundaries, zero for other documents.
 * @field chapter_delta int Signed fractional wheel units accumulated at a guide boundary.
 * @field terminal int Local console, one for user input or two during a protected application write.
 * @field prompt_at LONG RichEdit offset before the console prompt.
 * @field command_at LONG First editable offset after the console prompt.
 * @field copy_button int Optional sibling button for copying one message.
 * @field info_button int Optional sibling button for message details.
 * @field completed int Number of messages available for interaction.
 * @field blocks int Document contains native table cells that need their own palette on a theme change.
 * @field page_turn DWORD Tick of the most recent boundary change to suppress residual wheel input.
 * @field saved_line LONG First visible display line for older RichEdit fallback.
 * @field chat int The RichEdit belongs to a conversation with a follow control.
 * @field code int Editable plain-source document with application-managed syntax colors.
 * @field saved_scroll POINT Pixel offset before a batched transcript edit.
 * @field saved_range CHARRANGE Text selection before a batched transcript edit.
 * @field batch int Depth of nested transcript batches; painting resumes when it returns to zero.
 * @field batch_held int Whether the outermost transcript batch suspended painting.
 * @field reading_held int Whether a document load suspended painting.
 * @field reset_value int Value a slider returns to on double-click.
 * @field clipped int Set during painting when a caption did not fit and was shortened.
 * @field codes LONG* Character ranges of code blocks, as first and end pairs in document order.
 * @field code_count int Number of registered code blocks.
 * @field code_capacity int Allocated pairs in codes.
 * @field above ui_above* State of the text below an insertion at the start, NULL outside one.
 * @field code_button int Handle id of the copy button shown on the block under the pointer.
 * @field code_hot int One-based code block under the pointer, zero when none.
 * @field last_click DWORD Tick of the last completed slider click, cleared on a drag or double-click.
 * @field click_x int Horizontal client position of the last slider press.
 * @field click_y int Vertical client position of the last slider press.
 * @field strip int Height of the document tab strip on the outer frame.
 * @field rule int Vertical position of the heading separator, zero to omit it.
 * @field composer RECT Input frame bounds relative to the main client area.
 * @field editing int Nonzero while the task editor has focus.
 * @field composing int Nonzero while the input method is composing text.
 * @field reverse int Use Shift+Enter for primary submission and Enter for a newline.
 * @field reorder int Enables the dedicated priority-list renderer and drag handler.
 * @field keycaps int Use a monospace face only for actual key combinations in the trailing field.
 * @field line_base int Gutter only: number of lines before the first shown line, for a paged document.
 * @field clearable int A click on the empty area below the rows clears the selection, as in Explorer.
 * @field history int Three-line conversation entry with its own workspace path.
 * @field pinned int Accept drag and keyboard reorder without opening the item on press.
 * @field drag_edge int Bookmark edge-scroll direction or slider movement (1 for a jump, 2 for a drag).
 * @field drag_origin int Initial bookmark y or unmodified slider value before capture.
 * @field landing int Target row that finishes the bookmark settlement animation.
 * @field drag_from int List index, tab phase or active slider thumb. Zero when idle.
 * @field drag_to int Pending row or selected time endpoint.
 * @field drag_grip int Grab offset in device pixels within a list row or slider thumb.
 * @field drag_top int Floating row top or slider thumb center in client pixels.
 * @field row_hot int One-based hovered conversation or property tab, zero when outside.
 * @field row_action int Hovered quick command, one for bookmark or two for the menu.
 * @field row_press int Captured conversation command including the original item index.
 * @field fills int How often the rows of a list were replaced. Every event of a row carries it.
 * @field held_row int One-based row on which the mouse button went down, zero when it is up.
 * @field held_fill int Value of fills at that moment.
 * @field held_moved int Whether the rows were replaced while the button was down.
 * @field field RECT Bounds of a padded dialog editor in parent coordinates.
 * @field pose yaca_pose Current orbital pose and eye animation.
 * @field spans ui_span* RichEdit color runs owned by this handle.
 * @field used size_t Number of valid color runs.
 * @field capacity size_t Number of allocated color slots.
 * @field heads ui_head* Speaker block starts owned by this handle, in document order.
 * @field head_count size_t Number of valid speaker starts.
 * @field head_capacity size_t Number of allocated speaker slots.
 * @field rails int Whether any run carries a margin or quotation rule.
 * @field stamps int Whether any speaker line has a right-aligned time.
 * @field segment int Compact permission selector, with a full accessible name and a single-letter idle face.
 * @field radio int Native mutually exclusive choice sharing the checkbox color roles.
 * @field tile int Starter tile with separate icon and text rows.
 * @field secondary int Secondary modal action on a dark surface.
 * @field primary int Whether the button is the highlighted action.
 * @field standard int A text-only command button rendered by Windows on the normal light theme.
 * @field flat int Whether the button sits directly on its parent background.
 * @field danger int Destructive or stop action.
 * @field rail int Whether to use the sidebar background.
 * @field muted int Secondary text below a heading or control.
 * @field align_left int Align a button caption with the leading inset.
 * @field hot int Mouse is over the button and leave tracking is active.
 * @field symbol char[16] Optional ASCII name of a line icon.
 */
typedef struct ui_handle {
  HWND window;
  int parent, placed;
  RECT requested;
  property_group *groups;
  int kind;
  int min_width;
  int min_height;
  int flag, density, approval, dropping, selection;
  HBITMAP picture;
  LONG *figures;
  int figure_count;
  HWND tip;
  WCHAR *hint;
  WCHAR *detail;
  int peer;
  int tab, sizing, strip, iconic;
  int context;
  DWORD resize_tick;
  int resize_queued;
  int paused, chat, code, wheel, magnification, zoom_wheel, theme_due;
  int input_line, input_height;
  int chapter_check, chapter_delta, blocks, terminal;
  LONG prompt_at, command_at;
  int copy_button, info_button, completed;
  DWORD page_turn;
  LONG saved_line;
  POINT saved_scroll;
  CHARRANGE saved_range;
  int batch, batch_held, reading_held;
  int reset_value, clipped;
  LONG *codes;
  int code_count, code_capacity, code_button, code_hot;
  ui_above *above;
  DWORD last_click;
  int click_x, click_y;
  HWND form;
  int rule;
  RECT composer;
  int editing;
  int composing;
  int reverse, reorder, keycaps, drag_from, clearable, line_base;
  int history, pinned, drag_edge, drag_origin, landing;
  int drag_to, drag_grip, drag_top;
  int row_hot, row_action, row_press;
  int fills, held_row, held_fill, held_moved;
  RECT field;
  yaca_pose pose;
  ui_span *spans;
  size_t used, capacity;
  ui_head *heads;
  size_t head_count, head_capacity;
  int rails, stamps;
  int segment;
  int radio;
  int tile;
  int secondary;
  int primary;
  int standard;
  int flat;
  int danger;
  int rail;
  int muted;
  int align_left;
  int hot;
  char symbol[16];
} ui_handle;

static ui_handle g_handles[UI_MAX_HANDLES];

/* @struct layout_scope A synchronous Lua layout pass for a single Win32 parent.
 * @field parent int Parent registry id for this group.
 * @field count int Number of pending child rectangles.
 * @field moves yaca_placement[128] Positions stored until all sibling rectangles are known.
 */
typedef struct layout_scope {
  int parent, count;
  yaca_placement moves[128];
} layout_scope;

static layout_scope *g_arranging;
/* Hints only. A recycled id or hash collision always falls through to the registry. */
static int g_lookup[256];
static int g_ui_ready;
static int g_dpi = 96;

/* Logical width of a closed drop-down that is not text: the margin before it, and the arrow behind it. */
#define COMBO_TEXT_LEFT 10
#define COMBO_TEXT_RIGHT 29
#define COMBO_FRAME (COMBO_TEXT_LEFT + COMBO_TEXT_RIGHT)
static int g_system_dpi = 96, prefer_sans = 1, prefer_mono = 1;
static HICON provider_icons[24];

/* Reapply typography, scroll metrics and outstanding page bounds at a new scale.
 * @param dpi int Physical pixels per inch requested by the current monitor.
 * @return void result No return value.
 * @effect Replaces the shared fonts only after all live children have switched to the new set.
 */
static void refresh_metrics(int dpi);

/* Apply a theme before a read-only view next draws, preserving the current reading anchor.
 * @param handle ui_handle* Document receiving the new palette.
 * @param faces int Whether the configured font families have also changed.
 * @return void result No return value.
 * @effect Updates the native document's text colors and optionally font faces.
 */
static void recolor(ui_handle *handle, int faces);

/* Returns the number of characters in a RichEdit control, counting each paragraph mark once.
 * @param window HWND RichEdit control.
 * @return LONG result Character count usable with EM_EXSETSEL.
 */
static LONG rich_length(HWND window);

/* Return where the next piece of a document goes: its end, or the point above text that is already shown.
 * @param handle const_ui_handle* Document receiving text.
 * @return LONG result Character position usable with EM_EXSETSEL.
 */
static LONG insert_end(const ui_handle *handle);

/* Free the state of an unfinished insertion together with the lists it still owns.
 * @param above ui_above* Allocated state.
 * @return void result No return value.
 * @ownership Releases every list and the record itself.
 */
static void release_above(ui_above *above);

/* Keep the end of a document at or below the bottom of its view after a line scroll.
 * @param window HWND Read-only document or transcript.
 * @return void result No return value.
 */
static void clamp_end(HWND window);

/* Width in logical pixels of the chat transcript's left margin, which holds the message rules. */
#define RAIL_GUTTER 16
static HFONT g_font_ui;
static HFONT g_font_mono;
static LOGFONTW g_logfont_ui;
static WCHAR g_mono_face[LF_FACESIZE];
static const WCHAR *g_rich_class = L"RichEdit20W";
static int plain_documents;
static HMODULE common_dialogs;

/* Load an optional desktop component from the system directory on the UI thread.
 * @param name const_WCHAR* Fixed DLL basename, never supplied by a document.
 * @return HMODULE result Loaded module or NULL in a reduced Windows image.
 * @ownership Retained until process exit because created controls depend on the module.
 * @effect Loads the system implementation without searching a workspace.
 */
static HMODULE desktop_library(const WCHAR *name)
{
  WCHAR path[MAX_PATH];
  UINT n = GetSystemDirectoryW(path, MAX_PATH);
  if (!n || n >= MAX_PATH || n + 2 + wcslen(name) > MAX_PATH) return NULL;
  path[n++] = L'\\';
  wcscpy(path + n, name);
  return LoadLibraryW(path);
}

/* Look up one optional file or find-dialog operation on demand.
 * @param name const_char* Fixed export name for the Unicode dialog or diagnostic.
 * @return FARPROC result Address or NULL if this system lacks the component.
 * @effect Caches the system library after the first successful load.
 * @ownership The returned pointer borrows the module for the process lifetime.
 */
static FARPROC dialog_api(const char *name)
{
  if (!common_dialogs) common_dialogs = desktop_library(L"comdlg32.dll");
  return common_dialogs ? GetProcAddress(common_dialogs, name) : NULL;
}

/* Display a modeless Find dialog using the optional common dialog library.
 * @param query LPFINDREPLACEW Shared find state valid for the life of the modeless window.
 * @return HWND result Dialog window or NULL on failure.
 */
typedef HWND (WINAPI *find_dialog_fn)(LPFINDREPLACEW query);

/* Invoke either Unicode file dialog.
 * @param open LPOPENFILENAMEW In/out filename buffer and owner.
 * @return BOOL result Nonzero after a user selection.
 */
typedef BOOL (WINAPI *file_dialog_fn)(LPOPENFILENAMEW open);

/* Retrieve the error for a cancelled or failed file dialog.
 * @param none Reads the calling thread's most recent dialog result.
 * @return DWORD result Zero for cancellation, otherwise a dialog error.
 */
typedef DWORD (WINAPI *dialog_error_fn)(void);

/* Adapt our internal document operations to a stock Unicode EDIT on stripped maintenance images.
 * @param window HWND Document, terminal or source buffer in this process.
 * @param message UINT RichEdit request from the UI binding.
 * @param w WPARAM Request-specific scalar or trusted local pointer.
 * @param l LPARAM Request-specific scalar or trusted local pointer.
 * @return LRESULT result Native response in RichEdit conventions, with offsets in actual UTF-16 units.
 * @effect Translates range, line and selection messages and normalizes inserted paragraph endings.
 * @ownership Frees temporary text after the synchronous EDIT operation.
 */
static LRESULT document_message(HWND window, UINT message, WPARAM w, LPARAM l)
{
  if (!plain_documents) return SendMessageW(window, message, w, l);
  switch (message) {
    case EM_EXGETSEL: {
      CHARRANGE *r = (CHARRANGE *)l;
      return SendMessageW(window, EM_GETSEL, (WPARAM)&r->cpMin, (LPARAM)&r->cpMax);
    }
    case EM_EXSETSEL: {
      CHARRANGE *r = (CHARRANGE *)l;
      return SendMessageW(window, EM_SETSEL, r->cpMin, r->cpMax);
    }
    case EM_GETTEXTLENGTHEX: return GetWindowTextLengthW(window);
    case EM_EXLINEFROMCHAR: return SendMessageW(window, EM_LINEFROMCHAR, l, 0);
    case EM_EXLIMITTEXT: return SendMessageW(window, EM_SETLIMITTEXT, l, 0);
    case EM_POSFROMCHAR: {
      POINTL *p = (POINTL *)w;
      LRESULT xy = SendMessageW(window, 0x00d6, l, 0);
      if (xy == -1 && l > 0) xy = SendMessageW(window, 0x00d6, l - 1, 0);
      if (p) {
        p->x = (short)LOWORD(xy);
        p->y = (short)HIWORD(xy);
      }
      return xy;
    }
    case EM_CHARFROMPOS: {
      POINTL *p = (POINTL *)l;
      LRESULT hit = SendMessageW(window, 0x00d7, 0, MAKELPARAM(p->x, p->y));
      return hit == -1 ? -1 : (LRESULT)LOWORD(hit);
    }
    case EM_GETTEXTRANGE: {
      TEXTRANGEW *tr = (TEXTRANGEW *)l;
      int length = GetWindowTextLengthW(window);
      LONG start = tr->chrg.cpMin;
      if (start < 0 || start > length || length > 524288) return 0;
      WCHAR *text = malloc(((size_t)length + 1) * sizeof(WCHAR));
      if (!text) return 0;
      int got = GetWindowTextW(window, text, length + 1);
      LONG end = tr->chrg.cpMax < 0 ? got : min(got, tr->chrg.cpMax);
      LONG count = max(0, end - start);
      memcpy(tr->lpstrText, text + start, count * sizeof(WCHAR));
      tr->lpstrText[count] = 0;
      free(text);
      return count;
    }
    case EM_FINDTEXTEXW: return -1;
    case EM_REPLACESEL: {
      const WCHAR *text = (const WCHAR *)l;
      if (!wcschr(text, L'\r')) break;
      size_t units = wcslen(text);
      WCHAR *expanded = malloc((2 * units + 1) * sizeof(WCHAR));
      if (!expanded) return 0;
      WCHAR *out = expanded;
      for (; *text; text++) {
        *out++ = *text;
        if (*text == L'\r' && text[1] != L'\n') *out++ = L'\n';
      }
      *out = 0;
      LRESULT result = SendMessageW(window, EM_REPLACESEL, w, (LPARAM)expanded);
      free(expanded);
      return result;
    }
  }
  return SendMessageW(window, message, w, l);
}

static WNDPROC g_edit_proc;
static WNDPROC g_transcript_proc;
static WNDPROC g_book_proc;
static HWND g_active_top;

/* Finds the registry id of a window.
 * @param window HWND Window to look up.
 * @return int result Handle id, or 0 when the window is not registered.
 */
static int handle_id(HWND window)
{
  int index;
  if (window == NULL) return 0;
  unsigned slot = ((UINT_PTR)window >> 1) & 255;
  index = g_lookup[slot];
  if (g_handles[index].window == window) return index;
  for (index = UI_FIRST_ID; index < UI_MAX_HANDLES; index++) {
    if (g_handles[index].window == window) return g_lookup[slot] = index;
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

/* The layout uses a neutral surface hierarchy and the Lua-blue application accent. */
static int g_dark;
static int g_strong_contrast;
static HWND quiet_tip;
static POINT quiet_point;
static int g_text_scale = 100;
#define INK     (g_strong_contrast ? (g_dark ? RGB(255,255,255) : RGB(0,0,0)) : g_dark ? RGB(244,244,244) : RGB(22,25,34))
#define GRAY70  (g_strong_contrast ? INK : g_dark ? RGB(195,196,206) : RGB(78,83,99))
#define GRAY60  (g_dark ? RGB(165,167,182) : RGB(96,103,121))
#define GRAY50  (g_dark ? RGB(125,128,143) : RGB(133,140,158))
#define GRAY30  (g_strong_contrast ? GRAY70 : g_dark ? RGB(63,67,78) : RGB(190,199,216))
#define GRAY20  (g_dark ? (g_strong_contrast ? RGB(43,54,92) : RGB(37,46,71)) : g_strong_contrast ? RGB(201,218,255) : RGB(225,233,255))
#define GRAY10  (g_dark ? RGB(24,26,32) : RGB(244,246,251))
#define HOVER   (g_dark ? RGB(36,40,53) : RGB(232,238,252))
#define BLUE    (g_dark ? RGB(165,184,255) : RGB(25,49,154))
#define CANVAS  (g_dark ? (g_strong_contrast ? RGB(0,0,0) : RGB(16,16,16)) : RGB(255,255,255))
#define RED     (g_dark ? RGB(255,145,154) : RGB(177,30,53))
#define PAPER   RGB(255,255,255)
#define ACCENT  (g_dark ? RGB(58,83,186) : RGB(26,54,157))

static HFONT g_font_heading, g_font_title, g_font_strong, g_font_small;
static WNDPROC g_button_proc;
static POINT g_tab_down;
static int g_contrast;
static int g_motion = 1, g_remote;
static HWND gaze_root;
static POINT gaze_screen;
static DWORD gaze_tick;
static HWND g_resizing_frame;

/* Select the high-contrast system color instead of a design color when requested by Windows.
 * @param normal COLORREF Normal foreground or fill.
 * @param system int System color identifier.
 * @return COLORREF result Color for the current desktop.
 */
static COLORREF palette(COLORREF normal, int system)
{
  return g_contrast ? GetSysColor(system) : normal;
}

/* Signature of msvcrt!_tzset loaded dynamically to refresh cached timezone state on WM_TIMECHANGE.
 * @param none No arguments.
 * @return void result No return value.
 * @effect Updates the C runtime timezone globals from the active Windows time zone.
 */
typedef void (__cdecl *tzset_fn)(void);

/* Update the frame menu with the same spacing, text and selection colors as the tab strip.
 * @param window HWND Main application frame.
 * @return void result No return value.
 * @effect Updates only the specified application menu without changing system preferences.
 */
static void style_menu(HWND window)
{
  yaca_menu_colors theme = {g_font_ui, g_dpi, g_contrast, palette(g_dark ? GRAY10 : CANVAS, COLOR_MENU),
      palette(INK, COLOR_MENUTEXT), palette(GRAY60, COLOR_GRAYTEXT), palette(GRAY20, COLOR_HIGHLIGHT),
      palette(BLUE, COLOR_HIGHLIGHTTEXT)};
  yaca_menu_theme(window, &theme);
}

/* Fill a solid area with the device context's stock brush.
 * @param dc HDC Drawing target.
 * @param area const_RECT* Rectangle in client coordinates.
 * @param color COLORREF Background color.
 * @return void result No return value.
 * @effect Changes the DC brush color and fills the specified pixels.
 */
static void fill_area(HDC dc, const RECT *area, COLORREF color)
{
  SetDCBrushColor(dc, color);
  FillRect(dc, area, (HBRUSH)GetStockObject(DC_BRUSH));
}

/* Trace a square inset border without allocating a GDI pen or changing the interior.
 * @param dc HDC Destination DC.
 * @param area RECT Outer bounds in physical pixels.
 * @param ink COLORREF Border color.
 * @param width int Border width in physical pixels.
 * @return void result No return value.
 * @effect Fills four strips using the stock brush.
 */
static void outline(HDC dc, RECT area, COLORREF ink, int width)
{
  RECT part = area;
  part.right = area.left + width;
  fill_area(dc, &part, ink);
  part.left = area.right - width;
  part.right = area.right;
  fill_area(dc, &part, ink);
  part = area;
  part.bottom = part.top + width;
  fill_area(dc, &part, ink);
  part.top = area.bottom - width;
  part.bottom = area.bottom;
  fill_area(dc, &part, ink);
}

/* Paint a Carbon input background and baseline, or an inset focus ring.
 * @param dc HDC Parent or control DC.
 * @param bounds RECT Field rectangle.
 * @param active int Focus intensity between zero and 256.
 * @param face COLORREF Field background.
 * @return void result No return value.
 * @effect Changes only the exposed pixels of the input surround.
 */
static void paint_field(HDC dc, RECT bounds, int active, COLORREF face)
{
  fill_area(dc, &bounds, palette(face, COLOR_WINDOW));
  COLORREF edge = yaca_fx_color(palette(GRAY30, COLOR_WINDOWTEXT), palette(BLUE, COLOR_HIGHLIGHT), active);
  outline(dc, bounds, edge, max(1, scale(1) + MulDiv(scale(1), active, 256)));
}

/* Draw the tab strip, content surface, text fields and editor.
 * @param handle const_ui_handle* Top-level window with the current Lua layout.
 * @param dc HDC Background device context supplied by WM_ERASEBKGND.
 * @return void result No return value.
 * @effect Paints exposed client pixels, restoring the caller's graphics state.
 */
static void paint_window(const ui_handle *handle, HDC dc)
{
  RECT area, part;
  int index, saved = SaveDC(dc);
  if (!saved) return;
  GetClientRect(handle->window, &area);
  fill_area(dc, &area, palette(CANVAS, COLOR_WINDOW));
  if (handle->strip > 0) {
    part = area;
    part.bottom = handle->strip;
    fill_area(dc, &part, palette(GRAY10, COLOR_WINDOW));
    part.top = part.bottom - scale(1);
    fill_area(dc, &part, palette(GRAY30, COLOR_WINDOWTEXT));
  }
  if (handle->approval) {
    part = area;
    part.bottom = max(1, scale(3));
    fill_area(dc, &part, palette(GRAY20, COLOR_3DSHADOW));
    if (handle->flag > 0) {
      part.right = MulDiv(area.right, min(1000, handle->flag), 1000);
      fill_area(dc, &part, palette(BLUE, COLOR_HIGHLIGHT));
    } else if (handle->flag < 0) {
      part.right = min(area.right, scale(44));
      fill_area(dc, &part, palette(BLUE, COLOR_HIGHLIGHT));
    }
    outline(dc, area, palette(GRAY30, COLOR_WINDOWTEXT), 1);
  }
  if (handle->rule > 0) {
    part = area;
    part.left = 0;
    part.top = handle->rule;
    if (handle->kind == UI_DIALOG || handle->kind == UI_FORM) fill_area(dc, &part, palette(GRAY10, COLOR_WINDOW));
    part.bottom = part.top + 1;
    fill_area(dc, &part, palette(GRAY20, COLOR_WINDOWTEXT));
  }
  if (handle->kind == UI_PAGE && handle->rail) {
    part = area;
    part.right = max(1, scale(1));
    fill_area(dc, &part, palette(GRAY30, COLOR_WINDOWTEXT));
  }
  if (handle->composer.bottom > handle->composer.top)
  {
    part = handle->composer;
    paint_field(dc, part, yaca_fx_value(handle->window, YACA_FOCUS, handle->editing * 256), CANVAS);
    InflateRect(&part, -scale(2), -scale(2));
    part.top = part.bottom - scale(46);
    fill_area(dc, &part, palette(GRAY10, COLOR_WINDOW));
  }
  if (handle->kind == UI_DIALOG || handle->kind == UI_FORM) {
    if (handle->groups) {
      SelectObject(dc, g_font_strong);
      SetTextColor(dc, palette(INK, COLOR_WINDOWTEXT));
      SetBkMode(dc, TRANSPARENT);
      for (int n = 0; n < 6; ++n) {
        const property_group *group = handle->groups + n;
        RECT line = group->box;
        if (IsRectEmpty(&line) || !RectVisible(dc, &line)) continue;
        if (!group->title[0] || g_contrast || g_strong_contrast) {
          line.top += scale(9);
          outline(dc, line, palette(GRAY30, COLOR_WINDOWTEXT), max(1, scale(1)));
          if (!group->title[0]) continue;
        }
        SIZE size = {0};
        GetTextExtentPoint32W(dc, group->title, lstrlenW(group->title), &size);
        RECT label = group->box;
        label.left += scale(12);
        label.right = min(label.right - scale(6), label.left + size.cx + scale(3));
        label.bottom = label.top + scale(21);
        if (g_contrast || g_strong_contrast) {
          RECT backing = label;
          InflateRect(&backing, scale(5), 0);
          fill_area(dc, &backing, palette(CANVAS, COLOR_WINDOW));
        } else {
          /* A short accent and one hairline separate sections without boxing in every row. */
          RECT mark = {line.left + scale(2), line.top + scale(4), line.left + scale(5), line.top + scale(17)};
          fill_area(dc, &mark, BLUE);
          line.left = label.right + scale(9);
          line.top += scale(10);
          line.bottom = line.top + 1;
          if (line.right > line.left) fill_area(dc, &line, GRAY20);
        }
        DrawTextW(dc, group->title, -1, &label, DT_LEFT | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS);
      }
    }
    for (index = UI_FIRST_ID; index < UI_MAX_HANDLES; index++) {
      const ui_handle *child = &g_handles[index];
      if ((child->kind == UI_EDIT || child->kind == UI_MULTILINE || child->kind == UI_INPUT) &&
          child->window && &g_handles[child->parent] == handle && RectVisible(dc, &child->field) &&
          (GetWindowLongW(child->window, GWL_STYLE) & WS_VISIBLE)) {
        paint_field(dc, child->field, yaca_fx_value(child->window, YACA_FOCUS, child->editing * 256), CANVAS);
        if (child->danger) outline(dc, child->field, palette(RED, COLOR_WINDOWTEXT), max(1, scale(1)));
      }
    }
  }
  RestoreDC(dc, saved);
}

static ui_handle *g_painting;

/* Draw a control caption and note on the control being painted whether it had to be shortened.
 * A command, a choice or a heading should never lose words; ui_audit reports any that do.
 * @param dc HDC Target with the caption font selected.
 * @param text LPCWSTR Caption.
 * @param length int Character count, or -1 for a terminated string.
 * @param rect RECT* Available box.
 * @param format UINT DrawText flags, including an ellipsis style.
 * @return int result DrawText's height result.
 * @effect Paints the caption and may set clipped on the current control.
 */
static int draw_caption(HDC dc, LPCWSTR text, int length, RECT *rect, UINT format)
{
  if (g_painting && text && text[0]) {
    if (format & DT_SINGLELINE) {
      SIZE size;
      int count = length < 0 ? lstrlenW(text) : length;
      if (GetTextExtentPoint32W(dc, text, count, &size) && size.cx > rect->right - rect->left) g_painting->clipped = 1;
    } else {
      /* Wrapped text is shortened only when its lines need more height than the box. */
      RECT need = *rect;
      DrawTextW(dc, text, length, &need, (format & ~(DT_END_ELLIPSIS | DT_PATH_ELLIPSIS | DT_WORD_ELLIPSIS)) | DT_CALCRECT);
      if (need.bottom - need.top > rect->bottom - rect->top + 1) g_painting->clipped = 1;
    }
  }
  return DrawTextW(dc, text, length, rect, format);
}

/* Suspend painting of a window that is actually shown.
 * WM_SETREDRAW works by toggling the WS_VISIBLE style bit, so suspending and resuming a hidden
 * window would quietly mark it visible and let it cover the page in front of it. Every bulk
 * update goes through this pair instead of sending the message directly.
 * @param window HWND Control about to change in bulk.
 * @return int result Nonzero when painting was suspended and must be resumed with redraw_release.
 * @effect Suspends painting only for a window whose own style is visible.
 */
static int redraw_hold(HWND window)
{
  if (!(GetWindowLongW(window, GWL_STYLE) & WS_VISIBLE)) return 0;
  SendMessageW(window, WM_SETREDRAW, FALSE, 0);
  return 1;
}

/* Resume painting suspended by redraw_hold, leaving a window that was hidden untouched.
 * @param window HWND Same window passed to redraw_hold.
 * @param held int Result of redraw_hold.
 * @return void result No return value.
 * @effect Restores painting; the caller invalidates the changed area.
 */
static void redraw_release(HWND window, int held)
{
  if (held) SendMessageW(window, WM_SETREDRAW, TRUE, 0);
}

/* Draw a compact line icon without relying on a particular symbol font.
 * @param dc HDC Device context with a saved outer state.
 * @param name const_char* ASCII icon name supplied by the view.
 * @param x int Left edge of a 16-DIP box in pixels.
 * @param y int Top edge of the icon in pixels.
 * @param color COLORREF Line color.
 * @return void result No return value.
 * @effect Uses the shared device-scale icon cache, with a classic GDI fallback.
 */
static void draw_symbol(HDC dc, const char *name, int x, int y, COLORREF color)
{
  yaca_symbol(dc, name, x, y, scale(16), color);
}

/* @struct stock_icon_info Layout of SHSTOCKICONINFO, absent from the XP-targeted headers.
 * @field size DWORD Size of the complete structure.
 * @field icon HICON Shell-provided icon, released by the receiver.
 * @field system_index int Index in the system image list.
 * @field file_index int Index within the icon resource.
 * @field path WCHAR[MAX_PATH] Shell icon library path.
 */
typedef struct stock_icon_info {
  DWORD size;
  HICON icon;
  int system_index;
  int file_index;
  WCHAR path[MAX_PATH];
} stock_icon_info;

/* Vista and later Shell entry point, obtained at run time.
 * @param icon_id int Stock icon identifier.
 * @param flags UINT Return options for the Shell.
 * @param result stock_icon_info* Sized output structure.
 * @return HRESULT result S_OK if the requested icon was found.
 * @ownership The caller destroys the icon returned for SHGSI_ICON.
 */
typedef HRESULT (WINAPI *stock_icon_fn)(int icon_id, UINT flags, stock_icon_info *result);

static HICON g_shield;

/* Obtain the desktop's small security shield without importing a post-XP function.
 * @param none Requires the UI thread and an initialized Shell.
 * @return HICON result Owned shield or NULL when only the drawn fallback is available.
 * @ownership Release the returned handle with DestroyIcon on message loop exit.
 */
static HICON load_shield(void)
{
  HMODULE shell = GetModuleHandleW(L"shell32.dll");
  stock_icon_fn get_icon = shell ? (stock_icon_fn)(void *)GetProcAddress(shell, "SHGetStockIconInfo") : NULL;
  stock_icon_info info;
  ZeroMemory(&info, sizeof(info));
  info.size = sizeof(info);
  /* SIID_SHIELD and SHGSI_ICON | SHGSI_SMALLICON. */
  if (get_icon && SUCCEEDED(get_icon(77, SHGFI_ICON | SHGFI_SMALLICON, &info))) return info.icon;
  return NULL;
}

/* Resolve latency, failure and activity tones with the current high-contrast override.
 * @param flag int One for success, two for slow, three for failure, four for active work.
 * @return COLORREF result Theme-aware status color.
 */
static COLORREF signal_color(int flag)
{
  COLORREF color = flag == 1 ? (g_dark ? RGB(101,213,154) : RGB(12,108,60))
                 : flag == 2 ? (g_dark ? RGB(255,185,92) : RGB(158,76,0))
                 : flag == 3 ? RED : flag == 4 ? BLUE : GRAY60;
  return palette(color, COLOR_WINDOWTEXT);
}

/* Release the actual pixel-size copies when leaving a provider sheet or changing displays.
 * @param none Uses the two size variants of each bundled provider mark.
 * @return void result No return value.
 * @effect Frees both the mask and the color bitmap owned by each nonshared icon handle.
 */
static void release_provider_icons(void)
{
  for (size_t i = 0; i < sizeof(provider_icons) / sizeof(provider_icons[0]); ++i) {
    if (provider_icons[i]) DestroyIcon(provider_icons[i]);
    provider_icons[i] = NULL;
  }
}

/* Draw one provider mark directly from the native resource group, retaining the original colors.
 * @param dc HDC Destination.
 * @param id int Resource id associated with a model or preset.
 * @param rect RECT* Caption bounds adjusted to follow the icon.
 * @return void result No return value.
 * @effect Reserves one icon cell when a provider is present.
 * @ownership The UI owns size-specific handles and releases them on sheet retirement, scale change and exit.
 */
static void provider_icon(HDC dc, int id, RECT *rect)
{
  if (id < 201 || id > 212) return;
  int large = rect->bottom - rect->top >= scale(50);
  int size = scale(large ? 30 : 20);
  int slot = id - 201 + (large ? 12 : 0);
  if (!provider_icons[slot]) provider_icons[slot] = LoadImageW(GetModuleHandleW(NULL), MAKEINTRESOURCEW(id), IMAGE_ICON, size, size, 0);
  HICON icon = provider_icons[slot];
  if (icon) DrawIconEx(dc, rect->left, (rect->top + rect->bottom - size) / 2, icon, size, size, 0, NULL, DI_NORMAL);
  rect->left += scale(large ? 43 : 27);
}

/* Draw the round test indicator next to its textual status.
 * @param dc HDC Saved drawing context.
 * @param box RECT* Text bounds indented after drawing the indicator.
 * @param state int Test state. Slow but successful tests keep a green lamp.
 * @return void result No return value.
 * @effect Updates the line color and the start of the caption.
 */
static void connection_light(HDC dc, RECT *box, int state)
{
  int r = scale(4), x = box->left + r, y = (box->top + box->bottom) / 2;
  draw_symbol(dc, "status_dot", x - scale(8), y - scale(8), signal_color(state == 2 ? 1 : state));
  SetTextColor(dc, signal_color(state));
  box->left += scale(15);
}

/* Draw one part of a document tab or a compact command on the same strip.
 * @param handle const_ui_handle* Button with tab role, symbol and selection.
 * @param item const_DRAWITEMSTRUCT* Item bounds and target device.
 * @return void result No return value.
 * @effect Paints the full tab face and an accent line shared with its close button.
 */
static void paint_tab(const ui_handle *handle, const DRAWITEMSTRUCT *item)
{
  HDC dc = item->hDC;
  RECT rect = item->rcItem, line = rect;
  int active = handle->primary && handle->tab != 3;
  /* A strip command whose panel is open stays tinted with an accent icon. */
  int on = handle->primary && handle->tab == 3;
  int disabled = !!(item->itemState & ODS_DISABLED);
  int hot = !disabled && (handle->hot || (handle->peer && g_handles[handle->peer].hot) || (item->itemState & ODS_SELECTED));
  int edge = scale(1);
  int h = rect.bottom - rect.top;
  const ui_handle *title = handle->tab == 2 && handle->peer ? &g_handles[handle->peer] : handle;
  int hover = disabled ? 0 : yaca_fx_value(title->window, YACA_HOVER, hot ? 256 : 0);
  COLORREF face = on ? HOVER : yaca_fx_color(active ? CANVAS : GRAY10, HOVER, hover);
  COLORREF ink = palette(active || on ? BLUE : hot ? INK : GRAY70, active || on ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT);
  if (disabled) ink = palette(GRAY50, COLOR_GRAYTEXT);
  WCHAR text[512];
  fill_area(dc, &rect, palette(face, active || on ? COLOR_HIGHLIGHT : COLOR_WINDOW));
  if (active) {
    line.bottom = line.top + scale(3);
    int phase = yaca_fx_value(title->window, YACA_SELECT, 256);
    if (phase < 256) {
      /* Intersect one growing line with the two adjacent button rectangles. */
      int width = rect.right - rect.left;
      RECT other;
      int peer = handle->peer && GetClientRect(g_handles[handle->peer].window, &other) ? other.right : 0;
      int end = MulDiv(width + peer, phase, 256);
      if (handle->tab == 2) end -= peer;
      line.right = line.left + max(0, min(width, end));
    }
    fill_area(dc, &line, ink);
  } else if (handle->tab == 3) {
    /* Icon actions inside the tab strip continue its baseline rule; elsewhere they sit on a band or
       over text and have none. */
    const ui_handle *band = handle->parent ? &g_handles[handle->parent] : NULL;
    if (band && band->strip > 0 && handle->requested.bottom <= band->strip + edge) {
      line.top = line.bottom - edge;
      fill_area(dc, &line, palette(GRAY30, COLOR_WINDOWTEXT));
    }
    if (on && !g_contrast) outline(dc, rect, yaca_fx_color(HOVER, BLUE, 96), 1);
    else if (hover && !g_contrast) outline(dc, rect, yaca_fx_color(face, GRAY30, hover), 1);
  } else {
    line.top = line.bottom - edge;
    fill_area(dc, &line, palette(GRAY30, COLOR_WINDOWTEXT));
  }
  if (handle->tab == 2 && !active) {
    line = rect;
    line.left = line.right - edge;
    line.top += scale(8);
    line.bottom -= scale(8);
    fill_area(dc, &line, palette(GRAY30, COLOR_WINDOWTEXT));
  }
  int glyph_y = rect.top + (h - scale(16)) / 2;
  if (!strcmp(handle->symbol, "uac")) {
    int x = rect.right - rect.left < scale(56) ? (rect.right - scale(16)) / 2 : scale(8);
    if (!g_shield || !DrawIconEx(dc, x, glyph_y, g_shield, scale(16), scale(16), 0, NULL, DI_NORMAL))
      draw_symbol(dc, "shield", x, glyph_y, ink);
    if (rect.right - rect.left < scale(56)) return;
    rect.left += scale(30);
  }
  if (handle->tab == 2 || (handle->tab == 3 && rect.right - rect.left < scale(56))) {
    const char *symbol = handle->flag && !strcmp(handle->symbol, "eye") ? "hidden" : handle->symbol;
    draw_symbol(dc, symbol, (rect.right + rect.left - scale(16)) / 2, glyph_y, ink);
    if (!disabled && (item->itemState & ODS_FOCUS) && !(item->itemState & ODS_NOFOCUSRECT)) {
      InflateRect(&rect, -scale(3), -scale(3));
      DrawFocusRect(dc, &rect);
    }
    return;
  }
  rect.left += scale(handle->tab == 1 ? 12 : 8);
  rect.right -= scale(4);
  if (handle->symbol[0] && strcmp(handle->symbol, "uac")) {
    draw_symbol(dc, handle->symbol, rect.left, glyph_y, handle->danger ? palette(RED, COLOR_WINDOWTEXT) : ink);
    rect.left += scale(23);
  }
  GetWindowTextW(item->hwndItem, text, 512);
  SetTextColor(dc, ink);
  SetBkMode(dc, TRANSPARENT);
  SelectObject(dc, active ? g_font_strong : g_font_ui);
  draw_caption(dc, text, -1, &rect, DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
}

/* Draw a quiet inline action: a small icon and a caption in secondary ink, accent on hover.
 * @param handle const_ui_handle* Button created with tab style 4.
 * @param item const_DRAWITEMSTRUCT* Owner-draw request for the button.
 * @return void result No return value.
 * @effect Paints on the document background without a frame. Keyboard focus draws a focus rectangle.
 */
static void paint_link(const ui_handle *handle, const DRAWITEMSTRUCT *item)
{
  HDC dc = item->hDC;
  RECT rect = item->rcItem;
  int disabled = (item->itemState & ODS_DISABLED) != 0;
  int pressed = (item->itemState & ODS_SELECTED) != 0;
  int hover = disabled ? 0 : pressed ? 256 : yaca_fx_value(handle->window, YACA_HOVER, handle->hot ? 256 : 0);
  COLORREF ink = disabled ? palette(GRAY50, COLOR_GRAYTEXT) : palette(yaca_fx_color(GRAY50, BLUE, hover), COLOR_WINDOWTEXT);
  WCHAR text[64];
  int length = GetWindowTextW(item->hwndItem, text, 64);
  /* The shared glyph atlas holds one size, so inline actions use the standard 16 px icons. */
  int icon = scale(16);
  fill_area(dc, &rect, palette(handle->rail ? GRAY10 : CANVAS, COLOR_WINDOW));
  if (!strcmp(handle->symbol, "url")) {
    SIZE extent = {0};
    ink = disabled ? palette(GRAY50, COLOR_GRAYTEXT) :
          palette(yaca_fx_color(BLUE, INK, hover), COLOR_HOTLIGHT);
    SelectObject(dc, g_font_ui);
    SetTextColor(dc, ink);
    SetBkMode(dc, TRANSPARENT);
    rect.left += scale(3);
    draw_caption(dc, text, length, &rect, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX);
    if (GetTextExtentPoint32W(dc, text, length, &extent)) {
      RECT line = rect;
      line.top = (rect.top + rect.bottom + extent.cy) / 2 - 1;
      line.bottom = min(rect.bottom, line.top + max(1, scale(1)));
      line.right = min(rect.right, rect.left + extent.cx);
      fill_area(dc, &line, ink);
    }
    if (!disabled && (item->itemState & ODS_FOCUS) && !(item->itemState & ODS_NOFOCUSRECT))
      DrawFocusRect(dc, &item->rcItem);
    return;
  }
  if (!strcmp(handle->symbol, "light")) {
    /* A test link carries its state lamp; the caption takes the state's color until pointed at. */
    int state = disabled && handle->flag != 4 ? 0 : handle->flag;
    SIZE extent;
    SelectObject(dc, g_font_small ? g_font_small : g_font_ui);
    SetBkMode(dc, TRANSPARENT);
    /* Right-aligned, so the lamp and caption end under the field's trailing button; a status line
       created with left = true starts at the left edge instead. */
    if (!handle->align_left && GetTextExtentPoint32W(dc, text, length, &extent))
      rect.left = max(rect.left + scale(3), rect.right - scale(3) - scale(15) - extent.cx);
    connection_light(dc, &rect, state);
    if (hover && state != 4) SetTextColor(dc, palette(yaca_fx_color(state ? signal_color(state) : GRAY50, BLUE, hover), COLOR_WINDOWTEXT));
    draw_caption(dc, text, length, &rect, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX);
    if (!disabled && (item->itemState & ODS_FOCUS) && !(item->itemState & ODS_NOFOCUSRECT)) DrawFocusRect(dc, &item->rcItem);
    return;
  }
  if (handle->symbol[0]) draw_symbol(dc, handle->symbol, rect.left + scale(3), (rect.bottom + rect.top - icon) / 2, ink);
  rect.left += scale(3) + (handle->symbol[0] ? icon + scale(4) : 0);
  SelectObject(dc, g_font_small ? g_font_small : g_font_ui);
  SetTextColor(dc, ink);
  SetBkMode(dc, TRANSPARENT);
  draw_caption(dc, text, length, &rect, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX);
  if (!disabled && (item->itemState & ODS_FOCUS) && !(item->itemState & ODS_NOFOCUSRECT)) {
    RECT focus = item->rcItem;
    DrawFocusRect(dc, &focus);
  }
}

/* Draw a compact mode choice with a stable semantic hue independent of its position.
 * @param dc HDC Owning button's device context.
 * @param box RECT Physical bounds.
 * @param handle const_ui_handle* Button with a one-based permission identity, or zero for a list filter.
 * @param text WCHAR* Writable local caption. Inactive permissions show an initial, filters their full caption.
 * @param pressed int Nonzero for a depressed button.
 * @return void result No return value.
 * @effect Paints a colored caption, subtle selected fill and lower selection rule.
 */
static void paint_mode(HDC dc, RECT box, const ui_handle *handle, WCHAR *text, int pressed)
{
  const COLORREF day[] = { RGB(15,39,144), RGB(8,107,66), RGB(175,36,54), RGB(146,82,2) };
  const COLORREF night[] = { RGB(168,188,255), RGB(103,220,163), RGB(255,143,158), RGB(255,195,85) };
  const COLORREF light[] = { RGB(218,226,255), RGB(212,243,228), RGB(255,224,228), RGB(255,235,188) };
  const COLORREF dark[] = { RGB(36,47,91), RGB(18,58,47), RGB(77,29,42), RGB(72,46,14) };
  int index = min(3, max(0, handle->flag - 1));
  int active = handle->primary;
  COLORREF tone = (g_dark ? night : day)[index];
  COLORREF accent = index == 3 ? (g_dark ? RGB(255,195,85) : RGB(221,137,5)) : tone;
  COLORREF base = (g_dark ? dark : light)[index];
  int strength = yaca_fx_value(handle->window, YACA_SELECT, active ? 256 : 0);
  int hover = yaca_fx_value(handle->window, YACA_HOVER, handle->hot ? 256 : 0);
  int weight = pressed ? 256 : max(strength, hover / 2);
  fill_area(dc, &box, palette(yaca_fx_color(GRAY10, base, weight), active ? COLOR_HIGHLIGHT : COLOR_WINDOW));
  if (active) {
    RECT rule = box;
    rule.top = rule.bottom - scale(2);
    fill_area(dc, &rule, palette(accent, COLOR_HIGHLIGHTTEXT));
  }
  SelectObject(dc, active ? g_font_strong : g_font_ui);
  SIZE size;
  if (handle->flag && (!active || !GetTextExtentPoint32W(dc, text, lstrlenW(text), &size) ||
      size.cx + scale(6) > box.right - box.left)) text[1] = 0;
  SetTextColor(dc, palette(tone, active ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
  SetBkMode(dc, TRANSPARENT);
  DrawTextW(dc, text, -1, &box, DT_VCENTER | DT_SINGLELINE | DT_CENTER | DT_NOPREFIX | DT_END_ELLIPSIS);
}

/* Draw a solid handle and reserve space for the complete dotted focus rectangle.
 * @param dc HDC Buffered slider or time bar surface.
 * @param x int Horizontal center in pixels.
 * @param mid int Center line of the track.
 * @param ink COLORREF Outline and active rail color.
 * @param enabled int Whether the setting accepts input.
 * @param held int Whether this handle owns the current drag.
 * @param focused int Whether to draw the focus cue for this handle.
 * @param light int Nonzero for the light interval's leading handle.
 * @return void result No return value.
 * @effect Paints the handle and its focus cue using stock brushes.
 */
static void paint_grip(HDC dc, int x, int mid, COLORREF ink, int enabled, int held, int focused, int light)
{
  int half = scale(held ? 7 : 6), stroke = max(1, scale(1));
  int gap = max(1, scale(2));
  /* Independent DPI rounding can lose a pixel on a short track. Leave the top edge
     inside the paintable area, even at the intermediate Windows scaling factors. */
  int tall = max(1, min(scale(10), mid - gap - 1));
  RECT knob = {x - half, mid - tall, x + half, mid + tall};
  COLORREF face = light ? palette(CANVAS, COLOR_WINDOW) :
      palette(enabled ? (held ? BLUE : ACCENT) : GRAY50, enabled ? COLOR_HIGHLIGHT : COLOR_GRAYTEXT);
  fill_area(dc, &knob, face);
  outline(dc, knob, ink, stroke);
  if (focused && enabled) {
    InflateRect(&knob, gap, gap);
    DrawFocusRect(dc, &knob);
  }
}

/* Paint a local 24-hour interval with separate sun-up and evening handles.
 * @param dc HDC Saved button surface.
 * @param box RECT Client area in device pixels.
 * @param h const_ui_handle* Minute pair packed in two eleven-bit values.
 * @param disabled int Nonzero for a fixed theme.
 * @return void result No return value.
 * @effect Draws the light portion in one or two segments when the interval crosses midnight.
 */
static void paint_day(HDC dc, RECT box, const ui_handle *h, int disabled)
{
  int x = scale(12), width = max(1, box.right - 2 * x), mid = box.bottom / 2;
  int at[2] = { x + MulDiv(h->flag >> 11, width, 1439), x + MulDiv(h->flag & 2047, width, 1439) };
  if (h->drag_from) at[h->drag_from - 1] = h->drag_top;
  COLORREF ink = palette(disabled ? GRAY50 : BLUE, disabled ? COLOR_GRAYTEXT : COLOR_HIGHLIGHT);
  COLORREF inactive = g_dark ? RGB(67,69,83) : RGB(194,199,211);
  COLORREF day = palette(disabled ? inactive : RGB(183,207,255), COLOR_WINDOW);
  RECT track = { x, mid - scale(3), x + width, mid + scale(3) };
  fill_area(dc, &box, palette(CANVAS, COLOR_WINDOW));
  fill_area(dc, &track, palette(disabled ? inactive : RGB(75,87,128), disabled ? COLOR_GRAYTEXT : COLOR_WINDOWTEXT));
  for (int i = 0; i < (at[0] <= at[1] ? 1 : 2); i++) {
    RECT part = track;
    part.left = i ? x : at[0];
    part.right = !i && at[0] > at[1] ? x + width : at[1];
    fill_area(dc, &part, day);
  }
  for (int hour = 0; hour <= 24; hour += 3) {
    int tick = x + MulDiv(width, hour, 24);
    RECT mark = {tick, mid + scale(5), tick + max(1,scale(1)), mid + scale(hour % 6 ? 7 : 10)};
    fill_area(dc, &mark, palette(GRAY50, COLOR_GRAYTEXT));
  }
  for (int n = 0; n < 2; n++) {
    int i = (n == 1) == (h->drag_to == 2);
    paint_grip(dc, at[i], mid, ink, !disabled, h->drag_from == i + 1, n == 1 && GetFocus() == h->window, !i);
  }
}

/* Apply a pointer or keyboard change without emitting repeated events at the same minute.
 * @param h ui_handle* Interval control, with the active endpoint in drag_to.
 * @param value int Requested minute of day.
 * @return void result No return value.
 * @effect Updates the preview immediately and schedules a coalesced Lua settings change.
 */
static void day_adjust(ui_handle *h, int value)
{
  int a = h->flag >> 11, b = h->flag & 2047;
  value = max(0, min(1439, value));
  if (h->drag_to == 2) b = value; else a = value;
  int pair = a * 2048 + b;
  if (a == b || h->flag == pair) return;
  h->flag = pair;
  InvalidateRect(h->window, NULL, FALSE);
  yaca_event_push("ui", handle_id(h->window), h->drag_from ? "drag" : "interval", pair, NULL, 0);
}

/* Round one edge using a coverage ramp one device pixel wide.
 * @param distance int Squared distance to the corner center in half-pixel units.
 * @param radius int Radius in physical pixels.
 * @return int result Coverage from zero to 256.
 */
static int edge_weight(int distance, int radius)
{
  if (radius < 1) return 0;
  int r = 2 * radius;
  int amount = 128 + (r * r - distance) * 64 / r;
  return min(256, max(0, amount));
}

/* Paint a restrained raised frame using the control's real DPI and a solid fallback.
 * @param dc HDC Buffered control surface.
 * @param rect RECT Full bounds in client pixels.
 * @param face COLORREF Surface fill after resolving pressed and hover states.
 * @param border COLORREF Resolved edge color.
 * @param ground COLORREF Surrounding parent surface.
 * @param raised int True for enabled interactive controls at rest.
 * @return void result No return value.
 * @effect Composes the face, a single highlight and four antialiased corners without allocating GDI objects.
 */
static void action_face(HDC dc, RECT rect, COLORREF face, COLORREF border, COLORREF ground, int raised)
{
  int line = max(1, scale(1));
  int radius = min(12, min(scale(3), min(rect.right - rect.left, rect.bottom - rect.top) / 2));
  fill_area(dc, &rect, face);
  outline(dc, rect, border, line);
  if (raised && radius > line) {
    RECT shine = {rect.left + radius, rect.top + line, rect.right - radius, rect.top + line + 1};
    fill_area(dc, &shine, yaca_fx_color(face, PAPER, g_dark ? 18 : 31));
    RECT base = {shine.left, rect.bottom - line, shine.right, rect.bottom};
    fill_area(dc, &base, yaca_fx_color(border, RGB(0,0,52), g_dark ? 28 : 16));
  }
  for (int y = 0; y < radius; ++y) {
    int dy = 2 * (radius - y) - 1;
    for (int x = 0; x < radius; ++x) {
      int dx = 2 * (radius - x) - 1;
      int d = dx * dx + dy * dy;
      int a = edge_weight(d, radius), b = edge_weight(d, radius - line);
      if (b == 256) continue;
      COLORREF color = yaca_fx_color(yaca_fx_color(ground, border, a), face, b);
      SetPixelV(dc, rect.left + x, rect.top + y, color);
      SetPixelV(dc, rect.right - x - 1, rect.top + y, color);
      SetPixelV(dc, rect.left + x, rect.bottom - y - 1, color);
      SetPixelV(dc, rect.right - x - 1, rect.bottom - y - 1, color);
    }
  }
}

/* Draw native actions using primary, secondary, ghost and tile treatments.
 * @param handle const_ui_handle* Button role and pointer state.
 * @param item const_DRAWITEMSTRUCT* Control geometry, state and target.
 * @return void result No return value.
 * @effect Paints within the caller's saved DC.
 */
static void paint_button(const ui_handle *handle, const DRAWITEMSTRUCT *item)
{
  HDC dc = item->hDC;
  RECT rect = item->rcItem;
  WCHAR text[512];
  int pressed = (item->itemState & ODS_SELECTED) != 0;
  int disabled = (item->itemState & ODS_DISABLED) != 0;
  if (!strcmp(handle->symbol, "dayrange")) { paint_day(dc, rect, handle, disabled); return; }
  int solid = handle->primary || handle->secondary;
  int tile = handle->tile && rect.bottom - rect.top >= scale(88);
  int left = handle->align_left || handle->tile;
  int shield = strcmp(handle->symbol, "uac") == 0;
  int border = !solid && !handle->flat && !handle->tile && !handle->segment;
  COLORREF face = handle->tile || handle->rail || handle->align_left ? GRAY10 : CANVAS;
  COLORREF ink = handle->danger ? RED : handle->rail || handle->tile || handle->align_left ? INK : BLUE;
  if (shield && !handle->flat) face = CANVAS;
  if (handle->segment == 1) {
    GetWindowTextW(item->hwndItem, text, 512);
    paint_mode(dc, rect, handle, text, pressed);
    return;
  }
  if (handle->segment) { face = GRAY10; ink = GRAY70; }
  if (!strcmp(handle->symbol, "folder") && handle->flat && !handle->rail && !handle->align_left) {
    face = CANVAS;
    ink = BLUE;
  }
  int hover = yaca_fx_value(handle->window, YACA_HOVER, handle->hot ? 256 : 0);
  if (handle->primary) {
    face = pressed ? RGB(15,35,124) : yaca_fx_color(ACCENT, g_dark ? RGB(75,104,222) : RGB(38,72,191), hover);
    ink = PAPER;
  } else if (handle->secondary) {
    face = pressed ? RGB(38,42,54) : yaca_fx_color(RGB(56,63,83), RGB(78,85,105), hover);
    ink = PAPER;
  } else {
    face = pressed ? GRAY20 : yaca_fx_color(face, HOVER, hover);
  }
  if (disabled) {
    face = solid ? yaca_fx_color(GRAY10, GRAY30, 124) : GRAY10;
    ink = GRAY60;
  }
  ink = palette(ink, disabled ? COLOR_GRAYTEXT : solid ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT);
  if (!g_contrast && (border || solid || handle->tile)) {
    const ui_handle *parent = g_handles + handle->parent;
    int on_rail = (parent->rule > 0 && handle->requested.top >= parent->rule && parent->kind == UI_FORM) ||
        (!IsRectEmpty(&parent->composer) && handle->requested.top >= parent->composer.top);
    COLORREF ground = on_rail ? GRAY10 : CANVAS;
    COLORREF edge = yaca_fx_color(GRAY30, BLUE, disabled ? 0 : hover);
    if (handle->tile) edge = yaca_fx_color(yaca_fx_color(GRAY10, GRAY30, 72), BLUE, hover);
    if (solid && !disabled) edge = yaca_fx_color(face, g_dark ? PAPER : RGB(0,0,74), 45);
    if (handle->standard) {
      if (!disabled) ink = handle->danger ? RED : yaca_fx_color(INK, BLUE, hover);
      if (g_dark && !disabled && !pressed) face = yaca_fx_color(RGB(29,31,38), HOVER, hover);
    }
    action_face(dc, rect, face, edge, ground, !disabled && !pressed);
  } else {
    fill_area(dc, &rect, palette(face, solid ? COLOR_HIGHLIGHT : COLOR_WINDOW));
    if (g_contrast) outline(dc, rect, ink, max(1, scale(1)));
  }
  SelectObject(dc, tile || (solid && !disabled && !handle->symbol[0]) ? g_font_strong : g_font_ui);
  SetBkMode(dc, TRANSPARENT);
  SetTextColor(dc, ink);
  GetWindowTextW(item->hwndItem, text, 512);
  if (handle->rail && handle->align_left && !handle->tab) {
    int compact = rect.right < scale(60);
    COLORREF color = palette(handle->primary ? BLUE : INK, handle->primary ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT);
    fill_area(dc, &rect, palette(handle->primary ? HOVER : handle->hot ? GRAY20 : GRAY10,
                                handle->primary ? COLOR_HIGHLIGHT : COLOR_WINDOW));
    if (handle->primary) {
      RECT edge = rect;
      edge.right = scale(3);
      fill_area(dc, &edge, color);
    }
    draw_symbol(dc, handle->symbol, compact ? (rect.right - scale(16)) / 2 : scale(10),
                (rect.bottom - scale(16)) / 2, color);
    if (!compact) {
      rect.left = scale(34);
      SetTextColor(dc, color);
      SelectObject(dc, handle->primary ? g_font_strong : g_font_ui);
      draw_caption(dc, text, -1, &rect, DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
    }
    return;
  }
  if (handle->segment == 2) {
    int y = (rect.top + rect.bottom - scale(16)) / 2;
    if (handle->flag) {
      int amount = yaca_fx_value(handle->window, YACA_SELECT, handle->flag == 1 ? 256 : 0);
      int u = MulDiv(scale(5), amount, 256), v = scale(5) - u;
      int cx = scale(17), cy = y + scale(8);
      SelectObject(dc, GetStockObject(DC_PEN));
      SetDCPenColor(dc, palette(BLUE, COLOR_WINDOWTEXT));
      MoveToEx(dc, cx + u - v / 2, cy - v - u / 2, NULL);
      LineTo(dc, cx + v / 2, cy + u / 2);
      LineTo(dc, cx - u - v / 2, cy + v - u / 2);
    } else draw_symbol(dc, handle->symbol, scale(9), y, palette(BLUE, COLOR_WINDOWTEXT));
    if (!handle->flag) draw_symbol(dc, "next", rect.right - scale(23), y, ink);
    SelectObject(dc, g_font_strong);
    SetTextColor(dc, palette(handle->hot ? BLUE : INK, COLOR_WINDOWTEXT));
    rect.left += scale(34);
    rect.right -= scale(handle->flag ? 4 : 27);
    draw_caption(dc, text, -1, &rect, DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
    return;
  }
  if (!strcmp(handle->symbol, "divider")) {
    rect.top += scale(2);
    rect.bottom = rect.top + scale(1);
    fill_area(dc, &rect, palette(handle->drag_from || handle->hot ? BLUE : GRAY20, COLOR_WINDOWTEXT));
    return;
  }
  if (!strcmp(handle->symbol, "split")) {
    RECT bar = rect;
    bar.left = (rect.right - scale(1)) / 2;
    bar.right = bar.left + scale(handle->drag_from ? 2 : 1);
    fill_area(dc, &bar, palette(handle->drag_from || handle->hot ? BLUE : GRAY30, COLOR_WINDOWTEXT));
    return;
  }
  if (!strcmp(handle->symbol, "light")) {
    int label = rect.right - rect.left >= scale(78);
    rect.left = label ? scale(11) : (rect.right - scale(8)) / 2;
    connection_light(dc, &rect, disabled && handle->flag != 4 ? 0 : handle->flag);
    if (label) {
      rect.right -= scale(7);
      SetTextColor(dc, ink);
      draw_caption(dc, text, -1, &rect, DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
    }
    return;
  }
  if (!strcmp(handle->symbol, "provider")) {
    int large = handle->detail && rect.bottom - rect.top >= scale(50);
    if (hover && !g_contrast) {
      RECT bar = rect;
      bar.right = bar.left + scale(3);
      fill_area(dc, &bar, yaca_fx_color(face, BLUE, hover));
    }
    rect.left += scale(large ? 15 : 11);
    if (handle->flag) provider_icon(dc, handle->flag, &rect);
    else {
      draw_symbol(dc, "settings", rect.left + scale(2), (rect.bottom - scale(16)) / 2, ink);
      rect.left += scale(27);
    }
    draw_symbol(dc, "next", rect.right - scale(27) + MulDiv(hover, scale(3), 256),
                (rect.bottom - scale(16)) / 2, palette(yaca_fx_color(GRAY60, BLUE, hover), COLOR_WINDOWTEXT));
    rect.right -= scale(32);
    if (large) {
      RECT detail = rect;
      int mid = (rect.top + rect.bottom) / 2;
      detail.top = mid + scale(1);
      detail.bottom = mid + scale(20);
      SelectObject(dc, g_font_small);
      SetTextColor(dc, palette(GRAY70, COLOR_WINDOWTEXT));
      draw_caption(dc, handle->detail, -1, &detail, DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
      rect.top = mid - scale(20);
      rect.bottom = mid;
      SelectObject(dc, g_font_strong);
    }
    SetTextColor(dc, palette(INK, COLOR_WINDOWTEXT));
    draw_caption(dc, text, -1, &rect, DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
    return;
  }
  rect.left += scale(!handle->symbol[0] ? 8 : handle->align_left && !handle->rail ? 10 : 16);
  rect.right -= scale(!handle->symbol[0] || (handle->align_left && !handle->rail) ? 8 : 16);
  if (tile) {
    RECT label = rect;
    label.top += scale(43);
    label.bottom -= scale(6);
    label.right -= scale(16);
    draw_symbol(dc, handle->symbol, rect.left, rect.top + scale(16), palette(BLUE, COLOR_WINDOWTEXT));
    draw_symbol(dc, "arrow", rect.right - scale(16), rect.bottom - scale(28), ink);
    draw_caption(dc, text, -1, &label, DT_WORDBREAK | DT_NOPREFIX | DT_END_ELLIPSIS);
    return;
  }
  if (handle->symbol[0]) {
    int x = left ? rect.left : rect.right - scale(16);
    int y = (rect.top + rect.bottom - scale(16)) / 2;
    if (!shield || !g_shield || !DrawIconEx(dc, x, y, g_shield, scale(16), scale(16), 0, NULL, DI_NORMAL))
      draw_symbol(dc, shield ? "shield" : handle->symbol, x, y, handle->tile && !g_contrast ? BLUE : ink);
    if (left) rect.left += scale(28);
    else rect.right -= scale(24);
  }
  draw_caption(dc, text, -1, &rect, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS
            | (handle->symbol[0] ? DT_LEFT : DT_CENTER));
}

/* Draw the title, activity, metadata and optional workspace of a native history row.
 * @param handle const_ui_handle* List control and sidebar placement.
 * @param item const_DRAWITEMSTRUCT* Zero-based row index, state and bounds.
 * @return void result No return value.
 * @effect Paints the selected row and its metadata in the caller's saved device context.
 */
static void paint_history(const ui_handle *handle, const DRAWITEMSTRUCT *item)
{
  HDC dc = item->hDC;
  RECT rect = item->rcItem;
  int selected = (item->itemState & ODS_SELECTED) != 0;
  WCHAR text[1024], *detail;
  LRESULT length;
  fill_area(dc, &rect, palette(handle->rail ? GRAY10 : CANVAS, COLOR_WINDOW));
  if (item->itemID == (UINT)-1) return;
  length = SendMessageW(item->hwndItem, LB_GETTEXTLEN, item->itemID, 0);
  if (length < 0 || length >= 1024) return;
  SendMessageW(item->hwndItem, LB_GETTEXT, item->itemID, (LPARAM)text);
  detail = wcschr(text, L'\n');
  if (detail != NULL) *detail++ = 0;
  int hovered = handle->row_hot == (int)item->itemID + 1;
  if (hovered && !selected) fill_area(dc, &rect, palette(HOVER, COLOR_WINDOW));
  if (selected) {
    RECT bar = rect;
    fill_area(dc, &rect, palette(GRAY20, COLOR_HIGHLIGHT));
    bar.right = bar.left + scale(4);
    fill_area(dc, &bar, palette(BLUE, COLOR_HIGHLIGHTTEXT));
  }
  rect.left += scale(12);
  rect.right -= scale(8);
  rect.top += scale(5);
  if (handle->pinned && (item->itemData & 256)) {
    if (hovered || handle->drag_from) {
      RECT dot = {item->rcItem.left + scale(6), item->rcItem.top + scale(25),
                  item->rcItem.left + scale(8), item->rcItem.top + scale(27)};
      for (int i = 0; i < 3; ++i) {
        fill_area(dc, &dot, palette(hovered ? BLUE : GRAY50, selected ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
        OffsetRect(&dot, 0, scale(5));
      }
    }
    rect.left += scale(3);
  }
  SetBkMode(dc, TRANSPARENT);
  SetTextColor(dc, palette(INK, selected ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
  SelectObject(dc, selected ? g_font_strong : g_font_ui);
  int marked = (item->itemData & 256) != 0;
  int right = rect.right;
  if (hovered || marked) {
    int count = hovered ? 2 : 1;
    for (int i = 1; i <= count; ++i) {
      RECT action = item->rcItem;
      action.right -= scale(4 + (i - 1) * 24);
      action.left = action.right - scale(24);
      action.top += scale(2);
      action.bottom = action.top + scale(22);
      int focus = hovered && handle->row_action == i;
      COLORREF color = palette(focus || (i == 1 && marked) ? BLUE : GRAY70,
          selected ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT);
      if (focus && !g_contrast) fill_area(dc, &action, palette(CANVAS, COLOR_WINDOW));
      draw_symbol(dc, i == 2 ? "dots" : marked ? "marked" : "mark", action.left + scale(4), action.top + scale(3), color);
    }
    rect.right -= scale(count * 24);
  }
  SIZE measure;
  if (handle->rail && GetTextExtentPoint32W(dc, text, lstrlenW(text), &measure) && measure.cx > rect.right - rect.left)
    SelectObject(dc, g_font_small);
  DrawTextW(dc, text, -1, &rect, DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
  rect.right = right;
  if (detail) {
    WCHAR *path = wcschr(detail, L'\n');
    if (path) *path++ = 0;
    int left = rect.left;
    rect.top += scale(18);
    SelectObject(dc, g_font_small);
    SetTextColor(dc, palette(GRAY70, selected ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
    WCHAR *end = wcschr(detail, L'\t');
    if (end) {
      *end++ = 0;
      RECT badge = rect;
      SIZE rest = {0,0};
      /* The state may use all the room that the time beside it leaves. */
      GetTextExtentPoint32W(dc, end, lstrlenW(end), &rest);
      int widest = max(scale(76), rect.right - rect.left - scale(9) - rest.cx);
      badge.right = min(badge.right, badge.left + widest);
      SetTextColor(dc, palette(signal_color((int)item->itemData & 255), selected ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
      DrawTextW(dc, detail, -1, &badge, DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
      SIZE size = {0,0};
      GetTextExtentPoint32W(dc, detail, lstrlenW(detail), &size);
      rect.left += min(size.cx, widest) + scale(9);
      SetTextColor(dc, palette(GRAY70, selected ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
      detail = end;
    }
    DrawTextW(dc, detail, -1, &rect, DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
    if (path && *path) {
      rect.left = left;
      rect.top += scale(17);
      SetTextColor(dc, palette(selected ? GRAY70 : GRAY60, selected ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
      DrawTextW(dc, path, -1, &rect, DT_SINGLELINE | DT_NOPREFIX | DT_PATH_ELLIPSIS | DT_END_ELLIPSIS);
    }
  }
}

/* Refresh exactly one visible row after a pointer transition.
 * @param window HWND Conversation list.
 * @param row int One-based row index or zero outside the list.
 * @return void result No return value.
 * @effect Invalidates the row without erasing its background.
 */
static void refresh_history_row(HWND window, int row)
{
  RECT box;
  if (row > 0 && SendMessageW(window, LB_GETITEMRECT, row - 1, (LPARAM)&box) != LB_ERR)
    InvalidateRect(window, &box, FALSE);
}

/* Show the unabridged workspace and title while a row is under the pointer.
 * @param view ui_handle* List registered in its owner's native tooltip.
 * @param row int Visible one-based entry, or zero to restore general keyboard guidance.
 * @return void result No return value.
 * @effect Updates the existing tooltip only on row transitions.
 * @ownership Keeps one bounded string alive until it is replaced or the list is destroyed.
 */
static void history_hint(ui_handle *view, int row)
{
  if (!view->tip || !view->hint || (!row && !view->detail)) return;
  WCHAR *value = NULL;
  if (row > 0) {
    LRESULT length = SendMessageW(view->window, LB_GETTEXTLEN, row - 1, 0);
    if (length < 0 || length >= 1024) return;
    size_t size = (size_t)length + 4 + wcslen(view->hint);
    value = (WCHAR *)malloc(size * sizeof(WCHAR));
    if (!value) return;
    if (SendMessageW(view->window, LB_GETTEXT, row - 1, (LPARAM)value) == LB_ERR) { free(value); return; }
    for (WCHAR *at = value; *at; at++) if (*at == '\t') *at = L' ';
    wcscat(value, L"\n\n");
    wcscat(value, view->hint);
  }
  TOOLINFOW info = {0};
  info.cbSize = TTTOOLINFOW_V2_SIZE;
  info.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
  info.hwnd = GetParent(view->window);
  info.uId = (UINT_PTR)view->window;
  info.lpszText = value ? value : view->hint;
  SendMessageW(view->tip, TTM_UPDATETIPTEXTW, 0, (LPARAM)&info);
  free(view->detail);
  view->detail = value;
}

/* Paint the floating item and displaced neighbors on the list surface.
 * @param h ui_handle* List with a captured drag or settlement.
 * @return void result No return value.
 * @effect Completes a pending list paint without notifying the selection handler.
 */
static void paint_order(ui_handle *h);

#define BOOKMARK_TIMER 0x593e

/* Locate the boundary of the contiguous marked prefix without walking a long history on every pointer move.
 * @param window HWND History list ordered with all draggable items first.
 * @return int result Number of leading marked rows, zero for an empty list.
 */
static int bookmark_count(HWND window)
{
  int lo = 0, hi = (int)SendMessageW(window, LB_GETCOUNT, 0, 0);
  while (lo < hi) {
    int mid = lo + (hi - lo) / 2;
    if (SendMessageW(window, LB_GETITEMDATA, mid, 0) & 256) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

/* Retire a pinned-row gesture before a data refresh, cancellation or final drop.
 * @param h ui_handle* Capturing conversation list.
 * @return void result No return value.
 * @effect Stops edge scrolling and releases mouse capture before notifying any Lua handlers.
 */
static void stop_bookmark_drag(ui_handle *h)
{
  h->drag_from = h->drag_to = h->drag_edge = 0;
  KillTimer(h->window, BOOKMARK_TIMER);
  yaca_fx_cancel(h->window, YACA_REORDER);
  if (GetCapture() == h->window) ReleaseCapture();
  InvalidateRect(h->window, NULL, FALSE);
}

/* Move only the visual insertion gap. A short edge timer lets one-row docks reach other items.
 * @param h ui_handle* Pinned list, with mouse capture still held.
 * @param y int Current pointer height within the list.
 * @param tick int Nonzero when a held pointer triggered a timer.
 * @return void result No return value.
 * @effect Invalidates the changed rows and advances the viewport at most once per edge timer tick.
 */
static void move_bookmark(ui_handle *h, int y, int tick)
{
  HWND w = h->window;
  RECT client;
  GetClientRect(w, &client);
  int height = max(1, (int)SendMessageW(w, LB_GETITEMHEIGHT, 0, 0));
  int count = bookmark_count(w);
  int first = (int)SendMessageW(w, LB_GETTOPINDEX, 0, 0);
  if (count <= first || first < 0) return;
  int edge = min(client.bottom / 4, scale(16));
  int direction = y < edge && first > 0 ? -1 :
      y >= client.bottom - edge && first + max(1, client.bottom / height) < count ? 1 : 0;
  if (direction != h->drag_edge) {
    KillTimer(w, BOOKMARK_TIMER);
    h->drag_edge = direction;
    if (direction) SetTimer(w, BOOKMARK_TIMER, 140, NULL);
  }
  if (tick && direction) {
    SendMessageW(w, LB_SETTOPINDEX, first + direction, 0);
    first = (int)SendMessageW(w, LB_GETTOPINDEX, 0, 0);
  }
  int row = min(count, first + 1 + max(0, min(client.bottom - 1, y)) / height);
  int top = max(0, min(y - h->drag_grip, min(client.bottom - height, (count - first - 1) * height)));
  if (row != h->drag_to || top != h->drag_top || tick) {
    int previous = h->drag_to ? h->drag_to : h->drag_from;
    if (previous != row)
      yaca_fx_start(w, YACA_REORDER, (previous - 1) * height, (row - 1) * height, 115, 0, NULL, NULL);
    h->drag_to = row;
    h->drag_top = top;
    InvalidateRect(w, NULL, FALSE);
  }
}

/* Repaint one row of a plain list, if it exists.
 * @param window HWND Owner-drawn list.
 * @param row int One-based row, zero for none.
 * @return void result No return value.
 * @effect Invalidates the row's rectangle.
 */
static void refresh_list_row(HWND window, int row)
{
  RECT box;
  if (row > 0 && SendMessageW(window, LB_GETITEMRECT, row - 1, (LPARAM)&box) != LB_ERR) InvalidateRect(window, &box, FALSE);
}

/* Follow the pointer over a plain list: the row under it is tinted, including right after a scroll
 * moved the rows beneath a stationary pointer.
 * @param window HWND Owner-drawn list.
 * @param h ui_handle* Its handle.
 * @return void result No return value.
 * @effect Updates the hovered row and repaints the rows that changed.
 */
static void list_hover(HWND window, ui_handle *h)
{
  POINT pt;
  RECT client, box;
  int row = 0;
  GetCursorPos(&pt);
  int over = WindowFromPoint(pt) == window;
  ScreenToClient(window, &pt);
  GetClientRect(window, &client);
  if (over && PtInRect(&client, pt)) {
    LRESULT hit = SendMessageW(window, LB_ITEMFROMPOINT, 0, MAKELPARAM(pt.x, pt.y));
    if (!HIWORD(hit) && SendMessageW(window, LB_GETITEMRECT, LOWORD(hit), (LPARAM)&box) != LB_ERR && PtInRect(&box, pt))
      row = LOWORD(hit) + 1;
  }
  if (row == h->row_hot) return;
  if (!h->row_hot && row) {
    TRACKMOUSEEVENT track = {sizeof(track), TME_LEAVE, window, 0};
    TrackMouseEvent(&track);
  }
  refresh_list_row(window, h->row_hot);
  h->row_hot = row;
  refresh_list_row(window, row);
}

/* Combine the row of an event with the filling of the list that it refers to. The program handles events later and may
 * have replaced the rows by then.
 * @param number long long One-based row, or both rows of a move.
 * @param fill int Number of the filling.
 * @return long long result Number for the event, taken apart by the dispatcher.
 */
static long long row_number(long long number, int fill)
{
  return ((long long)fill << 32) | number;
}

/* Report an event on a row of a list.
 * @param id int List control.
 * @param type const_char* Event name.
 * @param number long long One-based row, zero for none, or both rows of a move.
 * @param fill int Number of the filling in which this row was seen.
 * @return void result No return value.
 * @effect Adds the event to the queue of the user interface.
 */
static void push_row(int id, const char *type, long long number, int fill)
{
  yaca_event_push("ui", id, type, row_number(number, fill), NULL, 0);
}

/* Give plain owner-drawn lists a pointer highlight that stays under the pointer while scrolling.
 * @param window HWND Subclassed list.
 * @param message UINT Window message.
 * @param wparam WPARAM Original message parameter.
 * @param lparam LPARAM Original message parameter.
 * @return LRESULT result Original list response.
 * @effect Tracks the hovered row; the list keeps all of its own behaviour.
 */
static LRESULT CALLBACK rows_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  WNDPROC original = (WNDPROC)GetPropW(window, L"YacaRowsProc");
  if (!original) return DefWindowProcW(window, message, wparam, lparam);
  int id = handle_id(window);
  if (message == WM_NCDESTROY) RemovePropW(window, L"YacaRowsProc");
  if (id && message == WM_MOUSELEAVE) {
    refresh_list_row(window, g_handles[id].row_hot);
    g_handles[id].row_hot = 0;
  }
  /* Windows scrolls a list by moving the painted pixels and repainting only the uncovered strip, which
     also moves hover tints and clipped edges painted for the old position. Any change of the top row
     repaints the whole list instead; a dozen owner-drawn rows cost little even on old hardware.
     The top row is read from the original procedure: a SendMessage would re-enter this one. */
  int scrolls = message == WM_MOUSEWHEEL || message == WM_VSCROLL || message == WM_KEYDOWN || message == WM_LBUTTONDOWN ||
                message == WM_LBUTTONUP || message == WM_MOUSEMOVE || message == WM_SIZE || message == LB_SETCURSEL ||
                message == LB_SETTOPINDEX;
  LRESULT top = scrolls ? CallWindowProcW(original, window, LB_GETTOPINDEX, 0, 0) : 0;
  if (id && g_handles[id].clearable && message == WM_LBUTTONDOWN) {
    /* LB_ITEMFROMPOINT sets the high word when the point lies below the last row. */
    LRESULT hit = SendMessageW(window, LB_ITEMFROMPOINT, 0, lparam);
    if (HIWORD(hit)) {
      SetFocus(window);
      if (SendMessageW(window, LB_GETCURSEL, 0, 0) != LB_ERR) {
        SendMessageW(window, LB_SETCURSEL, (WPARAM)-1, 0);
        SendMessageW(GetParent(window), WM_COMMAND, MAKEWPARAM(GetDlgCtrlID(window), LBN_SELCHANGE), (LPARAM)window);
      }
      return 0;
    }
  }
  LRESULT result = CallWindowProcW(original, window, message, wparam, lparam);
  if (scrolls && CallWindowProcW(original, window, LB_GETTOPINDEX, 0, 0) != top) InvalidateRect(window, NULL, FALSE);
  if (id && (message == WM_MOUSEMOVE || message == WM_MOUSEWHEEL || message == WM_VSCROLL || message == WM_KEYDOWN))
    list_hover(window, &g_handles[id]);
  if (id && (message == LB_RESETCONTENT || message == WM_SHOWWINDOW)) g_handles[id].row_hot = 0;
  return result;
}

/* Attach direct bookmark and context commands to history rows without activating the conversation.
 * @param window HWND Native list owned by the conversation controller.
 * @param message UINT Window message.
 * @param wparam WPARAM Button or key state.
 * @param lparam LPARAM Client coordinates for pointer messages.
 * @return LRESULT result Zero for a handled action, otherwise the original list response.
 * @effect Cancels a pending gesture on data replacement, capture loss or scrolling.
 * @ownership The saved native procedure is released with this list.
 */
static LRESULT CALLBACK history_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  WNDPROC original = (WNDPROC)GetPropW(window, L"YacaHistoryProc");
  if (!original) return DefWindowProcW(window, message, wparam, lparam);
  int id = handle_id(window);
  ui_handle *h = &g_handles[id];
  if (id && h->tip && (message == WM_LBUTTONDOWN || message == WM_LBUTTONUP || message == WM_MOUSEWHEEL ||
      message == WM_VSCROLL || message == WM_SIZE)) SendMessageW(h->tip, TTM_POP, 0, 0);
  if (id && h->pinned) {
    /* Keep the same buffered row renderer across press, drag, release and settlement. */
    if (message == WM_ERASEBKGND) return TRUE;
    if (message == WM_PAINT) { paint_order(h); return 0; }
    if (h->drag_from && (message == WM_CAPTURECHANGED || message == WM_CANCELMODE || message == WM_SHOWWINDOW ||
        message == LB_RESETCONTENT || message == WM_DESTROY || message == WM_MOUSEWHEEL || message == WM_VSCROLL))
      stop_bookmark_drag(h);
    if (message == WM_TIMER && wparam == BOOKMARK_TIMER) {
      if (h->drag_edge && h->drag_from && GetCapture() == window && (GetKeyState(VK_LBUTTON) & 0x8000)) {
        RECT client;
        GetClientRect(window, &client);
        move_bookmark(h, h->drag_edge < 0 ? 0 : client.bottom - 1, 1);
      } else KillTimer(window, BOOKMARK_TIMER);
      return 0;
    }
    if (message == WM_KEYDOWN && GetKeyState(VK_CONTROL) < 0 && (wparam == VK_UP || wparam == VK_DOWN)) {
      int from = (int)SendMessageW(window, LB_GETCURSEL, 0, 0) + 1;
      int to = from + (wparam == VK_UP ? -1 : 1);
      if (from && to >= 1 && max(from, to) <= bookmark_count(window))
        push_row(id, "reorder", (long long)from * 65536 + to, g_handles[id].fills);
      return 0;
    }
  }
  if (id && (message == WM_MOUSEMOVE || message == WM_LBUTTONDOWN ||
             message == WM_LBUTTONUP || message == WM_LBUTTONDBLCLK)) {
    POINT pt = { (short)LOWORD(lparam), (short)HIWORD(lparam) };
    RECT box;
    LRESULT hit = SendMessageW(window, LB_ITEMFROMPOINT, 0, lparam);
    int row = 0, action = 0;
    if (!HIWORD(hit) && SendMessageW(window, LB_GETITEMRECT, LOWORD(hit), (LPARAM)&box) != LB_ERR && PtInRect(&box, pt)) {
      row = LOWORD(hit) + 1;
      int dx = box.right - pt.x - scale(4);
      if (pt.y < box.top + scale(24) && dx >= 0 && dx < scale(48)) action = dx < scale(24) ? 1 : 2;
    }
    if (h->row_hot != row || h->row_action != action) {
      if (!h->row_hot && row) {
        TRACKMOUSEEVENT track = {sizeof(track), TME_LEAVE, window, 0};
        TrackMouseEvent(&track);
      }
      refresh_history_row(window, h->row_hot);
      if (h->row_hot != row && !h->drag_from) history_hint(h, row);
      h->row_hot = row;
      h->row_action = action;
      refresh_history_row(window, row);
    }
    if (action) SetCursor(LoadCursorW(NULL, IDC_HAND));
    if (message == WM_LBUTTONDBLCLK && action) return 0;
    if (message == WM_LBUTTONDOWN && action) {
      SetCapture(window);
      if (GetCapture() == window) h->row_press = row * 4 + action;
      return 0;
    }
    if (h->row_press) {
      if (message == WM_LBUTTONUP) {
        int match = h->row_press == row * 4 + action;
        h->row_press = 0;
        ReleaseCapture();
        if (match) push_row(id, action == 1 ? "bookmark" : "context", row, h->fills);
      }
      return 0;
    }
    if (h->pinned && message == WM_LBUTTONDOWN && row && row <= bookmark_count(window)) {
      SetFocus(window);
      SetCapture(window);
      if (GetCapture() != window) return 0;
      yaca_fx_cancel(window, YACA_SETTLE);
      h->drag_from = row;
      h->drag_origin = pt.y;
      h->drag_top = box.top;
      h->drag_grip = pt.y - box.top;
      return 0;
    }
    if (message == WM_LBUTTONDOWN) {
      h->held_row = row;
      h->held_fill = h->fills;
    }
    if (h->pinned && h->drag_from && (message == WM_MOUSEMOVE || message == WM_LBUTTONUP)) {
      int from = h->drag_from;
      if (h->drag_to || abs(pt.y - h->drag_origin) >= max(1, GetSystemMetrics(SM_CYDRAG))) {
        move_bookmark(h, pt.y, 0);
        SetCursor(LoadCursorW(NULL, IDC_SIZENS));
      }
      if (message == WM_LBUTTONUP) {
        RECT client;
        GetClientRect(window, &client);
        int inside = PtInRect(&client, pt);
        int to = h->drag_to;
        stop_bookmark_drag(h);
        if (inside && to && from != to) {
          int height = (int)SendMessageW(window, LB_GETITEMHEIGHT, 0, 0);
          int first = (int)SendMessageW(window, LB_GETTOPINDEX, 0, 0);
          h->landing = to;
          yaca_fx_start(window, YACA_SETTLE, h->drag_top - (to - first - 1) * height, 0, 110, 0, NULL, NULL);
          push_row(id, "reorder", (long long)from * 65536 + to, g_handles[id].fills);
        } else if (inside && !to && from == row && !action) {
          SendMessageW(window, LB_SETCURSEL, row - 1, 0);
          push_row(id, "select", row, h->fills);
        }
      }
      return 0;
    }
  }
  if (id && (message == WM_MOUSELEAVE || message == WM_MOUSEWHEEL || message == WM_VSCROLL ||
      message == LB_RESETCONTENT || message == WM_SHOWWINDOW || message == WM_CANCELMODE || message == WM_CAPTURECHANGED)) {
    refresh_history_row(window, h->row_hot);
    history_hint(h, 0);
    h->row_hot = h->row_action = 0;
    if (message != WM_MOUSELEAVE && h->row_press) {
      h->row_press = 0;
      if (GetCapture() == window) ReleaseCapture();
    }
  }
  if (message == WM_NCDESTROY) RemovePropW(window, L"YacaHistoryProc");
  if (id && message == WM_LBUTTONUP && h->held_row) {
    /* The rows can be replaced while the button is down. The click then still means the row it began on, not the
       one that the list has selected since. */
    int row = h->held_row;
    h->held_row = 0;
    h->held_moved = h->held_fill != h->fills;
    LRESULT result = CallWindowProcW(original, window, message, wparam, lparam);
    if (h->held_moved) push_row(id, h->flag ? "activate" : "select", row, h->held_fill);
    h->held_moved = 0;
    return result;
  }
  return CallWindowProcW(original, window, message, wparam, lparam);
}

/* Draw a native drop-down row or a reorderable priority list entry.
 * @param handle const_ui_handle* List box or combo box.
 * @param item const_DRAWITEMSTRUCT* Current row and drawing rectangle.
 * @return void result No return value.
 * @effect Paints selection, optional drag grip and a right-aligned keyboard shortcut.
 */
static void paint_row(const ui_handle *handle, const DRAWITEMSTRUCT *item)
{
  HDC dc = item->hDC;
  RECT rect = item->rcItem;
  int combo = handle->kind == UI_COMBO;
  int completion = handle->kind == UI_LIST && handle->flag && handle->density;
  int selected = (item->itemState & ODS_SELECTED) != 0;
  int closed = combo && (item->itemState & ODS_COMBOBOXEDIT);
  int active = selected && !closed;
  int hovered = !combo && !active && handle->row_hot && (int)item->itemID + 1 == handle->row_hot;
  COLORREF ink = palette(active ? BLUE : INK, active ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT);
  COLORREF ground = active ? HOVER : hovered ? yaca_fx_color(completion ? GRAY10 : CANVAS, HOVER, 150) : completion ? GRAY10 : CANVAS;
  fill_area(dc, &rect, palette(ground, active ? COLOR_HIGHLIGHT : COLOR_WINDOW));
  if (item->itemID == (UINT)-1) return;
  LONG length = SendMessageW(item->hwndItem, combo ? CB_GETLBTEXTLEN : LB_GETTEXTLEN, item->itemID, 0);
  WCHAR text[512];
  if (length < 0 || length >= 512) return;
  SendMessageW(item->hwndItem, combo ? CB_GETLBTEXT : LB_GETTEXT, item->itemID, (LPARAM)text);
  SetBkMode(dc, TRANSPARENT);
  SetTextColor(dc, ink);
  if (!combo && item->itemData == (ULONG_PTR)-2) {
    fill_area(dc, &rect, palette(GRAY10, COLOR_WINDOW));
    SetTextColor(dc, palette(GRAY70, COLOR_WINDOWTEXT));
    SelectObject(dc, g_font_strong);
    rect.left += scale(10);
    DrawTextW(dc, text, -1, &rect, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS);
    return;
  }
  if (!combo && item->itemData == (ULONG_PTR)-3) rect.left += scale(10);
  /* Selection changes color and adds a rule, never the weight, so the text keeps its width and glyphs. */
  SelectObject(dc, g_font_ui);
  if (active) {
    RECT line = rect;
    line.right = line.left + scale(3);
    fill_area(dc, &line, ink);
  }
  rect.left += scale(10);
  rect.right -= scale(10);
  int data = (int)item->itemData;
  if (completion) {
    RECT frame;
    WCHAR *label = wcschr(text, L'\t');
    const UINT format = DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX;
    GetClientRect(handle->window, &frame);
    IntersectClipRect(dc, item->rcItem.left, item->rcItem.top, item->rcItem.right, item->rcItem.bottom);
    outline(dc, frame, palette(GRAY30, COLOR_WINDOWFRAME), max(1, scale(1)));
    if (label) {
      RECT token = rect;
      *label++ = 0;
      token.right = min(rect.left + scale(156), rect.left + (rect.right - rect.left) * 2 / 5);
      SelectObject(dc, g_font_mono);
      SetTextColor(dc, palette(BLUE, active ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
      DrawTextW(dc, text, -1, &token, format);
      rect.left = token.right + scale(8);
      SelectObject(dc, g_font_ui);
      SetTextColor(dc, palette(active ? INK : GRAY70, active ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
      DrawTextW(dc, label, -1, &rect, format);
      return;
    }
  }
  /* Row icons: 1 folder, 2 file, 3 drive, 4 drive holding chats, 5 folder holding chats, 6 network, 7 disc. */
  static const char *const row_symbols[] = {"", "folder", "file", "drive", "drive", "folder", "monitor", "disk"};
  if (!handle->reorder && data >= 1 && data <= 7) {
    int y = (rect.top + rect.bottom - scale(16)) / 2;
    COLORREF color = palette(data == 2 ? GRAY60 : BLUE, COLOR_WINDOWTEXT);
    draw_symbol(dc, row_symbols[data], rect.left, y, color);
    if (data == 4 || data == 5) yaca_symbol_badge(dc, rect.left, y, scale(16), color, 255);
    rect.left += scale(24);
  } else if (!handle->reorder && data > 0) provider_icon(dc, data & 0xffff, &rect);
  if (handle->reorder) {
    WCHAR *shortcut = wcschr(text, L'\t');
    int mid = (rect.top + rect.bottom) / 2;
    for (int i = 0; i < 6; ++i) {
      RECT dot;
      int x = rect.left + scale(4 + (i % 2) * 5);
      int y = mid + scale((i / 2 - 1) * 5);
      SetRect(&dot, x, y, x + scale(2), y + scale(2));
      fill_area(dc, &dot, ink);
    }
    rect.left += scale(30);
    provider_icon(dc, data & 0xffff, &rect);
    if (shortcut && shortcut[1]) {
      *shortcut++ = 0;
      if (data >> 16) {
        RECT lamp = rect;
        lamp.left = rect.right - scale(106);
        connection_light(dc, &lamp, data >> 16);
      }
      SelectObject(dc, handle->keycaps ? g_font_mono : g_font_ui);
      DrawTextW(dc, shortcut, -1, &rect, DT_SINGLELINE | DT_VCENTER | DT_RIGHT | DT_NOPREFIX);
      SelectObject(dc, g_font_ui);
      SetTextColor(dc, ink);
      rect.right -= scale(126);
    } else if (shortcut) *shortcut = 0;
  }
  DrawTextW(dc, text, -1, &rect, DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
}

/* Compose only visible rows in bounded horizontal bands. The floating row is painted last.
 * @param h ui_handle* Reorderable list, with native selection and scroll state.
 * @return void result No return value.
 * @effect Renders a moving insertion gap without changing selection or refilling the list.
 * @ownership Borrows the frame surface during each band and ends one Win32 paint cycle.
 */
static void paint_order(ui_handle *h)
{
  HWND window = h->window;
  PAINTSTRUCT ps;
  HDC dest = BeginPaint(window, &ps);
  RECT box;
  GetClientRect(window, &box);
  int height = max(1, (int)SendMessageW(window, LB_GETITEMHEIGHT, 0, 0));
  int first = (int)SendMessageW(window, LB_GETTOPINDEX, 0, 0);
  int count = (int)SendMessageW(window, LB_GETCOUNT, 0, 0);
  int selected = (int)SendMessageW(window, LB_GETCURSEL, 0, 0);
  int from = h->drag_to ? h->drag_from - 1 : -1;
  int gap = yaca_fx_value(window, YACA_REORDER, (h->drag_to - 1) * height);
  int settle = yaca_fx_value(window, YACA_SETTLE, 0);
  int floating = from >= 0 ? from : settle ? (h->pinned ? h->landing - 1 : selected) : -1;
  for (int top = ps.rcPaint.top; top < ps.rcPaint.bottom; top += 224) {
    RECT band = { ps.rcPaint.left, top, ps.rcPaint.right, min(ps.rcPaint.bottom, top + 224) };
    HDC dc = yaca_surface_begin(dest, band);
    int saved = SaveDC(dc);
    if (saved) IntersectClipRect(dc, band.left, band.top, band.right, band.bottom);
    fill_area(dc, &band, palette(CANVAS, COLOR_WINDOW));
    int end = min(count, first + band.bottom / height + 2);
    for (int j = max(0, first + top / height - 1); j <= end; j++) {
      int i = j == end ? floating : j;
      if (i < 0 || i >= count || (j != end && i == floating)) continue;
      int y = (i - first) * height;
      if (i == floating) y = from >= 0 ? h->drag_top : y + settle;
      else if (from >= 0 && i > from) y -= min(height, max(0, gap - (i - 1) * height));
      else if (from >= 0) y += min(height, max(0, (i + 1) * height - gap));
      if (y >= band.bottom || y + height <= band.top) continue;
      DRAWITEMSTRUCT row = {0};
      row.hDC = dc;
      row.hwndItem = window;
      row.itemID = i;
      row.itemData = SendMessageW(window, LB_GETITEMDATA, i, 0);
      row.itemState = i == selected ? ODS_SELECTED : 0;
      SetRect(&row.rcItem, 0, y, box.right, y + height);
      if (h->history) paint_history(h, &row);
      else paint_row(h, &row);
      if (i == floating) outline(dc, row.rcItem, palette(BLUE, COLOR_HIGHLIGHTTEXT), max(1, scale(1)));
    }
    if (saved) RestoreDC(dc, saved);
    yaca_surface_end(dest, dc, band);
  }
  EndPaint(window, &ps);
}

/* Track a drag within the order list. Ctrl+Up/Down supplies a keyboard alternative.
 * @param window HWND Native reorderable priority list.
 * @param message UINT Window message.
 * @param wparam WPARAM Modifier or virtual-key data.
 * @param lparam LPARAM Pointer coordinates or key data.
 * @return LRESULT result Zero for handled moves, otherwise the original list result.
 * @effect Updates the insertion target and sends one source/destination pair on release.
 */
static LRESULT CALLBACK order_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  int id = handle_id(window);
  WNDPROC original = (WNDPROC)GetPropW(window, L"YacaOrderProc");
  if (!original) return DefWindowProcW(window, message, wparam, lparam);
  ui_handle *h = &g_handles[id];
  if (id && message == WM_ERASEBKGND) return TRUE;
  if (id && message == WM_PAINT) { paint_order(h); return 0; }
  if (id && (message == WM_LBUTTONDOWN || message == WM_MOUSEMOVE || message == WM_LBUTTONUP)) {
    if (message == WM_MOUSEMOVE && !h->drag_from) return CallWindowProcW(original, window, message, wparam, lparam);
    int first = (int)SendMessageW(window, LB_GETTOPINDEX, 0, 0);
    int count = (int)SendMessageW(window, LB_GETCOUNT, 0, 0);
    int height = max(1, (int)SendMessageW(window, LB_GETITEMHEIGHT, 0, 0));
    POINT pt = { (short)LOWORD(lparam), (short)HIWORD(lparam) };
    RECT client;
    GetClientRect(window, &client);
    if (message == WM_LBUTTONDOWN) {
      int row = first + pt.y / height + 1;
      if (row > count || !PtInRect(&client, pt)) return 0;
      SetFocus(window);
      SetCapture(window);
      if (GetCapture() != window) return 0;
      yaca_fx_cancel(window, YACA_SETTLE);
      h->drag_from = h->drag_to = row;
      h->drag_top = (row - first - 1) * height;
      h->drag_grip = pt.y - h->drag_top;
      if (SendMessageW(window, LB_GETCURSEL, 0, 0) != row - 1) {
        SendMessageW(window, LB_SETCURSEL, row - 1, 0);
        push_row(id, "select", row, h->fills);
      }
      return 0;
    }
    int from = h->drag_from;
    if (from) {
      int y = max(0, min(pt.y - h->drag_grip, min(client.bottom - height, (count - first - 1) * height)));
      int row = min(count, first + 1 + (y + height / 2) / height);
      if (y != h->drag_top || h->drag_to != row) {
        RECT dirty = { 0, min(y, h->drag_top) - height, client.right, max(y, h->drag_top) + 2 * height };
        if (h->drag_to != row)
          yaca_fx_start(window, YACA_REORDER, (h->drag_to - 1) * height, (row - 1) * height, 115, 0, NULL, NULL);
        h->drag_to = row;
        h->drag_top = y;
        InvalidateRect(window, &dirty, FALSE);
      }
      if (message == WM_LBUTTONUP) {
        int to = PtInRect(&client, pt) && row > 0 ? row : from;
        h->drag_from = 0;
        yaca_fx_cancel(window, YACA_REORDER);
        ReleaseCapture();
        if (to != from) push_row(id, "reorder", (long long)from * 65536 + to, g_handles[id].fills);
        yaca_fx_start(window, YACA_SETTLE, y - (to - first - 1) * height, 0, 110, 0, NULL, NULL);
        InvalidateRect(window, NULL, FALSE);
      }
      return 0;
    }
  }
  if (id && h->drag_from && (message == WM_CAPTURECHANGED || message == WM_CANCELMODE || message == WM_DESTROY)) {
    h->drag_from = 0;
    yaca_fx_cancel(window, YACA_REORDER);
    InvalidateRect(window, NULL, FALSE);
    if (GetCapture() == window) ReleaseCapture();
  }
  if (id && message == WM_KEYDOWN && GetKeyState(VK_CONTROL) < 0 && (wparam == VK_UP || wparam == VK_DOWN)) {
    int from = (int)SendMessageW(window, LB_GETCURSEL, 0, 0) + 1;
    int to = from + (wparam == VK_UP ? -1 : 1);
    if (from && to >= 1 && to <= SendMessageW(window, LB_GETCOUNT, 0, 0))
      push_row(id, "reorder", (long long)from * 65536 + to, g_handles[id].fills);
    return 0;
  }
  if (message == WM_NCDESTROY) RemovePropW(window, L"YacaOrderProc");
  return CallWindowProcW(original, window, message, wparam, lparam);
}

/* Position each visible line number from RichEdit, including partial top lines and fallback fonts.
 * @param h const_ui_handle* Number column with its source editor as a peer.
 * @param item const_DRAWITEMSTRUCT* Native owner-draw notification.
 * @return void result No return value.
 * @effect Paints only visible line numbers and a narrow border in the current palette.
 */
static void paint_numbers(const ui_handle *h, const DRAWITEMSTRUCT *item)
{
  HWND edit = g_handles[h->peer].window;
  HDC dc = item->hDC;
  RECT area = item->rcItem, edge = area;
  fill_area(dc, &area, palette(GRAY10, COLOR_BTNFACE));
  edge.left = edge.right - 1;
  fill_area(dc, &edge, palette(GRAY30, COLOR_GRAYTEXT));
  if (!edit) return;
  int first = (int)SendMessageW(edit, EM_GETFIRSTVISIBLELINE, 0, 0);
  int count = (int)SendMessageW(edit, EM_GETLINECOUNT, 0, 0);
  int current = (int)SendMessageW(edit, EM_LINEFROMCHAR, (WPARAM)-1, 0);
  SelectObject(dc, g_font_small);
  SetBkMode(dc, TRANSPARENT);
  TEXTMETRICW tm;
  GetTextMetricsW(dc, &tm);
  area.right -= scale(6);
  for (int line = max(0, first); line < count && line < first + 512; ++line) {
    LONG at = (LONG)SendMessageW(edit, EM_LINEINDEX, line, 0);
    if (at < 0) break;
    POINTL p = { 0, (line - first) * tm.tmHeight };
    document_message(edit, EM_POSFROMCHAR, (WPARAM)&p, at);
    if (p.y >= area.bottom) break;
    RECT box = { area.left, p.y, area.right, p.y + tm.tmHeight + scale(2) };
    WCHAR number[16];
    wsprintfW(number, L"%d", line + 1 + h->line_base);
    SetTextColor(dc, palette(line == current ? BLUE : GRAY70, COLOR_BTNTEXT));
    DrawTextW(dc, number, -1, &box, DT_SINGLELINE | DT_VCENTER | DT_RIGHT | DT_NOPREFIX);
  }
}

/* Keep a non-editable number column synchronized with vertical scroll, caret and font changes.
 * @param window HWND RichEdit source control.
 * @param message UINT Original control message.
 * @param wparam WPARAM Original first argument.
 * @param lparam LPARAM Original second argument.
 * @return LRESULT result Native response unchanged.
 * @effect Invalidates the sibling column after updates and releases subclass state at destruction.
 */
static LRESULT CALLBACK source_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  WNDPROC old = (WNDPROC)GetPropW(window, L"YacaSourceProc");
  if (!old) return DefWindowProcW(window, message, wparam, lparam);
  if (message == WM_NCDESTROY) RemovePropW(window, L"YacaSourceProc");
  LRESULT result = CallWindowProcW(old, window, message, wparam, lparam);
  /* A read-only source view, such as the text viewer, shows no caret. */
  if ((message == WM_SETFOCUS || message == WM_LBUTTONDOWN || message == WM_LBUTTONUP || message == WM_KEYDOWN ||
       message == WM_KEYUP || message == WM_LBUTTONDBLCLK) && GetFocus() == window &&
      (GetWindowLongW(window, GWL_STYLE) & ES_READONLY))
    HideCaret(window);
  if (message == WM_PAINT || message == WM_MOUSEWHEEL || message == WM_VSCROLL ||
      message == WM_KEYUP || message == WM_LBUTTONUP || message == WM_SIZE) {
    int id = handle_id(window);
    HWND gutter = id ? g_handles[g_handles[id].peer].window : NULL;
    if (gutter) InvalidateRect(gutter, NULL, FALSE);
  }
  return result;
}

/* Dispatch owner drawing for the original application icon, push buttons and history rows.
 * @param item const_DRAWITEMSTRUCT* Notification from a child window.
 * @return LRESULT result TRUE when drawing was handled.
 * @effect Paints a control and restores the incoming device context.
 */
static LRESULT paint_item(const DRAWITEMSTRUCT *item)
{
  int id = handle_id(item->hwndItem);
  int saved;
  ui_handle *handle;
  if (!id) return FALSE;
  handle = &g_handles[id];
  HDC target = item->hDC;
  DRAWITEMSTRUCT local = *item;
  if (!handle->picture && handle->kind != UI_LOGO)
    local.hDC = yaca_surface_begin(target, item->rcItem);
  item = &local;
  /* Commands, links and strip actions must show their whole caption. Document tabs, list rows
     and choices with user-supplied values may shorten theirs and are not audited. */
  handle->clipped = 0;
  g_painting = handle->tab == 1 || handle->tab == 2 || handle->kind == UI_COMBO || handle->kind == UI_LIST ||
      handle->reorder || handle->density || handle->picture ? NULL : handle;
  saved = SaveDC(item->hDC);
  if (!saved) {
    yaca_surface_end(target, item->hDC, item->rcItem);
    return FALSE;
  }
  if (handle->picture) {
    RECT area = item->rcItem;
    int width = area.right, height = area.bottom;
    HDC memory = CreateCompatibleDC(item->hDC);
    HBITMAP surface = memory ? CreateCompatibleBitmap(item->hDC, width, height) : NULL;
    HGDIOBJ old = surface ? SelectObject(memory, surface) : NULL;
    HDC output = surface ? memory : item->hDC;
    fill_area(output, &area, palette(GRAY10, COLOR_WINDOW));
    yaca_paint_picture(output, area, handle->picture);
    if (surface) {
      BitBlt(item->hDC, 0, 0, width, height, memory, 0, 0, SRCCOPY);
      SelectObject(memory, old);
      DeleteObject(surface);
    }
    if (memory) DeleteDC(memory);
  } else if (handle->tab == 4) {
    paint_link(handle, item);
  } else if (handle->tab) {
    paint_tab(handle, item);
  } else if (handle->kind == UI_GUTTER) {
    paint_numbers(handle, item);
  } else if (handle->kind == UI_LOGO) {
    /* The cached frame includes its background. Clearing the live DC here exposes
       a blank control while the eyes and satellite are still being rasterized. */
    POINT local_pointer = gaze_screen;
    int follow = g_motion && !handle->flag && gaze_root && !g_resizing_frame &&
        gaze_root == GetAncestor(handle->window, GA_ROOT) && ScreenToClient(handle->window, &local_pointer);
    yaca_draw_mark(item->hDC, item->rcItem, &handle->pose, palette(CANVAS, COLOR_WINDOW),
                   follow ? &local_pointer : NULL);
  } else if (handle->kind == UI_COMBO || handle->reorder || handle->density) {
    paint_row(handle, item);
  } else if (handle->kind == UI_LIST) {
    paint_history(handle, item);
  } else {
    paint_button(handle, item);
  }
  g_painting = NULL;
  if ((item->itemState & ODS_FOCUS) && !(item->itemState & ODS_NOFOCUSRECT)) {
    RECT focus = item->rcItem;
    /* Keep the mode's bottom selection rule visible underneath the keyboard focus frame. */
    if (handle->segment == 1 && handle->primary) focus.bottom -= scale(2);
    if (g_contrast) DrawFocusRect(item->hDC, &focus);
    else {
      outline(item->hDC, focus, BLUE, scale(2));
      if (!handle->tab && (handle->primary || handle->secondary)) {
        InflateRect(&focus, -scale(2), -scale(2));
        outline(item->hDC, focus, PAPER, scale(1));
      }
    }
  }
  RestoreDC(item->hDC, saved);
  yaca_surface_end(target, item->hDC, item->rcItem);
  return TRUE;
}

/* @struct drag_slot Immutable geometry and current shift for one live tab during a pointer gesture.
 * @field id int Title control id.
 * @field x int Original client x of this tab.
 * @field face int Width of its caption control.
 * @field width int Combined title and close width.
 * @field offset int Target horizontal translation.
 */
typedef struct drag_slot {
  int id, x, face, width, offset;
} drag_slot;

static drag_slot drag_tabs[UI_MAX_HANDLES / 2];
static int drag_count, drag_source, drag_left, drag_x;
static HWND drag_layer;

/* Paint the temporary strip from the same title and close renderers as the resting controls.
 * @param window HWND Passive sibling covering just the visible document strip.
 * @param message UINT Window message.
 * @param wparam WPARAM Message context.
 * @param lparam LPARAM Message data.
 * @return LRESULT result Transparent hit test, paint result or default window response.
 * @effect Draws the moving title last, above the adjacent tabs, without moving any document.
 */
static LRESULT CALLBACK drag_layer_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  if (message == WM_NCHITTEST) return HTTRANSPARENT;
  if (message == WM_ERASEBKGND) return TRUE;
  if (message != WM_PAINT) return DefWindowProcW(window, message, wparam, lparam);
  PAINTSTRUCT ps;
  HDC dest = BeginPaint(window, &ps);
  RECT bounds;
  GetClientRect(window, &bounds);
  HDC dc = yaca_surface_begin(dest, bounds);
  fill_area(dc, &bounds, palette(GRAY10, COLOR_WINDOW));
  for (int i = 0; i <= drag_count; ++i) {
    if (i == drag_source) continue;
    int moving = i == drag_count;
    const drag_slot *slot = &drag_tabs[moving ? drag_source : i];
    ui_handle *title = &g_handles[slot->id];
    if (!title->window || !title->peer || title->tab != 1) continue;
    int x = moving ? drag_x : slot->x + yaca_fx_value(title->window, YACA_TAB_SHIFT, slot->offset);
    x -= drag_left;
    for (int side = 0; side <= 1; ++side) {
      ui_handle *h = side ? &g_handles[title->peer] : title;
      int saved = SaveDC(dc);
      if (!saved) continue;
      OffsetViewportOrgEx(dc, x + (side ? slot->face : 0), 0, NULL);
      DRAWITEMSTRUCT item = {0};
      item.hDC = dc;
      item.hwndItem = h->window;
      item.itemState = moving ? ODS_SELECTED : 0;
      SetRect(&item.rcItem, 0, 0, side ? slot->width - slot->face : slot->face, bounds.bottom);
      IntersectClipRect(dc, 0, 0, item.rcItem.right, item.rcItem.bottom);
      paint_tab(h, &item);
      RestoreDC(dc, saved);
    }
    if (moving) {
      RECT box = {x, 0, x + slot->width, bounds.bottom};
      outline(dc, box, palette(BLUE, COLOR_HIGHLIGHT), max(1, scale(1)));
    }
  }
  yaca_surface_end(dest, dc, bounds);
  EndPaint(window, &ps);
  return 0;
}

/* Retire all temporary animation targets before releasing the strip window.
 * @param none Uses the single captured drag state on this GUI thread.
 * @return void result No return value.
 * @effect Clears shifts on drop, Escape, lost capture or source destruction.
 */
static void finish_strip(void)
{
  for (int i = 0; i < drag_count; ++i)
    yaca_fx_cancel(g_handles[drag_tabs[i].id].window, YACA_TAB_SHIFT);
  if (drag_layer && IsWindow(drag_layer)) DestroyWindow(drag_layer);
  drag_layer = NULL;
  drag_count = 0;
}

/* Hand a finished preview back to the real controls after the queued drop handler has run.
 * @param id int Source of the completed drop, possibly retired by the handler.
 * @return void result No return value.
 * @effect Reveals the committed tab order or reconciles a clamped, unchanged or rejected divider move.
 */
void yaca_ui_finish_drop(int id)
{
  if (id < UI_FIRST_ID || id >= UI_MAX_HANDLES) return;
  ui_handle *h = g_handles + id;
  if (!h->window || h->drag_from) return;
  if (drag_layer && drag_count && drag_tabs[drag_source].id == id) {
    finish_strip();
  } else if (!strcmp(h->symbol, "split") || !strcmp(h->symbol, "divider")) {
    RECT actual;
    if (!GetWindowRect(h->window, &actual)) return;
    MapWindowPoints(NULL, GetParent(h->window), (POINT *)&actual, 2);
    if (actual.left != h->requested.left || actual.top != h->requested.top)
      SetWindowPos(h->window, NULL, h->requested.left, h->requested.top, 0, 0,
                   SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOSIZE);
  }
}

/* Collect the visible, variable-width controls once, in visual order.
 * @param source HWND Captured document title.
 * @return int result True if a nonactivating drag layer was created.
 * @effect Allocates at most one transient child for the strip.
 * @ownership The source capture owns the layer until finish_strip.
 */
static int begin_strip(HWND source)
{
  HWND parent = GetParent(source);
  int height = 0;
  drag_source = -1;
  for (int i = UI_FIRST_ID; i < UI_MAX_HANDLES && drag_count < UI_MAX_HANDLES / 2; ++i) {
    const ui_handle *h = &g_handles[i];
    /* A disconnected desktop or a redraw lock can hide the entire frame.
     * Only a tab's own style says whether it occupies a slot in this strip. */
    if (h->tab != 1 || !h->peer || GetParent(h->window) != parent ||
        !(GetWindowLongW(h->window, GWL_STYLE) & WS_VISIBLE)) continue;
    RECT r, c;
    if (!GetWindowRect(h->window, &r) || !GetWindowRect(g_handles[h->peer].window, &c)) continue;
    MapWindowPoints(NULL, parent, (POINT *)&r, 2);
    MapWindowPoints(NULL, parent, (POINT *)&c, 2);
    int at = drag_count++;
    while (at && drag_tabs[at-1].x > r.left) {
      drag_tabs[at] = drag_tabs[at-1];
      --at;
    }
    drag_tabs[at] = (drag_slot){i, r.left, r.right - r.left, c.right - r.left, 0};
    height = r.bottom - r.top;
  }
  for (int i = 0; i < drag_count; ++i)
    if (g_handles[drag_tabs[i].id].window == source) drag_source = i;
  if (drag_count < 2 || drag_source < 0) { drag_count = 0; return 0; }
  drag_left = drag_tabs[0].x;
  drag_slot last = drag_tabs[drag_count - 1];
  int width = last.x + last.width - drag_left;
  drag_layer = CreateWindowExW(WS_EX_NOPARENTNOTIFY, L"STATIC", L"", WS_CHILD | WS_CLIPSIBLINGS,
      drag_left, 0, width, height, parent, NULL, GetModuleHandleW(NULL), NULL);
  if (!drag_layer) { drag_count = 0; return 0; }
  SetWindowLongPtrW(drag_layer, GWLP_WNDPROC, (LONG_PTR)drag_layer_proc);
  SetWindowPos(drag_layer, HWND_TOP, 0, 0, 0, 0, SWP_SHOWWINDOW | SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE);
  return 1;
}

/* Track the pointer over immutable hit boxes while adjacent tab faces slide to their destination.
 * @param source HWND Captured title.
 * @param pt POINT Mouse location in the source control.
 * @return int result Signed destination title id, negative before or positive after. Zero cancels.
 * @effect Repaints the strip and retargets only neighbors crossing the insertion point.
 */
static int tab_destination(HWND source, POINT pt)
{
  if (!drag_layer && !begin_strip(source)) return 0;
  MapWindowPoints(source, GetParent(source), &pt, 1);
  drag_slot last = drag_tabs[drag_count - 1];
  int edge = last.x + last.width;
  int width = drag_tabs[drag_source].width;
  drag_x = max(drag_left, min(pt.x - g_tab_down.x, edge - width));
  int cut = 0, result = 0;
  if (pt.y >= -scale(12) && pt.y <= scale(50) && pt.x >= drag_left - scale(22) && pt.x <= edge + scale(22)) {
    while (cut < drag_count && pt.x >= drag_tabs[cut].x + drag_tabs[cut].width / 2) ++cut;
    if (cut < drag_source) result = -drag_tabs[cut].id;
    if (cut > drag_source + 1) result = drag_tabs[cut - 1].id;
  } else cut = drag_source;
  for (int i = 0; i < drag_count; ++i) {
    drag_slot *slot = &drag_tabs[i];
    int delta = i < drag_source && i >= cut ? width : i > drag_source && i < cut ? -width : 0;
    if (slot->offset == delta) continue;
    yaca_fx_start(g_handles[slot->id].window, YACA_TAB_SHIFT, slot->offset, delta, 130, 0, drag_layer, NULL);
    slot->offset = delta;
  }
  InvalidateRect(drag_layer, NULL, FALSE);
  return result;
}

/* Paint separate hover and pressed halves with crisp scalable arrows in either palette.
 * @param window HWND Native up-down buddy.
 * @param message UINT Control message.
 * @param wparam WPARAM State or print device context.
 * @param lparam LPARAM Client point for mouse input.
 * @return LRESULT result The system response except for handled paint requests.
 * @effect Keeps native auto-repeat and buddy keyboard behavior, drawing only the narrow arrow column.
 * @ownership Retires the subclass property on destruction.
 */
static LRESULT CALLBACK stepper_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  WNDPROC old = (WNDPROC)GetPropW(window, L"YacaStepProc");
  if (!old) return DefWindowProcW(window, message, wparam, lparam);
  if (message == WM_NCDESTROY) RemovePropW(window, L"YacaStepProc");
  if (message == WM_MOUSEWHEEL) return SendMessageW(GetParent(window), message, wparam, lparam);
  int id = handle_id(window);
  if (id && !g_contrast) {
    ui_handle *handle = g_handles + id;
    if (message == WM_ERASEBKGND) return TRUE;
    if (message == WM_MOUSEMOVE || message == WM_LBUTTONDOWN || message == WM_LBUTTONUP ||
        message == WM_MOUSELEAVE || message == WM_CAPTURECHANGED || message == WM_ENABLE) {
      RECT box;
      GetClientRect(window, &box);
      POINT pt = {(short)LOWORD(lparam), (short)HIWORD(lparam)};
      int hot = 0;
      if ((message == WM_MOUSEMOVE || message == WM_LBUTTONDOWN || message == WM_LBUTTONUP) && PtInRect(&box, pt)) {
        hot = pt.y < box.bottom / 2 ? 1 : 2;
        if (!handle->hot) {
          TRACKMOUSEEVENT leave = {sizeof(leave), TME_LEAVE, window, 0};
          TrackMouseEvent(&leave);
        }
      }
      if (hot != handle->hot || message != WM_MOUSEMOVE) {
        handle->hot = hot;
        InvalidateRect(window, NULL, FALSE);
      }
    }
    if (message == WM_PAINT || message == WM_PRINTCLIENT) {
      PAINTSTRUCT ps;
      HDC dest = message == WM_PAINT ? BeginPaint(window, &ps) : (HDC)wparam;
      RECT box;
      GetClientRect(window, &box);
      HDC dc = yaca_surface_begin(dest, box);
      int enabled = IsWindowEnabled(window), mid = box.bottom / 2;
      for (int i = 0; i < 2; ++i) {
        RECT part = {0, i ? mid : 0, box.right, i ? box.bottom : mid};
        int hot = enabled && handle->hot == i + 1;
        int pressed = hot && GetCapture() == window;
        fill_area(dc, &part, pressed ? GRAY20 : hot ? HOVER : GRAY10);
        int x = (box.right - scale(16)) / 2;
        int y = (part.top + part.bottom - scale(16)) / 2 + (pressed ? 1 : 0);
        draw_symbol(dc, i ? "down" : "up", x, y, !enabled ? GRAY50 : hot ? BLUE : GRAY70);
      }
      RECT divider = {0, mid, box.right, mid + max(1, scale(1))};
      fill_area(dc, &divider, GRAY30);
      outline(dc, box, GRAY30, max(1, scale(1)));
      yaca_surface_end(dest, dc, box);
      if (message == WM_PAINT) EndPaint(window, &ps);
      return 0;
    }
  }
  return CallWindowProcW(old, window, message, wparam, lparam);
}

/* Handle the pointer for a horizontal setting using the same endpoints as its painter.
 * @param h ui_handle* Native trackbar or light-interval button.
 * @param message UINT Mouse, capture or cancellation notification.
 * @param point LPARAM Mouse coordinates for pointer messages.
 * @param day int Nonzero for the two-ended light interval.
 * @return int result Nonzero when the native control should skip its default pointer handler.
 * @effect Captures a grab, coalesces previews and commits the release position or restores the initial value.
 */
static int slide_pointer(ui_handle *h, UINT message, LPARAM point, int day)
{
  HWND window = h->window;
  int id = handle_id(window);
  const char *commit = day ? "interval" : "select";
  int down = message == WM_LBUTTONDOWN || message == WM_LBUTTONDBLCLK;
  if (h->drag_from && (message == WM_CAPTURECHANGED || message == WM_CANCELMODE ||
      message == WM_ENABLE || message == WM_SHOWWINDOW || message == WM_KILLFOCUS)) {
    h->drag_from = 0;
    h->last_click = 0;
    if (GetCapture() == window) ReleaseCapture();
    if (day) h->flag = h->drag_origin;
    else SendMessageW(window, TBM_SETPOS, FALSE, h->drag_origin);
    InvalidateRect(window, NULL, FALSE);
    if (h->drag_edge) yaca_event_push("ui", id, commit, h->drag_origin, NULL, 0);
    return 0;
  }
  if (h->drag_from && message == WM_KEYDOWN) return 1;
  if (!down && !(h->drag_from && (message == WM_MOUSEMOVE || message == WM_LBUTTONUP))) return 0;
  if (!IsWindowEnabled(window)) return 0;
  int x = (short)LOWORD(point), y = (short)HIWORD(point);
  RECT box;
  GetClientRect(window, &box);
  int edge = scale(12), width = max(1, box.right - 2 * edge);
  int low = day ? 0 : (int)SendMessageW(window, TBM_GETRANGEMIN, 0, 0);
  int high = day ? 1439 : (int)SendMessageW(window, TBM_GETRANGEMAX, 0, 0);
  if (high <= low) return 0;
  if (down) {
    DWORD now = GetTickCount();
    int twice = message == WM_LBUTTONDBLCLK || (h->last_click && now - h->last_click <= GetDoubleClickTime() &&
        abs(x - h->click_x) <= GetSystemMetrics(SM_CXDOUBLECLK) && abs(y - h->click_y) <= GetSystemMetrics(SM_CYDOUBLECLK));
    SetFocus(window);
    h->last_click = 0;
    if (twice) {
      int reset = day ? 435 * 2048 + 1125 : h->reset_value;
      h->drag_from = 0;
      if (GetCapture() == window) ReleaseCapture();
      if (day) h->flag = reset;
      else SendMessageW(window, TBM_SETPOS, FALSE, reset);
      InvalidateRect(window, NULL, FALSE);
      yaca_event_push("ui", id, commit, reset, NULL, 0);
      return 1;
    }
    SetCapture(window);
    if (GetCapture() != window) return 1;
    h->drag_origin = day ? h->flag : (int)SendMessageW(window, TBM_GETPOS, 0, 0);
    int at = edge + MulDiv((day ? h->flag >> 11 : h->drag_origin) - low, width, high - low);
    if (day) {
      int other = edge + MulDiv(h->flag & 2047, width, high);
      h->drag_to = abs(x - at) <= abs(x - other) ? 1 : 2;
      if (h->drag_to == 2) at = other;
    }
    h->drag_from = day ? h->drag_to : 1;
    h->drag_grip = abs(x - at) <= scale(9) ? x - at : 0;
    h->drag_top = at;
    h->click_x = x;
    h->click_y = y;
    h->drag_edge = 0;
    InvalidateRect(window, NULL, FALSE);
  }
  int at = max(edge, min(edge + width, x - h->drag_grip));
  if (abs(x - h->click_x) >= GetSystemMetrics(SM_CXDRAG) ||
      abs(y - h->click_y) >= GetSystemMetrics(SM_CYDRAG)) h->drag_edge = 2;
  if (at != h->drag_top) {
    int value = low + MulDiv(at - edge, high - low, width);
    h->drag_top = at;
    if (!h->drag_edge) h->drag_edge = 1;
    if (day) {
      day_adjust(h, value == high ? high : ((value + 2) / 5) * 5);
    } else if (value != (int)SendMessageW(window, TBM_GETPOS, 0, 0)) {
      SendMessageW(window, TBM_SETPOS, FALSE, value);
      yaca_event_push("ui", id, "drag", value, NULL, 0);
    }
    InvalidateRect(window, NULL, FALSE);
  }
  if (message == WM_LBUTTONUP) {
    int value = day ? h->flag : (int)SendMessageW(window, TBM_GETPOS, 0, 0);
    h->drag_from = 0;
    if (GetCapture() == window) ReleaseCapture();
    if (h->drag_edge) yaca_event_push("ui", id, commit, value, NULL, 0);
    if (h->drag_edge != 2) h->last_click = GetTickCount();
    InvalidateRect(window, NULL, FALSE);
  }
  return 1;
}

/* Paint the scale from its logical range and handle pointer input independently of native thumb metrics.
 * @param window HWND Native horizontal slider.
 * @param message UINT Window message.
 * @param wparam WPARAM Original parameter.
 * @param lparam LPARAM Original pointer location.
 * @return LRESULT result Zero for handled gestures or the standard control response.
 * @effect Keeps keyboard and accessibility state on the trackbar and paints a DPI-scaled grip.
 * @ownership Detaches the stored procedure when Windows retires this instance.
 */
static LRESULT CALLBACK scale_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  WNDPROC original = (WNDPROC)GetPropW(window, L"YacaScaleProc");
  if (!original) return DefWindowProcW(window, message, wparam, lparam);
  ui_handle *h = &g_handles[handle_id(window)];
  if (message == WM_MOUSEWHEEL) return h->drag_from ? 0 : SendMessageW(GetParent(window), message, wparam, lparam);
  if (slide_pointer(h, message, lparam, 0)) return 0;
  if (message == WM_ERASEBKGND) return TRUE;
  if (message == WM_PAINT || message == WM_PRINTCLIENT) {
    PAINTSTRUCT ps;
    HDC dest = message == WM_PAINT ? BeginPaint(window, &ps) : (HDC)wparam;
    RECT box;
    GetClientRect(window, &box);
    HDC dc = yaca_surface_begin(dest, box);
    fill_area(dc, &box, palette(CANVAS, COLOR_WINDOW));
    int mid = (box.bottom - scale(5)) / 2;
    int edge = scale(12), width = max(1, box.right - 2 * edge);
    int low = (int)SendMessageW(window, TBM_GETRANGEMIN, 0, 0);
    int high = (int)SendMessageW(window, TBM_GETRANGEMAX, 0, 0);
    int value = (int)SendMessageW(window, TBM_GETPOS, 0, 0);
    int x = h->drag_from ? h->drag_top : edge + MulDiv(value - low, width, max(1, high - low));
    int enabled = IsWindowEnabled(window);
    COLORREF ink = palette(enabled ? BLUE : GRAY50, enabled ? COLOR_HIGHLIGHT : COLOR_GRAYTEXT);
    RECT rail = {edge, mid - scale(2), edge + width, mid + scale(2)};
    fill_area(dc, &rail, palette(GRAY30, COLOR_GRAYTEXT));
    rail.right = x;
    fill_area(dc, &rail, ink);
    int steps = (int)SendMessageW(window, TBM_GETNUMTICS, 0, 0) - 1;
    steps = max(1, steps);
    for (int i = 0; i <= steps; ++i) {
      int tick = edge + MulDiv(width, i, steps);
      int level = low + MulDiv(high - low, i, steps);
      RECT bar = {tick, box.bottom - scale(5), tick + max(1, scale(1)), box.bottom - scale(2)};
      fill_area(dc, &bar, level == h->reset_value ? ink : palette(GRAY50, COLOR_GRAYTEXT));
    }
    paint_grip(dc, x, mid, ink, enabled, h->drag_from, GetFocus() == window, 0);
    yaca_surface_end(dest, dc, box);
    if (message == WM_PAINT) EndPaint(window, &ps);
    return 0;
  }
  if (message == WM_NCDESTROY) RemovePropW(window, L"YacaScaleProc");
  LRESULT result = CallWindowProcW(original, window, message, wparam, lparam);
  if (message == TBM_SETPOS || message == WM_SETFOCUS || message == WM_KILLFOCUS || message == WM_KEYDOWN)
    InvalidateRect(window, NULL, FALSE);
  return result;
}

/* Track paired tab buttons, splitters, immediate sound previews and hover.
 * @param window HWND Subclassed push button.
 * @param message UINT Window message identifier.
 * @param wparam WPARAM Original message parameter.
 * @param lparam LPARAM Original message parameter.
 * @return LRESULT result Original button procedure result.
 * @effect Tracks capture, dispatches previews on press and leaves keyboard commands to the button.
 */
static LRESULT CALLBACK button_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  int id = handle_id(window);
  if (id && g_handles[id].standard && g_contrast)
    return CallWindowProcW(g_button_proc, window, message, wparam, lparam);
  if (id && message == WM_ERASEBKGND) return TRUE;
  /* A preview has no side effects to confirm on release. Own the complete pointer
     gesture so that the native button cannot send a second click on release. */
  if (id && !strcmp(g_handles[id].symbol, "play")) {
    if ((message == WM_LBUTTONDOWN || message == WM_LBUTTONDBLCLK) && IsWindowEnabled(window)) {
      LARGE_INTEGER pressed;
      QueryPerformanceCounter(&pressed);
      SetFocus(window);
      SetCapture(window);
      SendMessageW(window, BM_SETSTATE, TRUE, 0);
      yaca_event_push("ui", id, "click", pressed.QuadPart, NULL, 0);
      return 0;
    }
    if (message == WM_LBUTTONUP || message == WM_CANCELMODE || message == WM_CAPTURECHANGED) {
      SendMessageW(window, BM_SETSTATE, FALSE, 0);
      if (message != WM_CAPTURECHANGED && GetCapture() == window) ReleaseCapture();
      return 0;
    }
  }
  if (id && !strcmp(g_handles[id].symbol, "dayrange")) {
    ui_handle *bar = &g_handles[id];
    if (slide_pointer(bar, message, lparam, 1)) return 0;
    if (!IsWindowEnabled(window)) return CallWindowProcW(g_button_proc, window, message, wparam, lparam);
    if (message == WM_GETDLGCODE) return DLGC_WANTARROWS | DLGC_BUTTON;
    if (message == WM_KEYDOWN) {
      int value = bar->drag_to == 2 ? bar->flag & 2047 : bar->flag >> 11;
      int step = GetKeyState(VK_SHIFT) < 0 ? 15 : 1;
      if (wparam == VK_SPACE || wparam == VK_UP || wparam == VK_DOWN) {
        bar->drag_to = bar->drag_to == 2 ? 1 : 2;
        InvalidateRect(window, NULL, FALSE);
        return 0;
      }
      if (wparam == VK_LEFT || wparam == VK_RIGHT) {
        day_adjust(bar, value + (wparam == VK_LEFT ? -step : step));
        return 0;
      }
    }
  }
  if (id && g_handles[id].tab == 1) {
    ui_handle *tab = &g_handles[id];
    POINT pt = { (short)LOWORD(lparam), (short)HIWORD(lparam) };
    if (message == WM_DESTROY && drag_layer && drag_count && drag_tabs[drag_source].id == id)
      finish_strip();
    if (message == WM_LBUTTONDOWN && (wparam & MK_LBUTTON)) {
      if (drag_layer) finish_strip();
      SetCapture(window);
      if (GetCapture() == window) {
        g_tab_down = pt;
        tab->drag_from = 1;
        return 0;
      }
    }
    if (tab->drag_from && (message == WM_CANCELMODE || message == WM_CAPTURECHANGED || message == WM_DESTROY)) {
      tab->drag_from = 0;
      finish_strip();
      if (GetCapture() == window) ReleaseCapture();
    }
    if (tab->drag_from && (message == WM_MOUSEMOVE || message == WM_LBUTTONUP)) {
      if (abs(pt.x - g_tab_down.x) >= max(1, GetSystemMetrics(SM_CXDRAG)) ||
          abs(pt.y - g_tab_down.y) >= max(1, GetSystemMetrics(SM_CYDRAG))) tab->drag_from = 2;
      int moving = tab->drag_from == 2;
      int target = moving ? tab_destination(window, pt) : 0;
      if (message == WM_MOUSEMOVE && moving) {
        SetCursor(LoadCursorW(NULL, target ? IDC_SIZEWE : IDC_ARROW));
        return 0;
      }
      if (message == WM_LBUTTONUP) {
        RECT face;
        GetClientRect(window, &face);
        tab->drag_from = 0;
        if (!target) finish_strip();
        ReleaseCapture();
        if (target) yaca_event_push("ui", id, "tabdrop", target, NULL, 0);
        else if (!moving && PtInRect(&face, pt)) yaca_event_push("ui", id, "click", 0, NULL, 0);
        return 0;
      }
    }
  }
  if (id && (g_handles[id].picture || !strcmp(g_handles[id].symbol, "url"))) {
    if (message == WM_ERASEBKGND) return TRUE;
    if (message == WM_SETCURSOR) { SetCursor(LoadCursorW(NULL, IDC_HAND)); return TRUE; }
  }
  int vertical = id && !strcmp(g_handles[id].symbol, "divider");
  if (id && (vertical || !strcmp(g_handles[id].symbol, "split"))) {
    if (message == WM_SETCURSOR) { SetCursor(LoadCursorW(NULL, vertical ? IDC_SIZENS : IDC_SIZEWE)); return TRUE; }
    ui_handle *split = &g_handles[id];
    if (message == WM_LBUTTONDOWN) {
      SetCapture(window);
      if (GetCapture() != window) return 0;
      split->drag_from = 1;
      split->drag_grip = (short)(vertical ? HIWORD(lparam) : LOWORD(lparam));
      split->drag_top = vertical ? split->requested.top : split->requested.left;
      SetWindowPos(window, HWND_TOP, 0, 0, 0, 0, SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE);
      InvalidateRect(window, NULL, FALSE);
      return 0;
    }
    if (split->drag_from && (message == WM_CAPTURECHANGED || message == WM_CANCELMODE)) {
      split->drag_from = 0;
      SetWindowPos(window, NULL, split->requested.left, split->requested.top, 0, 0,
                   SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOSIZE);
      InvalidateRect(window, NULL, FALSE);
      if (GetCapture() == window) ReleaseCapture();
      return 0;
    }
    if (split->drag_from && (message == WM_MOUSEMOVE || message == WM_LBUTTONUP)) {
      POINT pt = { (short)LOWORD(lparam), (short)HIWORD(lparam) };
      MapWindowPoints(window, GetParent(window), &pt, 1);
      RECT bounds;
      GetClientRect(GetParent(window), &bounds);
      int pos = (vertical ? pt.y : pt.x) - split->drag_grip;
      pos = vertical ? max(scale(46), min(bounds.bottom - scale(36), pos)) :
            max(scale(190), min(min(scale(580), bounds.right - scale(520)), pos));
      /* Only the six-pixel grip moves until drop. Avoid rewrapping the document and tree at pointer frequency. */
      if (split->drag_top != pos) {
        split->drag_top = pos;
        SetWindowPos(window, NULL, vertical ? split->requested.left : pos, vertical ? pos : split->requested.top,
                     0, 0, SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOSIZE);
      }
      if (message == WM_LBUTTONUP) {
        /* ReleaseCapture sends WM_CAPTURECHANGED synchronously. Only cancellation restores the origin. */
        split->drag_from = 0;
        ReleaseCapture();
        InvalidateRect(window, NULL, FALSE);
        yaca_event_push("ui", id, "drop", MulDiv(pos, 96, g_dpi), NULL, 0);
      }
      return 0;
    }
  }
  if (id && g_handles[id].tab && g_handles[id].tab < 3 && message == WM_MBUTTONUP) {
    yaca_event_push("ui", id, "middle", 0, NULL, 0);
    return 0;
  }
  if (id && g_handles[id].peer && g_handles[id].tab && (message == WM_MOUSEMOVE ||
      message == WM_MOUSELEAVE || message == WM_ENABLE || message == WM_SHOWWINDOW)) {
    ui_handle *h = &g_handles[id], *pair = &g_handles[h->peer];
    int before = h->hot || pair->hot;
    if (message == WM_MOUSEMOVE && !h->hot) {
      TRACKMOUSEEVENT track = {sizeof(track), TME_LEAVE, window, 0};
      h->hot = TrackMouseEvent(&track);
    } else if (message != WM_MOUSEMOVE) h->hot = 0;
    int after = h->hot || pair->hot;
    if (before != after) {
      HWND title = h->tab == 1 ? window : pair->window;
      HWND close = h->tab == 2 ? window : pair->window;
      yaca_fx_start(title, YACA_HOVER, before * 256, after * 256, 110, 0, close, NULL);
      InvalidateRect(title, NULL, FALSE);
      InvalidateRect(close, NULL, FALSE);
    }
  } else if (id && message == WM_MOUSEMOVE && !g_handles[id].hot) {
    TRACKMOUSEEVENT track = {sizeof(track), TME_LEAVE, window, 0};
    g_handles[id].hot = TrackMouseEvent(&track);
    if (g_handles[id].hot) yaca_fx_start(window, YACA_HOVER, 0, 256, 115, 0, NULL, NULL);
    if (g_handles[id].peer) InvalidateRect(g_handles[g_handles[id].peer].window, NULL, FALSE);
    InvalidateRect(window, NULL, FALSE);
  } else if (id && (message == WM_MOUSELEAVE || message == WM_ENABLE)) {
    if (g_handles[id].hot) yaca_fx_start(window, YACA_HOVER, 256, 0, 135, 0, NULL, NULL);
    g_handles[id].hot = 0;
    if (g_handles[id].peer) InvalidateRect(g_handles[g_handles[id].peer].window, NULL, FALSE);
    InvalidateRect(window, NULL, FALSE);
  }
  return CallWindowProcW(g_button_proc, window, message, wparam, lparam);
}

/* Draw a native check box or the closed portion of a selection field.
 * @param window HWND Control being repainted.
 * @param dc HDC Target supplied by WM_PAINT or WM_PRINTCLIENT.
 * @return void result No return value.
 * @effect Renders from the native enabled, selected and focus states, restoring the DC.
 */
static void paint_choice(HWND window, HDC dc)
{
  ui_handle *handle = &g_handles[handle_id(window)];
  handle->clipped = 0;
  g_painting = handle->kind == UI_CHECK ? handle : NULL;
  RECT rect, box;
  WCHAR text[256];
  int saved = SaveDC(dc);
  int focus = GetFocus() == window;
  int enabled = IsWindowEnabled(window);
  COLORREF ink = enabled ? INK : GRAY60;
  if (!saved) return;
  GetClientRect(window, &rect);
  SelectObject(dc, g_font_ui);
  SetBkMode(dc, TRANSPARENT);
  SetTextColor(dc, ink);
  GetWindowTextW(window, text, 256);
  if (handle->kind == UI_CHECK) {
    int checked = SendMessageW(window, BM_GETCHECK, 0, 0) == BST_CHECKED;
    int top = (rect.bottom - scale(16)) / 2;
    fill_area(dc, &rect, g_handles[handle_id(GetParent(window))].kind == UI_PAGE ? GRAY10 : CANVAS);
    SetRect(&box, scale(4), top, scale(20), top + scale(16));
    if (handle->radio) {
      draw_symbol(dc, checked ? "radio_on" : "radio", box.left, box.top,
                  enabled ? (checked ? BLUE : GRAY70) : GRAY50);
    } else if (checked) {
      HPEN pen = CreatePen(PS_SOLID, scale(2), PAPER);
      fill_area(dc, &box, enabled ? ACCENT : GRAY50);
      if (pen) {
        HGDIOBJ old = SelectObject(dc, pen);
        MoveToEx(dc, scale(7), top + scale(8), NULL);
        LineTo(dc, scale(11), top + scale(12));
        LineTo(dc, scale(17), top + scale(4));
        SelectObject(dc, old);
        DeleteObject(pen);
      }
    } else outline(dc, box, enabled ? BLUE : GRAY50, scale(1));
    rect.left += scale(28);
    if (focus && !(SendMessageW(window, WM_QUERYUISTATE, 0, 0) & UISF_HIDEFOCUS)) {
      SIZE extent;
      if (GetTextExtentPoint32W(dc, text, lstrlenW(text), &extent)) {
        RECT focus_box = rect;
        focus_box.left -= scale(2);
        focus_box.right = min(rect.right, rect.left + extent.cx + scale(3));
        focus_box.top = (rect.bottom - extent.cy) / 2 - scale(1);
        focus_box.bottom = focus_box.top + extent.cy + scale(2);
        DrawFocusRect(dc, &focus_box);
      }
    }
  } else {
    paint_field(dc, rect, yaca_fx_value(window, YACA_FOCUS, focus ? 256 : 0), CANVAS);
    draw_symbol(dc, "down", rect.right - scale(23), (rect.bottom - scale(16)) / 2, enabled ? BLUE : GRAY50);
    rect.left += scale(COMBO_TEXT_LEFT);
    rect.right -= scale(COMBO_TEXT_RIGHT);
    LRESULT slot = SendMessageW(window, CB_GETCURSEL, 0, 0);
    if (slot >= 0) provider_icon(dc, (int)SendMessageW(window, CB_GETITEMDATA, slot, 0) & 0xffff, &rect);
  }
  draw_caption(dc, text, -1, &rect, DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS | DT_NOPREFIX);
  g_painting = NULL;
  RestoreDC(dc, saved);
}

/* Preserve native selection, tab order and accessibility while painting the closed control.
 * @param window HWND Subclassed check box or drop-down.
 * @param message UINT Window notification.
 * @param wparam WPARAM Original first parameter.
 * @param lparam LPARAM Original second parameter.
 * @return LRESULT result Zero after custom drawing, otherwise the original control's result.
 * @effect Restores the custom face after native button changes, even with animations off.
 */
static LRESULT CALLBACK choice_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  int id = handle_id(window);
  WNDPROC original = (WNDPROC)GetPropW(window, L"YacaChoiceProc");
  LRESULT result;
  if (!original) return DefWindowProcW(window, message, wparam, lparam);
  if (id && message == WM_MOUSEWHEEL && g_handles[id].kind == UI_COMBO &&
      !SendMessageW(window, CB_GETDROPPEDSTATE, 0, 0))
    return SendMessageW(GetParent(window), message, wparam, lparam);
  if (id && (message == WM_SETFOCUS || message == WM_KILLFOCUS)) {
    int level = message == WM_SETFOCUS ? 256 : 0;
    yaca_fx_start(window, YACA_FOCUS, 256 - level, level, 125, 0, NULL, NULL);
  }
  if (id && !g_contrast && message == WM_ERASEBKGND) return TRUE;
  if (id && !g_contrast && (message == WM_PAINT || message == WM_PRINTCLIENT)) {
    PAINTSTRUCT ps;
    HDC dc = message == WM_PAINT ? BeginPaint(window, &ps) : (HDC)wparam;
    if (dc) {
      RECT area;
      GetClientRect(window, &area);
      HDC paint = yaca_surface_begin(dc, area);
      paint_choice(window, paint);
      yaca_surface_end(dc, paint, area);
    }
    if (message == WM_PAINT) EndPaint(window, &ps);
    return 0;
  }
  if (message == WM_NCDESTROY) RemovePropW(window, L"YacaChoiceProc");
  result = CallWindowProcW(original, window, message, wparam, lparam);
  /* BUTTON can paint its themed glyph directly during WM_SETTEXT, outside WM_PAINT.
     Restore the whole check/radio face now, without waiting for hover or a timer. */
  if (id && !g_contrast && g_handles[id].kind == UI_CHECK && message == WM_SETTEXT) {
    RedrawWindow(window, NULL, NULL, RDW_INVALIDATE | RDW_NOERASE | RDW_UPDATENOW);
  } else if (id && !g_contrast && (message == WM_SETFOCUS || message == WM_KILLFOCUS || message == BM_SETCHECK ||
      message == BM_SETSTATE || message == WM_SETFONT || message == WM_UPDATEUISTATE ||
      message == CB_SETCURSEL || message == WM_ENABLE || message == WM_LBUTTONUP || message == WM_KEYUP))
    InvalidateRect(window, NULL, FALSE);
  return result;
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
  EnumFontFamiliesExW(screen, &query, (FONTENUMPROCW)font_exists_proc, (LPARAM)&found, 0);
  ReleaseDC(NULL, screen);
  return found;
}

/* Keep remote window-manager optimizations separate from yaca's motion preference.
 * @param enabled int Whether the user has enabled application animations.
 * @param contrast int System or application high contrast.
 * @param remote int Nonzero for a remote desktop session.
 * @param local int Whether Windows enables window transitions for this local desktop.
 * @return int result Whether effects, eye tracking and the tree timer may run.
 */
int yaca_motion_allowed(int enabled, int contrast, int remote, int local)
{
  return enabled && !contrast && (remote || local);
}

/* Refresh just the visible marks in the window under the pointer. Coalesce fast
 * movement, including the last sample, without continuously polling the mouse.
 * @param root HWND Application window or modeless dialog that received the movement.
 * @param immediate int Nonzero for the pending timer or when discarding the last pointer.
 * @return void result No return value.
 * @effect Arms at most one pending redraw per owner and invalidates only visible logos.
 */
static void repaint_gaze(HWND root, int immediate)
{
  DWORD now = GetTickCount(), interval = g_remote ? 42 : 16;
  if (!immediate && now - gaze_tick < interval &&
      SetTimer(root, YACA_TIMER_GAZE, interval - (now - gaze_tick), NULL)) return;
  KillTimer(root, YACA_TIMER_GAZE);
  gaze_tick = now;
  for (int i = UI_FIRST_ID; i < UI_MAX_HANDLES; ++i) {
    const ui_handle *h = &g_handles[i];
    if (h->kind == UI_LOGO && h->window && !h->flag && IsWindowVisible(h->window) &&
        GetAncestor(h->window, GA_ROOT) == root) InvalidateRect(h->window, NULL, FALSE);
  }
}

/* Creates the shared control and conversation fonts from the system message or icon title font.
 * @param none No arguments.
 * @return void result Initializes body, secondary, heading and fixed-width fonts and contrast mode.
 * @ownership The current font generation is shared until a scale or font preference change.
 */
static void create_fonts(void)
{
  NONCLIENTMETRICSW metrics;
  LOGFONTW mono, face;
  HIGHCONTRASTW contrast;
  static const WCHAR *mono_faces[] = {L"Cascadia Mono", L"Consolas", L"IBM Plex Mono", L"Lucida Console", L"Courier New"};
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
  memset(&contrast, 0, sizeof(contrast));
  contrast.cbSize = sizeof(contrast);
  g_contrast = SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0)
               && (contrast.dwFlags & HCF_HIGHCONTRASTON);
  if (prefer_sans) {
    if (PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_CHINESE && font_exists(L"Microsoft YaHei UI"))
      wcscpy(g_logfont_ui.lfFaceName, L"Microsoft YaHei UI");
    else if (font_exists(L"Segoe UI")) wcscpy(g_logfont_ui.lfFaceName, L"Segoe UI");
    else if (font_exists(L"Microsoft YaHei")) wcscpy(g_logfont_ui.lfFaceName, L"Microsoft YaHei");
    else if (font_exists(L"Tahoma")) wcscpy(g_logfont_ui.lfFaceName, L"Tahoma");
  }
  g_logfont_ui.lfHeight = MulDiv(g_logfont_ui.lfHeight, g_dpi, g_system_dpi);
  g_logfont_ui.lfHeight = -max(scale(13), min(scale(14), abs(g_logfont_ui.lfHeight)));
  BOOL smoothing = FALSE;
  UINT smoothing_type = 0;
  if (SystemParametersInfoW(SPI_GETFONTSMOOTHING, 0, &smoothing, 0) && smoothing &&
      SystemParametersInfoW(SPI_GETFONTSMOOTHINGTYPE, 0, &smoothing_type, 0) &&
      smoothing_type == FE_FONTSMOOTHINGCLEARTYPE) g_logfont_ui.lfQuality = CLEARTYPE_QUALITY;
  g_font_ui = CreateFontIndirectW(&g_logfont_ui);
  face = g_logfont_ui;
  face.lfHeight = -scale(12);
  g_font_small = CreateFontIndirectW(&face);
  face.lfHeight = g_logfont_ui.lfHeight;
  face.lfWeight = wcsstr(face.lfFaceName, L"YaHei") ? FW_BOLD : FW_SEMIBOLD;
  g_font_strong = CreateFontIndirectW(&face);
  face.lfWeight = FW_NORMAL;
  face.lfHeight = -scale(17);
  g_font_heading = CreateFontIndirectW(&face);
  face.lfHeight = -scale(24);
  face.lfWeight = FW_NORMAL;
  g_font_title = CreateFontIndirectW(&face);
  wcscpy(g_mono_face, L"Courier New");
  for (index = 0; index < sizeof(mono_faces) / sizeof(mono_faces[0]); index++) {
    if (font_exists(mono_faces[index])) {
      wcscpy(g_mono_face, mono_faces[index]);
      break;
    }
  }
  mono = g_logfont_ui;
  if (!prefer_mono) wcscpy(g_mono_face, g_logfont_ui.lfFaceName);
  else mono.lfPitchAndFamily = FIXED_PITCH | FF_MODERN;
  wcscpy(mono.lfFaceName, g_mono_face);
  g_font_mono = CreateFontIndirectW(&mono);
}

/* Color only the leading ASCII command while Windows owns the actual edit, selection and IME.
 * @param handle const_ui_handle* Composer carrying the matched token length in density.
 * @param dc HDC Client surface, or NULL to acquire a DC for a normal repaint.
 * @return void result No return value.
 * @effect Repaints just the unselected command, using the existing font and caret coordinates.
 * @ownership Releases any temporary DC and restores the previous graphics state.
 */
static void highlight_command(const ui_handle *handle, HDC dc)
{
  HWND window = handle->window;
  int length = handle->density;
  if (!length || length > 24 || handle->composing || g_contrast) return;
  DWORD start, end;
  SendMessageW(window, EM_GETSEL, (WPARAM)&start, (LPARAM)&end);
  if (start != end && start < (DWORD)length) return;
  WCHAR token[26];
  if (GetWindowTextW(window, token, length + 1) != length) return;
  /* UI_INPUT is always a standard Win32 EDIT control, so query EM_POSFROMCHAR directly. */
  LRESULT origin = SendMessageW(window, EM_POSFROMCHAR, 0, 0);
  int x = (short)LOWORD(origin), y = (short)HIWORD(origin);
  if (x < 0 || y < 0) return;
  int borrowed = dc != NULL;
  if (!dc) dc = GetDC(window);
  if (!dc) return;
  int old = SaveDC(dc);
  SelectObject(dc, g_font_ui);
  SetTextColor(dc, BLUE);
  SetBkColor(dc, g_dark ? RGB(46,57,93) : RGB(228,234,255));
  SetBkMode(dc, OPAQUE);
  TextOutW(dc, x, y, token, length);
  RestoreDC(dc, old);
  if (!borrowed) ReleaseDC(window, dc);
}

/* Quote a bounded shell file selection in one undoable edit. No file content is read.
 * @param window HWND Primary composer.
 * @param files HDROP Shell list from a drop or clipboard, NULL for a single file.
 * @param path const_WCHAR* Single absolute name from the file dialog, otherwise NULL.
 * @return int result True if all paths were inserted.
 * @effect Replaces only the current selection, scrolls to the caret and returns keyboard focus.
 * @ownership Borrows the source list and frees the assembled string after synchronous insertion.
 */
static int insert_paths(HWND window, HDROP files, const WCHAR *path)
{
  UINT count = files ? DragQueryFileW(files, 0xffffffff, NULL, 0) : 1;
  if (!count || count > 64 || (!files && !path)) return 0;
  UINT lengths[64], total = 3;
  for (UINT i = 0; i < count; ++i) {
    UINT length = files ? DragQueryFileW(files, i, NULL, 0) : (UINT)lstrlenW(path);
    if (!length || length >= 32768 || total + length + 3 > 131072) return 0;
    lengths[i] = length;
    total += length + 3;
  }
  WCHAR *text = (WCHAR *)malloc(total * sizeof(WCHAR));
  if (!text) return 0;
  DWORD start;
  SendMessageW(window, EM_GETSEL, (WPARAM)&start, 0);
  WCHAR *p = text;
  if (start) *p++ = L' ';
  for (UINT i = 0; i < count; ++i) {
    *p++ = L'"';
    if (files) {
      if (DragQueryFileW(files, i, p, lengths[i] + 1) != lengths[i]) { free(text); return 0; }
    } else lstrcpynW(p, path, lengths[i] + 1);
    if (wcspbrk(p, L"\"\r\n")) { free(text); return 0; }
    p += lengths[i];
    *p++ = L'"';
    *p++ = L' ';
  }
  *p = 0;
  SetFocus(window);
  document_message(window, EM_REPLACESEL, TRUE, (LPARAM)text);
  SendMessageW(window, EM_SCROLLCARET, 0, 0);
  free(text);
  return 1;
}

/* Insert a selected path from the Unicode file dialog without fetching its contents.
 * @param L lua_State* Enabled composer handle and absolute file path.
 * @return int result One boolean indicating whether the edit succeeded.
 * @effect Performs one undoable insertion.
 * @ownership Releases the temporary UTF-16 string.
 * @error Raises for invalid controls or text.
 */
static int l_ui_insert_path(lua_State *L)
{
  ui_handle *h = check_handle(L, 1);
  luaL_argcheck(L, h->kind == UI_INPUT && h->chat, 1, "expected composer");
  WCHAR *path = yaca_check_wide(L, 2);
  int ok = insert_paths(h->window, NULL, path);
  free(path);
  lua_pushboolean(L, ok);
  return 1;
}

#define YACA_INPUT_FIT (WM_APP + 24)
#define YACA_TERMINAL_TAIL (WM_APP + 25)

/* Coalesce text, font and width changes after EDIT has updated its visual line breaks.
 * @param input ui_handle* Native draft editor.
 * @return void result No return value.
 * @effect Posts at most one outstanding measurement to this editor.
 */
static void request_input_fit(ui_handle *input)
{
  if (!input->resize_queued && !input->sizing)
    input->resize_queued = PostMessageW(input->window, YACA_INPUT_FIT, 0, 0) != 0;
}

/* Count complete display lines using the edit's actual font and formatting rectangle.
 * @param input ui_handle* Multiline draft control.
 * @return int result Number of complete lines, at least one on a very small desktop.
 * @effect Caches the font height until the next font change.
 * @ownership Restores the previous font and releases the temporary DC.
 */
static int input_page(ui_handle *input)
{
  HWND window = input->window;
  if (!input->input_line) {
    HDC dc = GetDC(window);
    if (dc) {
      HGDIOBJ old = SelectObject(dc, (HFONT)SendMessageW(window, WM_GETFONT, 0, 0));
      TEXTMETRICW metrics;
      if (GetTextMetricsW(dc, &metrics)) input->input_line = metrics.tmHeight;
      if (old) SelectObject(dc, old);
      ReleaseDC(window, dc);
    }
  }
  RECT area = {0};
  SendMessageW(window, EM_GETRECT, 0, (LPARAM)&area);
  return max(1, (area.bottom - area.top) / max(1, input->input_line));
}

/* Show the native scroll thumb for overflow and reserve up to six lines in the main chat.
 * @param id int Live draft handle with its initial size assigned.
 * @return void result No return value.
 * @effect Adjusts the bar only across a visibility change and reports changes in wrapped height.
 */
static void fit_input(int id)
{
  ui_handle *input = g_handles + id;
  HWND window = input->window;
  input->resize_queued = 0;
  if (!input->placed || input->composing) return;
  int lines = (int)SendMessageW(window, EM_GETLINECOUNT, 0, 0);
  int page = input_page(input);
  int overflow = lines > page;
  if (!!(GetWindowLongW(window, GWL_STYLE) & WS_VSCROLL) != overflow) {
    input->sizing = 1;
    ShowScrollBar(window, SB_VERT, overflow);
    input->sizing = 0;
    lines = (int)SendMessageW(window, EM_GETLINECOUNT, 0, 0);
  }
  if (!overflow) input->wheel = 0;
  if (input->chat) {
    int height = lines < 3 ? 0 : MulDiv(min(lines, 6) * input->input_line, 96, g_dpi) + 3;
    if (height != input->input_height) {
      input->input_height = height;
      yaca_event_push("ui", id, "draft_height", height, NULL, 0);
    }
  }
}

/* Accumulate high-resolution wheel packets without carrying motion across a reversal.
 * @param view ui_handle* Document or draft receiving this movement.
 * @param delta int Signed wheel units.
 * @param lines UINT Requested lines per detent after resolving page mode.
 * @return int result Signed whole lines, positive toward the bottom.
 * @effect Keeps only the fraction that has not yet produced a full line.
 */
static int wheel_lines(ui_handle *view, int delta, UINT lines)
{
  if ((view->wheel > 0 && delta < 0) || (view->wheel < 0 && delta > 0)) view->wheel = 0;
  view->wheel += delta * (int)min(lines, 1000);
  int move = -(view->wheel / WHEEL_DELTA);
  view->wheel %= WHEEL_DELTA;
  return move;
}

/* Scroll only the wrapped draft, retaining the selection, focus and transcript position.
 * @param input ui_handle* Draft that received the wheel gesture.
 * @param delta int Signed Win32 wheel units.
 * @return void result No return value.
 * @effect Scrolls synchronously, stopping at a complete last page.
 */
static void scroll_input(ui_handle *input, int delta)
{
  UINT lines = 3;
  SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
  if (!lines) return;
  HWND window = input->window;
  int page = input_page(input);
  int last = max(0, (int)SendMessageW(window, EM_GETLINECOUNT, 0, 0) - page);
  if (!last) { input->wheel = 0; return; }
  int first = (int)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
  int step = wheel_lines(input, delta, lines == WHEEL_PAGESCROLL ? (UINT)page : lines);
  int move = max(-first, min(last - first, step));
  if (move) SendMessageW(window, EM_LINESCROLL, 0, move);
}

/* Find the quoted path of an existing file or folder under a right-click in the composer.
 * @param window HWND Chat input control.
 * @param position LPARAM Screen coordinates of the pointer, or -1 for the keyboard menu key.
 * @return WCHAR* result Newly allocated absolute path, or NULL when the nearest character is outside one.
 * @ownership The caller frees the returned string.
 * @effect Reads the draft and the file system without changing the selection or the draft.
 */
static WCHAR *input_path_at(HWND window, LPARAM position)
{
  int length = GetWindowTextLengthW(window);
  /* EM_CHARFROMPOS reports the character index in the low word, which covers a draft of less than 64 KiB. */
  if (length <= 0 || length >= 65535) return NULL;
  WCHAR *text = (WCHAR *)malloc(((size_t)length + 1) * sizeof(WCHAR));
  if (!text) return NULL;
  if (GetWindowTextW(window, text, length + 1) != length) { free(text); return NULL; }
  int index;
  if (position == -1) {
    DWORD start = 0;
    SendMessageW(window, EM_GETSEL, (WPARAM)&start, 0);
    index = (int)start;
  } else {
    POINT pt = {(short)LOWORD(position), (short)HIWORD(position)};
    ScreenToClient(window, &pt);
    LRESULT hit = SendMessageW(window, EM_CHARFROMPOS, 0, MAKELPARAM(pt.x, pt.y));
    if (hit < 0) { free(text); return NULL; }
    index = (int)LOWORD(hit);
  }
  WCHAR *found = NULL;
  for (int open = 0; open < length && !found; ++open) {
    if (text[open] != L'"') continue;
    int close = open + 1;
    while (close < length && text[close] != L'"' && text[close] != L'\r' && text[close] != L'\n') ++close;
    int quoted = close < length && text[close] == L'"';
    int size = close - open - 1;
    int letter = (text[open + 1] >= L'A' && text[open + 1] <= L'Z') || (text[open + 1] >= L'a' && text[open + 1] <= L'z');
    int absolute = (size >= 3 && letter && text[open + 2] == L':' && text[open + 3] == L'\\') ||
                   (size >= 2 && text[open + 1] == L'\\' && text[open + 2] == L'\\');
    if (quoted && absolute && index >= open && index <= close) {
      found = (WCHAR *)malloc(((size_t)size + 1) * sizeof(WCHAR));
      if (found) {
        memcpy(found, text + open + 1, (size_t)size * sizeof(WCHAR));
        found[size] = 0;
        if (GetFileAttributesW(found) == INVALID_FILE_ATTRIBUTES) { free(found); found = NULL; }
      }
    }
    if (quoted) open = close;
  }
  free(text);
  return found;
}

/* Translate primary, Ctrl and Alt submission keys in the native multiline editor.
 * @param window HWND Input edit control.
 * @param message UINT Window message identifier.
 * @param wparam WPARAM Message-specific value; the virtual key or character.
 * @param lparam LPARAM Message-specific value.
 * @return LRESULT result Zero for swallowed keys, otherwise the original edit procedure result.
 * @effect Tracks composition, queues reflow and submission, and routes wheel motion to the draft.
 */
static LRESULT CALLBACK input_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  int shift = GetKeyState(VK_SHIFT) < 0;
  int control = GetKeyState(VK_CONTROL) < 0;
  int id = handle_id(window);
  if (id && message == YACA_INPUT_FIT) { fit_input(id); return 0; }
  if (id && (message == WM_SETFONT || message == WM_SIZE || message == WM_SETTEXT ||
             message == WM_IME_ENDCOMPOSITION)) {
    if (message == WM_SETFONT) g_handles[id].input_line = 0;
    if (message == WM_SETTEXT) g_handles[id].wheel = 0;
    request_input_fit(g_handles + id);
  }
  if (id && message == WM_MOUSEWHEEL && !(LOWORD(wparam) & (MK_SHIFT | MK_CONTROL))) {
    scroll_input(g_handles + id, (short)HIWORD(wparam));
    return 0;
  }
  if (id && message == WM_IME_STARTCOMPOSITION) g_handles[id].composing = 1;
  if (id && g_handles[id].density && (message == WM_PAINT || message == WM_PRINTCLIENT)) {
    LRESULT painted = CallWindowProcW(g_edit_proc, window, message, wparam, lparam);
    highlight_command(&g_handles[id], message == WM_PRINTCLIENT ? (HDC)wparam : NULL);
    return painted;
  }
  if (id && (message == WM_IME_ENDCOMPOSITION || message == WM_KILLFOCUS)) g_handles[id].composing = 0;
  if (id && g_handles[id].composing) return CallWindowProcW(g_edit_proc, window, message, wparam, lparam);
  if (id && g_handles[id].chat && message == WM_CONTEXTMENU) {
    WCHAR *path = input_path_at(window, (LPARAM)lparam);
    size_t bytes = 0;
    char *utf8 = path ? yaca_utf8(path, -1, &bytes) : NULL;
    free(path);
    if (utf8) {
      yaca_event_push("ui", id, "path_context", lparam == -1, utf8, bytes);
      free(utf8);
      return 0;
    }
  }
  if (id && g_handles[id].chat && message == WM_DROPFILES) {
    if (!insert_paths(window, (HDROP)wparam, NULL)) yaca_event_push("ui", id, "path_error", 0, NULL, 0);
    DragFinish((HDROP)wparam);
    return 0;
  }
  if (id && g_handles[id].chat && (message == WM_PASTE || (message == WM_CHAR && wparam == 22) ||
      (message == WM_KEYDOWN && shift && wparam == VK_INSERT))) {
    if (IsClipboardFormatAvailable(CF_HDROP)) {
      int ok = 0;
      if (OpenClipboard(window)) {
        HDROP files = (HDROP)GetClipboardData(CF_HDROP);
        ok = files && insert_paths(window, files, NULL);
        CloseClipboard();
      }
      if (!ok) yaca_event_push("ui", id, "path_error", 0, NULL, 0);
      return 0;
    }
    if (!IsClipboardFormatAvailable(CF_UNICODETEXT) &&
        (IsClipboardFormatAvailable(CF_DIB) || IsClipboardFormatAvailable(CF_BITMAP))) {
      yaca_event_push("ui", id, "paste_image", GetClipboardSequenceNumber(), NULL, 0);
      return 0;
    }
  }
  if (id && (message == WM_KEYDOWN || message == WM_SYSKEYDOWN) && wparam == VK_RETURN) {
    int alt = (lparam & (1L << 29)) != 0 || GetKeyState(VK_MENU) < 0;
    if (lparam & (1L << 30)) return 0;
    if (control && alt) return 0;
    if (!control && !alt && shift != g_handles[id].reverse)
      document_message(window, EM_REPLACESEL, TRUE, (LPARAM)L"\r\n");
    else
      yaca_event_push("ui", id, "submit", control ? 2 : alt ? 3 : 1, NULL, 0);
    return 0;
  }
  if ((message == WM_CHAR || message == WM_SYSCHAR) && (wparam == L'\r' || wparam == L'\n')) return 0;
  if (message == WM_KEYDOWN && control && GetKeyState(VK_MENU) >= 0 && wparam == 'A') {
    SendMessageW(window, EM_SETSEL, 0, -1);
    return 0;
  }
  if (message == WM_CHAR && control && GetKeyState(VK_MENU) >= 0 && wparam == 1) return 0; /* Ctrl+A beep suppression */
  return CallWindowProcW(g_edit_proc, window, message, wparam, lparam);
}

/* Center a settings form in its page, preserving access to every field on a small desktop.
 * @param page ui_handle* Viewport whose form has fixed logical dimensions.
 * @return void result No return value.
 * @effect Synchronizes both scrollbar ranges and positions the form without resizing its controls.
 */
static void fit_form(ui_handle *page)
{
  if (!page->form || page->sizing) return;
  page->sizing = 1;
  RECT bounds;
  if (!page->min_width && !page->min_height) {
    GetClientRect(page->window, &bounds);
    SetWindowPos(page->form, NULL, 0, 0, bounds.right, bounds.bottom, SWP_NOZORDER | SWP_NOACTIVATE);
    page->sizing = 0;
    return;
  }
  int offset[2] = {0, 0};
  for (int pass = 0; pass < 3; ++pass) {
    GetClientRect(page->window, &bounds);
    for (int axis = 0; axis < 2; ++axis) {
      int available = axis ? bounds.bottom : bounds.right;
      int total = axis ? page->min_height : page->min_width;
      SCROLLINFO info = {.cbSize = sizeof(info), .fMask = SIF_RANGE | SIF_PAGE};
      info.nMax = max(0, total - 1);
      info.nPage = max(1, available);
      SetScrollInfo(page->window, axis ? SB_VERT : SB_HORZ, &info, TRUE);
      offset[axis] = available >= total ? (available - total) / 2 :
                     -GetScrollPos(page->window, axis ? SB_VERT : SB_HORZ);
    }
    RECT after;
    GetClientRect(page->window, &after);
    if (EqualRect(&bounds, &after)) break;
  }
  if (page->flag) {
    SetWindowPos(page->form, NULL, min(0, offset[0]), min(0, offset[1]), max(page->min_width, bounds.right),
                 max(page->min_height, bounds.bottom), SWP_NOZORDER | SWP_NOACTIVATE);
  } else SetWindowPos(page->form, NULL, offset[0], offset[1], page->min_width, page->min_height, SWP_NOZORDER | SWP_NOACTIVATE);
  page->sizing = 0;
}

/* Scroll a fixed-size form when the tab is smaller than its contents.
 * @param page ui_handle* Page holding the form.
 * @param bar int SB_HORZ or SB_VERT.
 * @param code int Scrollbar request or -1 for a wheel movement.
 * @param delta int Relative distance in pixels for the mouse wheel.
 * @return void result No return value.
 * @effect Clamps and repaints the viewport.
 */
static void scroll_form(ui_handle *page, int bar, int code, int delta)
{
  SCROLLINFO info = {.cbSize = sizeof(info), .fMask = SIF_ALL};
  if (!GetScrollInfo(page->window, bar, &info)) return;
  int position = info.nPos;
  switch (code) {
  case SB_LINEUP: position -= scale(20); break;
  case SB_LINEDOWN: position += scale(20); break;
  case SB_PAGEUP: position -= info.nPage; break;
  case SB_PAGEDOWN: position += info.nPage; break;
  case SB_TOP: position = 0; break;
  case SB_BOTTOM: position = info.nMax; break;
  case SB_THUMBTRACK: case SB_THUMBPOSITION: position = info.nTrackPos; break;
  case -1: position += delta; break;
  default: return;
  }
  int last = max(info.nMin, info.nMax - max(0, (int)info.nPage - 1));
  position = max(info.nMin, min(position, last));
  if (position == info.nPos) return;
  RECT form;
  if (!GetWindowRect(page->form, &form)) return;
  MapWindowPoints(NULL, page->window, (POINT *)&form, 2);
  SetScrollPos(page->window, bar, position, TRUE);
  if (bar == SB_VERT) form.top = -position;
  else form.left = -position;
  SetWindowPos(page->form, NULL, form.left, form.top, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}

/* @struct gesture_info Touch gesture as Windows 7 and later describe it.
 * @field size UINT Bytes of this structure.
 * @field flags DWORD 1 for the first message of a gesture, 2 while it coasts, 4 for the last one.
 * @field kind DWORD Kind of gesture, 4 for a pan.
 * @field target HWND Window under the finger.
 * @field at POINTS Screen position.
 * @field instance DWORD Number of the gesture.
 * @field sequence DWORD Number of the message in it.
 * @field arguments ULONGLONG Details that depend on the kind.
 * @field extra UINT Bytes of further details.
 */
typedef struct gesture_info {
  UINT size;
  DWORD flags, kind;
  HWND target;
  POINTS at;
  DWORD instance, sequence;
  ULONGLONG arguments;
  UINT extra;
} gesture_info;

/* Read a gesture. Available since Windows 7.
 * @param gesture HANDLE Value from WM_GESTURE.
 * @param info gesture_info* Receives the description, with size set before.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *gesture_read_fn)(HANDLE gesture, gesture_info *info);

/* Release a gesture that was handled. Available since Windows 7.
 * @param gesture HANDLE Value from WM_GESTURE.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *gesture_close_fn)(HANDLE gesture);

/* Choose the gestures of a window. Available since Windows 7.
 * @param target HWND Window under the finger.
 * @param reserved DWORD Zero.
 * @param count UINT Number of choices.
 * @param choices const DWORD* Kind of gesture, wanted parts and unwanted parts for each choice.
 * @param size UINT Bytes of one choice.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *gesture_choose_fn)(HWND target, DWORD reserved, UINT count, const DWORD *choices, UINT size);

/* @struct gesture_notice Announcement of a touch, before Windows decides between a gesture and the mouse.
 * @field size UINT Bytes of this structure.
 * @field flags DWORD Reserved.
 * @field target HWND Window under the finger.
 * @field at POINTS Screen position.
 * @field instance DWORD Number of the gesture.
 */
typedef struct gesture_notice {
  UINT size;
  DWORD flags;
  HWND target;
  POINTS at;
  DWORD instance;
} gesture_notice;

/* Ask for pans over the controls of a page that is longer than its window. Windows offers them only to a window with a
 * scroll bar of its own and treats a finger on any other as the mouse.
 * @param page ui_handle* Page holding the form.
 * @param notice const gesture_notice* Announcement of a touch on the page.
 * @return void result No return value.
 * @effect Lets a finger pan up and down with inertia. A movement across stays with the mouse, for sliders and text.
 */
static void offer_pan(ui_handle *page, const gesture_notice *notice)
{
  static const DWORD choice[3] = {4, 1 | 2 | 8 | 16, 4};
  gesture_choose_fn choose = (gesture_choose_fn)(void *)GetProcAddress(GetModuleHandleW(L"user32.dll"), "SetGestureConfig");
  wchar_t name[16] = L"";
  GetClassNameW(notice->target, name, 16);
  int scrolls = (GetWindowLongPtrW(notice->target, GWL_STYLE) & (WS_VSCROLL | WS_HSCROLL)) && lstrcmpiW(name, L"ComboBox");
  if (choose && !scrolls && GetWindowLongPtrW(page->window, GWL_STYLE) & WS_VSCROLL)
    choose(notice->target, 0, 1, choice, sizeof(choice));
}

/* Let a finger move a page by its controls, which pass a pan on to their parents.
 * @param page ui_handle* Page holding the form.
 * @param gesture HANDLE Value from WM_GESTURE.
 * @return int result Nonzero after a pan, whose handle is released then.
 * @effect Moves the form together with the finger, and further while the pan coasts to a stop.
 */
static int pan_form(ui_handle *page, HANDLE gesture)
{
  static POINTS last;
  HMODULE user = GetModuleHandleW(L"user32.dll");
  gesture_read_fn read = (gesture_read_fn)(void *)GetProcAddress(user, "GetGestureInfo");
  gesture_close_fn finish = (gesture_close_fn)(void *)GetProcAddress(user, "CloseGestureInfoHandle");
  gesture_info info = {.size = sizeof(info)};
  if (!read || !finish || !read(gesture, &info) || info.kind != 4) return 0;
  if (!(info.flags & 1)) {
    scroll_form(page, SB_HORZ, -1, last.x - info.at.x);
    scroll_form(page, SB_VERT, -1, last.y - info.at.y);
  }
  last = info.at;
  finish(gesture);
  return 1;
}

/* Keep keyboard navigation within a scrolled settings page visible.
 * @param form HWND Immediate parent of the newly focused field.
 * @param field HWND Child receiving focus.
 * @return void result No return value.
 * @effect Reveals clipped content along either axis when tabbing through a form.
 */
static void reveal_field(HWND form, HWND field)
{
  HWND parent = GetParent(form);
  int id = handle_id(parent);
  if (!id || g_handles[id].form != form) return;
  RECT outer, inner;
  GetClientRect(parent, &outer);
  GetWindowRect(field, &inner);
  MapWindowPoints(NULL, parent, (POINT *)&inner, 2);
  int dy = inner.top < 0 ? inner.top - scale(8) : inner.bottom > outer.bottom ? inner.bottom - outer.bottom + scale(8) : 0;
  int dx = inner.left < 0 ? inner.left - scale(8) : inner.right > outer.right ? inner.right - outer.right + scale(8) : 0;
  if (dx) scroll_form(&g_handles[id], SB_HORZ, -1, dx);
  if (dy) scroll_form(&g_handles[id], SB_VERT, -1, dy);
}

#define YACA_TRAY_EVENT (WM_APP + 23)
static UINT taskbar_created;
static HWND tray_owner;
static int tray_enabled, tray_visible, tray_hide;
/* Frame with work that a logoff would discard, and whether Windows displays the reason itself. */
static HWND session_owner;
static int session_shown;

/* Maintain a notification icon only while the user has minimized to the tray.
 * @param owner HWND Main application frame.
 * @param add int Nonzero to create the icon, zero to remove it.
 * @param notice const_WCHAR* Optional balloon text, NULL to change visibility.
 * @return int result True if the icon is now visible.
 * @effect Asks the running desktop shell to manage one temporary icon. No autostart changes.
 */
static int tray_icon(HWND owner, int add, const WCHAR *notice)
{
  NOTIFYICONDATAW item;
  ZeroMemory(&item, sizeof(item));
  item.cbSize = NOTIFYICONDATAW_V2_SIZE;
  item.hWnd = owner;
  item.uID = 1;
  item.uCallbackMessage = YACA_TRAY_EVENT;
  item.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  item.hIcon = LoadIconW(GetModuleHandleW(NULL), MAKEINTRESOURCEW(1));
  lstrcpynW(item.szTip, L"yaca", 128);
  if (notice && tray_visible) {
    item.uFlags = NIF_INFO;
    item.dwInfoFlags = NIIF_INFO;
    lstrcpynW(item.szInfoTitle, L"yaca", 64);
    lstrcpynW(item.szInfo, notice, 256);
    Shell_NotifyIconW(NIM_MODIFY, &item);
  } else if (add) {
    if (!tray_visible) tray_visible = Shell_NotifyIconW(NIM_ADD, &item);
  } else {
    if (tray_visible) Shell_NotifyIconW(NIM_DELETE, &item);
    tray_visible = 0;
  }
  return tray_visible;
}

/* Restore before delivering a tray action so confirmation prompts cannot be hidden.
 * @param owner HWND Main frame.
 * @return void result No return value.
 * @effect Brings the frame forward without changing the size of a visible maximized frame.
 */
static void restore_tray(HWND owner)
{
  if (IsIconic(owner) || !IsWindowVisible(owner)) ShowWindow(owner, SW_RESTORE);
  SetForegroundWindow(owner);
}

static HANDLE instance_lock;
static WCHAR instance_name[96];
static HWND instance_frame;
static HANDLE instance_mapping;
static volatile LONG *instance_handle;

/* Lua: ui_instance(key, argument, restarting) claims a single interactive desktop profile.
 * @param L lua_State* Hashed normalized profile name, optional absolute path or page and restart flag.
 * @return int result True for a new owner, false after forwarding, or nil and a system diagnostic.
 * @effect Waits briefly for a starting window or a closing predecessor and forwards one bounded request.
 * @ownership The owning process retains the mutex, mapping and view until exit. A forwarding client releases them.
 * @error Raises on an invalid key or an oversized request.
 */
static int l_ui_instance(lua_State *L)
{
  size_t length;
  const char *key = luaL_checkstring(L, 1);
  const char *arg = luaL_optlstring(L, 2, "", &length);
  luaL_argcheck(L, strlen(key) == 64 && !instance_lock, 1, "invalid instance key");
  luaL_argcheck(L, length <= 131072, 2, "startup argument too long");
  wsprintfW(instance_name, L"Local\\Yaca-%S", key);
  HANDLE lock = CreateMutexW(NULL, TRUE, instance_name);
  if (!lock) return yaca_push_win_error(L, "profile mutex", GetLastError());
  int existing = GetLastError() == ERROR_ALREADY_EXISTS;
  wcscat(instance_name, L"-frame");
  instance_mapping = CreateFileMappingW(INVALID_HANDLE_VALUE, NULL, PAGE_READWRITE, 0, sizeof(LONG), instance_name);
  if (instance_mapping)
    instance_handle = (volatile LONG *)MapViewOfFile(instance_mapping, FILE_MAP_WRITE, 0, 0, sizeof(LONG));
  if (!instance_handle) {
    DWORD error = GetLastError();
    if (instance_mapping) CloseHandle(instance_mapping);
    CloseHandle(lock);
    return yaca_push_win_error(L, "profile mapping", error);
  }
  if (existing) {
    for (int i = 0; i < 200; ++i) {
      DWORD acquired = WaitForSingleObject(lock, 50);
      if (acquired == WAIT_OBJECT_0 || acquired == WAIT_ABANDONED) { existing = 0; break; }
      if (acquired != WAIT_TIMEOUT) break;
      /* An internal restart must acquire the profile after its predecessor exits. */
      if (lua_toboolean(L, 3)) continue;
      HWND window = (HWND)(INT_PTR)InterlockedCompareExchange(instance_handle, 0, 0);
      WCHAR type[64];
      if (window && GetClassNameW(window, type, 64) && !lstrcmpW(type, L"YacaWindow")) {
        DWORD process = 0;
        GetWindowThreadProcessId(window, &process);
        AllowSetForegroundWindow(process);
        COPYDATASTRUCT packet = {0x59414341, (DWORD)length, (void *)arg};
        DWORD_PTR result = 0;
        int sent = SendMessageTimeoutW(window, WM_COPYDATA, 0, (LPARAM)&packet,
                                       SMTO_ABORTIFHUNG | SMTO_BLOCK, 3000, &result);
        UnmapViewOfFile((const void *)instance_handle);
        CloseHandle(instance_mapping);
        CloseHandle(lock);
        if (!sent || !result) return yaca_push_win_error(L, "activate yaca", ERROR_BUSY);
        lua_pushboolean(L, 0);
        return 1;
      }
    }
  }
  if (existing) {
    UnmapViewOfFile((const void *)instance_handle);
    CloseHandle(instance_mapping);
    CloseHandle(lock);
    return yaca_push_win_error(L, "profile already in use", ERROR_BUSY);
  }
  InterlockedExchange(instance_handle, 0);
  instance_lock = lock;
  lua_pushboolean(L, 1);
  return 1;
}

/* Lua: ui_tray(root, enabled, hide_on_close, notice) manages one persistent icon.
 * @param L lua_State* Frame handle, independent options and optional task notification.
 * @return int result One boolean indicating whether the requested icon state was reached.
 * @effect Never leaves the last restore target hidden when removing the icon.
 * @error Raises for invalid localized strings or an unknown frame.
 */
static int l_ui_tray(lua_State *L)
{
  tray_owner = check_handle(L, 1)->window;
  if (instance_lock && !instance_frame) {
    instance_frame = tray_owner;
    InterlockedExchange(instance_handle, (LONG)(INT_PTR)instance_frame);
  }
  if (!taskbar_created) taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
  tray_enabled = lua_toboolean(L, 2);
  tray_hide = tray_enabled && lua_toboolean(L, 3);
  if (!tray_enabled && tray_visible && !IsWindowVisible(tray_owner)) restore_tray(tray_owner);
  tray_icon(tray_owner, tray_enabled, NULL);
  if (tray_visible && lua_isstring(L, 4)) {
    WCHAR *notice = yaca_check_wide(L, 4);
    tray_icon(tray_owner, 1, notice);
    free(notice);
  }
  lua_pushboolean(L, !tray_enabled || tray_visible);
  return 1;
}

/* Flash the taskbar button of a window. Looked up at run time.
 * @param info PFLASHWINFO Window, flags, number and rate of the flashes.
 * @return BOOL result State of the window before the call.
 */
typedef BOOL (WINAPI *flash_fn)(PFLASHWINFO info);

/* Lua: ui_attention(root) flashes the taskbar button until the user comes back to the program.
 * @param L lua_State* Main frame handle.
 * @return int result One boolean: true when another program was in front and the button flashes.
 * @effect Never takes the keyboard from another program. Windows stops the flashing when the window comes forward.
 * @error Raises for an unknown frame.
 */
static int l_ui_attention(lua_State *L)
{
  HWND window = check_handle(L, 1)->window;
  /* This thread owns every window of the program and has the focus only while the program is in front. */
  int away = !GetFocus() || IsIconic(window);
  flash_fn flash = (flash_fn)(void *)GetProcAddress(GetModuleHandleW(L"user32.dll"), "FlashWindowEx");
  if (away && flash) {
    FLASHWINFO info = { sizeof(info), window, FLASHW_TRAY | FLASHW_TIMERNOFG, 3, 0 };
    flash(&info);
  }
  lua_pushboolean(L, away);
  return 1;
}

/* Give the reason that Windows shows when a program holds up a logoff. Available since Windows Vista.
 * @param window HWND Top-level window of the calling thread.
 * @param reason LPCWSTR Text of at most 256 characters.
 * @return BOOL result Nonzero when the reason was recorded.
 */
typedef BOOL (WINAPI *block_reason_fn)(HWND window, LPCWSTR reason);

/* Withdraw the reason recorded for a window.
 * @param window HWND Top-level window of the calling thread.
 * @return BOOL result Nonzero when a reason was removed.
 */
typedef BOOL (WINAPI *unblock_reason_fn)(HWND window);

/* Lua: ui_session_guard(root, reason?) asks for confirmation before Windows ends the session.
 * @param L lua_State* Frame handle and a short reason, or nil when nothing would be lost.
 * @return int result One boolean: true when Windows itself will show the reason.
 * @effect Answers later logoff requests. Older systems receive no reason and send an "end_session" event instead.
 * @error Raises for an unknown frame or invalid UTF-8.
 */
static int l_ui_session_guard(lua_State *L)
{
  HWND window = check_handle(L, 1)->window;
  WCHAR *reason = lua_isnoneornil(L, 2) ? NULL : yaca_check_wide(L, 2);
  HMODULE user = GetModuleHandleW(L"user32.dll");
  block_reason_fn block = (block_reason_fn)(void *)GetProcAddress(user, "ShutdownBlockReasonCreate");
  unblock_reason_fn unblock = (unblock_reason_fn)(void *)GetProcAddress(user, "ShutdownBlockReasonDestroy");
  session_shown = 0;
  if (block && unblock) {
    unblock(window);
    session_shown = reason && block(window, reason);
  }
  session_owner = reason ? window : NULL;
  free(reason);
  lua_pushboolean(L, session_shown);
  return 1;
}

/* @struct page_action One entry of the short-lived native page chooser.
 * @field label WCHAR[128] Localized command caption.
 * @field symbol char[16] Reusable hand-drawn line icon.
 */
typedef struct page_action {
  WCHAR label[128];
  char symbol[16];
} page_action;

static page_action page_menu[32], page_more;
static UINT page_count;

/* Paint the page chooser with the same icons and color roles as the tab strip.
 * @param item const_DRAWITEMSTRUCT* Owner-draw request received from the active TrackPopupMenu.
 * @return LRESULT result True for valid tab commands.
 * @effect Paints the hot background, line icon and command caption.
 */
static LRESULT paint_page_action(const DRAWITEMSTRUCT *item)
{
  int submenu = item->itemData == (ULONG_PTR)&page_more;
  if (!submenu && (!item->itemID || item->itemID > page_count)) return FALSE;
  const page_action *row = submenu ? &page_more : &page_menu[item->itemID - 1];
  HDC dc = item->hDC;
  RECT area = item->rcItem;
  int disabled = item->itemState & (ODS_DISABLED | ODS_GRAYED);
  int saved = SaveDC(dc), hot = !disabled && (item->itemState & ODS_SELECTED);
  COLORREF ink = disabled ? palette(GRAY60, COLOR_GRAYTEXT) :
      palette(hot ? BLUE : INK, hot ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT);
  fill_area(dc, &area, palette(hot ? HOVER : CANVAS, hot ? COLOR_HIGHLIGHT : COLOR_WINDOW));
  draw_symbol(dc, row->symbol, area.left + scale(10), (area.top + area.bottom - scale(16)) / 2,
              disabled ? ink : palette(hot ? BLUE : GRAY70, hot ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
  area.left += scale(37);
  SelectObject(dc, g_font_ui);
  SetTextColor(dc, ink);
  SetBkMode(dc, TRANSPARENT);
  area.right -= scale(12);
  DrawTextW(dc, row->label, -1, &area, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS);
  area.right += scale(12);
  /* The cascade carries the same line chevron as the tab strip, in the caption's color. */
  if (submenu)
    draw_symbol(dc, "next", area.right - scale(24), (area.top + area.bottom - scale(16)) / 2,
                disabled ? ink : palette(hot ? BLUE : GRAY70, hot ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
  RestoreDC(dc, saved);
  /* Windows paints its own submenu arrow into this DC after WM_DRAWITEM; clip it out. */
  if (submenu) ExcludeClipRect(dc, item->rcItem.left, item->rcItem.top, item->rcItem.right, item->rcItem.bottom);
  return TRUE;
}

/* Tell whether the placement options of a popup request gray one of its captions.
 * @param L lua_State* Lua state whose third argument holds the placement table, or another value.
 * @param index int One-based caption position.
 * @return int result True when the options disable this entry.
 */
static int popup_disabled(lua_State *L, int index)
{
  if (!lua_istable(L, 3)) return 0;
  int off = 0;
  lua_getfield(L, 3, "disabled");
  if (lua_istable(L, -1)) {
    size_t count = lua_rawlen(L, -1);
    for (size_t n = 1; n <= count && !off; ++n) {
      lua_rawgeti(L, -1, (lua_Integer)n);
      off = (int)lua_tointeger(L, -1) == index;
      lua_pop(L, 1);
    }
  } else off = (int)lua_tointeger(L, -1) == index;
  lua_pop(L, 1);
  return off;
}

/* Lua: ui_popup(button, captions, pointer, symbols, firstExtra, extraTitle, fromTray) opens a native menu.
 * @param L lua_State* Anchor, captions, cursor flag or placement options with above, pointer and disabled entries,
 * icons, submenu boundary and title, optional tray source.
 * @return int result One-based selection or zero when dismissed.
 * @effect Opens the popup at the anchor or cursor. Tray actions restore the frame before returning.
 * @ownership Destroys the native menu and releases converted captions.
 * @error Raises on invalid handles or strings.
 */
static int l_ui_popup(lua_State *L)
{
  HWND button = check_handle(L, 1)->window;
  RECT r;
  GetWindowRect(button, &r);
  int above = 0, pointer = lua_toboolean(L, 3);
  if (lua_istable(L, 3)) {
    lua_getfield(L, 3, "above");
    above = lua_toboolean(L, -1);
    lua_pop(L, 1);
    lua_getfield(L, 3, "pointer");
    pointer = lua_toboolean(L, -1);
    lua_pop(L, 1);
  }
  if (pointer) {
    POINT pt;
    if (GetCursorPos(&pt)) { r.left = pt.x; r.bottom = pt.y; }
  }
  above = above && !pointer;
  HMENU menu = CreatePopupMenu();
  HMENU target = menu;
  int extra = (int)luaL_optinteger(L, 5, 0);
  int count = (int)lua_rawlen(L, 2);
  page_count = lua_istable(L, 4) && count <= 32 ? (UINT)count : 0;
  for (int i = 1; menu && i <= count; ++i) {
    if (i == extra) {
      WCHAR *title = yaca_check_wide(L, 6);
      HMENU cascade = CreatePopupMenu();
      lstrcpynW(page_more.label, title, 128);
      lstrcpynA(page_more.symbol, "dots", 16);
      if (cascade && AppendMenuW(menu, MF_POPUP | (page_count ? MF_OWNERDRAW : MF_STRING), (UINT_PTR)cascade,
          page_count ? (LPCWSTR)&page_more : title)) target = cascade;
      else if (cascade) DestroyMenu(cascade);
      free(title);
    }
    lua_rawgeti(L, 2, i);
    WCHAR *caption = yaca_check_wide(L, -1);
    if (page_count && caption[0]) {
      page_action *row = &page_menu[i - 1];
      lstrcpynW(row->label, caption, 128);
      lua_rawgeti(L, 4, i);
      lstrcpynA(row->symbol, luaL_optstring(L, -1, ""), 16);
      lua_pop(L, 1);
      AppendMenuW(target, MF_OWNERDRAW | (popup_disabled(L, i) ? MF_GRAYED : 0), i, (LPCWSTR)row);
    } else AppendMenuW(target, caption[0] ? MF_STRING | (popup_disabled(L, i) ? MF_GRAYED : 0) : MF_SEPARATOR, i, caption);
    free(caption);
    lua_pop(L, 1);
  }
  int from_tray = button == tray_owner && tray_enabled && lua_toboolean(L, 7);
  if (from_tray) SetForegroundWindow(button);
  int index = menu ? TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | (above ? TPM_BOTTOMALIGN : 0),
      r.left, above ? r.top - scale(4) : r.bottom, 0,
      GetAncestor(button, GA_ROOT), NULL) : 0;
  if (menu) DestroyMenu(menu);
  if (from_tray) {
    PostMessageW(button, WM_NULL, 0, 0);
    if (index) restore_tray(button);
  }
  page_count = 0;
  lua_pushinteger(L, index);
  return 1;
}

/* Route a right-click by the hit-tested item, without switching a chat or expanding a directory.
 * @param child int Registered child id.
 * @param position LPARAM Screen coordinates or -1 for a keyboard request.
 * @return int result Nonzero if the control offers a context menu that Lua handles.
 * @effect Enqueues the actual item index or the tree node key for the owning Lua controller.
 */
static int context_target(int child, LPARAM position)
{
  if (!child) return 0;
  ui_handle *control = &g_handles[child];
  HWND window = control->window;
  POINT pt = {(short)LOWORD(position), (short)HIWORD(position)};
  int keyboard = position == -1;
  if (!keyboard) ScreenToClient(window, &pt);
  int key = 0;
  if (control->kind == UI_LIST && !control->reorder && !control->density) {
    int index = (int)SendMessageW(window, LB_GETCURSEL, 0, 0);
    if (!keyboard) {
      RECT bounds;
      LRESULT hit = SendMessageW(window, LB_ITEMFROMPOINT, 0, MAKELPARAM(pt.x, pt.y));
      index = LOWORD(hit);
      if (HIWORD(hit) || SendMessageW(window, LB_GETITEMRECT, index, (LPARAM)&bounds) == LB_ERR ||
          !PtInRect(&bounds, pt)) return 0;
    }
    if (index < 0) return 0;
    key = index + 1;
  } else if (control->kind == UI_TREE) {
    TVHITTESTINFO hit;
    TVITEMW entry;
    ZeroMemory(&hit, sizeof(hit));
    hit.pt = pt;
    ZeroMemory(&entry, sizeof(entry));
    entry.hItem = keyboard ? TreeView_GetSelection(window) : TreeView_HitTest(window, &hit);
    entry.mask = TVIF_PARAM;
    if (!entry.hItem || !SendMessageW(window, TVM_GETITEMW, 0, (LPARAM)&entry)) return 0;
    key = (int)entry.lParam;
  } else if (control->kind != UI_BUTTON || (control->tab != 1 && !control->context)) return 0;
  yaca_event_push("ui", child, "context", control->kind == UI_LIST ? row_number(key, control->fills) : key,
                  keyboard ? "key" : NULL, keyboard ? 3 : 0);
  return 1;
}

/* Lua: ui_file(owner, path, action) opens a user-selected path in the Windows editor, Explorer or its default program.
 * @param L lua_State* Owner id, absolute validated path and action edit, locate, folder or open.
 * @return int result True, or nil and an error from Windows.
 * @effect Starts the known Windows program directly with a single quoted argument, without a command shell. The open
 * action hands the file to the program that Windows registered for it and reports a missing association as an error.
 * @ownership Releases the command buffer, wide path and both new process handles.
 * @error Raises for invalid argument types.
 */
static int l_ui_file(lua_State *L)
{
  HWND owner = check_handle(L, 1)->window;
  const char *action = luaL_checkstring(L, 3);
  int edit = !strcmp(action, "edit"), locate = !strcmp(action, "locate"), open = !strcmp(action, "open");
  luaL_argcheck(L, edit || locate || open || !strcmp(action, "folder"), 3, "unknown file action");
  WCHAR *path = yaca_check_wide(L, 2);
  if (open) {
    SHELLEXECUTEINFOW launch;
    ZeroMemory(&launch, sizeof(launch));
    launch.cbSize = sizeof(launch);
    launch.hwnd = owner;
    launch.fMask = SEE_MASK_FLAG_NO_UI;
    launch.lpVerb = L"open";
    launch.lpFile = path;
    launch.nShow = SW_SHOWNORMAL;
    BOOL started = ShellExecuteExW(&launch);
    DWORD error = GetLastError();
    free(path);
    if (!started) return yaca_push_win_error(L, "file", error);
    lua_pushboolean(L, 1);
    return 1;
  }
  WCHAR program[MAX_PATH];
  UINT length = edit ? GetSystemDirectoryW(program, MAX_PATH) : GetWindowsDirectoryW(program, MAX_PATH);
  if (!length || length >= MAX_PATH - 16 || wcspbrk(path, L"\"\r\n")) {
    free(path);
    return yaca_push_win_error(L, "file", ERROR_INVALID_NAME);
  }
  lstrcatW(program, edit ? L"\\notepad.exe" : L"\\explorer.exe");
  size_t n = wcslen(path) + wcslen(program) + 32;
  WCHAR *command = n < 32767 ? calloc(n, sizeof(WCHAR)) : NULL;
  if (!command) { free(path); return yaca_push_win_error(L, "file", ERROR_BUFFER_OVERFLOW); }
  lstrcpyW(command, L"\"");
  lstrcatW(command, program);
  lstrcatW(command, locate ? L"\" /select,\"" : L"\" \"");
  lstrcatW(command, path);
  lstrcatW(command, L"\"");
  STARTUPINFOW start;
  PROCESS_INFORMATION process;
  ZeroMemory(&start, sizeof(start));
  start.cb = sizeof(start);
  BOOL ok = CreateProcessW(program, command, NULL, NULL, FALSE, CREATE_DEFAULT_ERROR_MODE, NULL, NULL, &start, &process);
  DWORD error = ok ? 0 : GetLastError();
  free(command);
  free(path);
  if (!ok) return yaca_push_win_error(L, "file", error);
  CloseHandle(process.hThread);
  CloseHandle(process.hProcess);
  lua_pushboolean(L, 1);
  return 1;
}

/* Return the visible RichEdit for the selected document, ignoring all background pages.
 * @param owner HWND Main application frame.
 * @return HWND result Visible rich text control, or NULL when the current document has none.
 */
static HWND document_text(HWND owner)
{
  for (int i = UI_FIRST_ID; i < UI_MAX_HANDLES; ++i) {
    HWND target = g_handles[i].window;
    if (target && g_handles[i].kind == UI_RICH && IsChild(owner, target) && IsWindowVisible(target)) return target;
  }
  return NULL;
}

static FINDREPLACEW query;
static WCHAR needle[256];
static HWND finder;
static UINT find_event;

/* Find the next or previous occurrence with one wrap through the visible document.
 * @param owner HWND Frame hosting the visible document.
 * @return void result No return value.
 * @effect Selects and reveals a match or emits the Windows notification sound.
 */
static void find_next(HWND owner)
{
  HWND target = document_text(owner);
  if (!target || !needle[0]) return;
  CHARRANGE selected;
  FINDTEXTEXW search;
  document_message(target, EM_EXGETSEL, 0, (LPARAM)&selected);
  ZeroMemory(&search, sizeof(search));
  search.lpstrText = needle;
  DWORD flags = query.Flags & (FR_DOWN | FR_MATCHCASE | FR_WHOLEWORD);
  int down = (flags & FR_DOWN) != 0;
  for (int pass = 0; pass < 2; pass++) {
    search.chrg.cpMin = pass ? (down ? 0 : GetWindowTextLengthW(target)) : (down ? selected.cpMax : selected.cpMin);
    search.chrg.cpMax = down ? -1 : 0;
    if (document_message(target, EM_FINDTEXTEXW, flags, (LPARAM)&search) >= 0) {
      document_message(target, EM_EXSETSEL, 0, (LPARAM)&search.chrgText);
      SendMessageW(target, EM_SCROLLCARET, 0, 0);
      if (!finder) SetFocus(target);
      return;
    }
  }
  MessageBeep(MB_ICONINFORMATION);
}

/* Evaluate or execute a traditional Edit command against the actual focused control.
 * @param owner HWND Main window.
 * @param command int Menu command id 1401 to 1408.
 * @param perform int Zero for availability checks and nonzero to execute.
 * @return int result True if usable in the current selection and focus state.
 * @effect Uses native edit messages only. Masked fields and read-only text cannot be cut.
 */
static int edit_command(HWND owner, int command, int perform)
{
  HWND target = GetFocus();
  int id = handle_id(target);
  int kind = id ? g_handles[id].kind : 0;
  if (command == 1407 || command == 1408) {
    if (!document_text(owner)) return 0;
    if (command == 1408 && !needle[0]) return 0;
    if (!perform) return 1;
    if (command == 1408) find_next(owner);
    else if (finder) SetForegroundWindow(finder);
    else {
      if (!find_event) find_event = RegisterWindowMessageW(FINDMSGSTRINGW);
      ZeroMemory(&query, sizeof(query));
      query.lStructSize = sizeof(query);
      query.hwndOwner = owner;
      query.lpstrFindWhat = needle;
      query.wFindWhatLen = 256;
      query.Flags = FR_DOWN;
      find_dialog_fn find = (find_dialog_fn)(void *)dialog_api("FindTextW");
      if (find_event && find && !plain_documents) finder = find(&query);
      else MessageBeep(MB_ICONINFORMATION);
    }
    return 1;
  }
  if ((kind != UI_INPUT && kind != UI_EDIT && kind != UI_MULTILINE && kind != UI_RICH) ||
      !IsChild(owner, target) || !IsWindowVisible(target) || !IsWindowEnabled(target)) return 0;
  DWORD first = 0, last = 0;
  SendMessageW(target, EM_GETSEL, (WPARAM)&first, (LPARAM)&last);
  LONG style = GetWindowLongW(target, GWL_STYLE);
  int writable = !(style & ES_READONLY) && (kind != UI_RICH || g_handles[id].code || g_handles[id].terminal);
  int copy = last > first && !(style & ES_PASSWORD);
  int enabled = 0;
  UINT action = 0;
  switch (command) {
  case 1401: action = WM_UNDO; enabled = writable && SendMessageW(target, EM_CANUNDO, 0, 0); break;
  case 1402: action = WM_CUT; enabled = writable && copy; break;
  case 1403: action = WM_COPY; enabled = copy; break;
  case 1404:
    action = WM_PASTE;
    enabled = writable && (IsClipboardFormatAvailable(CF_UNICODETEXT) ||
              (id && g_handles[id].kind == UI_INPUT && g_handles[id].chat &&
               (IsClipboardFormatAvailable(CF_BITMAP) || IsClipboardFormatAvailable(CF_HDROP))));
    break;
  case 1405: action = WM_CLEAR; enabled = writable && last > first; break;
  case 1406: action = EM_SETSEL; enabled = GetWindowTextLengthW(target) > 0; break;
  default: return 0;
  }
  if (enabled && perform) SendMessageW(target, action, 0, action == EM_SETSEL ? -1 : 0);
  return enabled;
}

/* Lua: ui_edit(owner, command, perform) evaluates or runs a traditional Edit command against the focused control.
 * @param L lua_State* Main window id, menu command id 1401 to 1408 and true to run the command.
 * @return int result 1 value: true when the command is usable in the current selection and focus state.
 * @effect Uses the same native edit messages as the Edit menu of the frame.
 * @error Raises for an invalid handle or an unknown command.
 */
static int l_ui_edit(lua_State *L)
{
  HWND owner = check_handle(L, 1)->window;
  int command = (int)luaL_checkinteger(L, 2);
  luaL_argcheck(L, command >= 1401 && command <= 1408, 2, "unknown edit command");
  lua_pushboolean(L, edit_command(owner, command, lua_toboolean(L, 3)));
  return 1;
}

/* @struct workspace_part Layout of TVGETITEMPARTRECTINFO for the XP-targeted headers.
 * @field item HTREEITEM Expanded folder or drive that owns the child column.
 * @field bounds RECT* Receives the native expand button slot in client pixels.
 * @field part int TVGIPR_BUTTON, the only requested tree item part.
 */
typedef struct workspace_part {
  HTREEITEM item;
  RECT *bounds;
  int part;
} workspace_part;

/* Resolve the status color shared by the image and caption at every depth.
 * @param image int Shape in the low two bits, followed by its state and fade level.
 * @param normal COLORREF Idle color, including selection where appropriate.
 * @return COLORREF result Stable warning, activity pulse or the supplied idle color.
 */
static COLORREF workspace_ink(int image, COLORREF normal)
{
  int tone = image / TREE_SHAPES;
  if (tone == 1) return signal_color(3);
  if (tone == 2) return signal_color(2);
  if (tone >= TREE_ACTIVE && image < TREE_IMAGES)
    return yaca_fx_color(BLUE, GRAY60, (tone - TREE_ACTIVE) * 216 / BREATH_LEVELS);
  return normal;
}

/* Recognize a conversation during every frame of its activity animation.
 * @param image int Workspace image index.
 * @return int result True for a conversation, regardless of activity and selection.
 */
static int workspace_chat(int image)
{
  return image >= 0 && image < TREE_IMAGES && image % TREE_SHAPES == 2;
}

/* Extend the system tree's one-pixel dotted lines only through space it leaves unpainted.
 * @param tree HWND Workspace tree with drive, folder and chat images.
 * @param dc HDC Borrowed item post-paint context clipped by the common control.
 * @param item HTREEITEM Expanded workspace node or double-height conversation.
 * @param row RECT Actual item bounds, including the status line of a conversation.
 * @param chat int Nonzero for a conversation leaf.
 * @return void result No return value.
 * @effect Joins expanded icons to their first children and continues live ancestor lines below chat titles.
 */
static void workspace_branches(HWND tree, HDC dc, HTREEITEM item, RECT row, int chat)
{
  HTREEITEM parent = chat ? TreeView_GetParent(tree, item) : item;
  if (!parent || (!chat && !TreeView_GetChild(tree, item))) return;
  int step = TreeView_GetIndent(tree);
  int height = TreeView_GetItemHeight(tree);
  RECT slot;
  workspace_part part = {parent, &slot, 1};
  int x;
  /* TVM_GETITEMPARTRECT reports the actual theme padding. Classic controls can
     place the column from the label and the normal image list instead. */
  if (SendMessageW(tree, TV_FIRST + 72, 0, (LPARAM)&part)) {
    x = (slot.left + slot.right) / 2 + step;
  } else {
    RECT label;
    int width, side;
    if (!TreeView_GetItemRect(tree, item, &label, TRUE) ||
        !ImageList_GetIconSize(TreeView_GetImageList(tree, TVSIL_NORMAL), &width, &side)) return;
    /* Classic comctl32 reserves an entire indent for the icon, including padding.
       Account for both slots or the continuation is several pixels to the right. */
    x = label.left - step + width / 2 - (chat ? step : 0);
  }
  COLORREF line = palette(GRAY50, COLOR_GRAYTEXT);
  if (!chat) {
    /* The next level starts below the icon, not below the parent's expand button. */
    for (int y = row.bottom - 2; y >= row.top + height / 2 + scale(8); y -= 2)
      SetPixelV(dc, x, y, line);
    return;
  }
  /* Each level ends independently at its last sibling. A chat can end its own
     branch while a folder or drive higher up still has siblings further down. */
  for (HTREEITEM node = item; node && x >= 0; node = TreeView_GetParent(tree, node), x -= step) {
    if (!TreeView_GetNextSibling(tree, node)) continue;
    for (int y = row.top + height; y < row.bottom; y += 2) SetPixelV(dc, x, y, line);
  }
}

/* Window procedure for top-level windows, embedded pages and dialogs; forwards user actions to the event queue.
 * @param window HWND Top-level window receiving the message.
 * @param message UINT Window message identifier.
 * @param wparam WPARAM Message-specific value.
 * @param lparam LPARAM Message-specific value.
 * @return LRESULT result Message-specific result.
 * @effect Paints native controls and enqueues application actions for Lua.
 */
static LRESULT CALLBACK top_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  int id = handle_id(window);
  if (find_event && message == find_event && lparam == (LPARAM)&query) {
    if (query.Flags & FR_DIALOGTERM) finder = NULL;
    else if (query.Flags & FR_FINDNEXT) find_next(window);
    return 0;
  }
  if (message == WM_COPYDATA && window == instance_frame && id && lparam) {
    const COPYDATASTRUCT *packet = (const COPYDATASTRUCT *)lparam;
    if (packet->dwData != 0x59414341 || packet->cbData > 131072 ||
        (packet->cbData && (!packet->lpData || memchr(packet->lpData, 0, packet->cbData)))) return FALSE;
    if (packet->cbData) {
      restore_tray(window);
      yaca_event_push("ui", id, "activate_path", 0, (const char *)packet->lpData, packet->cbData);
    } else {
      /* Never accept a remote exit instruction. Only a local button can request it. */
      if (!IsWindowEnabled(window)) {
        HWND popup = GetWindow(window, GW_ENABLEDPOPUP);
        if (popup && popup != window && IsWindowVisible(popup)) SetForegroundWindow(popup);
      }
      yaca_event_push("ui", id, "relaunch", 0, NULL, 0);
    }
    return TRUE;
  }
  if (window == tray_owner && taskbar_created && message == taskbar_created && tray_enabled) {
    tray_visible = 0;
    if (!tray_icon(window, 1, NULL) && !IsWindowVisible(window)) restore_tray(window);
    return 0;
  }
  if (message == YACA_TRAY_EVENT && window == tray_owner && tray_visible) {
    if (lparam == WM_LBUTTONUP || lparam == NIN_BALLOONUSERCLICK) restore_tray(window);
    else if ((lparam == WM_RBUTTONUP || lparam == WM_CONTEXTMENU) && IsWindowEnabled(window))
      yaca_event_push("ui", id, "tray", 0, NULL, 0);
    return 0;
  }
  switch (message) {
  case WM_TIMECHANGE: {
    tzset_fn refresh_tz = (tzset_fn)(void *)GetProcAddress(GetModuleHandleW(L"msvcrt.dll"), "_tzset");
    if (refresh_tz) refresh_tz();
  }
    /* fall through */
  case WM_SETTINGCHANGE:
    if (message == WM_SETTINGCHANGE && id && g_handles[id].kind == UI_WINDOW)
      yaca_event_push("ui", id, "motion_policy", 0, NULL, 0);
    if (id && g_handles[id].kind == UI_WINDOW)
      yaca_event_push("ui", id, "time_change", 0, NULL, 0);
    break;
  case WM_DISPLAYCHANGE:
    if (id && g_handles[id].kind == UI_WINDOW)
      yaca_event_push("ui", id, "motion_policy", 0, NULL, 0);
    yaca_surface_reset();
    yaca_symbols_reset();
    break;
  case WM_ERASEBKGND:
    if (id) return TRUE;
    break;
  case WM_PRINTCLIENT:
    if (id && wparam) { paint_window(&g_handles[id], (HDC)wparam); return 0; }
    break;
  case WM_PAINT:
    if (id) {
      PAINTSTRUCT ps;
      HDC target = BeginPaint(window, &ps);
      /* Tile tall divider trails and large invalidations to stay inside the shared bitmap limit. */
      for (int top = ps.rcPaint.top; top < ps.rcPaint.bottom; top += 256) {
        for (int left = ps.rcPaint.left; left < ps.rcPaint.right; left += 2560) {
          RECT band = {left, top, min(left + 2560, ps.rcPaint.right), min(top + 256, ps.rcPaint.bottom)};
          HDC dc = yaca_surface_begin(target, band);
          paint_window(&g_handles[id], dc);
          yaca_surface_end(target, dc, band);
          if (dc == target) break;
        }
      }
      EndPaint(window, &ps);
      return 0;
    }
    break;
  case WM_INITMENUPOPUP:
    if (!HIWORD(lparam) && GetMenuItemID((HMENU)wparam, 0) == 1401) {
      for (int command = 1401; command <= 1408; ++command)
        EnableMenuItem((HMENU)wparam, command, MF_BYCOMMAND | (edit_command(window, command, 0) ? MF_ENABLED : MF_GRAYED));
    }
    break;
  case WM_CONTEXTMENU:
    if (context_target(handle_id((HWND)wparam), lparam)) return 0;
    break;
  case WM_NOTIFY: {
    NMHDR *note = (NMHDR *)lparam;
    int child = handle_id(note->hwndFrom);
    if (child && g_handles[child].terminal == 1 && note->code == EN_PROTECTED) {
      ENPROTECTED *change = (ENPROTECTED *)note;
      return change->msg != EM_SETCHARFORMAT && change->chrg.cpMin < g_handles[child].command_at;
    }
    if (child && g_handles[child].kind == UI_STEPPER && note->code == UDN_DELTAPOS) {
      yaca_event_push("ui", child, "step", ((NMUPDOWN *)note)->iDelta, NULL, 0);
      return TRUE;
    }
    if (child && g_handles[child].kind == UI_BOOK && note->code == TCN_SELCHANGE) {
      yaca_fx_start(note->hwndFrom, YACA_SELECT, 0, 256, 155, 0, NULL, NULL);
      yaca_event_push("ui", child, "select", TabCtrl_GetCurSel(note->hwndFrom) + 1, NULL, 0);
      return 0;
    }
    if (child && g_handles[child].kind == UI_RICH && note->code == EN_MSGFILTER) {
      MSGFILTER *mouse = (MSGFILTER *)lparam;
      if (mouse->msg == WM_LBUTTONDOWN) {
        POINTL hit = {(short)LOWORD(mouse->lParam), (short)HIWORD(mouse->lParam)};
        LONG pos = (LONG)document_message(note->hwndFrom, EM_CHARFROMPOS, 0, (LPARAM)&hit);
        const ui_handle *document = &g_handles[child];
        for (int i = 0; i < document->figure_count; ++i) {
          LONG offset = document->figures[i];
          if (pos == offset || pos == offset + 1) {
            yaca_event_push("ui", child, "figure", offset, NULL, 0);
            /* Do not scroll a tall embedded object into view or replace the current selection. */
            return 1;
          }
        }
      }
      return 0;
    }
    if (!child || g_handles[child].kind != UI_TREE) break;
    if (note->code == NM_CUSTOMDRAW && (!g_contrast || GetPropW(note->hwndFrom, L"YacaWorkspaceProc"))) {
      NMTVCUSTOMDRAW *paint = (NMTVCUSTOMDRAW *)note;
      if (paint->nmcd.dwDrawStage == CDDS_PREPAINT) return CDRF_NOTIFYITEMDRAW;
      if (paint->nmcd.dwDrawStage == CDDS_ITEMPREPAINT) {
        int chosen = TreeView_GetSelection(note->hwndFrom) == (HTREEITEM)paint->nmcd.dwItemSpec;
        int expanded = 0, image = 0;
        if (GetPropW(note->hwndFrom, L"YacaWorkspaceProc")) {
          TVITEMW node = {0};
          node.mask = TVIF_IMAGE | TVIF_STATE;
          node.stateMask = TVIS_EXPANDED;
          node.hItem = (HTREEITEM)paint->nmcd.dwItemSpec;
          if (TreeView_GetItem(note->hwndFrom, &node)) {
            image = node.iImage;
            if (workspace_chat(image)) {
              if (!g_contrast) {
                paint->nmcd.uItemState &= ~(CDIS_SELECTED | CDIS_FOCUS);
                paint->clrTextBk = CANVAS;
              }
              return CDRF_NOTIFYPOSTPAINT;
            }
            expanded = (node.state & TVIS_EXPANDED) != 0;
          }
        }
        if (g_contrast) return expanded ? CDRF_NOTIFYPOSTPAINT : CDRF_DODEFAULT;
        if (chosen) paint->nmcd.uItemState &= ~(CDIS_SELECTED | CDIS_FOCUS);
        paint->clrTextBk = chosen ? GRAY20 : CANVAS;
        paint->clrText = workspace_ink(image, chosen ? BLUE : INK);
        int marked = g_handles[child].row_action && (int)paint->nmcd.lItemlParam == g_handles[child].row_action;
        return CDRF_NEWFONT | (expanded || marked ? CDRF_NOTIFYPOSTPAINT : 0);
      }
      if (paint->nmcd.dwDrawStage == CDDS_ITEMPOSTPAINT) {
        int chosen = TreeView_GetSelection(note->hwndFrom) == (HTREEITEM)paint->nmcd.dwItemSpec;
        RECT client, box = paint->nmcd.rc;
        TVITEMW item = {0};
        WCHAR label[512] = {0};
        item.mask = TVIF_IMAGE | TVIF_TEXT | TVIF_STATE;
        item.stateMask = TVIS_EXPANDED;
        item.hItem = (HTREEITEM)paint->nmcd.dwItemSpec;
        item.pszText = label;
        item.cchTextMax = 512;
        if (!TreeView_GetItem(note->hwndFrom, &item)) return CDRF_DODEFAULT;
        int chat_row = workspace_chat(item.iImage);
        if (chat_row || (item.state & TVIS_EXPANDED))
          workspace_branches(note->hwndFrom, paint->nmcd.hdc, item.hItem, box, chat_row);
        if (chat_row) {
          WCHAR *state = wcschr(label, L'\t');
          RECT title;
          if (!state || !TreeView_GetItemRect(note->hwndFrom, item.hItem, &title, TRUE)) return CDRF_DODEFAULT;
          *state++ = 0;
          GetClientRect(note->hwndFrom, &client);
          box.left = title.left;
          box.right = client.right;
          if (box.right <= box.left) return CDRF_DODEFAULT;
          HDC dc = yaca_surface_begin(paint->nmcd.hdc, box);
          int saved = SaveDC(dc);
          fill_area(dc, &box, palette(chosen ? GRAY20 : CANVAS, chosen ? COLOR_HIGHLIGHT : COLOR_WINDOW));
          SetBkMode(dc, TRANSPARENT);
          SelectObject(dc, g_font_ui);
          SetTextColor(dc, palette(workspace_ink(item.iImage, chosen ? BLUE : INK),
                                   chosen ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
          title = box;
          title.left += scale(3);
          title.right -= scale(4);
          title.bottom = (box.top + box.bottom) / 2;
          UINT flags = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
          DrawTextW(dc, label, -1, &title, flags);
          title.top = title.bottom;
          title.bottom = box.bottom;
          SelectObject(dc, g_font_small);
          SetTextColor(dc, palette(workspace_ink(item.iImage, GRAY60),
                                   chosen ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT));
          DrawTextW(dc, state, -1, &title, flags);
          if (saved) RestoreDC(dc, saved);
          yaca_surface_end(paint->nmcd.hdc, dc, box);
          return CDRF_DODEFAULT;
        }
        if (g_contrast || !g_handles[child].row_action ||
            (int)paint->nmcd.lItemlParam != g_handles[child].row_action) return CDRF_DODEFAULT;
        int side = scale(16);
        GetClientRect(note->hwndFrom, &client);
        box.left = client.right - scale(28);
        box.right = client.right;
        fill_area(paint->nmcd.hdc, &box, chosen ? GRAY20 : CANVAS);
        draw_symbol(paint->nmcd.hdc, "plus", client.right - scale(22),
                    box.top + (box.bottom - box.top - side) / 2, BLUE);
        return CDRF_DODEFAULT;
      }
      return CDRF_DODEFAULT;
    }
    if (note->code == TVN_SELCHANGEDW || note->code == TVN_ITEMEXPANDINGW) {
      NMTREEVIEWW *event = (NMTREEVIEWW *)note;
      if (note->code == TVN_SELCHANGEDW || event->action == TVE_EXPAND)
        yaca_event_push("ui", child, note->code == TVN_SELCHANGEDW ? "select" : "expand",
                        event->itemNew.lParam, NULL, 0);
    }
    if (note->code == NM_DBLCLK || note->code == NM_RETURN) yaca_event_push("ui", child, "activate", 0, NULL, 0);
    return 0;
  }
  case WM_MENUCHAR: {
    LRESULT key = yaca_menu_access((HMENU)lparam, LOWORD(wparam));
    if (key) return key;
    break;
  }
  case WM_DRAWITEM:
    if (yaca_menu_paint(window, (const DRAWITEMSTRUCT *)lparam)) return TRUE;
    if (page_count && ((DRAWITEMSTRUCT *)lparam)->CtlType == ODT_MENU)
      return paint_page_action((const DRAWITEMSTRUCT *)lparam);
    return paint_item((const DRAWITEMSTRUCT *)lparam);
  case WM_MEASUREITEM:
    if (yaca_menu_measure(window, (MEASUREITEMSTRUCT *)lparam)) return TRUE;
    if (page_count && ((MEASUREITEMSTRUCT *)lparam)->CtlType == ODT_MENU) {
      MEASUREITEMSTRUCT *entry = (MEASUREITEMSTRUCT *)lparam;
      entry->itemWidth = scale(204);
      entry->itemHeight = scale(30);
      return TRUE;
    }
    if (((MEASUREITEMSTRUCT *)lparam)->CtlType == ODT_COMBOBOX) {
      ((MEASUREITEMSTRUCT *)lparam)->itemHeight = scale(30);
      return TRUE;
    }
    if (((MEASUREITEMSTRUCT *)lparam)->CtlType == ODT_LISTBOX) {
      ((MEASUREITEMSTRUCT *)lparam)->itemHeight = scale(46);
      return TRUE;
    }
    break;
  case WM_CTLCOLORSTATIC:
  case WM_CTLCOLORLISTBOX:
  case WM_CTLCOLOREDIT:
  case WM_CTLCOLORBTN: {
    ui_handle *child = &g_handles[handle_id((HWND)lparam)];
    HDC dc = (HDC)wparam;
    int layer = child->rail || (g_handles[id].kind == UI_WINDOW && child->kind == UI_CHECK);
    COLORREF bg = palette(layer ? GRAY10 : CANVAS, COLOR_WINDOW);
    SetTextColor(dc, palette(child->danger ? RED : child->muted ? GRAY70 : INK, COLOR_WINDOWTEXT));
    SetBkColor(dc, bg);
    SetDCBrushColor(dc, bg);
    return (LRESULT)GetStockObject(DC_BRUSH);
  }
  case WM_COMMAND: {
    int control = LOWORD(wparam);
    int code = HIWORD(wparam);
    if (lparam != 0) {
      if (control >= UI_MAX_HANDLES || g_handles[control].window != (HWND)lparam) return 0;
      ui_handle *choice = g_handles + control;
      if (choice->kind == UI_COMBO) {
        if (code == CBN_DROPDOWN) choice->dropping = 1;
        if (code == CBN_SELENDCANCEL && choice->dropping) choice->dropping = -1;
        if (code == CBN_CLOSEUP || code == CBN_SELCHANGE) {
          /* Windows reports intermediate arrow-key choices as changes,
           * sometimes also after CLOSEUP. Only publish a final index. */
          if (code == CBN_SELCHANGE && choice->dropping) return 0;
          if (choice->dropping < 0)
            SendMessageW(choice->window, CB_SETCURSEL, (WPARAM)(choice->selection - 1), 0);
          choice->dropping = 0;
          int value = (int)SendMessageW(choice->window, CB_GETCURSEL, 0, 0) + 1;
          if (choice->selection != value) {
            choice->selection = value;
            yaca_event_push("ui", control, "select", 0, NULL, 0);
          }
          InvalidateRect(choice->window, NULL, FALSE);
          return 0;
        }
      }
      if (g_handles[id].kind == UI_FORM && (code == EN_SETFOCUS || code == CBN_SETFOCUS || code == LBN_SETFOCUS || code == BN_SETFOCUS))
        reveal_field(window, (HWND)lparam);
      if (code == EN_SETFOCUS || code == EN_KILLFOCUS) {
        if (g_handles[id].kind == UI_DIALOG || g_handles[id].kind == UI_FORM) {
          g_handles[control].editing = code == EN_SETFOCUS;
          if (!IsRectEmpty(&g_handles[control].field))
            yaca_fx_start((HWND)lparam, YACA_FOCUS, code == EN_SETFOCUS ? 0 : 256,
                          code == EN_SETFOCUS ? 256 : 0, 130, 0, window, &g_handles[control].field);
          InvalidateRect(window, &g_handles[control].field, TRUE);
        } else if (g_handles[control].kind == UI_INPUT) {
          g_handles[id].editing = code == EN_SETFOCUS;
          yaca_fx_start(window, YACA_FOCUS, code == EN_SETFOCUS ? 0 : 256,
                        code == EN_SETFOCUS ? 256 : 0, 130, 0, window, &g_handles[id].composer);
          InvalidateRect(window, &g_handles[id].composer, TRUE);
        }
      } else if (g_handles[control].kind == UI_LIST && (code == LBN_DBLCLK || code == LBN_SELCHANGE)) {
        if (!g_handles[control].held_moved)
          push_row(control, code == LBN_DBLCLK || g_handles[control].flag ? "activate" : "select",
                   SendMessageW((HWND)lparam, LB_GETCURSEL, 0, 0) + 1, g_handles[control].fills);
      } else if (code == BN_CLICKED) yaca_event_push("ui", control, "click", 0, NULL, 0);
      else if (code == CBN_SELCHANGE) yaca_event_push("ui", control, "select", 0, NULL, 0);
      else if (code == EN_CHANGE && choice->terminal != 2) {
        if (choice->kind == UI_INPUT) request_input_fit(choice);
        yaca_event_push("ui", control, "change", 0, NULL, 0);
      }
    } else if (control >= 1401 && control <= 1408) {
      edit_command(window, control, 1);
    } else if (control == IDOK || control == IDCANCEL) {
      yaca_event_push("ui", id, control == IDOK ? "ok" : "cancel", 0, NULL, 0);
    } else {
      yaca_event_push("ui", id, "menu", control, NULL, 0);
    }
    return 0;
  }
  case WM_HSCROLL: case WM_VSCROLL:
    if (lparam && g_handles[handle_id((HWND)lparam)].kind == UI_SLIDER) {
      int slider = handle_id((HWND)lparam);
      yaca_event_push("ui", slider, "select", SendMessageW((HWND)lparam, TBM_GETPOS, 0, 0), NULL, 0);
      return 0;
    }
    if (id && g_handles[id].form && !lparam) {
      scroll_form(&g_handles[id], message == WM_HSCROLL ? SB_HORZ : SB_VERT, LOWORD(wparam), 0);
      return 0;
    }
    break;
  case WM_MOUSEWHEEL:
    if (id && g_handles[id].form) {
      int axis = LOWORD(wparam) & MK_SHIFT ? SB_HORZ : SB_VERT;
      scroll_form(&g_handles[id], axis, -1, -MulDiv((short)HIWORD(wparam), scale(52), WHEEL_DELTA));
      return 0;
    }
    break;
  case 0x011a: /* WM_GESTURENOTIFY */
    if (id && g_handles[id].form && lparam) offer_pan(&g_handles[id], (const gesture_notice *)lparam);
    break;
  case 0x0119: /* WM_GESTURE */
    if (id && g_handles[id].form && pan_form(&g_handles[id], (HANDLE)lparam)) return 0;
    break;
  case WM_DPICHANGED:
    if (id && lparam && (g_handles[id].kind == UI_WINDOW || g_handles[id].kind == UI_DIALOG)) {
      RECT target = *(RECT *)lparam;
      int dpi = LOWORD(wparam);
      if (g_handles[id].kind == UI_WINDOW && dpi != g_dpi && dpi >= 72 && dpi <= 768) refresh_metrics(dpi);
      SetWindowPos(window, NULL, target.left, target.top, target.right - target.left, target.bottom - target.top,
                   SWP_NOZORDER | SWP_NOACTIVATE);
      return 0;
    }
    break;
  case WM_ENTERSIZEMOVE:
    g_resizing_frame = window;
    break;
  case WM_EXITSIZEMOVE:
  case WM_TIMER:
    if (message == WM_TIMER && wparam == YACA_TIMER_GAZE) {
      repaint_gaze(window, 1);
      return 0;
    }
    if (message == WM_EXITSIZEMOVE && window == g_resizing_frame) g_resizing_frame = NULL;
    if (message == WM_TIMER && wparam != YACA_TIMER_RESIZE) break;
    if (id && g_handles[id].resize_queued) {
      ui_handle *frame = &g_handles[id];
      RECT client;
      KillTimer(window, YACA_TIMER_RESIZE);
      frame->resize_queued = 0;
      frame->resize_tick = GetTickCount();
      if (!IsIconic(window) && GetClientRect(window, &client))
        yaca_event_push("ui", id, "resize", (long long)client.right * 65536 + client.bottom, NULL, 0);
    }
    if (message == WM_TIMER) return 0;
    break;
  case WM_SIZE:
    if (id && window == tray_owner) {
      if (g_handles[id].iconic != (wparam == SIZE_MINIMIZED)) {
        g_handles[id].iconic = wparam == SIZE_MINIMIZED;
        yaca_event_push("ui", id, "minimized", g_handles[id].iconic, NULL, 0);
      }
    }
    if (id && g_handles[id].form) { fit_form(&g_handles[id]); return 0; }
    if (id && wparam != SIZE_MINIMIZED) {
      /* Report the first frame immediately. Collapse subsequent changes within one
       * display interval and flush the last client size on release even if the
       * queued timer has not arrived. Child viewports never wait on this timer. */
      if (g_handles[id].kind == UI_WINDOW) {
        ui_handle *frame = &g_handles[id];
        DWORD now = GetTickCount();
        DWORD interval = GetSystemMetrics(SM_REMOTESESSION) ? 30 : 16;
        DWORD age = now - frame->resize_tick;
        if (wparam == SIZE_RESTORED && age < interval && frame->resize_tick) {
          if (frame->resize_queued) return 0;
          if (SetTimer(window, YACA_TIMER_RESIZE, interval - age, NULL)) {
            frame->resize_queued = 1;
            return 0;
          }
        }
        if (frame->resize_queued) KillTimer(window, YACA_TIMER_RESIZE);
        frame->resize_queued = 0;
        frame->resize_tick = now;
      }
      yaca_event_push("ui", id, "resize", (long long)LOWORD(lparam) * 65536 + HIWORD(lparam), NULL, 0);
    }
    return 0;
  case WM_GETMINMAXINFO:
    if (id != 0 && (g_handles[id].kind == UI_WINDOW || g_handles[id].kind == UI_DIALOG)) {
      MINMAXINFO *info = (MINMAXINFO *)lparam;
      if (g_handles[id].min_width > 0) info->ptMinTrackSize.x = g_handles[id].min_width;
      if (g_handles[id].min_height > 0) info->ptMinTrackSize.y = g_handles[id].min_height;
    }
    return 0;
  case WM_ACTIVATE:
    if (LOWORD(wparam) != WA_INACTIVE) g_active_top = window;
    if (LOWORD(wparam) != WA_INACTIVE && id && g_handles[id].kind == UI_WINDOW &&
        g_remote != !!GetSystemMetrics(SM_REMOTESESSION))
      yaca_event_push("ui", id, "motion_policy", 0, NULL, 0);
    if (LOWORD(wparam) == WA_INACTIVE && gaze_root == window) {
      gaze_root = NULL;
      repaint_gaze(window, 1);
    }
    break;
  case WM_QUERYENDSESSION:
    /* Windows ignores the answer to a critical request (0x40000000) and expects it without delay. */
    if (window == session_owner && !(lparam & 0x40000000)) {
      if (!session_shown) yaca_event_push("ui", id, "end_session", 0, NULL, 0);
      return FALSE;
    }
    break;
  case WM_CLOSE:
    if (window == tray_owner && tray_hide) {
      int available = tray_icon(window, 1, NULL);
      ShowWindow(window, SW_MINIMIZE);
      if (available) ShowWindow(window, SW_HIDE);
      return 0;
    }
    yaca_event_push("ui", id, "close", 0, NULL, 0);
    return 0;
  case WM_DESTROY:
    if (id && g_handles[id].resize_queued) KillTimer(window, YACA_TIMER_RESIZE);
    yaca_menu_release(window);
    if (id && g_handles[id].kind == UI_WINDOW) yaca_surface_reset();
    if (tray_owner == window) { tray_icon(window, 0, NULL); tray_owner = NULL; tray_enabled = tray_hide = 0; }
    if (session_owner == window) session_owner = NULL;
    if (g_active_top == window) g_active_top = NULL;
    if (gaze_root == window) gaze_root = NULL;
    break;
  default:
    break;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

/* Measure document position without losing the upper bits of a long RichEdit transcript.
 * @param window HWND Document being updated.
 * @param position POINT* Receives the virtual origin in pixels when supported.
 * @return LONG result First visible display line, usable on RichEdit 2.0.
 * @effect Reads both the edit control and its full-width scrollbar state.
 */
static LONG remember_view(HWND window, POINT *position)
{
  SCROLLINFO info = {.cbSize = sizeof(info), .fMask = SIF_POS};
  position->x = position->y = 0;
  SendMessageW(window, EM_GETSCROLLPOS, 0, (LPARAM)position);
  if (GetScrollInfo(window, SB_VERT, &info) && info.nPos > 65535 &&
      position->y != info.nPos && (WORD)info.nPos == (WORD)position->y) position->y = info.nPos;
  return (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
}

/* Restore the reader after removing and appending a document suffix.
 * @param window HWND Edit receiving the completed text.
 * @param position const_POINT* Saved virtual origin.
 * @param line LONG Previously visible line, or -1 when the paragraph layout may have changed.
 * @return void result No return value.
 * @effect Uses display lines when a legacy scrollbar compresses pixels into a 16-bit range.
 */
static void restore_view(HWND window, const POINT *position, LONG line)
{
  POINT target = *position;
  SCROLLINFO info = {.cbSize = sizeof(info), .fMask = SIF_RANGE};
  /* In a long document older RichEdit scales the scrollbar to 65535. As new
     paragraphs arrive the saved thumb coordinate now denotes another line.
     Applying it first can move an already correct viewport on every batch. */
  int scaled = line >= 0 && GetScrollInfo(window, SB_VERT, &info) &&
               info.nMax >= 65534 && info.nMax <= 65536;
  if (!scaled) SendMessageW(window, EM_SETSCROLLPOS, 0, (LPARAM)&target);
  if (line >= 0) {
    LONG current = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
    if (current != line) { SendMessageW(window, EM_LINESCROLL, 0, line - current); if (line > current) clamp_end(window); }
  }
}

/* Read the actual scroll position after synchronous input and report only state transitions.
 * @param id int Live chat control index.
 * @param direction int Negative for an explicit upward wheel action, zero to sample without preference.
 * @return void result No return value.
 * @effect Changes the follow state and schedules an update of the corresponding resume button.
 */
static void track_reader(int id, int direction)
{
  ui_handle *view = g_handles + id;
  SCROLLINFO info = {.cbSize = sizeof(info), .fMask = SIF_POS | SIF_RANGE | SIF_PAGE};
  if ((!view->chat && !view->terminal) || view->flag || view->sizing || !GetScrollInfo(view->window, SB_VERT, &info)) return;
  int end = max(info.nMin, info.nMax - max(0, (int)info.nPage - 1));
  int paused = info.nPage && end > info.nMin && (direction < 0 || info.nPos < end - scale(3));
  /* Older RichEdit can report a nonzero thumb and an obsolete page size after a short reply.
     Use actual document geometry if both ends fit, even when the style still has WS_VSCROLL. */
  if (paused && SendMessageW(view->window, EM_GETFIRSTVISIBLELINE, 0, 0) == 0) {
    RECT client;
    POINTL end_point = {0, -1};
    document_message(view->window, EM_POSFROMCHAR, (WPARAM)&end_point, rich_length(view->window));
    if (GetClientRect(view->window, &client) && end_point.y >= 0 &&
        end_point.y + scale(20) <= client.bottom) paused = 0;
  }
  SCROLLINFO horizontal = {.cbSize = sizeof(horizontal), .fMask = SIF_POS | SIF_PAGE};
  if (GetScrollInfo(view->window, SB_HORZ, &horizontal) && horizontal.nPage && horizontal.nPos > 0)
    paused = 1;
  if (view->paused != paused) {
    view->paused = paused;
    if (view->terminal) return;
    yaca_event_push("ui", id, "scroll", paused, NULL, 0);
  }
}

/* Keep the end of a document at or below the bottom of its view.
 * EM_LINESCROLL lets RichEdit move the last line up to the top edge while the scroll bar already
 * reads "at the end", which shows an empty page. Any such overshoot returns to the real end.
 * @param window HWND Read-only document or transcript.
 * @return void result No return value.
 * @effect Scrolls to the bottom only when the text ends above the lower edge and earlier text is hidden.
 */
static void clamp_end(HWND window)
{
  RECT area;
  LONG length = rich_length(window);
  if (length <= 0 || !GetClientRect(window, &area) || SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0) <= 0) return;
  POINTL end = {0, 0};
  document_message(window, EM_POSFROMCHAR, (WPARAM)&end, length);
  if (end.y < area.bottom - scale(40)) SendMessageW(window, WM_VSCROLL, SB_BOTTOM, 0);
}

/* Scroll by the system's configured number of lines. Native delayed wheel motion otherwise
 * competes with the next streaming insert, and may continue after the user stops the wheel.
 * @param view ui_handle* Read-only document receiving a vertical wheel gesture.
 * @param delta int Signed wheel units, possibly a fraction of a detent.
 * @return int result Applied line count, negative for movement toward the top.
 * @effect Accumulates fractional motion locally and commits each complete request synchronously.
 */
static int document_wheel(ui_handle *view, int delta)
{
  UINT lines = 3;
  SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
  if (!lines) return 0;
  if (lines == WHEEL_PAGESCROLL) {
    RECT r;
    GetClientRect(view->window, &r);
    lines = max(1, r.bottom / max(1, scale(20)));
  }
  /* A precision wheel can produce many sub-line packets. Use RichEdit pixel scrolling
     for these without accumulating a delayed jump on the first direction reversal. */
  if (delta % WHEEL_DELTA && lines != WHEEL_PAGESCROLL && lines < 100) {
    POINT origin = {0, 0};
    if (SendMessageW(view->window, EM_GETSCROLLPOS, 0, (LPARAM)&origin)) {
      int step = MulDiv(scale(18), g_text_scale, 100);
      int distance = MulDiv(-delta, (int)lines * step, WHEEL_DELTA);
      if (!distance) distance = delta > 0 ? -1 : 1;
      POINT target = {origin.x, max(0, origin.y + distance)};
      SendMessageW(view->window, EM_SETSCROLLPOS, 0, (LPARAM)&target);
      view->wheel = 0;
      return distance;
    }
  }
  int move = wheel_lines(view, delta, lines);
  if (move) SendMessageW(view->window, EM_LINESCROLL, 0, move);
  if (move > 0) clamp_end(view->window);
  return move;
}

/* Bring the last paragraph into view after the control has acquired its actual viewport.
 * @param view ui_handle* Live document with no user selection.
 * @return void result No return value.
 * @effect Moves the caret and scrolls without treating a programmatic request as a user scroll.
 */
static void follow_bottom(ui_handle *view)
{
  int was_sizing = view->sizing;
  view->sizing = 1;
  CHARRANGE end = {0x7ffffffe, 0x7ffffffe};
  document_message(view->window, EM_EXSETSEL, 0, (LPARAM)&end);
  SendMessageW(view->window, EM_SCROLLCARET, 0, 0);
  SendMessageW(view->window, WM_VSCROLL, SB_BOTTOM, 0);
  view->sizing = was_sizing;
}

/* Dismiss the transient toolbar without changing the document, selection or reading position.
 * @param view ui_handle* Transcript owning two sibling buttons.
 * @return void result No return value.
 * @effect Hides any displayed message actions and resets their identity.
 */
static void hide_actions(ui_handle *view)
{
  if (!view->copy_button || !view->row_hot) return;
  KillTimer(view->window, 0x59a1);
  view->row_hot = 0;
  ShowWindow(g_handles[view->copy_button].window, SW_HIDE);
  ShowWindow(g_handles[view->info_button].window, SW_HIDE);
  RECT gutter;
  GetClientRect(view->window, &gutter);
  gutter.right = scale(RAIL_GUTTER);
  InvalidateRect(view->window, &gutter, FALSE);
}

/* Top of the display line holding a character, in client pixels.
 * @param window HWND RichEdit transcript.
 * @param at LONG UTF-16 position inside the document.
 * @return LONG result Vertical client coordinate of the line's first character.
 */
static LONG line_top(HWND window, LONG at)
{
  LONG line = (LONG)document_message(window, EM_EXLINEFROMCHAR, 0, at);
  LONG first = (LONG)SendMessageW(window, EM_LINEINDEX, line, 0);
  POINTL p = {0, 0};
  document_message(window, EM_POSFROMCHAR, (WPARAM)&p, first < 0 ? at : first);
  return p.y;
}

/* Bottom of the display line holding a character, taken from the following line when one exists.
 * @param window HWND RichEdit transcript.
 * @param at LONG UTF-16 position inside the document.
 * @return LONG result Vertical client coordinate just below that line, including paragraph spacing.
 */
static LONG line_bottom(HWND window, LONG at)
{
  LONG line = (LONG)document_message(window, EM_EXLINEFROMCHAR, 0, at);
  LONG next = (LONG)SendMessageW(window, EM_LINEINDEX, line + 1, 0);
  LONG top = line_top(window, at);
  if (next > at) {
    POINTL p = {0, 0};
    document_message(window, EM_POSFROMCHAR, (WPARAM)&p, next);
    if (p.y > top) return p.y;
  }
  return top + MulDiv(abs(g_logfont_ui.lfHeight), 3, 2);
}

/* Locate the speaker block under a client point, ignoring the blank area below the final line.
 * @param view ui_handle* Conversation transcript with recorded speaker starts.
 * @param point POINTL Pointer in client coordinates.
 * @param head LONG* Receives the UTF-16 start of the block's speaker label.
 * @param end LONG* Receives the exclusive end of the block, the next speaker start or the text length.
 * @return int result Positive speaker index, or zero outside all blocks.
 */
static int block_at(ui_handle *view, POINTL point, LONG *head, LONG *end)
{
  HWND w = view->window;
  if (!view->head_count) return 0;
  LONG length = rich_length(w);
  LONG at = (LONG)document_message(w, EM_CHARFROMPOS, 0, (LPARAM)&point);
  if (at < view->heads[0].first || point.y > line_bottom(w, max(0, length - 1))) return 0;
  size_t lo = 0, hi = view->head_count;
  while (hi - lo > 1) {
    size_t mid = lo + (hi - lo) / 2;
    if (view->heads[mid].first <= at) lo = mid;
    else hi = mid;
  }
  *head = view->heads[lo].first;
  *end = lo + 1 < view->head_count ? view->heads[lo + 1].first : length;
  return view->heads[lo].action;
}

/* Resolve the command shown on one display line: a reasoning disclosure or the request for earlier messages.
 * @param view const_ui_handle* Conversation transcript and ordered style ranges.
 * @param at LONG Character position anywhere on the line.
 * @param start LONG* Receives the first character of that line.
 * @return int result Positive command number, or zero for ordinary prose and speaker labels.
 */
static int disclosure_line(const ui_handle *view, LONG at, LONG *start)
{
  HWND w = view->window;
  LONG line = (LONG)document_message(w, EM_EXLINEFROMCHAR, 0, at);
  LONG first = *start = (LONG)SendMessageW(w, EM_LINEINDEX, line, 0);
  if (first < 0 || !view->used) return 0;
  size_t lo = 0, hi = view->used;
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    if (view->spans[mid].first < first) lo = mid + 1;
    else hi = mid;
  }
  if (lo >= view->used || view->spans[lo].first != first || view->spans[lo].action >= 0) return 0;
  return -view->spans[lo].action;
}

/* Resolve the inline command under the pointer.
 * @param view ui_handle* Conversation transcript and ordered style ranges.
 * @param point POINTL Pointer in client coordinates.
 * @return int result Positive command number, or zero outside such a line.
 */
static int disclosure_at(ui_handle *view, POINTL point)
{
  HWND w = view->window;
  LONG first = 0, at = (LONG)document_message(w, EM_CHARFROMPOS, 0, (LPARAM)&point);
  int command = disclosure_line(view, at, &first);
  if (!command) return 0;
  POINTL p = {0, 0};
  document_message(w, EM_POSFROMCHAR, (WPARAM)&p, first);
  if (point.y < p.y || point.y - p.y > scale(28)) return 0;
  return command;
}

/* Find the recorded speaker start at an exact position.
 * @param view ui_handle* Transcript with speaker starts in document order.
 * @param first LONG UTF-16 position of a speaker label.
 * @return const_ui_head* result Matching entry, or NULL.
 */
static const ui_head *head_at(const ui_handle *view, LONG first)
{
  size_t lo = 0, hi = view->head_count;
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    if (view->heads[mid].first < first) lo = mid + 1;
    else hi = mid;
  }
  return lo < view->head_count && view->heads[lo].first == first ? view->heads + lo : NULL;
}

/* Horizontal end of the text on a speaker line, where inline actions may begin.
 * @param window HWND RichEdit transcript.
 * @param head LONG UTF-16 position of the speaker label.
 * @return LONG result Client x of the paragraph mark that ends the line.
 */
static LONG header_end(HWND window, LONG head)
{
  LONG line = (LONG)document_message(window, EM_EXLINEFROMCHAR, 0, head);
  LONG next = (LONG)SendMessageW(window, EM_LINEINDEX, line + 1, 0);
  POINTL tail = {0, 0};
  document_message(window, EM_POSFROMCHAR, (WPARAM)&tail, next > head ? next - 1 : head);
  return tail.x;
}

/* Width of a right-aligned time in the small interface font.
 * @param stamp const_WCHAR* Time text, possibly empty.
 * @return int result Width in device pixels, zero for no time.
 */
static int stamp_width(const WCHAR *stamp)
{
  SIZE size = {0, 0};
  HDC dc = stamp && stamp[0] ? GetDC(NULL) : NULL;
  if (!dc) return 0;
  HGDIOBJ old = SelectObject(dc, g_font_small ? g_font_small : g_font_ui);
  GetTextExtentPoint32W(dc, stamp, lstrlenW(stamp), &size);
  SelectObject(dc, old);
  ReleaseDC(NULL, dc);
  return size.cx;
}

/* Paint right-aligned times on the visible speaker lines that carry one.
 * @param view ui_handle* Transcript with stamped speaker starts.
 * @param dc HDC Surface already painted by RichEdit.
 * @param box const_RECT* Client rectangle.
 * @return void result No return value.
 * @effect Draws secondary text only where it does not meet the speaker label.
 */
static void paint_stamps(ui_handle *view, HDC dc, const RECT *box)
{
  HWND w = view->window;
  POINTL corner = {0, 0}, edge = {box->right - 1, box->bottom - 1};
  LONG from = (LONG)document_message(w, EM_CHARFROMPOS, 0, (LPARAM)&corner);
  LONG to = (LONG)document_message(w, EM_CHARFROMPOS, 0, (LPARAM)&edge);
  LONG start = (LONG)document_message(w, EM_LINEINDEX, SendMessageW(w, EM_EXLINEFROMCHAR, 0, from), 0);
  size_t lo = 0, hi = view->head_count;
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    if (view->heads[mid].first < start) lo = mid + 1;
    else hi = mid;
  }
  HGDIOBJ old = SelectObject(dc, g_font_small ? g_font_small : g_font_ui);
  int mode = SetBkMode(dc, TRANSPARENT);
  COLORREF ink = SetTextColor(dc, palette(GRAY60, COLOR_GRAYTEXT));
  for (size_t i = lo; i < view->head_count && view->heads[i].first <= to; ++i) {
    const ui_head *head = view->heads + i;
    if (!head->stamp[0]) continue;
    RECT area = {header_end(w, head->first) + scale(16), line_top(w, head->first),
                 box->right - scale(10), line_bottom(w, head->first)};
    if (area.right - area.left < stamp_width(head->stamp) || area.bottom <= 0 || area.top >= box->bottom) continue;
    DrawTextW(dc, head->stamp, -1, &area, DT_RIGHT | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX);
  }
  SetTextColor(dc, ink);
  SetBkMode(dc, mode);
  SelectObject(dc, old);
}

/* Width of an inline action: small icon, gap, caption and a little padding on both sides.
 * @param button HWND Inline action button.
 * @return int result Width in device pixels.
 */
static int action_width(HWND button)
{
  WCHAR text[64];
  int length = GetWindowTextW(button, text, 64);
  SIZE size = {0, 0};
  HDC dc = GetDC(button);
  if (dc) {
    HGDIOBJ old = SelectObject(dc, g_font_small ? g_font_small : g_font_ui);
    GetTextExtentPoint32W(dc, text, length, &size);
    SelectObject(dc, old);
    ReleaseDC(button, dc);
  }
  return scale(3 + 16 + 4 + 5) + size.cx;
}

/* Place the two inline actions right after the time on the hovered block's speaker line.
 * They appear only while that line is fully visible and there is room beside it.
 * @param view ui_handle* Owning transcript.
 * @param action int One-based message number or zero to hide.
 * @param head LONG UTF-16 start of the block's speaker label.
 * @param end LONG Exclusive UTF-16 end of the block.
 * @return void result No return value.
 * @effect Moves only sibling buttons and repaints the rule gutter. The RichEdit document does not reflow.
 */
static void show_actions(ui_handle *view, int action, LONG head, LONG end)
{
  if (action < 1 || action > view->completed || end <= head) { hide_actions(view); return; }
  HWND w = view->window;
  RECT box;
  GetClientRect(w, &box);
  LONG top = line_top(w, head), bottom = line_bottom(w, head);
  const ui_head *entry = head_at(view, head);
  HWND copy = g_handles[view->copy_button].window, info = g_handles[view->info_button].window;
  int first = action_width(copy), second = action_width(info), height = scale(22);
  int stamp = entry ? stamp_width(entry->stamp) : 0;
  LONG x = header_end(w, head) + scale(14);
  LONG limit = box.right - scale(8) - (stamp ? stamp + scale(18) : 0);
  if (top < 0 || bottom > box.bottom || x + first + second + scale(4) > limit) { hide_actions(view); return; }
  TRACKMOUSEEVENT leave = {sizeof(leave), TME_LEAVE, w, 0};
  TrackMouseEvent(&leave);
  int changed = view->row_hot != action;
  view->row_hot = action;
  POINT point = {x, top + max(0, (bottom - top - height) / 2)};
  MapWindowPoints(w, GetParent(w), &point, 1);
  /* Stay directly above the document but below every other overlay, such as completions or approvals. */
  HWND above = GetWindow(w, GW_HWNDPREV);
  while (above && (above == copy || above == info)) above = GetWindow(above, GW_HWNDPREV);
  HWND after = above ? above : HWND_TOP;
  SetWindowPos(copy, after, point.x, point.y, first, height, SWP_NOACTIVATE | SWP_SHOWWINDOW);
  SetWindowPos(info, after, point.x + first + scale(4), point.y, second, height, SWP_NOACTIVATE | SWP_SHOWWINDOW);
  if (changed) {
    RECT gutter = box;
    gutter.right = scale(RAIL_GUTTER);
    InvalidateRect(w, &gutter, FALSE);
  }
}

/* Hide a transcript's code copy button.
 * @param view ui_handle* Transcript with a code copy button.
 * @return void result No return value.
 * @effect Hides the button and stops its leave timer.
 */
static void hide_code(ui_handle *view)
{
  if (!view->code_button || !view->code_hot) return;
  KillTimer(view->window, 0x59a3);
  view->code_hot = 0;
  ShowWindow(g_handles[view->code_button].window, SW_HIDE);
}

/* Offer a copy action on the code block under the pointer, at the block's top right corner.
 * @param view ui_handle* Transcript with registered code blocks.
 * @param pt POINTL Pointer position in client coordinates.
 * @return void result No return value.
 * @effect Shows, moves or hides the copy button. The button stays above the document only.
 */
static void code_hover(ui_handle *view, POINTL pt)
{
  HWND w = view->window;
  LONG at = (LONG)document_message(w, EM_CHARFROMPOS, 0, (LPARAM)&pt);
  int found = 0;
  for (int i = 0; i < view->code_count && !found; ++i)
    if (at >= view->codes[2 * i] && at < view->codes[2 * i + 1]) found = i + 1;
  if (found) {
    LONG top = line_top(w, view->codes[2 * (found - 1)]);
    LONG bottom = line_bottom(w, view->codes[2 * (found - 1) + 1] - 1);
    if (pt.y < top || pt.y > bottom) found = 0;
  }
  if (!found) { hide_code(view); return; }
  if (found == view->code_hot) return;
  RECT box;
  GetClientRect(w, &box);
  HWND button = g_handles[view->code_button].window;
  int width = action_width(button), height = scale(22);
  LONG top = max(0, line_top(w, view->codes[2 * (found - 1)]));
  if (top + height > box.bottom) { hide_code(view); return; }
  TRACKMOUSEEVENT leave = {sizeof(leave), TME_LEAVE, w, 0};
  TrackMouseEvent(&leave);
  view->code_hot = found;
  POINT point = {box.right - width - scale(14), top + scale(3)};
  MapWindowPoints(w, GetParent(w), &point, 1);
  HWND above = GetWindow(w, GW_HWNDPREV);
  while (above && above == button) above = GetWindow(above, GW_HWNDPREV);
  SetWindowPos(button, above ? above : HWND_TOP, point.x, point.y, width, height, SWP_NOACTIVATE | SWP_SHOWWINDOW);
}

/* Re-evaluate hover after the document moved under a stationary pointer.
 * @param view ui_handle* Conversation transcript with a toolbar.
 * @return void result No return value.
 * @effect Shows, moves or hides the toolbar for the block now under the cursor.
 */
static void rehover(ui_handle *view)
{
  POINT cursor;
  RECT box;
  GetCursorPos(&cursor);
  if (WindowFromPoint(cursor) != view->window) { hide_actions(view); return; }
  ScreenToClient(view->window, &cursor);
  GetClientRect(view->window, &box);
  if (!PtInRect(&box, cursor)) { hide_actions(view); return; }
  POINTL pt = {cursor.x, cursor.y};
  LONG head = 0, end = 0;
  int action = block_at(view, pt, &head, &end);
  if (action) show_actions(view, action, head, end);
  else hide_actions(view);
}

/* Paint after RichEdit has drawn its text: right-aligned message times, a solid rule beside the
 * user's own messages, a lighter one beside the block under the pointer, and quotation bars.
 * Rules give way to Windows high contrast; times are information and keep system colors there.
 * @param view ui_handle* Conversation or document transcript.
 * @param target HDC Device context supplied by WM_PRINTCLIENT, or NULL for the window's own surface.
 * @return void result No return value.
 * @effect Draws in the left gutter, quotation indents and the free right end of speaker lines.
 */
static void paint_rails(ui_handle *view, HDC target)
{
  HWND w = view->window;
  int ruled = !g_contrast && (view->rails || view->row_hot);
  if (!ruled && !view->stamps) return;
  RECT box;
  GetClientRect(w, &box);
  if (box.bottom <= 0) return;
  HDC dc = target ? target : GetDC(w);
  if (!dc) return;
  int index = g_dark ? 1 : 0, width = max(2, scale(3));
  LONG gutter = scale(RAIL_GUTTER);
  if (view->stamps && view->head_count) paint_stamps(view, dc, &box);
  if (ruled && view->row_hot && view->copy_button) {
    for (size_t i = 0; i < view->head_count; ++i) {
      if (view->heads[i].action != view->row_hot) continue;
      LONG end = i + 1 < view->head_count ? view->heads[i + 1].first : rich_length(w);
      RECT bar = {gutter - scale(10), line_top(w, view->heads[i].first), 0, 0};
      bar.right = bar.left + width;
      bar.bottom = line_bottom(w, max(view->heads[i].first, end - 2));
      fill_area(dc, &bar, yaca_fx_color(CANVAS, BLUE, 92));
      break;
    }
  }
  if (ruled && view->rails && view->used) {
    POINTL corner = {0, 0}, edge = {box.right - 1, box.bottom - 1};
    LONG from = (LONG)document_message(w, EM_CHARFROMPOS, 0, (LPARAM)&corner);
    LONG to = (LONG)document_message(w, EM_CHARFROMPOS, 0, (LPARAM)&edge);
    size_t lo = 0, hi = view->used;
    while (lo < hi) {
      size_t mid = lo + (hi - lo) / 2;
      if (view->spans[mid].last <= from) lo = mid + 1;
      else hi = mid;
    }
    for (size_t i = lo; i < view->used && view->spans[i].first <= to; ++i) {
      const ui_span *span = view->spans + i;
      int rail = span->rail[index], quote = span->bar[index];
      if (rail < 0 && quote < 0) continue;
      LONG last = max(span->first, span->last - 1);
      RECT bar = {0, line_top(w, span->first), 0, line_bottom(w, last)};
      if (rail >= 0) {
        bar.left = gutter - scale(10);
        bar.right = bar.left + width;
        fill_area(dc, &bar, RGB(rail >> 16, rail >> 8, rail));
      }
      if (quote >= 0) {
        LONG line = (LONG)document_message(w, EM_EXLINEFROMCHAR, 0, span->first);
        POINTL start = {0, 0};
        document_message(w, EM_POSFROMCHAR, (WPARAM)&start, SendMessageW(w, EM_LINEINDEX, line, 0));
        bar.left = start.x - scale(11);
        bar.right = bar.left + width;
        if (bar.left >= 0) fill_area(dc, &bar, RGB(quote >> 16, quote >> 8, quote));
      }
    }
  }
  if (!target) ReleaseDC(w, dc);
}

/* Bind toolbar siblings or retrieve the message currently under their pointer.
 * @param L lua_State* Transcript handle and optional copy button, information button and completed count.
 * @return int result One visible message index for a query, otherwise no values.
 * @effect Associates only controls from the same page. No message text crosses the native boundary.
 * @error Rejects mismatched or stale handles.
 */
static int l_ui_actions(lua_State *L)
{
  ui_handle *view = check_handle(L, 1);
  if (lua_gettop(L) == 1) { lua_pushinteger(L, view->row_hot); return 1; }
  ui_handle *copy = check_handle(L, 2), *info = check_handle(L, 3);
  luaL_argcheck(L, view->kind == UI_RICH && copy->kind == UI_BUTTON && info->kind == UI_BUTTON &&
                copy->parent == view->parent && info->parent == view->parent, 1, "invalid toolbar");
  view->copy_button = (int)lua_tointeger(L, 2);
  view->info_button = (int)lua_tointeger(L, 3);
  view->completed = (int)luaL_checkinteger(L, 4);
  if (view->row_hot > view->completed) hide_actions(view);
  return 0;
}

/* Track scrolling after scrollbar, keyboard and mouse input.
 * @param window HWND Read-only RichEdit used by a chat or document.
 * @param message UINT Native control message.
 * @param wparam WPARAM First message parameter.
 * @param lparam LPARAM Second message parameter.
 * @return LRESULT result Zero for a handled wheel action, otherwise the original RichEdit response.
 * @effect Reports only transitions between following and reading older output.
 */
static LRESULT CALLBACK transcript_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  int id = handle_id(window);
  if (id && g_handles[id].terminal == 1) {
    ui_handle *term = g_handles + id;
    if (message == YACA_TERMINAL_TAIL) {
      term->resize_queued = 0;
      CHARRANGE selection;
      document_message(window, EM_EXGETSEL, 0, (LPARAM)&selection);
      if (!term->paused && selection.cpMin == selection.cpMax)
        SendMessageW(window, WM_VSCROLL, SB_BOTTOM, 0);
      return 0;
    }
    if (message == WM_IME_STARTCOMPOSITION) term->composing = 1;
    if (message == WM_IME_ENDCOMPOSITION || message == WM_KILLFOCUS) term->composing = 0;
    if (message == WM_CHAR && !term->composing && (wparam == '\r' || wparam == '\n')) return 0;
    if (message == WM_KEYDOWN && wparam == VK_HOME && GetKeyState(VK_CONTROL) >= 0 &&
        GetKeyState(VK_SHIFT) >= 0 && !term->composing) {
      SendMessageW(window, EM_SETSEL, term->command_at, term->command_at);
      SendMessageW(window, EM_SCROLLCARET, 0, 0);
      return 0;
    }
    if (message == WM_PASTE || message == WM_CHAR || message == WM_CUT || message == WM_CLEAR ||
        (message == WM_KEYDOWN && (wparam == VK_DELETE || wparam == VK_BACK))) {
      CHARRANGE range;
      document_message(window, EM_EXGETSEL, 0, (LPARAM)&range);
      if ((message == WM_CHAR || message == WM_KEYDOWN) && wparam == VK_BACK &&
          range.cpMin == range.cpMax && range.cpMin <= term->command_at) return 0;
      if (range.cpMin < term->command_at) {
        if (message == WM_CHAR && wparam < 32 && wparam != 22)
          return CallWindowProcW(g_transcript_proc, window, message, wparam, lparam);
        if (message != WM_CHAR && message != WM_PASTE) return 0;
        SendMessageW(window, EM_SETSEL, 0x7ffffffe, 0x7ffffffe);
      }
      if (message == WM_PASTE)
        return SendMessageW(window, EM_PASTESPECIAL, CF_UNICODETEXT, 0);
    }
  }
  if (id && g_handles[id].code_button) {
    ui_handle *view = g_handles + id;
    if (message == WM_MOUSEMOVE) {
      POINTL pt = {(short)LOWORD(lparam), (short)HIWORD(lparam)};
      code_hover(view, pt);
    } else if (message == WM_MOUSELEAVE && view->code_hot) {
      /* The pointer leaves the document when it moves onto the copy button itself. */
      SetTimer(window, 0x59a3, 240, NULL);
    } else if (message == WM_TIMER && wparam == 0x59a3) {
      POINT cursor;
      GetCursorPos(&cursor);
      if (WindowFromPoint(cursor) != g_handles[view->code_button].window) hide_code(view);
      return 0;
    } else if (message == WM_VSCROLL || message == WM_MOUSEWHEEL || message == WM_SIZE) hide_code(view);
  }
  if (id && g_handles[id].copy_button) {
    ui_handle *view = g_handles + id;
    if (message == WM_KEYDOWN && wparam == VK_RETURN) {
      /* The caret selects an inline command for the keyboard. Auto-repeat must not run it twice. */
      CHARRANGE caret;
      LONG start = 0;
      document_message(window, EM_EXGETSEL, 0, (LPARAM)&caret);
      int command = caret.cpMin == caret.cpMax ? disclosure_line(view, caret.cpMin, &start) : 0;
      if (command) {
        if (!(lparam & (1L << 30))) yaca_event_push("ui", id, "disclose", command, NULL, 0);
        return 0;
      }
    }
    if (message == WM_MOUSEMOVE || message == WM_LBUTTONDOWN) {
      POINTL pt = {(short)LOWORD(lparam), (short)HIWORD(lparam)};
      int disclosure = disclosure_at(view, pt);
      if (message == WM_MOUSEMOVE) {
        LONG head = 0, end = 0;
        int action = block_at(view, pt, &head, &end);
        if (view->row_hot) {
          /* Returning from an action button needs a fresh leave notification for the document. */
          TRACKMOUSEEVENT leave = {sizeof(leave), TME_LEAVE, window, 0};
          KillTimer(window, 0x59a1);
          TrackMouseEvent(&leave);
        }
        if (action != view->row_hot) show_actions(view, action, head, end);
        if (disclosure) SetCursor(LoadCursorW(NULL, IDC_HAND));
      } else if (disclosure) {
        yaca_event_push("ui", id, "disclose", disclosure, NULL, 0);
        return 0;
      }
    } else if (message == WM_MOUSELEAVE && view->row_hot) {
      /* The pointer briefly leaves the document when moving to a sibling toolbar button. */
      SetTimer(window, 0x59a1, 240, NULL);
    } else if (message == WM_TIMER && wparam == 0x59a1) {
      POINT pt;
      GetCursorPos(&pt);
      HWND hit = WindowFromPoint(pt);
      if (hit != g_handles[view->copy_button].window && hit != g_handles[view->info_button].window) hide_actions(view);
      return 0;
    } else if (message == WM_TIMER && wparam == 0x59a2) {
      KillTimer(window, 0x59a2);
      rehover(view);
      return 0;
    } else if (message == WM_VSCROLL || message == WM_MOUSEWHEEL) {
      /* Sibling buttons do not travel with scrolled text. Find the block again once it settles. */
      hide_actions(view);
      SetTimer(window, 0x59a2, 160, NULL);
    } else if (message == WM_SIZE || message == WM_SHOWWINDOW || message == WM_HSCROLL || message == WM_KEYDOWN)
      hide_actions(view);
  }
  if (id && (message == WM_PAINT || message == WM_PRINTCLIENT) && !g_handles[id].flag && g_handles[id].theme_due)
    recolor(g_handles + id, g_handles[id].theme_due == 2);
  if (id && message == WM_SIZE && g_handles[id].chat && !g_handles[id].flag && !g_handles[id].sizing &&
      LOWORD(lparam) > 12 && HIWORD(lparam) > 12) {
    ui_handle *view = g_handles + id;
    CHARRANGE selection;
    view->sizing = 1;
    document_message(window, EM_EXGETSEL, 0, (LPARAM)&selection);
    int keep = view->paused || selection.cpMin != selection.cpMax;
    LONG first = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
    LONG at = keep ? (LONG)SendMessageW(window, EM_LINEINDEX, first, 0) : -1;
    LRESULT resized = CallWindowProcW(g_transcript_proc, window, message, wparam, lparam);
    if (!keep && GetWindowTextLengthW(window) > 0) follow_bottom(view);
    else if (at >= 0) {
      LONG line = (LONG)document_message(window, EM_EXLINEFROMCHAR, 0, at);
      LONG now = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
      if (line >= 0 && now != line) { SendMessageW(window, EM_LINESCROLL, 0, line - now); if (line > now) clamp_end(window); }
    }
    view->sizing = 0;
    return resized;
  }
  if (message == WM_MOUSEWHEEL || message == WM_VSCROLL || message == WM_KEYDOWN || message == WM_LBUTTONDOWN)
    yaca_fx_cancel(window, YACA_SCROLL);
  if (id && message == WM_MOUSEWHEEL && (LOWORD(wparam) & MK_CONTROL) && g_handles[id].magnification) {
    ui_handle *view = g_handles + id;
    view->zoom_wheel += (short)HIWORD(wparam);
    int change = view->zoom_wheel / WHEEL_DELTA;
    view->zoom_wheel %= WHEEL_DELTA;
    if (change) yaca_event_push("ui", id, "zoom", change, NULL, 0);
    return 0;
  }
  /* RichEdit leaves Shift+wheel to the host. Preserve the vertical anchor of a wide grid. */
  if (id && ((message == WM_MOUSEWHEEL && (LOWORD(wparam) & MK_SHIFT)) || message == 0x020e)) {
    SCROLLINFO info = {.cbSize = sizeof(info), .fMask = SIF_RANGE | SIF_PAGE | SIF_POS};
    if (GetScrollInfo(window, SB_HORZ, &info) && info.nPage && info.nMax >= (int)info.nPage) {
      POINT pt;
      remember_view(window, &pt);
      int delta = MulDiv((short)HIWORD(wparam), scale(64), WHEEL_DELTA);
      int right = info.nMax - (int)info.nPage + 1;
      pt.x = min(right, max(0, info.nPos + (message == WM_MOUSEWHEEL ? -delta : delta)));
      SendMessageW(window, EM_SETSCROLLPOS, 0, (LPARAM)&pt);
      track_reader(id, 0);
      return 0;
    }
  }
  if (id && message == WM_MOUSEWHEEL && !(LOWORD(wparam) & (MK_CONTROL | MK_SHIFT))) {
    ui_handle *view = g_handles + id;
    int delta = (short)HIWORD(wparam);
    if (view->chapter_check && !view->flag && delta &&
        IsDlgButtonChecked(GetParent(window), view->chapter_check) == BST_CHECKED) {
      SCROLLINFO info = {.cbSize = sizeof(info), .fMask = SIF_ALL};
      int scrollbar = GetScrollInfo(window, SB_VERT, &info) && info.nPage;
      int at_end = !scrollbar || (delta > 0 ? info.nPos <= info.nMin :
          info.nPos + (int)info.nPage >= info.nMax - 1);
      if (at_end) {
        DWORD now = GetTickCount();
        if (view->page_turn && now - view->page_turn < 450) return 0;
        if ((delta > 0) != (view->chapter_delta > 0)) view->chapter_delta = 0;
        view->chapter_delta += delta;
        if (abs(view->chapter_delta) >= WHEEL_DELTA) {
          view->page_turn = now;
          view->chapter_delta = view->wheel = 0;
          yaca_event_push("ui", id, "chapter", delta > 0 ? -1 : 1, NULL, 0);
        }
        return 0;
      }
    } else if (view->chapter_check) view->page_turn = 0;
    view->chapter_delta = 0;
    int move = document_wheel(view, delta);
    if (move) track_reader(id, move);
    return 0;
  }
  LRESULT result = CallWindowProcW(g_transcript_proc, window, message, wparam, lparam);
  /* A read-only document shows no caret. Selecting and copying still work; RichEdit shows the caret
     again after focus, clicks and keys, so it is hidden after each of them. */
  if ((message == WM_SETFOCUS || message == WM_LBUTTONDOWN || message == WM_LBUTTONUP || message == WM_KEYDOWN ||
       message == WM_KEYUP || message == WM_LBUTTONDBLCLK) && GetFocus() == window &&
      (GetWindowLongW(window, GWL_STYLE) & ES_READONLY))
    HideCaret(window);
  if (id && (message == WM_MOUSEWHEEL || message == WM_VSCROLL || message == WM_HSCROLL ||
      message == WM_KEYUP || message == WM_LBUTTONUP))
    track_reader(id, 0);
  if (id && (message == WM_PAINT || message == WM_PRINTCLIENT))
    paint_rails(g_handles + id, message == WM_PRINTCLIENT ? (HDC)wparam : NULL);
  return result;
}

/* Keep native tab hit testing, keyboard navigation and accessibility. Draw matching property
 * selectors on both palettes and let the operating system provide its high-contrast selector.
 * @param window HWND Native property selector.
 * @param message UINT Window message.
 * @param wparam WPARAM First message parameter.
 * @param lparam LPARAM Second message parameter.
 * @return LRESULT result Paint result or native tab control response.
 * @effect Uses the system item rectangles so a selected row can move without stale hit targets.
 */
static LRESULT CALLBACK book_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  if (!g_contrast) {
    ui_handle *book = g_handles + handle_id(window);
    if (message == WM_MOUSEMOVE || message == WM_MOUSELEAVE) {
      int row = 0;
      if (message == WM_MOUSEMOVE) {
        TCHITTESTINFO hit = {0};
        hit.pt.x = (short)LOWORD(lparam);
        hit.pt.y = (short)HIWORD(lparam);
        row = TabCtrl_HitTest(window, &hit) + 1;
      }
      if (row != book->row_hot) {
        if (!book->row_hot && row) {
          TRACKMOUSEEVENT track = {sizeof(track), TME_LEAVE, window, 0};
          TrackMouseEvent(&track);
        }
        book->row_hot = row;
        InvalidateRect(window, NULL, FALSE);
      }
    }
    if (message == WM_ERASEBKGND) return TRUE;
    if (message == WM_PAINT || message == WM_PRINTCLIENT) {
      PAINTSTRUCT ps;
      HDC dest = message == WM_PAINT ? BeginPaint(window, &ps) : (HDC)wparam;
      RECT area;
      GetClientRect(window, &area);
      HDC dc = yaca_surface_begin(dest, area);
      int saved = SaveDC(dc);
      fill_area(dc, &area, CANVAS);
      int selected = TabCtrl_GetCurSel(window), count = TabCtrl_GetItemCount(window);
      SetBkMode(dc, TRANSPARENT);
      RECT baseline = area;
      baseline.top = area.bottom - max(1, scale(2));
      baseline.bottom = baseline.top + 1;
      fill_area(dc, &baseline, g_strong_contrast ? GRAY30 : GRAY20);
      for (int i = 0; i < count; ++i) {
        WCHAR name[128] = {0};
        TCITEMW item = {0};
        RECT rect;
        item.mask = TCIF_TEXT;
        item.pszText = name;
        item.cchTextMax = 128;
        if (!TabCtrl_GetItemRect(window, i, &rect) || !SendMessageW(window, TCM_GETITEMW, i, (LPARAM)&item)) continue;
        int active = i == selected;
        int hot = i + 1 == book->row_hot;
        if (active || hot) fill_area(dc, &rect, active ? GRAY10 : HOVER);
        if (g_strong_contrast) outline(dc, rect, GRAY30, 1);
        if (active) {
          RECT stripe = rect;
          stripe.bottom = baseline.bottom;
          stripe.top = stripe.bottom - max(2, scale(2));
          stripe.right = stripe.left + MulDiv(rect.right - rect.left, yaca_fx_value(window, YACA_SELECT, 256), 256);
          fill_area(dc, &stripe, BLUE);
          if (GetFocus() == window) { InflateRect(&rect, -scale(3), -scale(3)); DrawFocusRect(dc, &rect); }
        }
        SelectObject(dc, active ? g_font_strong : g_font_ui);
        SetTextColor(dc, active || hot ? BLUE : INK);
        DrawTextW(dc, name, -1, &rect, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX);
      }
      RestoreDC(dc, saved);
      yaca_surface_end(dest, dc, area);
      if (message == WM_PAINT) EndPaint(window, &ps);
      return 0;
    }
  }
  return CallWindowProcW(g_book_proc, window, message, wparam, lparam);
}

/* Lua: ui_init() prepares fonts, window classes, common controls and RichEdit.
 * @param L lua_State* Optional "plain" flag for the isolated fallback regression.
 * @return int result 1 value: table with dpi, ui_font, mono_font, rich_class and line height in pixels.
 * @effect Loads msftedit.dll or riched20.dll and initializes OLE for shell dialogs.
 * @error Raises if common controls or the application window class cannot be initialized.
 */
static int l_ui_init(lua_State *L)
{
  if (!g_ui_ready) {
    INITCOMMONCONTROLSEX controls;
    WNDCLASSEXW window_class;
    HDC screen;
    screen = GetDC(NULL);
    g_dpi = GetDeviceCaps(screen, LOGPIXELSY);
    ReleaseDC(NULL, screen);
    if (g_dpi <= 0) g_dpi = 96;
    g_system_dpi = g_dpi;
    controls.dwSize = sizeof(controls);
    controls.dwICC = ICC_BAR_CLASSES | ICC_STANDARD_CLASSES | ICC_TREEVIEW_CLASSES | ICC_TAB_CLASSES | ICC_UPDOWN_CLASS;
    if (!InitCommonControlsEx(&controls)) {
      controls.dwICC = ICC_BAR_CLASSES;
      if (!InitCommonControlsEx(&controls)) return luaL_error(L, "cannot initialize common controls");
    }
    memset(&window_class, 0, sizeof(window_class));
    window_class.cbSize = sizeof(window_class);
    window_class.lpfnWndProc = top_proc;
    window_class.hInstance = GetModuleHandleW(NULL);
    window_class.hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW);
    window_class.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    window_class.lpszClassName = L"YacaWindow";
    /* Icon resource 1 is the logo; the stock icon is only a fallback. */
    window_class.hIcon = LoadIconW(GetModuleHandleW(NULL), MAKEINTRESOURCEW(1));
    if (window_class.hIcon == NULL) window_class.hIcon = LoadIconW(NULL, (LPCWSTR)IDI_APPLICATION);
    if (!RegisterClassExW(&window_class) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS)
      return luaL_error(L, "cannot register yaca window class (Windows error %d)", (int)GetLastError());
    plain_documents = lua_type(L, 1) == LUA_TSTRING && !strcmp(lua_tostring(L, 1), "plain");
    if (!plain_documents && desktop_library(L"msftedit.dll")) g_rich_class = L"RICHEDIT50W";
    else if (plain_documents || !desktop_library(L"riched20.dll")) {
      g_rich_class = L"EDIT";
      plain_documents = 1;
    }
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

/* Official DWM attribute setter resolved only on systems with the library installed.
 * @param window HWND Top-level window.
 * @param attribute DWORD Requested DWM attribute.
 * @param data const_void* Typed value for this attribute.
 * @param size DWORD Size of the value in bytes.
 * @return HRESULT result Status from the optional desktop window manager.
 */
typedef HRESULT (WINAPI *set_attribute_fn)(HWND window, DWORD attribute, const void *data, DWORD size);

/* Request a matching system caption when DWM implements DWMWA_USE_IMMERSIVE_DARK_MODE.
 * @param window HWND Top-level window whose client colors just changed.
 * @return void result Older systems keep their normal window frame.
 * @effect Loads the optional system library once and requests the standard dark caption when applicable.
 * @ownership Retains the module for the lifetime of the cached function pointer.
 */
static void caption_theme(HWND window)
{
  static int tried;
  static set_attribute_fn apply;
  BOOL dark = g_dark != 0;
  if (!tried) {
    WCHAR path[MAX_PATH];
    UINT length = GetSystemDirectoryW(path, MAX_PATH);
    tried = 1;
    if (length && length < MAX_PATH - 14) {
      HMODULE module;
      wcscpy(path + length, L"\\dwmapi.dll");
      module = LoadLibraryW(path);
      if (module) apply = (set_attribute_fn)(void *)GetProcAddress(module, "DwmSetWindowAttribute");
    }
  }
  if (apply) apply(window, 20, &dark, sizeof(dark));
}

/* Optional theme association exported by the installed Windows visual style library.
 * @param window HWND Application-owned scrollable child.
 * @param name LPCWSTR Local visual style group, NULL to restore the default.
 * @param classes LPCWSTR Optional class list, unused.
 * @return HRESULT result Theme manager status, ignored if the style is unavailable.
 * @effect Associates a style with one child only.
 */
typedef HRESULT (WINAPI *associate_theme_fn)(HWND window, LPCWSTR name, LPCWSTR classes);

/* Request native dark scrollbars when the current Windows theme provides them.
 * @param window HWND Scrollable edit, list or tree.
 * @param kind int Application control class.
 * @return void result No return value.
 * @effect Leaves legacy controls and high-contrast visuals under system control.
 */
static void scrollbar_theme(HWND window, int kind)
{
  if (kind != UI_RICH && kind != UI_LIST && kind != UI_TREE && kind != UI_PAGE &&
      kind != UI_MULTILINE && kind != UI_INPUT && kind != UI_COMBO) return;
  static int checked;
  static associate_theme_fn associate;
  if (!checked) {
    checked = 1;
    HMODULE ux = GetModuleHandleW(L"uxtheme.dll");
    if (ux && GetProcAddress(GetModuleHandleW(L"user32.dll"), "GetDpiForWindow"))
      associate = (associate_theme_fn)(void *)GetProcAddress(ux, "SetWindowTheme");
  }
  if (!associate) return;
  LPCWSTR style = g_dark && !g_contrast ? L"DarkMode_Explorer" : NULL;
  associate(window, style, NULL);
  if (kind == UI_COMBO) {
    COMBOBOXINFO box = {0};
    box.cbSize = sizeof(box);
    if (SendMessageW(window, CB_GETCOMBOBOXINFO, 0, (LPARAM)&box) && box.hwndList)
      associate(box.hwndList, style, NULL);
  }
}

/* Resolve a semantic text style for the current surface, leaving system contrast in control.
 * @param format CHARFORMAT2W* Initialized RichEdit style structure.
 * @param span const_ui_span* Light and dark colors or NULL for the default paragraph.
 * @return void result No return value.
 * @effect Changes only color flags and RGB fields on the supplied style.
 */
static void rich_colors(CHARFORMAT2W *format, const ui_span *span)
{
  int index = g_dark ? 1 : 0;
  int color = span ? span->color[index] : -1;
  int back = span ? span->back[index] : -1;
  format->dwMask |= CFM_COLOR | CFM_BACKCOLOR;
  if (g_contrast) {
    format->dwEffects |= CFE_AUTOCOLOR | CFE_AUTOBACKCOLOR;
    return;
  }
  format->crTextColor = color < 0 ? INK : RGB(color >> 16, color >> 8, color);
  if (back < 0) format->dwEffects |= CFE_AUTOBACKCOLOR;
  else format->crBackColor = RGB(back >> 16, back >> 8, back);
}

/* Rebuild all four tree shapes in idle, failure, waiting and running colors.
 * @param window HWND Workspace tree. Only folders directly holding conversations carry a fixed dot.
 * @return void result No return value.
 * @effect Replaces the normal image list without asking the shell to inspect any drive.
 * @ownership Destroys the previous image list after replacement and releases all temporary GDI objects.
 */
static void workspace_icons(HWND window)
{
  static const char *names[] = {"drive", "folder", "chat", "folder"};
  int side = scale(16), width = side + scale(4);
  COLORREF base = palette(CANVAS, COLOR_WINDOW);
  HDC screen = GetDC(window);
  HDC dc = screen ? CreateCompatibleDC(screen) : NULL;
  HBITMAP bitmap = dc ? CreateCompatibleBitmap(screen, width, side) : NULL;
  HIMAGELIST images = bitmap ? ImageList_Create(width, side, ILC_COLOR32 | ILC_MASK, TREE_IMAGES, 0) : NULL;
  if (images) {
    HGDIOBJ previous = SelectObject(dc, bitmap);
    RECT area = {0, 0, width, side};
    /* Shape conveys membership. Color alone conveys activity, even on a drive. */
    for (int i = 0; i < TREE_IMAGES; ++i) {
      int kind = i % TREE_SHAPES;
      COLORREF ink = palette(workspace_ink(i, kind == 2 ? GRAY70 : BLUE), COLOR_WINDOWTEXT);
      fill_area(dc, &area, base);
      draw_symbol(dc, names[kind], 0, 0, ink);
      if (kind == 3) yaca_symbol_badge(dc, 0, 0, side, palette(BLUE, COLOR_WINDOWTEXT), 255);
      SelectObject(dc, previous);
      if (ImageList_AddMasked(images, bitmap, base) < 0) {
        ImageList_Destroy(images);
        images = NULL;
        break;
      }
      SelectObject(dc, bitmap);
    }
    SelectObject(dc, previous);
    if (images) {
      HIMAGELIST prior = TreeView_SetImageList(window, images, TVSIL_NORMAL);
      if (prior) ImageList_Destroy(prior);
    }
  }
  if (bitmap) DeleteObject(bitmap);
  if (dc) DeleteDC(dc);
  if (screen) ReleaseDC(window, screen);
}

/* @struct breath_set Running leaves and their visible path, sharing one color phase.
 * @field tree HWND Owning tree, or NULL for a free slot.
 * @field items HTREEITEM[256] Active conversations, folders and drives.
 * @field count int Number of rows in use.
 * @field phase int Animation step, from zero to twice BREATH_LEVELS.
 */
typedef struct breath_set {
  HWND tree;
  HTREEITEM items[BREATH_ITEMS];
  int count, phase;
} breath_set;

static breath_set g_breath[4];

/* Find the breathing rows of a tree.
 * @param tree HWND Workspace tree.
 * @param create int Nonzero to take a free slot when the tree has none.
 * @return breath_set* result Slot, or NULL when none is available.
 */
static breath_set *breath_find(HWND tree, int create)
{
  breath_set *free_slot = NULL;
  for (int i = 0; i < 4; ++i) {
    if (g_breath[i].tree == tree) return &g_breath[i];
    if (!g_breath[i].tree && !free_slot) free_slot = &g_breath[i];
  }
  if (create && free_slot) {
    ZeroMemory(free_slot, sizeof(*free_slot));
    free_slot->tree = tree;
  }
  return create ? free_slot : NULL;
}

/* Show one animation level on every row of a set.
 * @param set breath_set* Rows of one tree.
 * @param level int Negative restores idle images, zero shows full strength, higher values fade.
 * @return void result No return value.
 * @effect Updates affected icons and their matching label colors without changing selection.
 */
static void breath_show(breath_set *set, int level)
{
  for (int i = 0; i < set->count; ++i) {
    TVITEMW row = {0};
    row.mask = TVIF_IMAGE | TVIF_HANDLE;
    row.hItem = set->items[i];
    if (!SendMessageW(set->tree, TVM_GETITEMW, 0, (LPARAM)&row)) continue;
    if (row.iImage < 0 || row.iImage >= TREE_IMAGES) continue;
    if (level < 0 && row.iImage / TREE_SHAPES < TREE_ACTIVE) continue;
    row.mask = TVIF_IMAGE | TVIF_SELECTEDIMAGE | TVIF_HANDLE;
    int image = row.iImage % TREE_SHAPES + (level < 0 ? 0 : (TREE_ACTIVE + level) * TREE_SHAPES);
    if (image == row.iImage) continue;
    row.iImage = row.iSelectedImage = image;
    SendMessageW(set->tree, TVM_SETITEMW, 0, (LPARAM)&row);
  }
}

/* Restore idle shapes without erasing an incoming failure or approval color.
 * @param set breath_set* Rows of one tree.
 * @return void result No return value.
 */
static void breath_restore(breath_set *set)
{
  breath_show(set, -1);
}

/* Advance the breathing of one tree by a step.
 * @param tree HWND Tree that received the timer.
 * @return void result No return value.
 * @effect Stops the timer when the set is empty or animations are off.
 */
static void breath_step(HWND tree)
{
  breath_set *set = breath_find(tree, 0);
  if (!set || !set->count || !g_motion) {
    if (set) breath_show(set, 0);
    KillTimer(tree, BREATH_TIMER);
    return;
  }
  set->phase = (set->phase + 1) % (2 * BREATH_LEVELS);
  breath_show(set, set->phase <= BREATH_LEVELS ? set->phase : 2 * BREATH_LEVELS - set->phase);
}

/* Forget a tree's breathing rows before any of them may be deleted.
 * @param tree HWND Workspace tree.
 * @return void result No return value.
 * @effect Stops the timer. Lua sends the current set again after it rebuilds the rows.
 */
static void breath_drop(HWND tree)
{
  breath_set *set = breath_find(tree, 0);
  if (!set) return;
  KillTimer(tree, BREATH_TIMER);
  set->tree = NULL;
  set->count = 0;
}

/* Workspace tree hover, new-chat commands and synchronized activity colors.
 * @param window HWND Workspace tree.
 * @param message UINT Window message.
 * @param wparam WPARAM Standard message argument.
 * @param lparam LPARAM Client pointer position or standard argument.
 * @return LRESULT result Original tree procedure's result, or zero for a handled plus click or timer.
 * @effect Reports hover changes, clears stale tips, starts chats from the plus and steps the badge animation.
 * @ownership Releases the tree's private image list at destruction.
 */
static LRESULT CALLBACK workspace_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
  WNDPROC prior = (WNDPROC)GetPropW(window, L"YacaWorkspaceProc");
  if (!prior) return DefWindowProcW(window, message, wparam, lparam);
  int id = handle_id(window);
  if (id && (message == WM_MOUSEMOVE || message == WM_MOUSELEAVE || message == WM_MOUSEWHEEL ||
             message == WM_VSCROLL || message == WM_HSCROLL || message == TVM_DELETEITEM ||
             message == WM_SHOWWINDOW || message == WM_LBUTTONDOWN)) {
    ui_handle *h = g_handles + id;
    int serial = 0;
    if (message == WM_MOUSEMOVE) {
      TVHITTESTINFO hit = {0};
      hit.pt.x = (short)LOWORD(lparam);
      hit.pt.y = (short)HIWORD(lparam);
      TVITEMW node = {0};
      node.mask = TVIF_PARAM;
      node.hItem = TreeView_HitTest(window, &hit);
      if (node.hItem && (hit.flags & (TVHT_ONITEM | TVHT_ONITEMRIGHT | TVHT_ONITEMINDENT)) &&
          SendMessageW(window, TVM_GETITEMW, 0, (LPARAM)&node))
        serial = (int)node.lParam;
    }
    if (h->row_hot != serial) {
      if (h->tip) SendMessageW(h->tip, TTM_POP, 0, 0);
      if (serial) {
        TRACKMOUSEEVENT track = {sizeof(track), TME_LEAVE, window, 0};
        TrackMouseEvent(&track);
      }
      h->row_hot = serial;
      yaca_event_push("ui", id, "hover", serial, NULL, 0);
    }
  }
  /* The plus on the hovered folder row starts a new chat there without selecting the row. */
  if (id && message == WM_LBUTTONDOWN && !g_contrast && g_handles[id].row_action) {
    POINT at = {(short)LOWORD(lparam), (short)HIWORD(lparam)};
    RECT client;
    GetClientRect(window, &client);
    if (at.x >= client.right - scale(30)) {
      TVHITTESTINFO hit = {0};
      TVITEMW node = {0};
      hit.pt = at;
      node.mask = TVIF_PARAM;
      node.hItem = TreeView_HitTest(window, &hit);
      if (node.hItem && SendMessageW(window, TVM_GETITEMW, 0, (LPARAM)&node) &&
          (int)node.lParam == g_handles[id].row_action) {
        yaca_event_push("ui", id, "add_chat", node.lParam, NULL, 0);
        return 0;
      }
    }
  }
  if (message == WM_TIMER && wparam == BREATH_TIMER) {
    breath_step(window);
    return 0;
  }
  /* Deleting any item may delete breathing items with it, so the set is dropped and sent again. */
  if (message == TVM_DELETEITEM || message == WM_DESTROY) breath_drop(window);
  if (message == WM_DESTROY) {
    HIMAGELIST images = TreeView_SetImageList(window, NULL, TVSIL_NORMAL);
    if (images) ImageList_Destroy(images);
  }
  if (message == WM_NCDESTROY) RemovePropW(window, L"YacaWorkspaceProc");
  return CallWindowProcW(prior, window, message, wparam, lparam);
}

/* Track only the color coordinates of formatted runs, never another copy of the text.
 * @param handle ui_handle* RichEdit metadata.
 * @param run const_ui_span* Completed run in UTF-16 positions, with both color pairs.
 * @return void result On allocation failure a subsequent switch uses the default text color for this run.
 * @effect Appends or coalesces adjacent color runs with matching light and dark palettes.
 * @ownership The RichEdit handle owns the buffer until destruction.
 */
static void remember_colors(ui_handle *handle, const ui_span *run)
{
  int ruled = run->rail[0] >= 0 || run->bar[0] >= 0;
  if (run->first >= run->last || (!run->action && !run->mono && !ruled && run->color[0] < 0 && run->back[0] < 0)) return;
  if (ruled) handle->rails = 1;
  if (run->action > 0) {
    if (handle->head_count == handle->head_capacity) {
      size_t capacity = handle->head_capacity ? handle->head_capacity * 2 : 32;
      ui_head *heads = capacity > (size_t)-1 / sizeof(ui_head) ? NULL :
          (ui_head *)realloc(handle->heads, capacity * sizeof(ui_head));
      if (heads) { handle->heads = heads; handle->head_capacity = capacity; }
    }
    if (handle->head_count < handle->head_capacity &&
        (!handle->head_count || handle->heads[handle->head_count - 1].first < run->first))
      handle->heads[handle->head_count++] = (ui_head){run->first, run->action, {0}};
  }
  if (handle->used) {
    ui_span *span = &handle->spans[handle->used - 1];
    if (!span->action && !run->action && span->last == run->first && span->mono == run->mono && !memcmp(span->color, run->color, sizeof(span->color)) &&
        !memcmp(span->back, run->back, sizeof(span->back)) && !memcmp(span->rail, run->rail, sizeof(span->rail)) &&
        !memcmp(span->bar, run->bar, sizeof(span->bar))) {
      span->last = run->last;
      return;
    }
  }
  if (handle->used == handle->capacity) {
    size_t capacity = handle->capacity ? handle->capacity * 2 : 64;
    ui_span *spans;
    if (capacity > (size_t)-1 / sizeof(ui_span)) return;
    spans = (ui_span *)realloc(handle->spans, capacity * sizeof(ui_span));
    if (!spans) return;
    handle->spans = spans;
    handle->capacity = capacity;
  }
  handle->spans[handle->used++] = *run;
}

/* Attach a right-aligned time to the speaker line that starts at a position.
 * @param handle ui_handle* Transcript with recorded speaker starts.
 * @param first LONG UTF-16 position of the speaker label.
 * @param text const_char* UTF-8 time, at most 23 UTF-16 units are kept.
 * @return void result No return value.
 * @effect Stores the time on the newest matching speaker start and marks the view for painting.
 */
static void set_stamp(ui_handle *handle, LONG first, const char *text)
{
  for (size_t i = handle->head_count; i > 0; --i) {
    ui_head *head = handle->heads + i - 1;
    if (head->first < first) return;
    if (head->first == first) {
      int units = MultiByteToWideChar(CP_UTF8, 0, text, -1, head->stamp, 24);
      head->stamp[units > 0 ? min(units, 24) - 1 : 0] = 0;
      handle->stamps = handle->stamps || head->stamp[0] != 0;
      return;
    }
  }
}

/* Ask the actual installed RichEdit for its optional text object model.
 * @param window HWND Application-owned RichEdit.
 * @return ITextDocument* result Reference held by the caller, or NULL when unavailable.
 * @ownership Releases the intermediate OLE object. The caller releases a returned document.
 */
static ITextDocument *rich_document(HWND window)
{
  IUnknown *ole = NULL;
  ITextDocument *doc = NULL;
  static const GUID document = {0x8cc497c0,0xa1df,0x11ce,{0x80,0x98,0,0xaa,0,0x47,0xbe,0x5d}};
  if (SendMessageW(window, EM_GETOLEINTERFACE, 0, (LPARAM)&ole) && ole) {
    ole->lpVtbl->QueryInterface(ole, &document, (void **)&doc);
    ole->lpVtbl->Release(ole);
  }
  return doc;
}

/* Update only colors, using an independent range so the user's caret never traverses the document.
 * @param handle ui_handle* Document containing stored light and dark formatting.
 * @return int result One on success. A partial or unsupported operation asks for the ordinary full recolor.
 * @effect Applies the palette while frozen. The format-only operation runs synchronously on the GUI thread.
 * @ownership Restores read-only mode before unfreezing, balances all COM references on either path.
 */
static int color_ranges(ui_handle *handle)
{
  ITextDocument *doc = rich_document(handle->window);
  if (!doc) return 0;
  LONG depth = 0;
  int frozen = SUCCEEDED(doc->lpVtbl->Freeze(doc, &depth));
  /* A read-only RichEdit accepts EM_SETCHARFORMAT but TOM rejects SetForeColor with
     E_ACCESSDENIED. Restrict write access to this frozen operation, without a message loop. */
  int readonly = (GetWindowLongW(handle->window, GWL_STYLE) & ES_READONLY) != 0;
  int unlocked = frozen && readonly && SendMessageW(handle->window, EM_SETREADONLY, FALSE, 0);
  ITextRange *range = NULL;
  int ok = frozen && (!readonly || unlocked) && SUCCEEDED(doc->lpVtbl->Range(doc, 0, 0, &range)) && range;
  for (size_t i = 0; ok && i <= handle->used; ++i) {
    const ui_span *span = i ? handle->spans + i - 1 : NULL;
    if (span && span->color[0] < 0 && span->back[0] < 0) continue;
    LONG from = span ? span->first : 0;
    LONG to = span ? span->last : 0x7fffffff;
    CHARFORMAT2W fmt = {0};
    rich_colors(&fmt, span);
    LONG fg = (fmt.dwEffects & CFE_AUTOCOLOR) ? tomAutoColor : (LONG)fmt.crTextColor;
    LONG bg = (fmt.dwEffects & CFE_AUTOBACKCOLOR) ? tomAutoColor : (LONG)fmt.crBackColor;
    ITextFont *font = NULL;
    ok = SUCCEEDED(range->lpVtbl->SetRange(range, from, to)) &&
         SUCCEEDED(range->lpVtbl->GetFont(range, &font)) && font &&
         SUCCEEDED(font->lpVtbl->SetForeColor(font, fg)) &&
         (i && bg == tomAutoColor ? 1 : SUCCEEDED(font->lpVtbl->SetBackColor(font, bg)));
    if (font) font->lpVtbl->Release(font);
  }
  if (range) range->lpVtbl->Release(range);
  if (unlocked && !SendMessageW(handle->window, EM_SETREADONLY, TRUE, 0)) {
    SendMessageW(handle->window, EM_SETOPTIONS, ECOOP_OR, ECO_READONLY);
    ok = 0;
  }
  if (frozen) doc->lpVtbl->Unfreeze(doc, &depth);
  doc->lpVtbl->Release(doc);
  return ok;
}

/* Recolor a live transcript without disturbing formatting, viewport or selection.
 * @param handle ui_handle* RichEdit and color runs in UTF-16 coordinates.
 * @param faces int Whether the configured font families also changed.
 * @return void result No return value.
 * @effect Updates background and foreground colors in place. Hidden controls stay hidden.
 */
static void recolor(ui_handle *handle, int faces)
{
  handle->theme_due = 0;
  HWND window = handle->window;
  if (handle->blocks) yaca_event_push("ui", handle_id(window), "format_blocks", 0, NULL, 0);
  CHARRANGE selection;
  POINT position = {0, 0};
  int visible = (GetWindowLongW(window, GWL_STYLE) & WS_VISIBLE) != 0;
  size_t i;
  document_message(window, EM_EXGETSEL, 0, (LPARAM)&selection);
  LONG first = remember_view(window, &position);
  if (visible) SendMessageW(window, WM_SETREDRAW, FALSE, 0);
  SendMessageW(window, EM_SETBKGNDCOLOR, 0, palette(CANVAS, COLOR_WINDOW));
  int applied = !faces && handle->used >= 8 && color_ranges(handle);
  for (i = 0; !applied && i <= handle->used; ++i) {
    CHARFORMAT2W format;
    const ui_span *span = i ? &handle->spans[i - 1] : NULL;
    CHARRANGE range = {span ? span->first : 0, span ? span->last : -1};
    ZeroMemory(&format, sizeof(format));
    format.cbSize = sizeof(format);
    rich_colors(&format, span);
    if (faces) {
      format.dwMask |= CFM_FACE;
      wcsncpy(format.szFaceName, handle->terminal || (span && span->mono) ? g_mono_face : g_logfont_ui.lfFaceName, LF_FACESIZE - 1);
    }
    document_message(window, EM_EXSETSEL, 0, (LPARAM)&range);
    SendMessageW(window, EM_SETCHARFORMAT, SCF_SELECTION, (LPARAM)&format);
  }
  if (!applied) document_message(window, EM_EXSETSEL, 0, (LPARAM)&selection);
  if (visible) SendMessageW(window, WM_SETREDRAW, TRUE, 0);
  restore_view(window, &position, first);
}

/* Keep the first visible character in view across a font-size change.
 * @param h ui_handle* RichEdit view, including the optional reader-local multiplier.
 * @param base int Effective application size percentage.
 * @return void result No return value.
 * @effect Reflows the view and restores either the user's reading anchor or the live conversation end.
 */
static void zoom_view(ui_handle *h, int base)
{
  HWND window = h->window;
  LONG first = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
  LONG at = (LONG)SendMessageW(window, EM_LINEINDEX, first, 0);
  CHARRANGE range;
  document_message(window, EM_EXGETSEL, 0, (LPARAM)&range);
  int zoom = h->magnification ? MulDiv(base, h->magnification, 100) : base;
  SendMessageW(window, EM_SETZOOM, zoom, 100);
  if (h->chat && !h->paused && range.cpMin == range.cpMax) {
    SendMessageW(window, WM_VSCROLL, SB_BOTTOM, 0);
  } else if (at >= 0) {
    LONG line = (LONG)document_message(window, EM_EXLINEFROMCHAR, 0, at);
    LONG now = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
    if (line >= 0 && line != now) { SendMessageW(window, EM_LINESCROLL, 0, line - now); if (line > now) clamp_end(window); }
  }
}

/* Lua: ui_theme(dark, contrast, scale, animate) applies display preferences to existing and future windows.
 * @param L lua_State* Dark, contrast, text zoom and application animation preferences.
 * @return int result Effective dark mode and whether animation is currently allowed.
 * @effect Recolors open windows, including streamed replies and approval dialogs.
 */
static int l_ui_theme(lua_State *L)
{
  int index;
  HIGHCONTRASTW accessibility = {0};
  accessibility.cbSize = sizeof(accessibility);
  int old_contrast = g_contrast;
  if (SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(accessibility), &accessibility, 0))
    g_contrast = (accessibility.dwFlags & HCF_HIGHCONTRASTON) != 0;
  int dark = lua_toboolean(L, 1) && !g_contrast;
  int contrast = lua_toboolean(L, 2);
  int zoom = (int)luaL_optinteger(L, 3, 100);
  int sans = lua_isnoneornil(L, 5) || lua_toboolean(L, 5);
  int mono = lua_isnoneornil(L, 6) || lua_toboolean(L, 6);
  if (sans != prefer_sans || mono != prefer_mono) {
    prefer_sans = sans;
    prefer_mono = mono;
    refresh_metrics(g_dpi);
  }
  int prior_motion = g_motion;
  ANIMATIONINFO motion = { sizeof(motion), 1 };
  int local = SystemParametersInfoW(SPI_GETANIMATION, sizeof(motion), &motion, 0) && motion.iMinAnimate;
  g_remote = !!GetSystemMetrics(SM_REMOTESESSION);
  g_motion = yaca_motion_allowed(lua_isnoneornil(L, 4) || lua_toboolean(L, 4),
                                  g_contrast || contrast, g_remote, local);
  if (prior_motion != g_motion) {
    gaze_root = NULL;
    for (size_t i = 0; i < sizeof(g_breath) / sizeof(g_breath[0]); ++i) {
      breath_set *set = &g_breath[i];
      if (!set->tree || !set->count) continue;
      if (g_motion) SetTimer(set->tree, BREATH_TIMER, 160, NULL);
      else breath_step(set->tree);
    }
  }
  yaca_fx_enable(g_motion);
  int recoloring = g_dark != dark || g_strong_contrast != contrast || old_contrast != g_contrast;
  int resizing = g_text_scale != zoom;
  if (recoloring || resizing) {
    g_dark = dark;
    g_strong_contrast = contrast;
    g_text_scale = zoom;
    for (index = UI_FIRST_ID; index < UI_MAX_HANDLES; ++index) {
      ui_handle *handle = &g_handles[index];
      if (!handle->window) continue;
      if (!recoloring && handle->kind != UI_RICH) continue;
      if (handle->kind == UI_WINDOW || handle->kind == UI_DIALOG) caption_theme(handle->window);
      if (handle->kind == UI_WINDOW) style_menu(handle->window);
      if (old_contrast != g_contrast) {
        if (handle->kind == UI_BUTTON && handle->standard)
          SendMessageW(handle->window, BM_SETSTYLE, g_contrast ? BS_PUSHBUTTON : BS_OWNERDRAW, FALSE);
        if (handle->kind == UI_CHECK) {
          WNDPROC saved = (WNDPROC)GetPropW(handle->window, L"YacaChoiceProc");
          if (g_contrast && saved) {
            SetWindowLongPtrW(handle->window, GWLP_WNDPROC, (LONG_PTR)saved);
            RemovePropW(handle->window, L"YacaChoiceProc");
          } else if (!g_contrast && !saved) {
            WNDPROC previous = (WNDPROC)GetWindowLongPtrW(handle->window, GWLP_WNDPROC);
            if (SetPropW(handle->window, L"YacaChoiceProc", (HANDLE)previous))
              SetWindowLongPtrW(handle->window, GWLP_WNDPROC, (LONG_PTR)choice_proc);
          }
        }
      }
      if (recoloring) scrollbar_theme(handle->window, handle->kind);
      if (handle->kind == UI_RICH) {
        if (recoloring && (handle->code || handle->terminal)) yaca_event_push("ui", index, "restyle", 0, NULL, 0);
        else if (recoloring) {
          if (IsWindowVisible(handle->window)) recolor(handle, handle->theme_due == 2);
          else if (!handle->theme_due) handle->theme_due = 1;
        }
        if (resizing) zoom_view(handle, g_text_scale);
      }
      if (handle->kind == UI_TREE) {
        TreeView_SetBkColor(handle->window, palette(CANVAS, COLOR_WINDOW));
        TreeView_SetTextColor(handle->window, palette(INK, COLOR_WINDOWTEXT));
        TreeView_SetLineColor(handle->window, palette(GRAY50, COLOR_GRAYTEXT));
        if (GetPropW(handle->window, L"YacaWorkspaceProc")) workspace_icons(handle->window);
      }
      InvalidateRect(handle->window, NULL, TRUE);
    }
  }
  lua_pushboolean(L, g_dark);
  lua_pushboolean(L, g_motion);
  return 2;
}

/* Lua: ui_create(kind, parent_id, options) creates a hidden top-level window or a visible child.
 * @param L lua_State* Lua state holding the kind name, parent id (0 for none) and options table.
 * @return int result 1 value: the new handle id.
 * @effect Registers the window, creates native controls and installs any required subclass.
 * @ownership The parent owns child windows. Destroy top-level windows with ui_destroy.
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
  else if (strcmp(kind_name, "page") == 0) kind = UI_PAGE;
  else if (strcmp(kind_name, "form") == 0) kind = UI_FORM;
  else if (strcmp(kind_name, "button") == 0) kind = UI_BUTTON;
  else if (strcmp(kind_name, "label") == 0) kind = UI_LABEL;
  else if (strcmp(kind_name, "edit") == 0) kind = UI_EDIT;
  else if (strcmp(kind_name, "input") == 0) kind = UI_INPUT;
  else if (strcmp(kind_name, "multiline") == 0) kind = UI_MULTILINE;
  else if (strcmp(kind_name, "rich") == 0) kind = UI_RICH;
  else if (strcmp(kind_name, "combo") == 0) kind = UI_COMBO;
  else if (strcmp(kind_name, "check") == 0) kind = UI_CHECK;
  else if (strcmp(kind_name, "list") == 0) kind = UI_LIST;
  else if (strcmp(kind_name, "tree") == 0) kind = UI_TREE;
  else if (strcmp(kind_name, "book") == 0) kind = UI_BOOK;
  else if (strcmp(kind_name, "slider") == 0) kind = UI_SLIDER;
  else if (strcmp(kind_name, "stepper") == 0) kind = UI_STEPPER;
  else if (strcmp(kind_name, "gutter") == 0) kind = UI_GUTTER;
  else if (strcmp(kind_name, "logo") == 0) kind = UI_LOGO;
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
    if (kind == UI_DIALOG && option_flag(L, "resize")) style |= WS_THICKFRAME | WS_MAXIMIZEBOX;
    extended = kind == UI_DIALOG ? WS_EX_DLGMODALFRAME : 0;
    frame.right = width;
    frame.bottom = height;
    AdjustWindowRectEx(&frame, style, FALSE, extended);
    width = frame.right - frame.left;
    height = frame.bottom - frame.top;
    RECT work;
    if (!SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0)) {
      SetRect(&work, 0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN));
    }
    if (kind == UI_WINDOW || !parent) {
      width = min(width, work.right - work.left);
      height = min(height, work.bottom - work.top);
      x = work.left + (work.right - work.left - width) / 2;
      y = work.top + (work.bottom - work.top - height) / 2;
    }
    if (kind == UI_DIALOG && parent != NULL) {
      MONITORINFO monitor;
      monitor.cbSize = sizeof(monitor);
      if (GetMonitorInfoW(MonitorFromWindow(parent, MONITOR_DEFAULTTONEAREST), &monitor)) work = monitor.rcWork;
      RECT owner;
      if (style & WS_THICKFRAME) {
        width = min(width, work.right - work.left);
        height = min(height, work.bottom - work.top);
      }
      GetWindowRect(parent, &owner);
      x = owner.left + ((owner.right - owner.left) - width) / 2;
      y = owner.top + ((owner.bottom - owner.top) - height) / 2;
      x = max(work.left, min(x, work.right - width));
      y = max(work.top, min(y, work.bottom - height));
    }
    window = CreateWindowExW(extended, L"YacaWindow", text, style, x, y, width, height,
                             parent, NULL, GetModuleHandleW(NULL), NULL);
    if (window != NULL) {
      caption_theme(window);
      g_handles[id].min_width = scale(option_int(L, "min_width", 0));
      g_handles[id].min_height = scale(option_int(L, "min_height", 0));
      if (g_handles[id].min_width > 0 || g_handles[id].min_height > 0) {
        frame.left = frame.top = 0;
        frame.right = g_handles[id].min_width;
        frame.bottom = g_handles[id].min_height;
        AdjustWindowRectEx(&frame, style, FALSE, extended);
        g_handles[id].min_width = min(work.right - work.left, frame.right - frame.left);
        g_handles[id].min_height = min(work.bottom - work.top, frame.bottom - frame.top +
            (kind == UI_WINDOW ? GetSystemMetrics(SM_CYMENU) : 0));
      }
    }
    break;
  }
  case UI_PAGE:
  case UI_FORM:
    class_name = L"YacaWindow";
    style = WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS;
    /* Forms stay hidden until their children have received final coordinates. */
    extended = WS_EX_CONTROLPARENT;
    break;
  case UI_BUTTON:
    class_name = L"BUTTON";
    style |= WS_TABSTOP | BS_OWNERDRAW | WS_CLIPSIBLINGS;
    break;
  case UI_GUTTER:
  case UI_LOGO:
    class_name = L"STATIC";
    style |= SS_OWNERDRAW;
    break;
  case UI_TREE:
    class_name = WC_TREEVIEWW;
    if (option_flag(L, "workspace_tree")) style |= TVS_NOTOOLTIPS | TVS_NOHSCROLL;
    style |= WS_TABSTOP | WS_CLIPSIBLINGS | TVS_HASBUTTONS | TVS_HASLINES | TVS_LINESATROOT | TVS_SHOWSELALWAYS | TVS_DISABLEDRAGDROP;
    break;
  case UI_BOOK:
    class_name = WC_TABCONTROLW;
    style |= WS_TABSTOP | TCS_MULTILINE | TCS_RAGGEDRIGHT | WS_CLIPSIBLINGS;
    break;
  case UI_STEPPER:
    class_name = UPDOWN_CLASSW;
    style |= UDS_ARROWKEYS | UDS_NOTHOUSANDS;
    break;
  case UI_SLIDER:
    class_name = TRACKBAR_CLASSW;
    style |= WS_TABSTOP | TBS_HORZ | TBS_AUTOTICKS;
    break;
  case UI_LIST:
    class_name = L"LISTBOX";
    if (option_flag(L, "multiple")) style |= LBS_EXTENDEDSEL;
    style |= WS_TABSTOP | WS_CLIPSIBLINGS | WS_VSCROLL | LBS_NOTIFY | LBS_HASSTRINGS | LBS_OWNERDRAWFIXED | LBS_NOINTEGRALHEIGHT;
    break;
  case UI_LABEL:
    class_name = L"STATIC";
    style |= (option_flag(L, "right") ? SS_RIGHT : option_flag(L, "center") ? SS_CENTER : SS_LEFT)
             | SS_NOPREFIX | (option_flag(L, "ellipsis") ? SS_PATHELLIPSIS : option_flag(L, "end_ellipsis") ? SS_ENDELLIPSIS : 0);
    break;
  case UI_EDIT:
    class_name = L"EDIT";
    style |= WS_TABSTOP | ES_AUTOHSCROLL | (option_flag(L, "password") ? ES_PASSWORD : 0)
             | (option_flag(L, "readonly") ? ES_READONLY : 0);
    break;
  case UI_INPUT:
  case UI_MULTILINE:
    class_name = L"EDIT";
    style |= WS_TABSTOP | WS_VSCROLL | ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN
             | (option_flag(L, "readonly") ? ES_READONLY : 0);
    break;
  case UI_RICH:
    class_name = g_rich_class;
    style |= WS_CLIPSIBLINGS | WS_TABSTOP | WS_VSCROLL | ES_MULTILINE | ES_AUTOVSCROLL | ES_NOHIDESEL;
    if (!option_flag(L, "terminal"))
      style |= WS_HSCROLL | (option_flag(L, "code") ? ES_AUTOHSCROLL | (option_flag(L, "readonly") ? ES_READONLY : 0)
                                                     : ES_READONLY);
    break;
  case UI_COMBO:
    class_name = L"COMBOBOX";
    style |= WS_TABSTOP | WS_VSCROLL | CBS_DROPDOWNLIST | CBS_HASSTRINGS | CBS_OWNERDRAWFIXED;
    break;
  case UI_CHECK:
    class_name = L"BUTTON";
    style |= WS_TABSTOP | (option_flag(L, "radio") ? BS_AUTORADIOBUTTON : BS_AUTOCHECKBOX);
    if (option_flag(L, "first")) style |= WS_GROUP;
    break;
  default:
    break;
  }
  if (class_name != NULL) {
    /* The welcome lists and shortcut tiles sit below the command list. Their own
       WM_PAINT must respect its bounds even when an animated page invalidates them. */
    if (parent && g_handles[parent_id].kind == UI_PAGE) style |= WS_CLIPSIBLINGS;
    window = CreateWindowExW(extended, class_name, text, style, 0, 0,
                             kind == UI_COMBO ? 100 : 10, kind == UI_COMBO ? scale(200) : 10,
                             parent, (HMENU)(INT_PTR)id, GetModuleHandleW(NULL), NULL);
  }
  free(text);
  if (window == NULL) return luaL_error(L, "cannot create %s (Windows error %d)", kind_name, (int)GetLastError());
  g_handles[id].window = window;
  g_handles[id].parent = parent_id;
  g_handles[id].kind = kind;
  if (kind == UI_WINDOW) yaca_fx_owner(window);
  if (g_dark && !g_contrast) scrollbar_theme(window, kind);
  g_handles[id].radio = kind == UI_CHECK && option_flag(L, "radio");
  g_handles[id].pose.mouth = g_handles[id].pose.companion = 1;
  g_handles[id].rail = option_flag(L, "rail");
  g_handles[id].approval = kind == UI_PAGE && option_flag(L, "approval");
  g_handles[id].muted = option_flag(L, "muted");
  g_handles[id].danger = option_flag(L, "danger");
  if (kind == UI_BUTTON) {
    g_handles[id].tab = option_int(L, "tab", 0);
    g_handles[id].context = option_flag(L, "context");
    int peer = option_int(L, "peer", 0);
    if (peer >= UI_FIRST_ID && peer < UI_MAX_HANDLES && g_handles[peer].tab == 1) {
      g_handles[id].peer = peer;
      g_handles[peer].peer = id;
    }
    g_handles[id].segment = option_flag(L, "section") ? 2 : option_flag(L, "segment");
    g_handles[id].secondary = option_flag(L, "secondary");
    g_handles[id].tile = option_flag(L, "tile");
    g_handles[id].primary = option_flag(L, "primary");
    g_handles[id].flat = option_flag(L, "flat");
    g_handles[id].align_left = option_flag(L, "left");
    if (lua_istable(L, 3)) {
      lua_getfield(L, 3, "symbol");
      if (lua_isstring(L, -1)) strncpy(g_handles[id].symbol, lua_tostring(L, -1), sizeof(g_handles[id].symbol) - 1);
      lua_pop(L, 1);
      lua_getfield(L, 3, "detail");
      if (lua_isstring(L, -1)) g_handles[id].detail = yaca_check_wide(L, -1);
      lua_pop(L, 1);
    }
    g_button_proc = (WNDPROC)GetWindowLongPtrW(window, GWLP_WNDPROC);
    ui_handle *button = g_handles + id;
    button->standard = !button->tab && !button->segment && !button->symbol[0] && !button->flat &&
        !button->tile && !button->primary && !button->secondary && !button->danger && !button->rail;
    if (button->standard && g_contrast) SendMessageW(window, BM_SETSTYLE, BS_PUSHBUTTON, FALSE);
    if (!g_shield && !strcmp(g_handles[id].symbol, "uac")) g_shield = load_shield();
    SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)button_proc);
  }
  HFONT font = option_flag(L, "mono") ? g_font_mono : option_flag(L, "heading") ? g_font_heading :
               option_flag(L, "title") ? g_font_title : option_flag(L, "strong") ? g_font_strong :
               option_flag(L, "small") ? g_font_small : g_font_ui;
  SendMessageW(window, WM_SETFONT, (WPARAM)(font ? font : g_font_ui), TRUE);
  if (kind == UI_STEPPER) {
    int buddy = option_int(L, "buddy", 0);
    if (buddy >= UI_FIRST_ID && buddy < UI_MAX_HANDLES && g_handles[buddy].kind == UI_EDIT &&
        g_handles[buddy].parent == parent_id) {
      SendMessageW(window, UDM_SETRANGE32, (WPARAM)-10000000, 10000000);
      SendMessageW(window, UDM_SETBUDDY, (WPARAM)g_handles[buddy].window, 0);
      if (SetPropW(window, L"YacaStepProc", (HANDLE)GetWindowLongPtrW(window, GWLP_WNDPROC)))
        SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)stepper_proc);
    }
  }
  if (kind == UI_GUTTER) {
    int buddy = option_int(L, "buddy", 0);
    if (buddy >= UI_FIRST_ID && buddy < UI_MAX_HANDLES && g_handles[buddy].code &&
        g_handles[buddy].parent == parent_id && !g_handles[buddy].peer) {
      HWND edit = g_handles[buddy].window;
      if (SetPropW(edit, L"YacaSourceProc", (HANDLE)GetWindowLongPtrW(edit, GWLP_WNDPROC))) {
        g_handles[buddy].peer = id;
        g_handles[id].peer = buddy;
        SetWindowLongPtrW(edit, GWLP_WNDPROC, (LONG_PTR)source_proc);
      }
    }
  }
  if (kind == UI_SLIDER) {
    if (SetPropW(window, L"YacaScaleProc", (HANDLE)GetWindowLongPtrW(window, GWLP_WNDPROC)))
      SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)scale_proc);
    SendMessageW(window, TBM_SETRANGE, FALSE, MAKELPARAM(option_int(L, "min", 80), option_int(L, "max", 150)));
    SendMessageW(window, TBM_SETTICFREQ, option_int(L, "tick", 10), 0);
    SendMessageW(window, TBM_SETPAGESIZE, 0, option_int(L, "step", 5));
    SendMessageW(window, TBM_SETPOS, TRUE, option_int(L, "value", 100));
    g_handles[id].reset_value = option_int(L, "default", 100);
  }
  if (kind == UI_BOOK) {
    SendMessageW(window, CCM_SETUNICODEFORMAT, TRUE, 0);
    TabCtrl_SetMinTabWidth(window, scale(44));
    TabCtrl_SetPadding(window, scale(10), scale(6));
    g_book_proc = (WNDPROC)GetWindowLongPtrW(window, GWLP_WNDPROC);
    SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)book_proc);
  }
  if (kind == UI_TREE) {
    SendMessageW(window, CCM_SETUNICODEFORMAT, TRUE, 0);
    TreeView_SetBkColor(window, palette(CANVAS, COLOR_WINDOW));
    TreeView_SetTextColor(window, palette(INK, COLOR_WINDOWTEXT));
    TreeView_SetLineColor(window, palette(GRAY50, COLOR_GRAYTEXT));
    /* Probe TVS_EX_DOUBLEBUFFER at runtime. Classic controls ignore the optional
     * style message and retain their own paint path. No new entry point is linked. */
    SendMessageW(window, TV_FIRST + 44, 0x0004, 0x0004);
    TreeView_SetItemHeight(window, scale(24));
    TreeView_SetIndent(window, scale(17));
    if (option_flag(L, "workspace_tree") &&
        SetPropW(window, L"YacaWorkspaceProc", (HANDLE)GetWindowLongPtrW(window, GWLP_WNDPROC))) {
      SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)workspace_proc);
      workspace_icons(window);
    }
  }
  if (kind == UI_LIST) {
    g_handles[id].density = option_int(L, "row_height", 0);
    g_handles[id].reorder = option_flag(L, "reorder");
    g_handles[id].keycaps = option_flag(L, "keycaps");
    g_handles[id].clearable = option_flag(L, "clearable");
    g_handles[id].history = option_flag(L, "history");
    g_handles[id].pinned = g_handles[id].history && option_flag(L, "pinned");
    SendMessageW(window, LB_SETITEMHEIGHT, 0, scale(g_handles[id].density ? g_handles[id].density :
        g_handles[id].reorder ? 40 : g_handles[id].history ? 64 : 46));
    if (g_handles[id].reorder) {
      WNDPROC original = (WNDPROC)GetWindowLongPtrW(window, GWLP_WNDPROC);
      if (SetPropW(window, L"YacaOrderProc", (HANDLE)original))
        SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)order_proc);
    } else if (g_handles[id].history) {
      WNDPROC original = (WNDPROC)GetWindowLongPtrW(window, GWLP_WNDPROC);
      if (SetPropW(window, L"YacaHistoryProc", (HANDLE)original))
        SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)history_proc);
    } else {
      WNDPROC original = (WNDPROC)GetWindowLongPtrW(window, GWLP_WNDPROC);
      if (SetPropW(window, L"YacaRowsProc", (HANDLE)original))
        SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)rows_proc);
    }
  }
  if (kind == UI_COMBO) {
    SendMessageW(window, CB_SETITEMHEIGHT, (WPARAM)-1, scale(28));
    /* Probe the v6 minimum row count before reducing the default 30-row
     * popup. Older controls continue to use the placement height. */
    if (SendMessageW(window, 0x1702 /* CB_GETMINVISIBLE */, 0, 0) > 0)
      SendMessageW(window, 0x1701 /* CB_SETMINVISIBLE */, 9, 0);
  }
  if (kind == UI_COMBO || (!g_contrast && kind == UI_CHECK)) {
    WNDPROC previous = (WNDPROC)GetWindowLongPtrW(window, GWLP_WNDPROC);
    if (SetPropW(window, L"YacaChoiceProc", (HANDLE)previous))
      SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)choice_proc);
  }
  if (kind == UI_INPUT) {
    g_handles[id].chat = option_flag(L, "images");
    if (g_handles[id].chat) DragAcceptFiles(window, TRUE);
    g_edit_proc = (WNDPROC)GetWindowLongPtrW(window, GWLP_WNDPROC);
    SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)input_proc);
  }
  if (kind == UI_INPUT || kind == UI_MULTILINE || kind == UI_EDIT) {
    SendMessageW(window, EM_SETLIMITTEXT, kind == UI_EDIT ? 4096 : 0x7ffffffe, 0);
  }
  if (kind == UI_RICH) {
    CHARFORMAT2W format;
    g_handles[id].code = option_flag(L, "code");
    g_handles[id].terminal = option_flag(L, "terminal");
    if (g_handles[id].terminal) SendMessageW(window, EM_SETEVENTMASK, 0, ENM_PROTECTED | ENM_CHANGE);
    if (g_handles[id].code) {
      SendMessageW(window, EM_SETEVENTMASK, 0, ENM_CHANGE);
      SendMessageW(window, EM_SETUNDOLIMIT, 200, 0);
    }
    if (!g_handles[id].code) {
      SendMessageW(window, EM_SETTARGETDEVICE, 0, 0);
      SendMessageW(window, EM_SETUNDOLIMIT, 0, 0);
      g_handles[id].chat = option_flag(L, "chat");
      g_handles[id].chapter_check = option_int(L, "chapter_check", 0);
      g_transcript_proc = (WNDPROC)GetWindowLongPtrW(window, GWLP_WNDPROC);
      SetWindowLongPtrW(window, GWLP_WNDPROC, (LONG_PTR)transcript_proc);
    }
    document_message(window, EM_EXLIMITTEXT, 0, g_handles[id].terminal ? 524288 : g_handles[id].code ? 2097152 : 0x7ffffffe);
    SendMessageW(window, EM_SETBKGNDCOLOR, 0, (LPARAM)palette(CANVAS, COLOR_WINDOW));
    SendMessageW(window, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN,
                 MAKELONG(scale(g_handles[id].chat ? RAIL_GUTTER : 3), scale(3)));
    memset(&format, 0, sizeof(format));
    format.cbSize = sizeof(format);
    format.dwMask = CFM_FACE | CFM_SIZE | CFM_CHARSET;
    format.bCharSet = DEFAULT_CHARSET;
    format.yHeight = MulDiv(g_logfont_ui.lfHeight < 0 ? -g_logfont_ui.lfHeight : g_logfont_ui.lfHeight, 1440, g_dpi);
    wcsncpy(format.szFaceName, g_logfont_ui.lfFaceName, LF_FACESIZE - 1);
    SendMessageW(window, EM_SETCHARFORMAT, SCF_ALL, (LPARAM)&format);
    if (g_text_scale != 100) SendMessageW(window, EM_SETZOOM, g_text_scale, 100);
  }
  if (kind == UI_FORM) {
    ui_handle *page = &g_handles[parent_id];
    page->form = window;
    page->flag = option_flag(L, "resize");
    page->min_width = page->flag ? scale(option_int(L, "min_width", 0)) : scale(option_int(L, "width", 580));
    page->min_height = page->flag ? scale(option_int(L, "min_height", 0)) : scale(option_int(L, "height", 480));
    fit_form(page);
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
  if (handle->kind == UI_WINDOW) yaca_surface_reset();
  int index, provider_sheet = 0;
  for (index = UI_FIRST_ID; index < UI_MAX_HANDLES; index++) {
    HWND candidate = g_handles[index].window;
    if (candidate != NULL && (candidate == window || IsChild(window, candidate))) {
      if (candidate == g_resizing_frame) g_resizing_frame = NULL;
      if (drag_layer && drag_count && drag_tabs[drag_source].id == index) finish_strip();
      yaca_fx_cancel(candidate, 0);
      if (g_handles[index].kind == UI_WINDOW) yaca_fx_owner(NULL);
      retired[index] = 1;
      if (g_handles[index].peer) g_handles[g_handles[index].peer].peer = 0;
      if (g_handles[index].tip && IsWindow(g_handles[index].tip)) {
        if (g_handles[index].kind == UI_WINDOW || g_handles[index].kind == UI_DIALOG) {
          if (quiet_tip == g_handles[index].tip) quiet_tip = NULL;
          DestroyWindow(g_handles[index].tip);
        } else {
          TOOLINFOW tool = {0};
          tool.cbSize = TTTOOLINFOW_V2_SIZE;
          tool.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
          tool.hwnd = GetParent(candidate);
          tool.uId = (UINT_PTR)candidate;
          SendMessageW(g_handles[index].tip, TTM_DELTOOLW, 0, (LPARAM)&tool);
        }
      }
      free(g_handles[index].hint);
      if (!strcmp(g_handles[index].symbol, "provider")) provider_sheet = 1;
      free(g_handles[index].detail);
      free(g_handles[index].groups);
      free(g_handles[index].figures);
      if (g_handles[index].picture) DeleteObject(g_handles[index].picture);
      if (g_handles[index].kind == UI_LOGO) yaca_release_mark();
      free(g_handles[index].spans);
      free(g_handles[index].heads);
      free(g_handles[index].codes);
      if (g_handles[index].above) release_above(g_handles[index].above);
      memset(&g_handles[index], 0, sizeof(ui_handle));
    }
  }
  DestroyWindow(window);
  if (provider_sheet) release_provider_icons();
  yaca_discard_ui_events(retired, UI_MAX_HANDLES);
  return 0;
}

/* Publish a bounded batch, resetting stale geometry if the window manager rejects a move.
 * @param group layout_scope* Live synchronous layout scope.
 * @return void result No return value.
 * @effect Moves only siblings under the matching native parent and empties the batch.
 */
static void commit_layout(layout_scope *group)
{
  if (!yaca_place_siblings(group->moves, group->count)) {
    for (int i = 0; i < group->count; ++i) {
      int id = handle_id(group->moves[i].child);
      if (id) g_handles[id].placed = 0;
    }
  }
  group->count = 0;
}

/* Lua: ui_layout(parent, function, ...) computes one tree level and commits its changed children.
 * @param L lua_State* Registered parent id, non-yielding callback and its arguments.
 * @return int result Number of values returned by the callback.
 * @effect Nested scopes restore the outer batch even if the callback fails.
 * @error Re-raises the original Lua error after restoring the native scope.
 */
static int l_ui_layout(lua_State *L)
{
  check_handle(L, 1);
  luaL_checktype(L, 2, LUA_TFUNCTION);
  layout_scope scope;
  scope.parent = (int)lua_tointeger(L, 1);
  scope.count = 0;
  layout_scope *previous = g_arranging;
  g_arranging = &scope;
  int result = lua_pcall(L, lua_gettop(L) - 2, LUA_MULTRET, 0);
  g_arranging = previous;
  commit_layout(&scope);
  if (result != LUA_OK) return lua_error(L);
  return lua_gettop(L) - 1;
}

/* Apply requested outer bounds while keeping the drawn edit frame and its text inset in sync.
 * @param handle ui_handle* Live control.
 * @param box RECT Final outer bounds, in parent client pixels.
 * @return void result No return value.
 * @effect Caches the requested dimensions, including combo drop height, and queues changed siblings.
 */
static void place_control(ui_handle *handle, RECT box)
{
  if (handle->placed && EqualRect(&box, &handle->requested)) return;
  int fresh = g_handles[handle->parent].kind == UI_FORM && handle->kind != UI_PAGE &&
              handle->kind != UI_RICH && (!handle->placed || handle->requested.left != box.left ||
              handle->requested.top != box.top);
  /* A narrowed RichEdit reflows its text but can retain a clipped glyph in its
     three-pixel right margin if Windows copies the old client surface. */
  if (handle->placed && handle->kind == UI_RICH &&
      handle->requested.right - handle->requested.left > box.right - box.left) fresh = 1;
  if (handle->placed && (handle->kind == UI_LIST || handle->kind == UI_LABEL ||
      handle->kind == UI_BUTTON || handle->kind == UI_LOGO || handle->kind == UI_COMBO ||
      handle->kind == UI_CHECK || handle->kind == UI_STEPPER || handle->kind == UI_SLIDER) &&
      (handle->requested.right - handle->requested.left != box.right - box.left ||
       handle->requested.bottom - handle->requested.top != box.bottom - box.top)) fresh = 1;
  handle->requested = box;
  handle->placed = 1;
  int x = box.left, y = box.top, width = box.right - x, height = box.bottom - y;
  if (handle->kind == UI_EDIT || handle->kind == UI_MULTILINE ||
      (handle->kind == UI_INPUT && g_handles[handle->parent].kind == UI_DIALOG)) {
    int padding = handle->kind == UI_EDIT ? max(0, (height - scale(20)) / 2) : scale(8);
    HWND parent = g_handles[handle->parent].window;
    if (parent && !IsRectEmpty(&handle->field)) InvalidateRect(parent, &handle->field, TRUE);
    SetRect(&handle->field, x, y, x + width, y + height);
    if (parent) InvalidateRect(parent, &handle->field, TRUE);
    x += scale(7);
    y += padding;
    width -= scale(14);
    height -= padding * 2;
  }
  yaca_placement move = { handle->window, x, y, max(1, width), max(1, height), fresh, 0, 0 };
  if (g_arranging && g_arranging->parent == handle->parent) {
    /* A visibility change queued earlier in this pass travels with the move. */
    for (int i = 0; i < g_arranging->count; ++i) {
      if (g_arranging->moves[i].child == handle->window) {
        move.visible = g_arranging->moves[i].visible;
        g_arranging->moves[i] = move;
        return;
      }
    }
    if (g_arranging->count == 128) commit_layout(g_arranging);
    g_arranging->moves[g_arranging->count++] = move;
  } else if (!yaca_place_siblings(&move, 1)) handle->placed = 0;
}

/* Rescale all controls on a monitor transition, including hidden settings forms and tooltips.
 * @param dpi int New physical DPI, or current DPI when the user changes a font preference.
 * @return void result No return value.
 * @effect Preserves control identities, content and focus. Queues layout only after all metrics agree.
 * @ownership Retires the old font generation after replacing every borrowed font.
 */
static void refresh_metrics(int dpi)
{
  int old = g_dpi;
  HFONT before[] = {g_font_ui, g_font_small, g_font_strong, g_font_heading, g_font_title, g_font_mono};
  g_dpi = dpi;
  create_fonts();
  HFONT after[] = {g_font_ui, g_font_small, g_font_strong, g_font_heading, g_font_title, g_font_mono};
  yaca_surface_reset();
  release_provider_icons();
  for (int i = UI_FIRST_ID; i < UI_MAX_HANDLES; ++i) {
    ui_handle *h = g_handles + i;
    HWND window = h->window;
    if (!window) continue;
    HFONT current = (HFONT)SendMessageW(window, WM_GETFONT, 0, 0);
    if (h->kind == UI_WINDOW) style_menu(window);
    if (h->kind != UI_RICH) {
      for (int j = 0; j < 6; ++j) {
        if (current && current == before[j]) {
          SendMessageW(window, WM_SETFONT, (WPARAM)after[j], FALSE);
          break;
        }
      }
    } else if (h->code || h->terminal) yaca_event_push("ui", i, "restyle", 0, NULL, 0);
    else if (IsWindowVisible(window)) recolor(h, 1);
    else h->theme_due = 2;
    if (dpi != old) {
      h->min_width = MulDiv(h->min_width, dpi, old);
      h->min_height = MulDiv(h->min_height, dpi, old);
      if (h->kind == UI_TREE) {
        TreeView_SetItemHeight(window, scale(24));
        TreeView_SetIndent(window, scale(17));
        if (GetPropW(window, L"YacaWorkspaceProc")) workspace_icons(window);
      } else if (h->kind == UI_COMBO) {
        SendMessageW(window, CB_SETITEMHEIGHT, (WPARAM)-1, scale(28));
        SendMessageW(window, CB_SETITEMHEIGHT, 0, scale(30));
      } else if (h->kind == UI_LIST) {
        SendMessageW(window, LB_SETITEMHEIGHT, 0, scale(h->density ? h->density : h->reorder ? 40 : h->history ? 64 : 46));
      } else if (h->kind == UI_BOOK) {
        TabCtrl_SetMinTabWidth(window, scale(44));
        TabCtrl_SetPadding(window, scale(10), scale(6));
      }
      if (h->placed) {
        RECT box = h->requested;
        RECT next = { MulDiv(box.left, dpi, old), MulDiv(box.top, dpi, old),
                      MulDiv(box.right, dpi, old), MulDiv(box.bottom, dpi, old) };
        h->placed = 0;
        place_control(h, next);
      }
    }
    if (h->kind == UI_WINDOW || h->kind == UI_PAGE || h->kind == UI_FORM || h->kind == UI_DIALOG)
      yaca_event_push("ui", i, "resize", 0, NULL, 0);
    InvalidateRect(window, NULL, TRUE);
  }
  for (int i = 0; i < 6; ++i) if (before[i]) DeleteObject(before[i]);
}

/* Lua: ui_move(id, x, y, width, height, logical) positions a control using shared scale-rounded edges.
 * @param L lua_State* Handle id, four coordinates and optional logical-unit flag.
 * @return int result No values.
 * @effect Moves immediately or participates in the parent layout scope.
 * @error Rejects stale handles and non-integer dimensions.
 */
static int l_ui_move(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  int x = (int)luaL_checkinteger(L, 2), y = (int)luaL_checkinteger(L, 3);
  int width = (int)luaL_checkinteger(L, 4), height = (int)luaL_checkinteger(L, 5);
  RECT box = { x, y, x + width, y + height };
  if (lua_toboolean(L, 6)) {
    box.left = scale(box.left);
    box.top = scale(box.top);
    box.right = scale(box.right);
    box.bottom = scale(box.bottom);
  }
  place_control(handle, box);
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
  if (handle->kind == UI_WINDOW || handle->kind == UI_DIALOG || handle->kind == UI_PAGE || handle->kind == UI_FORM) GetClientRect(handle->window, &rect);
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
 * @param L lua_State* Handle, optional UTF-8 text and optional "start" for a draft to review from its first line.
 * @return int result 0 values when setting, 1 value (the text) when reading.
 * @effect Changes the window text when setting.
 * @error Raises for an invalid handle, invalid Win32 text or failure to allocate the read buffer.
 */
static int l_ui_text(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  if (!lua_isnoneornil(L, 2)) {
    WCHAR *text = yaca_check_wide(L, 2);
    if (handle->kind == UI_LABEL || handle->kind == UI_BUTTON || handle->kind == UI_CHECK || handle->kind == UI_WINDOW) {
      WCHAR previous[512] = {0};
      if (wcslen(text) < 511 && GetWindowTextW(handle->window, previous, 512) < 511 &&
          !wcscmp(previous, text)) { free(text); return 0; }
    }
    SetWindowTextW(handle->window, text);
    if (handle->kind == UI_INPUT) {
      int start = lua_type(L, 3) == LUA_TSTRING && !strcmp(lua_tostring(L, 3), "start");
      int caret = start ? 0 : GetWindowTextLengthW(handle->window);
      SendMessageW(handle->window, EM_SETSEL, caret, caret);
      /* Older EDIT controls can acknowledge EM_SCROLLCARET without moving after WM_SETTEXT. */
      SendMessageW(handle->window, WM_VSCROLL, start || !caret ? SB_TOP : SB_BOTTOM, 0);
    }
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

/* Report the number of free control slots before a tab reserves its controls.
 * @param L lua_State* Lua state receiving the count.
 * @return int result One integer, excluding reserved low control identifiers.
 */
static int l_ui_available(lua_State *L)
{
  int free_slots = 0;
  for (int id = UI_FIRST_ID; id < UI_MAX_HANDLES; ++id)
    if (!g_handles[id].window) ++free_slots;
  lua_pushinteger(L, free_slots);
  return 1;
}

/* Measure a strip caption or inline text at the current desktop DPI.
 * @param L lua_State* Native tab button, label or text link id.
 * @return int result Width in 96-DPI units excluding padding, icon and close button.
 * @effect Selects the strong face for tabs and the ordinary UI face for inline text.
 * @ownership Restores the original font and releases the borrowed DC before returning.
 * @error Raises for an invalid control handle.
 */
static int l_ui_caption_width(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  HWND window = handle->window;
  WCHAR text[512];
  int length = GetWindowTextW(window, text, 512);
  SIZE size = {0, 0};
  HDC dc = GetDC(window);
  if (dc) {
    HGDIOBJ old = SelectObject(dc, handle->tab == 1 ? g_font_strong : g_font_ui);
    GetTextExtentPoint32W(dc, text, length, &size);
    if (old) SelectObject(dc, old);
    ReleaseDC(window, dc);
  }
  lua_pushinteger(L, MulDiv(size.cx, 96, g_dpi));
  return 1;
}

/* Lua: ui_tab(id, selected, symbol, attention) updates one persistent strip button.
 * @param L lua_State* Button handle, selection state, icon key and attention state.
 * @return int result No values.
 * @effect Changes only the tab face and its status mark.
 * @error Raises on an invalid button or symbol string.
 */
static int l_ui_tab(lua_State *L)
{
  ui_handle *button = check_handle(L, 1);
  if (button->tab == 1 && button->primary != lua_toboolean(L, 2)) {
    if (button->primary) yaca_fx_cancel(button->window, YACA_SELECT);
    else yaca_fx_start(button->window, YACA_SELECT, 0, 256, 150, 0,
                       button->peer ? g_handles[button->peer].window : NULL, NULL);
  }
  button->primary = lua_toboolean(L, 2);
  const char *symbol = luaL_checkstring(L, 3);
  snprintf(button->symbol, sizeof(button->symbol), "%s", symbol);
  button->danger = lua_toboolean(L, 4);
  InvalidateRect(button->window, NULL, FALSE);
  return 0;
}

/* Lua: ui_focus_id() reports the focused control for restoration when a tab is revisited.
 * @param L lua_State* Active main state.
 * @return int result One registered control id or zero outside yaca.
 */
static int l_ui_focus_id(lua_State *L)
{
  lua_pushinteger(L, handle_id(GetFocus()));
  return 1;
}

/* Lua: ui_gutter_base(id, base) numbers a line gutter from base + 1, for a page of a larger document.
 * @param L lua_State* Gutter handle and the count of lines before the page.
 * @return int result No values.
 * @effect Repaints the gutter.
 * @error Raises for an invalid window or a negative base.
 */
static int l_ui_gutter_base(lua_State *L)
{
  ui_handle *gutter = check_handle(L, 1);
  lua_Integer base = luaL_checkinteger(L, 2);
  luaL_argcheck(L, base >= 0 && base < 0x7fffffff, 2, "base");
  gutter->line_base = (int)base;
  InvalidateRect(gutter->window, NULL, FALSE);
  return 0;
}

/* Lua: ui_segment(id, active) sets the selected member of the mode strip.
 * @param L lua_State* Button handle and boolean selected state.
 * @return int result No values.
 * @effect Repaints the button with its full caption or initial. The accessible name stays intact.
 * @error Raises for an invalid window.
 */
static int l_ui_segment(lua_State *L)
{
  ui_handle *button = check_handle(L, 1);
  if (button->primary == lua_toboolean(L, 2)) return 0;
  yaca_fx_start(button->window, YACA_SELECT, button->primary * 256, lua_toboolean(L, 2) * 256, 190, 0, NULL, NULL);
  button->primary = lua_toboolean(L, 2);
  InvalidateRect(button->window, NULL, FALSE);
  return 0;
}

/* Lua: ui_enable(id, enabled) enables or disables a window.
 * @param L lua_State* Lua state holding the handle id and a boolean.
 * @return int result 0 values.
 * @effect Changes input availability.
 */
static int l_ui_enable(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  int enabled = lua_toboolean(L, 2);
  if (!!IsWindowEnabled(handle->window) != enabled) EnableWindow(handle->window, enabled);
  return 0;
}

/* Lua: ui_show(id, visible, reveal) shows or hides a window and activates top-level windows.
 * @param L lua_State* Handle id, visibility and optional flag to restore a minimized frame or publish a laid-out page.
 * @return int result 0 values.
 * @effect Changes visibility and may change the foreground window.
 */
static int l_ui_show(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  int visible = lua_toboolean(L, 2);
  /* Inside a layout pass the change joins the same window-position transaction as the moves, so the
     page is repainted once instead of after every control. */
  int batched = g_arranging && g_arranging->parent == handle->parent && handle->kind != UI_WINDOW &&
                handle->kind != UI_DIALOG && handle->kind != UI_PAGE;
  int pending = -1;
  for (int i = 0; batched && i < g_arranging->count; ++i)
    if (g_arranging->moves[i].child == handle->window) pending = i;
  if (handle->kind != UI_WINDOW && handle->kind != UI_DIALOG) {
    /* A change already queued in this pass is the state to compare with, not the stale window style. */
    int current = pending >= 0 && g_arranging->moves[pending].visible
                      ? g_arranging->moves[pending].visible > 0
                      : (GetWindowLongW(handle->window, GWL_STYLE) & WS_VISIBLE) != 0;
    if (current == visible) return 0;
  }
  if (batched) {
    if (!IsRectEmpty(&handle->field) && handle->parent)
      InvalidateRect(g_handles[handle->parent].window, &handle->field, FALSE);
    if (pending >= 0) { g_arranging->moves[pending].visible = visible ? 1 : -1; return 0; }
    if (g_arranging->count == 128) commit_layout(g_arranging);
    yaca_placement change = { handle->window, 0, 0, 0, 0, 0, visible ? 1 : -1, 1 };
    g_arranging->moves[g_arranging->count++] = change;
    return 0;
  }
  if (visible && handle->kind == UI_WINDOW && lua_toboolean(L, 3)) {
    restore_tray(handle->window);
    return 0;
  }
  ShowWindow(handle->window, visible ? SW_SHOW : SW_HIDE);
  if (!IsRectEmpty(&handle->field) && handle->parent)
    InvalidateRect(g_handles[handle->parent].window, &handle->field, FALSE);
  if (visible && handle->kind == UI_PAGE && lua_toboolean(L, 3) && IsWindowVisible(handle->window))
    RedrawWindow(handle->window, NULL, NULL, RDW_INVALIDATE | RDW_FRAME | RDW_ERASE | RDW_ALLCHILDREN | RDW_UPDATENOW);
  if (visible && (handle->kind == UI_WINDOW || handle->kind == UI_DIALOG)) {
    UpdateWindow(handle->window);
    SetForegroundWindow(handle->window);
  }
  return 0;
}

/* Lua: ui_focus(id, placement?) moves keyboard focus to a control.
 * @param L lua_State* Handle id and optional true for end of text or "all" for initial path replacement.
 * @return int result 0 values.
 * @effect Changes keyboard focus and optionally adjusts the edit selection.
 */
static int l_ui_focus(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  /* A window that waits for a message box or a file dialog must not take the keyboard from it. */
  HWND root = GetAncestor(handle->window, GA_ROOT);
  if (root && !IsWindowEnabled(root)) return 0;
  SetFocus(handle->window);
  if (handle->kind == UI_EDIT && lua_toboolean(L, 2)) {
    int end = GetWindowTextLengthW(handle->window);
    int all = lua_type(L, 2) == LUA_TSTRING && !strcmp(lua_tostring(L, 2), "all");
    SendMessageW(handle->window, EM_SETSEL, all ? 0 : end, end);
  }
  return 0;
}

/* Lua: ui_frame(id, strip, rule, left, top, right, bottom) supplies decoration bounds.
 * @param L lua_State* Window id, tab strip height, rule y, and optional composer rectangle in pixels.
 * @return int result 0 values.
 * @effect Repaints only the frame decorations whose bounds changed.
 * @error Raises for an invalid window or non-integer coordinate.
 */
static int l_ui_frame(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  int strip = (int)luaL_checkinteger(L, 2);
  int rule = (int)luaL_checkinteger(L, 3);
  RECT composer;
  SetRect(&composer, (int)luaL_optinteger(L, 4, 0), (int)luaL_optinteger(L, 5, 0),
          (int)luaL_optinteger(L, 6, 0), (int)luaL_optinteger(L, 7, 0));
  if (strip != handle->strip || rule != handle->rule) {
    RECT area;
    GetClientRect(handle->window, &area);
    if (rule == handle->rule) area.bottom = max(strip, handle->strip);
    handle->strip = strip;
    handle->rule = rule;
    InvalidateRect(handle->window, &area, TRUE);
  }
  if (!EqualRect(&handle->composer, &composer)) {
    InvalidateRect(handle->window, &handle->composer, TRUE);
    handle->composer = composer;
    InvalidateRect(handle->window, &composer, TRUE);
  }
  return 0;
}

/* Lua: ui_orbit(id, fraction, blink, wink, glance, mouth, companion, tone, side) updates both faces.
 * @param L lua_State* Logo id, turns, eyelids, gaze, mouths, tint, side and stationary approval flags.
 * @return int result Three booleans indicating active motion, a remote session and a deferred drag frame.
 * @effect Repaints only the mark, skipping animation invalidations while the user drags a control.
 * @error Raises for invalid arguments.
 */
static int l_ui_orbit(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  HWND capture = GetCapture();
  int held = g_motion && (g_resizing_frame || (capture && g_handles[handle_id(capture)].drag_from));
  handle->flag = lua_toboolean(L, 10);
  if (g_motion && !held) {
    handle->pose.phase = luaL_checknumber(L, 2);
    handle->pose.blink = luaL_optnumber(L, 3, 0);
    handle->pose.wink = luaL_optnumber(L, 4, 0);
    handle->pose.glance = luaL_optnumber(L, 5, 0);
    handle->pose.mouth = luaL_optnumber(L, 6, 1);
    handle->pose.companion = luaL_optnumber(L, 7, 1);
    handle->pose.tone = (int)luaL_optinteger(L, 8, 0);
    handle->pose.side = lua_toboolean(L, 9);
    if (!IsIconic(GetAncestor(handle->window, GA_ROOT))) InvalidateRect(handle->window, NULL, FALSE);
  }
  if (!g_motion) {
    yaca_pose resting = {0, 0, 0, 0, 1, 1, 0, lua_toboolean(L, 9)};
    handle->pose = resting;
    InvalidateRect(handle->window, NULL, FALSE);
  }
  lua_pushboolean(L, g_motion);
  lua_pushboolean(L, GetSystemMetrics(SM_REMOTESESSION) != 0);
  lua_pushboolean(L, held);
  return 3;
}

/* Lua: ui_password(id, hidden) toggles password masking without replacing the field contents.
 * @param L lua_State* Edit control id and true to hide its text.
 * @return int result 0 values.
 * @effect Updates the password character and invalidates the edit control.
 * @error Raises for an invalid control.
 */
static int l_ui_password(lua_State *L)
{
  HWND window = check_handle(L, 1)->window;
  SendMessageW(window, EM_SETPASSWORDCHAR, lua_toboolean(L, 2) ? L'*' : 0, 0);
  InvalidateRect(window, NULL, TRUE);
  return 0;
}

/* Lua: ui_copy(owner, text) places Unicode text on the Windows clipboard.
 * @param L lua_State* Owning window id and UTF-8 text.
 * @return int result 1 value: true on success or false when conversion or transfer fails.
 * @effect Replaces the clipboard contents after allocating the UTF-16 text.
 * @ownership Windows owns the movable block after SetClipboardData succeeds; all failures release it.
 * @error Raises for an invalid handle or missing text.
 */
static int l_ui_copy(lua_State *L)
{
  HWND owner = check_handle(L, 1)->window;
  size_t length;
  const char *text = luaL_checklstring(L, 2, &length);
  WCHAR *wide = yaca_wide(text, length);
  int copied = 0;
  if (wide != NULL) {
    size_t bytes = (wcslen(wide) + 1) * sizeof(WCHAR);
    HGLOBAL block = GlobalAlloc(GMEM_MOVEABLE, bytes);
    void *dest = block ? GlobalLock(block) : NULL;
    if (dest != NULL) {
      memcpy(dest, wide, bytes);
      GlobalUnlock(block);
      if (OpenClipboard(owner)) {
        if (EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, block)) copied = 1;
        CloseClipboard();
      }
    }
    if (block && !copied) GlobalFree(block);
    free(wide);
  }
  lua_pushboolean(L, copied);
  return 1;
}

/* Lua: ui_copy_file(owner, path) places one file on the Windows clipboard as a shell drop list.
 * @param L lua_State* Owning window id and absolute file path.
 * @return int result 1 value: true on success or false when the path or the clipboard is unavailable.
 * @effect Replaces the clipboard with a copy operation, so that pasting in Explorer copies the file instead of moving it.
 * @ownership Windows owns both blocks after SetClipboardData succeeds; all failures release them.
 * @error Raises for an invalid handle or missing path.
 */
static int l_ui_copy_file(lua_State *L)
{
  HWND owner = check_handle(L, 1)->window;
  WCHAR *path = yaca_check_wide(L, 2);
  size_t length = wcslen(path);
  int copied = 0;
  if (length > 0 && length < 32768) {
    HGLOBAL drop = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, sizeof(DROPFILES) + (length + 2) * sizeof(WCHAR));
    HGLOBAL effect = GlobalAlloc(GMEM_MOVEABLE, sizeof(DWORD));
    DROPFILES *files = drop ? (DROPFILES *)GlobalLock(drop) : NULL;
    DWORD *mark = effect ? (DWORD *)GlobalLock(effect) : NULL;
    if (files) {
      files->pFiles = sizeof(DROPFILES);
      files->fWide = TRUE;
      memcpy((BYTE *)files + sizeof(DROPFILES), path, (length + 1) * sizeof(WCHAR));
      GlobalUnlock(drop);
    }
    if (mark) {
      *mark = DROPEFFECT_COPY;
      GlobalUnlock(effect);
    }
    UINT format = files && mark ? RegisterClipboardFormatW(L"Preferred DropEffect") : 0;
    if (format && OpenClipboard(owner)) {
      if (EmptyClipboard() && SetClipboardData(CF_HDROP, drop)) {
        copied = 1;
        drop = NULL;
        if (SetClipboardData(format, effect)) effect = NULL;
      }
      CloseClipboard();
    }
    if (drop) GlobalFree(drop);
    if (effect) GlobalFree(effect);
  }
  free(path);
  lua_pushboolean(L, copied);
  return 1;
}

/* Lua: ui_copy_image(owner, bytes) places one picture on the Windows clipboard as bitmap data.
 * @param L lua_State* Owning window id and PNG or JPEG bytes of a bounded picture.
 * @return int result 1 value: true on success or false when the picture or the clipboard is unavailable.
 * @effect Replaces the clipboard with a device-independent bitmap and a device bitmap of the same picture.
 * @ownership Windows owns the memory block and the bitmap after SetClipboardData succeeds; all failures release them.
 * @error Raises for an invalid handle or missing bytes.
 */
static int l_ui_copy_image(lua_State *L)
{
  HWND owner = check_handle(L, 1)->window;
  size_t length;
  const char *bytes = luaL_checklstring(L, 2, &length);
  HBITMAP image = yaca_picture_data(bytes, (DWORD)length);
  BITMAP bitmap;
  if (!image || !GetObjectW(image, sizeof(bitmap), &bitmap) || bitmap.bmWidth < 1 || bitmap.bmHeight < 1) {
    if (image) DeleteObject(image);
    lua_pushboolean(L, 0);
    return 1;
  }
  int w = bitmap.bmWidth, h = bitmap.bmHeight;
  size_t stride = ((size_t)w * 3 + 3) & ~(size_t)3;
  HGLOBAL dib = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, sizeof(BITMAPINFOHEADER) + stride * (size_t)h);
  HDC source = CreateCompatibleDC(NULL);
  HDC target = CreateCompatibleDC(NULL);
  HBITMAP copy = target ? CreateCompatibleBitmap(target, w, h) : NULL;
  BYTE *pixels = (BYTE *)malloc((size_t)w * (size_t)h * 4);
  BITMAPINFOHEADER *header = dib ? (BITMAPINFOHEADER *)GlobalLock(dib) : NULL;
  int ready = 0, copied = 0;
  if (header && source && copy && pixels) {
    BITMAPINFO info = {0};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = w;
    info.bmiHeader.biHeight = -h;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    /* GetDIBits reads a bitmap that is not selected into a device context, in the row order of the requested header. */
    if (GetDIBits(source, image, 0, h, pixels, &info, DIB_RGB_COLORS) == h) {
      header->biSize = sizeof(*header);
      header->biWidth = w;
      header->biHeight = h;
      header->biPlanes = 1;
      header->biBitCount = 24;
      header->biCompression = BI_RGB;
      header->biSizeImage = stride * (size_t)h;
      BYTE *rows = (BYTE *)(header + 1);
      for (int y = 0; y < h; ++y) {
        const BYTE *from = pixels + (size_t)y * (size_t)w * 4;
        BYTE *to = rows + (size_t)(h - 1 - y) * stride;
        for (int x = 0; x < w; ++x) {
          to[x * 3] = from[x * 4];
          to[x * 3 + 1] = from[x * 4 + 1];
          to[x * 3 + 2] = from[x * 4 + 2];
        }
      }
      HGDIOBJ was_source = SelectObject(source, image);
      HGDIOBJ was_target = SelectObject(target, copy);
      ready = BitBlt(target, 0, 0, w, h, source, 0, 0, SRCCOPY) != 0;
      SelectObject(source, was_source);
      SelectObject(target, was_target);
    }
  }
  if (header) GlobalUnlock(dib);
  if (source) DeleteDC(source);
  if (target) DeleteDC(target);
  free(pixels);
  DeleteObject(image);
  if (ready && OpenClipboard(owner)) {
    if (EmptyClipboard()) {
      int with_dib = SetClipboardData(CF_DIB, dib) != NULL;
      int with_bitmap = SetClipboardData(CF_BITMAP, copy) != NULL;
      if (with_dib) dib = NULL;
      if (with_bitmap) copy = NULL;
      copied = with_dib || with_bitmap;
    }
    CloseClipboard();
  }
  if (dib) GlobalFree(dib);
  if (copy) DeleteObject(copy);
  lua_pushboolean(L, copied);
  return 1;
}

/* Lua: ui_book(id, width, labels?, selection?) sizes a native tab strip with its real row count.
 * @param L lua_State* Selector handle, logical page width, optional captions and one-based active index.
 * @return int result Logical page top, native row count and the one-row width in logical units.
 * @effect Sets labels once, changes the selection on navigation, then measures wrapped rows.
 * @error Rejects invalid selector handles, captions or dimensions.
 */
static int l_ui_book(lua_State *L)
{
  ui_handle *book = check_handle(L, 1);
  luaL_argcheck(L, book->kind == UI_BOOK, 1, "expected property tabs");
  HWND window = book->window;
  int width = max(scale(100), scale((int)luaL_checkinteger(L, 2)) - scale(20));
  if (lua_istable(L, 3)) {
    int count = (int)lua_rawlen(L, 3);
    TabCtrl_DeleteAllItems(window);
    for (int i = 0; i < count; ++i) {
      lua_rawgeti(L, 3, i + 1);
      TCITEMW item = {0};
      item.mask = TCIF_TEXT;
      item.pszText = yaca_check_wide(L, -1);
      SendMessageW(window, TCM_INSERTITEMW, i, (LPARAM)&item);
      free(item.pszText);
      lua_pop(L, 1);
    }
  }
  int selected = (int)luaL_optinteger(L, 4, 0) - 1;
  if (selected >= 0 && selected != TabCtrl_GetCurSel(window)) TabCtrl_SetCurSel(window, selected);
  RECT view;
  GetClientRect(window, &view);
  if (view.right != width) SetWindowPos(window, NULL, scale(10), scale(9), width, max(1, view.bottom), SWP_NOZORDER | SWP_NOACTIVATE);
  int bottom = 0, ideal = scale(28), count = TabCtrl_GetItemCount(window);
  for (int i = 0; i < count; ++i) {
    RECT item;
    if (TabCtrl_GetItemRect(window, i, &item)) {
      bottom = max(bottom, item.bottom);
      ideal += item.right - item.left;
    }
  }
  bottom = max(scale(28), bottom + scale(3));
  if (view.bottom != bottom) SetWindowPos(window, NULL, scale(10), scale(9), width, bottom, SWP_NOZORDER | SWP_NOACTIVATE);
  lua_pushinteger(L, MulDiv(bottom, 96, g_dpi) + 9);
  lua_pushinteger(L, TabCtrl_GetRowCount(window));
  lua_pushinteger(L, MulDiv(ideal, 96, g_dpi));
  return 3;
}

/* Lua: ui_extent(form, height) keeps the scroll range in sync with conditional form rows.
 * @param L lua_State* Live responsive form and its measured minimum height in logical units.
 * @return int result No values.
 * @effect Recomputes scrollbar visibility only when content height changes.
 * @error Rejects non-form handles or heights outside the supported layout range.
 */
static int l_ui_extent(lua_State *L)
{
  ui_handle *form = check_handle(L, 1);
  int height = (int)luaL_checkinteger(L, 2);
  luaL_argcheck(L, form->kind == UI_FORM, 1, "expected a form");
  luaL_argcheck(L, height > 0 && height <= 4096, 2, "invalid height");
  ui_handle *page = &g_handles[form->parent];
  if (page->form == form->window && page->min_height != scale(height)) {
    page->min_height = scale(height);
    fit_form(page);
  }
  return 0;
}

/* Lua: ui_measure(id, text) reports how wide one line of text is in a control's font.
 * @param L lua_State* Live control and single-line text.
 * @return int result One value: the width in logical units, rounded up.
 * @effect Selects the control's font into a temporary device context.
 * @ownership Releases the converted text and the borrowed device context before returning.
 * @error Rejects unknown controls and text that cannot be converted.
 */
static int l_ui_measure(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  WCHAR *text = yaca_check_wide(L, 2);
  HDC dc = GetDC(handle->window);
  SIZE size = {0};
  if (dc) {
    HGDIOBJ old = SelectObject(dc, (HFONT)SendMessageW(handle->window, WM_GETFONT, 0, 0));
    GetTextExtentPoint32W(dc, text, lstrlenW(text), &size);
    if (old) SelectObject(dc, old);
    ReleaseDC(handle->window, dc);
  }
  free(text);
  lua_pushinteger(L, (size.cx * 96 + g_dpi - 1) / g_dpi);
  return 1;
}

/* Lua: ui_group(form, slot, caption, x, y, w, h) defines a passive Win32 property group.
 * @param L lua_State* Form handle, slot, label and logical rectangle.
 * @return int result No values.
 * @effect Invalidates previous and new bounds, leaving controls and keyboard order unchanged.
 * @ownership Groups are allocated on demand and released with the form.
 * @error Rejects invalid slots, captions and low memory.
 */
static int l_ui_group(lua_State *L)
{
  ui_handle *form = check_handle(L, 1);
  int index = (int)luaL_checkinteger(L, 2) - 1;
  luaL_argcheck(L, index >= 0 && index < 6, 2, "invalid group");
  int x = (int)luaL_checkinteger(L, 4), y = (int)luaL_checkinteger(L, 5);
  int w = (int)luaL_checkinteger(L, 6), h = (int)luaL_checkinteger(L, 7);
  if (!form->groups) form->groups = calloc(6, sizeof(property_group));
  if (!form->groups) return luaL_error(L, "cannot allocate property groups");
  property_group *group = form->groups + index;
  RECT box = {scale(x), scale(y), scale(x + w), scale(y + h)};
  WCHAR *title = yaca_check_wide(L, 3);
  if (!EqualRect(&box, &group->box) || wcscmp(group->title, title)) {
    InvalidateRect(form->window, &group->box, TRUE);
    group->box = box;
    lstrcpynW(group->title, title, 96);
    InvalidateRect(form->window, &group->box, TRUE);
  }
  free(title);
  return 0;
}

/* Lua: ui_items(id, list, selected?, flags?, changes?) fills a combo box or a history list.
 * @param L lua_State* Control id, strings, 1-based selection (0 clears it), row flags and optional changed positions.
 * @return int result One value, the number of this filling, which the events of its rows carry.
 * @effect Replaces individual changed history rows when possible, otherwise rebuilds the whole list.
 * @error Raises for an invalid handle, item list or selection index.
 */
static int fill_items(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  lua_Integer count, index;
  int list = handle->kind == UI_LIST;
  luaL_checktype(L, 2, LUA_TTABLE);
  count = (lua_Integer)lua_rawlen(L, 2);
  HWND w = handle->window;
  handle->fills = handle->fills % 0x7fffffff + 1;
  if (list && handle->history && !handle->drag_from && lua_istable(L, 5) &&
      SendMessageW(w, LB_GETCOUNT, 0, 0) == count) {
    lua_Integer patches = (lua_Integer)lua_rawlen(L, 5);
    int complete = 1;
    for (lua_Integer n = 1; n <= patches; ++n) {
      lua_rawgeti(L, 5, n);
      lua_Integer at = lua_tointeger(L, -1);
      lua_pop(L, 1);
      if (at < 1 || at > count) { complete = 0; break; }
      lua_rawgeti(L, 2, at);
      WCHAR *replacement = yaca_check_wide(L, -1);
      lua_pop(L, 1);
      LRESULT row = SendMessageW(w, LB_INSERTSTRING, at - 1, (LPARAM)replacement);
      free(replacement);
      if (row != at - 1 || SendMessageW(w, LB_DELETESTRING, at, 0) == LB_ERR) { complete = 0; break; }
      if (lua_istable(L, 4)) {
        lua_rawgeti(L, 4, at);
        SendMessageW(w, LB_SETITEMDATA, row, (LPARAM)lua_tointeger(L, -1));
        lua_pop(L, 1);
      }
    }
    if (complete) {
      if (handle->row_hot) history_hint(handle, handle->row_hot);
      if (!(GetWindowLongW(w, GWL_STYLE) & LBS_EXTENDEDSEL))
        SendMessageW(w, LB_SETCURSEL, (WPARAM)(luaL_optinteger(L, 3, 1) - 1), 0);
      lua_pushinteger(L, handle->fills);
      return 1;
    }
  }
  SendMessageW(w, list ? LB_RESETCONTENT : CB_RESETCONTENT, 0, 0);
  if (list && count >= 64)
    SendMessageW(handle->window, LB_INITSTORAGE, (WPARAM)count, (LPARAM)(min(count, 16384) * 160));
  for (index = 1; index <= count; index++) {
    WCHAR *text;
    lua_rawgeti(L, 2, index);
    text = yaca_check_wide(L, -1);
    LRESULT position = SendMessageW(handle->window, list ? LB_ADDSTRING : CB_ADDSTRING, 0, (LPARAM)text);
    if (position >= 0 && lua_istable(L, 4)) {
      lua_rawgeti(L, 4, index);
      SendMessageW(handle->window, list ? LB_SETITEMDATA : CB_SETITEMDATA, position, (LPARAM)lua_tointeger(L, -1));
      lua_pop(L, 1);
    }
    free(text);
    lua_pop(L, 1);
  }
  LRESULT result = SendMessageW(handle->window, list ? LB_SETCURSEL : CB_SETCURSEL,
      (WPARAM)(luaL_optinteger(L, 3, 1) - 1), 0);
  if (!list) handle->selection = (int)result + 1;
  lua_pushinteger(L, handle->fills);
  return 1;
}

/* Update a native list or dropdown as one paint while retaining the reader's scroll offset.
 * @param L lua_State* Control id, caption array, selection, optional row metadata and changed positions.
 * @return int result One value, the number of this filling.
 * @effect Suspends only visible controls. Restores drawing after a failed string conversion.
 * @error Propagates fill errors after restoring the native state.
 */
static int l_ui_items(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  HWND window = handle->window;
  int count = lua_gettop(L);
  if (!(GetWindowLongW(window, GWL_STYLE) & WS_VISIBLE)) return fill_items(L);
  int list = handle->kind == UI_LIST;
  int first = list ? (int)SendMessageW(window, LB_GETTOPINDEX, 0, 0) : 0;
  int old = list ? (int)SendMessageW(window, LB_GETCURSEL, 0, 0) : -1;
  lua_pushcfunction(L, fill_items);
  lua_insert(L, 1);
  int held = redraw_hold(window);
  int result = lua_pcall(L, count, 1, 0);
  if (list && first >= 0 && ((GetWindowLongW(window, GWL_STYLE) & LBS_EXTENDEDSEL) ||
      old == (int)SendMessageW(window, LB_GETCURSEL, 0, 0)))
    SendMessageW(window, LB_SETTOPINDEX, first, 0);
  redraw_release(window, held);
  InvalidateRect(window, NULL, !handle->history);
  if (result != LUA_OK) return lua_error(L);
  return 1;
}

/* Lua: ui_zoom(id, value, relative?) changes one preview or reading document.
 * @param L lua_State* RichEdit, percentage and optional reader-relative mode.
 * @return int result No values.
 * @effect Retains a reader's local setting and keeps its Ctrl+wheel action synchronized.
 * @error Rejects unsupported ranges and handles.
 */
static int l_ui_zoom(lua_State *L)
{
  ui_handle *h = check_handle(L, 1);
  int size = (int)luaL_checkinteger(L, 2);
  luaL_argcheck(L, h->kind == UI_RICH && size >= 80 && size <= 150, 2, "invalid size");
  h->magnification = lua_toboolean(L, 3) ? size : 0;
  zoom_view(h, h->magnification ? g_text_scale : size);
  return 0;
}

/* Read or restore the selected items in a native extended-selection list.
 * @param L lua_State* List control, optionally followed by one-based positions to restore.
 * @return int result One array of selected positions for a query, or zero values on restore.
 * @effect Applies a restored selection in a single repaint while leaving scroll position unchanged.
 * @ownership The scratch array is allocated as Lua userdata.
 * @error Rejects an invalid control type or invalid selection array.
 */
static int l_ui_selections(lua_State *L)
{
  ui_handle *control = check_handle(L, 1);
  HWND w = control->window;
  luaL_argcheck(L, control->kind == UI_LIST && (GetWindowLongW(w, GWL_STYLE) & LBS_EXTENDEDSEL), 1, "expected multiple list");
  if (lua_istable(L, 2)) {
    int count = (int)lua_rawlen(L, 2), total = (int)SendMessageW(w, LB_GETCOUNT, 0, 0);
    int visible = IsWindowVisible(w);
    if (visible) SendMessageW(w, WM_SETREDRAW, FALSE, 0);
    int all = total > 0 && count == total;
    for (int i = 1; all && i <= count; ++i) {
      lua_rawgeti(L, 2, i);
      all = lua_tointeger(L, -1) == i;
      lua_pop(L, 1);
    }
    SendMessageW(w, LB_SETSEL, all, -1);
    for (int i = 1; !all && i <= count; ++i) {
      lua_rawgeti(L, 2, i);
      int item = (int)lua_tointeger(L, -1);
      lua_pop(L, 1);
      if (item > 0 && item <= total) SendMessageW(w, LB_SETSEL, TRUE, item - 1);
    }
    if (visible) { SendMessageW(w, WM_SETREDRAW, TRUE, 0); InvalidateRect(w, NULL, FALSE); }
    return 0;
  }
  int count = max(0, (int)SendMessageW(w, LB_GETSELCOUNT, 0, 0));
  int *selected = lua_newuserdatauv(L, sizeof(int) * (size_t)count, 0);
  if (count) count = (int)SendMessageW(w, LB_GETSELITEMS, count, (LPARAM)selected);
  lua_createtable(L, max(0, count), 0);
  for (int i = 0; i < count; i++) {
    lua_pushinteger(L, selected[i] + 1);
    lua_rawseti(L, -2, i + 1);
  }
  return 1;
}

/* Lua: ui_index(id, index?) sets or returns a 1-based selection or an exact slider value.
 * @param L lua_State* Lua state holding the control id and optional index (zero clears selection).
 * @return int result 0 values when setting, 1 value (index, 0 for none) when reading.
 * @effect Changes the selected list item when an index is supplied.
 * @error Raises for an invalid control or non-integer index.
 */
static int l_ui_index(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  if (handle->kind == UI_SLIDER) {
    if (!lua_isnoneornil(L, 2)) {
      SendMessageW(handle->window, TBM_SETPOS, TRUE, (LPARAM)luaL_checkinteger(L, 2));
      return 0;
    }
    lua_pushinteger(L, SendMessageW(handle->window, TBM_GETPOS, 0, 0));
    return 1;
  }
  if (!lua_isnoneornil(L, 2)) {
    LRESULT index = SendMessageW(handle->window, handle->kind == UI_LIST ? LB_SETCURSEL : CB_SETCURSEL,
        (WPARAM)(luaL_checkinteger(L, 2) - 1), 0);
    if (handle->kind == UI_COMBO) handle->selection = (int)index + 1;
    return 0;
  }
  if (handle->kind == UI_COMBO && handle->dropping) {
    lua_pushinteger(L, handle->selection);
    return 1;
  }
  lua_pushinteger(L, (lua_Integer)SendMessageW(handle->window, handle->kind == UI_LIST ? LB_GETCURSEL : CB_GETCURSEL, 0, 0) + 1);
  return 1;
}

/* Lua: ui_reverse(id, reverse) changes the primary submission chord on an input editor.
 * @param L lua_State* Editor handle and boolean Enter inversion preference.
 * @return int result No values.
 * @effect Swaps Enter and Shift+Enter without changing Ctrl or Alt submissions.
 * @error Raises for an invalid control.
 */
static int l_ui_reverse(lua_State *L)
{
  check_handle(L, 1)->reverse = lua_toboolean(L, 2);
  return 0;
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

/* Returns the number of characters in a RichEdit control, counting each paragraph mark once.
 * @param window HWND RichEdit control.
 * @return LONG result Character count usable with EM_EXSETSEL.
 */
static LONG rich_length(HWND window)
{
  GETTEXTLENGTHEX query;
  query.flags = GTL_NUMCHARS | GTL_PRECISE;
  query.codepage = 1200;
  return (LONG)document_message(window, EM_GETTEXTLENGTHEX, (WPARAM)&query, 0);
}

/* Return where the next piece of a document goes: its end, or the point above text that is already shown.
 * @param handle const_ui_handle* Document receiving text.
 * @return LONG result Character position usable with EM_EXSETSEL.
 */
static LONG insert_end(const ui_handle *handle)
{
  return rich_length(handle->window) - (handle->above ? handle->above->below : 0);
}

/* Replace one terminal range, converting LF output to a single RichEdit paragraph separator.
 * @param window HWND Private terminal control.
 * @param first LONG First character of the replaced range.
 * @param last LONG End of the range or -1 for the end of the document.
 * @param text WCHAR* Owned mutable text, normalized before insertion.
 * @return LONG result Position immediately after the inserted characters.
 * @effect Changes only the specified range and moves the selection to its end.
 */
static LONG terminal_replace(HWND window, LONG first, LONG last, WCHAR *text)
{
  CHARRANGE range = {first, last};
  for (WCHAR *p = text; *p; ++p) if (*p == L'\n') *p = L'\r';
  document_message(window, EM_EXSETSEL, 0, (LPARAM)&range);
  document_message(window, EM_REPLACESEL, FALSE, (LPARAM)text);
  document_message(window, EM_EXGETSEL, 0, (LPARAM)&range);
  return range.cpMax;
}

/* Format a protected output range or the live command line using the shell's monospace face.
 * @param window HWND RichEdit terminal.
 * @param first LONG Start of the range.
 * @param last LONG End of the range.
 * @param locked int Nonzero for completed output and the prompt.
 * @return void result No return value.
 * @effect Updates colors, typeface and EN_PROTECTED notifications for the selected range.
 */
static void terminal_style(HWND window, LONG first, LONG last, int locked)
{
  CHARRANGE range = { first, last };
  CHARFORMAT2W format = {0};
  format.cbSize = sizeof(format);
  format.dwMask = CFM_FACE | CFM_COLOR | CFM_PROTECTED;
  format.dwEffects = locked ? CFE_PROTECTED : 0;
  format.crTextColor = palette(INK, COLOR_WINDOWTEXT);
  wcsncpy(format.szFaceName, g_mono_face, LF_FACESIZE - 1);
  document_message(window, EM_EXSETSEL, 0, (LPARAM)&range);
  SendMessageW(window, EM_SETCHARFORMAT, SCF_SELECTION, (LPARAM)&format);
}

/* Lua: ui_terminal(id, action, text?, prompt?) edits a single line after immutable scrollback.
 * @param L lua_State* Terminal, operation, optional output, draft or anchor, and reset prompt or partial-line flag.
 * @return int result Command text for read, first visible character for position, prompt and command offsets for bounds,
 *   or no values for updates.
 * @effect Appends before the prompt, preserving draft selection and an older reading position.
 * @ownership Releases converted strings before returning. No console data is written to a file.
 * @error Rejects other controls, unknown actions and invalid input strings.
 */
static int l_ui_terminal(lua_State *L)
{
  ui_handle *h = check_handle(L, 1);
  luaL_argcheck(L, h->kind == UI_RICH && h->terminal, 1, "expected terminal");
  HWND window = h->window;
  const char *op = luaL_checkstring(L, 2);
  if (!strcmp(op, "bounds")) {
    lua_pushinteger(L, h->prompt_at);
    lua_pushinteger(L, h->command_at);
    return 2;
  }
  if (!strcmp(op, "position")) {
    if (!h->paused) return 0;
    LONG line = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
    lua_pushinteger(L, SendMessageW(window, EM_LINEINDEX, line, 0));
    return 1;
  }
  if (!strcmp(op, "restore")) {
    LONG line = (LONG)document_message(window, EM_EXLINEFROMCHAR, 0, (LPARAM)luaL_checkinteger(L, 3));
    LONG now = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
    if (line >= 0) {
      SendMessageW(window, EM_LINESCROLL, 0, line - now);
      track_reader(handle_id(window), 0);
    }
    return 0;
  }
  if (!strcmp(op, "read")) {
    LONG n = max(0, rich_length(window) - h->command_at);
    WCHAR *buffer = lua_newuserdatauv(L, (size_t)(n + 1) * sizeof(WCHAR), 0);
    TEXTRANGEW tr = { { h->command_at, h->command_at + n }, buffer };
    LONG used = n ? (LONG)document_message(window, EM_GETTEXTRANGE, 0, (LPARAM)&tr) : 0;
    yaca_push_wide(L, buffer, max(0, used));
    return 1;
  }
  int append = !strcmp(op, "append"), reset = !strcmp(op, "reset");
  luaL_argcheck(L, append || reset || !strcmp(op, "edit"), 2, "unknown terminal operation");
  WCHAR *prompt = NULL;
  WCHAR *value = reset ? yaca_check_wide_pair(L, 3, 4, &prompt) : yaca_check_wide(L, 3);
  CHARRANGE selection;
  POINT position = {0, 0};
  document_message(window, EM_EXGETSEL, 0, (LPARAM)&selection);
  LONG first = remember_view(window, &position);
  int reading = append && (selection.cpMin != selection.cpMax || h->paused);
  int held = redraw_hold(window);
  h->terminal = 2;
  if (reset) {
    h->prompt_at = terminal_replace(window, 0, -1, value);
    if (*value && value[wcslen(value) - 1] != L'\r') {
      WCHAR gap[] = L"\r";
      h->prompt_at = terminal_replace(window, h->prompt_at, -1, gap);
    }
    h->command_at = terminal_replace(window, h->prompt_at, -1, prompt);
    terminal_style(window, 0, h->command_at, 1);
    terminal_style(window, h->command_at, h->command_at, 0);
    selection.cpMin = selection.cpMax = h->command_at;
  } else if (append) {
    LONG before = h->prompt_at;
    LONG start = before - (before > 0 && lua_toboolean(L, 4));
    LONG at = terminal_replace(window, start, before, value);
    if (*value && value[wcslen(value) - 1] != L'\r') {
      WCHAR gap[] = L"\r";
      at = terminal_replace(window, at, at, gap);
    }
    LONG length = at - before;
    h->prompt_at += length;
    h->command_at += length;
    terminal_style(window, start, at, 1);
    if (selection.cpMin >= before) selection.cpMin += length;
    if (selection.cpMax > before || selection.cpMin > before) selection.cpMax += length;
  } else {
    LONG at = terminal_replace(window, h->command_at, -1, value);
    terminal_style(window, h->command_at, at, 0);
    selection.cpMin = selection.cpMax = at;
  }
  free(value);
  free(prompt);
  document_message(window, EM_EXSETSEL, 0, (LPARAM)&selection);
  h->terminal = 1;
  /* RichEdit only publishes its new range when WM_SETREDRAW is released. */
  redraw_release(window, held);
  if (reading) restore_view(window, &position, first);
  else {
    h->paused = 0;
    SendMessageW(window, EM_SCROLLCARET, 0, 0);
    if (!h->resize_queued)
      h->resize_queued = PostMessageW(window, YACA_TERMINAL_TAIL, 0, 0) != 0;
  }
  InvalidateRect(window, NULL, FALSE);
  return 0;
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

/* Read a pair of light and dark RGB colors from the optional Lua text style.
 * @param L lua_State* State with the optional style table at index 3.
 * @param name const_char* Foreground or background field name.
 * @param pair int* Two slots receiving RGB values, or -1 for a default color.
 * @return void result No return value.
 * @effect Fills both slots and restores the Lua stack.
 */
static void style_pair(lua_State *L, const char *name, int *pair)
{
  int i;
  pair[0] = pair[1] = -1;
  if (!lua_istable(L, 3)) return;
  lua_getfield(L, 3, name);
  if (lua_istable(L, -1)) {
    for (i = 0; i < 2; ++i) {
      lua_rawgeti(L, -1, i + 1);
      if (lua_isinteger(L, -1)) pair[i] = (int)lua_tointeger(L, -1);
      lua_pop(L, 1);
    }
  } else if (lua_isinteger(L, -1)) {
    pair[0] = pair[1] = (int)lua_tointeger(L, -1);
  }
  lua_pop(L, 1);
}

/* Measure full cells before the first row, including fallback fonts and mixed code runs.
 * @param window HWND Destination control providing the screen metrics.
 * @param runs const_yaca_text_run* Validated text fragments grouped by column markers.
 * @param count size_t Number of fragments in this table.
 * @param columns int Number of columns, from one through 63.
 * @param stops int* Zero-filled array of 64 entries receiving right edges in twips.
 * @return int result Nonzero if the table fits the RichEdit coordinate range.
 * @ownership Releases the borrowed window DC and local text buffer before returning.
 * @effect Measures glyph extents without modifying the document.
 */
static int grid_widths(HWND window, const yaca_text_run *runs, size_t count, int columns, int *stops)
{
  int longest = 0, col = 0, width = 0, valid = 1;
  for (size_t i = 0; i < count; ++i) longest = max(longest, runs[i].bytes);
  WCHAR *wide = malloc((size_t)longest * sizeof(WCHAR));
  if (!wide) return 0;
  HDC dc = GetDC(window);
  if (!dc) { free(wide); return 0; }
  HGDIOBJ previous = GetCurrentObject(dc, OBJ_FONT);
  for (size_t i = 0; i < count; ++i) {
    const yaca_text_run *part = runs + i;
    if (part->column) {
      if (part->column != col % columns + 1) { valid = 0; break; }
      width = 0;
      col = part->column;
    }
    int units = yaca_from_utf8(part->text, part->bytes, wide, longest);
    SIZE extent;
    SelectObject(dc, part->mono ? g_font_mono : (part->effects & CFE_BOLD) ? g_font_strong : g_font_ui);
    if (!col || !units || !GetTextExtentPoint32W(dc, wide, units, &extent) || extent.cx > scale(2000)) {
      valid = 0;
      break;
    }
    width += extent.cx;
    stops[col - 1] = max(stops[col - 1], width);
  }
  SelectObject(dc, previous);
  ReleaseDC(window, dc);
  free(wide);
  if (!valid || col != columns) return 0;
  int edge = 90;
  for (int j = 0; j < columns; ++j) {
    edge += max(620, MulDiv(stops[j], 1540, g_dpi) + 320);
    if (edge > 31500) return 0;
    stops[j] = edge;
  }
  return 1;
}

/* Lua: ui_rich_runs(id, runs, columns?) coalesces styled inserts within an existing redraw transaction.
 * @param L lua_State* Read-only RichEdit id, text/style pairs and an optional column count or "code" marker.
 * @return int result One boolean. False selects the ordinary insertion path without retaining a partial batch.
 * @ownership Pins the run table and temporary span arrays for the duration of the synchronous call.
 * @effect Appends one escaped stream, verifies its UTF-16 boundaries and retains theme information.
 * @error Raises for an invalid handle, run list or text value.
 */
static int l_ui_rich_runs(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  luaL_checktype(L, 2, LUA_TTABLE);
  size_t count = lua_rawlen(L, 2);
  int code = lua_type(L, 3) == LUA_TSTRING && !strcmp(lua_tostring(L, 3), "code");
  int columns = code ? 1 : (int)luaL_optinteger(L, 3, 0), stops[64] = {0};
  if (plain_documents || columns < 0 || columns > 63 || (columns && !wcscmp(g_rich_class, L"RichEdit20W"))) {
    lua_pushboolean(L, 0);
    return 1;
  }
  if (!handle->flag || handle->kind != UI_RICH || handle->code || !count || count > (columns ? 16384u : 4096u)) {
    lua_pushboolean(L, 0);
    return 1;
  }
  lua_settop(L, 3);
  yaca_text_run *runs = lua_newuserdatauv(L, sizeof(*runs) * count, 0);
  ui_span *spans = lua_newuserdatauv(L, sizeof(*spans) * count, 0);
  /* Strings stay anchored by their style tables in argument 2 for the whole call. */
  const char **stamps = lua_newuserdatauv(L, sizeof(*stamps) * count, 0);
  int size = MulDiv(abs(g_logfont_ui.lfHeight), 144, g_dpi);
  size_t bytes = 0;
  for (size_t i = 0; i < count; ++i) {
    lua_rawgeti(L, 2, (lua_Integer)i + 1);
    lua_getfield(L, -1, "style");
    lua_replace(L, 3);
    lua_getfield(L, -1, "text");
    size_t len = 0;
    luaL_checktype(L, -1, LUA_TSTRING);
    const char *part = lua_tolstring(L, -1, &len);
    if (!len || len > 512 * 1024 - bytes || memchr(part, 0, len) || memchr(part, '\r', len)) {
      lua_pushboolean(L, 0);
      return 1;
    }
    bytes += len;
    lua_pop(L, 2);
    ui_span *span = spans + i;
    style_pair(L, "color", span->color);
    style_pair(L, "back", span->back);
    style_pair(L, "rail", span->rail);
    style_pair(L, "bar", span->bar);
    span->mono = option_flag(L, "mono");
    span->action = style_int(L, "action", 0);
    stamps[i] = NULL;
    if (span->action > 0 && lua_istable(L, 3)) {
      lua_getfield(L, 3, "stamp");
      if (lua_type(L, -1) == LUA_TSTRING) stamps[i] = lua_tostring(L, -1);
      lua_pop(L, 1);
    }
    CHARFORMAT2W fmt;
    ZeroMemory(&fmt, sizeof(fmt));
    rich_colors(&fmt, span);
    DWORD effects = (option_flag(L, "bold") ? CFE_BOLD : 0) | (option_flag(L, "italic") ? CFE_ITALIC : 0)
                  | (option_flag(L, "strike") ? CFE_STRIKEOUT : 0) | (option_flag(L, "underline") ? CFE_UNDERLINE : 0);
    int font = MulDiv(size, style_int(L, "scale", 100), 100);
    runs[i] = (yaca_text_run){part, (int)len, effects, fmt.dwEffects & CFE_AUTOCOLOR ? CLR_INVALID : fmt.crTextColor,
        fmt.dwEffects & CFE_AUTOBACKCOLOR ? CLR_INVALID : fmt.crBackColor, span->mono, max(1, min(512, font)),
        MulDiv(style_int(L, "indent", 0), 1440, 96), 0, 0,
        columns ? style_int(L, "column", 0) : 0, columns ? style_int(L, "align", 0) : 0};
  }
  HWND window = handle->window;
  if (code) {
    RECT rect;
    int numerator = 0, denominator = 0;
    GetClientRect(window, &rect);
    SendMessageW(window, EM_GETZOOM, (WPARAM)&numerator, (LPARAM)&denominator);
    int available = max(scale(120), rect.right - scale(26));
    if (numerator && denominator) available = MulDiv(available, denominator, numerator);
    stops[0] = min(31500, MulDiv(available, 1440, g_dpi));
    runs[0].column = 1;
  } else if (columns && !grid_widths(window, runs, count, columns, stops)) {
    lua_pushboolean(L, 0);
    return 1;
  }
  LONG start = insert_end(handle);
  CHARRANGE selection = {start, start};
  document_message(window, EM_EXSETSEL, 0, (LPARAM)&selection);
  int ok = yaca_insert_runs(L, window, runs, (int)count, g_logfont_ui.lfFaceName, g_mono_face,
                            columns ? stops : NULL, palette(GRAY30, COLOR_WINDOWTEXT),
                            code ? palette(GRAY10, COLOR_WINDOW) : CLR_INVALID);
  LONG end = insert_end(handle);
  if (columns && ok && end > start) {
    handle->blocks = 1;
    /* Embedded row delimiters vary with the RichEdit version. Do not reuse linear text offsets. */
    lua_pushboolean(L, 1);
    return 1;
  }
  if (!ok || end - start != runs[count - 1].last) {
    if (end > start) {
      selection.cpMax = handle->above ? end : -1;
      document_message(window, EM_EXSETSEL, 0, (LPARAM)&selection);
      document_message(window, EM_REPLACESEL, FALSE, (LPARAM)L"");
    }
    lua_pushboolean(L, 0);
    return 1;
  }
  for (size_t i = 0; i < count; ++i) {
    spans[i].first = start + runs[i].first;
    spans[i].last = start + runs[i].last;
    remember_colors(handle, &spans[i]);
    if (stamps[i]) set_stamp(handle, spans[i].first, stamps[i]);
  }
  lua_pushboolean(L, 1);
  return 1;
}

/* Lua: ui_rich_append(id, text, style?) appends styled text to a RichEdit transcript.
 * @param L lua_State* Lua state holding the RichEdit id, UTF-8 text and a style table with optional bold, italic, mono, color, back, rail, bar, scale (percent), indent and tab (pixels).
 * @return int result 0 values.
 * @effect Inserts text and preserves selections. Follows output when at the bottom without a selection.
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
  CHARRANGE range, selection;
  LONG start, first = -1;
  ui_span run;
  int at_bottom = 0, percent, base_twips, offscreen = 0, held = 0;
  RECT area = {0};
  WCHAR *cursor;
  if (wide == NULL) return luaL_argerror(L, 2, "expected valid UTF-8 text");
  /* Callers pass LF line ends (Lua normalizes CRLF); RichEdit's paragraph mark is CR. */
  for (cursor = wide; *cursor; cursor++) {
    if (*cursor == L'\n') *cursor = L'\r';
  }
  if (!handle->flag) {
    if (handle->chat) at_bottom = !handle->paused;
    else {
      memset(&scroll, 0, sizeof(scroll));
      scroll.cbSize = sizeof(scroll);
      scroll.fMask = SIF_ALL;
      GetScrollInfo(handle->window, SB_VERT, &scroll);
      at_bottom = scroll.nMax <= (int)scroll.nPage || scroll.nPos + (int)scroll.nPage >= scroll.nMax - scale(4);
    }
    document_message(handle->window, EM_EXGETSEL, 0, (LPARAM)&selection);
    if (!at_bottom || selection.cpMin != selection.cpMax)
      first = remember_view(handle->window, &position);
    if (handle->chat && handle->paused && !GetUpdateRect(handle->window, NULL, FALSE) &&
        GetClientRect(handle->window, &area)) {
      POINTL end_point = {0, 0};
      document_message(handle->window, EM_POSFROMCHAR, (WPARAM)&end_point, rich_length(handle->window));
      offscreen = end_point.y > area.bottom + scale(64);
    }
    held = redraw_hold(handle->window);
  }
  start = insert_end(handle);
  range.cpMin = range.cpMax = start;
  document_message(handle->window, EM_EXSETSEL, 0, (LPARAM)&range);
  memset(&format, 0, sizeof(format));
  format.cbSize = sizeof(format);
  format.dwMask = CFM_BOLD | CFM_ITALIC | CFM_STRIKEOUT | CFM_UNDERLINE | CFM_COLOR | CFM_FACE | CFM_SIZE | CFM_BACKCOLOR | CFM_CHARSET;
  format.bCharSet = DEFAULT_CHARSET;
  if (option_flag(L, "bold")) format.dwEffects |= CFE_BOLD;
  if (option_flag(L, "italic")) format.dwEffects |= CFE_ITALIC;
  if (option_flag(L, "strike")) format.dwEffects |= CFE_STRIKEOUT;
  if (option_flag(L, "underline")) format.dwEffects |= CFE_UNDERLINE;
  style_pair(L, "color", run.color);
  style_pair(L, "back", run.back);
  style_pair(L, "rail", run.rail);
  style_pair(L, "bar", run.bar);
  percent = style_int(L, "scale", 100);
  rich_colors(&format, &run);
  base_twips = MulDiv(g_logfont_ui.lfHeight < 0 ? -g_logfont_ui.lfHeight : g_logfont_ui.lfHeight, 1440, g_dpi);
  format.yHeight = MulDiv(base_twips, percent, 100);
  wcsncpy(format.szFaceName, option_flag(L, "mono") ? g_mono_face : g_logfont_ui.lfFaceName, LF_FACESIZE - 1);
  SendMessageW(handle->window, EM_SETCHARFORMAT, SCF_SELECTION, (LPARAM)&format);
  document_message(handle->window, EM_REPLACESEL, FALSE, (LPARAM)wide);
  /* Leading paragraph marks end the previous paragraph, which keeps its own indent. */
  for (cursor = wide; *cursor == L'\r'; cursor++) start++;
  free(wide);
  /* Replacement leaves the caret at the actual end, including RichEdit newline normalization. */
  document_message(handle->window, EM_EXGETSEL, 0, (LPARAM)&range);
  range.cpMin = min(start, range.cpMax);
  run.first = start;
  run.last = range.cpMax;
  run.mono = option_flag(L, "mono");
  run.action = style_int(L, "action", 0);
  remember_colors(handle, &run);
  if (run.action > 0 && lua_istable(L, 3)) {
    lua_getfield(L, 3, "stamp");
    if (lua_type(L, -1) == LUA_TSTRING) set_stamp(handle, run.first, lua_tostring(L, -1));
    lua_pop(L, 1);
  }
  document_message(handle->window, EM_EXSETSEL, 0, (LPARAM)&range);
  memset(&paragraph, 0, sizeof(paragraph));
  paragraph.cbSize = sizeof(paragraph);
  paragraph.dwMask = PFM_STARTINDENT | PFM_SPACEAFTER;
  paragraph.dySpaceAfter = 28;
  paragraph.dxStartIndent = MulDiv(style_int(L, "indent", 0), 1440, 96);
  if (style_int(L, "tab", 0) > 0) {
    /* One explicit stop lines up label and value pairs. Tab stops exist since RichEdit 1.0. */
    paragraph.dwMask |= PFM_TABSTOPS;
    paragraph.cTabCount = 1;
    paragraph.rgxTabs[0] = MulDiv(style_int(L, "tab", 0), 1440, 96);
  }
  SendMessageW(handle->window, EM_SETPARAFORMAT, 0, (LPARAM)&paragraph);
  range.cpMin = range.cpMax;
  document_message(handle->window, EM_EXSETSEL, 0, (LPARAM)&range);
  if (handle->flag) return 0;
  if (selection.cpMin != selection.cpMax) {
    document_message(handle->window, EM_EXSETSEL, 0, (LPARAM)&selection);
    at_bottom = 0;
  }
  if (!at_bottom) restore_view(handle->window, &position, first);
  else follow_bottom(handle);
  redraw_release(handle->window, held);
  if (offscreen) {
    RECT after;
    POINT anchor;
    if (GetClientRect(handle->window, &after) && EqualRect(&area, &after) &&
        remember_view(handle->window, &anchor) == first && anchor.x == position.x && anchor.y == position.y) {
      /* No previous damage, new text below the viewport and no reflow of the visible rectangle. */
      ValidateRect(handle->window, NULL);
      return 0;
    }
  }
  InvalidateRect(handle->window, NULL, FALSE);
  return 0;
}

/* Lua: ui_chat(id, operation) preserves scroll and selection across one compound edit.
 * @param L lua_State* Transcript handle and begin, end, immediate tail or animated follow action.
 * @return int result No values.
 * @effect Suspends redraw only for a synchronous batch. A manual follow clears a text selection.
 * @error Rejects non-text controls and unknown requests.
 */
static int l_ui_chat(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  HWND window = handle->window;
  const char *op = luaL_checkstring(L, 2);
  luaL_argcheck(L, handle->kind == UI_RICH, 1, "expected RichEdit");
  if (!strcmp(op, "begin")) {
    /* Batches nest: only the outermost one saves the view and suspends painting. */
    if (handle->batch++) return 0;
    document_message(window, EM_EXGETSEL, 0, (LPARAM)&handle->saved_range);
    handle->saved_line = remember_view(window, &handle->saved_scroll);
    handle->flag = 1;
    handle->batch_held = redraw_hold(window);
  } else if (!strcmp(op, "end")) {
    if (!handle->batch || --handle->batch) return 0;
    int selection = handle->saved_range.cpMin != handle->saved_range.cpMax;
    if (selection) document_message(window, EM_EXSETSEL, 0, (LPARAM)&handle->saved_range);
    if (selection || handle->paused) restore_view(window, &handle->saved_scroll, handle->saved_line);
    else follow_bottom(handle);
    handle->flag = 0;
    redraw_release(window, handle->batch_held);
    handle->batch_held = 0;
    InvalidateRect(window, NULL, FALSE);
  } else if (!strcmp(op, "tail") || !strcmp(op, "follow")) {
    if (handle->paused) yaca_event_push("ui", (int)lua_tointeger(L, 1), "scroll", 0, NULL, 0);
    handle->paused = 0;
    handle->wheel = 0;
    if (GetWindowLongW(window, GWL_STYLE) & WS_HSCROLL) SendMessageW(window, WM_HSCROLL, SB_LEFT, 0);
    if (!strcmp(op, "tail")) { follow_bottom(handle); return 0; }
    SendMessageW(window, EM_SETSEL, (WPARAM)-1, -1);
    SCROLLINFO info = {0};
    info.cbSize = sizeof(info);
    info.fMask = SIF_ALL;
    if (!GetScrollInfo(window, SB_VERT, &info) ||
        !yaca_fx_start(window, YACA_SCROLL, info.nPos, max(0, info.nMax - (int)info.nPage + 1), 170, 0, NULL, NULL))
      SendMessageW(window, WM_VSCROLL, SB_BOTTOM, 0);
  } else return luaL_argerror(L, 2, "unknown transcript action");
  return 0;
}

/* Put one character back at a vertical position after text above it has changed.
 * @param window HWND Transcript whose layout is current.
 * @param at LONG Character that keeps its place.
 * @param y LONG Former vertical client position.
 * @return void result No return value.
 * @effect Scrolls by display lines, then by pixels where the scroll range is not scaled to 16 bits.
 */
static void place_anchor(HWND window, LONG at, LONG y)
{
  LONG line = (LONG)document_message(window, EM_EXLINEFROMCHAR, 0, at);
  LONG now = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
  if (line != now) SendMessageW(window, EM_LINESCROLL, 0, line - now);
  POINTL place = {0, 0};
  for (int i = 0; i < 400; ++i) {
    document_message(window, EM_POSFROMCHAR, (WPARAM)&place, at);
    now = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
    if (place.y >= y || now <= 0) break;
    SendMessageW(window, EM_LINESCROLL, 0, -1);
    if ((LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0) == now) break;
  }
  SCROLLINFO info = {.cbSize = sizeof(info), .fMask = SIF_RANGE};
  POINT origin = {0, 0};
  if (place.y != y && GetScrollInfo(window, SB_VERT, &info) && info.nMax < 65534 &&
      SendMessageW(window, EM_GETSCROLLPOS, 0, (LPARAM)&origin)) {
    origin.y = max(0, origin.y + place.y - y);
    SendMessageW(window, EM_SETSCROLLPOS, 0, (LPARAM)&origin);
  }
  clamp_end(window);
}

/* Free the state of an unfinished insertion together with the lists it still owns.
 * @param above ui_above* Allocated state.
 * @return void result No return value.
 * @ownership Releases every list and the record itself.
 */
static void release_above(ui_above *above)
{
  free(above->spans);
  free(above->heads);
  free(above->codes);
  free(above->figures);
  free(above);
}

/* Join the positions recorded for inserted text with those of the text below it.
 * @param handle ui_handle* Transcript holding the inserted part's lists.
 * @param above ui_above* Lists of the text below.
 * @param shift LONG Distance the text below has moved.
 * @param speakers int Speakers added by the insertion, which renumbers the later ones.
 * @return int result Nonzero on success. On failure no list is kept, so no command can reach the wrong text.
 * @ownership The handle owns the joined lists. The lists in above stay with their owner.
 */
static int join_above(ui_handle *handle, const ui_above *above, LONG shift, int speakers)
{
  size_t used = handle->used + above->used, count = handle->head_count + above->head_count;
  int blocks = handle->code_count + above->code_count, pictures = handle->figure_count + above->figure_count;
  ui_span *spans = realloc(handle->spans, max(used, (size_t)1) * sizeof(ui_span));
  if (spans) { handle->spans = spans; handle->capacity = max(used, (size_t)1); }
  ui_head *heads = realloc(handle->heads, max(count, (size_t)1) * sizeof(ui_head));
  if (heads) { handle->heads = heads; handle->head_capacity = max(count, (size_t)1); }
  LONG *codes = realloc(handle->codes, (size_t)max(blocks, 1) * 2 * sizeof(LONG));
  if (codes) { handle->codes = codes; handle->code_capacity = max(blocks, 1); }
  /* Insertion elsewhere relies on room for 128 pictures whenever the list exists. */
  LONG *figures = realloc(handle->figures, (size_t)max(pictures, 128) * sizeof(LONG));
  if (figures) handle->figures = figures;
  if (!spans || !heads || !codes || !figures) {
    handle->used = handle->head_count = 0;
    handle->code_count = handle->figure_count = 0;
    return 0;
  }
  for (size_t i = 0; i < above->used; ++i) {
    ui_span span = above->spans[i];
    if (span.first < above->cut) continue;
    span.first += shift;
    span.last += shift;
    if (span.action > 0) span.action += speakers;
    spans[handle->used++] = span;
  }
  for (size_t i = 0; i < above->head_count; ++i) {
    ui_head head = above->heads[i];
    head.first += shift;
    head.action += speakers;
    heads[handle->head_count++] = head;
  }
  for (int i = 0; i < 2 * above->code_count; ++i) codes[2 * handle->code_count + i] = above->codes[i] + shift;
  handle->code_count += above->code_count;
  for (int i = 0; i < above->figure_count; ++i) figures[handle->figure_count++] = above->figures[i] + shift;
  return 1;
}

/* Lua: ui_above(id, true, cut) starts inserting earlier messages at the start of a transcript, and
 * ui_above(id, false, speakers, trim) ends it. In between, text functions write above the shown text.
 * @param L lua_State* Transcript handle and phase. Starting takes the number of leading characters to
 *   remove, ending takes the number of inserted speakers and whether to drop the next paragraph mark.
 * @return int result No values when starting. When ending, the inserted length, the distance the text below
 *   has moved, and whether its positions were kept.
 * @effect Suspends painting in between and keeps the reader's place and selection.
 * @ownership The handle owns the state set aside until the insertion ends or the control is destroyed.
 * @error Raises for another control, a call out of order or exhausted memory.
 */
static int l_ui_above(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  HWND window = handle->window;
  luaL_argcheck(L, handle->kind == UI_RICH && handle->chat, 1, "expected a transcript");
  if (lua_toboolean(L, 2)) {
    LONG cut = (LONG)luaL_checkinteger(L, 3), length = rich_length(window);
    luaL_argcheck(L, cut >= 0 && cut <= length, 3, "invalid length");
    if (handle->above || handle->flag) return luaL_error(L, "the transcript is being changed");
    ui_above *above = calloc(1, sizeof(*above));
    if (!above) return luaL_error(L, "out of memory");
    hide_actions(handle);
    hide_code(handle);
    yaca_fx_cancel(window, YACA_SCROLL);
    document_message(window, EM_EXGETSEL, 0, (LPARAM)&above->selection);
    /* The removed line and the blank one after it cannot mark the place. The next line can. */
    LONG first = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
    LONG top = (LONG)SendMessageW(window, EM_LINEINDEX, first, 0);
    LONG anchor = min(length, max(top, cut ? cut + 2 : 0));
    POINTL place = {0, 0};
    document_message(window, EM_POSFROMCHAR, (WPARAM)&place, anchor);
    above->anchor = length - anchor;
    above->offset = place.y;
    above->cut = cut;
    above->below = length - cut;
    handle->flag = 1;
    above->held = redraw_hold(window);
    if (cut) {
      CHARRANGE range = {0, cut};
      document_message(window, EM_EXSETSEL, 0, (LPARAM)&range);
      document_message(window, EM_REPLACESEL, FALSE, (LPARAM)L"");
    }
    above->spans = handle->spans;
    above->used = handle->used;
    above->heads = handle->heads;
    above->head_count = handle->head_count;
    above->codes = handle->codes;
    above->code_count = handle->code_count;
    above->figures = handle->figures;
    above->figure_count = handle->figure_count;
    handle->spans = NULL;
    handle->heads = NULL;
    handle->codes = handle->figures = NULL;
    handle->used = handle->capacity = handle->head_count = handle->head_capacity = 0;
    handle->code_count = handle->code_capacity = handle->figure_count = 0;
    handle->above = above;
    return 0;
  }
  ui_above *above = handle->above;
  int speakers = (int)luaL_checkinteger(L, 3);
  if (!above) return luaL_error(L, "no insertion is open");
  LONG at = insert_end(handle), trimmed = 0;
  if (lua_toboolean(L, 4) && above->below) {
    /* The inserted text already ends its last paragraph. */
    CHARRANGE mark = {at, at + 1};
    document_message(window, EM_EXSETSEL, 0, (LPARAM)&mark);
    document_message(window, EM_REPLACESEL, FALSE, (LPARAM)L"");
    trimmed = at + above->below - rich_length(window);
  }
  handle->above = NULL;
  LONG length = rich_length(window), shift = at - above->cut - trimmed;
  int joined = join_above(handle, above, shift, speakers);
  CHARRANGE range = above->selection;
  range.cpMin = min(length, max(at, range.cpMin + shift));
  range.cpMax = min(length, max(range.cpMin, range.cpMax + shift));
  document_message(window, EM_EXSETSEL, 0, (LPARAM)&range);
  LONG anchor = max(0, length - above->anchor), offset = above->offset;
  int held = above->held;
  release_above(above);
  place_anchor(window, anchor, offset);
  handle->flag = 0;
  redraw_release(window, held);
  /* As after recoloring, the first scroll on a long page can round past the requested line. */
  POINTL place = {0, 0};
  document_message(window, EM_POSFROMCHAR, (WPARAM)&place, anchor);
  if (place.y != offset) place_anchor(window, anchor, offset);
  InvalidateRect(window, NULL, TRUE);
  track_reader(handle_id(window), 0);
  lua_pushinteger(L, at);
  lua_pushinteger(L, shift);
  lua_pushboolean(L, joined);
  return 3;
}

/* Lua: ui_rich_top(id) restores the first line after loading a read-only document.
 * @param L lua_State* Stack containing a live RichEdit handle.
 * @return int result No values.
 * @effect Moves the caret and scrolls to the top.
 * @error Raises for an invalid control.
 */
static int l_ui_rich_top(lua_State *L)
{
  HWND window = check_handle(L, 1)->window;
  SendMessageW(window, EM_SETSEL, 0, 0);
  SendMessageW(window, WM_VSCROLL, SB_TOP, 0);
  return 0;
}

/* Lua: ui_markdown_file(owner, title, kind) opens an existing document or confirms a save destination.
 * @param L lua_State* Owner, localized title and optional Lua, archive, source, picture or save mode.
 * @return int result Selected absolute path, nil on cancel, or nil and a dialog diagnostic.
 * @effect Opens a file picker restricted to existing documents. No file is opened here.
 * @ownership The caption and path buffer are released before returning.
 * @error Raises for an invalid window, title or allocation failure.
 */
static int l_ui_markdown_file(lua_State *L)
{
  OPENFILENAMEW open;
  WCHAR path[32768] = {0};
  ZeroMemory(&open, sizeof(open));
  open.lStructSize = sizeof(open);
  open.hwndOwner = check_handle(L, 1)->window;
  WCHAR *title = yaca_check_wide(L, 2);
  open.lpstrTitle = title;
  open.lpstrFile = path;
  open.nMaxFile = 32768;
  open.lpstrFilter = L"Markdown (*.md, *.markdown, *.mdown)\0*.md;*.markdown;*.mdown\0*.*\0*.*\0";
  open.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_HIDEREADONLY | OFN_NOCHANGEDIR | OFN_EXPLORER;
  const char *kind = luaL_optstring(L, 3, "markdown");
  int save = !strcmp(kind, "save");
  if (!strcmp(kind, "lua")) open.lpstrFilter = L"Lua (*.lua)\0*.lua\0*.*\0*.*\0";
  if (!strcmp(kind, "picture")) open.lpstrFilter = L"PNG, JPEG\0*.png;*.jpg;*.jpeg\0*.*\0*.*\0";
  if (!strcmp(kind, "path")) open.lpstrFilter = L"*.*\0*.*\0";
  if (!strcmp(kind, "zip")) open.lpstrFilter = L"ZIP, RAR, TAR, TGZ, CAB\0*.zip;*.rar;*.tar;*.tar.gz;*.tgz;*.cab\0*.*\0*.*\0";
  if (!strcmp(kind, "source") || save) open.lpstrFilter = L"*.*\0*.*\0Lua (*.lua)\0*.lua\0";
  if (save) open.Flags = (open.Flags & ~OFN_FILEMUSTEXIST) | OFN_OVERWRITEPROMPT | OFN_NOREADONLYRETURN;
  file_dialog_fn show = (file_dialog_fn)(void *)dialog_api(save ? "GetSaveFileNameW" : "GetOpenFileNameW");
  dialog_error_fn failure = (dialog_error_fn)(void *)dialog_api("CommDlgExtendedError");
  BOOL ok = show && show(&open);
  DWORD error = ok ? 0 : show && failure ? failure() : ERROR_CALL_NOT_IMPLEMENTED;
  free(title);
  if (ok) yaca_push_wide(L, path, -1);
  else {
    lua_pushnil(L);
    if (error) {
      lua_pushfstring(L, "Open file (%d)", (int)error);
      return 2;
    }
  }
  return 1;
}

/* Lua: ui_tokens(id, spans, from?) replaces only text attributes without rewriting the user's document.
 * @param L lua_State* Source or terminal RichEdit, bounded UTF-16 color runs and optional terminal suffix start.
 * @return int result No values.
 * @effect Batches layout and suspends undo during decoration. Restores selection, scroll position and change mask.
 * @ownership Balances successful freezes and releases the document on every supported path.
 * @error Rejects stale handles and malformed span lists before entering the paint operation.
 */
static int l_ui_tokens(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  luaL_argcheck(L, handle->code || handle->terminal, 1, "expected a source or terminal control");
  luaL_checktype(L, 2, LUA_TTABLE);
  LONG from = handle->terminal ? (LONG)luaL_optinteger(L, 3, 0) : 0;
  if (handle->terminal && handle->composing) return 0;
  int count = min(8192, (int)lua_rawlen(L, 2));
  for (int i = 1; i <= count; ++i) {
    lua_rawgeti(L, 2, i);
    luaL_checktype(L, -1, LUA_TTABLE);
    lua_pop(L, 1);
  }
  HWND window = handle->window;
  ITextDocument *doc = rich_document(window);
  LONG undo = 0;
  if (!doc) return 0;
  if (FAILED(doc->lpVtbl->Undo(doc, tomSuspend, &undo))) { doc->lpVtbl->Release(doc); return 0; }
  CHARRANGE selection, range = {from, -1};
  POINT position = {0};
  DWORD mask = (DWORD)SendMessageW(window, EM_SETEVENTMASK, 0, 0);
  document_message(window, EM_EXGETSEL, 0, (LPARAM)&selection);
  LONG first_line = remember_view(window, &position);
  int held = redraw_hold(window);
  /* WM_SETREDRAW alone still makes RichEdit lay out the document for every color range. */
  LONG depth = 0;
  int frozen = count > 0 && SUCCEEDED(doc->lpVtbl->Freeze(doc, &depth));
  SendMessageW(window, EM_SETBKGNDCOLOR, 0, palette(CANVAS, COLOR_WINDOW));
  CHARFORMAT2W format = {0};
  format.cbSize = sizeof(format);
  format.dwMask = CFM_FACE | CFM_COLOR | CFM_BOLD | CFM_ITALIC | CFM_UNDERLINE | CFM_BACKCOLOR;
  format.crTextColor = palette(INK, COLOR_WINDOWTEXT);
  format.dwEffects = CFE_AUTOBACKCOLOR;
  wcsncpy(format.szFaceName, g_mono_face, LF_FACESIZE - 1);
  document_message(window, EM_EXSETSEL, 0, (LPARAM)&range);
  SendMessageW(window, EM_SETCHARFORMAT, SCF_SELECTION, (LPARAM)&format);
  format.dwMask = CFM_COLOR | CFM_BOLD | CFM_ITALIC;
  for (int i = 1; i <= count && !g_contrast; ++i) {
    int values[6];
    lua_rawgeti(L, 2, i);
    for (int n = 0; n < 6; ++n) {
      lua_rawgeti(L, -1, n + 1);
      values[n] = (int)lua_tointeger(L, -1);
      lua_pop(L, 1);
    }
    lua_pop(L, 1);
    range.cpMin = values[0];
    range.cpMax = values[1];
    int color = values[g_dark ? 3 : 2];
    format.crTextColor = RGB(color >> 16, color >> 8, color);
    format.dwEffects = (values[4] ? CFE_BOLD : 0) | (values[5] ? CFE_ITALIC : 0);
    document_message(window, EM_EXSETSEL, 0, (LPARAM)&range);
    SendMessageW(window, EM_SETCHARFORMAT, SCF_SELECTION, (LPARAM)&format);
  }
  document_message(window, EM_EXSETSEL, 0, (LPARAM)&selection);
  if (frozen) doc->lpVtbl->Unfreeze(doc, &depth);
  doc->lpVtbl->Undo(doc, tomResume, &undo);
  doc->lpVtbl->Release(doc);
  SendMessageW(window, EM_SETEVENTMASK, 0, mask);
  redraw_release(window, held);
  restore_view(window, &position, first_line);
  /* On a long page the first scroll after thawing can round past the requested line.
     Correct the residual in display lines without applying the scaled pixel offset again. */
  LONG current = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
  if (current != first_line) {
    SendMessageW(window, EM_LINESCROLL, 0, first_line - current);
    if (first_line > current) clamp_end(window);
  }
  InvalidateRect(window, NULL, FALSE);
  return 0;
}

/* Lua: ui_rich_length(id) returns the transcript length in RichEdit character positions.
 * While earlier messages are inserted at the start, only the inserted part counts.
 * @param L lua_State* Lua state holding the RichEdit id.
 * @return int result 1 value: character count.
 */
static int l_ui_rich_length(lua_State *L)
{
  lua_pushinteger(L, insert_end(check_handle(L, 1)));
  return 1;
}

/* Lua: ui_rich_truncate(id, position) deletes everything from a character position to the end.
 * @param L lua_State* Lua state holding the RichEdit id and the 0-based position.
 * @return int result 0 values.
 * @effect Removes transcript text and retains selections wholly before the replaced tail. While earlier
 *   messages are inserted at the start, only the inserted part is removed.
 */
static int l_ui_rich_truncate(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  CHARRANGE range, selection;
  POINT position;
  range.cpMin = (LONG)luaL_checkinteger(L, 2);
  range.cpMax = handle->above ? insert_end(handle) : -1;
  if (!range.cpMin && !handle->above) handle->blocks = 0;
  while (handle->figure_count && handle->figures[handle->figure_count - 1] >= range.cpMin)
    --handle->figure_count;
  while (handle->used && handle->spans[handle->used - 1].first >= range.cpMin) --handle->used;
  if (handle->used && handle->spans[handle->used - 1].last > range.cpMin)
    handle->spans[handle->used - 1].last = range.cpMin;
  while (handle->head_count && handle->heads[handle->head_count - 1].first >= range.cpMin) --handle->head_count;
  if (handle->row_hot) {
    int keep = 0;
    for (size_t i = 0; i < handle->head_count; ++i)
      if (handle->heads[i].action == handle->row_hot) { keep = 1; break; }
    if (!keep) hide_actions(handle);
  }
  while (handle->code_count && handle->codes[2 * (handle->code_count - 1)] >= range.cpMin) --handle->code_count;
  if (handle->code_hot > handle->code_count) {
    handle->code_hot = 0;
    if (handle->code_button) ShowWindow(g_handles[handle->code_button].window, SW_HIDE);
  }
  if (!handle->head_count && !handle->above) handle->stamps = 0;
  if (!handle->used && !handle->above) handle->rails = 0;
  document_message(handle->window, EM_EXGETSEL, 0, (LPARAM)&selection);
  LONG first = remember_view(handle->window, &position);
  int held = handle->flag ? 0 : redraw_hold(handle->window);
  document_message(handle->window, EM_EXSETSEL, 0, (LPARAM)&range);
  document_message(handle->window, EM_REPLACESEL, FALSE, (LPARAM)L"");
  if (handle->flag) return 0;
  if (selection.cpMin != selection.cpMax && selection.cpMax <= range.cpMin)
    document_message(handle->window, EM_EXSETSEL, 0, (LPARAM)&selection);
  redraw_release(handle->window, held);
  restore_view(handle->window, &position, first);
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

/* Lua: ui_menu(window_id, spec) installs a native Windows menu bar.
 * @param L lua_State* Lua state holding the window id and an array of menu groups with command entries.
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
  style_menu(handle->window);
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

/* Lua: ui_message(owner_id, title, text, kind, quiet) shows a modal message box.
 * @param L lua_State* Owner id (zero for none), title, body, kind including restart for an application-branded
 *                    confirmation, and true when yaca has already played its own cue. The box then shows the
 *                    same system icon without the system sound, so the user does not hear two cues.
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
  else if (strcmp(kind, "yesno") == 0) flags = MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2;
  else if (strcmp(kind, "yesnocancel") == 0) flags = MB_YESNOCANCEL | MB_ICONQUESTION;
  else if (strcmp(kind, "okcancel") == 0) flags = MB_OKCANCEL | MB_ICONQUESTION;
  if (strcmp(kind, "restart") && lua_toboolean(L, 5)) {
    MSGBOXPARAMSW box = {0};
    UINT icon = flags & MB_ICONMASK;
    box.cbSize = sizeof(box);
    box.hwndOwner = owner;
    box.hInstance = NULL;
    box.lpszText = text;
    box.lpszCaption = title;
    box.dwStyle = (flags & ~MB_ICONMASK) | MB_USERICON;
    box.lpszIcon = icon == MB_ICONWARNING ? IDI_WARNING : icon == MB_ICONERROR ? IDI_ERROR
                 : icon == MB_ICONQUESTION ? IDI_QUESTION : IDI_INFORMATION;
    answer = MessageBoxIndirectW(&box);
  } else if (!strcmp(kind, "restart")) {
    MSGBOXPARAMSW box = {0};
    box.cbSize = sizeof(box);
    box.hwndOwner = owner;
    box.hInstance = GetModuleHandleW(NULL);
    box.lpszText = text;
    box.lpszCaption = title;
    box.dwStyle = MB_YESNO | MB_DEFBUTTON2 | MB_USERICON;
    box.lpszIcon = MAKEINTRESOURCEW(1);
    answer = MessageBoxIndirectW(&box);
  } else answer = MessageBoxW(owner, text, title, flags);
  free(title);
  free(text);
  if (answer == IDYES) lua_pushliteral(L, "yes");
  else if (answer == IDNO) lua_pushliteral(L, "no");
  else if (answer == IDCANCEL) lua_pushliteral(L, "cancel");
  else lua_pushliteral(L, "ok");
  return 1;
}

/* Lua: ui_tree(id, operation, item, text, key, expandable, icon) manages native workspace tree nodes.
 * @param L lua_State* Tree, verb, parent or node, optional text or tone, key, child indicator and image index.
 * @return int result Native node identity on insertion, otherwise no return value.
 * @effect Changes only the browser's node hierarchy, captions and selection, without opening a file.
 * @ownership The tree copies captions and owns its nodes until reset or destruction.
 * @error Raises for invalid controls or captions.
 */
static int l_ui_tree(lua_State *L)
{
  ui_handle *control = check_handle(L, 1);
  luaL_argcheck(L, control->kind == UI_TREE, 1, "expected tree");
  HWND tree = control->window;
  const char *verb = luaL_checkstring(L, 2);
  if (!strcmp(verb, "action")) {
    int serial = (int)luaL_optinteger(L, 3, 0);
    if (control->row_action != serial) {
      control->row_action = serial;
      InvalidateRect(tree, NULL, FALSE);
    }
    return 0;
  }
  if (!strcmp(verb, "live")) {
    luaL_checktype(L, 3, LUA_TTABLE);
    breath_set *set = breath_find(tree, 1);
    if (!set) return 0;
    breath_restore(set);
    set->count = 0;
    for (lua_Integer i = 1; set->count < BREATH_ITEMS; ++i) {
      if (lua_rawgeti(L, 3, i) == LUA_TNIL) { lua_pop(L, 1); break; }
      set->items[set->count++] = (HTREEITEM)(INT_PTR)lua_tointeger(L, -1);
      lua_pop(L, 1);
    }
    set->phase = 0;
    breath_show(set, 0);
    if (set->count && g_motion) SetTimer(tree, BREATH_TIMER, 160, NULL);
    else {
      KillTimer(tree, BREATH_TIMER);
      if (!set->count) set->tree = NULL;
    }
    return 0;
  }
  HTREEITEM item = (HTREEITEM)(INT_PTR)luaL_optinteger(L, 3, 0);
  if (!strcmp(verb, "add")) {
    TVINSERTSTRUCTW line;
    ZeroMemory(&line, sizeof(line));
    line.hParent = item ? item : TVI_ROOT;
    line.hInsertAfter = TVI_LAST;
    line.item.mask = TVIF_TEXT | TVIF_PARAM | TVIF_CHILDREN;
    if (lua_isinteger(L, 7)) {
      line.item.mask |= TVIF_IMAGE | TVIF_SELECTEDIMAGE;
      line.item.iSelectedImage = line.item.iImage = (int)lua_tointeger(L, 7);
      if (workspace_chat(line.item.iImage) && GetPropW(tree, L"YacaWorkspaceProc")) {
        line.item.mask |= TVIF_INTEGRAL;
        line.itemex.iIntegral = 2;
      }
    }
    line.item.lParam = (LPARAM)luaL_checkinteger(L, 5);
    line.item.cChildren = lua_toboolean(L, 6);
    line.item.pszText = yaca_check_wide(L, 4);
    LRESULT created = SendMessageW(tree, TVM_INSERTITEMW, 0, (LPARAM)&line);
    free(line.item.pszText);
    lua_pushinteger(L, (lua_Integer)created);
    return 1;
  }
  if (!strcmp(verb, "clear")) TreeView_DeleteAllItems(tree);
  else if (!strcmp(verb, "tone")) {
    int tone = (int)luaL_checkinteger(L, 4);
    luaL_argcheck(L, tone >= 0 && tone <= TREE_ACTIVE, 4, "invalid workspace tone");
    TVITEMW row = {0};
    row.mask = TVIF_IMAGE;
    row.hItem = item;
    if (TreeView_GetItem(tree, &row) && row.iImage >= 0) {
      row.mask = TVIF_IMAGE | TVIF_SELECTEDIMAGE;
      row.iImage = row.iSelectedImage = row.iImage % TREE_SHAPES + tone * TREE_SHAPES;
      TreeView_SetItem(tree, &row);
    }
  }
  else if (!strcmp(verb, "label")) {
    TVITEMW value;
    ZeroMemory(&value, sizeof(value));
    value.mask = TVIF_TEXT;
    value.hItem = item;
    value.pszText = yaca_check_wide(L, 4);
    SendMessageW(tree, TVM_SETITEMW, 0, (LPARAM)&value);
    free(value.pszText);
  }
  else if (!strcmp(verb, "select")) TreeView_SelectItem(tree, item);
  else if (!strcmp(verb, "expand")) TreeView_Expand(tree, item, TVE_EXPAND);
  else if (!strcmp(verb, "leaf")) {
    TVITEMW leaf;
    ZeroMemory(&leaf, sizeof(leaf));
    leaf.mask = TVIF_CHILDREN;
    leaf.hItem = item;
    SendMessageW(tree, TVM_SETITEMW, 0, (LPARAM)&leaf);
  }
  return 0;
}

/* @struct dialog_scan Collects this thread's open top-level windows for ui_dialogs.
 * @field L lua_State* State whose top holds the result array.
 * @field count int Entries written so far.
 * @field main HWND Application frame, which is not reported.
 * @field text WCHAR[1024] Text gathered from the current dialog's static children.
 * @field used int Characters stored in text.
 */
typedef struct dialog_scan {
  lua_State *L;
  int count;
  HWND main;
  WCHAR text[1024];
  int used;
} dialog_scan;

/* Gather the visible caption of one static child of a standard dialog, such as a message box body.
 * @param child HWND Child window of the dialog.
 * @param data LPARAM Pointer to the active dialog_scan.
 * @return BOOL result TRUE to continue enumerating.
 * @effect Appends the child's text, separated by spaces, until the buffer is full.
 */
static BOOL CALLBACK dialog_text(HWND child, LPARAM data)
{
  dialog_scan *scan = (dialog_scan *)data;
  WCHAR name[32];
  if (!IsWindowVisible(child) || !GetClassNameW(child, name, 32) || lstrcmpiW(name, L"Static")) return TRUE;
  int room = (int)(sizeof(scan->text) / sizeof(WCHAR)) - scan->used - 2;
  if (room <= 0) return FALSE;
  if (scan->used) scan->text[scan->used++] = L' ';
  int got = GetWindowTextW(child, scan->text + scan->used, room);
  scan->used += got > 0 ? got : 0;
  scan->text[scan->used] = 0;
  return TRUE;
}

/* Report one visible top-level window of this thread: a message box, a modal form or another popup.
 * @param window HWND Top-level window owned by the UI thread.
 * @param data LPARAM Pointer to the active dialog_scan.
 * @return BOOL result TRUE to continue enumerating.
 * @effect Appends {title, text, kind} to the result array. Menus, hints and the frame are skipped.
 */
static BOOL CALLBACK dialog_window(HWND window, LPARAM data)
{
  dialog_scan *scan = (dialog_scan *)data;
  WCHAR name[64], title[256];
  if (window == scan->main || !IsWindowVisible(window) || !GetClassNameW(window, name, 64)) return TRUE;
  int message = !lstrcmpW(name, L"#32770");
  if (!message && !(GetWindowLongW(window, GWL_STYLE) & WS_CAPTION)) return TRUE;
  GetWindowTextW(window, title, 256);
  scan->used = 0;
  scan->text[0] = 0;
  if (message) EnumChildWindows(window, dialog_text, data);
  lua_createtable(scan->L, 0, 3);
  yaca_push_wide(scan->L, title, -1);
  lua_setfield(scan->L, -2, "title");
  yaca_push_wide(scan->L, scan->text, scan->used);
  lua_setfield(scan->L, -2, "text");
  lua_pushstring(scan->L, message ? "message" : IsWindowEnabled(scan->main) ? "window" : "modal");
  lua_setfield(scan->L, -2, "kind");
  lua_rawseti(scan->L, -2, ++scan->count);
  return TRUE;
}

/* @struct audit_scan Collects layout defects for ui_audit.
 * @field L lua_State* State whose top holds the result array.
 * @field count int Entries written so far.
 */
typedef struct audit_scan {
  lua_State *L;
  int count;
} audit_scan;

/* Append one layout defect to the audit result.
 * @param scan audit_scan* Active scan.
 * @param window HWND Offending control.
 * @param kind const_char* caption, label or outside.
 * @return void result No return value.
 * @effect Pushes {kind, text, owner} into the result array.
 */
static void audit_report(audit_scan *scan, HWND window, const char *kind)
{
  WCHAR text[256], owner[128];
  int id = handle_id(window);
  LONG style = GetWindowLongW(window, GWL_STYLE);
  /* Never expose password fields or user-editable input contents to UI layout audits. */
  if (style & ES_PASSWORD) wcscpy(text, L"<password>");
  else if (id && (g_handles[id].kind == UI_EDIT || g_handles[id].kind == UI_INPUT || g_handles[id].kind == UI_MULTILINE))
    wcscpy(text, L"<edit>");
  else GetWindowTextW(window, text, 256);
  owner[0] = 0;
  HWND form = GetParent(window);
  while (form && !GetWindowTextW(form, owner, 128)) form = GetParent(form);
  lua_createtable(scan->L, 0, 3);
  lua_pushstring(scan->L, kind);
  lua_setfield(scan->L, -2, "kind");
  yaca_push_wide(scan->L, text, -1);
  lua_setfield(scan->L, -2, "text");
  yaca_push_wide(scan->L, owner, -1);
  lua_setfield(scan->L, -2, "owner");
  lua_rawseti(scan->L, -2, ++scan->count);
}

/* Report the entries of a drop-down that do not fit into its closed field, whichever is selected now.
 * Entries with an icon are names of models and services. They may be of any length and are left out.
 * @param scan audit_scan* Active scan.
 * @param window HWND Drop-down control.
 * @param width int Client width in pixels.
 * @return void result No return value.
 * @effect Reports the control once when a fixed choice would lose words.
 */
static void audit_options(audit_scan *scan, HWND window, int width)
{
  HDC dc = GetDC(window);
  if (!dc) return;
  HGDIOBJ previous = SelectObject(dc, g_font_ui);
  int count = (int)SendMessageW(window, CB_GETCOUNT, 0, 0), lost = 0;
  for (int i = 0; i < count && !lost; ++i) {
    WCHAR text[512];
    SIZE size;
    LRESULT length = SendMessageW(window, CB_GETLBTEXTLEN, i, 0);
    if (length < 0 || length >= 512 || (SendMessageW(window, CB_GETITEMDATA, i, 0) & 0xffff)) continue;
    SendMessageW(window, CB_GETLBTEXT, i, (LPARAM)text);
    lost = GetTextExtentPoint32W(dc, text, (int)length, &size) && size.cx > width - scale(COMBO_TEXT_LEFT) - scale(COMBO_TEXT_RIGHT);
  }
  SelectObject(dc, previous);
  ReleaseDC(window, dc);
  if (lost) audit_report(scan, window, "option");
}

/* Check one visible control for a shortened caption, a cut-off label or a horizontal overflow.
 * @param window HWND Descendant of the audited frame.
 * @param data LPARAM Pointer to the active audit_scan.
 * @return BOOL result TRUE to continue enumerating.
 * @effect Reports each defect once.
 */
static BOOL CALLBACK audit_control(HWND window, LPARAM data)
{
  audit_scan *scan = (audit_scan *)data;
  int id = handle_id(window);
  if (!id || !IsWindowVisible(window)) return TRUE;
  ui_handle *h = &g_handles[id];
  RECT box, parent_box;
  GetClientRect(window, &box);
  if (h->clipped) { audit_report(scan, window, "caption"); return TRUE; }
  if (h->kind == UI_COMBO) audit_options(scan, window, box.right);
  LONG style = GetWindowLongW(window, GWL_STYLE);
  if (h->kind == UI_LABEL && !(style & (SS_ENDELLIPSIS | SS_PATHELLIPSIS | SS_WORDELLIPSIS)) && box.right > 0) {
    WCHAR text[1024];
    int length = GetWindowTextW(window, text, 1024);
    HDC dc = length > 0 ? GetDC(window) : NULL;
    if (dc) {
      HGDIOBJ previous = SelectObject(dc, (HFONT)SendMessageW(window, WM_GETFONT, 0, 0));
      RECT need = {0, 0, box.right, 0};
      DrawTextW(dc, text, length, &need, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX | DT_EDITCONTROL);
      SelectObject(dc, previous);
      ReleaseDC(window, dc);
      if (need.bottom > box.bottom + 1 || need.right > box.right + 1) { audit_report(scan, window, "label"); return TRUE; }
    }
  }
  HWND parent = GetParent(window);
  if (parent && !(GetWindowLongW(parent, GWL_STYLE) & WS_HSCROLL) && GetClientRect(parent, &parent_box)) {
    RECT on_parent;
    GetWindowRect(window, &on_parent);
    MapWindowPoints(NULL, parent, (POINT *)&on_parent, 2);
    if (on_parent.right > parent_box.right + 1 && h->kind != UI_RICH && h->kind != UI_WINDOW) audit_report(scan, window, "outside");
  }
  return TRUE;
}

/* Lua: ui_audit(frame) reports visible controls whose text or position does not fit.
 * @param L lua_State* Application frame or form handle.
 * @return int result One array of {kind, text, owner}: caption (a shortened command or choice), option (a choice of a
 *                    drop-down that would be shortened), label (wrapped text cut off) or outside (beyond the right edge of its parent).
 * @effect Repaints the frame synchronously so every caption is measured with its current size.
 * @error Raises for an invalid handle.
 */
static int l_ui_audit(lua_State *L)
{
  HWND root = check_handle(L, 1)->window;
  RedrawWindow(root, NULL, NULL, RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN);
  audit_scan scan = {L, 0};
  lua_newtable(L);
  EnumChildWindows(root, audit_control, (LPARAM)&scan);
  return 1;
}

/* Lua: ui_natural(id) measures the width at which a label, a check or option button or a drop-down shows all of its text.
 * @param L lua_State* Handle of the control.
 * @return int result Width in 96-DPI units: the text of a label, that of a button with its mark, or the longest entry
 *                    of a drop-down with its frame.
 * @effect Reads text and font only.
 * @error Raises for an invalid handle.
 */
static int l_ui_natural(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  HWND window = handle->window;
  int combo = handle->kind == UI_COMBO, widest = 0;
  int count = combo ? (int)SendMessageW(window, CB_GETCOUNT, 0, 0) : 1;
  HFONT font = combo ? g_font_ui : (HFONT)SendMessageW(window, WM_GETFONT, 0, 0);
  HDC dc = GetDC(window);
  HGDIOBJ previous = dc ? SelectObject(dc, font) : NULL;
  for (int i = 0; dc && i < count; ++i) {
    WCHAR text[512];
    SIZE size;
    LRESULT length = combo ? SendMessageW(window, CB_GETLBTEXTLEN, i, 0) : GetWindowTextW(window, text, 512);
    if (length < 0 || length >= 512) continue;
    if (combo) SendMessageW(window, CB_GETLBTEXT, i, (LPARAM)text);
    if (GetTextExtentPoint32W(dc, text, (int)length, &size)) widest = max(widest, size.cx);
  }
  if (dc) {
    SelectObject(dc, previous);
    ReleaseDC(window, dc);
  }
  lua_pushinteger(L, (widest * 96 + g_dpi - 1) / g_dpi + 1 + (combo ? COMBO_FRAME : handle->kind == UI_LABEL ? 0 : 28));
  return 1;
}

/* Lua: ui_dialogs(frame) lists what a user sees on top of the application: message boxes and other windows.
 * @param L lua_State* Application frame handle, excluded from the result.
 * @return int result One array of {title, text, kind} tables, kind being message, modal or window.
 * @effect Reads window state only; nothing is activated or closed.
 * @error Raises for an invalid frame handle.
 */
static int l_ui_dialogs(lua_State *L)
{
  dialog_scan scan;
  ZeroMemory(&scan, sizeof(scan));
  scan.L = L;
  scan.main = check_handle(L, 1)->window;
  lua_newtable(L);
  EnumThreadWindows(GetCurrentThreadId(), dialog_window, (LPARAM)&scan);
  return 1;
}

/* Lua: ui_painting(id) reports whether a transcript is actually on screen and painting.
 * @param L lua_State* RichEdit handle.
 * @return int result One string: painting, suspended (inside a batch) or hidden.
 * @effect Reads state only.
 * @error Raises for an invalid handle.
 */
static int l_ui_painting(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  if (handle->batch) lua_pushliteral(L, "suspended");
  else if (!IsWindowVisible(handle->window)) lua_pushliteral(L, "hidden");
  else lua_pushliteral(L, "painting");
  return 1;
}

/* Lua: ui_code_block(id, first, last) registers one code block's character range in a transcript.
 * @param L lua_State* Transcript handle, first character and end position.
 * @return int result No values.
 * @effect Extends the transcript's code block list; truncation trims it again.
 * @error Raises for an invalid handle, a reversed range or memory exhaustion.
 */
static int l_ui_code_block(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  LONG first = (LONG)luaL_checkinteger(L, 2), last = (LONG)luaL_checkinteger(L, 3);
  luaL_argcheck(L, last > first && first >= 0, 3, "empty code block");
  if (handle->code_count == handle->code_capacity) {
    int capacity = handle->code_capacity ? handle->code_capacity * 2 : 16;
    LONG *grown = realloc(handle->codes, (size_t)capacity * 2 * sizeof(LONG));
    if (!grown) return luaL_error(L, "out of memory");
    handle->codes = grown;
    handle->code_capacity = capacity;
  }
  handle->codes[2 * handle->code_count] = first;
  handle->codes[2 * handle->code_count + 1] = last;
  ++handle->code_count;
  return 0;
}

/* Lua: ui_code_button(id, button) assigns the copy button offered on code blocks of a transcript.
 * @param L lua_State* Transcript and button handles.
 * @return int result No values.
 * @effect Hides the button until the pointer rests on a code block.
 * @error Raises for invalid handles.
 */
static int l_ui_code_button(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  int button = handle_id(check_handle(L, 2)->window);
  handle->code_button = button;
  ShowWindow(g_handles[button].window, SW_HIDE);
  return 0;
}

/* Lua: ui_code_hot(id) reports the code block whose copy button is shown.
 * @param L lua_State* Transcript handle.
 * @return int result One-based block number, or zero.
 * @error Raises for an invalid handle.
 */
static int l_ui_code_hot(lua_State *L)
{
  lua_pushinteger(L, check_handle(L, 1)->code_hot);
  return 1;
}

/* Lua: ui_tip(button, text) sets a native hint without occupying space in the toolbar.
 * @param L lua_State* Button handle and one UTF-8 line.
 * @return int result No values.
 * @effect Registers a child in its frame's shared hint window and refreshes changed text.
 * @ownership The frame owns the tooltip window. Each child owns only its own caption.
 * @error Raises on an invalid handle or invalid text.
 */
static int l_ui_tip(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  WCHAR *text = yaca_check_wide(L, 2);
  if (handle->hint && !wcscmp(handle->hint, text)) { free(text); return 0; }
  TOOLINFOW tool;
  ZeroMemory(&tool, sizeof(tool));
  tool.cbSize = TTTOOLINFOW_V2_SIZE;
  tool.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
  tool.hwnd = GetParent(handle->window);
  tool.uId = (UINT_PTR)handle->window;
  tool.lpszText = text;
  if (!handle->tip) {
    HWND root = GetAncestor(handle->window, GA_ROOT);
    int id = handle_id(root);
    if (!id || handle->window == root) { free(text); return 0; }
    if (!g_handles[id].tip) {
      HWND tip = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, NULL, WS_POPUP | TTS_ALWAYSTIP | TTS_NOPREFIX,
          CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, root, NULL, GetModuleHandleW(NULL), NULL);
      if (tip) {
        SendMessageW(tip, TTM_SETMAXTIPWIDTH, 0, scale(370));
        SendMessageW(tip, TTM_SETDELAYTIME, TTDT_INITIAL, 425);
        SendMessageW(tip, TTM_SETDELAYTIME, TTDT_RESHOW, 100);
      }
      g_handles[id].tip = tip;
    }
    handle->tip = g_handles[id].tip;
    if (handle->tip) SendMessageW(handle->tip, TTM_ADDTOOLW, 0, (LPARAM)&tool);
  } else SendMessageW(handle->tip, TTM_UPDATETIPTEXTW, 0, (LPARAM)&tool);
  free(handle->hint);
  handle->hint = text;
  return 0;
}

/* Lua: ui_reading(id, begin?, line?) updates one document batch without disturbing an active reader.
 * @param L lua_State* RichEdit handle, true to save and suspend, false to restore, absent for a query.
 *   Supply a first line only when replacing the entire topic and clearing its previous selection.
 * @return int result Previous first visible line, zero-based.
 * @effect Suppresses chat-style automatic scrolling while inserting a whole help topic.
 * @error Raises on an invalid RichEdit or line number.
 */
static int l_ui_reading(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  luaL_argcheck(L, handle->kind == UI_RICH, 1, "expected RichEdit");
  HWND window = handle->window;
  LONG position = (LONG)SendMessageW(window, EM_GETFIRSTVISIBLELINE, 0, 0);
  if (lua_isnoneornil(L, 2)) {
    lua_pushinteger(L, position);
    return 1;
  }
  if (lua_toboolean(L, 2)) {
    document_message(window, EM_EXGETSEL, 0, (LPARAM)&handle->saved_range);
    handle->saved_line = remember_view(window, &handle->saved_scroll);
    handle->flag = 1;
    if (!handle->reading_held) handle->reading_held = redraw_hold(window) + 1;
  } else {
    int preserve = lua_isnoneornil(L, 3);
    LONG line = (LONG)luaL_optinteger(L, 3, handle->saved_line);
    if (preserve) document_message(window, EM_EXSETSEL, 0, (LPARAM)&handle->saved_range);
    else SendMessageW(window, EM_SETSEL, 0, 0);
    POINT top = {0, 0};
    restore_view(window, preserve ? &handle->saved_scroll : &top, line);
    handle->flag = 0;
    redraw_release(window, handle->reading_held == 2);
    handle->reading_held = 0;
    RedrawWindow(window, NULL, NULL, RDW_FRAME | RDW_INVALIDATE | RDW_NOERASE);
  }
  lua_pushinteger(L, position);
  return 1;
}

/* Copy the same clipboard image requested by the user, never a later clipboard entry.
 * @param L lua_State* Composer handle and sequence number from its paste event.
 * @return int result One PNG string or nil if the clipboard changed or conversion failed.
 * @effect Reads the clipboard only for a matching picture-enabled composer.
 * @error Raises for invalid controls, sequence numbers or Lua allocation failure.
 */
static int l_ui_paste_image(lua_State *L)
{
  ui_handle *h = check_handle(L, 1);
  if (h->kind != UI_INPUT || !h->chat || (DWORD)luaL_checkinteger(L, 2) != GetClipboardSequenceNumber()) {
    lua_pushnil(L);
    return 1;
  }
  return yaca_clipboard_png(L, h->window);
}

/* Resolve a resource id or a bounded picture already checked by the attachment reader.
 * @param L lua_State* Second argument names a local resource, zero or encoded image bytes.
 * @return HBITMAP result Independent image or NULL when absent or unavailable.
 * @ownership The caller deletes the returned bitmap.
 * @error Rejects unknown illustration identifiers.
 */
static HBITMAP document_bitmap(lua_State *L)
{
  if (lua_type(L, 2) == LUA_TSTRING) {
    size_t length = 0;
    const char *data = lua_tolstring(L, 2, &length);
    return length > 4194304 ? NULL : yaca_picture_data(data, (DWORD)length);
  }
  int id = (int)luaL_checkinteger(L, 2);
  luaL_argcheck(L, !id || (id >= 401 && id <= 420) || (id >= 501 && id <= 520) || (id >= 601 && id <= 602), 2,
                "unknown illustration");
  return id ? yaca_picture(id) : NULL;
}

/* Lua: ui_inline(control, image, width) inserts an illustration or a chat attachment.
 * @param L lua_State* RichEdit handle, resource id or image bytes and available physical width.
 * @return int result One zero-based character position on success, nil when images are unavailable.
 * @effect Enables mouse notifications for the illustrated document and advances the selection.
 * @ownership The guide control holds its optional offset array until the page is destroyed.
 * @error Rejects non-document controls and unknown resource identifiers.
 */
static int l_ui_inline(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  int width = (int)luaL_checkinteger(L, 3);
  luaL_argcheck(L, handle->kind == UI_RICH, 1, "expected RichEdit");
  HWND window = handle->window;
  LONG start = insert_end(handle);
  CHARRANGE tail = {start, start};
  document_message(window, EM_EXSETSEL, 0, (LPARAM)&tail);
  if (!handle->figures) handle->figures = (LONG *)calloc(128, sizeof(LONG));
  if (!plain_documents && handle->figures && handle->figure_count < 128 &&
      yaca_inline_picture(window, document_bitmap(L), width, g_dpi) && insert_end(handle) > start) {
    handle->figures[handle->figure_count++] = start;
    DWORD mask = (DWORD)SendMessageW(window, EM_GETEVENTMASK, 0, 0);
    SendMessageW(window, EM_SETEVENTMASK, 0, mask | ENM_MOUSEEVENTS);
    lua_pushinteger(L, start);
  } else lua_pushnil(L);
  return 1;
}

/* Keep only preview pixels in inactive tabs, rather than a full decoded photograph.
 * @param window HWND Thumbnail control whose device format is used.
 * @param image HBITMAP Original bitmap owned by this operation.
 * @return HBITMAP result Small compatible bitmap or NULL on failure.
 * @effect Scales the image once with the standard preview drawing path.
 * @ownership Consumes the original, releases both DCs and transfers the small bitmap to the caller.
 */
static HBITMAP thumbnail(HWND window, HBITMAP image)
{
  BITMAP source;
  if (!GetObjectW(image, sizeof(source), &source) || source.bmWidth < 1 || source.bmHeight < 1) {
    DeleteObject(image);
    return NULL;
  }
  int w = max(1, min(196, MulDiv(138, source.bmWidth, source.bmHeight)));
  int h = max(1, min(138, MulDiv(w, source.bmHeight, source.bmWidth)));
  HDC dest = GetDC(window);
  HDC dc = dest ? CreateCompatibleDC(dest) : NULL;
  HBITMAP small = dc ? CreateCompatibleBitmap(dest, w, h) : NULL;
  if (small) {
    RECT area = {0, 0, w, h};
    HGDIOBJ old = SelectObject(dc, small);
    fill_area(dc, &area, palette(GRAY10, COLOR_WINDOW));
    yaca_paint_picture(dc, area, image);
    SelectObject(dc, old);
  }
  if (dc) DeleteDC(dc);
  if (dest) ReleaseDC(window, dest);
  DeleteObject(image);
  return small;
}

/* Lua: ui_picture(control, image, reduce?) replaces the current preview or thumbnail.
 * @param L lua_State* Button, resource id or attachment bytes, optional thumbnail flag. Zero unloads.
 * @return int result One boolean indicating whether an illustration was loaded.
 * @effect Invalidates the native preview for painting.
 * @ownership Frees the previous image before decoding its replacement.
 * @error Raises on an invalid handle or invalid resource number.
 */
static int l_ui_picture(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  HBITMAP next = document_bitmap(L);
  if (next && lua_toboolean(L, 3)) next = thumbnail(handle->window, next);
  if (handle->picture) DeleteObject(handle->picture);
  handle->picture = next;
  InvalidateRect(handle->window, NULL, FALSE);
  lua_pushboolean(L, handle->picture != NULL);
  return 1;
}

/* Lua: ui_manual(zh) obtains the embedded manual or the notices without network or disk access.
 * @param L lua_State* Boolean choosing the Chinese edition.
 * @return int result Complete UTF-8 source or an empty string in a test host without resources.
 * @ownership The executable owns the resource for the process lifetime. Lua receives a copy.
 */
static int l_ui_manual(lua_State *L)
{
  HMODULE module = GetModuleHandleW(NULL);
  int resource = lua_toboolean(L, 2) ? 101 : lua_toboolean(L, 1) ? 104 : 103;
  HRSRC found = FindResourceW(module, MAKEINTRESOURCEW(resource), RT_RCDATA);
  HGLOBAL loaded = found ? LoadResource(module, found) : NULL;
  const char *data = loaded ? LockResource(loaded) : NULL;
  lua_pushlstring(L, data ? data : "", data ? SizeofResource(module, found) : 0);
  return 1;
}

/* Lua: ui_fold(id, mode?) asks the shared clock for a short sequence of layout fractions.
 * @param L lua_State* Navigation or chat page id, then an optional permission strip flag.
 * @return int result One boolean. False means to apply the final layout without waiting.
 * @effect A new sequence supersedes any previous fold for this page.
 * @error Rejects invalid page handles.
 */
static int l_ui_fold(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  int mode = lua_toboolean(L, 2);
  lua_pushboolean(L, yaca_fx_start(handle->window, mode ? YACA_MODE : YACA_FOLD, 0, 256,
      mode ? 205 : 155, (int)lua_tointeger(L, 1), NULL, NULL));
  return 1;
}

/* Lua: ui_flag(id, value) changes the state of a light, field, navigation item or review indicator.
 * @param L lua_State* Control id and display state, zero to clear.
 * @return int result No values.
 * @effect Repaints only the changed control.
 * @error Raises for an invalid state or handle.
 */
static int l_ui_flag(lua_State *L)
{
  ui_handle *handle = check_handle(L, 1);
  int flag = (int)luaL_checkinteger(L, 2);
  int density = handle->kind == UI_INPUT ? (int)luaL_optinteger(L, 3, 0) : handle->density;
  if (handle->flag == flag && handle->density == density && handle->kind != UI_LIST) return 0;
  if (handle->segment == 2 && handle->flag)
    yaca_fx_start(handle->window, YACA_SELECT, handle->flag == 1 ? 256 : 0, flag == 1 ? 256 : 0, 155, 0, NULL, NULL);
  handle->flag = flag;
  handle->density = density;
  if (handle->approval) {
    RECT band;
    GetClientRect(handle->window, &band);
    band.bottom = max(1, scale(3));
    InvalidateRect(handle->window, &band, FALSE);
    return 0;
  }
  if (handle->kind == UI_EDIT || handle->kind == UI_LABEL) handle->danger = flag != 0;
  if (handle->kind == UI_EDIT && !IsRectEmpty(&handle->field))
    InvalidateRect(GetParent(handle->window), &handle->field, FALSE);
  if ((handle->kind == UI_LIST || (handle->kind == UI_BUTTON && strcmp(handle->symbol, "dayrange"))) && handle->flag)
    SetWindowPos(handle->window, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  InvalidateRect(handle->window, NULL, FALSE);
  return 0;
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

/* Optional XP window renderer. Older desktops use a direct device context transfer.
 * @param window HWND Application window to paint.
 * @param dc HDC Destination bitmap device context.
 * @param flags UINT Requested painting options.
 * @return BOOL result True after a successful render.
 * @effect Requests a copy of the client and non-client areas.
 */
typedef BOOL (WINAPI *capture_window_fn)(HWND window, HDC dc, UINT flags);

/* Detect blank frames returned as successful PrintWindow calls in a disconnected desktop session.
 * @param window HWND Self-test or private test-process window.
 * @param memory HDC Device context retaining the caller's DIB selection.
 * @param pixels const_BYTE* DIB storage in either top-down or bottom-up row order.
 * @param width int Bitmap width in pixels.
 * @param height int Bitmap height in pixels.
 * @param channels int Three BGR bytes and an optional unused high byte.
 * @return int result Nonzero if either paint produced content below the caption.
 * @effect Requests a second native paint only on an empty surface. Does not alter the desktop.
 */
int yaca_check_capture(HWND window, HDC memory, const BYTE *pixels, int width, int height, int channels)
{
  if (!pixels || width <= 0 || height <= 0 || (channels != 3 && channels != 4)) return 0;
  const size_t stride = ((size_t)width * channels + 3) & ~(size_t)3;
  /* An RDP session can return only an application icon on an empty frame.
   * Ignore the outer bands in either orientation before accepting a paint. */
  const int margin = height / 8;
  for (int attempt = 0; attempt < 2; ++attempt) {
    if (!GdiFlush()) return 0;
    const BYTE *sample = pixels + (size_t)margin * stride;
    for (int y = margin; y < height - margin; ++y) {
      const BYTE *p = pixels + (size_t)y * stride;
      for (int x = 0; x < width; ++x, p += channels)
        if (p[0] != sample[0] || p[1] != sample[1] || p[2] != sample[2]) return 1;
    }
    if (attempt) break;
    DWORD_PTR ignored;
    if (!SendMessageTimeoutW(window, WM_PRINT, (WPARAM)memory,
          PRF_CLIENT | PRF_ERASEBKGND | PRF_NONCLIENT | PRF_CHILDREN,
          SMTO_ABORTIFHUNG, 3000, &ignored)) return 0;
  }
  return 0;
}

/* Check the interior of one document in either self-test or private driver output.
 * @param pixels const_BYTE* DIB pixels owned by the self-test.
 * @param width int Total width of the bitmap.
 * @param height int Total height of the bitmap.
 * @param area RECT Clipped document client area, relative to the top left of the capture.
 * @param channels int Three for bottom-up BGR or four for top-down BGRX.
 * @return int result One for nonuniform interior pixels, zero for a blank document or GDI failure.
 * @effect Flushes queued GDI calls before reading the bitmap.
 */
static int captured_text(const BYTE *pixels, int width, int height, RECT area, int channels)
{
  if (!GdiFlush()) return 0;
  int inset = max(1, scale(4));
  if (area.right - area.left <= inset * 2 || area.bottom - area.top <= inset * 2) return 0;
  InflateRect(&area, -inset, -inset);
  size_t stride = ((size_t)width * channels + 3) & ~(size_t)3;
  const BYTE *sample = pixels + (channels == 3 ? height - area.top - 1 : area.top) * stride + channels * area.left;
  for (int y = area.top; y < area.bottom; ++y) {
    const BYTE *p = pixels + (channels == 3 ? height - y - 1 : y) * stride + channels * area.left;
    for (int x = area.left; x < area.right; ++x, p += channels)
      if (p[0] != sample[0] || p[1] != sample[1] || p[2] != sample[2]) return 1;
  }
  return 0;
}

/* Request RichEdit's own print output if a disconnected desktop returned an empty document.
 * @param owner HWND Window being captured by the application self-test.
 * @param bounds RECT Window bounds in screen coordinates.
 * @param memory HDC Destination containing the normal window print.
 * @param pixels const_BYTE* Captured DIB matching the bounds.
 * @param channels int Three for bottom-up BGR or four for top-down BGRX.
 * @param editors int Whether to include nonempty code editors in this diagnostic.
 * @return int result Number of document print passes, or -1 if a nonempty document still did not render.
 * @effect Only affects the diagnostic bitmap. Does not show a hidden window or move the selection.
 * @ownership Restores the caller's DC and releases RichEdit's formatting cache after each print.
 */
int yaca_capture_documents(HWND owner, RECT bounds, HDC memory, const BYTE *pixels, int channels, int editors)
{
  int extra = 0, width = bounds.right - bounds.left, height = bounds.bottom - bounds.top;
  RECT frame = {0, 0, width, height};
  for (int i = UI_FIRST_ID; i < UI_MAX_HANDLES; ++i) {
    ui_handle *view = &g_handles[i];
    HWND w = view->window;
    if (!w || view->kind != UI_RICH || (!editors && view->code) || !IsChild(owner, w)) continue;
    /* IsWindowVisible also considers the hidden self-test frame. Check the actual child chain instead. */
    HWND parent = w;
    while (parent && parent != owner && (GetWindowLongW(parent, GWL_STYLE) & WS_VISIBLE))
      parent = GetParent(parent);
    if (parent != owner || rich_length(w) <= 0) continue;
    RECT area, clip;
    POINT origin = {0, 0};
    if (!GetClientRect(w, &area) || !ClientToScreen(w, &origin)) return -1;
    OffsetRect(&area, origin.x - bounds.left, origin.y - bounds.top);
    if (!IntersectRect(&clip, &frame, &area)) continue;
    /* Rules, quotation bars and message times are painted by yaca and survive a missing RichEdit print.
       Test only the band between them. A second print over text that is already there changes nothing. */
    RECT body = clip;
    if (view->chat && (view->rails || view->stamps) && body.right - body.left > scale(120)) {
      body.left += scale(RAIL_GUTTER + 24);
      body.right -= (body.right - body.left) / 3;
    }
    if (captured_text(pixels, width, height, body, channels)) continue;
    int saved = SaveDC(memory);
    if (!saved) return -1;
    IntersectClipRect(memory, clip.left, clip.top, clip.right, clip.bottom);
    SetViewportOrgEx(memory, area.left, area.top, NULL);
    FORMATRANGE format = {0};
    format.hdc = format.hdcTarget = memory;
    format.rcPage.right = MulDiv(area.right - area.left, 1440, max(1, GetDeviceCaps(memory, LOGPIXELSX)));
    format.rcPage.bottom = MulDiv(area.bottom - area.top, 1440, max(1, GetDeviceCaps(memory, LOGPIXELSY)));
    format.rc = format.rcPage;
    LRESULT line = SendMessageW(w, EM_GETFIRSTVISIBLELINE, 0, 0);
    format.chrg.cpMin = max(0, (LONG)SendMessageW(w, EM_LINEINDEX, (WPARAM)line, 0));
    format.chrg.cpMax = -1;
    LRESULT next = SendMessageW(w, EM_FORMATRANGE, TRUE, (LPARAM)&format);
    SendMessageW(w, EM_FORMATRANGE, FALSE, 0);
    RestoreDC(memory, saved);
    if (next <= format.chrg.cpMin || !captured_text(pixels, width, height, clip, channels)) return -1;
    ++extra;
  }
  return extra;
}

/* Lua: ui_capture(id, path) renders a window into a BMP file, for automated visual checks.
 * @param L lua_State* Lua state holding the window id and destination path.
 * @return int result Two values: true and a supplemental print count, or nil and a failure message.
 * @effect Writes a diagnostic image and checks any visible nonempty read-only document.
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
  int supplemental = 0;
  DWORD code;
  const char *operation = "capture window";
  if (!GetWindowRect(handle->window, &rect)) goto failed;
  width = rect.right - rect.left;
  height = rect.bottom - rect.top;
  screen = GetDC(NULL);
  if (screen == NULL) goto failed;
  memory = CreateCompatibleDC(screen);
  if (memory == NULL) goto failed;
  memset(&info, 0, sizeof(info));
  info.bmiHeader.biSize = sizeof(info.bmiHeader);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = height;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 24;
  info.bmiHeader.biCompression = BI_RGB;
  bitmap = CreateDIBSection(screen, &info, DIB_RGB_COLORS, (void **)&pixels, NULL, 0);
  if (bitmap == NULL || pixels == NULL) goto failed;
  previous = SelectObject(memory, bitmap);
  if (previous == NULL || previous == HGDI_ERROR) goto failed;
  capture_window_fn capture = (capture_window_fn)(void *)GetProcAddress(GetModuleHandleW(L"user32.dll"), "PrintWindow");
  rendered = capture && capture(handle->window, memory, 0);
  if (!rendered) {
    HDC window_dc = GetWindowDC(handle->window);
    if (window_dc == NULL) goto failed;
    rendered = BitBlt(memory, 0, 0, width, height, window_dc, 0, 0, SRCCOPY);
    code = GetLastError();
    ReleaseDC(handle->window, window_dc);
    if (!rendered) goto cleanup;
  }
  if (!yaca_check_capture(handle->window, memory, pixels, width, height, 3)) {
    code = ERROR_INVALID_DATA;
    operation = "empty application capture";
    goto cleanup;
  }
  supplemental = yaca_capture_documents(handle->window, rect, memory, pixels, 3, 0);
  if (supplemental < 0) {
    code = ERROR_INVALID_DATA;
    operation = "blank RichEdit document in capture";
    goto cleanup;
  }
  operation = "write capture";
  if (!write_bmp(path, pixels, width, height)) goto failed;
  operation = NULL;
  code = ERROR_SUCCESS;
  goto cleanup;
failed:
  code = GetLastError();
cleanup:
  if (previous != NULL && previous != HGDI_ERROR) SelectObject(memory, previous);
  if (bitmap != NULL) DeleteObject(bitmap);
  if (memory != NULL) DeleteDC(memory);
  if (screen != NULL) ReleaseDC(NULL, screen);
  free(path);
  if (operation != NULL) return yaca_push_win_error(L, operation, code ? code : ERROR_GEN_FAILURE);
  lua_pushboolean(L, 1);
  lua_pushinteger(L, supplemental);
  return 2;
}

/* Start this program again with the permissions it has now. The shell would first ask whether a file from the network or
 * the Internet may run, although the user has been running it all the time.
 * @param exe const_WCHAR* Full path of the program.
 * @param params const_WCHAR* Arguments.
 * @return DWORD result Zero, or a Windows error.
 * @effect Creates a process that shares no handles with this one.
 */
static DWORD start_again(const WCHAR *exe, const WCHAR *params)
{
  STARTUPINFOW startup;
  PROCESS_INFORMATION info;
  DWORD code = ERROR_SUCCESS;
  WCHAR *line = malloc((wcslen(exe) + wcslen(params) + 4) * sizeof(WCHAR));
  if (!line) return ERROR_OUTOFMEMORY;
  wcscpy(line, L"\"");
  wcscat(line, exe);
  wcscat(line, L"\" ");
  wcscat(line, params);
  ZeroMemory(&startup, sizeof(startup));
  startup.cb = sizeof(startup);
  if (CreateProcessW(exe, line, NULL, NULL, FALSE, 0, NULL, NULL, &startup, &info)) {
    CloseHandle(info.hThread);
    CloseHandle(info.hProcess);
  } else code = GetLastError();
  free(line);
  return code;
}

/* Restart only this executable with ordinary or elevated permissions.
 * @param L lua_State* Owner, absolute workspace, saved session stem, elevation flag and optional --data folder.
 * @return int result True on successful launch, or nil plus "cancelled" or a Windows error message.
 * @effect Starts a replacement and invokes Windows consent only when elevation is requested or a setting of this file
 *         demands it.
 * @ownership All temporary path buffers are local. Nothing keeps a handle of the new process.
 * @error Raises on malformed UTF-8 or a missing window handle.
 */
static int l_ui_restart(lua_State *L)
{
  HWND owner = check_handle(L, 1)->window;
  WCHAR exe[32768], *id, *workspace, *data_dir = NULL, *params;
  DWORD length = GetModuleFileNameW(NULL, exe, 32768), code;
  size_t n, dn = 0, count;
  BOOL started;
  SHELLEXECUTEINFOW action;
  if (!length || length >= 32768) return yaca_push_win_error(L, "executable path", ERROR_BAD_PATHNAME);
  workspace = yaca_check_wide_pair(L, 2, 3, &id);
  if (!lua_isnoneornil(L, 5)) {
    size_t dlen = 0;
    const char *raw_dir = luaL_checklstring(L, 5, &dlen);
    if (dlen) {
      data_dir = yaca_wide(raw_dir, dlen);
      if (!data_dir) {
        free(workspace);
        free(id);
        return luaL_error(L, "invalid UTF-8 data path");
      }
      dn = wcslen(data_dir);
    }
  }
  n = wcslen(workspace);
  count = n + wcslen(id) + (dn ? dn + 14 : 0) + 24;
  if (!n || count + length >= 32767 || wcschr(workspace, L'"') || (data_dir && wcschr(data_dir, L'"')) ||
      wcspbrk(id, L"\"\\/:*?<>|")) {
    free(workspace);
    free(id);
    free(data_dir);
    return yaca_push_win_error(L, "restart arguments", ERROR_INVALID_PARAMETER);
  }
  params = (WCHAR *)malloc(count * sizeof(WCHAR));
  if (!params) {
    free(workspace);
    free(id);
    free(data_dir);
    return yaca_push_win_error(L, "restart", ERROR_OUTOFMEMORY);
  }
  params[0] = 0;
  if (data_dir && dn) {
    wcscat(params, L"--data \"");
    wcscat(params, data_dir);
    if (data_dir[dn - 1] == L'\\') wcscat(params, L".");
    wcscat(params, L"\" ");
  }
  wcscat(params, L"--reopen \"");
  wcscat(params, workspace);
  /* A drive root's final backslash must not escape the closing quote. */
  if (workspace[n - 1] == L'\\') wcscat(params, L".");
  wcscat(params, L"\" \"");
  wcscat(params, id);
  wcscat(params, L"\"");
  free(workspace);
  free(id);
  free(data_dir);
  if (!lua_toboolean(L, 4)) {
    code = start_again(exe, params);
    if (code != ERROR_ELEVATION_REQUIRED) {
      free(params);
      if (code) return yaca_push_win_error(L, "restart", code);
      lua_pushboolean(L, 1);
      return 1;
    }
  }
  /* The elevated session of the user does not have the letter of a network drive. */
  yaca_share_path(exe, 32768);
  ZeroMemory(&action, sizeof(action));
  action.cbSize = sizeof(action);
  action.hwnd = owner;
  action.fMask = SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC | SEE_MASK_NOZONECHECKS;
  action.lpVerb = lua_toboolean(L, 4) ? L"runas" : L"open";
  action.lpFile = exe;
  action.lpParameters = params;
  action.nShow = SW_SHOWNORMAL;
  started = ShellExecuteExW(&action);
  code = GetLastError();
  free(params);
  if (!started) {
    if (code != ERROR_CANCELLED) return yaca_push_win_error(L, "restart", code);
    lua_pushnil(L);
    lua_pushliteral(L, "cancelled");
    return 2;
  }
  lua_pushboolean(L, 1);
  return 1;
}

/* Open a fixed project page in the user's registered browser.
 * @param L lua_State* Owner window id and optional project, issues or luainstaller selector.
 * @return int result One true on success or nil and a Windows error message.
 * @effect Invokes the browser only on explicit user action. No server-provided URL is accepted.
 * @error Raises if the owner is no longer valid.
 */
static int l_ui_open_releases(lua_State *L)
{
  SHELLEXECUTEINFOW action;
  ZeroMemory(&action, sizeof(action));
  action.cbSize = sizeof(action);
  action.hwnd = check_handle(L, 1)->window;
  action.fMask = SEE_MASK_FLAG_NO_UI;
  action.lpVerb = L"open";
  const char *page = luaL_optstring(L, 2, "releases");
  action.lpFile = !strcmp(page, "project") ? L"https://github.com/Water-Run/yaca" :
                  !strcmp(page, "issues") ? L"https://github.com/Water-Run/yaca/issues" :
                  !strcmp(page, "luainstaller") ? L"https://luarocks.org/modules/waterrun/luainstaller" :
                  L"https://github.com/Water-Run/yaca/releases";
  action.nShow = SW_SHOWNORMAL;
  if (!ShellExecuteExW(&action)) return yaca_push_win_error(L, "open releases", GetLastError());
  lua_pushboolean(L, 1);
  return 1;
}

static int catalog_idle;

/* Request a single scan continuation after pending input, timers and paint have drained.
 * @param L lua_State* Main window handle used as the scheduler's catalog key.
 * @return int result No values.
 * @effect Coalesces repeated requests for the same application. No repeating timer is installed.
 * @error Raises if the supplied window was destroyed.
 */
static int l_ui_catalog_idle(lua_State *L)
{
  check_handle(L, 1);
  catalog_idle = (int)lua_tointeger(L, 1);
  return 0;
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
  int scanned = 0;
  yaca_set_main_state(L);
  yaca_events_dispatch();
  for (;;) {
    int waiting = yaca_events_waiting();
    if ((waiting || catalog_idle) && !PeekMessageW(&message, NULL, 0, 0, PM_NOREMOVE)) {
      /* Tasks and the history scan take turns, one short piece at a time. */
      scanned = catalog_idle && !(waiting && scanned);
      if (scanned) {
        int target = catalog_idle;
        catalog_idle = 0;
        yaca_event_push("catalog", target, "scan", 0, NULL, 0);
        yaca_events_dispatch();
      } else yaca_events_idle();
      continue;
    }
    received = GetMessageW(&message, NULL, 0, 0);
    if (received <= 0) break;
    /* Route real wheel input by the pointer on systems that send it only to the focus owner.
       Limit forwarding to this frame, leaving open combo lists and native popups in charge. */
    if (message.message == WM_MOUSEWHEEL && !GetCapture()) {
      HWND hit = WindowFromPoint(message.pt);
      HWND root = GetAncestor(message.hwnd, GA_ROOT);
      if (hit && root && GetAncestor(hit, GA_ROOT) == root && IsWindowEnabled(root)) {
        for (HWND target = hit; target && target != root; target = GetParent(target)) {
          int target_id = handle_id(target);
          if (!target_id) continue;
          ui_handle *under = g_handles + target_id;
          if (under->kind == UI_RICH || under->kind == UI_LIST || under->kind == UI_TREE ||
              under->kind == UI_INPUT || under->kind == UI_MULTILINE || (under->kind == UI_PAGE && under->form)) {
            message.hwnd = target;
            break;
          }
        }
      }
    }
    if (quiet_tip && message.message == WM_MOUSEMOVE && !GetCapture() &&
        (abs(message.pt.x - quiet_point.x) > scale(2) || abs(message.pt.y - quiet_point.y) > scale(2))) {
      SendMessageW(quiet_tip, TTM_ACTIVATE, TRUE, 0);
      quiet_tip = NULL;
    }
    if (message.message == WM_KEYDOWN && message.wParam == VK_ESCAPE) {
      int drag = handle_id(GetCapture());
      if (drag && g_handles[drag].drag_from) {
        ReleaseCapture();
        continue;
      }
    }
    if (finder && IsDialogMessageW(finder, &message)) continue;
    HWND root = message.hwnd != NULL ? GetAncestor(message.hwnd, GA_ROOT) : NULL;
    if (root && g_motion && message.message == WM_MOUSEMOVE && !GetCapture() &&
        !g_resizing_frame && !IsIconic(root) && handle_id(root)) {
      POINT pt = { (short)LOWORD(message.lParam), (short)HIWORD(message.lParam) };
      if (ClientToScreen(message.hwnd, &pt) &&
          (root != gaze_root || pt.x != gaze_screen.x || pt.y != gaze_screen.y)) {
        gaze_root = root;
        gaze_screen = pt;
        repaint_gaze(root, 0);
      }
    }
    int id = root && root == g_active_top ? handle_id(root) : 0;
    if (id && IsWindowEnabled(root)) {
      int dialog = g_handles[id].kind == UI_DIALOG;
      int child = handle_id(message.hwnd);
      if (g_handles[id].tip && (message.message == WM_LBUTTONDOWN || message.message == WM_LBUTTONUP ||
          message.message == WM_RBUTTONDOWN || message.message == WM_KEYDOWN || message.message == WM_MOUSEWHEEL)) {
        HWND tip = g_handles[id].tip;
        if (quiet_tip != tip) {
          if (quiet_tip) SendMessageW(quiet_tip, TTM_ACTIVATE, TRUE, 0);
          SendMessageW(tip, TTM_ACTIVATE, FALSE, 0);
          quiet_tip = tip;
        }
        quiet_point = message.pt;
      }
      if (message.message == WM_KEYDOWN && (message.wParam == VK_ESCAPE || message.wParam == VK_RETURN) &&
          child && g_handles[child].kind == UI_COMBO && SendMessageW(message.hwnd, CB_GETDROPPEDSTATE, 0, 0)) {
        DispatchMessageW(&message);
        continue;
      }
      if (dialog && message.message == WM_KEYDOWN && message.wParam == VK_ESCAPE && !g_handles[child].composing) {
        if (!(message.lParam & (1L << 30))) yaca_event_push("ui", id, "cancel", 0, NULL, 0);
        continue;
      }
      if (!dialog && message.message == WM_KEYDOWN && g_handles[child].kind == UI_INPUT &&
          !g_handles[child].composing && g_handles[child].flag && GetKeyState(VK_CONTROL) >= 0 &&
          (message.wParam == VK_TAB || message.wParam == VK_DOWN || message.wParam == VK_UP || message.wParam == VK_ESCAPE)) {
        yaca_event_push("ui", child, "complete", message.wParam, NULL, 0);
        continue;
      }
      if (message.message == WM_KEYDOWN && message.wParam == VK_RETURN && g_handles[child].kind == UI_BUTTON) {
        if (!(message.lParam & 0x40000000)) SendMessageW(message.hwnd, BM_CLICK, 0, 0);
        continue;
      }
      if (!dialog && message.message == WM_KEYDOWN && !g_handles[child].composing) {
        if (child && g_handles[child].terminal && !g_handles[child].composing && message.wParam == VK_RETURN) {
          if (!(message.lParam & 0x40000000)) yaca_event_push("ui", child, "submit", 0, NULL, 0);
          continue;
        }
        if (child && g_handles[child].terminal && !g_handles[child].composing &&
            GetKeyState(VK_SHIFT) >= 0 && GetKeyState(VK_CONTROL) >= 0 &&
            (message.wParam == VK_UP || message.wParam == VK_DOWN)) {
          yaca_event_push("ui", child, "history", message.wParam == VK_UP ? -1 : 1, NULL, 0);
          continue;
        }
        if (g_handles[child].code && GetKeyState(VK_CONTROL) < 0 && GetKeyState(VK_MENU) >= 0 && message.wParam == 'S') {
          if (!(message.lParam & (1L << 30))) yaca_event_push("ui", child, "save", 0, NULL, 0);
          continue;
        }
        if (GetKeyState(VK_CONTROL) < 0 && GetKeyState(VK_MENU) >= 0 && message.wParam == 'S') {
          if (!(message.lParam & (1L << 30))) yaca_event_push("ui", id, "shortcut", 'S', NULL, 0);
          continue;
        }
        if (g_handles[child].code && message.wParam == VK_TAB &&
            !(GetWindowLongW(message.hwnd, GWL_STYLE) & ES_READONLY) &&
            GetKeyState(VK_CONTROL) >= 0 && GetKeyState(VK_SHIFT) >= 0) {
          document_message(message.hwnd, EM_REPLACESEL, TRUE, (LPARAM)L"\t");
          continue;
        }
        if (message.wParam == VK_RETURN && (g_handles[child].kind == UI_EDIT || g_handles[child].kind == UI_LIST)) {
          int form = handle_id(GetParent(message.hwnd));
          if (form && g_handles[form].kind == UI_FORM) {
            if (!(message.lParam & 0x40000000)) yaca_event_push("ui", form, "ok", 0, NULL, 0);
            continue;
          }
        }
        int key = (int)message.wParam;
        int ctrl = GetKeyState(VK_CONTROL) < 0;
        int alt = GetKeyState(VK_MENU) < 0;
        int shift = GetKeyState(VK_SHIFT) < 0;
        if ((ctrl && !alt && key == 'F') || key == VK_F3 || (ctrl && !alt && key == 'A')) {
          if (edit_command(root, key == VK_F3 ? 1408 : key == 'F' ? 1407 : 1406, 1)) continue;
        }
        if (key == VK_F1 || key == VK_F2 || key == VK_ESCAPE || (ctrl && GetKeyState(VK_MENU) >= 0 &&
            (key == 'N' || key == 'D' || key == 'B' || key == 'T' || key == 'W' || key == VK_TAB || (key >= '1' && key <= '9') || key == 'J' || key == 'M' || key == 'O' || key == 'L' || key == VK_OEM_COMMA || (shift && (key == 'C' || key == VK_PRIOR || key == VK_NEXT))))) {
          if (!(message.lParam & 0x40000000))
            yaca_event_push("ui", id, "shortcut", key + (shift && ctrl ? 256 : 0) + (ctrl && key == VK_F1 ? 512 : 0), NULL, 0);
          continue;
        }
      }
      if ((dialog || (message.message == WM_KEYDOWN && message.wParam == VK_TAB)) &&
          IsDialogMessageW(root, &message)) continue;
    }
    TranslateMessage(&message);
    DispatchMessageW(&message);
  }
  DWORD message_error = received == -1 ? GetLastError() : 0;
  catalog_idle = 0;
  if (tray_owner) tray_icon(tray_owner, 0, NULL);
  yaca_symbols_reset();
  release_provider_icons();
  if (g_shield) DestroyIcon(g_shield);
  g_shield = NULL;
  if (received == -1) return luaL_error(L, "GetMessageW failed (Windows error %d)", (int)message_error);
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
  {"ui_restart", l_ui_restart},
  {"ui_open_releases", l_ui_open_releases},
  {"ui_init", l_ui_init},
  {"ui_catalog_idle", l_ui_catalog_idle},
  {"ui_create", l_ui_create},
  {"ui_frame", l_ui_frame},
  {"ui_orbit", l_ui_orbit},
  {"ui_theme", l_ui_theme},
  {"ui_password", l_ui_password},
  {"ui_copy", l_ui_copy},
  {"ui_copy_file", l_ui_copy_file},
  {"ui_copy_image", l_ui_copy_image},
  {"ui_edit", l_ui_edit},
  {"ui_destroy", l_ui_destroy},
  {"ui_move", l_ui_move},
  {"ui_layout", l_ui_layout},
  {"ui_size", l_ui_size},
  {"ui_scale", l_ui_scale},
  {"ui_text", l_ui_text},
  {"ui_enable", l_ui_enable},
  {"ui_segment", l_ui_segment},
  {"ui_tab", l_ui_tab},
  {"ui_caption_width", l_ui_caption_width},
  {"ui_available", l_ui_available},
  {"ui_focus_id", l_ui_focus_id},
  {"ui_show", l_ui_show},
  {"ui_focus", l_ui_focus},
  {"ui_items", l_ui_items},
  {"ui_book", l_ui_book},
  {"ui_group", l_ui_group},
  {"ui_extent", l_ui_extent},
  {"ui_measure", l_ui_measure},
  {"ui_index", l_ui_index},
  {"ui_selections", l_ui_selections},
  {"ui_zoom", l_ui_zoom},
  {"ui_checked", l_ui_checked},
  {"ui_reverse", l_ui_reverse},
  {"ui_rich_append", l_ui_rich_append},
  {"ui_terminal", l_ui_terminal},
  {"ui_rich_runs", l_ui_rich_runs},
  {"ui_actions", l_ui_actions},
  {"ui_rich_length", l_ui_rich_length},
  {"ui_rich_top", l_ui_rich_top},
  {"ui_above", l_ui_above},
  {"ui_chat", l_ui_chat},
  {"ui_markdown_file", l_ui_markdown_file},
  {"ui_rich_truncate", l_ui_rich_truncate},
  {"ui_menu", l_ui_menu},
  {"ui_menu_check", l_ui_menu_check},
  {"ui_menu_enable", l_ui_menu_enable},
  {"ui_message", l_ui_message},
  {"ui_tree", l_ui_tree},
  {"ui_flag", l_ui_flag},
  {"ui_fold", l_ui_fold},
  {"ui_popup", l_ui_popup},
  {"ui_file", l_ui_file},
  {"ui_gutter_base", l_ui_gutter_base},
  {"ui_tokens", l_ui_tokens},
  {"ui_instance", l_ui_instance},
  {"ui_tray", l_ui_tray},
  {"ui_attention", l_ui_attention},
  {"ui_session_guard", l_ui_session_guard},
  {"ui_manual", l_ui_manual},
  {"ui_picture", l_ui_picture},
  {"ui_reading", l_ui_reading},
  {"ui_inline", l_ui_inline},
  {"ui_paste_image", l_ui_paste_image},
  {"ui_insert_path", l_ui_insert_path},
  {"ui_tip", l_ui_tip},
  {"ui_dialogs", l_ui_dialogs},
  {"ui_code_block", l_ui_code_block},
  {"ui_code_button", l_ui_code_button},
  {"ui_code_hot", l_ui_code_hot},
  {"ui_audit", l_ui_audit},
  {"ui_natural", l_ui_natural},
  {"ui_painting", l_ui_painting},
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
