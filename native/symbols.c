/*
Author: WaterRun
Date: 2026-12-15
File: symbols.c
Description: Small monochrome Win32 symbols, rasterized on an oversampled grid once per display scale. A bounded coverage atlas lets hover colors follow the active theme without allocating a pen on every frame.
*/

#include "yaca.h"
#include "github.inc"
#include <string.h>
#include <stdlib.h>

#define SYMBOL_LIMIT 64
#define DETAIL 4

/* The desktop may lack an alpha-capable display driver. A failed blend falls back to vector GDI.
 * @param destination HDC Receiving display or memory surface.
 * @param left int Left destination pixel.
 * @param top int Top destination pixel.
 * @param width int Destination width.
 * @param height int Destination height.
 * @param source HDC Premultiplied atlas surface.
 * @param x int Source column.
 * @param y int Top atlas row.
 * @param w int Source width.
 * @param h int Source height.
 * @param blend BLENDFUNCTION Per-pixel alpha operation.
 * @return BOOL result True when the target accepted the bitmap.
 * @effect Blends just the symbol bounds into the destination.
 */
typedef BOOL (WINAPI *blend_fn)(HDC destination, int left, int top, int width, int height,
    HDC source, int x, int y, int w, int h, BLENDFUNCTION blend);

/* @struct icon_atlas UI-thread cache. Only the current display scale is retained.
 * @field dc HDC Memory context owning the tinted atlas.
 * @field bitmap HBITMAP Top-down BGRA raster.
 * @field original HGDIOBJ Original bitmap to reselect on teardown.
 * @field pixels DWORD* Borrowed storage of the selected DIB.
 * @field masks BYTE* Per-pixel coverage independent of the current theme.
 * @field names char[SYMBOL_LIMIT][16] Fixed application symbol keys.
 * @field inks COLORREF[SYMBOL_LIMIT] Last tint of each occupied slot.
 * @field count int Number of occupied slots.
 * @field side int Device-pixel width and height of one slot.
 */
typedef struct icon_atlas {
  HDC dc;
  HBITMAP bitmap;
  HGDIOBJ original;
  DWORD *pixels;
  BYTE *masks;
  char names[SYMBOL_LIMIT][16];
  COLORREF inks[SYMBOL_LIMIT];
  int count, side;
} icon_atlas;

static icon_atlas atlas;

/* Release only this UI thread's cached icon resources.
 * @param none Uses the single scale currently cached.
 * @return void result No return value.
 * @effect Restores the original GDI selection before freeing the bitmap, DC and coverage data.
 */
void yaca_symbols_reset(void)
{
  if (atlas.original && atlas.original != HGDI_ERROR) SelectObject(atlas.dc, atlas.original);
  if (atlas.bitmap) DeleteObject(atlas.bitmap);
  if (atlas.dc) DeleteDC(atlas.dc);
  free(atlas.masks);
  ZeroMemory(&atlas, sizeof(atlas));
}

/* Create one top-down raster with a predictable four-byte pixel stride.
 * @param dc HDC Reference device used to create the DIB.
 * @param width int Width in physical pixels.
 * @param height int Height in physical pixels.
 * @param data DWORD** Receives borrowed pixels valid until the bitmap is deleted.
 * @return HBITMAP result New bitmap, or NULL on allocation failure.
 * @ownership The caller must delete the bitmap.
 */
static HBITMAP bitmap32(HDC dc, int width, int height, DWORD **data)
{
  BITMAPINFO info;
  ZeroMemory(&info, sizeof(info));
  info.bmiHeader.biSize = sizeof(info.bmiHeader);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = -height;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  info.bmiHeader.biCompression = BI_RGB;
  return CreateDIBSection(dc, &info, DIB_RGB_COLORS, (void **)data, NULL, 0);
}

/* Convert a design coordinate to either the coverage grid or a destination pixel.
 * @param side int Size of the complete design box.
 * @param n int Position in the 16-unit symbol design.
 * @return int result Rounded coordinate on the chosen drawing grid.
 */
static int unit(int side, int n)
{
  return MulDiv(n, side, 16);
}

