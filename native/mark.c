/*
Author: WaterRun
Date: 2026-12-12
File: mark.c
Description: Rasterizes the logo's circular layers at the actual control resolution. The orbital position, eyelids and gaze share one clock.
*/

#include "yaca.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define TAU 6.28318530717958647692

/* @struct mark_circle Filled disk or dashed stroke in the source SVG coordinate system.
 * @field x double Center x.
 * @field y double Center y.
 * @field radius double Radius of the disk or stroke centerline.
 * @field width double Stroke width, zero for a filled disk.
 * @field on double Length of a painted arc.
 * @field off double Length of the following gap.
 * @field start double Initial gap measured clockwise from the rightmost point.
 * @field ratio double Vertical scaling around the center for a resting mouth.
 * @field ink DWORD RGB value encoded as 0xRRGGBB.
 */
typedef struct mark_circle {
  double x, y, radius, width, on, off, start, ratio;
  DWORD ink;
} mark_circle;

#include "mark.inc"

/* Blend a single edge pixel using the distance from its center to the boundary.
 * @param bg DWORD Existing DIB color.
 * @param fg DWORD Layer color.
 * @param coverage double Covered fraction between zero and one.
 * @return DWORD result Blended color in the same 0xRRGGBB order.
 */
static DWORD mix(DWORD bg, DWORD fg, double coverage)
{
  DWORD a = (DWORD)(coverage * 256);
  DWORD b = 256 - a;
  return ((((fg & 0xff00ff) * a + (bg & 0xff00ff) * b) >> 8) & 0xff00ff)
       | ((((fg & 0x00ff00) * a + (bg & 0x00ff00) * b) >> 8) & 0x00ff00);
}

/* Draw a circular layer, flattening eyelids and bending the closed mouth into a smile.
 * @param pixels DWORD* Top-down square DIB buffer.
 * @param size int Edge length in pixels.
 * @param circle mark_circle Positioned geometry of this layer.
 * @param open double Amount of eye or mouth opening, one at rest.
 * @param rim int Whether a blue body needs contrast against a dark background.
 * @return void result No return value.
 * @effect Blends only pixels in the clipped bounding box of the circle.
 */
static void draw_circle(DWORD *pixels, int size, mark_circle circle, double open, int rim)
{
  double scale = size / 304.0, pad = 24 * scale;
  double half = circle.width > 0 ? max(0.5, circle.width * scale / 2) : 0;
  double cx = circle.x * scale + pad, cy = circle.y * scale + pad, r = circle.radius * scale;
  double bend = circle.ratio < 1 ? max(0, 1 - open) : 0;
  double radius_y = max(0.6, r * (circle.ratio * open + 0.12 * bend));
  double bound = r + half + 1;
  int x, y;
  for (y = max(0, (int)(cy - bound)); y < size && y < cy + bound; ++y) {
    for (x = max(0, (int)(cx - bound)); x < size && x < cx + bound; ++x) {
      double dx = x + 0.5 - cx, dy = y + 0.5 - cy;
      double d;
      DWORD ink = circle.ink;
      dy -= bend * (0.18 * r - 0.42 * dx * dx / r);
      d = (sqrt(dx * dx / (r * r) + dy * dy / (radius_y * radius_y)) - 1) * min(r, radius_y);
      if (rim && d > -1.2) ink = 0x9badff;
      DWORD *pixel = pixels + y * size + x;
      if (half > 0) {
        double angle, along;
        if (fabs(d) >= half + 0.5) continue;
        angle = atan2(dy, dx);
        if (angle < 0) angle += TAU;
        along = fmod(angle * circle.radius - circle.start, circle.on + circle.off);
        if (along > circle.on) continue;
        d = fabs(d) - half;
      }
      if (d <= -0.5) *pixel = ink;
      else if (d < 0.5) *pixel = mix(*pixel, ink, 0.5 - d);
    }
  }
}

