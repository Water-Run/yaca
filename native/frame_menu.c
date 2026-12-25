/*
Author: WaterRun
Date: 2026-12-25
File: frame_menu.c
Description: DPI-aware frame and command menus. The operating system retains the hierarchy, shortcut state, keyboard tracking and command dispatch. Only rendering and mnemonic lookup are supplied here.
*/

#include "yaca.h"
#include <string.h>

#define MENU_ROWS 144
#define MENU_TAG 0x594d1000u

/* @struct menu_line Application-owned presentation data attached to a native command.
 * @field menu HMENU Parent menu while the current frame is alive.
 * @field position UINT Zero-based position in that menu.
 * @field separator int Nonzero for a horizontal rule between native command groups.
 * @field top int Nonzero for a menu bar caption.
 * @field mnemonic WCHAR Case-folded ASCII accelerator, if present.
 * @field text WCHAR[128] Owned label including native mnemonic markup.
 * @field keys WCHAR[40] Separate right-aligned shortcut.
 */
typedef struct menu_line {
  HMENU menu;
  UINT position;
  int top, separator;
  WCHAR mnemonic;
  WCHAR text[128], keys[40];
} menu_line;

static menu_line rows[MENU_ROWS];
static unsigned count;
static HWND owner;
static HMENU installed;
static HBRUSH normal;
static yaca_menu_colors colors;

/* Convert an application menu measurement from logical to current device pixels.
 * @param value int Distance at 96 DPI.
 * @return int result Scaled distance.
 */
static int px(int value)
{
  return MulDiv(value, colors.dpi, 96);
}

/* Fold ASCII access keys without depending on the current input language.
 * @param key WCHAR Letter from a native menu notification.
 * @return WCHAR result Uppercase ASCII or the original code unit.
 */
static WCHAR upper_key(WCHAR key)
{
  return key >= L'a' && key <= L'z' ? (WCHAR)(key - L'a' + L'A') : key;
}

/* Cache a menu's labels once before changing its presentation type.
 * @param menu HMENU Menu owned by the top-level application.
 * @param top int Nonzero only for the frame's main bar.
 * @return void result No return value.
 * @effect Registers captions and rules. Unknown entries keep the native renderer.
 */
static void read_menu(HMENU menu, int top)
{
  int length = GetMenuItemCount(menu);
  for (int pos = 0; pos < length && count < MENU_ROWS; ++pos) {
    MENUITEMINFOW item = {0};
    menu_line *line = &rows[count];
    ZeroMemory(line, sizeof(*line));
    item.cbSize = sizeof(item);
    item.fMask = MIIM_FTYPE | MIIM_ID | MIIM_STRING | MIIM_SUBMENU;
    item.dwTypeData = line->text;
    item.cch = sizeof(line->text) / sizeof(WCHAR);
    if (!GetMenuItemInfoW(menu, pos, TRUE, &item) || (item.fType & MFT_OWNERDRAW)) continue;
    line->separator = !!(item.fType & MFT_SEPARATOR);
    if (!line->separator && !line->text[0]) continue;
    line->menu = menu;
    line->position = (UINT)pos;
    line->top = top;
    WCHAR *suffix = wcschr(line->text, L'\t');
    if (suffix) {
      *suffix++ = 0;
      wcsncpy(line->keys, suffix, sizeof(line->keys) / sizeof(WCHAR) - 1);
    }
    const WCHAR *key = wcschr(line->text, L'&');
    if (key && key[1] && key[1] != L'&') line->mnemonic = upper_key(key[1]);
    HMENU child = item.hSubMenu;
    item.fMask = MIIM_FTYPE | MIIM_DATA;
    item.fType |= MFT_OWNERDRAW;
    item.dwItemData = MENU_TAG + count;
    if (SetMenuItemInfoW(menu, pos, TRUE, &item)) ++count;
    if (child && top) read_menu(child, 0);
  }
}

/* Attach a freshly installed menu to the frame palette or refresh the palette in place.
 * @param window HWND Top-level application window.
 * @param theme const_yaca_menu_colors* Live shared font and palette.
 * @return void result No return value.
 * @effect Retains the native menu for system high contrast. Rebuilds measured captions when DPI changes.
 * @ownership Borrows the font and menu. Owns one solid menu brush while installed.
 */