/* Fill a solid rectangular element, also used for the menu's three dots.
 * @param dc HDC Destination with saved state.
 * @param r const_RECT* Pixel area.
 * @param color COLORREF Requested foreground.
 * @return void result No return value.
 * @effect Reuses the selected device brush.
 */
static void fill_area(HDC dc, const RECT *r, COLORREF color)
{
  SetDCBrushColor(dc, color);
  FillRect(dc, r, (HBRUSH)GetStockObject(DC_BRUSH));
}

/* Fill the corner badge that marks a folder or drive holding yaca chats: one solid circle,
 * the shape of the logo, flush with the right edge and centered on the bottom edge.
 * @param dc HDC Destination whose pen and brush may be replaced; the caller restores its state.
 * @param side int Width of the vector grid in device pixels.
 * @param color COLORREF Fill color.
 * @return void result No return value.
 * @effect Selects the device brush and the null pen, then paints the circle.
 */
static void badge(HDC dc, int side, COLORREF color)
{
  SelectObject(dc, GetStockObject(DC_BRUSH));
  SetDCBrushColor(dc, color);
  SelectObject(dc, GetStockObject(NULL_PEN));
  Ellipse(dc, unit(side, 10), unit(side, 10), unit(side, 16), unit(side, 16));
}

/* Draw only the corner badge of folder_chat and drive_chat, for example in a dimmer color.
 * @param dc HDC Destination.
 * @param x int Left edge of the icon box in pixels.
 * @param y int Top edge of the icon box in pixels.
 * @param side int Width of the icon grid in device pixels.
 * @param color COLORREF Badge color.
 * @return void result No return value.
 * @effect Paints one filled circle and restores the device context.
 */
void yaca_symbol_badge(HDC dc, int x, int y, int side, COLORREF color)
{
  int saved = SaveDC(dc);
  if (!saved) return;
  OffsetViewportOrgEx(dc, x, y, NULL);
  badge(dc, side, color);
  RestoreDC(dc, saved);
}

/* Draw a compact line icon without relying on a particular symbol font.
 * @param dc HDC Device context with a saved outer state.
 * @param name const_char* ASCII icon name supplied by the view.
 * @param x int Left edge of a 16-DIP box in pixels.
 * @param y int Top edge of the icon in pixels.
 * @param color COLORREF Line color.
 * @param side int Width of the vector grid in device pixels.
 * @return int result One after a completed stroke or zero for an unavailable GDI object.
 * @effect Paints the icon, restores the selected pen and releases the temporary pen.
 */
