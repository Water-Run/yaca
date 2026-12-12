/*
Author: WaterRun
Date: 2026-12-12
File: preload.c
Description: Registers yaca.native after stock Lua library initialization for the test interpreter and the LuaInstaller 1.8 launcher.
*/

#include "yaca.h"
#include "lualib.h"

/* Lua: sys_args() returns the command line arguments as UTF-8, without the program name.
 * The luainstaller launcher passes ANSI argv, which loses characters outside the code page.
 * @param L lua_State* Lua state receiving the list.
 * @return int result 1 value: array of argument strings (empty when parsing fails).
 */
static int l_sys_args(lua_State *L)
{
  int count = 0, index;
  LPWSTR *list = CommandLineToArgvW(GetCommandLineW(), &count);
  lua_newtable(L);
  if (list == NULL) return 1;
  for (index = 1; index < count; index++) {
    yaca_push_wide(L, list[index], -1);
    lua_rawseti(L, -2, index);
  }
  LocalFree(list);
  return 1;
}

/* Load the static module with the 1.8 launcher's wide command-line fallback.
 * @param L lua_State* Interpreter requesting yaca.native.
 * @return int result One module table, extended with sys_args.
 * @effect Initializes the module and adds the compatibility function.
 * @error Propagates native event subsystem initialization failures.
 */
static int preload_native(lua_State *L)
{
  luaopen_yaca_native(L);
  lua_pushcfunction(L, l_sys_args);
  lua_setfield(L, -2, "sys_args");
  return 1;
}

/* Open the requested Lua libraries, then make the statically linked module available to require.
 * @param L lua_State* Interpreter being initialized.
 * @param load int Lua libraries to open now.
 * @param preload int Lua libraries to register for later access.
 * @return void result Leaves the stack at its original depth.
 * @effect Updates the Lua global environment and package.preload.
 * @error Lua propagates errors raised by library initialization or allocation.
 */
void yaca_openlibs(lua_State *L, int load, int preload)
{
  luaL_openselectedlibs(L, load, preload);
  luaL_getsubtable(L, LUA_REGISTRYINDEX, LUA_PRELOAD_TABLE);
  lua_pushcfunction(L, preload_native);
  lua_setfield(L, -2, "yaca.native");
  lua_pop(L, 1);
}
