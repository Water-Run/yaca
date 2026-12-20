/*
Author: WaterRun
Date: 2026-12-21
File: clipboard.c
Description: Encode an explicit clipboard paste as a bounded in-memory PNG.
*/

#include "yaca.h"
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

#define IMAGE_LIMIT (4 * 1024 * 1024)

/* Write one big-endian integer in a PNG header.
 * @param target BYTE* Four writable bytes.
 * @param value DWORD Unsigned length, dimension or checksum.
 * @return void result No return value.
 * @effect Replaces exactly four bytes.
 */
static void png_integer(BYTE *target, DWORD value)
{
  for (int i = 3; i >= 0; --i) { target[i] = (BYTE)value; value >>= 8; }
}

/* Seal a chunk whose contents have already been placed after its eight byte header.
 * @param dest BYTE* Storage for header, payload and trailing CRC.
 * @param type const_char* Four ASCII type bytes.
 * @param length DWORD Payload byte count.
 * @return void result No return value.
 * @effect Writes the header and the checksum over type and payload.
 */
static void png_chunk(BYTE *dest, const char *type, DWORD length)
{
  png_integer(dest, length);
  memcpy(dest + 4, type, 4);
  png_integer(dest + 8 + length, crc32(0, dest + 4, 4 + length));
}

/* Copy clipboard pixels into a top-down 24-bit DIB before returning the clipboard to its owner.
 * @param window HWND Composer receiving this paste.
 * @param w int* Receives the width.
 * @param h int* Receives the height.
 * @return BYTE* result Owned scan lines or NULL for an unavailable, invalid or excessive bitmap.
 * @effect Reads CF_BITMAP, including the Windows conversion from CF_DIB.
 * @ownership The caller frees the copy. The source bitmap is never modified or deleted.
 */
static BYTE *clipboard_pixels(HWND window, int *w, int *h)
{
  if (!OpenClipboard(window)) return NULL;
  BITMAP bitmap;
  HBITMAP source = (HBITMAP)GetClipboardData(CF_BITMAP);
  BYTE *pixels = NULL;
  if (source && GetObjectW(source, sizeof(bitmap), &bitmap) &&
      bitmap.bmWidth > 0 && bitmap.bmWidth <= 8192 && bitmap.bmHeight > 0 &&
      bitmap.bmHeight <= 8192 && bitmap.bmWidth * bitmap.bmHeight <= 16777216) {
    *w = bitmap.bmWidth;
    *h = bitmap.bmHeight;
    BITMAPINFO info = {0};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = *w;
    info.bmiHeader.biHeight = -*h;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 24;
    HDC dc = GetDC(window);
    if (dc) {
      pixels = malloc(((3 * *w + 3) & ~3) * *h);
      if (pixels && GetDIBits(dc, source, 0, *h, pixels, &info, DIB_RGB_COLORS) != *h) {
        free(pixels);
        pixels = NULL;
      }
      ReleaseDC(window, dc);
    }
  }
  CloseClipboard();
  return pixels;
}

/* Encode a top-down DIB with the PNG Sub filter, limiting both memory and message size.
 * @param L lua_State* Receives the encoded picture or nil.
 * @param pixels BYTE* Owned row-aligned BGR buffer, or NULL on capture failure.
 * @param w int Width of the bounded frame.
 * @param h int Height of the bounded frame.
 * @param png BYTE* Four MiB scratch buffer allocated by Lua before capturing the frame.
 * @return int result One Lua string or nil when conversion failed or exceeded four MiB.
 * @ownership Releases the pixel copy and uses Lua storage for the encoded output.
 * @error May raise if Lua storage cannot be allocated.
 */
static int encode_png(lua_State *L, BYTE *pixels, int w, int h, BYTE *png)
{
  if (!pixels) { lua_pushnil(L); return 1; }
  BYTE row[8192 * 3 + 1];
  row[0] = 1;
  z_stream stream = {0};
  stream.next_out = png + 41;
  stream.avail_out = IMAGE_LIMIT - 57;
  if (deflateInit(&stream, Z_BEST_SPEED) != Z_OK) {
    free(pixels);
    lua_pushnil(L);
    return 1;
  }
  int status = Z_OK;
  for (int y = 0; y < h && status == Z_OK && stream.avail_out; ++y) {
    const BYTE *line = pixels + y * ((w * 3 + 3) & ~3);
    for (int x = 0; x < w * 3; x += 3) {
      for (int c = 0; c < 3; ++c) {
        int index = x + 2 - c;
        row[x + c + 1] = (BYTE)(line[index] - (x ? line[index - 3] : 0));
      }
    }
    stream.next_in = row;
    stream.avail_in = w * 3 + 1;
    status = deflate(&stream, y + 1 == h ? Z_FINISH : Z_NO_FLUSH);
  }
  DWORD size = stream.total_out;
  deflateEnd(&stream);
  free(pixels);
  if (status != Z_STREAM_END) { lua_pushnil(L); return 1; }
  memcpy(png, "\211PNG\r\n\032\n", 8);
  png_integer(png + 16, w);
  png_integer(png + 20, h);
  memcpy(png + 24, "\010\002\000\000\000", 5);
  png_chunk(png + 8, "IHDR", 13);
  png_chunk(png + 33, "IDAT", size);
  png_chunk(png + 45 + size, "IEND", 0);
  lua_pushlstring(L, (const char *)png, size + 57);
  return 1;
}

/* Encode a paste without exposing the clipboard to any other part of the application.
 * @param L lua_State* Receives the PNG bytes or nil.
 * @param window HWND Composer receiving the explicit paste.
 * @return int result One Lua string or nil on failure.
 * @effect Opens the clipboard only to read the pasted bitmap.
 * @ownership Transfers the bounded pixel copy to the encoder.
 * @error Raises on a Lua allocation failure.
 */
int yaca_clipboard_png(lua_State *L, HWND window)
{
  int w = 0, h = 0;
  BYTE *png = lua_newuserdatauv(L, IMAGE_LIMIT, 0);
  BYTE *pixels = clipboard_pixels(window, &w, &h);
  return encode_png(L, pixels, w, h, png);
}
