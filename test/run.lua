--[[
Author: WaterRun
Date: 2026-12-09
File: run.lua
Description: Unit tests for the pure-Lua parts of yaca and the file-system native functions. Run with the 32-bit interpreter the build produces: build\host\lua.exe test\run.lua
]]

package.path = "src/?.lua;" .. package.path

local passed, failed = 0, 0
local failures = {}

-- Run one named test and record the outcome.
--@param name string Test name.
--@param body function Test body; raising an error fails the test.
--@return nil No return value.
--@effect Updates the counters and prints failures.
local function test(name, body)
    local ok, err = pcall(body)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        failures[#failures + 1] = name .. ": " .. tostring(err)
    end
end

-- Assert that two values are equal.
--@param actual any Observed value.
--@param expected any Expected value.
--@param label string|nil Context for the failure message.
--@return nil No return value.
--@error Raises when the values differ.
local function equal(actual, expected, label)
    if actual ~= expected then
        error(string.format("%s: expected %q, got %q", label or "value", tostring(expected), tostring(actual)), 2)
    end
end

local json = require("yaca.json")
local util = require("yaca.util")
local ini = require("yaca.ini")
local http = require("yaca.http")
local openai = require("yaca.providers.openai")
local anthropic = require("yaca.providers.anthropic")
local permission = require("yaca.agent.permission")
local markdown = require("yaca.ui.markdown")
local compact = require("yaca.agent.compact")
local prompt = require("yaca.agent.prompt")
local native = require("yaca.native")
local tools = require("yaca.agent.tools")
local sessions = require("yaca.sessions")
local fsx = require("yaca.fsx")

-- JSON round trip, escapes and explicit empty containers.
--@param none No arguments.
--@return nil No return value.
test("json", function()
    local text = json.encode({ a = json.array(), b = json.object(), c = "x\"\n\1", d = 1.5, e = { 1, 2 } })
    equal(text, '{"a":[],"b":{},"c":"x\\"\\n\\u0001","d":1.5,"e":[1,2]}', "encode")
    local value = json.decode('{"s":"\\u4e2d\\ud83d\\ude00","n":-12,"f":3.25e2,"t":true,"z":null,"a":[1,{"k":[]}]}')
    equal(value.s, "中😀", "unicode")
    equal(value.n, -12, "integer")
    equal(value.f, 325.0, "float")
    equal(value.z, json.null, "null")
    equal(json.encode(value.a[2].k), "[]", "decoded empty array keeps its type")
    local bad, err = json.decode("{1:2}")
    equal(bad, nil, "malformed")
    assert(err and err:find("expected key"), "error message")
end)

-- Path helpers handle Windows separators, dot segments and containment.
--@param none No arguments.
--@return nil No return value.
test("paths", function()
    equal(util.canonical("C:\\a\\b\\..\\c\\.\\d\\"), "C:\\a\\c\\d", "canonical")
    equal(util.join("C:\\work", "src/main.lua"), "C:\\work\\src\\main.lua", "join")
    equal(util.join("C:\\work", "D:\\x"), "D:\\x", "join absolute")
    assert(util.is_within("c:\\Work\\A", "C:\\work"), "within (case-insensitive)")
    assert(not util.is_within("C:\\workshop", "C:\\work"), "prefix is not containment")
    equal(util.dirname("C:\\a"), "C:\\", "dirname of root child")
    equal(util.basename("C:\\a\\b.txt"), "b.txt", "basename")
    assert(("readme.md"):find(util.glob_pattern("*.MD")), "glob")
end)

-- Text helpers never split UTF-8 sequences.
--@param none No arguments.
--@return nil No return value.
test("text", function()
    local cut, truncated = util.truncate("中文abc", 4)
    equal(cut, "中", "truncate keeps whole characters")
    assert(truncated, "truncate flag")
    assert(utf8.len(util.clip_middle(string.rep("中", 5000), 1000)), "clip keeps UTF-8 valid")
    equal(util.valid_utf8("a\255b"), "a\239\191\189b", "repair")
    equal(#util.lines("a\nb\n"), 2, "lines")
end)

-- INI parsing keeps unknown keys and order.
--@param none No arguments.
--@return nil No return value.
test("ini", function()
    local document = ini.parse("\239\187\191; c\r\n[Model]\r\nName = gpt\r\nExtra=1\r\n[Other]\r\nK = v\r\n")
    equal(ini.get(document, "Model", "Name"), "gpt", "get")
    ini.set(document, "Model", "Name", "new")
    ini.set(document, "Agent", "Permission", "readonly")
    local text = ini.serialize(document)
    assert(text:find("Name = new\r\nExtra = 1", 1, true), "order kept")
    assert(text:find("[Other]\r\nK = v", 1, true), "unknown section kept")
    assert(text:find("[Agent]\r\nPermission = readonly", 1, true), "new section appended")
end)

-- URL and proxy parsing.
--@param none No arguments.
--@return nil No return value.
test("url", function()
    local parts = http.parse_url("https://api.example.com/v1/chat/completions?x=1")
    equal(parts.host, "api.example.com")
    equal(parts.port, 443)
    equal(parts.path, "/v1/chat/completions?x=1")
    parts = http.parse_url("http://127.0.0.1:11434")
    equal(parts.port, 11434)
    equal(parts.path, "/")
    assert(not http.parse_url("ftp://x"), "ftp refused")
    local proxy = http.parse_proxy("127.0.0.1:7890")
    equal(proxy.port, 7890)
    equal(http.parse_proxy(""), nil, "empty proxy")
end)

-- The SSE parser handles events split across arbitrary chunks.
--@param none No arguments.
--@return nil No return value.
test("sse", function()
    local events = {}
    -- Collect parsed events.
    --@param name string Event name.
    --@param data string Event data.
    --@return nil No return value.
    local feed = http.sse_parser(function(name, data)
        events[#events + 1] = name .. "=" .. data
    end)
    local stream = ": comment\r\nevent: a\r\ndata: one\r\ndata: two\r\n\r\ndata: [DONE]\n\n"
    for index = 1, #stream, 3 do feed(stream:sub(index, index + 2)) end
    equal(#events, 2, "event count")
    equal(events[1], "a=one\ntwo", "multi-line data")
    equal(events[2], "message=[DONE]", "default name")
end)

-- OpenAI streaming folds text and indexed tool call fragments.
--@param none No arguments.
--@return nil No return value.
test("openai stream", function()
    local state, seen = openai.new_state(), {}
    -- Record live deltas.
    --@param delta table Live delta.
    --@return nil No return value.
    local function emit(delta) seen[#seen + 1] = delta.type end
    openai.feed(state, "message", '{"choices":[{"delta":{"content":"Hi"}}]}', emit)
    openai.feed(state, "message", '{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"read","arguments":"{\\"pa"}}]}}]}', emit)
    openai.feed(state, "message", '{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"th\\":\\"a\\"}"}}]},"finish_reason":"tool_calls"}]}', emit)
    openai.feed(state, "message", '{"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":5}}', emit)
    openai.feed(state, "message", "[DONE]", emit)
    local reply = openai.finish(state)
    equal(reply.text, "Hi")
    equal(reply.stop_reason, "tool_use")
    equal(reply.tool_calls[1].name, "read")
    equal(reply.tool_calls[1].arguments, '{"path":"a"}')
    equal(reply.usage.input, 10)
    local request = openai.build({ name = "m", endpoint = "https://x/v1", api_key = "k" }, "sys",
        { { role = "user", content = "q" }, { role = "assistant", content = "", tool_calls = reply.tool_calls },
          { role = "tool", tool_call_id = "c1", content = "r" } }, tools.definitions(false))
    local body = json.decode(request.body)
    equal(body.messages[1].role, "system")
    equal(body.messages[3].content, json.null, "empty assistant content is null")
    equal(body.messages[4].tool_call_id, "c1")
    equal(body.tools[1].type, "function")
end)

-- Anthropic streaming and turn merging.
--@param none No arguments.
--@return nil No return value.
test("anthropic stream", function()
    local state = anthropic.new_state()
    -- Ignore live deltas.
    --@param delta table Live delta.
    --@return nil No return value.
    local function emit(delta) end
    anthropic.feed(state, "message_start", '{"type":"message_start","message":{"usage":{"input_tokens":7}}}', emit)
    anthropic.feed(state, "content_block_start", '{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}', emit)
    anthropic.feed(state, "content_block_delta", '{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Ok"}}', emit)
    anthropic.feed(state, "content_block_start", '{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t1","name":"exec","input":{}}}', emit)
    anthropic.feed(state, "content_block_delta", '{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"command\\":"}}', emit)
    anthropic.feed(state, "content_block_delta", '{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"\\"ver\\"}"}}', emit)
    anthropic.feed(state, "message_delta", '{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":3}}', emit)
    local reply = anthropic.finish(state)
    equal(reply.text, "Ok")
    equal(reply.tool_calls[1].arguments, '{"command":"ver"}')
    equal(reply.usage.input, 7)
    local err = anthropic.feed(anthropic.new_state(), "error", '{"type":"error","error":{"message":"overloaded"}}', emit)
    equal(err, "overloaded")
    local request = anthropic.build({ name = "m", endpoint = "https://x", api_key = "k" }, "sys", {
        { role = "user", content = "q" },
        { role = "assistant", content = "Ok", tool_calls = reply.tool_calls },
        { role = "tool", tool_call_id = "t1", content = "a" },
        { role = "tool", tool_call_id = "t2", content = "" },
        { role = "user", content = "next" },
    }, {})
    local body = json.decode(request.body)
    equal(#body.messages, 3, "tool results and the next user text merge into one user turn")
    equal(body.messages[3].content[1].type, "tool_result")
    equal(body.messages[3].content[3].type, "text")
    equal(body.messages[2].content[2].input.command, "ver")
    equal(body.max_tokens, 8192, "default max tokens")
end)

-- Permission decisions for each profile and location.
--@param none No arguments.
--@return nil No return value.
test("permission", function()
    local ws = "C:\\work"
    equal(permission.decide("standard", "read", { "C:\\work\\a" }, ws, {}), "allow")
    equal(permission.decide("standard", "read", { "C:\\other" }, ws, {}), "ask")
    equal(permission.decide("standard", "write", { "C:\\work\\a" }, ws, {}), "ask")
    equal(permission.decide("standard", "write", { "C:\\work\\a" }, ws, { write = true }), "allow")
    equal(permission.decide("standard", "write", { "C:\\other" }, ws, { write = true }), "ask")
    equal(permission.decide("readonly", "exec", { "C:\\work" }, ws, { exec = true }), "deny")
    for _, key in ipairs({ "read_outside", "outside", "write", "exec" }) do assert(permission.REASONS[key], key) end
end)

-- Markdown rendering produces styled segments.
--@param none No arguments.
--@return nil No return value.
test("markdown", function()
    local segments = markdown.render("# Title\n- **bold** and `code`\n```\nx = 1\n```\n")
    local text = {}
    for _, segment in ipairs(segments) do text[#text + 1] = segment.text end
    local joined = table.concat(text)
    assert(joined:find("Title\n", 1, true), "heading")
    assert(joined:find("\226\128\162 bold and code\n", 1, true), "bullet with inline styles")
    assert(joined:find("x = 1\n", 1, true), "code line")
    equal(segments[1].style.bold, true, "heading is bold")
end)

-- Compaction triggers by estimated size.
--@param none No arguments.
--@return nil No return value.
test("compact", function()
    local session = { messages = { { role = "user", content = string.rep("x", 3000) }, { role = "assistant", content = "y" }, { role = "user", content = "z" } } }
    assert(compact.needed(session, 1200, 0), "large conversation triggers")
    assert(not compact.needed(session, 100000, 0), "small conversation does not")
end)

-- Windows release names.
--@param none No arguments.
--@return nil No return value.
test("windows names", function()
    equal(prompt.windows_name({ major = 5, minor = 1, build = 2600, server = false }), "Windows XP")
    equal(prompt.windows_name({ major = 6, minor = 0, build = 6003, server = true }), "Windows Server 2008")
    equal(prompt.windows_name({ major = 10, minor = 0, build = 22631, server = false }), "Windows 11")
end)

local scratch = util.join(native.fs_full_path("build"), "test-scratch")

-- File tools against a real scratch folder.
--@param none No arguments.
--@return nil No return value.
test("file tools", function()
    fsx.mkdirs(scratch)
    local context = { workspace = util.canonical(scratch) }
    -- Report that the test is never cancelled.
    --@param none No arguments.
    --@return boolean Always false.
    context.cancelled = function() return false end
    local text, failed = tools.write.run(context, { path = "目录\\a.txt", content = "one\ntwo\n" })
    assert(not failed, text)
    text, failed = tools.edit.run(context, { path = "目录\\a.txt", old = "two", new = "2" })
    assert(not failed, text)
    text = tools.read.run(context, { path = "目录\\a.txt" })
    assert(text:find("     2  2", 1, true), text)
    text, failed = tools.edit.run(context, { path = "目录\\a.txt", old = "missing", new = "x" })
    assert(failed, "edit reports missing text")
    native.fs_write(util.join(scratch, "crlf.txt"), "a\r\nb\r\n")
    tools.edit.run(context, { path = "crlf.txt", old = "a\nb", new = "c\nd" })
    equal(native.fs_read(util.join(scratch, "crlf.txt")), "c\r\nd\r\n", "CRLF preserved")
    text, failed = tools.delete.run(context, { path = "." })
    assert(failed, "workspace delete refused")
    text = tools.list.run(context, { depth = 2 })
    assert(text:find("a.txt", 1, true), text)
end)

-- Sessions round-trip through their JSON file, and list() reads titles from the head.
--@param none No arguments.
--@return nil No return value.
test("sessions", function()
    local data = util.join(scratch, "data")
    fsx.mkdirs(util.join(data, "sessions"))
    local session = sessions.new("C:\\work")
    session.title = "检查 \"磁盘\""
    session.messages = { { role = "user", content = "hi" }, { role = "assistant", content = "", tool_calls = { { id = "1", name = "list", arguments = "{}" } } } }
    assert(sessions.save(data, session))
    local loaded = sessions.load(data, session.id)
    equal(loaded.title, session.title, "title")
    equal(loaded.messages[2].tool_calls[1].name, "list", "tool calls")
    local list = sessions.list(data)
    equal(list[1].title, session.title, "listed title")
    equal(list[1].workspace, "C:\\work", "listed workspace")
end)

print(string.format("tests: %d passed, %d failed", passed, failed))
for _, line in ipairs(failures) do print("  FAIL " .. line) end
os.exit(failed == 0 and 0 or 1)