/* The active mark owns one reusable pair of planes on the UI thread. A change
   of size, theme or mood rebuilds the background, orbit and planet only. */
static DWORD *planes;
static int cached_edge, cached_tone;
static COLORREF cached_background;

/* Retire the shared artwork cache on control destruction.
 * @param none No arguments.
 * @return void result No return value.
 * @ownership Releases both planes. Other logo controls rebuild them on their next paint.
 */
void yaca_release_mark(void)
{
  free(planes);
  planes = NULL;
  cached_edge = 0;
}

/* Draw one frame from the same circles used to create the static icon.
 * @param dc HDC Owner-draw destination.
 * @param size int Edge length in pixels.
 * @param pose const_yaca_pose* Orbital position and expression.
 * @param background COLORREF Control background.
 * @return void result No return value. An invalid size or failed allocation leaves the background intact.
 * @effect Paints the complete frame in one transfer to avoid partially drawn faces.
 * @ownership Reuses the two UI-thread planes until the mark is destroyed or resized.
 */
void yaca_draw_mark(HDC dc, int size, const yaca_pose *pose, COLORREF background)
{
  BITMAPINFO info;
  DWORD *pixels;
  DWORD base = RGB(GetBValue(background), GetGValue(background), GetRValue(background));
  double angle = pose->phase * TAU, c = cos(angle), s = sin(angle);
  double x = artwork[5].x - artwork[0].x, y = artwork[5].y - artwork[0].y;
  int dark = GetRValue(background) < 128;
  size_t i;
  if (size < 1 || size > 512) return;
  size_t count = (size_t)size * size;
  if (size != cached_edge) {
    DWORD *larger = realloc(planes, 2 * count * sizeof(DWORD));
    if (!larger) return;
    planes = larger;
    cached_edge = size;
    cached_tone = -1;
  }
  DWORD ink = pose->tone == 1 ? 0xb52436 : pose->tone == 2 ? 0xb9580a :
              pose->tone == 3 ? 0x5a6474 : artwork[1].ink;
  if (cached_background != background || cached_tone != pose->tone) {
    mark_circle planet = artwork[1];
    planet.ink = ink;
    for (i = 0; i < count; ++i) planes[i] = base;
    draw_circle(planes, size, artwork[0], 1, 0);
    draw_circle(planes, size, planet, 1, dark);
    cached_tone = pose->tone;
    cached_background = background;
  }
  pixels = planes + count;
  memcpy(pixels, planes, count * sizeof(DWORD));
  for (i = 2; i < sizeof(artwork) / sizeof(artwork[0]); ++i) {
    mark_circle layer = artwork[i];
    if (i == 3 || i == 5 || i == 7) layer.ink = ink;
    double open = 1;
    double tx = i >= 5 ? x * c - y * s - x : 0;
    double ty = i >= 5 ? x * s + y * c - y : 0;
    layer.x += tx;
    layer.y += ty;
    if (i == 4 || i == 8) open = i == 4 ? pose->mouth : pose->companion;
    if (i == 2 || i == 3 || i == 6 || i == 7)
      open = 1 - (i < 5 ? pose->blink : pose->wink);
    if (i == 3 || i == 7) {
      double a = angle + pose->glance;
      double px = artwork[i].x - artwork[i - 1].x, py = artwork[i].y - artwork[i - 1].y;
      if (open < 0.16) continue;
      layer.x += px * cos(a) - py * sin(a) - px;
      layer.y += (px * sin(a) + py * cos(a)) * open - py;
    }
    draw_circle(pixels, size, layer, max(0, open), dark && i == 5);
  }
  ZeroMemory(&info, sizeof(info));
  info.bmiHeader.biSize = sizeof(info.bmiHeader);
  info.bmiHeader.biWidth = size;
  info.bmiHeader.biHeight = -size;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  info.bmiHeader.biCompression = BI_RGB;
  SetDIBitsToDevice(dc, 0, 0, size, size, 0, 0, 0, size, pixels, &info, DIB_RGB_COLORS);
}
