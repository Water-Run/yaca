/*
Author: WaterRun
Date: 2026-12-13
File: picture.c
Description: Decode embedded illustrations and bounded local attachments through optional Windows GDI+. Images never require a temporary file.
*/

#define COBJMACROS
#include "yaca.h"
#include <objidl.h>
#include <richedit.h>
#include <richole.h>
#include <cguid.h>
#include <stdlib.h>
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
  return yaca_picture_data(bytes, length);
}

/* Decode an in-memory PNG or JPEG using the system copy of GDI+ without external codecs.
 * @param bytes const_void* Embedded resource or a dimension-checked attachment.
 * @param length DWORD Size of the supplied buffer.
 * @return HBITMAP result Independent bitmap or NULL when decoding is unavailable.
 * @ownership The caller deletes the bitmap. The stream and library are released before returning.
 */
HBITMAP yaca_picture_data(const void *bytes, DWORD length)
{
  WCHAR name[MAX_PATH];
  UINT n = GetSystemDirectoryW(name, MAX_PATH);
  if (!bytes || !length || length > 4194304 || !n || n > MAX_PATH - 20) return NULL;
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

/* Supply private DIB data to the native static OLE handler. RichEdit owns the inserted layout.
 * @param window HWND Read-only document.
 * @param dib HGLOBAL Borrowed CF_DIB memory containing no external object or stream.
 * @param w int Target width in pixels.
 * @param h int Target height in pixels.
 * @param dpi int Effective pixels per inch.
 * @return int result True if the image became a document character.
 * @effect Inserts one noninteractive image at the current selection.
 * @ownership Releases all temporary COM references. The native cache copies the DIB on success.
 */
static int insert_dib(HWND window, HGLOBAL dib, int w, int h, int dpi)
{
  IRichEditOle *edit = NULL;
  ILockBytes *bytes = NULL;
  IStorage *storage = NULL;
  IOleObject *object = NULL;
  IOleClientSite *site = NULL;
  IPersistStorage *persist = NULL;
  IOleCache *cache = NULL;
  FORMATETC format = {CF_DIB, NULL, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  STGMEDIUM medium = {0};
  medium.tymed = TYMED_HGLOBAL;
  medium.hGlobal = dib;
  DWORD cookie;
  int ok = 0;
  if (!SendMessageW(window, EM_GETOLEINTERFACE, 0, (LPARAM)&edit) || !edit) return 0;
  if (SUCCEEDED(edit->lpVtbl->GetClientSite(edit, &site)) &&
      SUCCEEDED(CreateILockBytesOnHGlobal(NULL, TRUE, &bytes)) &&
      SUCCEEDED(StgCreateDocfileOnILockBytes(bytes, STGM_CREATE | STGM_READWRITE | STGM_SHARE_EXCLUSIVE, 0, &storage)) &&
      SUCCEEDED(OleCreateDefaultHandler(&CLSID_StaticDib, NULL, &IID_IOleObject, (void **)&object)) &&
      SUCCEEDED(IOleObject_QueryInterface(object, &IID_IPersistStorage, (void **)&persist)) &&
      SUCCEEDED(IPersistStorage_InitNew(persist, storage)) &&
      SUCCEEDED(IOleObject_QueryInterface(object, &IID_IOleCache, (void **)&cache)) &&
      SUCCEEDED(IOleCache_Cache(cache, &format, ADVF_NODATA, &cookie)) &&
      SUCCEEDED(IOleCache_SetData(cache, &format, &medium, FALSE))) {
    REOBJECT entry = {0};
    entry.cbStruct = sizeof(entry);
    entry.cp = REO_CP_SELECTION;
    entry.clsid = CLSID_StaticDib;
    entry.poleobj = object;
    entry.pstg = storage;
    entry.polesite = site;
    entry.sizel.cx = MulDiv(w, 2540, dpi);
    entry.sizel.cy = MulDiv(h, 2540, dpi);
    entry.dvaspect = DVASPECT_CONTENT;
    entry.dwFlags = REO_STATIC | REO_BELOWBASELINE;
    OleSetContainedObject((IUnknown *)object, TRUE);
    ok = SUCCEEDED(edit->lpVtbl->InsertObject(edit, &entry));
  }
  if (cache) IOleCache_Release(cache);
  if (persist) IPersistStorage_Release(persist);
  if (object) IOleObject_Release(object);
  if (storage) IStorage_Release(storage);
  if (bytes) ILockBytes_Release(bytes);
  if (site) IOleClientSite_Release(site);
  edit->lpVtbl->Release(edit);
  return ok;
}

/* Insert a static, device-independent illustration at the selected position.
 * @param window HWND Read-only RichEdit owned by this document.
 * @param image HBITMAP Decoded guide picture or bounded user attachment consumed by this call.
 * @param width int Available pixels excluding editor margins.
 * @param dpi int Pixels per inch used to convert to twips.
 * @return int result True if the native document accepted the bitmap.
 * @effect Supplies only DIB data and dimensions, never external paths or executable objects.
 * @ownership All temporary buffers, DCs and bitmaps are released before returning.
 */
int yaca_inline_picture(HWND window, HBITMAP image, int width, int dpi)
{
  BITMAP source;
  if (!image) return 0;
  if (!GetObjectW(image, sizeof(source), &source) || source.bmWidth <= 0 || source.bmHeight <= 0) {
    DeleteObject(image);
    return 0;
  }
  int w = max(1, min(width, source.bmWidth));
  int h = max(1, MulDiv(w, source.bmHeight, source.bmWidth));
  RECT bounds = {0, 0, w, h};
  BITMAPINFO info = {0};
  BITMAPINFOHEADER *header = &info.bmiHeader;
  header->biSize = sizeof(*header);
  header->biWidth = w;
  header->biHeight = h;
  header->biPlanes = 1;
  header->biBitCount = 24;
  header->biSizeImage = ((w * 3 + 3) & ~3) * h;
  HDC dc = CreateCompatibleDC(NULL);
  void *bits = NULL;
  HBITMAP dib = dc ? CreateDIBSection(dc, &info, DIB_RGB_COLORS, &bits, NULL, 0) : NULL;
  int ok = 0;
  if (dib && bits) {
    HGDIOBJ old = SelectObject(dc, dib);
    FillRect(dc, &bounds, (HBRUSH)GetStockObject(WHITE_BRUSH));
    yaca_paint_picture(dc, bounds, image);
    GdiFlush();
    SelectObject(dc, old);
    HGLOBAL block = GlobalAlloc(GMEM_MOVEABLE, sizeof(*header) + header->biSizeImage);
    BYTE *data = block ? GlobalLock(block) : NULL;
    if (data) {
      memcpy(data, header, sizeof(*header));
      memcpy(data + sizeof(*header), bits, header->biSizeImage);
      GlobalUnlock(block);
      ok = insert_dib(window, block, w, h, dpi);
    }
    if (block) GlobalFree(block);
  }
  if (dib) DeleteObject(dib);
  if (dc) DeleteDC(dc);
  DeleteObject(image);
  return ok;
}
