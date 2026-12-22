/*
Author: WaterRun
Date: 2026-12-22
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

/* @struct mark_slot One cached static layer: background, orbit and planet for a size, theme and mood.
 * @field base DWORD* Pixels of the static layer, or NULL for a free slot.
 * @field edge int Edge length in pixels.
 * @field tone int Mood the planet color belongs to.
 * @field side int Side-question geometry uses a smaller planet and a closer orbit.
 * @field background COLORREF Control background the layer was filled with.
 * @field used unsigned Use counter for replacing the least recently used slot.
 */
typedef struct mark_slot {
  DWORD *base;
  int edge, tone, side;
  COLORREF background;
  unsigned used;
} mark_slot;

/* The welcome page, About and the appearance preview show the mark at different sizes. Three slots keep
   each one's static layer, so switching pages never redraws them; the moving parts are drawn on a single
   shared frame plane. Memory stays bounded at three layers plus one frame. */
static mark_slot slots[3];
static DWORD *frame;
static size_t frame_count;
static unsigned uses;

/* Retire the artwork cache on control destruction.
 * @param none No arguments.
 * @return void result No return value.
 * @ownership Releases every cached layer and the frame plane. Other logo controls rebuild them on their next paint.
 */
void yaca_release_mark(void)
{
  for (int i = 0; i < 3; ++i) {
    free(slots[i].base);
    ZeroMemory(&slots[i], sizeof(slots[i]));
  }
  free(frame);
  frame = NULL;
  frame_count = 0;
}

/* Draw one frame from the same circles used to create the static icon.
 * @param dc HDC Owner-draw destination.
 * @param bounds RECT Full control rectangle in destination pixels.
 * @param pose const_yaca_pose* Orbital position and expression.
 * @param background COLORREF Control background.
 * @param pointer const_POINT* Mouse position in control pixels, or NULL to follow the other face.
 * @return void result No return value. Empty rectangles and allocation failures leave the previous frame untouched.
 * @effect Publishes background and artwork together, clipping a rounding pixel or scaling oversized frames.
 * @ownership Reuses the cached layers and the frame plane until the mark is destroyed.
 */