static int stroke(HDC dc, const char *name, int x, int y, COLORREF color, int side)
{
  HPEN pen = CreatePen(PS_SOLID, unit(side, 1), color);
  int saved;
  if (pen == NULL) return 0;
  saved = SaveDC(dc);
  if (!saved) { DeleteObject(pen); return 0; }
  SelectObject(dc, pen);
  SelectObject(dc, GetStockObject(NULL_BRUSH));
  OffsetViewportOrgEx(dc, x, y, NULL);
  if (!strcmp(name, "radio") || !strcmp(name, "radio_on") || !strcmp(name, "status_dot")) {
    int gap = max(1, side / 16);
    if (strcmp(name, "status_dot")) Ellipse(dc, gap, gap, side - gap + 1, side - gap + 1);
    if (strcmp(name, "radio")) {
      SelectObject(dc, GetStockObject(DC_BRUSH));
      SetDCBrushColor(dc, color);
      SelectObject(dc, GetStockObject(NULL_PEN));
      Ellipse(dc, side / 4, side / 4, side - side / 4, side - side / 4);
    }
  } else if (!strcmp(name, "github")) {
    POINT points[sizeof(github_points) / (2 * sizeof(short))];
    for (size_t i = 0; i < sizeof(points) / sizeof(POINT); ++i) {
      points[i].x = MulDiv(github_points[2 * i], unit(side, 16), 3200);
      points[i].y = MulDiv(github_points[2 * i + 1], unit(side, 16), 3200);
    }
    SelectObject(dc, GetStockObject(DC_BRUSH));
    SetDCBrushColor(dc, color);
    if (BeginPath(dc)) {
      PolyBezier(dc, points, sizeof(points) / sizeof(POINT));
      EndPath(dc);
      FillPath(dc);
    }
  } else if (strcmp(name, "agents") == 0) {
    Ellipse(dc, unit(side, 5), unit(side, 1), unit(side, 11), unit(side, 7));
    /* Center the links on each half-unit child axis. Leave room for the pen below both rings. */
    int left = MulDiv(side, 7, 32), right = side - left, branch = MulDiv(side, 17, 32);
    MoveToEx(dc, unit(side, 8), unit(side, 7), NULL); LineTo(dc, unit(side, 8), branch);
    MoveToEx(dc, left, unit(side, 10), NULL); LineTo(dc, left, branch);
    LineTo(dc, right, branch); LineTo(dc, right, unit(side, 10));
    Ellipse(dc, unit(side, 1), unit(side, 10), unit(side, 6), unit(side, 15));
    Ellipse(dc, unit(side, 10), unit(side, 10), unit(side, 15), unit(side, 15));
  } else if (strcmp(name, "panel") == 0) {
    Rectangle(dc, unit(side, 1), unit(side, 2), unit(side, 15), unit(side, 14));
    MoveToEx(dc, unit(side, 6), unit(side, 3), NULL); LineTo(dc, unit(side, 6), unit(side, 13));
  } else if (!strcmp(name, "file")) {
    Rectangle(dc, unit(side, 3), unit(side, 1), unit(side, 14), unit(side, 15));
    MoveToEx(dc, unit(side, 6), unit(side, 6), NULL); LineTo(dc, unit(side, 11), unit(side, 6));
    MoveToEx(dc, unit(side, 6), unit(side, 9), NULL); LineTo(dc, unit(side, 11), unit(side, 9));
  } else if (strcmp(name, "down") == 0) {
    MoveToEx(dc, unit(side, 4), unit(side, 6), NULL); LineTo(dc, unit(side, 8), unit(side, 10)); LineTo(dc, unit(side, 12), unit(side, 6));
  } else if (strcmp(name, "close") == 0) {
    MoveToEx(dc, unit(side, 4), unit(side, 4), NULL); LineTo(dc, unit(side, 13), unit(side, 13));
    MoveToEx(dc, unit(side, 4), unit(side, 12), NULL); LineTo(dc, unit(side, 13), unit(side, 3));
  } else if (strcmp(name, "home") == 0) {
    MoveToEx(dc, unit(side, 1), unit(side, 8), NULL); LineTo(dc, unit(side, 8), unit(side, 1)); LineTo(dc, unit(side, 15), unit(side, 8));
    MoveToEx(dc, unit(side, 3), unit(side, 6), NULL); LineTo(dc, unit(side, 3), unit(side, 14));
    LineTo(dc, unit(side, 13), unit(side, 14)); LineTo(dc, unit(side, 13), unit(side, 6));
  } else if (strcmp(name, "prev") == 0 || strcmp(name, "next") == 0) {
    int start = name[0] == 'p' ? 10 : 6;
    MoveToEx(dc, unit(side, start), unit(side, 3), NULL); LineTo(dc, unit(side, 16 - start), unit(side, 8)); LineTo(dc, unit(side, start), unit(side, 13));
  } else if (strcmp(name, "running") == 0 || strcmp(name, "attention") == 0) {
    Ellipse(dc, unit(side, 1), unit(side, 1), unit(side, 15), unit(side, 15));
    MoveToEx(dc, unit(side, 8), unit(side, 4), NULL); LineTo(dc, unit(side, 8), unit(side, 9));
    if (name[0] == 'a') Rectangle(dc, unit(side, 8), unit(side, 11), unit(side, 9), unit(side, 12));
    else LineTo(dc, unit(side, 11), unit(side, 9));
  } else if (!strcmp(name, "reset")) {
    POINT arc[] = {{unit(side, 2),unit(side, 6)}, {unit(side, 3),unit(side, 3)}, {unit(side, 5),unit(side, 2)}, {unit(side, 8),unit(side, 2)},
        {unit(side, 12),unit(side, 2)}, {unit(side, 14),unit(side, 5)}, {unit(side, 14),unit(side, 8)},
        {unit(side, 14),unit(side, 12)}, {unit(side, 11),unit(side, 14)}, {unit(side, 8),unit(side, 14)},
        {unit(side, 5),unit(side, 14)}, {unit(side, 3),unit(side, 13)}, {unit(side, 2),unit(side, 10)}};
    PolyBezier(dc, arc, sizeof(arc) / sizeof(arc[0]));
    MoveToEx(dc, unit(side, 2), unit(side, 1), NULL); LineTo(dc, unit(side, 2), unit(side, 6)); LineTo(dc, unit(side, 7), unit(side, 6));
  } else if (!strcmp(name, "tick")) {
    MoveToEx(dc, unit(side, 2), unit(side, 8), NULL);
    LineTo(dc, unit(side, 6), unit(side, 12)); LineTo(dc, unit(side, 14), unit(side, 4));
  } else if (!strcmp(name, "up")) {
    MoveToEx(dc, unit(side, 4), unit(side, 10), NULL); LineTo(dc, unit(side, 8), unit(side, 6)); LineTo(dc, unit(side, 12), unit(side, 10));
  } else if (!strcmp(name, "browse")) {
    MoveToEx(dc, unit(side, 7), unit(side, 3), NULL); LineTo(dc, unit(side, 2), unit(side, 3));
    LineTo(dc, unit(side, 2), unit(side, 14)); LineTo(dc, unit(side, 13), unit(side, 14)); LineTo(dc, unit(side, 13), unit(side, 9));
    MoveToEx(dc, unit(side, 8), unit(side, 2), NULL); LineTo(dc, unit(side, 14), unit(side, 2)); LineTo(dc, unit(side, 14), unit(side, 8));
    MoveToEx(dc, unit(side, 14), unit(side, 2), NULL); LineTo(dc, unit(side, 7), unit(side, 9));
  } else if (strcmp(name, "arrow") == 0) {
    MoveToEx(dc, unit(side, 1), unit(side, 8), NULL); LineTo(dc, unit(side, 15), unit(side, 8));
    MoveToEx(dc, unit(side, 9), unit(side, 2), NULL); LineTo(dc, unit(side, 15), unit(side, 8)); LineTo(dc, unit(side, 9), unit(side, 14));
  } else if (strcmp(name, "chat") == 0) {
    MoveToEx(dc, unit(side, 1), unit(side, 2), NULL); LineTo(dc, unit(side, 15), unit(side, 2)); LineTo(dc, unit(side, 15), unit(side, 12));
    LineTo(dc, unit(side, 8), unit(side, 12)); LineTo(dc, unit(side, 5), unit(side, 15)); LineTo(dc, unit(side, 5), unit(side, 12));
    LineTo(dc, unit(side, 1), unit(side, 12)); LineTo(dc, unit(side, 1), unit(side, 2));
    MoveToEx(dc, unit(side, 4), unit(side, 6), NULL); LineTo(dc, unit(side, 12), unit(side, 6));
    MoveToEx(dc, unit(side, 4), unit(side, 9), NULL); LineTo(dc, unit(side, 9), unit(side, 9));
  } else if (!strcmp(name, "eye") || !strcmp(name, "hidden")) {
    POINT eye[] = {{unit(side, 1),unit(side, 8)}, {unit(side, 4),unit(side, 1)}, {unit(side, 12),unit(side, 1)}, {unit(side, 15),unit(side, 8)},
                   {unit(side, 12),unit(side, 15)}, {unit(side, 4),unit(side, 15)}, {unit(side, 1),unit(side, 8)}};
    PolyBezier(dc, eye, 7);
    Ellipse(dc, unit(side, 6), unit(side, 6), unit(side, 11), unit(side, 11));
    if (name[0] == 'h') {
      MoveToEx(dc, unit(side, 2), unit(side, 1), NULL);
      LineTo(dc, unit(side, 15), unit(side, 15));
    }
  } else if (!strcmp(name, "marked")) {
    POINT points[] = { {unit(side, 3),unit(side, 15)}, {unit(side, 3),unit(side, 2)}, {unit(side, 13),unit(side, 2)},
                       {unit(side, 13),unit(side, 15)}, {unit(side, 8),unit(side, 11)} };
    SelectObject(dc, GetStockObject(DC_BRUSH));
    SetDCBrushColor(dc, color);
    Polygon(dc, points, 5);
  } else if (!strcmp(name, "dots")) {
    for (int n = 2; n <= 12; n += 5) {
      RECT dot = {unit(side, n), unit(side, 7), unit(side, n + 2), unit(side, 9)};
      fill_area(dc, &dot, color);
    }
  } else if (!strcmp(name, "mark")) {
    MoveToEx(dc, unit(side, 3), unit(side, 15), NULL); LineTo(dc, unit(side, 3), unit(side, 2)); LineTo(dc, unit(side, 13), unit(side, 2));
    LineTo(dc, unit(side, 13), unit(side, 15)); LineTo(dc, unit(side, 8), unit(side, 11)); LineTo(dc, unit(side, 3), unit(side, 15));
  } else if (!strcmp(name, "update")) {
    MoveToEx(dc, unit(side, 8), unit(side, 1), NULL); LineTo(dc, unit(side, 8), unit(side, 11));
    MoveToEx(dc, unit(side, 3), unit(side, 6), NULL); LineTo(dc, unit(side, 8), unit(side, 11)); LineTo(dc, unit(side, 13), unit(side, 6));
    MoveToEx(dc, unit(side, 1), unit(side, 12), NULL); LineTo(dc, unit(side, 1), unit(side, 15)); LineTo(dc, unit(side, 15), unit(side, 15)); LineTo(dc, unit(side, 15), unit(side, 12));
  } else if (strcmp(name, "info") == 0) {
    Ellipse(dc, unit(side, 1), unit(side, 1), unit(side, 15), unit(side, 15));
    MoveToEx(dc, unit(side, 8), unit(side, 7), NULL);
    LineTo(dc, unit(side, 8), unit(side, 12));
    Rectangle(dc, unit(side, 8), unit(side, 4), unit(side, 9), unit(side, 5));
  } else if (strcmp(name, "shield") == 0) {
    MoveToEx(dc, unit(side, 8), unit(side, 1), NULL); LineTo(dc, unit(side, 14), unit(side, 3)); LineTo(dc, unit(side, 14), unit(side, 8));
    LineTo(dc, unit(side, 12), unit(side, 12)); LineTo(dc, unit(side, 8), unit(side, 15)); LineTo(dc, unit(side, 4), unit(side, 12));
    LineTo(dc, unit(side, 2), unit(side, 8)); LineTo(dc, unit(side, 2), unit(side, 3)); LineTo(dc, unit(side, 8), unit(side, 1));
    MoveToEx(dc, unit(side, 5), unit(side, 7), NULL); LineTo(dc, unit(side, 7), unit(side, 9)); LineTo(dc, unit(side, 11), unit(side, 5));
  } else if (strcmp(name, "plus") == 0) {
    MoveToEx(dc, unit(side, 2), unit(side, 8), NULL); LineTo(dc, unit(side, 14), unit(side, 8));
    MoveToEx(dc, unit(side, 8), unit(side, 2), NULL); LineTo(dc, unit(side, 8), unit(side, 14));
  } else if (strcmp(name, "search") == 0) {
    Ellipse(dc, unit(side, 1), unit(side, 1), unit(side, 12), unit(side, 12));
    MoveToEx(dc, unit(side, 10), unit(side, 10), NULL); LineTo(dc, unit(side, 15), unit(side, 15));
  } else if (strcmp(name, "photo") == 0) {
    Rectangle(dc, unit(side, 1), unit(side, 2), unit(side, 15) + 1, unit(side, 14) + 1);
    Ellipse(dc, unit(side, 4), unit(side, 4), unit(side, 7), unit(side, 7));
    MoveToEx(dc, unit(side, 1), unit(side, 12), NULL); LineTo(dc, unit(side, 5), unit(side, 9));
    LineTo(dc, unit(side, 8), unit(side, 11)); LineTo(dc, unit(side, 11), unit(side, 7));
    LineTo(dc, unit(side, 15), unit(side, 11));
  } else if (strcmp(name, "folder") == 0) {
    MoveToEx(dc, unit(side, 1), unit(side, 13), NULL); LineTo(dc, unit(side, 1), unit(side, 3));
    LineTo(dc, unit(side, 6), unit(side, 3)); LineTo(dc, unit(side, 8), unit(side, 5));
    LineTo(dc, unit(side, 15), unit(side, 5)); LineTo(dc, unit(side, 15), unit(side, 13)); LineTo(dc, unit(side, 1), unit(side, 13));
  } else if (strcmp(name, "folder_chat") == 0) {
    /* The outline stops short of the corner badge, leaving a clear gap around it. */
    MoveToEx(dc, unit(side, 8), unit(side, 13), NULL); LineTo(dc, unit(side, 1), unit(side, 13));
    LineTo(dc, unit(side, 1), unit(side, 3)); LineTo(dc, unit(side, 6), unit(side, 3));
    LineTo(dc, unit(side, 8), unit(side, 5)); LineTo(dc, unit(side, 15), unit(side, 5)); LineTo(dc, unit(side, 15), unit(side, 9));
    badge(dc, side, color);
  } else if (strcmp(name, "send") == 0) {
    MoveToEx(dc, unit(side, 2), unit(side, 8), NULL); LineTo(dc, unit(side, 8), unit(side, 2)); LineTo(dc, unit(side, 14), unit(side, 8));
    MoveToEx(dc, unit(side, 8), unit(side, 2), NULL); LineTo(dc, unit(side, 8), unit(side, 15));
  } else if (strcmp(name, "stop") == 0) {
    RECT box = {unit(side, 3), unit(side, 3), unit(side, 13), unit(side, 13)};
    fill_area(dc, &box, color);
  } else if (strcmp(name, "play") == 0) {
    POINT tip[3] = {{unit(side, 4), unit(side, 2)}, {unit(side, 13), unit(side, 8)}, {unit(side, 4), unit(side, 14)}};
    SelectObject(dc, GetStockObject(DC_BRUSH));
    SetDCBrushColor(dc, color);
    Polygon(dc, tip, 3);
  } else if (strcmp(name, "settings") == 0) {
    int row;
    for (row = 0; row < 3; row++) {
      int height = unit(side, 3 + row * 5), left = unit(side, row == 1 ? 10 : 4);
      MoveToEx(dc, unit(side, 1), height, NULL); LineTo(dc, unit(side, 15), height);
      MoveToEx(dc, left, height - unit(side, 2), NULL); LineTo(dc, left, height + unit(side, 2));
    }
  } else if (!strcmp(name, "keyboard")) {
    Rectangle(dc, unit(side, 1), unit(side, 3), unit(side, 15), unit(side, 14));
    for (int i = 4; i <= 12; i += 4) {
      MoveToEx(dc, unit(side, i), unit(side, 6), NULL); LineTo(dc, unit(side, i + 1), unit(side, 6));
    }
    MoveToEx(dc, unit(side, 5), unit(side, 10), NULL); LineTo(dc, unit(side, 12), unit(side, 10));
  } else if (strcmp(name, "monitor") == 0) {
    RoundRect(dc, unit(side, 1), unit(side, 2), unit(side, 15), unit(side, 12), unit(side, 3), unit(side, 3));
    MoveToEx(dc, unit(side, 8), unit(side, 11), NULL); LineTo(dc, unit(side, 8), unit(side, 14));
    MoveToEx(dc, unit(side, 4), unit(side, 14), NULL); LineTo(dc, unit(side, 12), unit(side, 14));
  } else if (!strcmp(name, "drive")) {
    MoveToEx(dc, unit(side, 1), unit(side, 9), NULL);
    LineTo(dc, unit(side, 3), unit(side, 3)); LineTo(dc, unit(side, 13), unit(side, 3));
    LineTo(dc, unit(side, 15), unit(side, 9));
    Rectangle(dc, unit(side, 1), unit(side, 9), unit(side, 15) + 1, unit(side, 14) + 1);
    MoveToEx(dc, unit(side, 10), unit(side, 11), NULL); LineTo(dc, unit(side, 13), unit(side, 11));
  } else if (!strcmp(name, "drive_chat")) {
    /* The badge takes the place of the indicator; the case stops short of it. */
    MoveToEx(dc, unit(side, 8), unit(side, 14), NULL); LineTo(dc, unit(side, 1), unit(side, 14));
    LineTo(dc, unit(side, 1), unit(side, 9)); LineTo(dc, unit(side, 3), unit(side, 3));
    LineTo(dc, unit(side, 13), unit(side, 3)); LineTo(dc, unit(side, 15), unit(side, 9)); LineTo(dc, unit(side, 1), unit(side, 9));
    badge(dc, side, color);
  } else if (strcmp(name, "disk") == 0) {
    Ellipse(dc, unit(side, 1), unit(side, 1), unit(side, 15), unit(side, 15));
    MoveToEx(dc, unit(side, 8), unit(side, 1), NULL); LineTo(dc, unit(side, 8), unit(side, 8)); LineTo(dc, unit(side, 15), unit(side, 8));
  } else if (strcmp(name, "copy") == 0) {
    RoundRect(dc, unit(side, 5), unit(side, 5), unit(side, 15), unit(side, 15), unit(side, 3), unit(side, 3));
    MoveToEx(dc, unit(side, 2), unit(side, 11), NULL); LineTo(dc, unit(side, 2), unit(side, 1)); LineTo(dc, unit(side, 10), unit(side, 1));
  } else if (strcmp(name, "model") == 0) {
    Ellipse(dc, unit(side, 1), unit(side, 1), unit(side, 15), unit(side, 15));
    Ellipse(dc, unit(side, 6), unit(side, 6), unit(side, 10), unit(side, 10));
  }
  RestoreDC(dc, saved);
  DeleteObject(pen);
  return 1;
}