void yaca_menu_theme(HWND window, const yaca_menu_colors *theme)
{
  HMENU bar = GetMenu(window);
  if (!bar) return;
  int first = installed != bar || owner != window;
  int rescale = !first && colors.dpi != theme->dpi;
  if (theme->system) {
    if (!first) {
      MENUINFO clear = {0};
      clear.cbSize = sizeof(clear);
      clear.fMask = MIM_BACKGROUND | MIM_APPLYTOSUBMENUS;
      clear.hbrBack = NULL;
      SetMenuInfo(bar, &clear);
      for (unsigned i = 0; i < count; ++i) {
        MENUITEMINFOW item = {0};
        item.cbSize = sizeof(item);
        item.fMask = MIIM_FTYPE | MIIM_DATA;
        item.fType = rows[i].separator ? MFT_SEPARATOR : MFT_STRING;
        item.dwItemData = 0;
        SetMenuItemInfoW(rows[i].menu, rows[i].position, TRUE, &item);
      }
      DrawMenuBar(window);
    }
    yaca_menu_release(window);
    return;
  }
  HBRUSH brush = CreateSolidBrush(theme->base);
  if (!brush) return;
  MENUINFO info = {0};
  info.cbSize = sizeof(info);
  info.fMask = MIM_BACKGROUND | MIM_APPLYTOSUBMENUS;
  info.hbrBack = brush;
  if (!SetMenuInfo(bar, &info)) { DeleteObject(brush); return; }
  if (normal) DeleteObject(normal);
  normal = brush;
  colors = *theme;
  owner = window;
  installed = bar;
  if (first) {
    count = 0;
    read_menu(bar, 1);
  } else {
    for (unsigned i = 0; i < count; ++i) {
      MENUITEMINFOW item = {0};
      item.cbSize = sizeof(item);
      item.fMask = MIIM_FTYPE;
      if (rescale) {
        /* USER caches owner-drawn item extents. Cross the type boundary before measuring at a new DPI. */
        item.fType = rows[i].separator ? MFT_SEPARATOR : MFT_STRING;
        SetMenuItemInfoW(rows[i].menu, rows[i].position, TRUE, &item);
        item.fMask |= MIIM_DATA;
        item.dwItemData = MENU_TAG + i;
      }
      item.fType = MFT_OWNERDRAW | (rows[i].separator ? MFT_SEPARATOR : 0);
      SetMenuItemInfoW(rows[i].menu, rows[i].position, TRUE, &item);
    }
  }
  DrawMenuBar(window);
}

/* Drop non-window resources after the owning frame has been destroyed.
 * @param window HWND Owner being retired, ignored if another window is active.
 * @return void result No return value.
 * @effect Clears stale command identities and releases the menu background brush.
 */
void yaca_menu_release(HWND window)
{
  if (window != owner) return;
  if (normal) DeleteObject(normal);
  normal = NULL;
  installed = NULL;
  owner = NULL;
  count = 0;
}

/* Identify one of our own menu entries, keeping unrelated popups separate.
 * @param value ULONG_PTR Opaque native item data.
 * @return const_menu_line* result Cached item, or NULL for other controls and menus.
 */
static const menu_line *identify(ULONG_PTR value)
{
  if (value < MENU_TAG || value - MENU_TAG >= count) return NULL;
  return rows + (value - MENU_TAG);
}

/* Measure a header or popup command in the frame's actual UI font.
 * @param window HWND Active menu owner.
 * @param item MEASUREITEMSTRUCT* Native request with application item data.
 * @return int result Nonzero when the request belongs to this frame menu.
 * @effect Sets item dimensions and restores the leased frame device context.
 */
int yaca_menu_measure(HWND window, MEASUREITEMSTRUCT *item)
{
  if (window != owner || item->CtlType != ODT_MENU) return 0;
  const menu_line *line = identify(item->itemData);
  if (!line) return 0;
  if (line->separator) {
    item->itemHeight = px(9);
    item->itemWidth = 1;
    return 1;
  }
  HDC dc = GetDC(window);
  if (!dc) return 0;
  HGDIOBJ old = SelectObject(dc, colors.font);
  RECT text = {0};
  DrawTextW(dc, line->text, -1, &text, DT_SINGLELINE | DT_CALCRECT);
  SIZE keys = {0};
  if (*line->keys) GetTextExtentPoint32W(dc, line->keys, lstrlenW(line->keys), &keys);
  if (old) SelectObject(dc, old);
  ReleaseDC(window, dc);
  item->itemWidth = text.right + (line->top ? px(10) : px(40) + (keys.cx ? px(32) + keys.cx : 0));
  item->itemHeight = max(text.bottom + px(8), px(line->top ? 25 : 28));
  return 1;
}

