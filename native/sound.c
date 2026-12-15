/*
Author: WaterRun
Date: 2026-12-15
File: sound.c
Description: In-memory notifications via PlaySoundW and interruptible previews on a short-lived waveOut worker. Both players resolve the system winmm.dll dynamically.
*/

#include "yaca.h"
#include <math.h>
#include <mmsystem.h>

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

/* @enum cue_voice Instrument used for one family of events.
 * @field BELL Sustained task chimes with a short inharmonic strike.
 * @field BLOCK Dry wooden taps for approvals and tool actions.
 * @field DROP Soft pitch bends for conversation events.
 * @field REED Rounded, gently sustained application tones.
 * @field RADIO A two-pulse call sign and a distinct SSH outcome.
 */
typedef enum cue_voice { BELL, BLOCK, DROP, REED, RADIO } cue_voice;

/* @struct cue_note One note, optionally bending from hz to end_hz.
 * @field hz unsigned_short Initial pitch in hertz, zero in unused slots.
 * @field start unsigned_short Onset in milliseconds from the start of the cue.
 * @field length unsigned_short Duration in milliseconds including both fades.
 * @field end_hz unsigned_short Final pitch in hertz, zero holds the initial pitch.
 */
typedef struct cue_note {
  unsigned short hz, start, length, end_hz;
} cue_note;

/* @struct cue_shape One notification with up to four overlapping notes.
 * @field name const_char* Event identifier used by Lua.
 * @field voice cue_voice Shared sound of this event's family.
 * @field notes cue_note[4] Notes in onset order, padded with zeros.
 */
typedef struct cue_shape {
  const char *name;
  cue_voice voice;
  cue_note notes[4];
} cue_shape;

/* Two short data pulses identify SSH before the rising, blocked or falling response. */
#define SSH_PREFIX {1047, 0, 36, 0}, {1397, 56, 36, 0}