/* Resolve the current-scale cache or construct it on first use.
 * @param dc HDC Reference surface.
 * @param side int Side of the requested glyph.
 * @return int result True if the current cache is usable.
 * @effect Replaces an old scale and releases all partial resources if creation fails.
 */
static int prepare(HDC dc, int side)
{
  if (side < 8 || side > 128) return 0;
  if (atlas.side == side) return 1;
  yaca_symbols_reset();
  atlas.dc = CreateCompatibleDC(dc);
  if (atlas.dc) atlas.bitmap = bitmap32(dc, side, side * SYMBOL_LIMIT, &atlas.pixels);
  if (atlas.bitmap) atlas.original = SelectObject(atlas.dc, atlas.bitmap);
  atlas.masks = (BYTE *)malloc((size_t)side * side * SYMBOL_LIMIT);
  if (!atlas.original || atlas.original == HGDI_ERROR || !atlas.masks || !atlas.pixels) {
    yaca_symbols_reset();
    return 0;
  }
  atlas.side = side;
  return 1;
}

/* Rasterize one symbol and average coverage, keeping the destination exactly at native resolution.
 * @param dc HDC Destination used for compatible temporary storage.
 * @param key const_char* Bounded internal icon name.
 * @return int result Atlas index, or -1 when direct GDI is preferable.
 * @effect Allocates the oversampled raster on cache misses only. Never samples desktop pixels.
 */
