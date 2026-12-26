/*
Author: WaterRun
Date: 2026-12-26
File: xml.c
Description: Bounded YacaContext text encoder and streaming Expat reader. Computes SHA-256 while reading and rejects DTDs, processing instructions and mixed content. A general mode for the lua tool accepts mixed content, processing instructions and Expat's built-in encodings.
*/

#include "yaca.h"
#include "expat_config.h"
#include <expat.h>
#include <random_rand_s.h>
#include <mbedtls/sha256.h>
#include <stdlib.h>
#include <string.h>

#define CONTEXT_NODES 300000u
#define ARGUMENT_NODES 1024u

/* @struct document_reader Parser state for one bounded XML document, guarded by a Lua close slot.
 * @field L lua_State* Active stack with one table per open element.
 * @field parser XML_Parser Owned Expat instance.
 * @field hash mbedtls_sha256_context Streaming revision hash.
 * @field text char* Reusable leaf buffer.
 * @field used size_t Pending text bytes.
 * @field capacity size_t Allocated leaf buffer size.
 * @field nodes unsigned Number of retained XML elements.
 * @field argument unsigned Node count at the current Context Arguments opening tag, zero outside it.
 * @field carriers size_t Encoded field count before this argument tree.
 * @field discard int True when the oversized legacy argument is being skipped.
 * @field depth unsigned Number of open elements.
 * @field general int Nonzero for ordinary XML: mixed content becomes string children and limits are wider.
 * @field error const_char* First rejected construct, or NULL.
 */
typedef struct document_reader {
  lua_State *L;
  XML_Parser parser;
  mbedtls_sha256_context hash;
  char *text;
  size_t used, capacity;
  unsigned nodes, depth, argument;
  size_t carriers;
  int discard;
  int general;
  const char *error;
} document_reader;

/* Supply Expat's Windows random-byte hook through the XP CryptoAPI without a newer CRT import.
 * @param target void* Expat-owned destination.
 * @param count size_t Number of bytes requested.
 * @return bool result True when the complete buffer was filled.
 * @ownership Releases the verification-only provider before returning.
 */
bool writeRandomBytes_rand_s(void *target, size_t count)
{
  HCRYPTPROV provider;
  if (!CryptAcquireContextW(&provider, NULL, NULL, PROV_RSA_FULL, CRYPT_VERIFYCONTEXT | CRYPT_SILENT)) return false;
  BOOL ok = CryptGenRandom(provider, (DWORD)count, target);
  CryptReleaseContext(provider, 0);
  return ok != FALSE;
}

/* Release all parser resources on either a Lua error or normal close.
 * @param L lua_State* Guard userdata at index one.
 * @return int result No values.
 * @effect Releases the parser and the largest temporary leaf buffer.
 */
static int close_document(lua_State *L)
{
  document_reader *r = lua_touserdata(L, 1);
  if (r->parser) XML_ParserFree(r->parser);
  r->parser = NULL;
  free(r->text);
  r->text = NULL;
  mbedtls_sha256_free(&r->hash);
  return 0;
}

/* Stop a parse without unwinding through the Expat callbacks.
 * @param r document_reader* Active document.
 * @param why const_char* Static diagnostic.
 * @return void result No return value.
 * @effect Marks the document invalid and stops tokenization.
 */
static void reject(document_reader *r, const char *why)
{
  r->error = why;
  XML_StopParser(r->parser, XML_FALSE);
}

/* Verify that text between sibling elements consists only of formatting whitespace.
 * @param r document_reader* Active document.
 * @return int result Nonzero for empty content or XML whitespace.
 */
static int blank(document_reader *r)
{
  for (size_t i = 0; i < r->used; ++i) if (!strchr(" \r\n\t", r->text[i])) return 0;
  return 1;
}

/* Attach the pending text of mixed content to the element on top of the Lua stack.
 * @param r document_reader* Active document in general mode with nonblank pending text.
 * @return void result No return value.
 * @effect Appends one string to the open element's children and empties the text buffer.
 */
