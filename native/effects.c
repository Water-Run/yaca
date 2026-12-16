/*
Author: WaterRun
Date: 2026-12-16
File: effects.c
Description: Bounded per-window transitions driven by one demand-only Win32 clock. Timelines are sampled by elapsed time and may be stopped, reversed or completed without blocking input.
*/

#include "yaca.h"
#include <richedit.h>

#define TRACK_LIMIT 64

/* @struct motion_track One transient visual change. Owned only by the UI thread.
 * @field window HWND Control being updated.
 * @field effect int Visual channel or specialized scroll or fold action.
 * @field from int Starting intensity or scroll offset.
 * @field to int Final intensity or scroll offset.
 * @field value int Last sampled value.
 * @field began DWORD Start tick, interpreted modulo 32 bits.
 * @field duration DWORD Requested time span in milliseconds.
 * @field sink int Lua handle receiving progress for a folding navigation panel.
 * @field paint HWND Window to invalidate, possibly the control's parent.
 * @field area RECT Optional subrectangle in the paint target.
 */
typedef struct motion_track {
  HWND window;
  int effect, from, to, value;
  DWORD began, duration;
  int sink;
  HWND paint;
  RECT area;
} motion_track;

static motion_track tracks[TRACK_LIMIT];
static HWND clock_window;
static int active, enabled, armed;

/* Find an active channel, with no allocations on the paint path.
 * @param window HWND Control identity.
 * @param effect int Channel id.
 * @return int result Zero-based index or -1.
 */
static int find_track(HWND window, int effect)
{
  for (int i = 0; i < active; ++i)
    if (tracks[i].window == window && tracks[i].effect == effect) return i;
  return -1;
}

/* Stop the only native timer as soon as the last transition has finished.
 * @param none Uses the current UI-thread clock.
 * @return void result No return value.
 * @effect Disarms WM_TIMER without disturbing application or model timers.
 */
static void stop_idle(void)
{
  if (armed && !active) {
    KillTimer(clock_window, YACA_TIMER_EFFECTS);
    armed = 0;
  }
}

/* Present a snapshot, with no direct re-entry into Lua.
 * @param track const_motion_track* Local snapshot safe across synchronous window messages.
 * @param last int True when reaching the exact target or disabling effects.
 * @return void result No return value.
 * @effect Updates a scroll offset, enqueues one fold frame or invalidates only the changed area.
 */
static void present(const motion_track *track, int last)
{
  if (track->effect == YACA_FOLD || track->effect == YACA_MODE) {
    yaca_event_push("ui", track->sink, track->effect == YACA_MODE ? "mode_frame" : "fold", track->value, NULL, 0);
  } else if (track->effect == YACA_SCROLL) {
    if (last) SendMessageW(track->window, WM_VSCROLL, SB_BOTTOM, 0);
    else {
      POINT pt = {0, track->value};
      SendMessageW(track->window, EM_SETSCROLLPOS, 0, (LPARAM)&pt);
    }
  } else {
    int partial = !IsRectEmpty(&track->area);
    if ((track->effect == YACA_HOVER || track->effect == YACA_SELECT) && track->paint != track->window)
      InvalidateRect(track->window, NULL, FALSE);
    InvalidateRect(track->paint, partial ? &track->area : NULL, partial);
  }
}

/* Sample active animations from the actual clock. Missed ticks do not queue extra frames.
 * @param window HWND Sole owner of this timer.
 * @param message UINT WM_TIMER.
 * @param timer UINT_PTR Timer identity.
 * @param stamp DWORD Event creation time, unused because delivery can lag.
 * @return void result No return value.
 * @effect Finishes hidden transitions immediately, using a cubic ease-out for visible ones.
 */
