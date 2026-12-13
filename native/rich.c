/*
Author: WaterRun
Date: 2026-12-13
File: rich.c
Description: Insert bounded batches of internal text styles through one RichEdit stream. Only fixed formatting directives are emitted. File and model text cannot supply rich text commands, links, pictures or objects.
*/

#include "yaca.h"
#include <richedit.h>
#include <string.h>

/* @struct fragment Cursor over an immutable, temporary string during EM_STREAMIN.
 * @field data const_char* Next byte to be copied.
 * @field left size_t Number of unread bytes.
 */
typedef struct fragment {
  const char *data;
  size_t left;
} fragment;

/* Supply the number of bytes requested by the RichEdit parser, including a final zero count.
 * @param cookie DWORD_PTR Synchronous pointer to the local cursor.
 * @param dest LPBYTE Caller-owned receive area.
 * @param request LONG Maximum number of bytes to transfer.
 * @param copied LONG* Receives the actual byte count.
 * @return DWORD result Zero on success, nonzero for an invalid length.
 * @effect Copies bytes and advances the local cursor. Does not re-enter Lua.
 */
static DWORD CALLBACK read_fragment(DWORD_PTR cookie, LPBYTE dest, LONG request, LONG *copied)
{
  fragment *source = (fragment *)cookie;
  if (request < 0) { *copied = 0; return 1; }
  size_t n = min((size_t)request, source->left);
  if (n) memcpy(dest, source->data, n);
  source->data += n;
  source->left -= n;
  *copied = (LONG)n;
  return 0;
}

/* Encode literal characters using signed UTF-16 units supported by classic RichEdit.
 * @param buffer luaL_Buffer* Fragment being built.
 * @param text const_WCHAR* Counted text or system font family.
 * @param count int UTF-16 units in text.
 * @param family int Nonzero inside a font table entry, where semicolon is a delimiter.
 * @return void result No return value.
 * @effect Appends escaped bytes without interpreting backslashes or braces in external input.
 * @error Lua may raise on allocation failure.
 */
static void literal(luaL_Buffer *buffer, const WCHAR *text, int count, int family)
{
  char value[24];
  for (int i = 0; i < count; ++i) {
    WCHAR c = text[i];
    if (family && (c == L';' || c < 32)) c = L' ';
    if (c == L'\n') luaL_addstring(buffer, "\\par ");
    else if (c == L'\t') luaL_addstring(buffer, "\\tab ");
    else if (c >= 32 && c < 127) {
      if (c == L'{' || c == L'}' || c == L'\\') luaL_addchar(buffer, '\\');
      luaL_addchar(buffer, (char)c);
    } else {
      int size = wsprintfA(value, "\\u%d?", (int)(short)c);
      luaL_addlstring(buffer, value, size);
    }
  }
}

/* Map the application's bounded palette to the one-based color table.
 * @param colors COLORREF* Fixed storage for up to 96 colors.
 * @param used int* Count of registered colors.
 * @param color COLORREF Requested foreground or highlight.
 * @return int result Zero for automatic, a positive index for a known color, or -1 on overflow.
 * @effect Registers each distinct non-automatic color once.
 */
static int color_id(COLORREF *colors, int *used, COLORREF color)
{
  if (color == CLR_INVALID) return 0;
  for (int i = 0; i < *used; ++i) if (colors[i] == color) return i + 1;
  if (*used == 96) return -1;
  colors[*used] = color;
  return ++*used;
}

/* Generate a private fragment in a Lua-managed buffer and synchronously insert it.
 * @param L lua_State* Owns temporary staging memory.
 * @param window HWND Destination with the insertion caret already at the end.
 * @param runs yaca_text_run* Internal span data pinned by Lua until this call returns.
 * @param count int Positive span count.
 * @param body const_WCHAR* Normal font family.
 * @param mono const_WCHAR* Monospaced font family.
 * @param stops const_int* Optional zero-terminated right edges of the cells in twips.
 * @param border COLORREF Color of the shared horizontal and vertical grid lines.
 * @param panel COLORREF Code cell background or CLR_INVALID for a data table or normal text.
 * @return int result One on success. On zero the caller verifies or removes any partial insertion.
 * @ownership Only borrows strings. Temporary storage is removed from the Lua stack on all returns.
 * @effect Populates span offsets and inserts a single escaped RTF fragment.
 * @error Raises on insufficient Lua memory.
 */