void yaca_draw_mark(HDC dc, RECT bounds, const yaca_pose *pose, COLORREF background, const POINT *pointer)
{
  int width = bounds.right - bounds.left, height = bounds.bottom - bounds.top;
  if (width <= 0 || height <= 0) return;
  /* Scaling the two edges of a logical square can leave its physical sides one pixel apart. */
  int edge = max(width, height), size = min(edge, 512);
  BITMAPINFO info;
  DWORD *pixels;
  DWORD base = RGB(GetBValue(background), GetGValue(background), GetRValue(background));
  double angle = pose->phase * TAU, c = cos(angle), s = sin(angle);
  double x = artwork[5].x - artwork[0].x, y = artwork[5].y - artwork[0].y;
  int dark = GetRValue(background) < 128;
  size_t i;
  size_t count = (size_t)size * size;
  if (frame_count < count) {
    DWORD *larger = realloc(frame, count * sizeof(DWORD));
    if (!larger) return;
    frame = larger;
    frame_count = count;
  }
  DWORD ink = pose->tone == 1 ? 0xb52436 : pose->tone == 2 ? 0xb9580a :
              pose->tone == 3 ? 0x5a6474 : artwork[1].ink;
  /* In the 46-pixel companion control the moon has the speaking role. Keep both disks separate
     and inside the 152-unit half-canvas even at the four extreme points of the orbit. */
  double planet_scale = pose->side ? 0.83 : 1.0;
  double moon_scale = pose->side ? 1.35 : 1.0;
  double orbit_scale = pose->side ? 0.935 : 1.0;
  /* Prefer an exact layer, then a slot of the same geometry, then the least recently used one. */
  mark_slot *slot = NULL;
  for (int k = 0; k < 3 && !slot; ++k)
    if (slots[k].base && slots[k].edge == size && slots[k].side == pose->side &&
        slots[k].tone == pose->tone && slots[k].background == background)
      slot = &slots[k];
  int fresh = slot == NULL;
  for (int k = 0; k < 3 && !slot; ++k)
    if (slots[k].base && slots[k].edge == size && slots[k].side == pose->side) slot = &slots[k];
  for (int k = 0; k < 3 && !slot; ++k) if (!slots[k].base) slot = &slots[k];
  if (!slot) {
    slot = &slots[0];
    for (int k = 1; k < 3; ++k) if (slots[k].used < slot->used) slot = &slots[k];
  }
  if (slot->edge != size || !slot->base) {
    DWORD *layer = realloc(slot->base, count * sizeof(DWORD));
    if (!layer) return;
    slot->base = layer;
    slot->edge = size;
    fresh = 1;
  }
  if (fresh) {
    mark_circle orbit = artwork[0], planet = artwork[1];
    orbit.radius *= orbit_scale;
    orbit.on *= orbit_scale;
    orbit.off *= orbit_scale;
    planet.radius *= planet_scale;
    planet.ink = ink;
    for (i = 0; i < count; ++i) slot->base[i] = base;
    draw_circle(slot->base, size, orbit, 1, 0);
    draw_circle(slot->base, size, planet, 1, dark);
    slot->tone = pose->tone;
    slot->side = pose->side;
    slot->background = background;
  }
  slot->used = ++uses;
  pixels = frame;
  memcpy(pixels, slot->base, count * sizeof(DWORD));
  for (i = 2; i < sizeof(artwork) / sizeof(artwork[0]); ++i) {
    mark_circle layer = artwork[i];
    if (i == 3 || i == 5 || i == 7) layer.ink = ink;
    double open = 1;
    double factor = i >= 5 ? moon_scale : planet_scale;
    const mark_circle *center = &artwork[i >= 5 ? 5 : 1];
    layer.x = artwork[1].x + (layer.x - center->x) * factor;
    layer.y = artwork[1].y + (layer.y - center->y) * factor;
    layer.radius *= factor;
    if (i >= 5) {
      layer.x += (x * c - y * s) * orbit_scale;
      layer.y += (x * s + y * c) * orbit_scale;
    }
    if (i == 4 || i == 8) open = i == 4 ? pose->mouth : pose->companion;
    if (i == 2 || i == 3 || i == 6 || i == 7)
      open = 1 - (i < 5 ? pose->blink : pose->wink);
    if (i == 3 || i == 7) {
      double a = angle + pose->glance;
      double px = (artwork[i].x - artwork[i - 1].x) * factor;
      double py = (artwork[i].y - artwork[i - 1].y) * factor;
      if (open < 0.16) continue;
      double dx = px * cos(a) - py * sin(a), dy = px * sin(a) + py * cos(a);
      if (pointer) {
        /* Aim each pupil from its own moving eye. Approach the middle continuously
           when the pointer passes through the eye, and never cross the iris. */
        double x_to = pointer->x * 304.0 / (edge == size ? size : width) - 24 - (layer.x - px);
        double y_to = pointer->y * 304.0 / (edge == size ? size : height) - 24 - (layer.y - py);
        double distance = sqrt(x_to * x_to + y_to * y_to);
        double radius = sqrt(px * px + py * py);
        double weight = radius / max(distance, radius * 1.3);
        dx = x_to * weight;
        dy = y_to * weight;
      }
      layer.x += dx - px;
      layer.y += dy * open - py;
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
  if (edge == size)
    SetDIBitsToDevice(dc, bounds.left, bounds.top, width, height, 0, 0, 0, size, pixels, &info, DIB_RGB_COLORS);
  else
    StretchDIBits(dc, bounds.left, bounds.top, width, height, 0, 0, size, size, pixels, &info, DIB_RGB_COLORS, SRCCOPY);
}