static int coverage(HDC dc, const char *key)
{
  for (int i = 0; i < atlas.count; ++i)
    if (!strcmp(atlas.names[i], key)) return i;
  if (atlas.count == SYMBOL_LIMIT || strlen(key) >= sizeof(atlas.names[0])) return -1;
  int side = atlas.side, high = side * DETAIL;
  if (!strcmp(key, "radio") || !strcmp(key, "radio_on") || !strcmp(key, "status_dot")) {
    /* Integrate concentric circles at subpixel centers, with exact symmetry even on odd-size controls. */
    int slot = atlas.count++;
    strcpy(atlas.names[slot], key);
    atlas.inks[slot] = CLR_INVALID;
    BYTE *mask = atlas.masks + slot * side * side;
    int ring = strcmp(key, "status_dot") != 0, dot = strcmp(key, "radio") != 0;
    int outer = side * 15 / 2, inner = side * 13 / 2, center = side * 7 / 2;
    for (int y = 0; y < side; ++y) {
      for (int x = 0; x < side; ++x) {
        int samples = 0;
        for (int v = 0; v < 8; ++v) {
          int dy = 16 * y + 2 * v + 1 - 8 * side;
          for (int u = 0; u < 8; ++u) {
            int dx = 16 * x + 2 * u + 1 - 8 * side;
            int d = dx * dx + dy * dy;
            samples += (ring && d <= outer * outer && d >= inner * inner) || (dot && d <= center * center);
          }
        }
        mask[y * side + x] = (BYTE)((samples * 255 + 32) / 64);
      }
    }
    return slot;
  }
  DWORD *pixels = NULL;
  HDC tmp = CreateCompatibleDC(dc);
  if (!tmp) return -1;
  HBITMAP image = bitmap32(dc, high, high, &pixels);
  HGDIOBJ old = image ? SelectObject(tmp, image) : NULL;
  int slot = -1;
  if (old && old != HGDI_ERROR && pixels) {
    ZeroMemory(pixels, (size_t)high * high * sizeof(*pixels));
    int origin = side == 16 ? DETAIL / 2 : 0;
    if (stroke(tmp, key, origin, origin, RGB(255,255,255), high) && GdiFlush()) {
      slot = atlas.count++;
      strcpy(atlas.names[slot], key);
      atlas.inks[slot] = CLR_INVALID;
      BYTE *dst = atlas.masks + slot * side * side;
      for (int y = 0; y < high; y += DETAIL) {
        for (int x = 0; x < high; x += DETAIL) {
          int sum = 0;
          for (int v = 0; v < DETAIL; ++v) {
            const DWORD *row = pixels + (y + v) * high + x;
            for (int u = 0; u < DETAIL; ++u) sum += (int)(row[u] & 255);
          }
          *dst++ = (BYTE)((sum + DETAIL * DETAIL / 2) / (DETAIL * DETAIL));
        }
      }
    }
    SelectObject(tmp, old);
  }
  if (image) DeleteObject(image);
  DeleteDC(tmp);
  return slot;
}

