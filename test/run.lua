--[[
Author: WaterRun
Date: 2026-12-14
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
    equal(permission.decide("standard", "read", { "C:\\other" }, ws, {}), "review")
    equal(permission.decide("standard", "write", { "C:\\work\\a" }, ws, {}), "review")
    equal(permission.decide("standard", "write", { "C:\\work\\a" }, ws, { write = true }), "review")
    equal(permission.decide("standard", "write", { "C:\\other" }, ws, { write = true }), "review")
    equal(permission.decide("readonly", "exec", { "C:\\work" }, ws, { exec = true }), "deny")
    equal(permission.decide("standard", "write", { "C:\\other" }, ws, {}, "delete"), "ask")
    equal(permission.decide("standard", "write", { "C:\\other" }, ws, {}, "rename"), "ask")
    for _, kind in ipairs({ "exec", "lua" }) do
        equal(permission.decide("standard", kind, {}, ws), "review")
        equal(permission.decide("user", kind, {}, ws, { Shell = "review" }), "review")
    end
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
    assert(joined:find("\226\128\162 bold and \194\160code\194\160\n", 1, true), "bullet with padded inline code")
    assert(joined:find("x = 1\n", 1, true), "code line")
    equal(segments[1].style.bold, true, "heading is bold")
end)

-- Verify nested Markdown and two different policies for color, using the same parser.
--@param none No arguments.
--@return nil No return value.
--@error Raises if formatting, task markers or neutral viewer colors are lost.
test("Markdown viewer and transcript", function()
    local sample = "***both*** ~~deleted~~ &copy; &#x4e2d;\n\n- [x] done\n- [ ] pending\n\n"
        .. "| Name | Value |\n|---|---:|\n| file | 10 |\n\n> quoted\n\n```log\n08:30:04 ERROR denied\n```"
    for _, plain in ipairs({ true, false }) do
        local parts = markdown.render(sample, plain)
        local nested, strike, error_mark, text = false, false, false, {}
        for _, part in ipairs(parts) do
            local style = part.style
            if plain then assert(not style.color and not style.back) end
            if part.text == "both" then nested = style.bold and style.italic end
            if part.text == "deleted" then strike = style.strike end
            for _, segment in ipairs(part.fence or {}) do
                if segment.text == "ERROR" then
                    error_mark = segment.style.bold and segment.style.color and segment.style.back
                end
            end
            text[#text + 1] = part.text
        end
        local joined = table.concat(text)
        assert(nested and strike and error_mark)
        assert(joined:find("© 中") and joined:find("[x] done", 1, true) and joined:find("file"))
    end
end)

-- Check labels and Windows byte-size units at each power-of-two boundary.
--@param none No arguments.
--@return nil No return value.
--@error Raises for a missing size or duplicate priority.
test("conversation metadata and delivery order", function()
    local kit = require("yaca.ui.kit")
    for i, unit in ipairs({ "B", "KB", "MB", "GB", "TB" }) do
        local row = kit.session_row({ title = "chat", workspace = "C:\\long folder", updated = 1800000000,
            size = 1024 ^ (i - 1) }, true)
        assert(row:find(" " .. unit, 1, true), row)
    end
    equal(table.concat(config.order("insert,queue,guide"), ","), "insert,queue,guide")
    for _, value in ipairs({ "queue,queue,insert", "foo", ",", "insert,guide,queue,guide" }) do
        equal(table.concat(config.order(value), ","), "guide,insert,queue")
    end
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
    equal(session.facts, prior)
    session.usage, session.created = { input = 5, output = 8 }, os.time()
    local xml = require("yaca.context")
    local record = xml.decode(xml.encode(session, "Task", 2, session.created))
    equal(record.facts[1].content, "older question")
    assert(record.messages[1].summary and record.messages[1].content:find("earlier summary"))
    equal(record.facts[5], record.messages[5])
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

-- Keep directory limits independent of old test runs and concurrent instances.
local scratch = util.join(native.fs_full_path("build"), "test-scratch-" .. util.hex(native.random_bytes(6)))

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
        equal(decision, "review")
        equal(reason, "linked")
        equal(permission.decide("readonly", "write", { path }, root, {}), "deny")
        equal(permission.decide("readonly", "read", { path }, root, {}), "deny")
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

-- The temporary SSH server keeps its port and user in [SSHServer] only after first use and never stores a password.
--@param none No arguments.
--@return nil No return value.
--@effect Creates and rewrites a configuration under the scratch directory.
--@error Raises if the section appears early, loses a value or contains a password.
test("ssh server settings", function()
    local directory = util.join(scratch, "sshd-settings")
    local settings = config.load(directory)
    equal(settings.sshd_port, 2222, "default port")
    equal(settings.sshd_user, "", "default user")
    assert(not ini.get(settings.document, "SSHServer", "Port"), "section written before use")
    assert(config.change(settings, { sshd_port = 2345, sshd_user = "Admin" }))
    local loaded = config.load(directory)
    equal(loaded.sshd_port, 2345)
    equal(loaded.sshd_user, "Admin")
    assert(not loaded.source:find("Password", 1, true), "password key written")
    local edited, count = loaded.source:gsub("Port = 2345", "Port = 70000")
    equal(count, 1, "port line")
    assert(native.fs_write(loaded.path, edited))
    equal(config.load(directory).sshd_port, 2222, "out-of-range port")
end)

-- Compare literal text after streamed formatting, append, recolor, Unicode truncation and fallback.
--@param none Uses an invisible RichEdit from this test process.
--@return nil No return value.
--@effect Creates a temporary document without using the clipboard or opening a file.
--@error Raises if text becomes markup, UTF-16 boundaries drift or rejected input changes the view.
test("rich fragment text integrity", function()
    native.ui_init()
    local owner = native.ui_create("window", 0, {})
    local doc = native.ui_create("rich", owner, { chat = true })
    native.ui_move(doc, 0, 0, 620, 400)
    local runs = {
        { text = "测试😀\n", style = { bold = true, color = { 0x990044, 0xFF6699 } } },
        { text = "π\tשלום\n", style = { italic = true, indent = 16 } },
        { text = [[{\rtf1\ansi\par\bin3 abc}\file]], style = { mono = true } },
        { text = "\n\nPlain €", style = { underline = true, strike = true } },
    }
    local sample = runs[1].text .. runs[2].text .. runs[3].text .. runs[4].text
    native.ui_chat(doc, "begin")
    native.ui_rich_append(doc, "prefix\n", {})
    assert(native.ui_rich_runs(doc, runs))
    local boundary = native.ui_rich_length(doc)
    assert(not native.ui_rich_runs(doc, { { text = "discard\0tail" } }))
    assert(native.ui_rich_runs(doc, runs))
    native.ui_chat(doc, "end")
    equal(util.lf(native.ui_text(doc)), "prefix\n" .. sample .. sample)
    native.ui_theme(true, false, 100, false)
    native.ui_rich_truncate(doc, boundary)
    native.ui_theme(false, false, 100, false)
    equal(util.lf(native.ui_text(doc)), "prefix\n" .. sample)
    native.ui_destroy(owner)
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

-- The SQLite module creates, fills and queries a workspace database, and a default connection never writes.
--@param none No arguments.
--@return nil No return value.
--@effect Creates a database with a Unicode name in a test workspace.
--@error Raises when a query result, parameter binding or the read-only refusal is wrong.
test("lua sqlite library", function()
    local directory = util.join(scratch, "SQLite 库")
    assert(fsx.mkdirs(directory))
    local text, failed = tools.lua.run({ workspace = directory }, { code = [==[
        local sqlite = require("sqlite")
        assert(sqlite.version:match("^3%.53%."), sqlite.version)
        local missing, message = sqlite.open("missing.db")
        assert(missing == nil and message:find("missing.db", 1, true), message)
        local db = assert(sqlite.open("数据.db", "rw"))
        db:exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, score REAL, data BLOB); -- schema\nCREATE INDEX t_name ON t(name);")
        assert(db:exec("INSERT INTO t (name, score) VALUES (?, ?)", 'a,"b"', 1.5) == 1)
        assert(db:last_insert_rowid() == 1)
        local insert = db:prepare("INSERT INTO t (name, score, data) VALUES (:name, :score, :data)")
        db:exec("BEGIN")
        for i = 1, 3 do assert(insert:exec({ name = "n" .. i, score = i, data = "x\0y" }) == 1) end
        db:exec("COMMIT")
        insert:close()
        assert(db:value("SELECT count(*) FROM t") == 4)
        assert(db:value("SELECT name FROM t WHERE id = ?", 1) == 'a,"b"')
        assert(math.type(db:value("SELECT id FROM t WHERE id = 3")) == "integer")
        assert(math.type(db:value("SELECT score FROM t WHERE id = 3")) == "float")
        local names = {}
        for row in db:rows("SELECT id, name, data FROM t WHERE score >= ? ORDER BY id", 1) do
            names[#names + 1] = row.name .. (row.data and #row.data or 0)
        end
        assert(table.concat(names, " ") == 'a,"b"0 n13 n23 n33', table.concat(names, " "))
        for _ in db:rows("SELECT name FROM t") do break end
        assert(db:exec("UPDATE t SET score = score + 1 WHERE id > ?", 1) == 3 and db:changes() == 3)
        assert(db:value("SELECT typeof(data) FROM t WHERE id = 2") == "blob")
        assert(db:value("SELECT NULL") == nil and db:value("SELECT 1 WHERE 0") == nil)
        assert(not pcall(db.exec, db, "SELECT ?", 1, 2))
        assert(not pcall(db.rows, db, "SELECT 1; SELECT 2"))
        db:close()
        assert(not pcall(db.value, db, "SELECT 1"))
        local ro <close> = assert(sqlite.open("数据.db"))
        assert(ro:value("SELECT sum(score) FROM t") == 10.5)
        local ok, err = pcall(ro.exec, ro, "INSERT INTO t (name) VALUES ('x')")
        assert(not ok and err:find("readonly"), err)
        assert(not pcall(ro.exec, ro, "VACUUM INTO 'copy.db'"))
        assert(not pcall(ro.exec, ro, "ATTACH 'other.db' AS other"))
        assert(not fs.stat("copy.db") and not fs.stat("other.db"))
        assert(ro:value("SELECT count(*) FROM t") == 4)
        local memory = assert(sqlite.open())
        memory:exec("CREATE TABLE k (v)")
        assert(memory:value("SELECT sqrt(16)") == 4.0)
        print("sqlite OK")
    ]==] })
    assert(not failed and text:find("sqlite OK", 1, true), text)
end)

-- LPeg, re, CSV, dates, dumps, XML and Base64 behave as described to the model.
--@param none No arguments.
--@return nil No return value.
--@effect Writes one XML file in the test workspace.
--@error Raises when a match, round trip, timestamp, dump or parse result differs.
test("lua pattern and data libraries", function()
    local text, failed = tools.lua.run({ workspace = scratch }, { code = [==[
        local lpeg, re = require("lpeg"), require("re")
        local digits = lpeg.C(lpeg.R("09") ^ 1)
        local items = lpeg.Ct(digits * ("," * digits) ^ 0):match("10,20,30")
        assert(#items == 3 and items[3] == "30")
        assert(re.match("key = value", "{%w+} %s* '=' %s* %w+") == "key")
        assert(re.find("abc123", "[0-9]+") == 4)
        assert(re.gsub("a1b22", "[0-9]+", "#") == "a#b#")
        local key, value = re.compile("{[a-z]+} '=' {[0-9]+}"):match("x=42")
        assert(key == "x" and value == "42")
        assert(not pcall(require, "lpeg.so"))

        local csv = require("csv")
        local rows = { { "name", "note" }, { "a,b", 'say "hi"' }, { "multi\nline", "" }, { "" } }
        local encoded = csv.format(rows)
        assert(encoded == 'name,note\r\n"a,b","say ""hi"""\r\n"multi\nline",\r\n""\r\n', encoded)
        local back = csv.parse(encoded)
        assert(#back == 4 and back[2][1] == "a,b" and back[2][2] == 'say "hi"')
        assert(back[3][1] == "multi\nline" and back[3][2] == "" and #back[4] == 1 and back[4][1] == "")
        local records, names = csv.parse('\239\187\191id;city\r\n1;"Lyon; FR"\n\n2;Oslo', { sep = ";", header = true })
        assert(#records == 2 and records[1].city == "Lyon; FR" and records[2].id == "2" and names[2] == "city")
        assert(csv.format(records, { sep = ";", header = names }) == 'id;city\r\n1;"Lyon; FR"\r\n2;Oslo\r\n')
        assert(#csv.parse("a\tb\n", "\t")[1] == 2 and not pcall(csv.parse, '"open'))

        local date = require("date")
        local t = assert(date.parse("2026-12-14 08:30:00"))
        assert(t == 1797237000 and math.type(t) == "integer", t)
        for _, other in ipairs({ "2026-12-14T08:30:00Z", "2026-12-14T16:30:00+08:00", "14/Dec/2026:16:30:00 +0800",
            "[14/Dec/2026:08:30:00 +0000]", "Mon, 14 Dec 2026 08:30:00 GMT", "2026/12/14 03:30:00 -0500" }) do
            assert(date.parse(other) == t, other)
        end
        assert(date.parse("2026-12-14 08:30:00.25") == t + 0.25)
        assert(date.diff("2026-12-15 00:00:00", "2026-12-14 23:59:30") == 30)
        assert(date.diff("2024-03-01", "2024-02-28") == 2 * 86400)
        assert(date.format(t) == "2026-12-14 08:30:00" and date.format(t, "%d/%m/%Y") == "14/12/2026")
        assert(date.parse("2026-02-30") == nil and date.parse("yesterday") == nil)
        assert(not pcall(date.diff, "nope", 0))

        local dump = require("dump")
        local sample = { 1, "two", { x = 1 }, name = "n", ["key with space"] = true, nested = { deep = { deeper = { {} } } } }
        sample.self = sample
        local shown = dump(sample, { depth = 3 })
        assert(shown == '{\n  1,\n  "two",\n  { x = 1 },\n  ["key with space"] = true,\n  name = "n",\n'
            .. '  nested = {\n    deep = {\n      deeper = {...},\n    },\n  },\n  self = <cycle>,\n}', shown)
        assert(dump({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, { items = 3 }) == "{\n  1,\n  2,\n  3,\n  -- 7 more\n}")
        assert(dump(string.rep("a", 300), { text = 4 }) == '"aaaa"..(300 bytes)' and dump("a\nb") == '"a\\nb"')

        local xml, base64 = require("xml"), require("base64")
        local root = xml.parse('<?xml version="1.0" encoding="ISO-8859-1"?><?style x?><log level="2"><e id="1">caf\233</e>text<e id="2"/><b>bold</b></log>')
        assert(root.name == "log" and root.attrs.level == "2" and root.children[2] == "text")
        local entries = xml.all(root, "e")
        assert(#entries == 2 and entries[1].value == "café" and entries[2].attrs.id == "2" and #xml.all(root) == 3)
        assert(not pcall(xml.parse, '<!DOCTYPE x [<!ENTITY a "b">]><x>&a;</x>'))
        assert(fs.write("doc.xml", "\239\187\191<a><b>1</b><b>2</b></a>"))
        assert(#xml.all(xml.read("doc.xml"), "b") == 2)
        assert(base64.encode("中文\0") == "5Lit5paHAA==" and base64.decode("5Lit\r\n5paHAA==") == "中文\0")
        print("data OK")
    ]==] })
    assert(not failed and text:find("data OK", 1, true), text)
end)

-- Sessions round-trip through the XML mirror, and list() reads titles from the head.
--@param none No arguments.
--@return nil No return value.
--@effect Creates the session directory and writes a conversation XML file.
--@error Raises on a failed save, load or mismatch between stored and listed metadata.
test("sessions", function()
    local data = util.join(scratch, "data")
    fsx.mkdirs(util.join(data, "CONTEXT"))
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

-- Verify the native leaf encoder against every byte and the serialized form used by older releases.
--@param none Uses a binary alphabet and valid Unicode boundaries.
--@return nil No return value.
--@error Rejects any byte change, incorrect XML carrier or changed entity spelling.
test("Context leaf encoding parity", function()
    local xml = require("yaca.xml")
    local entities = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&apos;", ["\r"] = "&#13;" }
    local values = { "", "中😀文\r\n第一行\t<内容>\"&'", utf8.char(0xFFFE), utf8.char(0xFFFF),
        utf8.char(0xFFFD, 0x10000, 0x10FFFF), "\237\160\128", string.rep("&'x\r\n", 65536) }
    for i = 0, 255 do values[#values + 1] = "a" .. string.char(i) .. "z" end
    for _, value in ipairs(values) do
        local leaf = xml.leaf("Content", value)
        if utf8.len(value) and not value:find("[%z\1-\8\11\12\14-\31]") and not value:find("\239\191[\190\191]") then
            assert(leaf == "<Content>" .. value:gsub("[&<>\"'\r]", entities) .. "</Content>")
        else
            assert(leaf:find('representation="base64"', 1, true))
        end
        local document = xml.parse("<YacaContext>" .. leaf .. "</YacaContext>")
        assert(xml.child(document, "Content").value == value)
    end
end)

-- Reject untrusted markup, bad addresses, stale writes, invalid references and damaged binary leaves.
--@param none No arguments.
--@return nil No return value.
--@effect Creates private Context generations and opens them from two independent windows.
--@error Raises on data loss, a stale publication, invalid address or accepted invalid XML.
test("Context validation and concurrency", function()
    local data = util.join(scratch, "xml-" .. util.hex(native.random_bytes(4)))
    assert(fsx.mkdirs(data))
    equal(sessions.mirror("C:\\"), "C")
    equal(sessions.stem('  中文:<文件>?*.Xml. '), "中文 文件")
    equal(sessions.stem(" . .  "), "")
    for _, reserved in ipairs({ "NuL", "PRN.log", "CON .bad", "COM1", "LPT²", "CONOUT$", "CLOCK$" }) do
        equal(sessions.stem(reserved), "_" .. reserved)
        assert(not sessions.location("C\\work\\" .. reserved))
    end
    local long = sessions.stem(("文😀"):rep(64))
    assert(#long <= 158 and utf8.len(long))
    local placeholder = sessions.new("C:\\work")
    placeholder.title = "Untitled Conversation [ABCDEF12]"
    placeholder.messages[1] = { role = "user", content = "Test" }
    assert(sessions.save(data, placeholder))
    local before, stable = placeholder.id, placeholder.hash
    placeholder.title = "恢复标题"
    assert(sessions.save(data, placeholder))
    assert(placeholder.id ~= before and not sessions.path(data, before))
    equal(sessions.load(data, placeholder.id).hash, stable)
    equal(placeholder.title, "恢复标题")
    assert(sessions.delete(data, placeholder.id))
    equal(sessions.hash("C\\work\\a"), "70D2A834D9B741A7")
    equal(sessions.mirror("\\\\server\\share\\日志"), "UNC\\server\\share\\日志")
    equal(sessions.location("UNC\\server\\share\\日志\\a"), "\\\\server\\share\\日志")
    for _, id in ipairs({ "..\\a", "C\\..\\a", "C\\NUL", "C\\a:b", "C\\a.", "C\\a/b", "UNC\\host\\task" }) do
        assert(not sessions.location(id), id)
    end
    local session = sessions.new("c:\\work")
    local data_text = "full <message> & '汉字'\0\r\n"
    session.messages = { { role = "user", content = data_text }, { role = "assistant", content = "a & <b>\r\n",
        tool_calls = { { id = "1", name = "read", arguments = '{"items":[1,true,false,null,{}],"path":"x"}' } } },
        { role = "tool", tool_call_id = "1", content = "ok", name = "read" } }
    assert(sessions.save(data, session))
    assert(sessions.save(data, session))
    assert(not session.id:find("Untitled Conversation", 1, true))
    equal(session.title, util.basename(session.id))
    equal(#sessions.list(data), 1)
    equal(session.generation, 2)
    local file = util.join(data, "CONTEXT\\" .. session.id .. ".xml")
    local bytes = native.fs_read(file)
    assert(bytes:find("<Key>path</Key><Text>x</Text>", 1, true) and not bytes:find('{"items"', 1, true))
    local a = assert(sessions.load(data, session.id))
    local b = assert(sessions.load(data, session.id))
    equal(a.messages[1].content, data_text)
    equal(a.messages[2].content, session.messages[2].content)
    equal(a.messages[2].tool_calls[1].arguments, session.messages[2].tool_calls[1].arguments)
    local original_hash = a.hash
    assert(sessions.save(data, a, "saved"))
    assert(not sessions.save(data, b))
    equal(sessions.load(data, a.id).title, "saved")
    equal(sessions.load(data, a.id).hash, original_hash)
    assert(not native.fs_stat(file))
    session = a
    file = assert(sessions.path(data, a.id))
    for _, invalid in ipairs({ "", "<!DOCTYPE x>", "<x>&unknown;</x>", "<x> &</x>",
        bytes:gsub('schemaVersion="1.0.0"', 'schemaVersion="2.0.0"'), bytes:gsub('digest="', 'digest="0'),
        bytes:gsub('seq="2"', 'seq="4"'), (bytes:gsub("<CallId>1", "<CallId>other")) }) do
        assert(native.fs_write(file, invalid))
        local result, reason = sessions.load(data, session.id)
        assert(not result and reason)
    end
    assert(sessions.delete(data, session.id))
    assert(not sessions.save(data, a))
    equal(#sessions.list(data), 0)
end)

-- Keep deep local and UNC workspaces usable when the mirrored data path exceeds MAX_PATH.
--@param none No arguments.
--@return nil No return value.
--@effect Writes an XML file below a long mirror in a disposable data folder.
--@error Raises when the long path or a Unicode name cannot be saved, found and reopened.
test("deep Context mirror", function()
    local data = util.join(scratch, "deep-" .. util.hex(native.random_bytes(4)))
    assert(fsx.mkdirs(data))
    local workspace = "\\\\server\\share\\" .. string.rep("2026-project\\", 16) .. "项目"
    local session = sessions.new(workspace)
    session.messages[1] = { role = "user", content = "deep" }
    assert(sessions.save(data, session))
    equal(sessions.list(data)[1].workspace, workspace)
    equal(assert(sessions.load(data, session.id)).messages[1].content, "deep")
    assert(sessions.delete(data, session.id))
end)

-- Refuse a terminal-era record without attempting to reinterpret its actions or settings.
--@param none No arguments.
--@return nil No return value.
--@error Raises if an unsupported schema is accepted.
test("reject obsolete context schema", function()
    local old = '<YacaContext schemaVersion="0.1.0" generation="1"><Header/></YacaContext>'
    assert(not pcall(require("yaca.context").decode, old))
end)

-- Exercise first launch, missing options and explicit archival without losing a valid sibling.
--@param none No arguments.
--@return nil No return value.
--@effect Creates a private data directory and archives test-only incompatible files.
--@error Raises if startup overwrites unfamiliar files, defaults are missing or a stale window wins.
test("portable directory recovery", function()
    local root = util.join(scratch, "startup-" .. util.hex(native.random_bytes(4)))
    assert(fsx.mkdirs(root))
    local other = util.join(root, "foreign.txt")
    assert(native.fs_write(other, "foreign"))
    local empty, error_text, names = config.load(root)
    assert(not empty and error_text and #names == 1)
    equal(#native.fs_list(root), 1)
    local archive = assert(config.archive(root, names))
    equal(native.fs_read(util.join(archive, "foreign.txt")), "foreign")
    local first = assert(config.load(root))
    assert(first.automatic and native.fs_stat(util.join(root, "CONTEXT")).dir)
    equal(ini.get(first.document, "Yaca", "Format"), "2")
    equal(ini.get(first.document, "Interface", "LightStart"), "07:15")
    local text = "; user comment\r\n[Model]\r\nName=chosen\r\nPrivate=kept\r\n"
    assert(native.fs_write(first.path, text))
    local second = assert(config.load(root))
    equal(second.model, "chosen")
    assert(second.source:find("; user comment", 1, true) and second.source:find("Private=kept", 1, true))
    equal(assert(config.load(root)).source, second.source)
    first.model = "stale"
    assert(not config.save(first))
    local old = "[Permission.Default]\r\nMode=old\r\n"
    assert(native.fs_write(first.path, old))
    local missing, reason, incompatible = config.load(root)
    assert(not missing and reason and #incompatible == 1)
    equal(native.fs_read(first.path), old)
    local backup = assert(config.archive(root, incompatible))
    equal(native.fs_read(util.join(backup, "config.ini")), old)
    assert(config.load(root))
    for _, invalid in ipairs({ "[Yaca]\r\nFormat=1", "[Model]\nName=a\nName=b", "bad", "\255" }) do
        assert(native.fs_write(first.path, invalid))
        assert(not config.load(root))
        equal(native.fs_read(first.path), invalid)
    end
end)

-- Verify the public release contract and check that update requests are anonymous.
--@param none No arguments.
--@return nil No return value.
--@effect Replaces the HTTP client for one scheduler tick and writes a scratch INI.
--@error Raises for a pre-release, incomplete asset, key disclosure, repeat timer or lexical comparison.
test("release checks", function()
    local updates = require("yaca.updates")
    assert(updates.newer("v1.10.0", "1.9.99"))
    for _, tag in ipairs({ "v1.0.0", "0.9.8", "v1.0.1-beta", "v1.00.1", "1.0.1+data", "2.0.0/dir" }) do
        assert(not updates.newer(tag, "1.0.0"))
    end
    local response = { status = 200, body = '{"tag_name":"v1.2.0","prerelease":false,"draft":false,'
        .. '"assets":[{"name":"yaca.exe","state":"uploaded","size":42}]}' }
    equal(updates.parse(response), "1.2.0")
    for _, body in ipairs({ "invalid", "null", response.body:gsub("false", "true"),
        (response.body:gsub("yaca.exe", "other.exe")) }) do
        assert(not updates.parse({ status = 200, body = body }))
    end
    local _, missing = updates.parse({ status = 404 })
    equal(missing, "update_empty")
    local root = util.join(scratch, "update-" .. util.hex(native.random_bytes(4)))
    local settings = assert(config.load(root))
    settings.api_key, settings.automatic = "never-send-this", false
    local state = { current = "1.0.0", settings = settings }
    -- Record each status notification without creating a native window.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Counts transitions from and to idle.
    state.changed = function() state.changes = (state.changes or 0) + 1 end
    updates.schedule(state)
    assert(not state.cancel)
    local old, request = http.request
    -- Capture a single request and supply a public release response.
    --@param options table HTTP options passed to the transport.
    --@return table Simulated public release.
    --@effect Records the request for verification.
    http.request = function(options) request = options return response end
    local ok, result = pcall(updates.check, state)
    http.request = old
    assert(ok and result and not state.busy and state.changes == 2)
    assert(request.url == updates.URL and request.method == "GET" and #request.headers == 1 and not request.body)
    equal(request.headers[1][1], "Accept")
    equal(settings.latest, "1.2.0")
    local fresh = assert(config.load(root))
    equal(fresh.latest, "")
    assert(not fresh.source:find("LastCheck", 1, true) and not fresh.source:find("Latest =", 1, true))
    settings.automatic = true
    updates.schedule(state)
    assert(state.cancel)
    updates.stop(state)
end)

-- Ensure long, consequential content is fully reviewable before granting permission.
--@param none No arguments.
--@return nil No return value.
--@error Raises if an approval loses its tail or fails to identify a global replacement.
test("full approval details", function()
    local context = { workspace = scratch }
    local text = string.rep("long line\n", 600) .. "last line"
    local write = tools.write.describe(context, { path = "a.txt", content = text })
    equal(write:sub(-#text), text)
    equal(tools.lua.describe(context, { code = text }), text)
    local edit = tools.edit.describe(context, { path = "a.txt", old = text, new = text .. "!", all = true })
    assert(edit:find("replace all", 1, true) and edit:find(text .. "\n+++ after\n" .. text .. "!", 1, true))
end)

-- Stress the tab viewport across narrow widths, overflow, closing and keyboard cycling.
--@param none No arguments.
--@return nil No return value.
--@error Raises on overlap, insufficient room for the active caption or a hidden active document.
test("tab strip overflow", function()
    local tabs = require("yaca.ui.tabs")
    for _, width in ipairs({ 520, 550, 720, 809, 810, 960, 1088, 1440, 1920 }) do
        local first = 1
        for count = 1, 35 do
            for selected = 1, count do
                local g = tabs.measure(width, count, selected, first)
                first = g.first
                assert(g.slots[selected] and g.plus + 38 <= g.actions)
                local right = 0
                for i = 1, count do
                    local slot = g.slots[i]
                    if slot then
                        assert(slot.x >= right and slot.width >= 74)
                        right = slot.x + slot.width
                    end
                end
                assert(right <= g.plus)
            end
        end
    end
end)

-- Keep navigation, welcome actions, text input and footer disjoint at supported sizes.
--@param none No arguments.
--@return nil No return value.
--@error Raises when a compact layout loses input or a visible example overlaps the editor.
test("adaptive conversation geometry", function()
    local layout = require("yaca.ui.layout")
    for _, width in ipairs({ 520, 689, 799, 800, 900, 960, 1060, 1920 }) do
        for _, height in ipairs({ 380, 410, 510, 528, 620, 720, 1080 }) do
            for _, setup in ipairs({ true, false }) do
                local g = layout.measure(width, height, setup)
                assert(g.left > 0 and g.right < width and g.width >= width - 40)
                assert(g.top > g.header and g.actions - g.top >= 50 and g.footer + 20 < height)
                assert(g.block_x >= g.left and g.block_x + g.block_width <= g.right)
                for _, rect in ipairs(g.tiles) do
                    local x, y, w, h = table.unpack(rect)
                    assert(x >= g.left and x + w <= g.right and y + h <= g.top)
                end
            end
        end
    end
end)

-- Reject values the INI loader would replace and accept explicit boundary values.
--@param none No arguments.
--@return nil No return value.
--@error Raises if invalid input would silently become a different saved value.
test("connection form numbers", function()
    for key, range in pairs(config.LIMITS) do
        equal(config.number(key, " " .. range[1] .. " "), range[1])
        equal(config.number(key, tostring(range[2])), range[2])
        for _, invalid in ipairs({ "", "-1", "0x10000", "1e4", "42.5", "abc", tostring(range[2] + 1) }) do
            equal(config.number(key, invalid), nil)
        end
    end
    equal(config.number("timeout", "9"), nil)
    equal(config.number("context_window", "4095"), nil)
end)

-- Match saved conversation titles and paths literally, retaining ids across filters.
--@param none No arguments.
--@return nil No return value.
--@error Raises if a query is treated as a pattern or a result loses its source identity.
test("history search", function()
    local list = {
        { id = "b", title = "磁盘 [1]", workspace = "D:\\Work\\Logs", updated = 1 },
        { id = "a", title = "Report", workspace = "C:\\项目", updated = 1 },
    }
    equal(sessions.filter(list, " [1] ")[1], list[1])
    equal(sessions.filter(list, "WORK\\logs")[1], list[1])
    equal(sessions.filter(list, "项目")[1], list[2])
    equal(#sessions.filter(list, "  "), 2)
    equal(#sessions.filter(list, ".*"), 0)
    assert(sessions.newer(list[1], list[2]))
    local row = require("yaca.ui.kit").session_row(list[1], false)
    assert(row:find("磁盘 [1]", 1, true) and row:find(list[1].workspace, 1, true))
end)

-- Verify local clock boundaries, invalid input and schedules crossing midnight.
--@param none No arguments.
--@return nil No return value.
--@error Raises if the default daylight interval or a forced palette changes at the wrong minute.
test("local appearance schedule", function()
    local colors = require("yaca.ui.appearance")
    local s = { theme = "time", light_start = colors.default_start, light_end = colors.default_end }
    for minute = 0, 1439 do equal(colors.dark(s, minute), minute < 435 or minute >= 1125) end
    s.light_start, s.light_end = colors.schedule(" 21:05 ", "6:15")
    equal(s.light_end, "06:15")
    for minute = 0, 1439 do equal(colors.dark(s, minute), minute >= 375 and minute < 1265) end
    for _, invalid in ipairs({ "", "07:6", "24:00", "23:60", "-1:00", "07:15x" }) do
        assert(not colors.minutes(invalid))
    end
    assert(not colors.schedule("07:15", "7:15"))
    s.theme = "light"
    assert(not colors.dark(s, 540))
    s.theme = "dark"
    assert(colors.dark(s, 1320))
end)

-- Check that settings remain available without a model and invalid schedules fall back together.
--@param none No arguments.
--@return nil No return value.
--@effect Writes a scratch INI and reads it back.
--@error Raises if appearance or animation options fail to round-trip.
test("portable appearance", function()
    local root = util.join(scratch, "clock")
    assert(fsx.mkdirs(root))
    assert(native.fs_write(util.join(root, "config.ini"), "[Interface]\r\nTheme=bad\r\nLightStart=oops\r\nLightEnd=05:00\r\n"))
    local settings = config.load(root)
    equal(settings.theme, "time")
    equal(settings.light_start, "07:15")
    equal(settings.light_end, "18:45")
    assert(settings.animate)
    settings.theme, settings.light_start, settings.light_end, settings.animate = "dark", "23:15", "04:30", false
    assert(config.save(settings))
    settings = config.load(root)
    assert(not settings.animate and settings.theme == "dark" and settings.light_end == "04:30")
end)

-- Check that expressions actually change and that inactive animations sleep between poses.
--@param none No arguments.
--@return nil No return value.
--@error Raises for a static pose, simultaneous blinks, or continuous idle frame requests.
test("orbital expressions", function()
    local motion = require("yaca.ui.motion")
    equal(motion.pose("welcome", 640, 0), 0.5)
    local _, blink, wink, gaze = motion.pose("idle", 360, 0)
    assert(blink == 1 and wink == 0 and gaze ~= 0)
    local _, _, moon = motion.pose("idle", 680, 0)
    equal(moon, 1)
    local _, _, _, _, closed = motion.pose("speaking", 0, 0)
    local _, _, _, _, opened = motion.pose("speaking", 140, 0)
    assert(closed == 0 and opened > 1)
    local _, _, _, _, _, _, delay = motion.pose("idle", 2000, 0)
    assert(delay > 5000)
end)

-- Check side-question command boundaries, quoting limits and isolation of tool parameters.
--@param none No arguments.
--@return nil No return value.
--@error Raises for a misclassified command, oversized context, or hidden argument disclosure.
test("btw scope", function()
    local btw = require("yaca.agent.btw")
    equal(btw.parse("  /BtW  Foo\nbar "), "Foo\nbar")
    equal(btw.parse("/btw"), "")
    equal(btw.parse("/btween"), nil)
    equal(btw.parse("ask /btw"), nil)
    local excerpt = btw.excerpt({
        { role = "user", content = string.rep("说明", 900) },
        { role = "assistant", content = "", tool_calls = { { arguments = "hidden" } } },
        { role = "tool", content = "pending", is_error = true },
        { role = "tool", content = "log" },
    }, "stream", 100)
    assert(#excerpt <= 100 and utf8.len(excerpt))
    assert(excerpt:find("log") and excerpt:find("stream") and not excerpt:find("hidden") and not excerpt:find("pending"))
end)

-- Verify that the active and lower-priority connection retain independent settings.
--@param none No arguments.
--@return nil No return value.
--@effect Creates a scratch portable INI, reorders two models and removes the old secondary key.
--@error Raises if ordering changes the default mode or if credentials follow the wrong model.
test("connection priority and deleted credentials", function()
    local root = util.join(scratch, "models-" .. util.hex(native.random_bytes(4)))
    local settings = assert(config.load(root))
    settings.mode_order = { "user", "readonly", "yolo", "standard" }
    settings.model, settings.api_key = "first", "key-one"
    settings.alternatives = { config.connection(settings) }
    settings.model, settings.api_key = "second", "key-two"
    assert(config.save(settings))
    local loaded = assert(config.load(root))
    equal(loaded.mode_order[1], "user")
    equal(loaded.default_mode, "standard")
    equal(loaded.model, "second")
    equal(loaded.alternatives[1].api_key, "key-one")
    loaded.alternatives = {}
    assert(config.save(loaded))
    local final = assert(config.load(root))
    assert(not final.source:find("key-one", 1, true))
    equal(#final.alternatives, 0)
    equal(final.api_key, "key-two")
end)

-- Check all five independent capability axes and filtered tool schemas.
--@param none No arguments.
--@return nil No return value.
--@effect Reads Windows token membership and saves a custom profile to scratch.
--@error Raises if a denied operation is advertised, or one side of a rename bypasses the other.
test("four permission modes", function()
    local admin = native.sys_admin()
    assert(admin == nil or type(admin) == "boolean")
    local rules = { Read = "allow", Write = "allow", Delete = "deny", Shell = "confirm", OutsideWorkspace = "deny" }
    local paths = { scratch }
    equal(permission.decide("user", "write", paths, scratch, rules, "rename"), "deny")
    equal(permission.decide("user", "write", paths, scratch, rules, "write"), "allow")
    equal(permission.decide("user", "write", paths, scratch, rules, "delete"), "deny")
    equal(permission.decide("user", "lua", paths, scratch, rules), "ask")
    equal(permission.decide("readonly", "read", { "C:\\outside" }, scratch), "deny")
    equal(permission.decide("yolo", "write", { "C:\\outside" }, scratch, nil, "delete"), "allow")
    equal(#tools.definitions("readonly", nil, tools.shells(true)), 3)
    equal(#tools.definitions("standard", nil, tools.shells(false)), 9)
    equal(#tools.definitions("standard", nil, { pwsh = "pwsh", powershell = "powershell" }), 11)
    local data = util.join(scratch, "modes-" .. util.hex(native.random_bytes(4)))
    local settings = assert(config.load(data))
    settings.user_rules, settings.user_prompt, settings.default_mode = rules, "a%0A\nb", "user"
    assert(config.save(settings))
    local loaded = assert(config.load(data))
    equal(loaded.user_prompt, settings.user_prompt)
    equal(loaded.permission, "user")
    equal(loaded.user_rules.Shell, "confirm")
    equal(loaded.user_rules.Delete, "deny")
end)

assert(loadfile("test/desktop.lua"))(test, equal, scratch)
assert(loadfile("test/document_tools.lua"))(test, equal, scratch)
assert(loadfile("test/protocol_cases.lua"))(test, equal)
assert(loadfile("test/agent_loop.lua"))(test, equal, scratch)

print(string.format("tests: %d passed, %d failed", passed, failed))
for _, line in ipairs(failures) do print("  FAIL " .. line) end
os.exit(failed == 0 and 0 or 1)