static void append_text(document_reader *r)
{
  lua_State *L = r->L;
  lua_getfield(L, -1, "children");
  lua_pushlstring(L, r->text, r->used);
  lua_rawseti(L, -2, (lua_Integer)lua_rawlen(L, -2) + 1);
  lua_pop(L, 1);
  r->used = 0;
}

/* Begin a child element in the bounded Lua tree.
 * @param data void* Active document_reader.
 * @param name const_char* Borrowed UTF-8 element name.
 * @param attributes const_char** Borrowed alternating attribute names and values.
 * @return void result No return value.
 * @effect Pushes one Lua element table. Slot four collects the few Base64 leaves for later validation.
 * In general mode, text before the element becomes a string child of its parent.
 */
static void start_element(void *data, const char *name, const char **attributes)
{
  document_reader *r = data;
  lua_State *L = r->L;
  int general = r->general;
  if (r->error) return;
  if (++r->depth > (general ? 256u : 16u) || strlen(name) > (general ? 256u : 64u) ||
      (!general && !blank(r)) || !lua_checkstack(L, 8)) {
    reject(r, "XML structure or limit");
    return;
  }
  if (r->discard) return;
  /* Old builds serialized broad invalid tool inputs without a per-call bound. Recover
   * the pair as Invalid while retaining strict bounds on the rest of the document. */
  if (r->argument && r->nodes - r->argument >= ARGUMENT_NODES) {
    r->discard = 1;
    r->nodes = r->argument;
    r->used = 0;
    lua_settop(L, 4 + 5); /* Four parser slots followed by the path through Arguments. */
    lua_newtable(L);
    lua_setfield(L, -2, "children");
    lua_pushboolean(L, 1);
    lua_setfield(L, -2, "oversized");
    for (size_t i = lua_rawlen(L, 4); i > r->carriers; --i) {
      lua_pushnil(L);
      lua_rawseti(L, 4, (lua_Integer)i);
    }
    return;
  }
  if (++r->nodes > (general ? 4000000u : CONTEXT_NODES)) {
    reject(r, "XML structure or limit");
    return;
  }
  if (!general && r->depth == 5 && !strcmp(name, "Arguments")) {
    lua_getfield(L, -1, "name");
    if (!strcmp(lua_tostring(L, -1), "Call")) {
      r->argument = r->nodes;
      r->carriers = lua_rawlen(L, 4);
    }
    lua_pop(L, 1);
  }
  if (!blank(r)) append_text(r);
  r->used = 0;
  lua_createtable(L, 0, 4);
  lua_pushstring(L, name);
  lua_setfield(L, -2, "name");
  lua_newtable(L);
  lua_setfield(L, -2, "children");
  lua_newtable(L);
  int carrier = 0;
  for (int i = 0; attributes[i]; i += 2) {
    if (i >= (general ? 512 : 64) || strlen(attributes[i]) > (general ? 256u : 64u)
        || strlen(attributes[i + 1]) > (general ? 1048576u : 4096u)) {
      reject(r, "XML attribute limit");
      return;
    }
    if (!general && !strcmp(attributes[i], "representation")) carrier = 1;
    lua_pushstring(L, attributes[i + 1]);
    lua_setfield(L, -2, attributes[i]);
  }
  lua_setfield(L, -2, "attrs");
  if (carrier) {
    lua_pushvalue(L, -1);
    lua_rawseti(L, 4, (lua_Integer)lua_rawlen(L, 4) + 1);
  }
}

/* Finish the current element and attach it to its parent's ordered children.
 * @param data void* Active document_reader.
 * @param name const_char* Closing element name, matched by Expat.
 * @return void result No return value.
 * @effect Pops all non-root nodes from the Lua stack and reuses the text buffer.
 */
