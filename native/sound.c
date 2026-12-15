/*
Author: WaterRun
Date: 2026-12-15
File: sound.c
Description: Short notification cues synthesized in memory as soft sine tones and played asynchronously through PlaySoundW, which is loaded from the system winmm.dll at run time. No audio file is embedded, and a system without audio stays silent.
*/

#include "yaca.h"
#include <math.h>

#ifndef SND_ASYNC
#define SND_ASYNC 0x0001
#endif
#ifndef SND_NODEFAULT
#define SND_NODEFAULT 0x0002
#endif
#ifndef SND_MEMORY
#define SND_MEMORY 0x0004
#endif

#define CUE_RATE 22050
#define CUE_RING 4

/* @struct cue_note One tone of a cue.
 * @field hz int Frequency in hertz, zero for an unused slot.
 * @field start int Onset in milliseconds.
 * @field length int Audible length in milliseconds.
 */
typedef struct cue_note {
  int hz, start, length;
} cue_note;

/* @struct cue_shape A named cue made of up to three tones.
 * @field name const_char* Identifier used by Lua.
 * @field notes cue_note[3] Tones in onset order.
 */
typedef struct cue_shape {
  const char *name;
  cue_note notes[3];
} cue_shape;

/* Pure intervals in a high register. Rising shapes report success, falling ones a refusal or
 * failure, repeated notes ask for attention and single short tones mark minor events. */
static const cue_shape g_cues[] = {
  {"done",              {{659, 0, 160}, {988, 95, 300}, {0, 0, 0}}},
  {"background",        {{659, 0, 120}, {988, 80, 140}, {1319, 160, 280}}},
  {"failed",            {{494, 0, 180}, {330, 130, 340}, {0, 0, 0}}},
  {"stopped",           {{440, 0, 200}, {0, 0, 0}, {0, 0, 0}}},
  {"truncated",         {{784, 0, 130}, {587, 100, 260}, {0, 0, 0}}},
  {"approval",          {{880, 0, 120}, {880, 160, 180}, {0, 0, 0}}},
  {"allowed",           {{784, 0, 80}, {1047, 60, 160}, {0, 0, 0}}},
  {"denied",            {{1047, 0, 80}, {784, 60, 180}, {0, 0, 0}}},
  {"step_failed",       {{740, 0, 90}, {523, 70, 200}, {0, 0, 0}}},
  {"sent",              {{1319, 0, 50}, {0, 0, 0}, {0, 0, 0}}},
  {"reply",             {{1175, 0, 110}, {0, 0, 0}, {0, 0, 0}}},
  {"answer",            {{1047, 0, 220}, {0, 0, 0}, {0, 0, 0}}},
  {"compacted",         {{1568, 0, 70}, {1319, 50, 70}, {1047, 100, 200}}},
  {"update",            {{523, 0, 150}, {659, 95, 150}, {784, 190, 300}}},
  {"connection_ok",     {{784, 0, 100}, {1175, 80, 220}, {0, 0, 0}}},
  {"connection_failed", {{587, 0, 120}, {440, 100, 260}, {0, 0, 0}}},
  {"copied",            {{1568, 0, 45}, {0, 0, 0}, {0, 0, 0}}},
  {"backup",            {{523, 0, 140}, {1047, 110, 300}, {0, 0, 0}}},
  {"notice",            {{988, 0, 170}, {0, 0, 0}, {0, 0, 0}}},
  {"question",          {{784, 0, 110}, {988, 120, 220}, {0, 0, 0}}},
  {"warning",           {{659, 0, 140}, {659, 170, 140}, {494, 340, 260}}},
  {"ssh_start",         {{523, 0, 105}, {784, 82, 110}, {1047, 166, 175}}},
  {"ssh_stop",          {{1047, 0, 105}, {784, 82, 110}, {523, 166, 175}}},
  {"ssh_connect",       {{659, 0, 80}, {988, 65, 110}, {0, 0, 0}}},
  {"ssh_disconnect",    {{988, 0, 80}, {659, 65, 110}, {0, 0, 0}}},
  {"ssh_signin",        {{880, 0, 90}, {1175, 70, 90}, {1568, 140, 220}}},
  {"ssh_reject",        {{587, 0, 85}, {440, 92, 150}, {0, 0, 0}}},
  {"ssh_full",          {{698, 0, 75}, {698, 115, 75}, {698, 230, 90}}},
  {"ssh_error",         {{622, 0, 105}, {466, 118, 115}, {311, 236, 250}}},
};

/* Signature of PlaySoundW in winmm.dll.
 * @param sound LPCWSTR Sound name or, with SND_MEMORY, a complete WAVE image.
 * @param module HMODULE Resource module, unused here.
 * @param flags DWORD Playback flags.
 * @return BOOL result Nonzero when playback started.
 */
typedef BOOL (WINAPI *play_sound_fn)(LPCWSTR sound, HMODULE module, DWORD flags);

static play_sound_fn g_play;
static int g_play_tried;
static unsigned char *g_ring[CUE_RING];
static int g_ring_next;

/* Locate PlaySoundW in the system directory once, without a static import.
 * @param none Uses process-wide state.
 * @return play_sound_fn result Entry point, or NULL when the audio library is missing.
 * @effect Loads winmm.dll from the system directory on first use and keeps it loaded.
 */
