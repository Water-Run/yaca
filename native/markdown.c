/*
Author: WaterRun
Date: 2026-12-12
File: markdown.c
Description: Convert MD4C's GitHub Markdown callbacks into an ordered Lua event list. Only text, attributes and structural events cross the boundary. No DOM, shell calls or network requests.
*/

#include "yaca.h"
#include <md4c.h>
#include <entity.h>
#include <string.h>

/* @struct md_stream State belonging to a single synchronous md_parse invocation.
 * @field L lua_State* Lua stack with source and output table at indices 1 and 2.
 * @field count unsigned Number of events delivered to Lua.
 * @field depth unsigned Number of open block and inline elements.
 */
typedef struct md_stream {
  lua_State *L;
  unsigned count, depth;
} md_stream;

/* Append an event whose optional detail has already been pushed at stack index 3.
 * @param stream md_stream* Active parse state.
 * @param name const_char* Short event name from the pinned grammar.
 * @param change int Nesting change, positive on entry and negative on exit.
 * @return int result Zero on success or nonzero to abort an excessive document.
 * @effect Consumes any detail and appends a two-slot array to the result.
 */
static int emit(md_stream *stream, const char *name, int change)
{
  lua_State *L = stream->L;
  if (change > 0 && ++stream->depth > 128) return 1;
  if (change < 0 && stream->depth) --stream->depth;
  if (++stream->count > 120000) return 1;
  int detail = lua_gettop(L) == 3;
  lua_createtable(L, detail ? 2 : 1, 0);
  if (change < 0) lua_pushfstring(L, "/%s", name);
  else lua_pushstring(L, name);
  lua_rawseti(L, -2, 1);
  if (detail) {
    lua_pushvalue(L, 3);
    lua_rawseti(L, -2, 2);
  }
  lua_rawseti(L, 2, stream->count);
  lua_settop(L, 2);
  return 0;
}

static const char *const blocks[] = {
  "doc", "quote", "ul", "ol", "li", "hr", "h", "pre", "html", "p",
  "table", "thead", "tbody", "tr", "th", "td", "notes", "footnote", "alert", "blank"
};
static const char *const spans[] = {
  "em", "strong", "a", "image", "code", "ins", "del", "math", "display", "wiki", "u",
  "spoiler", "sup", "sub", "ref", "mark"
};

/* Copy an attribute before MD4C releases the source view.
 * @param L lua_State* Active Lua stack.
 * @param attr MD_ATTRIBUTE Borrowed source slice.
 * @return void result Pushes the raw UTF-8 attribute or an empty string.
 */
static void attribute(lua_State *L, MD_ATTRIBUTE attr)
{
  lua_pushlstring(L, attr.text ? attr.text : "", attr.size);
}

/* Forward a block entry and its presentation details.
 * @param type MD_BLOCKTYPE Grammar block kind.
 * @param detail void* Type-specific MD4C metadata or NULL.
 * @param data void* Borrowed md_stream for this parse.
 * @return int result Nonzero aborts parsing.
 * @effect Appends a structural event and updates nesting.
 */
static int enter_block(MD_BLOCKTYPE type, void *detail, void *data)
{
  md_stream *stream = data;
  lua_State *L = stream->L;
  if ((unsigned)type >= sizeof(blocks) / sizeof(*blocks)) return 1;
  switch (type) {
  case MD_BLOCK_H: lua_pushinteger(L, ((MD_BLOCK_H_DETAIL*)detail)->level); break;
  case MD_BLOCK_OL: lua_pushinteger(L, ((MD_BLOCK_OL_DETAIL*)detail)->start); break;
  case MD_BLOCK_LI: {
    MD_BLOCK_LI_DETAIL *item = detail;
    if (item->is_task) lua_pushboolean(L, item->task_mark != ' ');
    break;
  }
  case MD_BLOCK_CODE: attribute(L, ((MD_BLOCK_CODE_DETAIL*)detail)->lang); break;
  case MD_BLOCK_TD:
  case MD_BLOCK_TH: lua_pushinteger(L, ((MD_BLOCK_TD_DETAIL*)detail)->align); break;
  case MD_BLOCK_FOOTNOTE_DEF: lua_pushinteger(L, ((MD_BLOCK_FOOTNOTE_DEF_DETAIL*)detail)->id); break;
  case MD_BLOCK_ADMONITION: attribute(L, ((MD_BLOCK_ADMONITION_DETAIL*)detail)->type); break;
  default: break;
  }
  return emit(stream, blocks[type], 1);
}

/* Close one block in the event stream.
 * @param type MD_BLOCKTYPE Previously opened block kind.
 * @param detail void* Borrowed metadata, already copied on entry.
 * @param data void* Active md_stream.
 * @return int result Nonzero at the event limit.
 * @effect Records the closing marker.
 */
