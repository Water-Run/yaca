--[[
Author: WaterRun
Date: 2026-12-12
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
--@effect Updates the counters and stores failure messages for the final report.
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
local config = require("yaca.config")

-- JSON round trip, escapes and explicit empty containers.
--@param none No arguments.
--@return nil No return value.
--@error Raises for a mismatched JSON round trip or malformed input accepted without an error.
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
    for _, invalid in ipairs({ "01", "-00", "1.", "1e", "1-3", "[3e+]", "1e999", '"a\nb"', '"\\u+041"', '"\255"' }) do
        local decoded, reason = json.decode(invalid)
        equal(decoded, nil, "invalid JSON accepted")
        assert(type(reason) == "string" and reason ~= "", "missing JSON error")
    end
    equal(json.decode("-0.25E+2"), -25)
    assert(json.is_object(json.decode("{}")) and not json.is_object(json.decode("[]")))
    assert(not json.is_object(json.null))
end)

-- Path helpers handle Windows separators, dot segments and containment.
--@param none No arguments.
--@return nil No return value.
--@error Raises for inconsistent canonical paths, containment or displayed names.
test("paths", function()
    equal(util.canonical("C:\\a\\b\\..\\c\\.\\d\\"), "C:\\a\\c\\d", "canonical")
    equal(util.join("C:\\work", "src/main.lua"), "C:\\work\\src\\main.lua", "join")
    equal(util.join("C:\\work", "D:\\x"), "D:\\x", "join absolute")
    assert(util.is_within("c:\\Work\\A", "C:\\work"), "within (case-insensitive)")
    assert(not util.is_within("C:\\workshop", "C:\\work"), "prefix is not containment")
    equal(util.dirname("C:\\a"), "C:\\", "dirname of root child")
    equal(util.basename("C:\\a\\b.txt"), "b.txt", "basename")
    equal(tools.read.describe({ workspace = "C:\\" }, { path = "file.txt" }),
        "read file.txt", "display path below drive root")
    assert(("readme.md"):find(util.glob_pattern("*.MD")), "glob")
end)

-- Text helpers never split UTF-8 sequences.
--@param none No arguments.
--@return nil No return value.
--@error Raises if clipping splits UTF-8, exceeds its budget or returns the wrong lines.
test("text", function()
    local cut, truncated = util.truncate("中文abc", 4)
    equal(cut, "中", "truncate keeps whole characters")
    assert(truncated, "truncate flag")
    local long = string.rep("中", 5000)
    for _, limit in ipairs({ 0, 1, 28, 31, 1000, #long }) do
        local clipped = util.clip_middle(long, limit)
        assert(#clipped <= limit and utf8.len(clipped), "UTF-8 clip exceeds budget")
    end
    equal(util.valid_utf8("a\255b"), "a\239\191\189b", "repair")
    equal(#util.lines("a\nb\n"), 2, "lines")
end)

-- INI parsing keeps unknown keys and order.
--@param none No arguments.
--@return nil No return value.
--@error Raises if serialization loses a section, key or original order.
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
--@error Raises when endpoint or proxy parsing or the wire version differs from the contract.
test("url", function()
    local parts = http.parse_url("https://api.example.com/v1/chat/completions?x=1")
    equal(http.USER_AGENT, "yaca/" .. require("yaca.app").VERSION, "wire version")
    equal(parts.host, "api.example.com")
    equal(parts.port, 443)
    equal(parts.path, "/v1/chat/completions?x=1")
    parts = http.parse_url("http://127.0.0.1:11434")
    equal(parts.port, 11434)
    equal(parts.path, "/")
    equal(http.parse_url("http://[::1]:11434/path").host, "::1")
    for _, bad in ipairs({ "http://host:0", "http://host:65536", "http://host:bad",
        "https://[::1", "http://host/a b" }) do
        local value, err = http.parse_url(bad)
        assert(not value and err, "invalid endpoint accepted")
    end
    assert(not http.parse_url("ftp://x"), "ftp refused")
    local proxy = http.parse_proxy("127.0.0.1:7890")
    equal(proxy.port, 7890)
    equal(http.parse_proxy(""), nil, "empty proxy")
end)

-- The SSE parser handles events split across arbitrary chunks.
--@param none No arguments.
--@return nil No return value.
--@error Raises if fragmented events are lost, split or combined incorrectly.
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
--@error Raises if the Chat Completions request or reconstructed deltas differ.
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
--@error Raises if the Messages request, tool blocks or usage differ.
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

-- Both protocols discard interrupted calls even if the received arguments already parse.
--@param none No arguments.
--@return nil No return value.
--@error Raises if an incomplete stream produces an executable call.
test("interrupted model tool calls", function()
    local open = openai.new_state()
    open.calls[1] = { id = "a", name = "read", arguments = { "{}" } }
    local anth = anthropic.new_state()
    anth.blocks[1] = { type = "tool_use", id = "b", name = "read", json = { "{}" } }
    for _, case in ipairs({ { openai, open, "length" }, { anthropic, anth, "max_tokens" } }) do
        local adapter, state, limit = table.unpack(case)
        state.text[1] = "partial"
        local reply, err = adapter.finish(state)
        equal(reply, nil, "unexpected EOF")
        assert(err and err:find("complete", 1, true), "explicit stream failure")
        state.stop_reason = limit
        reply = assert(adapter.finish(state))
        equal(reply.stop_reason, "max_tokens")
        equal(reply.text, "partial")
        equal(#reply.tool_calls, 0, "incomplete tools discarded")
    end
end)

-- Reject ambiguous stream fragments and late provider refusals before dispatching any action.
--@param none No arguments.
--@return nil No return value.
--@error Raises if an incomplete call survives or a complete unfragmented input disappears.
test("streamed batch integrity", function()
    -- Ignore the tool announcement while checking the final decision.
    --@param delta table Streamed announcement.
    --@return nil No return value.
    local function ignore(delta) end
    local open = openai.new_state()
    local partial = '{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"a","function":{"name":"list"}}]}}]}'
    assert(not openai.feed(open, "message", partial, ignore))
    open.stop_reason = "tool_calls"
    assert(not openai.finish(open), "missing index zero")
    local conflict = partial:gsub('"id":"a"', '"id":"b"')
    assert(openai.feed(open, "message", conflict, ignore), "id changed midway")
    open = openai.new_state()
    assert(not openai.feed(open, "message", partial:gsub('"index":1', '"index":0'), ignore))
    open.stop_reason = "content_filter"
    assert(not openai.finish(open), "filtered action")
    local anth = anthropic.new_state()
    local block = '{"index":0,"content_block":{"type":"tool_use","name":"read","id":"r","input":{"path":"file"}}}'
    assert(not anthropic.feed(anth, "content_block_start", block, ignore))
    anth.stop_reason = "tool_use"
    equal(assert(anthropic.finish(anth)).tool_calls[1].arguments, '{"path":"file"}')
    anth.stop_reason = "refusal"
    assert(not anthropic.finish(anth), "refused action")
    assert(anthropic.feed(anth, "content_block_start", block, ignore), "duplicate block")
    assert(anthropic.feed(anthropic.new_state(), "content_block_delta",
        '{"index":0,"delta":{"type":"input_json_delta","partial_json":"{}"}}', ignore))
end)

-- Permission decisions for each profile and location.
--@param none No arguments.
--@return nil No return value.
--@error Raises when a permission profile or grant yields the wrong decision.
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
--@error Raises on wrong rendered text, list markers or heading styles.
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
--@error Raises when the compaction trigger disagrees with the tested context sizes.
test("compact", function()
    local session = { messages = { { role = "user", content = string.rep("x", 3000) }, { role = "assistant", content = "y" }, { role = "user", content = "z" } } }
    assert(compact.needed(session, 1200, 0), "large conversation triggers")
    assert(not compact.needed(session, 100000, 0), "small conversation does not")
end)

-- Preserve the entire active tool exchange when it alone exceeds the previous tail budget.
--@param none No arguments.
--@return nil No return value.
--@error Raises if summarization drops any part of the active exchange.
test("compact active exchange", function()
    local client = require("yaca.model")
    local original = client.complete
    local session = { last_input = 5000, messages = {
        { role = "user", content = "older question" }, { role = "assistant", content = "older answer" },
        { role = "user", content = "current question" }, { role = "assistant", content = "",
          tool_calls = { { id = "c1", name = "read", arguments = "{}" } } },
        { role = "tool", tool_call_id = "c1", content = string.rep("current result", 600) },
    } }
    local prior = session.messages
    -- Mimic a successful summarizer and verify the active tool exchange stays out of its input.
    --@param settings table Model settings (unused).
    --@param system string Summary instructions (unused).
    --@param messages table Single transcript request.
    --@return table Synthetic summary in the normal model reply format.
    --@error Raises if current tool results enter the summary request.
    client.complete = function(settings, system, messages)
        assert(messages[1].content:find("older answer", 1, true))
        assert(not messages[1].content:find("current result", 1, true))
        return { text = "earlier summary" }
    end
    local ok, compacted = pcall(compact.run, session, {}, 4096, {})
    client.complete = original
    assert(ok and compacted, tostring(compacted))
    equal(#session.messages, 5)
    equal(session.last_input, nil)
    for index = 3, 5 do equal(session.messages[index], prior[index]) end
end)

-- Windows release names.
--@param none No arguments.
--@return nil No return value.
--@error Raises when a Windows version tuple maps to the wrong name.
test("windows names", function()
    equal(prompt.windows_name({ major = 5, minor = 1, build = 2600, server = false }), "Windows XP")
    equal(prompt.windows_name({ major = 6, minor = 1, build = 7601, server = false }), "Windows 7")
    equal(prompt.windows_name({ major = 6, minor = 0, build = 6003, server = true }), "Windows Server 2008")
    equal(prompt.windows_name({ major = 10, minor = 0, build = 22631, server = false }), "Windows 11")
end)

local scratch = util.join(native.fs_full_path("build"), "test-scratch")

-- Check that recursive tools skip links and explicit linked paths request their own approval.
--@param none No arguments.
--@return nil No return value.
--@effect Temporarily substitutes a directory listing and attributes, restoring them before assertions.
--@error Raises if a linked entry is visited or a session grant authorizes a linked path silently.
test("linked workspace entries", function()
    local list, stat = native.fs_list, native.fs_stat
    local root = "C:\\sample"
    local linked = util.join(root, "link")
    -- Supply a shallow listing with one ordinary entry and two kinds of reparse points.
    --@param path string Directory being enumerated.
    --@return table Entries visible under the synthetic root.
    --@error Raises if the traversal attempts to enter a linked directory.
    native.fs_list = function(path)
        assert(path == root, "recursive traversal entered a reparse point")
        return { { name = "plain" }, { name = "link", dir = true, reparse = true },
            { name = "indirect", reparse = true } }
    end
    -- Mark the synthetic intermediate directory as a reparse point.
    --@param path string Absolute path being inspected.
    --@return table File attributes for permission evaluation.
    native.fs_stat = function(path) return { reparse = path == linked } end
    -- Verify traversal and the decision for an explicit path below the linked directory.
    --@param none No arguments.
    --@return nil No return value.
    --@error Raises on an unexpected visit or policy decision.
    local function inspect()
        -- Check each reported file and let the traversal continue.
        --@param path string Absolute file path.
        --@param entry table Entry returned by the synthetic listing.
        --@return nil Continue walking.
        --@error Raises if the walker yields an indirect file.
        local function visit(path, entry) equal(entry.name, "plain") end
        equal(fsx.walk(root, visit), 1)
        local path = util.join(linked, "file")
        local decision, reason = permission.decide("standard", "write", { path }, root, { write = true })
        equal(decision, "ask")
        equal(reason, "linked")
        equal(permission.decide("readonly", "write", { path }, root, {}), "deny")
        equal(permission.decide("readonly", "read", { path }, root, {}), "ask")
    end
    local ok, err = pcall(inspect)
    native.fs_list, native.fs_stat = list, stat
    assert(ok, err)
end)

-- Exercise invalid native arguments and ordinary startup failure without leaving a running child.
--@param none No arguments.
--@return nil No return value.
--@effect Creates a scratch directory and attempts to start an absent executable there.
--@error Raises if Win32 would receive a truncated path or a failed launch reports success.
test("native error contracts", function()
    assert(fsx.mkdirs(scratch))
    assert(not pcall(native.fs_stat, scratch .. "\0tail"))
    assert(not pcall(native.fs_rename, scratch, "\255"))
    assert(not pcall(native.proc_start, "cmd.exe", "\255"))
    local id, err = native.proc_start('"' .. util.join(scratch, "absent-program.exe") .. '"', scratch)
    assert(id == nil and type(err) == "string")
end)

-- Commit whole files without clobbering adjacent names or pretending a file is a directory.
--@param none No arguments.
--@return nil No return value.
--@effect Creates and replaces files in the test workspace.
--@error Raises if a write fails, changes its neighbor or treats a file as a directory.
test("file replacement", function()
    assert(fsx.mkdirs(scratch))
    local path = util.join(scratch, "replacement.txt")
    local sibling = path .. ".yaca-tmp"
    assert(native.fs_write(sibling, "keep"))
    assert(native.fs_write(path, "new"))
    equal(native.fs_read(path), "new")
    equal(native.fs_read(sibling), "keep", "adjacent file preserved")
    local made, err = fsx.mkdirs(path)
    assert(not made and err, "file cannot satisfy mkdirs")
end)

-- A failed configuration save must leave the caller's previously parsed INI document intact.
--@param none No arguments.
--@return nil No return value.
--@effect Creates test settings under the scratch directory and exercises a failing write.
--@error Raises if a failed settings write changes the previous document.
test("settings save failure", function()
    local directory = util.join(scratch, "settings-save")
    local settings = config.load(directory)
    settings.model = "original"
    assert(config.save(settings))
    settings.model, settings.path = "unsaved", directory
    local saved, err = config.save(settings)
    assert(not saved and err)
    equal(ini.get(settings.document, "Model", "Name"), "original")
    equal(config.load(directory).model, "original")
end)

-- Destroyed dialogs must release handlers before Win32 reuses their numeric control ids.
--@param none No arguments.
--@return nil No return value.
--@effect Creates and destroys hidden native windows.
--@error Raises if callbacks or queued notifications survive handle reuse.
test("dialog handler lifetime", function()
    local kit = require("yaca.ui.kit")
    native.ui_init()
    local owner = kit.create("window")
    local ok = pcall(native.ui_menu, owner, { { text = "Test", items = { { id = 987, text = false } } } })
    native.ui_menu(owner, { { text = "Test", items = { { id = 987, text = "Item" } } } })
    assert(not ok, "invalid menu specification accepted")
    local dialog = kit.create("dialog", owner)
    local button = kit.create("button", dialog)
    local clicks = 0
    -- Count deliveries to the control whose parent dialog will be destroyed.
    --@param event table UI event (unused).
    --@return nil No return value.
    local function clicked(event) clicks = clicks + 1 end
    kit.on(button, "click", clicked)
    kit.on(owner, "click", clicked)
    native.events_post("ui", button, "click")
    kit.destroy(dialog)
    local replacement = kit.create("dialog", owner)
    local next_button = kit.create("button", replacement)
    local stale = kit.dispatch({ id = next_button, type = "click" })
    local retained = kit.dispatch({ id = owner, type = "click" })
    kit.on(next_button, "click", clicked)
    -- Deliver clicks to their current controls, then quit after both queued notifications were processed.
    --@param event table Native event from the test's private windows or completion marker.
    --@return nil No return value.
    --@effect Dispatches UI callbacks and ends the test message loop on its completion marker.
    native.events_set_handler(function(event)
        if event.source == "ui" then kit.dispatch(event)
        elseif event.source == "qa" then native.ui_quit(0) end
    end)
    native.events_post("ui", next_button, "click")
    native.events_post("qa", 0, "finish")
    native.ui_run()
    kit.destroy(replacement)
    kit.destroy(owner)
    equal(next_button, button, "control id reused")
    assert(not stale and retained and clicks == 2, "retired dialog event or handler reached a replacement")
end)

-- Long-running tools must let pending Win32 timers run while they yield between batches.
--@param none No arguments.
--@return nil No return value.
--@effect Runs a bounded cooperative task through the native message loop.
--@error Raises if the cooperative task fails or starves a pending timer.
test("scheduler yields to Windows", function()
    local sched = require("yaca.sched")
    native.events_set_handler(sched.dispatch)
    local timer_ran, failure = false, nil
    -- Record delivery of a native timer scheduled before the first batch.
    --@param none No arguments.
    --@return nil No return value.
    local cancel = sched.after(1, function() timer_ran = true end)
    -- Yield between batches until Win32 delivers the separate timer.
    --@param none No arguments.
    --@return nil No return value.
    local function work()
        for _ = 1, 20 do
            sched.tick()
            if timer_ran then break end
        end
        native.ui_quit(0)
    end
    -- Leave the message loop so a coroutine failure is reported by the test runner.
    --@param err string Traceback from the scheduled task.
    --@return nil No return value.
    local function failed(err)
        failure = err
        native.ui_quit(1)
    end
    sched.spawn(work, failed)
    native.ui_run()
    cancel()
    assert(not failure and timer_ran, failure or "the timer was starved")
end)

-- File tools against a real scratch folder.
--@param none No arguments.
--@return nil No return value.
--@effect Creates and edits scratch files and reads them back.
--@error Raises if operations on the scratch files return incorrect content or results.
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

-- Read beyond the old prefix and across CRLF and multi-byte boundaries in a real Unicode file.
--@param none No arguments.
--@return nil No return value.
--@effect Writes a large log to the scratch folder and reads several pages from it.
--@error Raises for missing, duplicated or broken lines, a stale handle or an incorrect next offset.
test("paged log reader", function()
    local name = "大日志.txt"
    local path = util.join(scratch, name)
    local context = { workspace = scratch }
    -- Allow the log scan to proceed.
    --@param none No arguments.
    --@return boolean Always false.
    context.cancelled = function() return false end
    local prefix = "\239\187\191" .. string.rep("x", 65532) .. "\r"
    local split = "\n" .. string.rep("a", 65530) .. "\nxy中\r"
    local page = string.rep("long log line\r\n", 45000)
    assert(native.fs_write(path, prefix .. split .. page .. "目标\n\nlast"))
    local rows, failed = tools.read.run(context, { path = name, offset = 3, limit = 1 })
    assert(not failed and rows:find("     3  xy中\n[lines 3-3; continue with offset 4]", 1, true), rows)
    rows, failed = tools.read.run(context, { path = name, offset = 45004 })
    assert(not failed, rows)
    equal(rows, " 45004  目标\n 45005  \n 45006  last\n[end of file, 45006 lines]")
    rows, failed = tools.read.run(context, { path = name, offset = 45007 })
    assert(failed and rows:find("past the end"))
    -- Cancel before reading the second block.
    --@param none No arguments.
    --@return boolean Always true.
    context.cancelled = function() return true end
    rows, failed = tools.read.run(context, { path = name, offset = 45004 })
    assert(failed and rows:find("cancelled"))
    assert(native.fs_write(path, string.rep(string.rep("中", 900) .. "\n", 20)))
    rows, failed = tools.read.run(context, { path = name })
    assert(not failed and utf8.len(rows) and #rows <= tools.RESULT_LIMIT)
    assert(rows:find("[...]", 1, true) and rows:find("continue with offset 15", 1, true))
    assert(native.fs_write(path, "x\0binary"))
    rows, failed = tools.read.run(context, { path = name })
    assert(failed and rows:find("binary"))
    assert(native.fs_remove(path))
end)

-- Embedded Lua file helpers use the selected workspace while preserving native return values.
--@param none No arguments.
--@return nil No return value.
--@effect Writes the UTF-8 sample, a bounded-read fixture and a copy in the test workspace.
--@error Raises for incorrect relative paths, forwarding or error results.
test("lua workspace file helpers", function()
    local directory = util.join(scratch, "Lua 路径")
    assert(fsx.mkdirs(directory))
    assert(native.fs_write(util.join(directory, "sample.txt"), "payload"))
    local unicode_file = util.join(directory, "bounded.txt")
    assert(native.fs_write(unicode_file, "中文abc"))
    local prefix, truncated = fsx.read_text(unicode_file, 4)
    equal(prefix, "中", "do not convert a valid UTF-8 prefix to the ANSI code page")
    equal(truncated, true)
    local text, failed = tools.lua.run({ workspace = directory }, { code = [[
        local prefix, truncated = fs.read("sample.txt", 3)
        assert(prefix == "pay" and truncated)
        assert(fs.stat(workspace .. "/sample.txt").size == 7)
        local found = false
        for _, entry in ipairs(fs.list(".")) do
            if entry.name == "sample.txt" then found = true end
        end
        assert(found)
        assert(fs.write("副本.txt", prefix))
        local missing, message = fs.read("missing.txt")
        assert(missing == nil and type(message) == "string")
    ]] })
    assert(not failed, text)
    equal(native.fs_read(util.join(directory, "副本.txt")), "pay")
end)

-- Sessions round-trip through their JSON file, and list() reads titles from the head.
--@param none No arguments.
--@return nil No return value.
--@effect Creates the session directory and writes a conversation JSON file.
--@error Raises on a failed save, load or mismatch between stored and listed metadata.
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
    equal(loaded.messages[3].tool_call_id, "1")
    assert(loaded.messages[3].is_error and loaded.messages[3].content:find("Interrupted"))
    local list = sessions.list(data)
    equal(list[1].title, session.title, "listed title")
    equal(list[1].workspace, "C:\\work", "listed workspace")
end)

-- Reject malformed history and use the selected filename for imported sessions.
--@param none No arguments.
--@return nil No return value.
--@effect Creates temporary session fixtures inside the test workspace.
--@error Raises if corrupt history is accepted or an imported session is saved under another id.
test("session recovery", function()
    local data = util.join(scratch, "session-recovery")
    local folder = util.join(data, "sessions")
    assert(fsx.mkdirs(folder))
    local file = util.join(folder, "renamed.json")
    for _, invalid in ipairs({ 'null', '{"messages":null}', '{"messages":[false]}',
        '{"messages":[{"role":"assistant","tool_calls":[{}]}]}',
        '{"messages":[{"role":"tool","tool_call_id":"orphan"}]}' }) do
        assert(native.fs_write(file, invalid))
        local session, err = sessions.load(data, "renamed")
        assert(not session and err, "corrupt session must return an error")
    end
    assert(native.fs_write(file, '{"id":"former","messages":[{"role":"assistant","content":null,"tool_calls":{}}]}'))
    local session = assert(sessions.load(data, "renamed"))
    equal(session.id, "renamed")
    equal(session.messages[1].content, "")
    equal(session.usage.output, 0)
    assert(sessions.save(data, session))
    equal(native.fs_stat(util.join(folder, "former.json")), nil)
end)

assert(loadfile("test/agent_loop.lua"))(test, equal, scratch)

print(string.format("tests: %d passed, %d failed", passed, failed))
for _, line in ipairs(failures) do print("  FAIL " .. line) end
os.exit(failed == 0 and 0 or 1)
