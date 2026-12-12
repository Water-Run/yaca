/*
Author: WaterRun
Date: 2026-12-12
File: preload.c
Description: Registers yaca.native after stock Lua library initialization only for the console test interpreter.
*/

#include "yaca.h"
#include "lualib.h"

/* Register the Windows test driver in the console host only.
 * @param L lua_State* Lua module stack.
 * @return int result One development module.
 * @effect Makes private fixture helpers available to Lua regression tests.
 */
int luaopen_yaca_test(lua_State *L);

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
  lua_pushcfunction(L, luaopen_yaca_native);
  lua_setfield(L, -2, "yaca.native");
  lua_pushcfunction(L, luaopen_yaca_test);
  lua_setfield(L, -2, "yaca.test");
  lua_pop(L, 1);
}
