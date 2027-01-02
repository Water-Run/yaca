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
extern int luaopen_yaca_native(lua_State*);
struct module {const char *name;const char *source;size_t size;};
extern const struct module yaca_modules[];
static int loader(lua_State *L){
 int i=(int)lua_tointeger(L,lua_upvalueindex(1)),n=lua_gettop(L);
 if(luaL_loadbufferx(L,yaca_modules[i].source,yaca_modules[i].size,yaca_modules[i].name,"t")!=LUA_OK)return lua_error(L);
 lua_insert(L,1);lua_call(L,n,1);return 1;
}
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
int main(void){return run();}
int WINAPI WinMain(HINSTANCE h,HINSTANCE prev,LPSTR args,int show){(void)h;(void)prev;(void)args;(void)show;return run();}