/* Draw a single native-size glyph with current foreground and transparency.
 * @param dc HDC Destination on the UI thread.
 * @param name const_char* Internal UTF-8 glyph identifier.
 * @param x int Left pixel.
 * @param y int Top pixel.
 * @param side int Width and height in device pixels.
 * @param ink COLORREF Requested display color.
 * @return void result No return value.
 * @effect Reuses cached coverage and premultiplies on color changes. Falls back to a direct pen if needed.
 */
void yaca_symbol(HDC dc, const char *name, int x, int y, int side, COLORREF ink)
{
  static blend_fn blend;
  static int tried;
  if (!tried) {
    HMODULE gdi = GetModuleHandleW(L"gdi32.dll");
    if (gdi) blend = (blend_fn)(void *)GetProcAddress(gdi, "GdiAlphaBlend");
    tried = 1;
  }
  if (blend && prepare(dc, side)) {
    int slot = coverage(dc, name);
    if (slot >= 0) {
      if (atlas.inks[slot] != ink) {
        int n = side * side;
        const BYTE *src = atlas.masks + slot * n;
        DWORD *dst = atlas.pixels + slot * n;
        if (atlas.inks[slot] != CLR_INVALID) GdiFlush();
        for (int i = 0; i < n; ++i) {
          DWORD a = src[i];
          dst[i] = (a << 24) | (((GetRValue(ink) * a + 127) / 255) << 16) |
              (((GetGValue(ink) * a + 127) / 255) << 8) | ((GetBValue(ink) * a + 127) / 255);
        }
        atlas.inks[slot] = ink;
      }
      BLENDFUNCTION alpha = {AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
      if (blend(dc, x, y, side, side, atlas.dc, 0, slot * side, side, side, alpha)) return;
    }
  }
  stroke(dc, name, x, y, ink, side);
}