/* Paint a single native command, including disabled state, shortcuts and the current option.
 * @param window HWND Current menu frame.
 * @param item const_DRAWITEMSTRUCT* Borrowed geometry and device context.
 * @return int result Nonzero for a fully painted frame item, otherwise zero.
 * @effect Never dispatches or changes a command during a paint.
 */
int yaca_menu_paint(HWND window, const DRAWITEMSTRUCT *item)
{
  if (window != owner || item->CtlType != ODT_MENU) return 0;
  const menu_line *line = identify(item->itemData);
  if (!line) return 0;
  HDC dc = item->hDC;
  int saved = SaveDC(dc);
  if (!saved) return 0;
  RECT r = item->rcItem;
  int disabled = item->itemState & (ODS_DISABLED | ODS_GRAYED);
  int hot = !disabled && (item->itemState & (ODS_SELECTED | ODS_HOTLIGHT));
  COLORREF ink = disabled ? colors.muted : hot ? colors.accent : colors.text;
  SetDCBrushColor(dc, hot ? colors.hover : colors.base);
  FillRect(dc, &r, (HBRUSH)GetStockObject(DC_BRUSH));
  if (line->separator) {
    r.left += px(10);
    r.right -= px(10);
    r.top = (r.top + r.bottom) / 2;
    r.bottom = r.top + max(1, px(1));
    SetDCBrushColor(dc, colors.system ? colors.text : yaca_fx_color(colors.base, colors.muted, 75));
    FillRect(dc, &r, (HBRUSH)GetStockObject(DC_BRUSH));
    RestoreDC(dc, saved);
    return 1;
  }
  SelectObject(dc, colors.font);
  SetBkMode(dc, TRANSPARENT);
  UINT flags = DT_SINGLELINE | DT_VCENTER | (item->itemState & ODS_NOACCEL ? DT_HIDEPREFIX : 0);
  if (line->top) {
    flags |= DT_CENTER;
    if (hot) {
      RECT edge = r;
      edge.top = r.bottom - px(2);
      SetDCBrushColor(dc, colors.accent);
      FillRect(dc, &edge, (HBRUSH)GetStockObject(DC_BRUSH));
    }
  } else {
    if (item->itemState & ODS_CHECKED) {
      yaca_symbol(dc, "tick", r.left + px(6), (r.top + r.bottom - px(16)) / 2, px(16), colors.accent);
    }
    r.left += px(29);
    r.right -= px(14);
    if (*line->keys) {
      SIZE size = {0};
      SetTextColor(dc, hot ? ink : colors.muted);
      DrawTextW(dc, line->keys, -1, &r, DT_SINGLELINE | DT_VCENTER | DT_RIGHT | DT_NOPREFIX);
      GetTextExtentPoint32W(dc, line->keys, lstrlenW(line->keys), &size);
      r.right -= size.cx + px(10);
    }
  }
  SetTextColor(dc, ink);
  DrawTextW(dc, line->text, -1, &r, flags | DT_END_ELLIPSIS);
  RestoreDC(dc, saved);
  return 1;
}

/* Resolve the mnemonic of an owner-drawn item through normal menu navigation.
 * @param menu HMENU Current popup or menu bar.
 * @param letter WCHAR Access key from Windows.
 * @return LRESULT result Native MNC_EXECUTE response for an enabled item, or zero for system fallback.
 */
LRESULT yaca_menu_access(HMENU menu, WCHAR letter)
{
  WCHAR key = upper_key(letter);
  for (unsigned i = 0; key && i < count; ++i) {
    const menu_line *line = rows + i;
    if (line->menu == menu && line->mnemonic == key &&
        !(GetMenuState(menu, line->position, MF_BYPOSITION) & (MF_GRAYED | MF_DISABLED)))
      return MAKELRESULT(line->position, MNC_EXECUTE);
  }
  return 0;
}