static void CALLBACK advance(HWND window, UINT message, UINT_PTR timer, DWORD stamp)
{
  if (!armed || window != clock_window || timer != YACA_TIMER_EFFECTS) return;
  DWORD now = GetTickCount();
  int hidden = IsIconic(window) || !IsWindowVisible(window);
  for (int i = active - 1; i >= 0; --i) {
    if (i >= active) continue;
    motion_track next = tracks[i];
    DWORD age = now - next.began;
    int last = hidden || age >= next.duration || !IsWindowVisible(next.window);
    int previous = next.value;
    if (last) {
      next.value = next.to;
      tracks[i] = tracks[--active];
    } else {
      double remaining = 1.0 - (double)age / next.duration;
      if (next.effect == YACA_MODE) {
        double t = 1.0 - remaining;
        remaining = 1.0 - t * t * (3.0 - 2.0 * t);
      }
      next.value = next.to + (int)((next.from - (double)next.to) * remaining * remaining * remaining);
      tracks[i].value = next.value;
    }
    if (last || next.value != previous) present(&next, last);
  }
  stop_idle();
}

/* Attach the application clock or detach it when the top-level window is being destroyed.
 * @param window HWND Frame window or NULL at shutdown.
 * @return void result No return value.
 * @effect Retires the old timer and invalidates old channel identities.
 */
void yaca_fx_owner(HWND window)
{
  if (window == clock_window) return;
  active = 0;
  stop_idle();
  clock_window = window;
}

/* Apply the effective preference and finish all active transitions immediately when disabled.
 * @param value int True only when system, accessibility and user settings permit animation.
 * @return void result No return value.
 * @effect Finishes deferred layout and scroll work, then stops the timer.
 */
void yaca_fx_enable(int value)
{
  enabled = value;
  if (value) return;
  while (active > 0) {
    motion_track next = tracks[--active];
    next.value = next.to;
    present(&next, 1);
  }
  stop_idle();
}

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
int yaca_fx_start(HWND window, int effect, int from, int to, DWORD duration, int sink, HWND paint, const RECT *area)
{
  int i = find_track(window, effect);
  if (i >= 0) {
    if (effect != YACA_FOLD && effect != YACA_MODE && effect != YACA_SCROLL) from = tracks[i].value;
    tracks[i] = tracks[--active];
  }
  if (!enabled || !clock_window || !duration || from == to || active >= TRACK_LIMIT ||
      !IsWindowVisible(window) || IsIconic(clock_window)) {
    stop_idle();
    return 0;
  }
  if (!armed) {
    UINT interval = GetSystemMetrics(SM_REMOTESESSION) ? 42 : 16;
    if (!SetTimer(clock_window, YACA_TIMER_EFFECTS, interval, advance)) return 0;
    armed = 1;
  }
  motion_track *slot = &tracks[active++];
  *slot = (motion_track){ window, effect, from, to, from, GetTickCount(), duration, sink,
                          paint ? paint : window, {0, 0, 0, 0} };
  if (area) slot->area = *area;
  return 1;
}

/* Obtain a state for painting without querying the timer or allocating a new track.
 * @param window HWND Control being painted.
 * @param effect int Motion channel.
 * @param fallback int Resting value for the logical state if idle.
 * @return int result Last sampled value, or fallback.
 */
int yaca_fx_value(HWND window, int effect, int fallback)
{
  int i = find_track(window, effect);
  return i < 0 ? fallback : tracks[i].value;
}

/* Drop a control's pending frames before destruction or a user's new input.
 * @param window HWND Control being retired.
 * @param effect int Specific channel, or zero for every channel.
 * @return void result No return value.
 * @effect Cancels without applying stale scroll or layout work.
 */
void yaca_fx_cancel(HWND window, int effect)
{
  for (int i = active - 1; i >= 0; --i)
    if (tracks[i].window == window && (!effect || tracks[i].effect == effect))
      tracks[i] = tracks[--active];
  stop_idle();
}

/* Interpolate the three GDI channels without allocating brushes.
 * @param start COLORREF Initial color.
 * @param end COLORREF Destination color.
 * @param weight int Position on a 0 to 256 scale.
 * @return COLORREF result Exact endpoints or a blended color.
 */
COLORREF yaca_fx_color(COLORREF start, COLORREF end, int weight)
{
  if (weight <= 0) return start;
  if (weight >= 256) return end;
  int back = 256 - weight;
  return RGB((GetRValue(start) * back + GetRValue(end) * weight) / 256,
             (GetGValue(start) * back + GetGValue(end) * weight) / 256,
             (GetBValue(start) * back + GetBValue(end) * weight) / 256);
}
