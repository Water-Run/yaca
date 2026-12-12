/*
Author: WaterRun
Date: 2026-12-13
File: archive.c
Description: Read-only libarchive adapter for bounded memory snapshots. Windows path validation, staging and publication are handled by the same Lua code used for ZIP.
*/

#include "yaca.h"
#include <wincrypt.h>
#define LIBARCHIVE_STATIC
#include <archive.h>
#include <archive_entry.h>

#define READER "yaca.archive"
#define MEMBER_LIMIT 33554432

/* Supply the archive library's random bytes through the application's legacy Win32 baseline.
 * @param data void* Requested output buffer.
 * @param size size_t Buffer size in bytes.
 * @return int result ARCHIVE_OK on success, ARCHIVE_FAILED on error.
 * @ownership Acquires and releases a temporary CryptoAPI provider context.
 */
int archive_random(void *data, size_t size)
{
  HCRYPTPROV provider;
  if (!CryptAcquireContextW(&provider, NULL, NULL, PROV_RSA_FULL, CRYPT_VERIFYCONTEXT | CRYPT_SILENT))
    return ARCHIVE_FAILED;
  BOOL ok = CryptGenRandom(provider, (DWORD)size, data);
  CryptReleaseContext(provider, 0);
  return ok ? ARCHIVE_OK : ARCHIVE_FAILED;
}

/* Close a memory reader exactly once on success, error, cancellation or collection.
 * @param L lua_State* Userdata holding an archive reader and its pinned input.
 * @return int result No values.
 * @ownership Releases the archive object and unpins its source string.
 */
static int l_close(lua_State *L)
{
  struct archive **slot = luaL_checkudata(L, 1, READER);
  if (*slot) archive_read_free(*slot);
  *slot = NULL;
  lua_pushnil(L);
  lua_setiuservalue(L, 1, 1);
  return 0;
}

/* Create a reader with only the selected in-process decoders, without external commands or disk extraction.
 * @param L lua_State* One immutable byte string of at most 64 MiB.
 * @return int result One closable reader or nil for an unsupported format.
 * @ownership Retains the source in a userdata value until close.
 * @error Rejects oversized input.
 */
static int l_open(lua_State *L)
{
  size_t size;
  const char *bytes = luaL_checklstring(L, 1, &size);
  luaL_argcheck(L, size <= 67108864, 1, "archive too large");
  struct archive **slot = lua_newuserdatauv(L, sizeof(*slot), 1);
  *slot = NULL;
  /* @metatable READER Bind this userdata to the immutable archive snapshot.
   * @field __gc function Release the decoder on an error or abandoned listing.
   * @field __close function Release both decoder and pinned bytes on scope exit.
   */
  luaL_setmetatable(L, READER);
  lua_pushvalue(L, 1);
  lua_setiuservalue(L, -2, 1);
  struct archive *a = *slot = archive_read_new();
  if (!a || archive_read_support_format_rar(a) != ARCHIVE_OK || archive_read_support_format_rar5(a) != ARCHIVE_OK ||
      archive_read_support_format_tar(a) != ARCHIVE_OK || archive_read_support_format_cab(a) != ARCHIVE_OK ||
      archive_read_support_filter_gzip(a) != ARCHIVE_OK || archive_read_open_memory(a, bytes, size) != ARCHIVE_OK) {
    if (a) archive_read_free(a);
    *slot = NULL;
    lua_pushnil(L);
  }
  return 1;
}

/* Return an ordinary member and optionally verify its complete bounded payload.
 * @param L lua_State* Open reader and optional read-data flag.
 * @return int result Path, directory flag, byte count and optional contents, nil at end, or nil and an error key.
 * @ownership Member buffers are managed by Lua, paths are borrowed from the reader.
 * @error Rejects a closed or foreign reader.
 */
static int l_next(lua_State *L)
{
  struct archive *a = *(struct archive **)luaL_checkudata(L, 1, READER);
  luaL_argcheck(L, a != NULL, 1, "closed archive");
  int read_data = lua_toboolean(L, 2);
  struct archive_entry *entry = NULL;
  int status = archive_read_next_header(a, &entry);
  if (status == ARCHIVE_EOF) { lua_pushnil(L); return 1; }
  if (status != ARCHIVE_OK || !entry || archive_entry_is_encrypted(entry)) {
    lua_pushnil(L); lua_pushliteral(L, "zip_unsupported"); return 2;
  }
  int mode = archive_entry_filetype(entry);
  const wchar_t *name = archive_entry_pathname_w(entry);
  if (!name || wcslen(name) > 1024 || (mode != AE_IFREG && mode != AE_IFDIR) ||
      archive_entry_symlink_w(entry) || archive_entry_hardlink_w(entry)) {
    lua_pushnil(L); lua_pushliteral(L, "zip_path"); return 2;
  }
  la_int64_t size = archive_entry_size(entry);
  if (size < 0 || size > MEMBER_LIMIT || (mode == AE_IFDIR && size != 0) || !archive_entry_size_is_set(entry)) {
    lua_pushnil(L); lua_pushliteral(L, "zip_limit"); return 2;
  }
  yaca_push_wide(L, name, -1);
  lua_pushboolean(L, mode == AE_IFDIR);
  lua_pushinteger(L, (lua_Integer)size);
  if (!read_data) return 3;
  char *buffer = lua_newuserdatauv(L, (size_t)size + 1, 0);
  size_t used = 0;
  for (;;) {
    la_ssize_t n = archive_read_data(a, buffer + used, (size_t)size + 1 - used);
    if (!n && used == (size_t)size) break;
    if (n <= 0 || (size_t)n > (size_t)size - used) {
      lua_pushnil(L); lua_pushliteral(L, "zip_bad"); return 2;
    }
    used += (size_t)n;
  }
  lua_pushlstring(L, buffer, used);
  lua_remove(L, -2);
  return 4;
}

/* Register the memory-only archive API with deterministic close and a garbage collection fallback.
 * @param L lua_State* Native library table on top.
 * @return void result No return value.
 * @effect Installs three methods and registers a private closable userdata type.
 */
void yaca_open_archive(lua_State *L)
{
  /* @metatable READER Owner of one read-only in-memory archive.
   * @field __gc function Release a reader left behind by an error.
   * @field __close function Deterministically release a scoped reader.
   */
  luaL_newmetatable(L, READER);
  lua_pushcfunction(L, l_close);
  lua_setfield(L, -2, "__gc");
  lua_pushcfunction(L, l_close);
  lua_setfield(L, -2, "__close");
  lua_pop(L, 1);
  lua_pushcfunction(L, l_open);
  lua_setfield(L, -2, "archive_open");
  lua_pushcfunction(L, l_next);
  lua_setfield(L, -2, "archive_next");
}