static void end_element(void *data, const char *name)
{
  document_reader *r = data;
  lua_State *L = r->L;
  if (r->error) return;
  if (r->discard && r->depth > 5) { --r->depth; return; }
  if (r->depth == 5) { r->argument = 0; r->discard = 0; }
  lua_getfield(L, -1, "children");
  int nested = lua_rawlen(L, -1) > 0;
  lua_pop(L, 1);
  if (nested && !blank(r)) {
    if (!r->general) { reject(r, "mixed XML content"); return; }
    append_text(r);
  }
  lua_pushlstring(L, r->text ? r->text : "", nested ? 0 : r->used);
  lua_setfield(L, -2, "value");
  r->used = 0;
  if (--r->depth) {
    lua_getfield(L, -2, "children");
    lua_pushvalue(L, -2);
    lua_rawseti(L, -2, (lua_Integer)lua_rawlen(L, -2) + 1);
    lua_pop(L, 2);
  }
}

/* Accumulate a possibly fragmented character value without repeated Lua string concatenation.
 * @param data void* Active document_reader.
 * @param text const_char* Borrowed decoded bytes.
 * @param length int Byte count supplied by Expat.
 * @return void result No return value.
 * @effect Expands or reuses a single leaf buffer.
 */
static void characters(void *data, const char *text, int length)
{
  document_reader *r = data;
  if (r->error || r->discard || !r->depth || length <= 0) return;
  size_t needed = r->used + (size_t)length;
  if (needed > r->capacity) {
    size_t capacity = max(needed, r->capacity * 2 + 64);
    char *next = realloc(r->text, capacity);
    if (!next) { reject(r, "XML allocation failed"); return; }
    r->text = next;
    r->capacity = capacity;
  }
  memcpy(r->text + r->used, text, (size_t)length);
  r->used = needed;
}

/* Reject document types before reading their internal subset.
 * @param data void* Active document_reader.
 * @param name const_char* Document type name.
 * @param system const_char* External identifier, never followed.
 * @param public_id const_char* Optional public identifier.
 * @param subset int Whether an internal subset exists.
 * @return void result No return value.
 * @effect Stops the parser.
 */
static void doctype(void *data, const char *name, const char *system, const char *public_id, int subset)
{
  reject(data, "DTD is not supported");
}

/* Reject processing instructions in Context files.
 * @param data void* Active document_reader.
 * @param target const_char* Instruction name.
 * @param body const_char* Uninterpreted instruction text.
 * @return void result No return value.
 * @effect Stops the parser.
 */
static void instruction(void *data, const char *target, const char *body)
{
  reject(data, "unexpected processing instruction");
}

/* Accept only a UTF-8 XML 1.0 declaration.
 * @param data void* Active document_reader.
 * @param version const_char* Declared XML version.
 * @param encoding const_char* Optional declared encoding.
 * @param standalone int Standalone flag, irrelevant without a DTD.
 * @return void result No return value.
 * @effect Stops the parser on an incompatible declaration.
 */
static void declaration(void *data, const char *version, const char *encoding, int standalone)
{
  if (!version || strcmp(version, "1.0") || (encoding && lstrcmpiA(encoding, "UTF-8")))
    reject(data, "expected UTF-8 XML 1.0");
}

/* Continue only between complete Expat calls, leaving the open element stack and SHA state intact.
 * @param L lua_State* Live input at slot one, parser guard at three and encoded leaves at four.
 * @param status int Initial call or successful resume of the progress function.
 * @param consumed lua_KContext Total number of bytes already parsed and hashed.
 * @return int result Root table or nil, binary digest and list of encoded leaves.
 * @effect Reads the next blocks and may suspend through a caller-supplied progress callback.
 * @ownership Reacquires the borrowed stream on resume. No pointer into a stack buffer survives a yield.
 * @error Raises on closed input, invalid markup, cancellation, size limit or digest failure.
 */