int yaca_insert_runs(lua_State *L, HWND window, yaca_text_run *runs, int count, const WCHAR *body, const WCHAR *mono,
                     const int *stops, COLORREF border, COLORREF panel)
{
  int top = lua_gettop(L);
  COLORREF colors[96];
  int used = 0, longest = 0;
  if (stops) color_id(colors, &used, border);
  int fill = color_id(colors, &used, panel);
  for (int i = 0; i < count; ++i) {
    if (color_id(colors, &used, runs[i].fore) < 0 || color_id(colors, &used, runs[i].back) < 0) return 0;
    longest = max(longest, runs[i].bytes);
  }
  WCHAR *wide = lua_newuserdatauv(L, ((size_t)longest + 1) * sizeof(WCHAR), 0);
  luaL_Buffer packet;
  char temp[128];
  luaL_buffinit(L, &packet);
  luaL_addstring(&packet, "{\\rtf1\\ansi\\ansicpg1252\\deff0\\uc1{\\fonttbl{\\f0\\fnil\\fcharset1 ");
  literal(&packet, body, lstrlenW(body), 1);
  luaL_addstring(&packet, ";}{\\f1\\fmodern\\fcharset1 ");
  literal(&packet, mono, lstrlenW(mono), 1);
  luaL_addstring(&packet, ";}}{\\colortbl;");
  for (int i = 0; i < used; ++i) {
    int n = wsprintfA(temp, "\\red%d\\green%d\\blue%d;", GetRValue(colors[i]), GetGValue(colors[i]), GetBValue(colors[i]));
    luaL_addlstring(&packet, temp, n);
  }
  luaL_addstring(&packet, "}\\pard\\sa28");
  LONG pos = 0;
  int indent = -1, valid = 1;
  for (int i = 0; i < count; ++i) {
    yaca_text_run *run = runs + i;
    if (stops && run->column) {
      if (i) luaL_addstring(&packet, "\\cell ");
      if (run->column == 1) {
        if (i) luaL_addstring(&packet, "\\row ");
        if (fill) luaL_addstring(&packet, "\\trowd\\trgaph180\\trleft200\\trautofit0");
        else luaL_addstring(&packet, "\\trowd\\trgaph80\\trleft90\\trrh360\\trautofit0");
        for (int j = 0; stops[j]; ++j) {
          /* RichEdit substitutes white for every syntax color on a dark shaded cell.
             In dark mode let the framed source use the document's native background. */
          if (fill && GetRValue(panel) > 127) luaL_addlstring(&packet, temp, wsprintfA(temp,
              "\\clcbpat%d\\clpadl180\\clpadfl3\\clpadt120\\clpadft3\\clpadb120\\clpadfb3", fill));
          luaL_addstring(&packet, "\\clvertalc\\clNoWrap\\clbrdrt\\brdrs\\brdrw15\\brdrcf1"
              "\\clbrdrl\\brdrs\\brdrw15\\brdrcf1\\clbrdrb\\brdrs\\brdrw15\\brdrcf1"
              "\\clbrdrr\\brdrs\\brdrw15\\brdrcf1");
          luaL_addlstring(&packet, temp, wsprintfA(temp, "\\cellx%d", stops[j]));
        }
      }
      if (fill) luaL_addstring(&packet, "\\pard\\intbl\\sb16\\sa16\\li80\\ri80");
      else luaL_addstring(&packet, "\\pard\\intbl\\sb40\\sa40");
      luaL_addstring(&packet, run->align == 3 ? "\\qr" : run->align == 2 ? "\\qc" : "\\ql");
    }
    int units = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, run->text, run->bytes, wide, longest);
    if (!units) { valid = 0; break; }
    int leading = 0;
    while (leading < units && wide[leading] == L'\n') ++leading;
    literal(&packet, wide, leading, 0);
    run->first = pos + leading;
    run->last = pos += units;
    if (leading == units) continue;
    if (!stops && indent != run->indent) {
      indent = run->indent;
      luaL_addlstring(&packet, temp, wsprintfA(temp, "\\li%d", indent));
    }
    int fg = color_id(colors, &used, run->fore);
    int bg = color_id(colors, &used, run->back);
    int n = wsprintfA(temp, "\\plain\\f%d\\fs%d\\cf%d\\highlight%d", run->mono, run->size, fg, bg);
    luaL_addlstring(&packet, temp, n);
    if (run->effects & CFE_BOLD) luaL_addstring(&packet, "\\b");
    if (run->effects & CFE_ITALIC) luaL_addstring(&packet, "\\i");
    if (run->effects & CFE_STRIKEOUT) luaL_addstring(&packet, "\\strike");
    if (run->effects & CFE_UNDERLINE) luaL_addstring(&packet, "\\ul");
    luaL_addchar(&packet, ' ');
    literal(&packet, wide + leading, units - leading, 0);
  }
  if (stops) luaL_addstring(&packet, "\\cell\\row\\pard\\plain ");
  luaL_addchar(&packet, '}');
  luaL_pushresult(&packet);
  if (valid) {
    fragment source;
    source.data = lua_tolstring(L, -1, &source.left);
    EDITSTREAM stream = { (DWORD_PTR)&source, 0, read_fragment };
    SendMessageW(window, EM_STREAMIN, SF_RTF | SFF_SELECTION, (LPARAM)&stream);
    valid = stream.dwError == 0;
  }
  lua_settop(L, top);
  return valid;
}
