/*
Author: WaterRun
Date: 2026-12-12
File: picture.c
Description: Decode one embedded help illustration with Windows GDI+ when available. Resources never leave memory and missing decoders do not affect the text guide.
*/

#define COBJMACROS
#include "yaca.h"
#include <objidl.h>
#include <string.h>

/* @struct imaging_options Version-one GDI+ initialization arguments.
 * @field version UINT32 API generation.
 * @field diagnostic void* Unused debug callback.
 * @field no_thread BOOL False to retain the normal GDI+ thread.
 * @field private_decoders BOOL True to limit loading to built-in decoders.
 */
typedef struct imaging_options {
  UINT32 version;
  void *diagnostic;
  BOOL no_thread, private_decoders;
} imaging_options;

/* Initialize the Windows image decoder.
 * @param token ULONG_PTR* Receives the lifetime cookie.
 * @param options const_imaging_options* Initialization arguments.
 * @param output void* Unused optional callbacks.
 * @return int result Zero on success.
 * @ownership The caller pairs a successful start with shutdown.
 */
typedef int (WINAPI *imaging_start)(ULONG_PTR *token, const imaging_options *options, void *output);

/* Release an initialized Windows image decoder.
 * @param token ULONG_PTR Cookie received during initialization.
 * @return void result No return value.
 * @effect Shuts down this decoder instance.
 */
typedef void (WINAPI *imaging_stop)(ULONG_PTR token);

/* Read a bitmap from a private stream.
 * @param input IStream* Readable PNG bytes.
 * @param image void** Receives the GDI+ bitmap.
 * @return int result Zero on success.
 * @ownership The caller disposes the returned image before releasing the stream.
 */
typedef int (WINAPI *imaging_decode)(IStream *input, void **image);

/* Materialize a GDI bitmap independent of the decoder.
 * @param image void* Decoded GDI+ bitmap.
 * @param result HBITMAP* Receives an owned GDI bitmap.
 * @param background DWORD Opaque ARGB color for transparent pixels.
 * @return int status Zero on success.
 * @ownership The receiver deletes a successful bitmap with DeleteObject.
 */
typedef int (WINAPI *imaging_bitmap)(void *image, HBITMAP *result, DWORD background);

/* Release a decoded image.
 * @param image void* GDI+ image pointer.
 * @return int result Zero on success.
 * @ownership Consumes the supplied image.
 */
typedef int (WINAPI *imaging_free)(void *image);

/* Decode a single trusted resource without registering an image control or opening a file.
 * @param id int Numeric RCDATA resource id.
 * @return HBITMAP result Independent bitmap, or NULL if the image cannot be displayed.
 * @ownership Caller deletes the bitmap. All library, image and stream resources are released here.
 */
HBITMAP yaca_picture(int id)
{
  HMODULE self = GetModuleHandleW(NULL);
  HRSRC resource = FindResourceW(self, MAKEINTRESOURCEW(id), RT_RCDATA);
  HGLOBAL data = resource ? LoadResource(self, resource) : NULL;
  DWORD length = resource ? SizeofResource(self, resource) : 0;
  const void *bytes = data ? LockResource(data) : NULL;
  WCHAR name[MAX_PATH];
  UINT n = GetSystemDirectoryW(name, MAX_PATH);
  if (!bytes || !length || length > 4000000 || !n || n > MAX_PATH - 20) return NULL;
  lstrcatW(name, L"\\gdiplus.dll");
  HMODULE library = LoadLibraryW(name);
  if (!library) return NULL;
  imaging_start start = (imaging_start)(void *)GetProcAddress(library, "GdiplusStartup");
  imaging_stop stop = (imaging_stop)(void *)GetProcAddress(library, "GdiplusShutdown");
  imaging_decode decode = (imaging_decode)(void *)GetProcAddress(library, "GdipCreateBitmapFromStream");
  imaging_bitmap bitmap = (imaging_bitmap)(void *)GetProcAddress(library, "GdipCreateHBITMAPFromBitmap");
  imaging_free dispose = (imaging_free)(void *)GetProcAddress(library, "GdipDisposeImage");
  HBITMAP result = NULL;
  ULONG_PTR token = 0;
  imaging_options options = {1, NULL, FALSE, TRUE};
  if (start && stop && decode && bitmap && dispose && !start(&token, &options, NULL)) {
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, length);
    void *copy = memory ? GlobalLock(memory) : NULL;
    if (copy) {
      memcpy(copy, bytes, length);
      GlobalUnlock(memory);
      IStream *stream = NULL;
      if (SUCCEEDED(CreateStreamOnHGlobal(memory, FALSE, &stream))) {
        void *image = NULL;
        if (!decode(stream, &image)) {
          if (bitmap(image, &result, 0xffffffff)) result = NULL;
          dispose(image);
        }
        IStream_Release(stream);
      }
    }
    if (memory) GlobalFree(memory);
    stop(token);
  }
  FreeLibrary(library);
  return result;
}

/* Scale the displayed bitmap proportionally, preserving legible native pixels when enough space is available.
 * @param dc HDC Paint target with a saved state.
 * @param bounds RECT Destination client region.
 * @param image HBITMAP Decoded screenshot.
 * @return void result No return value.
 * @effect Draws only inside the picture bounds.
 * @ownership Restores the borrowed bitmap and destroys the temporary memory DC.
 */
void yaca_paint_picture(HDC dc, RECT bounds, HBITMAP image)
{
  BITMAP info;
  if (!image || !GetObjectW(image, sizeof(info), &info) || info.bmWidth <= 0 || info.bmHeight <= 0) return;
  int w = bounds.right - bounds.left, h = bounds.bottom - bounds.top;
  int width = min(w, MulDiv(h, info.bmWidth, info.bmHeight));
  int height = MulDiv(width, info.bmHeight, info.bmWidth);
  HDC source = CreateCompatibleDC(dc);
  if (!source) return;
  HGDIOBJ previous = SelectObject(source, image);
  SetStretchBltMode(dc, HALFTONE);
  SetBrushOrgEx(dc, 0, 0, NULL);
  StretchBlt(dc, bounds.left + (w - width) / 2, bounds.top + (h - height) / 2, width, height,
             source, 0, 0, info.bmWidth, info.bmHeight, SRCCOPY);
  SelectObject(source, previous);
  DeleteDC(source);
}
