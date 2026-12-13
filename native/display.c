/*
Author: WaterRun
Date: 2026-12-13
File: display.c
Description: Win32 presentation primitives shared by tab, navigation and form renderers. Keep sibling moves atomic and reuse one bounded, UI-thread-only memory surface for small GDI paints.
*/

#include "yaca.h"

/* @struct drawing_surface Reusable compatible bitmap for one active owner-draw callback.
 * @field dc HDC Owned memory context.
 * @field image HBITMAP Owned compatible bitmap.
 * @field original HGDIOBJ Borrowed initial bitmap selected back before destruction.
 * @field width int Physical allocation width.
 * @field height int Physical allocation height.
 * @field saved int Positive saved state while a paint is active, zero otherwise.
 */
typedef struct drawing_surface {
  HDC dc;
  HBITMAP image;
  HGDIOBJ original;
  int width, height, saved;
} drawing_surface;

static drawing_surface surface;

/* Release all reusable resources without deleting the DC's stock bitmap.
 * @param none Uses the single UI-thread surface.
 * @return void result No return value.
 * @ownership Releases storage when idle, never during a nested draw.
 */
void yaca_surface_reset(void)
{
  if (surface.saved) return;
  if (surface.original) SelectObject(surface.dc, surface.original);
  if (surface.image) DeleteObject(surface.image);
  if (surface.dc) DeleteDC(surface.dc);
  ZeroMemory(&surface, sizeof(surface));
}

/* Prepare the same logical coordinates on a small reusable memory DC.
 * @param dest HDC Original owner-draw target.
 * @param area RECT Complete control or row rectangle in target coordinates.
 * @return HDC result An isolated drawing context or the destination for unsupported sizes or nested paints.
 * @effect Creates or grows a shared bitmap. Large documents and printer targets draw directly.
 * @ownership The returned DC is borrowed until yaca_surface_end.
 */
HDC yaca_surface_begin(HDC dest, RECT area)
{
  int w = area.right - area.left, h = area.bottom - area.top;
  if (surface.saved || w < 1 || h < 1 || w > (h <= 128 ? 8192 : 2560) || h > 256 ||
      GetDeviceCaps(dest, TECHNOLOGY) != DT_RASDISPLAY) return dest;
  if (surface.width < w || surface.height < h) {
    int width = max(surface.width, (w + 127) & ~127);
    int height = max(surface.height, (h + 31) & ~31);
    yaca_surface_reset();
    surface.dc = CreateCompatibleDC(dest);
    if (surface.dc) surface.image = CreateCompatibleBitmap(dest, width, height);
    if (surface.image) surface.original = SelectObject(surface.dc, surface.image);
    if (!surface.original) { yaca_surface_reset(); return dest; }
    surface.width = width;
    surface.height = height;
  }
  surface.saved = SaveDC(surface.dc);
  if (!surface.saved) return dest;
  SetViewportOrgEx(surface.dc, -area.left, -area.top, NULL);
  IntersectClipRect(surface.dc, area.left, area.top, area.right, area.bottom);
  SelectObject(surface.dc, GetCurrentObject(dest, OBJ_FONT));
  SetBkMode(surface.dc, TRANSPARENT);
  return surface.dc;
}

/* Publish a completed control in a single clipped transfer and retire the paint scope.
 * @param dest HDC Original device context.
 * @param paint HDC Borrowed context from yaca_surface_begin.
 * @param area RECT Logical rectangle supplied on entry.
 * @return void result No return value.
 * @ownership Restores all state and retains only the reusable allocation.
 */
void yaca_surface_end(HDC dest, HDC paint, RECT area)
{
  if (paint == dest) return;
  RestoreDC(surface.dc, surface.saved);
  BitBlt(dest, area.left, area.top, area.right - area.left, area.bottom - area.top, surface.dc, 0, 0, SRCCOPY);
  surface.saved = 0;
}

/* Window position flags for one placement: its move, repaint and visibility change.
 * @param m const_yaca_placement* Requested placement.
 * @return UINT result Flags for DeferWindowPos or SetWindowPos.
 */
static UINT placement_flags(const yaca_placement *m)
{
  UINT flags = SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOOWNERZORDER | (m->fresh ? SWP_NOCOPYBITS : 0);
  if (m->still) flags |= SWP_NOMOVE | SWP_NOSIZE;
  if (m->visible > 0) flags |= SWP_SHOWWINDOW;
  else if (m->visible < 0) flags |= SWP_HIDEWINDOW;
  return flags;
}

/* Apply a group of sibling moves and visibility changes in one transaction, so Windows repaints the
 * parent once. No child is activated or moved in the stacking order.
 * @param moves const_yaca_placement* Final client coordinates and visibility, all under the same parent.
 * @param count int Number of changed controls.
 * @return int result True after a complete transaction or successful sequential fallback.
 * @effect Uses the native deferred-position API, replaying every change if a handle allocation fails.
 */
int yaca_place_siblings(const yaca_placement *moves, int count)
{
  if (!count) return 1;
  HDWP batch = count > 1 ? BeginDeferWindowPos(count) : NULL;
  for (int i = 0; batch && i < count; ++i) {
    const yaca_placement *m = moves + i;
    batch = DeferWindowPos(batch, m->child, NULL, m->x, m->y, m->width, m->height, placement_flags(m));
  }
  int committed = batch && EndDeferWindowPos(batch);
  int ok = 1;
  for (int i = 0; i < count; ++i) {
    const yaca_placement *m = moves + i;
    if (!committed && !SetWindowPos(m->child, NULL, m->x, m->y, m->width, m->height, placement_flags(m))) ok = 0;
    if (m->fresh) InvalidateRect(m->child, NULL, TRUE);
  }
  return ok;
}
