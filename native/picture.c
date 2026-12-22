/*
Author: WaterRun
Date: 2026-12-22
File: picture.c
Description: Decode embedded illustrations and bounded local attachments with the static PNG and JPEG decoders. Images never require a temporary file.
*/

#define COBJMACROS
#include "yaca.h"
#include <objidl.h>
#include <richedit.h>
#include <richole.h>
#include <cguid.h>
#include <stdlib.h>
#include <string.h>

/* Keep each decoder allocation below the largest supported 16-bit RGBA frame plus row
 * filters. In particular a compressed PNG cannot request unlimited inflate growth.
 * @param old void* Allocation to resize, or NULL for a new block.
 * @param bytes size_t Desired byte count.
 * @return void* result Resized storage or NULL on failure.
 * @ownership The decoder retains the original on failure and frees successful blocks.
 */
static void *picture_resize(void *old, size_t bytes)
{
  if (!bytes || bytes > 129u * 1024u * 1024u) return NULL;
  return realloc(old, bytes);
}

#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_JPEG
#define STBI_ONLY_PNG
#define STBI_NO_STDIO
#define STBI_NO_SIMD
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#define STBI_MAX_DIMENSIONS 8192
/* Allocate one bounded decoder buffer.
 * @param n size_t Requested bytes.
 * @return void* result New decoder-owned block or NULL.
 */
#define STBI_MALLOC(n) picture_resize(NULL, (n))
/* Grow a decoder buffer without losing the original on failure.
 * @param p void* Existing decoder storage.
 * @param n size_t Requested size in bytes.
 * @return void* result Resized storage or NULL.
 */
#define STBI_REALLOC(p,n) picture_resize((p), (n))
/* Release a temporary image buffer.
 * @param p void* Decoder-owned allocation or NULL.
 * @return void result No return value.
 * @ownership Consumes the allocation.
 */
#define STBI_FREE(p) free(p)
#include "stb_image.h"

/* Decode a single trusted resource without registering an image control or opening a file.
 * @param id int Numeric RCDATA resource id.
 * @return HBITMAP result Independent bitmap, or NULL if the image cannot be displayed.
 * @ownership Caller deletes the bitmap. No decoder resources are retained.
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

/* Decode one bounded PNG or JPEG in memory without GDI+ or external codecs.
 * @param bytes const_void* Encoded resource or local attachment.
 * @param length DWORD Number of available bytes.
 * @return HBITMAP result Top-down BGR bitmap on white, or NULL for invalid or oversized input.
 * @ownership Caller deletes the bitmap. All temporary decoder buffers are released here.
 */
HBITMAP yaca_picture_data(const void *bytes, DWORD length)
{
  int w, h, channels;
  if (!bytes || !length || length > 4194304 ||
      !stbi_info_from_memory(bytes, (int)length, &w, &h, &channels) ||
      w <= 0 || h <= 0 || w > 8192 || h > 8192 || w * h > 16777216) return NULL;
  int width, height;
  unsigned char *rgba = stbi_load_from_memory(bytes, (int)length, &width, &height, &channels, 4);
  if (!rgba) return NULL;
  HBITMAP bitmap = NULL;
  if (width == w && height == h) {
    BITMAPINFO info = {0};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = w;
    info.bmiHeader.biHeight = -h;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    void *bits = NULL;
    bitmap = CreateDIBSection(NULL, &info, DIB_RGB_COLORS, &bits, NULL, 0);
    if (bitmap) {
      unsigned char *out = bits;
      for (int i = 0; i < w * h * 4; i += 4) {
        unsigned alpha = rgba[i + 3], white = (255 - alpha) * 255 + 127;
        out[i] = (rgba[i + 2] * alpha + white) / 255;
        out[i + 1] = (rgba[i + 1] * alpha + white) / 255;
        out[i + 2] = (rgba[i] * alpha + white) / 255;
        out[i + 3] = 255;
      }
    }
  }
  stbi_image_free(rgba);
  return bitmap;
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