static int parse_blocks(lua_State *L, int status, lua_KContext consumed)
{
  (void)status;
  document_reader *r = lua_touserdata(L, 3);
  size_t size = 0, offset = (size_t)consumed;
  const char *input = NULL;
  FILE *file = NULL;
  if (lua_type(L, 1) == LUA_TSTRING) input = lua_tolstring(L, 1, &size);
  else {
    luaL_Stream *stream = luaL_checkudata(L, 1, LUA_FILEHANDLE);
    luaL_argcheck(L, stream->f && stream->closef, 1, "expected an open file");
    file = stream->f;
  }
  unsigned char block[65536], digest[32];
  for (;;) {
    size_t n = file ? fread(block, 1, sizeof(block), file) : min(sizeof(block), size - offset);
    const unsigned char *chunk = file ? block : (const unsigned char *)input + offset;
    if (file && ferror(file)) return luaL_error(L, "Context read failed");
    offset += n;
    if (offset > 32u * 1024 * 1024)
      return luaL_error(L, r->general ? "XML exceeds 32 MiB" : "Context exceeds 32 MiB");
    if (mbedtls_sha256_update(&r->hash, chunk, n)) return luaL_error(L, "SHA-256 read failed");
    if (r->parser && XML_Parse(r->parser, (const char *)chunk, (int)n, n == 0) != XML_STATUS_OK)
      return luaL_error(L, "XML line %d: %s", (int)XML_GetCurrentLineNumber64(r->parser),
                        r->error ? r->error : XML_ErrorString(XML_GetErrorCode(r->parser)));
    if (!n) break;
    if (file && lua_getiuservalue(L, 3, 1) == LUA_TFUNCTION)
      lua_callk(L, 0, 0, (lua_KContext)offset, parse_blocks);
    else if (file) lua_pop(L, 1);
  }
  if (mbedtls_sha256_finish(&r->hash, digest)) return luaL_error(L, "SHA-256 finish failed");
  lua_pushlstring(L, (const char *)digest, sizeof(digest));
  lua_pushvalue(L, 4);
  return 3;
}

/* Lua: xml_parse(input, hash_only, general, progress) reads XML in 64 KiB blocks.
 * @param L lua_State* String or open file, digest-only flag, general-mode flag and optional file progress function.
 * @return int result Root table or nil, binary digest and list of encoded leaves.
 * @effect May call the supplied progress function between chunks of a borrowed file.
 * @ownership The caller closes the file. The close slot owns all other resources.
 * @error Raises on I/O failure, oversized data, invalid XML or allocation failure.
 */
static int l_xml_parse(lua_State *L)
{
  int only_hash = lua_toboolean(L, 2);
  int general = lua_toboolean(L, 3);
  lua_settop(L, 4);
  lua_remove(L, 3);
  luaL_checkstack(L, 32, "XML nesting");
  document_reader *r = lua_newuserdatauv(L, sizeof(*r), 1);
  lua_insert(L, 3);
  lua_setiuservalue(L, 3, 1);
  memset(r, 0, sizeof(*r));
  r->L = L;
  r->general = general;
  mbedtls_sha256_init(&r->hash);
  /* @metatable yaca.xml.reader Native parser lifetime for one parse operation.
   * @field __close function Frees the parser, hash and scratch memory on return or error.
   */
  if (luaL_newmetatable(L, "yaca.xml.reader")) {
    lua_pushcfunction(L, close_document);
    lua_setfield(L, -2, "__close");
  }
  /* @metatable yaca.xml.reader Bind the resource guard to the reader at stack slot three.
   * @field __close function Closes the Expat parser and scratch buffers on any Lua exit.
   */
  lua_setmetatable(L, 3);
  lua_toclose(L, 3);
  lua_newtable(L);
  if (!only_hash) {
    r->parser = XML_ParserCreate(general ? NULL : "UTF-8");
    if (!r->parser) return luaL_error(L, "cannot allocate Expat parser");
    XML_SetUserData(r->parser, r);
    XML_SetElementHandler(r->parser, start_element, end_element);
    XML_SetCharacterDataHandler(r->parser, characters);
    XML_SetStartDoctypeDeclHandler(r->parser, doctype);
    if (!general) {
      XML_SetProcessingInstructionHandler(r->parser, instruction);
      XML_SetXmlDeclHandler(r->parser, declaration);
    }
  } else lua_pushnil(L);
  if (mbedtls_sha256_starts(&r->hash, 0)) return luaL_error(L, "SHA-256 init failed");
  return parse_blocks(L, LUA_OK, 0);
}

