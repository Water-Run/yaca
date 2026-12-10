/*
Author: WaterRun
Date: 2026-12-10
File: linit_yaca.c
Description: Replaces Lua's linit.c inside the yaca static Lua library so every interpreter built from it also preloads the yaca.native module.
*/

#define linit_c
#define LUA_LIB

#include <stddef.h>

#include "lua.h"
#include "lualib.h"
#include "lauxlib.h"

/* Opens the yaca.native module; defined in core.c.
 * @param L lua_State* Lua state requiring the module.
 * @return int result Always 1: the module table.
 * @error Raises if the event subsystem cannot be initialized.
 */
int luaopen_yaca_native(lua_State *L);

/* Standard libraries in the bit order defined by lualib.h (LUA_GLIBK first). */
static const luaL_Reg stdlibs[] = {
  {LUA_GNAME, luaopen_base},
  {LUA_LOADLIBNAME, luaopen_package},
  {LUA_COLIBNAME, luaopen_coroutine},
  {LUA_DBLIBNAME, luaopen_debug},
  {LUA_IOLIBNAME, luaopen_io},
  {LUA_MATHLIBNAME, luaopen_math},
  {LUA_OSLIBNAME, luaopen_os},
  {LUA_STRLIBNAME, luaopen_string},
  {LUA_TABLIBNAME, luaopen_table},
  {LUA_UTF8LIBNAME, luaopen_utf8},
  {NULL, NULL}
};

/* Opens or preloads the selected standard libraries and always preloads yaca.native.
 * @param L lua_State* Lua state being initialized.
 * @param load int Bit mask of libraries to open immediately.
 * @param preload int Bit mask of libraries to register in package.preload only.
 * @return void result Leaves the stack unchanged.
 */
void luaL_openselectedlibs(lua_State *L, int load, int preload)
{
  int mask;
  const luaL_Reg *lib;
  luaL_getsubtable(L, LUA_REGISTRYINDEX, LUA_PRELOAD_TABLE);
  for (lib = stdlibs, mask = 1; lib->name != NULL; lib++, mask <<= 1) {
    if (load & mask) {
      luaL_requiref(L, lib->name, lib->func, 1);
      lua_pop(L, 1);
    } else if (preload & mask) {
      lua_pushcfunction(L, lib->func);
      lua_setfield(L, -2, lib->name);
    }
  }
  lua_pushcfunction(L, luaopen_yaca_native);
  lua_setfield(L, -2, "yaca.native");
  lua_pop(L, 1);
}