static play_sound_fn sound_player(void)
{
  if (!g_play_tried) {
    WCHAR path[MAX_PATH];
    UINT n = GetSystemDirectoryW(path, MAX_PATH);
    g_play_tried = 1;
    if (n && n < MAX_PATH - 12) {
      lstrcatW(path, L"\\winmm.dll");
      HMODULE module = LoadLibraryW(path);
      if (module) g_play = (play_sound_fn)(void *)GetProcAddress(module, "PlaySoundW");
    }
  }
  return g_play;
}

/* Write a little-endian value into a WAVE header.
 * @param at unsigned_char* Destination.
 * @param value unsigned_long Value to store.
 * @param bytes int Width, two or four.
 * @return void result No return value.
 */
static void put_le(unsigned char *at, unsigned long value, int bytes)
{
  for (int i = 0; i < bytes; ++i) at[i] = (unsigned char)(value >> (8 * i));
}

/* Render one cue as a 16-bit mono WAVE image.
 * @param shape const_cue_shape* Cue to render.
 * @param volume int Loudness from 0 to 100.
 * @return unsigned_char* result Complete WAVE file in memory, or NULL on allocation failure.
 * @ownership The caller frees the buffer after playback can no longer reference it.
 */
static unsigned char *render_cue(const cue_shape *shape, int volume)
{
  int total_ms = 0;
  for (int i = 0; i < 3; ++i)
    if (shape->notes[i].hz) total_ms = max(total_ms, shape->notes[i].start + shape->notes[i].length);
  int samples = MulDiv(total_ms + 40, CUE_RATE, 1000);
  unsigned char *wave = (unsigned char *)calloc(1, 44 + (size_t)samples * 2);
  if (!wave) return NULL;
  memcpy(wave, "RIFF", 4);
  put_le(wave + 4, 36 + (unsigned long)samples * 2, 4);
  memcpy(wave + 8, "WAVEfmt ", 8);
  put_le(wave + 16, 16, 4);
  put_le(wave + 20, 1, 2);
  put_le(wave + 22, 1, 2);
  put_le(wave + 24, CUE_RATE, 4);
  put_le(wave + 28, CUE_RATE * 2, 4);
  put_le(wave + 32, 2, 2);
  put_le(wave + 34, 16, 2);
  memcpy(wave + 36, "data", 4);
  put_le(wave + 40, (unsigned long)samples * 2, 4);
  double gain = 0.32 * 32767.0 * max(0, min(100, volume)) / 100.0;
  const double tau = 6.283185307179586;
  for (int s = 0; s < samples; ++s) {
    double t = (double)s / CUE_RATE, value = 0;
    for (int i = 0; i < 3; ++i) {
      const cue_note *note = &shape->notes[i];
      double local = t - note->start / 1000.0, span = note->length / 1000.0;
      if (!note->hz || local < 0 || local > span + 0.03) continue;
      /* Six millisecond attack, then an exponential fall that is nearly silent at the end. */
      double envelope = local < 0.006 ? local / 0.006 : exp(-(local - 0.006) * 4.5 / span);
      value += envelope * (sin(tau * note->hz * local) + 0.12 * sin(2 * tau * note->hz * local));
    }
    int level = (int)(value * gain);
    put_le(wave + 44 + s * 2, (unsigned long)(unsigned short)(short)max(-32767, min(32767, level)), 2);
  }
  return wave;
}

/* Lua: ui_sound(name?, volume?) plays a named cue, or stops playback when called without a name.
 * @param L lua_State* Optional cue name and loudness from 0 to 100.
 * @return int result One boolean: true when playback started.
 * @effect Starts asynchronous playback and keeps the last few rendered buffers alive.
 * @error Rejects an unknown cue name.
 */
static int l_ui_sound(lua_State *L)
{
  play_sound_fn play = sound_player();
  if (lua_isnoneornil(L, 1)) {
    lua_pushboolean(L, play && play(NULL, NULL, 0));
    return 1;
  }
  const char *name = luaL_checkstring(L, 1);
  int volume = (int)luaL_optinteger(L, 2, 70);
  const cue_shape *shape = NULL;
  for (size_t i = 0; i < sizeof(g_cues) / sizeof(g_cues[0]); ++i)
    if (!strcmp(g_cues[i].name, name)) shape = &g_cues[i];
  luaL_argcheck(L, shape != NULL, 1, "unknown sound");
  unsigned char *wave = play && volume > 0 ? render_cue(shape, volume) : NULL;
  int started = wave && play((LPCWSTR)wave, NULL, SND_MEMORY | SND_ASYNC | SND_NODEFAULT);
  if (wave) {
    /* A newer cue stops the older one; keep a short ring so no buffer is freed while still queued. */
    free(g_ring[g_ring_next]);
    g_ring[g_ring_next] = wave;
    g_ring_next = (g_ring_next + 1) % CUE_RING;
  }
  lua_pushboolean(L, started);
  return 1;
}

static const luaL_Reg sound_functions[] = {
  {"ui_sound", l_ui_sound},
  {NULL, NULL}
};

/* Registers the notification sound function into the module table.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions in place.
 */
void yaca_open_sound(lua_State *L)
{
  luaL_setfuncs(L, sound_functions, 0);
}
