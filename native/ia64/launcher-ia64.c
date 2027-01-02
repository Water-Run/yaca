/*
Author: WaterRun
Date: 2027-01-02
File: launcher-ia64.c
Description: Experimental IA64 Lua embedding entry point; separate from the ordinary LuaInstaller release path.
*/
#define UNICODE
#define _UNICODE
#include <windows.h>
#include <shellapi.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"
/* Register the genuine statically linked native module in the embedded Lua state.
 * @param L lua_State* Active state.
 * @return int result Number of module results on the stack.
 * @effect Pushes the native module on the Lua stack.
 */
extern int luaopen_yaca_native(lua_State *L);
/* Embedded module metadata shared with the generated source.
 * @struct module
 * @field name const char* Lua module name.
 * @field source const char* Lua source bytes.
 * @field size size_t Exact byte count.
 */
struct module {const char *name;const char *source;size_t size;};
extern const struct module yaca_modules[];
/* Load one embedded Lua module selected by its closure upvalue.
 * @param L lua_State* Active state containing loader arguments.
 * @return int result Number of results.
 * @error Propagates Lua compile or execution errors.
 * @effect Compiles and executes the actual embedded module.
 */
static int loader(lua_State *L){
 int i=(int)lua_tointeger(L,lua_upvalueindex(1)),n=lua_gettop(L);
 if(luaL_loadbufferx(L,yaca_modules[i].source,yaca_modules[i].size,yaca_modules[i].name,"t")!=LUA_OK)return lua_error(L);
 lua_insert(L,1);lua_call(L,n,1);return 1;
}
/* Initialize Lua, preload the application modules, and execute main.lua.
 * @param none No parameters; reads the Windows process command line.
 * @return int result Zero on success, one on failed initialization or execution.
 * @effect Opens Lua libraries, invokes application code, and displays startup errors.
 */
static int run(void){
 lua_State *L=luaL_newstate();if(!L)return 1;
 luaL_openlibs(L);luaL_getsubtable(L,LUA_REGISTRYINDEX,LUA_PRELOAD_TABLE);
 lua_pushcfunction(L,luaopen_yaca_native);lua_setfield(L,-2,"yaca.native");
 int i,mainidx=-1,count; for(i=0;yaca_modules[i].name;i++){
   if(!strcmp(yaca_modules[i].name,"main")){mainidx=i;continue;}
   lua_pushinteger(L,i);lua_pushcclosure(L,loader,1);lua_setfield(L,-2,yaca_modules[i].name);
 }
 lua_pop(L,1);
 LPWSTR *argv=CommandLineToArgvW(GetCommandLineW(),&count);
 lua_newtable(L);
 if(argv){
  for(i=0;i<count;i++){
   int n=WideCharToMultiByte(CP_UTF8,0,argv[i],-1,0,0,0,0);
   char *s=(char*)malloc(n?n:1);if(!s){LocalFree(argv);lua_close(L);return 1;}
   if(n)WideCharToMultiByte(CP_UTF8,0,argv[i],-1,s,n,0,0);else s[0]=0;
   lua_pushstring(L,s);lua_rawseti(L,-2,i);free(s);
  }LocalFree(argv);
 }
 lua_setglobal(L,"arg");
 if(mainidx<0){lua_close(L);return 1;}
 int code=luaL_loadbufferx(L,yaca_modules[mainidx].source,yaca_modules[mainidx].size,"main.lua","t");
 if(code==LUA_OK)code=lua_pcall(L,0,0,0);
 if(code!=LUA_OK){const char *e=lua_tostring(L,-1);if(e){fprintf(stderr,"%s\n",e);MessageBoxA(0,e,"yaca IA64 startup error",MB_ICONERROR);}}
 lua_close(L);return code==LUA_OK?0:1;
}
/* Console startup for target diagnostics.
 * @param none No parameters.
 * @return int result Application exit status.
 */
int main(void){return run();}
/** GUI startup using the same application runner.
 * @param h HINSTANCE Current module handle (unused).
 * @param prev HINSTANCE Previous module handle (unused).
 * @param args LPSTR Narrow command line (unused; run reads the wide form).
 * @param show int Window show mode (unused).
 * @return int result Application exit status.
 */
int WINAPI WinMain(HINSTANCE h,HINSTANCE prev,LPSTR args,int show){(void)h;(void)prev;(void)args;(void)show;return run();}
