/*
Author: WaterRun
Date: 2026-12-12
File: syntax.c
Description: Standalone development-only Lua host for the C and Lua Tree-sitter grammars. No parser code is linked into the distributed application.
*/

#include <stdio.h>
#include <string.h>
#include <lua.h>
#include <lauxlib.h>
#include <lualib.h>
#include <tree_sitter/api.h>

/* Return the static Lua grammar.
 * @param none No arguments.
 * @return const_TSLanguage* result Borrowed compiled grammar.
 */
const TSLanguage *tree_sitter_lua(void);

/* Return the static C grammar.
 * @param none No arguments.
 * @return const_TSLanguage* result Borrowed compiled grammar.
 */
const TSLanguage *tree_sitter_c(void);

/* Project only named nodes into ordinary Lua tables, preserving exact byte offsets.
 * @param L lua_State* Comment checking interpreter.
 * @param node TSNode Current syntax node.
 * @param depth int Remaining safe recursion budget.
 * @return int result Nonzero on successful conversion.
 * @effect Pushes the node table and its children.
 * @ownership Lua owns all strings and tables after the parse tree is released.
 */
static int project(lua_State *L, TSNode node, int depth)
{
  if (!depth || !lua_checkstack(L, 8)) return 0;
  uint32_t count = ts_node_child_count(node);
  lua_createtable(L, ts_node_named_child_count(node), 6);
  lua_pushstring(L, ts_node_type(node)); lua_setfield(L, -2, "kind");
  lua_pushinteger(L, ts_node_start_byte(node) + 1); lua_setfield(L, -2, "start");
  lua_pushinteger(L, ts_node_end_byte(node)); lua_setfield(L, -2, "last");
  lua_pushinteger(L, ts_node_start_point(node).row + 1); lua_setfield(L, -2, "line");
  if (ts_node_is_error(node) || ts_node_is_missing(node)) {
    lua_pushboolean(L, 1); lua_setfield(L, -2, "invalid");
  }
  int index = 0;
  for (uint32_t i = 0; i < count; ++i) {
    TSNode child = ts_node_child(node, i);
    if (!ts_node_is_named(child) && !ts_node_is_missing(child)) continue;
    if (!project(L, child, depth - 1)) return 0;
    const char *field = ts_node_field_name_for_child(node, i);
    if (field) { lua_pushstring(L, field); lua_setfield(L, -2, "field"); }
    lua_rawseti(L, -2, ++index);
  }
  return 1;
}

/* Parse one source file with a fresh parser and explicit grammar.
 * @param L lua_State* Language and UTF-8 bytes.
 * @return int result A syntax tree and a boolean indicating a parser error.
 * @ownership Frees parser and tree before returning.
 * @error Rejects incompatible grammars, excessive nesting and unparseable input.
 */
static int parse(lua_State *L)
{
  const char *language = luaL_checkstring(L, 1);
  size_t length;
  const char *bytes = luaL_checklstring(L, 2, &length);
  TSParser *parser = ts_parser_new();
  const TSLanguage *grammar = !strcmp(language, "lua") ? tree_sitter_lua() : tree_sitter_c();
  if (!parser || !ts_parser_set_language(parser, grammar)) {
    if (parser) ts_parser_delete(parser);
    return luaL_error(L, "incompatible parser");
  }
  TSTree *tree = ts_parser_parse_string(parser, NULL, bytes, (uint32_t)length);
  ts_parser_delete(parser);
  if (!tree) return luaL_error(L, "parser failed");
  TSNode root = ts_tree_root_node(tree);
  int ok = project(L, root, 384);
  lua_pushboolean(L, ts_node_has_error(root));
  ts_tree_delete(tree);
  if (!ok) return luaL_error(L, "syntax projection too deep");
  return 2;
}

/* Run the owned comment checker under the same Lua version as the project.
 * @param argc int Argument count including the process path.
 * @param argv char** Command-line flags for the checker.
 * @return int result Zero on success, nonzero on syntax, coverage or execution failure.
 * @effect Registers the syntax projection function and executes the fixed Lua checker.
 * @ownership Closes the Lua state before returning.
 */
int main(int argc, char **argv)
{
  lua_State *L = luaL_newstate();
  if (!L) return 1;
  luaL_openlibs(L);
  lua_register(L, "parse_source", parse);
  lua_newtable(L);
  for (int i = 0; i < argc; ++i) {
    lua_pushstring(L, argv[i]);
    lua_rawseti(L, -2, i);
  }
  lua_setglobal(L, "arg");
  int failed = luaL_dofile(L, "tools/check_code_comments.lua");
  if (failed) fprintf(stderr, "%s\n", lua_tostring(L, -1));
  else failed = (int)lua_tointeger(L, -1);
  lua_close(L);
  return failed ? 1 : 0;
}