static const cue_shape g_cues[] = {
  {"done",              BELL,  {{523, 0, 310, 0}, {784, 123, 390, 0}}},
  {"background",        BELL,  {{523, 0, 250, 0}, {659, 93, 260, 0}, {1047, 192, 390, 0}}},
  {"failed",            BELL,  {{587, 0, 210, 0}, {440, 132, 260, 0}, {294, 270, 360, 0}}},
  {"stopped",           BELL,  {{392, 0, 320, 0}}},
  {"truncated",         BELL,  {{784, 0, 150, 0}, {784, 105, 130, 0}, {523, 245, 165, 0}}},

  {"approval",          BLOCK, {{440, 0, 106, 0}, {440, 175, 126, 0}}},
  {"allowed",           BLOCK, {{330, 0, 78, 0}, {554, 78, 110, 0}}},
  {"denied",            BLOCK, {{392, 0, 92, 0}, {262, 93, 142, 0}}},
  {"step_failed",       BLOCK, {{349, 0, 65, 0}, {349, 69, 65, 0}, {247, 161, 130, 0}}},

  {"sent",              DROP,  {{720, 0, 83, 1440}}},
  {"reply",             DROP,  {{1030, 0, 145, 570}}},
  {"answer",            DROP,  {{520, 0, 96, 890}, {750, 102, 140, 1260}}},
  {"compacted",         DROP,  {{1200, 0, 77, 890}, {900, 83, 80, 660}, {660, 170, 115, 415}}},

  {"notice",            REED,  {{698, 0, 187, 0}}},
  {"question",          REED,  {{587, 0, 110, 0}, {740, 141, 212, 0}}},
  {"warning",           REED,  {{494, 0, 118, 0}, {494, 165, 118, 0}, {370, 335, 245, 0}}},
  {"update",            REED,  {{523, 0, 146, 0}, {659, 107, 144, 0}, {784, 215, 240, 0}}},
  {"connection_ok",     REED,  {{440, 0, 127, 0}, {659, 97, 205, 0}}},
  {"connection_failed", REED,  {{440, 0, 127, 0}, {330, 142, 234, 0}}},
  {"copied",            REED,  {{1047, 0, 73, 0}}},
  {"backup",            REED,  {{392, 0, 190, 0}, {784, 160, 240, 0}}},

  {"ssh_connect",       RADIO, {SSH_PREFIX, {659, 137, 102, 1175}, {1175, 256, 65, 0}}},
  {"ssh_reject",        RADIO, {SSH_PREFIX, {392, 137, 86, 0}, {392, 267, 86, 0}}},
  {"ssh_disconnect",    RADIO, {SSH_PREFIX, {1047, 137, 218, 349}}},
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

/* Obtain a separate reference to the system audio library for each player.
 * @param none Uses the Windows system directory.
 * @return HMODULE result Loaded library, or NULL when unavailable.
 * @ownership The caller retains the module while using its function pointers.
 */
static HMODULE sound_module(void)
{
  WCHAR path[MAX_PATH];
  UINT n = GetSystemDirectoryW(path, MAX_PATH);
  if (!n || n >= MAX_PATH - 12) return NULL;
  lstrcatW(path, L"\\winmm.dll");
  return LoadLibraryW(path);
}

/* Locate PlaySoundW in the system directory once, without a static import.
 * @param none Uses process-wide state.
 * @return play_sound_fn result Entry point, or NULL when the audio library is missing.
 * @effect Loads winmm.dll from the system directory on first use and keeps it loaded.
 */
static play_sound_fn sound_player(void)
{
  if (!g_play_tried) {
    HMODULE module = sound_module();
    g_play_tried = 1;
    if (module) g_play = (play_sound_fn)(void *)GetProcAddress(module, "PlaySoundW");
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

/* Mix one decaying partial. Rotate both the oscillator and its step for a linear pitch
 * sweep, keeping trig and exponentials out of the sample loop on older processors.
 * @param dst short* First signed 16-bit sample to mix into.
 * @param count int Number of samples in this note.
 * @param attack int Samples to fade in, at least one.
 * @param first double Initial frequency in hertz.
 * @param last double Final frequency in hertz.
 * @param decay double Exponential attenuation over the full note in natural log units.
 * @param amplitude double Unattenuated peak in PCM units.
 * @return void result No return value.
 * @effect Adds to count samples, with a short release to zero at the end.
 */
static void mix_partial(short *dst, int count, int attack, double first, double last,
                        double decay, double amplitude)
{
  const double radians = 6.283185307179586 / CUE_RATE;
  double bend = (last - first) * radians / count;
  double bx = cos(bend), by = sin(bend), damping = exp(-decay / count);
  double dx = cos(first * radians) * damping, dy = sin(first * radians) * damping;
  double x = amplitude, y = 0;
  int release = max(1, count / 5);
  for (int i = 0; i < count; ++i) {
    double sample = y;
    if (i < attack) sample *= (double)i / attack;
    if (count - 1 - i < release) sample *= (double)(count - 1 - i) / release;
    int mixed = dst[i] + (int)sample;
    dst[i] = (short)max(-32767, min(32767, mixed));
    double next = x * dx - y * dy;
    y = x * dy + y * dx;
    x = next;
    if (first != last) {
      next = dx * bx - dy * by;
      dy = dx * by + dy * bx;
      dx = next;
    }
  }
}

/* Give each family its own attack, decay and overtones. Keep the fundamental
 * audible on small speakers and the upper partials below the Nyquist frequency.
 * @param dst short* PCM buffer at this note's onset.
 * @param note const_cue_note* Pitch, glide and duration.
 * @param voice cue_voice Family to synthesize.
 * @param gain double Peak level scaled by the user's volume.
 * @return void result No return value.
 * @effect Mixes the note into the allocated WAVE payload.
 */
static void mix_note(short *dst, const cue_note *note, cue_voice voice, double gain)
{
  int n = MulDiv(note->length, CUE_RATE, 1000);
  double f = note->hz, end = note->end_hz ? note->end_hz : f;
  switch (voice) {
    case BELL:
      mix_partial(dst, n, 87, f, f, 2.5, gain * .72);
      mix_partial(dst, n, 120, f + 3, f + 3, 3.8, gain * .22);
      mix_partial(dst, n, 40, f * 2.76, f * 2.76, 3.9, gain * .42);
      mix_partial(dst, n, 28, f * 5.4, f * 5.4, 6.6, gain * .14);
      break;
    case BLOCK:
      mix_partial(dst, n, 30, f, f * .92, 4.9, gain * 1.05);
      mix_partial(dst, n, 18, f * 2.68, f * 2.55, 7.5, gain * .72);
      mix_partial(dst, n, 18, f * 4.3, f * 4.1, 13.0, gain * .48);
      break;
    case DROP:
      mix_partial(dst, n, 160, f, end, 2.6, gain * .88);
      mix_partial(dst, n, 120, f * 2, end * 2, 5.0, gain * .12);
      break;
    case REED:
      mix_partial(dst, n, 260, f, f, 1.8, gain * .80);
      mix_partial(dst, n, 310, f * 3, f * 3, 2.8, gain * .17);
      break;
    case RADIO:
      mix_partial(dst, n, 58, f, end, .65, gain * .56);
      mix_partial(dst, n, 58, f * 2, end * 2, 1.2, gain * .23);
      mix_partial(dst, n, 58, f * 3, end * 3, 1.1, gain * .16);
      break;
  }
}

/* Build the same in-memory PCM for playback and the console test driver's offline checks.
 * @param name const_char* Event identifier.
 * @param volume int Percentage of nominal level, clamped to 0 through 100.
 * @param out unsigned_char** Receives the wave or NULL on failure. Pass NULL to query size only.
 * @return size_t result Complete WAVE size in bytes, zero for an unknown name.
 * @ownership The caller frees a non-NULL buffer after playback no longer references it.
 */
size_t yaca_sound_wave(const char *name, int volume, unsigned char **out)
{
  if (out) *out = NULL;
  const cue_shape *shape = NULL;
  for (size_t i = 0; i < sizeof(g_cues) / sizeof(g_cues[0]); ++i)
    if (!strcmp(g_cues[i].name, name)) { shape = &g_cues[i]; break; }
  if (!shape) return 0;
  int samples = 0;
  size_t count = 0;
  while (count < sizeof(shape->notes) / sizeof(shape->notes[0]) && shape->notes[count].hz) {
    const cue_note *note = &shape->notes[count++];
    int tail = MulDiv(note->start, CUE_RATE, 1000) + MulDiv(note->length, CUE_RATE, 1000);
    samples = max(samples, tail);
  }
  size_t bytes = 44 + (size_t)samples * 2;
  if (!out) return bytes;
  unsigned char *wave = *out = (unsigned char *)calloc(1, bytes);
  if (!wave) return bytes;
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
  double gain = .32 * 32767.0 * max(0, min(100, volume)) / 100.0;
  for (size_t i = 0; i < count; ++i) {
    const cue_note *note = &shape->notes[i];
    mix_note((short *)(wave + 44) + MulDiv(note->start, CUE_RATE, 1000), note, shape->voice, gain);
  }
  return bytes;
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
  unsigned char *wave = NULL;
  size_t bytes = yaca_sound_wave(name, volume, play && volume > 0 ? &wave : NULL);
  luaL_argcheck(L, bytes != 0, 1, "unknown sound");
  int started = wave && play((LPCWSTR)wave, NULL, SND_MEMORY | SND_ASYNC | SND_NODEFAULT);
  if (started) {
    /* A newer cue stops the older one; keep a short ring so no buffer is freed while still queued. */
    free(g_ring[g_ring_next]);
    g_ring[g_ring_next] = wave;
    g_ring_next = (g_ring_next + 1) % CUE_RING;
  } else free(wave);
  lua_pushboolean(L, started);
  return 1;
}

/* Open a wave output by its mapper or device id.
 * @param device LPHWAVEOUT Receives the device handle on success.
 * @param id UINT Requested device or WAVE_MAPPER.
 * @param format LPCWAVEFORMATEX Requested PCM format.
 * @param callback DWORD_PTR Optional notification address.
 * @param context DWORD_PTR Opaque callback data.
 * @param flags DWORD Callback mode and format flags.
 * @return MMRESULT result Zero on success or a multimedia error code.
 * @ownership Close the handle after retiring all prepared headers.
 */
typedef MMRESULT (WINAPI *wave_open_fn)(LPHWAVEOUT device, UINT id, LPCWAVEFORMATEX format,
                                        DWORD_PTR callback, DWORD_PTR context, DWORD flags);

/* Prepare, submit or unprepare a waveform buffer.
 * @param device HWAVEOUT Open output handle.
 * @param block LPWAVEHDR Header whose storage remains valid through unprepare.
 * @param size UINT Number of bytes in the header structure.
 * @return MMRESULT result Zero on success or a multimedia error code.
 * @effect The driver updates block flags and may retain the buffer while prepared.
 */
typedef MMRESULT (WINAPI *wave_block_fn)(HWAVEOUT device, LPWAVEHDR block, UINT size);

/* Reset or close a waveform output handle.
 * @param device HWAVEOUT Output device for this worker.
 * @return MMRESULT result Zero on success or a multimedia error code.
 * @effect A reset stops queued output. A successful close retires the device.
 */
typedef MMRESULT (WINAPI *wave_device_fn)(HWAVEOUT device);

/* @struct preview_device One worker-owned waveOut device and reusable, prepared PCM block.
 * @field module HMODULE System winmm.dll reference for the worker lifetime.
 * @field device HWAVEOUT Default playback endpoint.
 * @field block WAVEHDR* Header and its contiguous audio storage, valid until unprepared.
 * @field open function_pointer Opens the default PCM output.
 * @field prepare function_pointer Prepares the block at its maximum capacity.
 * @field write function_pointer Submits only the current sample bytes.
 * @field reset function_pointer Cancels the previous audition.
 * @field unprepare function_pointer Releases the driver's reference to the block.
 * @field close function_pointer Closes the worker's audio device.
 */
typedef struct preview_device {
  HMODULE module;
  HWAVEOUT device;
  WAVEHDR *block;
  wave_open_fn open;
  wave_block_fn prepare, write, unprepare;
  wave_device_fn reset, close;
} preview_device;

static CRITICAL_SECTION preview_lock;
static int preview_initialized, preview_end, preview_volume;
static HANDLE preview_event;
static const char *preview_name;
static volatile LONG preview_writes;

/* Count successful submissions for the development host, without recording event names.
 * @param none Reads the process counter.
 * @return LONG result Number of completed waveOutWrite calls since startup.
 */
LONG yaca_preview_writes(void)
{
  return InterlockedCompareExchange(&preview_writes, 0, 0);
}

/* Open one shared-mode PCM device off the window thread.
 * @param audio preview_device* Empty worker state.
 * @return int result Nonzero once the output and its buffer are ready.
 * @ownership The worker retires even partially opened resources through preview_close.
 */
static int preview_open(preview_device *audio)
{
  audio->module = sound_module();
  if (!audio->module) return 0;
  HMODULE m = audio->module;
  audio->open = (wave_open_fn)(void *)GetProcAddress(m, "waveOutOpen");
  audio->prepare = (wave_block_fn)(void *)GetProcAddress(m, "waveOutPrepareHeader");
  audio->write = (wave_block_fn)(void *)GetProcAddress(m, "waveOutWrite");
  audio->reset = (wave_device_fn)(void *)GetProcAddress(m, "waveOutReset");
  audio->unprepare = (wave_block_fn)(void *)GetProcAddress(m, "waveOutUnprepareHeader");
  audio->close = (wave_device_fn)(void *)GetProcAddress(m, "waveOutClose");
  if (!audio->open || !audio->prepare || !audio->write || !audio->reset ||
      !audio->unprepare || !audio->close) return 0;
  WAVEFORMATEX format = {WAVE_FORMAT_PCM, 1, CUE_RATE, CUE_RATE * 2, 2, 16, 0};
  if (audio->open(&audio->device, WAVE_MAPPER, &format, 0, 0, CALLBACK_NULL)) return 0;
  audio->block = calloc(1, sizeof(WAVEHDR) + CUE_RATE * 2);
  if (!audio->block) return 0;
  audio->block->lpData = (LPSTR)(audio->block + 1);
  audio->block->dwBufferLength = CUE_RATE * 2;
  return !audio->prepare(audio->device, audio->block, sizeof(WAVEHDR));
}

/* Retire the preview without releasing memory still owned by a failing driver.
 * @param audio preview_device* Worker state from a complete or partial open.
 * @return void result No return value.
 * @effect Stops this preview only. Ordinary application notifications have their own player.
 */
static void preview_close(preview_device *audio)
{
  if (audio->device) {
    if (audio->block && (audio->block->dwFlags & WHDR_PREPARED)) {
      if (audio->block->dwFlags & WHDR_INQUEUE) audio->reset(audio->device);
      if (audio->unprepare(audio->device, audio->block, sizeof(WAVEHDR))) return;
    }
    audio->close(audio->device);
  }
  free(audio->block);
  if (audio->module) FreeLibrary(audio->module);
}

/* Keep device setup, rendering and interruption off the UI thread. A single slot
 * coalesces new presses during open/reset. No Lua pointers cross the thread boundary.
 * @param context void* Manual-reset event owned by this worker.
 * @return DWORD result Zero after a close request, open failure or idle timeout.
 * @effect May open an output device and play the latest requested cue.
 * @ownership Closes the event and the preview device on exit.
 */
static DWORD WINAPI preview_worker(void *context)
{
  HANDLE wake = (HANDLE)context;
  preview_device audio = {0};
  int opened = preview_open(&audio);
  for (;;) {
    DWORD wait = opened ? WaitForSingleObject(wake, 12000) : WAIT_FAILED;
    EnterCriticalSection(&preview_lock);
    if (preview_end || wait == WAIT_FAILED || (wait == WAIT_TIMEOUT && !preview_name)) {
      preview_event = NULL;
      preview_name = NULL;
      LeaveCriticalSection(&preview_lock);
      break;
    }
    const char *name = preview_name;
    int volume = preview_volume;
    preview_name = NULL;
    ResetEvent(wake);
    LeaveCriticalSection(&preview_lock);
    if (!name) continue;
    unsigned char *wave = NULL;
    size_t bytes = yaca_sound_wave(name, volume, &wave);
    WAVEHDR *block = audio.block;
    if (wave && bytes > 44 && bytes - 44 <= CUE_RATE * 2 &&
        (!(block->dwFlags & WHDR_INQUEUE) || !audio.reset(audio.device)) &&
        WaitForSingleObject(wake, 0) == WAIT_TIMEOUT) {
      block->dwBufferLength = (DWORD)(bytes - 44);
      memcpy(block->lpData, wave + 44, bytes - 44);
      if (!audio.write(audio.device, block, sizeof(WAVEHDR))) InterlockedIncrement(&preview_writes);
    }
    free(wave);
  }
  preview_close(&audio);
  CloseHandle(wake);
  return 0;
}

/* Accept a preview, warm the device, or cancel the page's last outstanding request.
 * @param L lua_State* A boolean for page visibility or a cue name and volume.
 * @return int result One boolean indicating acceptance, not physical speaker output.
 * @effect Starts at most one accepting worker, signalled without waiting on audio calls.
 * @error Raises for a name outside the fixed cue catalogue.
 */
static int l_ui_sound_preview(lua_State *L)
{
  const char *name = NULL;
  int end = lua_isboolean(L, 1) && !lua_toboolean(L, 1);
  int volume = (int)luaL_optinteger(L, 2, 70);
  if (!lua_isboolean(L, 1)) {
    const char *requested = luaL_checkstring(L, 1);
    for (size_t i = 0; i < sizeof(g_cues) / sizeof(g_cues[0]); ++i)
      if (!strcmp(g_cues[i].name, requested)) { name = g_cues[i].name; break; }
    luaL_argcheck(L, name, 1, "unknown sound");
  }
  if (!preview_initialized) {
    InitializeCriticalSection(&preview_lock);
    preview_initialized = 1;
  }
  EnterCriticalSection(&preview_lock);
  if (!preview_event && !end) {
    preview_event = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (preview_event) {
      HANDLE thread = CreateThread(NULL, 0, preview_worker, preview_event, 0, NULL);
      if (thread) CloseHandle(thread);
      else { CloseHandle(preview_event); preview_event = NULL; }
    }
  }
  if (preview_event && (name || end || preview_end)) {
    preview_name = name;
    preview_volume = volume;
    SetEvent(preview_event);
  }
  preview_end = end;
  int accepted = end || preview_event != NULL;
  LeaveCriticalSection(&preview_lock);
  lua_pushboolean(L, accepted);
  return 1;
}

static const luaL_Reg sound_functions[] = {
  {"ui_sound_preview", l_ui_sound_preview},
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
