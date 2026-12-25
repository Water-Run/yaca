/*
Author: WaterRun
Date: 2026-12-25
File: clipboard.c
Description: Encode an explicit clipboard paste as a bounded in-memory PNG.
*/

#include "yaca.h"
#include <limits.h>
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

/* Signature of kernel32!GlobalSize loaded dynamically to stay within the verified NT 5 import list.
 * @param mem HGLOBAL Clipboard global memory handle.
 * @return SIZE_T result Byte size of the allocation, or zero on failure.
 */
typedef SIZE_T (WINAPI *global_size_fn)(HGLOBAL mem);

/* Convert a clipboard CF_DIB block directly into a top-down 24-bit BGR buffer without screen quantization.
 * @param mem HANDLE Clipboard global memory handle for CF_DIB.
 * @param w int* Receives the validated width on success.
 * @param h int* Receives the validated height on success.
 * @return BYTE* result Owned 24-bit row-aligned BGR pixels, or NULL on invalid or excessive input.
 * @ownership Caller frees the returned pixel copy; the clipboard handle is unlocked before returning.
 */
static BYTE *dib_pixels(HANDLE mem, int *w, int *h)
{
  global_size_fn query_size = (global_size_fn)(void *)GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "GlobalSize");
  SIZE_T bytes = query_size ? query_size(mem) : 0;
  const BYTE *raw = bytes ? (const BYTE *)GlobalLock(mem) : NULL;
  BYTE *pixels = NULL;
  if (raw && bytes >= sizeof(BITMAPINFOHEADER)) {
    const BITMAPINFOHEADER *hdr = (const BITMAPINFOHEADER *)raw;
    if (hdr->biSize >= sizeof(BITMAPINFOHEADER) && hdr->biSize <= bytes && hdr->biPlanes == 1 &&
        hdr->biWidth > 0 && hdr->biWidth <= 8192 && hdr->biHeight != 0 && hdr->biHeight != INT_MIN) {
      int width = hdr->biWidth;
      int height = hdr->biHeight < 0 ? -hdr->biHeight : hdr->biHeight;
      DWORD colors = hdr->biClrUsed;
      if (!colors && hdr->biBitCount <= 8) colors = 1u << hdr->biBitCount;
      SIZE_T masks = (hdr->biSize == sizeof(BITMAPINFOHEADER) && hdr->biCompression == BI_BITFIELDS) ? 12 : 0;
      SIZE_T offset = (SIZE_T)hdr->biSize + masks + (SIZE_T)colors * sizeof(RGBQUAD);
      int valid = height <= 8192 && width * height <= 16777216 && colors <= 65536 && offset < bytes;
      if (valid && (hdr->biCompression == BI_RGB || hdr->biCompression == BI_BITFIELDS)) {
        if (hdr->biBitCount != 1 && hdr->biBitCount != 4 && hdr->biBitCount != 8 &&
            hdr->biBitCount != 16 && hdr->biBitCount != 24 && hdr->biBitCount != 32) valid = 0;
        else {
          SIZE_T row_bytes = (((SIZE_T)width * hdr->biBitCount + 31) / 32) * 4;
          if (bytes - offset < row_bytes * (SIZE_T)height) valid = 0;
        }
      } else if (valid && hdr->biSizeImage > bytes - offset) {
        valid = 0;
      }
      if (valid) {
        BITMAPINFO target = {0};
        target.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        target.bmiHeader.biWidth = width;
        target.bmiHeader.biHeight = -height;
        target.bmiHeader.biPlanes = 1;
        target.bmiHeader.biBitCount = 24;
        target.bmiHeader.biCompression = BI_RGB;
        void *bits = NULL;
        HDC dc = CreateCompatibleDC(NULL);
        HBITMAP dib = dc ? CreateDIBSection(dc, &target, DIB_RGB_COLORS, &bits, NULL, 0) : NULL;
        if (dib && bits) {
          HGDIOBJ previous = SelectObject(dc, dib);
          int copied = StretchDIBits(dc, 0, 0, width, height, 0, 0, width, height,
                                     raw + offset, (const BITMAPINFO *)hdr, DIB_RGB_COLORS, SRCCOPY);
          if (copied > 0 && (DWORD)copied != GDI_ERROR) {
            GdiFlush();
            SIZE_T stride = (SIZE_T)((3 * width + 3) & ~3);
            pixels = (BYTE *)malloc(stride * (SIZE_T)height);
            if (pixels) {
              memcpy(pixels, bits, stride * (SIZE_T)height);
              *w = width;
              *h = height;
            }
          }
          SelectObject(dc, previous);
        }
        if (dib) DeleteObject(dib);
        if (dc) DeleteDC(dc);
      }
    }
  }
  if (raw) GlobalUnlock(mem);
  return pixels;
}

/* Copy clipboard pixels into a top-down 24-bit DIB before returning the clipboard to its owner.
 * @param window HWND Composer receiving this paste.
 * @param w int* Receives the width.
 * @param h int* Receives the height.
 * @return BYTE* result Owned scan lines or NULL for an unavailable, invalid or excessive bitmap.
 * @effect Prefers lossless CF_DIB so low-color displays do not quantize pixels, falling back to CF_BITMAP.
 * @ownership The caller frees the copy. The source bitmap is never modified or deleted.
 */
static BYTE *clipboard_pixels(HWND window, int *w, int *h)
{
  if (!OpenClipboard(window)) return NULL;
  BYTE *pixels = NULL;
  HANDLE dib = GetClipboardData(CF_DIB);
  if (dib) pixels = dib_pixels(dib, w, h);
  if (!pixels) {
    BITMAP bitmap;
    HBITMAP source = (HBITMAP)GetClipboardData(CF_BITMAP);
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