/* Escape one already UTF-8-validated leaf without a pattern call for every byte.
 * @param L lua_State* Valid UTF-8 text at stack index one. The caller checks UTF-8 before entry.
 * @return int result One string on success or nil if this field needs the binary carrier.
 * @error Raises on excessive expansion or allocation failure. No partial value leaves this call.
 * @ownership The unmodified input and any newly allocated result are managed by Lua.
 */
static int l_xml_text(lua_State *L)
{
  static const char *const entities[128] = {
    ['&'] = "&amp;", ['<'] = "&lt;", ['>'] = "&gt;", ['"'] = "&quot;", ['\''] = "&apos;", ['\r'] = "&#13;"
  };
  const size_t limit = 32u * 1024u * 1024u;
  size_t length;
  const unsigned char *source = (const unsigned char *)luaL_checklstring(L, 1, &length);
  if (length > limit) return luaL_error(L, "Context exceeds 32 MiB");
  size_t needed = length;
  for (size_t i = 0; i < length; ++i) {
    unsigned c = source[i];
    if ((c < 32 && c != '\r' && c != '\n' && c != '\t') ||
        (c == 0xef && i + 2 < length && source[i + 1] == 0xbf && source[i + 2] >= 0xbe)) {
      lua_pushnil(L);
      return 1;
    }
    if (c < 128 && entities[c]) needed += strlen(entities[c]) - 1;
  }
  if (needed == length) {
    lua_pushvalue(L, 1);
    return 1;
  }
  if (needed > limit) return luaL_error(L, "Context exceeds 32 MiB");
  luaL_Buffer buffer;
  char *out = luaL_buffinitsize(L, &buffer, needed);
  for (size_t i = 0; i < length; ++i) {
    unsigned c = source[i];
    if (c >= 128 || !entities[c]) *out++ = (char)c;
    else {
      const char *s = entities[c];
      while (*s) *out++ = *s++;
    }
  }
  luaL_pushresultsize(&buffer, needed);
  return 1;
}

/* Bound the exact element count of a generated Context before any file replacement.
 * @param L lua_State* Complete UTF-8 document or dense array of complete lines with escaped leaves.
 * @return int result True when the strict reader can retain this number of elements, and the number counted. Counting
 *         ends one above the limit.
 * @error Raises on a non-string leaf.
 */
static int l_xml_fits(lua_State *L)
{
  size_t length;
  unsigned count = 0;
  int array = lua_istable(L, 1);
  size_t lines = array ? lua_rawlen(L, 1) : 1;
  for (size_t i = 1; i <= lines && count <= CONTEXT_NODES; ++i) {
    if (array) lua_rawgeti(L, 1, (lua_Integer)i);
    const char *p = luaL_checklstring(L, array ? -1 : 1, &length), *end = p + length;
    while (p < end && (p = memchr(p, '<', (size_t)(end - p))) != NULL) {
      ++p;
      if (p < end && *p != '/' && *p != '?' && ++count > CONTEXT_NODES) break;
    }
    if (array) lua_pop(L, 1);
  }
  lua_pushboolean(L, count <= CONTEXT_NODES);
  lua_pushinteger(L, (lua_Integer)count);
  return 2;
}

/* Register the Expat reader and XML text encoder in the portable native library.
 * @param L lua_State* Stack ending in the module table.
 * @return void result No return value.
 * @effect Adds parsing, escaping and the matching Context budgets to the table.
 */
void yaca_open_xml(lua_State *L)
{
  lua_pushinteger(L, ARGUMENT_NODES);
  lua_setfield(L, -2, "xml_argument_nodes");
  lua_pushinteger(L, CONTEXT_NODES);
  lua_setfield(L, -2, "xml_nodes");
  lua_pushcfunction(L, l_xml_fits);
  lua_setfield(L, -2, "xml_fits");
  lua_pushcfunction(L, l_xml_parse);
  lua_setfield(L, -2, "xml_parse");
  lua_pushcfunction(L, l_xml_text);
  lua_setfield(L, -2, "xml_text");
}