static int leave_block(MD_BLOCKTYPE type, void *detail, void *data)
{
  return emit(data, blocks[type], -1);
}

/* Forward a Markdown text span, retaining destinations as inert strings.
 * @param type MD_SPANTYPE Inline formatting kind.
 * @param detail void* Type-specific span data.
 * @param data void* Active md_stream.
 * @return int result Nonzero at a parse limit.
 * @effect Records an opening marker and optional destination or reference number.
 */
static int enter_span(MD_SPANTYPE type, void *detail, void *data)
{
  md_stream *stream = data;
  if ((unsigned)type >= sizeof(spans) / sizeof(*spans)) return 1;
  if (type == MD_SPAN_A) attribute(stream->L, ((MD_SPAN_A_DETAIL*)detail)->href);
  if (type == MD_SPAN_IMG) attribute(stream->L, ((MD_SPAN_IMG_DETAIL*)detail)->src);
  if (type == MD_SPAN_FOOTNOTE_REF) lua_pushinteger(stream->L, ((MD_SPAN_FOOTNOTE_REF_DETAIL*)detail)->id);
  return emit(stream, spans[type], 1);
}

/* Close one inline formatting scope.
 * @param type MD_SPANTYPE Previously opened span kind.
 * @param detail void* Borrowed metadata, already copied on entry.
 * @param data void* Active md_stream.
 * @return int result Nonzero at the event limit.
 * @effect Records the closing marker.
 */
static int leave_span(MD_SPANTYPE type, void *detail, void *data)
{
  return emit(data, spans[type], -1);
}

/* Pass through literal data and decode named HTML entities without executing markup.
 * @param type MD_TEXTTYPE Text classification supplied by MD4C.
 * @param text const_MD_CHAR* Non-terminated borrowed text buffer.
 * @param size MD_SIZE Number of bytes in the text slice.
 * @param data void* Active md_stream.
 * @return int result Nonzero when the event limit is reached.
 * @effect Copies the text or a decoded character into the event list.
 */
static int receive_text(MD_TEXTTYPE type, const MD_CHAR *text, MD_SIZE size, void *data)
{
  md_stream *stream = data;
  lua_State *L = stream->L;
  if (type == MD_TEXT_BR) return emit(stream, "br", 0);
  if (type == MD_TEXT_SOFTBR) return emit(stream, "soft", 0);
  if (type == MD_TEXT_NULLCHAR) lua_pushliteral(L, "\xef\xbf\xbd");
  else if (type == MD_TEXT_ENTITY) {
    const ENTITY *ent = entity_lookup(text, size);
    if (!ent) {
      lua_pushlstring(L, text, size);
      return emit(stream, "entity", 0);
    }
    lua_pushfstring(L, "%U", (long)ent->codepoints[0]);
    if (ent->codepoints[1]) {
      lua_pushfstring(L, "%U", (long)ent->codepoints[1]);
      lua_concat(L, 2);
    }
  } else lua_pushlstring(L, text, size);
  return emit(stream, type == MD_TEXT_HTML ? "raw" : "text", 0);
}

/* Lua: markdown(source) parses a bounded UTF-8 string with the GitHub dialect.
 * @param L lua_State* Source string at index 1 and optional plain reader flag at index 2.
 * @return int result Event array or nil and an explanatory error.
 * @effect Allocates parser state only for the synchronous call.
 * @ownership Lua owns the input and all returned string copies. MD4C disposes of its working buffers.
 * @error Raises on incorrect Lua arguments or allocation failure.
 */
static int l_markdown(lua_State *L)
{
  size_t size;
  const char *source = luaL_checklstring(L, 1, &size);
  MD_PARSER parser;
  md_stream stream = { L, 0, 0 };
  memset(&parser, 0, sizeof(parser));
  parser.flags = MD_DIALECT_GITHUB | MD_FLAG_NOHTML;
  if (!lua_toboolean(L, 2)) parser.flags |= MD_FLAG_HIGHLIGHT | MD_FLAG_INSERT;
  parser.enter_block = enter_block;
  parser.leave_block = leave_block;
  parser.enter_span = enter_span;
  parser.leave_span = leave_span;
  parser.text = receive_text;
  lua_settop(L, 1);
  lua_newtable(L);
  if (size > 2 * 1024 * 1024 || md_parse(source, (MD_SIZE)size, &parser, &stream) != 0) {
    lua_pushnil(L);
    lua_pushliteral(L, "Markdown exceeds the parser limits");
    return 2;
  }
  return 1;
}

/* Attach the native Markdown event parser to the yaca module.
 * @param L lua_State* Stack ending with the module table.
 * @return void result No return value.
 * @effect Installs the markdown function.
 */
void yaca_open_markdown(lua_State *L)
{
  lua_pushcfunction(L, l_markdown);
  lua_setfield(L, -2, "markdown");
}
