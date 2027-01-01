--[[
Author: WaterRun
Date: 2027-01-01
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

-- Reject missing, blocked or contradictory desktop evidence even if a child returns zero.
--@param none Uses synthetic process results only.
--@return nil No return value.
--@error Propagates a mismatch between an observed result and the required status.
test("desktop regression verdicts", function()
    local classify = require("test.regression_result").classify
    equal(classify(0, false, "finished PASS", "finished PASS"), "PASS")
    equal(classify(1, false, "finished PASS", "finished PASS"), "FAIL")
    equal(classify(0, false, "other PASS", "finished PASS"), "FAIL")
    equal(classify(0, false, "SKIP pixels\nfinished PASS", "finished PASS"), "BLOCKED")
    equal(classify(1, false, "BLOCKED: no visible desktop", "finished PASS"), "BLOCKED")
    equal(classify(0, false, "  FAIL stale title\nfinished PASS", "finished PASS"), "FAIL")
    equal(classify(0, true, "finished PASS", "finished PASS"), "TIMEOUT")
end)

-- Repeat the text of tables that no longer change inside larger values.
--@param none Uses values with escaped text, arrays and nested objects.
--@return nil No return value.
--@effect Encodes values in memory only.
--@error Raises when frozen text differs from an ordinary encoding or a failed one leaves something behind.
test("json frozen text", function()
    local item = { role = "user", content = '第 1 轮 "x"\\\r\n\1', list = json.array({ 1, { k = json.array() } }) }
    local text = json.encode(item)
    equal(json.freeze(item), item)
    equal(json.encode(item), text)
    equal(json.encode({ a = { item, item }, b = item }), '{"a":[' .. text .. "," .. text .. '],"b":' .. text .. "}")
    -- For a script, numbers beside names or with gaps become names. The program's own tables have to be clean.
    equal(json.encode({ 7, 8, year = 9 }, true), '{"1":7,"2":8,"year":9}')
    equal(json.encode({ { [2025] = { [1.5] = "a" }, [2026] = json.array() } }, true), '[{"2025":{"1.5":"a"},"2026":[]}]')
    assert(not pcall(json.encode, { [true] = 1 }, true))
    assert(not pcall(json.encode, { 7, 8, year = 9 }))
    -- A copy is an ordinary table again.
    equal(json.encode({ role = item.role, content = "changed" }), '{"content":"changed","role":"user"}')
    local broken = { ("a"):rep(200), print }
    assert(not pcall(json.freeze, broken))
    broken[2] = nil
    equal(json.encode(broken), '["' .. ("a"):rep(200) .. '"]')
end)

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
    assert(err and err:find("expected a key"), "error message")
    for _, invalid in ipairs({ "01", "-00", "1.", "1e", "1-3", "[3e+]", "1e999", '"a\nb"', '"\\u+041"', '"\255"' }) do
        local decoded, reason = json.decode(invalid)
        equal(decoded, nil, "invalid JSON accepted")
        assert(type(reason) == "string" and reason ~= "", "missing JSON error")
    end
    equal(json.decode("-0.25E+2"), -25)
    equal(json.decode("\239\187\191 {\"a\":1}").a, 1, "byte order mark")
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
    assert(util.glob_match("readme.md", "*.md") and not util.glob_match("readme.md", "*.txt"), "glob")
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
    equal(util.valid_utf8("中\228\184\228\184\173\255"), "中" .. ("\239\191\189"):rep(2) .. "中\239\191\189", "cut character")
    equal(util.valid_utf8("\128"), "\239\191\189", "only a broken byte")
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
    equal(http.parse_proxy(" Direct ").direct, true)
    local named = http.parse_proxy("http://DOMAIN%5Cme:a:b@proxy.example:3128")
    assert(named.host == "proxy.example" and named.port == 3128 and named.auth == "RE9NQUlOXG1lOmE6Yg==", named.auth)
    for _, bad in ipairs({ "me@proxy:1", ":x@proxy:1", "http://127.0.0.1:78900", "https://proxy:1", "proxy:1/path", "socks5://proxy:1" }) do
        equal(http.parse_proxy(bad), false, bad)
    end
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

-- Retain original log rows locally while both protocols receive the same compact read result.
--@param none Uses a generated page with three runs, an anomaly and continuation metadata.
--@return nil No return value.
--@error Rejects changed files, missing lines, false matches on clipped rows or a stale cached result.
test("consecutive equal log lines in the model view", function()
    local history = require("yaca.agent.history")
    local repeated = string.rep("待检查", 7)
    local rows = { "File: sample.log" }
    for n = 81, 96 do
        local value = n == 87 and "exception" or n >= 93 and repeated .. " [...]" or repeated
        rows[#rows + 1] = ("%6d  %s"):format(n, value)
    end
    rows[#rows + 1] = "[lines 81-96; continue with offset 97]"
    local raw = table.concat(rows, "\n")
    local item = { role = "tool", name = "read", content = raw, tool_call_id = "r" }
    local view = history.model_text(item)
    equal(view, "File: sample.log\n[lines 81-86, 6 identical]  " .. repeated ..
        "\n    87  exception\n[lines 88-92, 5 identical]  " .. repeated .. "\n" .. table.concat(rows, "\n", 14))
    local model = { name = "fixture", endpoint = "https://example.invalid/v1", api_key = "" }
    local messages = { { role = "user", content = "check" },
        { role = "assistant", content = "", tool_calls = { { id = "r", name = "read", arguments = "{}" } } }, item }
    local one = json.decode(openai.build(model, "test", messages, {}).body)
    local two = json.decode(anthropic.build(model, "test", messages, {}).body)
    equal(one.messages[4].content, view)
    equal(two.messages[3].content[1].content, view)
    equal(item.content, raw)
    equal(compact.estimate({ item }), (#view + 16) // 3)
    item.is_error = true
    equal(history.model_text(item), raw)
    item.is_error, item.name = nil, "search"
    equal(history.model_text(item), raw)
    item.name, item.content = "read", raw:gsub("    87  exception", "    88  exception")
    equal(history.model_text(item), item.content)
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
    anthropic.feed(state, "content_block_stop", '{"type":"content_block_stop","index":0}', emit)
    anthropic.feed(state, "content_block_start", '{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t1","name":"exec","input":{}}}', emit)
    anthropic.feed(state, "content_block_delta", '{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"command\\":"}}', emit)
    anthropic.feed(state, "content_block_delta", '{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"\\"ver\\"}"}}', emit)
    anthropic.feed(state, "content_block_stop", '{"type":"content_block_stop","index":1}', emit)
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
    assert(not anthropic.feed(anth, "content_block_stop", '{"index":0}', ignore))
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
    for i, unit in ipairs({ "B", "KB", "MB", "GB", "TB" }) do
        local size = util.format_size(1024 ^ (i - 1))
        assert(size:find(" " .. unit .. "$"), size)
    end
    equal(table.concat(config.order("insert,queue,guide"), ","), "insert,queue,guide")
    for _, value in ipairs({ "queue,queue,insert", "foo", ",", "insert,guide,queue,guide" }) do
        equal(table.concat(config.order(value), ","), "guide,insert,queue")
    end
end)

-- Bound auxiliary replies before sending them and preserve the original model connection.
--@param none No arguments.
--@return nil No return value.
--@error Rejects an oversized question, an unclamped implicit Messages limit or changed preferences.
test("tool-free request budgets", function()
    local settings = { protocol = "anthropic", max_tokens = 0, context_window = 4096 }
    local space = compact.text_space(settings.context_window, "sample", { { role = "user", content = ("a"):rep(9000) } })
    assert(space > 0 and space < 1096)
    equal(compact.fit(settings, space).max_tokens, space)
    equal(settings.max_tokens, 0)
    settings.max_tokens = 300
    equal(compact.fit(settings, space).max_tokens, 300)
    local side = require("yaca.agent.btw")
    equal(side.space(settings, ("中"):rep(4096)), 0)
    assert(side.space(settings, "short") > 1024)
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
        { role = "tool", tool_call_id = "c1", name = "read", content = string.rep("current result", 600) },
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
    session.hash = "1234567890ABCDEF"
    local record = xml.decode(xml.encode(session, "Task", 2, session.created))
    equal(record.facts[1].content, "older question")
    assert(record.messages[1].summary and record.messages[1].content:find("earlier summary"))
    equal(record.facts[5], record.messages[5])
    equal(session.last_input, nil)
    -- The count survives a reopened file. A file written before it existed shows its one certain compaction.
    equal(session.compactions, 1)
    equal(record.compactions, 1)
    record.compactions, record.generation = 7, nil
    local again = xml.encode(record, "Task", 3, session.created)
    equal(xml.decode(again).compactions, 7)
    equal(xml.decode((again:gsub(' compactions="7"', ""))).compactions, 1)
    equal(xml.decode(xml.encode({ messages = { prior[1], prior[2] }, usage = session.usage, created = session.created,
        hash = session.hash }, "Task", 1, session.created)).compactions, 0)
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

-- Listings of a FAT drive, which come in the order of creation, look like those of NTFS.
--@param none No arguments.
--@return nil No return value.
--@error Rejects a wrong order, a needless change of an ordered list and a lost message.
test("order of a listing", function()
    local names = {}
    local entries, rest = fsx.ordered({ { name = "tool" }, { name = "a_b" }, { name = "B" }, { name = "aB" }, { name = "资料" } }, "kept")
    for index, entry in ipairs(entries) do names[index] = entry.name end
    equal(table.concat(names, " "), "aB a_b B tool 资料")
    equal(rest, "kept")
    local none, why = fsx.ordered(nil, "list: no access")
    assert(none == nil and why == "list: no access")
end)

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
    equal(ini.get(settings.document, "Connection.1", "Name"), "original")
    equal(config.load(directory).model, "original")
end)

-- A default that nobody chose must not outlive the version that wrote it.
--@param none No arguments.
--@return nil No return value.
--@effect Creates test settings under the scratch directory.
--@error Raises when the former default stays in force, a chosen limit is lost or a default is written into a new file.
test("step limit of older settings", function()
    local directory = util.join(scratch, "settings-steps")
    assert(fsx.mkdirs(directory))
    local path = util.join(directory, "config.ini")
    -- Load a file with one line for the limit, save it and read the line again.
    --@param line string Line of the Agent section, or an empty string.
    --@return integer Limit in force.
    --@return string|nil Value in the file after saving.
    --@effect Replaces the test settings.
    local function trip(line)
        assert(native.fs_write(path, "[Yaca]\r\nFormat=1\r\n[Agent]\r\n" .. line .. "\r\n"))
        local settings = assert(config.load(directory))
        assert(config.save(settings))
        return settings.max_steps, ini.get(assert(config.load(directory)).document, "Agent", "MaxSteps")
    end
    local limit, written = trip("MaxSteps=80")
    assert(limit == config.MAX_STEPS and written == tostring(config.MAX_STEPS), limit .. " " .. tostring(written))
    limit, written = trip("MaxSteps=120")
    assert(limit == 120 and written == "120")
    limit, written = trip("")
    assert(limit == config.MAX_STEPS and written == nil, tostring(written))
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
    -- Yield without a pause until Win32 delivers the separate timer.
    --@param none No arguments.
    --@return nil No return value.
    local function work()
        local start = native.now_ms()
        while not timer_ran and util.elapsed_ms(start, native.now_ms()) < 2000 do sched.tick() end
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

-- Long work must not wait for a Windows timer at every yield. Such a timer needs about 16 ms.
--@param none No arguments.
--@return nil No return value.
--@effect Runs two bounded tasks through the native message loop.
--@error Raises if yielding takes time of its own, an event has to wait for more than one yield or a task is left out.
test("yielding costs no time", function()
    local sched = require("yaca.sched")
    native.events_set_handler(sched.dispatch)
    local spent, seen, others, running, failure = nil, 0, 0, true, nil
    -- Count events posted by the measured task.
    --@param none The event carries nothing of interest.
    --@return nil No return value.
    --@effect Advances the counter.
    sched.on("probe", 1, function() seen = seen + 1 end)
    -- Leave the message loop so a coroutine failure is reported by the test runner.
    --@param err string Traceback from a scheduled task.
    --@return nil No return value.
    --@effect Ends the native loop.
    local function failed(err)
        failure = err
        native.ui_quit(1)
    end
    -- Yield a hundred times, each time with an event of its own on the way.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Records the time and ends the native loop.
    --@error Raises when the event of a round has not arrived by the next one.
    local function measured()
        local start = native.now_ms()
        for round = 1, 100 do
            native.events_post("probe", 1, "round")
            sched.tick()
            equal(seen, round)
        end
        spent, running = util.elapsed_ms(start, native.now_ms()), false
        native.ui_quit(0)
    end
    -- Compete for the same moments.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Counts its turns.
    local function competing()
        while running do
            others = others + 1
            sched.tick()
        end
    end
    sched.spawn(measured, failed)
    sched.spawn(competing, failed)
    native.ui_run()
    sched.off("probe", 1)
    assert(not failure, failure)
    assert(spent < 500, "one hundred yields took " .. spent .. " ms")
    assert(others >= 99, "the second task had only " .. others .. " turns")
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
    -- A folder with something in it stays, and what is in it is named.
    assert(native.fs_mkdir(util.join(context.workspace, "full")) and native.fs_mkdir(util.join(context.workspace, "full\\sub")))
    assert(native.fs_write(util.join(context.workspace, "full\\a.txt"), "x"))
    text, failed = tools.delete.run(context, { path = "full" })
    assert(failed and text:find("holds 2 entries: a.txt, sub\\. Delete these first", 1, true), text)
    for _, path in ipairs({ "full\\sub", "full\\a.txt", "full" }) do
        text, failed = tools.delete.run(context, { path = path })
        assert(not failed, text)
    end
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
    local size = util.format_size(native.fs_stat(path).size)
    assert(not failed and rows:find("     3  xy中\n[lines 3-3 of a file of " .. size .. "; continue with offset 4]", 1, true), rows)
    rows, failed = tools.read.run(context, { path = name, offset = 45004 })
    assert(not failed, rows)
    equal(rows, "File: 大日志.txt  (UTF-8 BOM, CRLF)\n 45004  目标\n 45005  \n 45006  last\n[end of file, 45006 lines]")
    rows, failed = tools.read.run(context, { path = name, offset = 45007 })
    assert(failed and rows:find("past the end"))
    -- Counted from the end: the last lines, a page before them, and more lines than there are.
    equal(tools.read.run(context, { path = name, offset = -3 }),
        "File: 大日志.txt  (UTF-8 BOM, CRLF)\n 45004  目标\n 45005  \n 45006  last\n[end of file, 45006 lines]")
    rows = tools.read.run(context, { path = name, offset = -4, limit = 2 })
    assert(rows:find("\n 45003  long log line\n 45004  目标\n[lines 45003-45004 of a file of " .. size .. "; continue with offset 45005]",
        1, true), rows)
    rows, failed = tools.read.run(context, { path = name, offset = -99999, limit = 1 })
    assert(not failed and rows:find("\n     1  xxx", 1, true) and rows:find("continue with offset 2", 1, true), rows)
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
    context.read_bytes = 320
    rows, failed = tools.read.run(context, { path = name })
    assert(not failed and #rows <= 320 and utf8.len(rows) and rows:find("continue with offset 2", 1, true))
    assert(rows:find("[...]", 1, true) and rows:find("中", 1, true))
    context.read_bytes = nil
    assert(native.fs_write(path, "x\0binary"))
    rows, failed = tools.read.run(context, { path = name })
    assert(failed and rows:find("binary"))
    -- Read several blocks again.
    --@param none No arguments.
    --@return boolean Always false.
    context.cancelled = function() return false end
    -- What a power failure leaves: a log with a gap over a block boundary, and a settings file of zero bytes only.
    local gap = ("\0"):rep(70000)
    assert(native.fs_write(path, "stopped here" .. gap .. "\r\n启动\r\n"))
    rows, failed = tools.read.run(context, { path = name })
    assert(not failed and rows:find("     1  stopped here\n     2  启动\n[end of file, 2 lines]\n[70000 zero bytes are left out", 1, true), rows)
    rows = tools.search.run(context, { path = name, query = "启动" })
    equal(rows, name .. ":2: 启动")
    assert(native.fs_write(path, gap))
    rows, failed = tools.read.run(context, { path = name })
    assert(not failed and rows:find("[70000 zero bytes are left out", 1, true), rows)
    assert(native.fs_write(path, assert(native.text_utf16("unsigned", true, false)):rep(9)))
    rows, failed = tools.read.run(context, { path = name })
    assert(failed and rows:find("binary"), rows)
    rows, failed = tools.read.run(context, { path = native.fs_exe_path() })
    assert(failed and rows:find("binary"), "accepted a program")
    assert(native.fs_remove(path))
end)

-- Pages far into a file come from the same lines as a plain reading of the whole text, whatever ends the lines.
--@param none Uses generated text with a fixed seed.
--@return nil No return value.
--@effect Writes a file of several blocks to the scratch folder and reads pages around its block boundaries.
--@error Raises for a shifted line number, a lost or additional line, or a wrong count of line ends.
test("pages far into a file", function()
    -- List what is known about a block.
    --@param block string Bytes.
    --@param after boolean|nil True when a CR came before them.
    --@return string Number of line ends, length up to the last one, and whether there is a byte above ASCII.
    local function breaks(block, after)
        local count, last, high = native.text_breaks(block, after)
        return count .. " " .. last .. " " .. tostring(high)
    end
    equal(breaks("a\r\nb\nc\rd"), "3 7 false")
    equal(breaks("\n\r\n\r", true), "2 3 false")
    equal(breaks("中\n文"), "1 4 true")
    equal(breaks(""), "0 0 false")
    math.randomseed(20261226)
    local parts, ends = {}, { "\n", "\r\n", "\r", "\n\n" }
    for index = 1, 30000 do parts[index] = ("x"):rep(math.random(0, 12)) .. index .. ends[math.random(#ends)] end
    local name = "mixed-ends.log"
    for _, final in ipairs({ "last", "\r\n", "\r" }) do
        local text = table.concat(parts) .. final
        assert(native.fs_write(util.join(scratch, name), text))
        local lines, number = util.lines(util.lf(text)), 0
        -- Let every page finish.
        --@param none No arguments.
        --@return boolean Always false.
        local function cancelled() return false end
        -- Look at a page beginning at a line and compare it with the plain reading.
        --@param offset integer First line, or a negative count from the end.
        --@param first integer The same line counted from the beginning.
        --@return nil No return value.
        --@error Raises on any difference.
        local function check(offset, first)
            local page = tools.read.run({ workspace = scratch, cancelled = cancelled },
                { path = name, offset = offset, limit = 3 })
            local rows = {}
            for at = first, math.min(first + 2, #lines) do rows[#rows + 1] = ("%6d  %s"):format(at, lines[at]) end
            assert(page:find(")\n" .. table.concat(rows, "\n") .. "\n[", 1, true), offset .. ": " .. page)
        end
        for at = 1, #text, 65536 do
            number = native.text_breaks(util.lf(text:sub(1, at)))
            for offset = math.max(1, number - 2), math.min(number + 2, #lines) do check(offset, offset) end
        end
        check(-1, #lines)
        check(-2, #lines - 1)
        check(#lines, #lines)
    end
    assert(native.fs_remove(util.join(scratch, name)))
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

-- Scripts pass the result of one function straight to the next. A second result must never pass for an option there,
-- and a forgotten require or an unchecked failure must not cost the model another attempt.
--@param none No arguments.
--@return nil No return value.
--@effect Creates small files in a test workspace.
--@error Raises when a natural combination fails, changes data silently or hides the reason of a failure.
test("lua results in further calls", function()
    local directory = util.join(scratch, "Lua 组合")
    assert(fsx.mkdirs(directory))
    -- Run a script in this workspace.
    --@param code string Lua source.
    --@return string Output or diagnostic.
    --@return boolean True on failure.
    local function run(code) return tools.lua.run({ workspace = directory }, { code = code }) end
    -- A count of regular expressions means nothing in a Lua pattern.
    local counted = run("print(('app-20261230.log'):match('(%d{8})'))")
    assert(counted:find("^nil\n%[A Lua pattern has no {n}: %%d{8} matches one character and then the text {8}%."), counted)
    equal((run("print(('app-20261230.log'):match('%d+'), ('%d{x}'):format(8)) -- %d{8}")), "20261230\t8{x}")
    equal((run("print(regex.match('app-20261230.log', '[0-9]{8}'))")), "20261230")
    -- The reason why a file could not be opened belongs to the error that follows from it.
    local unopened, bad = run("local f = io.open('new/x.txt', 'w') f:write('x')")
    assert(bad and unopened:find("[io.open returned nil: new/x.txt: ", 1, true), unopened)
    equal((run("local name = os.tmpname() local f = assert(io.open(name, 'w')) f:close() print(name:find('^%a:.+\\\\lua%x+%.tmp$'), os.remove(name))")), "1\ttrue")
    -- Many old programs in China write XML that names GB2312, others name UTF-16 and write something else.
    assert(fsx.mkdirs(directory))
    for name, encoding in pairs({ gb2312 = "GBK", GBK = "GBK", gb18030 = "GBK", big5 = "Big5", ["UTF-16"] = "ANSI", ["utf-16"] = "UTF-8", ["gb2312 "] = "UTF-8",
        ["utf-8"] = "UTF-8", ["unicode"] = "UTF-16 LE" }) do
        local document = '<?xml version="1.0" encoding="' .. util.trim(name) .. '" standalone="yes"?>\r\n<a k="中文"><b>文字</b></a>'
        if encoding == "UTF-16 LE" then document = document:gsub("unicode", "utf-16") end
        if encoding == "ANSI" and not require("yaca.text").encode("中文字", "ANSI") then goto continue end
        assert(native.fs_write(util.join(directory, "old.xml"), assert(require("yaca.text").encode(document, encoding))))
        for _, call in ipairs({ "xml.parse(fs.read('old.xml'))", "xml.read('old.xml')" }) do
            equal((run("local x = " .. call .. " print(x.name, x.attrs.k, xml.all(x, 'b')[1].value)")), "a\t中文\t文字", name .. " in " .. encoding .. " by " .. call)
        end
        ::continue::
    end
    assert(native.fs_remove(util.join(directory, "old.xml")))
    equal((run([[print(json.decode('{"a": 1,\n "b": [1,2,],}'))]])), "nil\ta comma stands before ], where a value is expected at byte 21, line 2")
    equal((run([[print(json.decode('{"a": 1,}'))]])), "nil\ta comma stands before }, where a key is expected at byte 9")
    -- So do a bar and a class written with a backslash.
    local bar = run("print(('level=warn'):match('error|warn'))")
    assert(bar:find("^nil\n%[A Lua pattern has no alternatives: error|warn matches only that text"), bar)
    local class = run([[print(('a 15'):find("\\\\d+"))]])
    assert(class:find("writes its classes with %, not with a backslash: %d+ instead of \\d+", 1, true), class)
    for _, quiet in ipairs({ "print(('a|b'):find('a|b', 1, true))", "print(('a|b'):match('[a|b]+'))", "print(('a|b|'):match('^(.-)|'))",
        "print(regex.match('x warn', 'error|warn'))", "print('error|warn') -- ('x'):match('error|warn')", "print((('| a | b |'):gsub('%s*|%s*', '|')))" }) do
        local text, failed = run(quiet)
        assert(not failed and not text:find("A Lua pattern", 1, true), quiet .. ": " .. text)
    end
    -- Lines cut at the line feed alone keep a carriage return and equal nothing.
    assert(fsx.mkdirs(directory) and native.fs_write(util.join(directory, "ends.txt"), "first\r\nsecond\r\n"))
    local cut = [[for line in fs.read('ends.txt'):gmatch('[^\n]+') do if line == 'second' then print('found') end end]]
    local ends = run(cut)
    assert(ends:find("ends.txt has CRLF line ends, so each line that this script takes with [^\\n] ends with \\r", 1, true), ends)
    equal((run((cut:gsub("%[%^\\n%]", "[^\\r\\n]")))), "found")
    assert(not run([[for line in fs.read('ends.txt'):gmatch('[^\n]+') do io.write(#line, ' ') end]]):find("CRLF", 1, true))
    assert(native.fs_remove(util.join(directory, "ends.txt")))
    local out, failed = run([==[
        fs.write("城市.csv", text.encode("编号,城市\r\n1,北京\r\n2,上海\r\n", "GBK"))
        assert(select("#", fs.read("城市.csv")) == 1 and select("#", text.decode(fs.read("城市.csv"))) == 1)
        assert(csv.parse(text.decode(fs.read("城市.csv")))[3][2] == "上海")
        assert(csv.parse(fs.read("城市.csv"))[2][1] == "1")
        local records, names = csv.parse(text.decode(fs.read("城市.csv")), { header = true })
        assert(records[1]["城市"] == "北京" and names[1] == "编号")
        assert(csv.format(csv.parse("b,a\r\n1,2\r\n", { header = true })) == "b,a\r\n1,2\r\n")
        assert(csv.format(records, names) == "编号,城市\r\n1,北京\r\n2,上海\r\n")
        assert(csv.format({ "x", "y" }) == "x\r\ny\r\n" and not pcall(csv.format, records))
        assert(csv.format({ { 1, "北京" }, { 2 } }, { header = names }) == "编号,城市\r\n1,北京\r\n2,\r\n")
        records, names = csv.parse("1,x\n2,y", { header = { "id", "kind" } })
        assert(#records == 2 and records[2].kind == "y" and names[1] == "id")
        assert(csv.parse(("a;b"):gsub(";", ","))[1][2] == "b")
        local lines = {}
        for line in io.lines("城市.csv") do table.insert(lines, text.decode(line)) end
        assert(#lines == 3 and lines[2]:find("北京", 1, true))

        -- A limit gives the beginning and says that there is more, also inside a character.
        local head, more = fs.read("城市.csv", 6)
        assert(#head == 6 and more == true and text.decode(fs.read("城市.csv", 6)) == "编号,")
        assert(text.decode(head) == "编号,\u{FFFD}" and text.eol(text.decode(fs.read("城市.csv"))) == "crlf")
        assert(text.detect(fs.read("城市.csv")) == text.detect(text.encode("中文", "GBK")) and text.detect("abc") == "UTF-8")

        -- gsub also returns a count, which must not turn into a request for a new file.
        assert(fs.write("note.txt", "one two one"))
        assert(fs.write("note.txt", fs.read("note.txt"):gsub("one", "1")) and fs.read("note.txt") == "1 two 1")
        assert(fs.write("page.txt", text.encode("é", "cp1252")) and fs.write("page.txt", text.encode("à", "cp1252")))
        assert(fs.read("page.txt") == "\224")
        local none, why = text.encode("中", "cp1252")
        assert(none == nil and why:find("cp1252", 1, true) and select(2, text.encode("é", "Big5")) ~= nil)
        assert(json.decode(fs.write("a.json", json.encode({ x = 1 })) and fs.read("a.json")).x == 1)
        local digests = {}
        table.insert(digests, hash.file("note.txt"))
        assert(digests[1] == hash.sha256("1 two 1"))
        assert(archive.zip("a.zip", { "note.txt" }) == 1)
        head, more = archive.read("a.zip", "note.txt", 5)
        assert(head == "1 two" and more == true and select("#", archive.read("a.zip", "note.txt", 7)) == 1)

        -- An entry serves as its name, and the list as an iterator.
        local seen = {}
        for name, entry in fs.list(".") do seen[#seen + 1] = name .. "=" .. entry.size end
        table.sort(seen)
        assert(#seen == 5 and table.concat(seen, " "):find("note.txt=7", 1, true), table.concat(seen, " "))
        for entry in fs.list(".") do assert(entry.name and entry.size > 0) end
        for _, file in ipairs(fs.list(".")) do
            if file:match("%.csv$") then assert(fs.read(file) == fs.read("./" .. file) and tostring(file) == "城市.csv") end
        end
        local one = fs.stat("note.txt")
        assert(one.name == "note.txt" and one.size == 7 and not one.dir and one.stamp == nil and fs.list(".")[1].stamp == nil)
        assert(json.decode(json.encode(fs.list(".")))[1].name)
        -- An entry leads to its file from any folder, and never to one of the same name elsewhere.
        assert(fs.write("子目录/note.txt", "inner"))
        for name, entry in fs.list("子目录/") do
            assert(fs.read(name) == "inner" and entry.path == "子目录\\note.txt" and fs.read(entry.path) == "inner")
            assert(fs.stat(entry).size == 5 and hash.file(entry) == hash.sha256("inner") and "子目录/" .. entry == "子目录/note.txt")
        end
        assert(fs.write("子目录/深/层.txt", "x") and fs.stat("子目录/深").dir and not fs.write("note.txt/x.txt", "x"))
        -- io and os take entries too. Anything that names no file is an error and never stands for the workspace.
        for _, entry in ipairs(fs.list("子目录/深")) do
            local file = assert(io.open(entry))
            assert(file:read("a") == "x" and file:close())
            for line in io.lines(entry) do assert(line == "x") end
            assert(os.rename(entry, "子目录/深/新.txt") and not fs.stat("子目录/深/层.txt"))
        end
        for _, entry in ipairs(fs.list("子目录/深")) do assert(os.remove(entry) and #fs.list("子目录/深") == 0) end
        for _, wrong in ipairs({ {}, "", 5, false }) do
            assert(not pcall(os.remove, wrong) and not pcall(os.rename, wrong, "x") and not pcall(os.rename, "note.txt", wrong))
            assert(not pcall(io.open, wrong) and not pcall(fs.write, wrong, "x") and not pcall(hash.file, wrong))
        end
        assert(not pcall(os.remove) and not pcall(os.rename, "note.txt") and not pcall(io.open))
        assert(#fs.list() == #fs.list(".") and #fs.list("") == #fs.list(".") and not pcall(fs.read, ""))
        assert(one.path == "note.txt" and fs.list(".")[1].path == fs.list(".")[1].name and fs.stat("子目录").dir)
        local sorted = fs.list(".")
        table.sort(sorted)
        assert(sorted[1].name < sorted[2].name)
        -- Everything below a folder counts for it, and the largest entry comes first.
        assert(fs.write("子目录/深/更深/大.bin", ("x"):rep(5000)) and fs.write("子目录/深/小.txt", "abc"))
        local used = fs.usage(".")
        local top = used[1]
        assert(top.name == "子目录" and top.dir and top.size == 5008 and top.files == 3 and top.unreadable == 0, top.size)
        assert(used[2].size >= used[3].size and used[2].files == 1 and used.unreadable == 0)
        for key, entry in pairs(used) do assert(math.type(key) == "integer" and entry.path, key) end
        local sum = 0
        for _, entry in ipairs(used) do sum = sum + entry.size end
        assert(sum == used.size and #used == #fs.list(".") and fs.usage(top)[1].path == "子目录\\深" and fs.usage(top).files == 3)
        local missing, reason = fs.usage("nowhere")
        assert(missing == nil and reason:find("^nowhere: "), reason)

        -- Code can be loaded and checked, with the names of the script itself.
        shared = 5
        assert(load("return shared + 1")() == 6 and _G.shared == 5)
        assert(fs.write("bad.lua", "local x = = 1") and fs.write("good.lua", "\239\187\191local a = ... return a, shared"))
        local chunk, problem = loadfile("bad.lua")
        assert(chunk == nil and problem:find("bad.lua:1:", 1, true), problem)
        assert(loadfile("good.lua")(7) == 7 and select(2, dofile("good.lua")) == 5)
        assert(not pcall(dofile, "bad.lua") and unknown_name == nil)

        print(fmt.table(csv.parse("b,a\r\n1,x\r\n", { header = true })))
        print(fmt.table({ { size = 5, name = "n" } }))
        print(fmt.table({ "one", "two" }))
    ]==])
    assert(not failed, out)
    equal(out, "b  a\n-  -\n1  x\nname  size\n----  ----\nn        5\none\ntwo")
    -- What a function reported before the script went on without a value.
    for code, reason in pairs({
        ['local s = fs.read("missing.txt")\nprint(#s)'] = "[fs.read returned nil: missing.txt: ",
        ['for _, e in ipairs(fs.list("nowhere")) do print(e.name) end'] = "[fs.list returned nil: nowhere: ",
        ['local s = archive.read("a.zip", "none.txt")\nprint(s:len())'] = "[archive.read returned nil: archive: no member named none.txt]",
        ['fs.write("x.txt", text.encode("中", "cp1252"))'] = "[text.encode returned nil: ",
        ['local t = json.decode("{oops")\nprint(t.a)'] = "[json.decode returned nil: ",
    }) do
        out, failed = run(code)
        assert(failed and out:find(reason, 1, true), out)
    end
    -- The reason appears once, and only where it explains the error.
    out, failed = run('assert(fs.read("missing.txt"))')
    assert(failed and out:find("missing.txt: open failed", 1, true) and not out:find("returned nil", 1, true), out)
    out, failed = run('fs.stat("missing.txt")\nerror("other")')
    assert(failed and not out:find("returned nil", 1, true), out)
    out, failed = tools.lua.run({ workspace = directory, lua_libraries = false }, { code = "return text, load ~= nil, fs.read('note.txt')" })
    assert(not failed and out == "=> nil, true, 1 two 1", out)
end)

-- Every working style has its own text, at the end of the system prompt, and its own reminder. The reminder goes out with
-- each message of the user and leaves the conversation as it is.
--@param none No arguments.
--@return nil No return value.
--@error Raises when two styles share a text, a style is missing or the history changes.
test("working styles", function()
    local prompt, history = require("yaca.agent.prompt"), require("yaca.agent.history")
    local seen, cues = {}, {}
    for _, style in ipairs(require("yaca.config").styles) do
        local text = prompt.build({ workspace = scratch, data_dir = scratch, permission = "readonly", prompt_style = style })
        local own = assert(text:match("\n# Working style: " .. style .. "\n.-\n(.+)$"), style)
        assert(#own > 300 and not seen[own], style)
        local cue, missing = prompt.cue(style)
        assert(cue:find(style, 1, true) and not cues[cue] and (missing ~= nil) == (style == "DSH" or style == "Codewhale"), style)
        seen[own], cues[cue] = true, true
    end
    equal((prompt.cue("no such style")), (prompt.cue("Codewhale")))
    local messages = { { role = "user", content = "one" }, { role = "assistant", content = "two" }, { role = "user", content = "three" } }
    local view, added = history.remark(messages, "!")
    equal(added, 2)
    assert(view[1].content == "one!" and view[2] == messages[2] and view[3].content == "three!")
    assert(messages[1].content == "one" and messages[3].content == "three")
    messages[1].summary = true
    assert(history.remark(messages, "!")[1] == messages[1], "a summary is not what the user said")
    -- The reminders name the language of the message they belong to.
    for text, language in pairs({ ["看看 D:\\logs 里 app.log 的错误"] = "Chinese", ["Fix the script in D:\\数据\\备份 please"] = "the language of the user",
        ["查 C:\\Program Files (x86)\\Foo\\bar\\service.log"] = "the language of the user",
        ["查一下 C:\\Service\\Foo\\bar\\service.log"] = "Chinese", ["ログを確認してください"] = "Japanese", ["로그를 확인해 주세요"] = "Korean", ["把这段说明翻译成英文：你好"] = "the language of the user",
        ["Проверь журнал"] = "the language of the user", ["ok"] = "the language of the user" }) do
        equal(history.remark({ { role = "user", content = text } }, "|{language}")[1].content, text .. "|" .. language)
    end
    view = { { role = "user", content = "查日志" }, { role = "assistant", content = "", tool_calls = { {} } }, { role = "tool", content = "a" } }
    equal(history.remark(view, "", " {language}")[3].content, "a Chinese")
    view[4] = { role = "user", content = "go on now" }
    view = history.remark(view, "", " {language}")
    assert(view[3].content == "a" and view[4].content == "go on now", "a request nobody has to answer any more is gone")
    -- A remark that slips into English is followed by a word about it, names and code are not.
    for text, slip in pairs({ ["2/3 done: 2219 lines contain the error, first at 17.5 MB."] = true, ["2/3 完成：first error found at line 12, now reading around it"] = false,
        ["`net stop spooler && net start spooler` C:\\Windows\\System32\\spool\\drivers"] = false, ["1/3 server.ini OK"] = false, [""] = false }) do
        local sent = history.remark({ { role = "user", content = "查日志里最早的错误" }, { role = "assistant", content = text, tool_calls = { {} } },
            { role = "tool", content = "a" } }, "")[3].content
        equal(sent, slip and "a\n\n[yaca: the user reads Chinese. Write the next remarks and the answer in it.]" or "a", text)
    end
    -- After a summary the request is gone. The summary shows the language, although it is full of names and commands.
    for text, slip in pairs({ ["目标：用户要在 C:\\x 里写一个终端程序。已完成 Lexer Emulator Runner Complete History，编译命令 csc.exe target winexe codepage nowarn"] = true,
        ["Goal: the user wants a terminal in C:\\开发\\终端. The Lexer, the Emulator and the Runner are done."] = false }) do
        local sent = history.remark({ { role = "user", summary = true, content = "[Summary of the earlier conversation]\n\n" .. text },
            { role = "assistant", content = "The echo stalls for five seconds in the reader", tool_calls = { {} } }, { role = "tool", content = "a" } }, "")[3].content
        equal(sent, slip and "a\n\n[yaca: the user reads Chinese. Write the next remarks and the answer in it.]" or "a", text)
    end
    -- Many calls without a word: the language is named in advance, for an English request nothing is added.
    for text, expected in pairs({ ["查日志"] = "a\n\n[yaca: remarks to the user in Chinese.]", ["Find it"] = "a" }) do
        local long = { { role = "user", content = text } }
        for _ = 1, 6 do
            long[#long + 1] = { role = "assistant", content = "", tool_calls = { {} } }
            long[#long + 1] = { role = "tool", content = "a" }
        end
        local sent = history.remark(long, "")
        equal(sent[11].content, "a")
        equal(sent[13].content, expected)
        -- After a remark in English the firm words come back until a remark shows that they have worked.
        local firm = text == "Find it" and "a" or "a\n\n[yaca: the user reads Chinese. Write the next remarks and the answer in it.]"
        long[4].content = "Now the next failure in the parser"
        equal(history.remark(long, "")[13].content, firm)
        long[8].content = "解析器已修好"
        equal(history.remark(long, "")[13].content, expected)
    end
    assert(history.remark({ { role = "user", content = "Find the first error please" }, { role = "assistant", content = "I will look for the first error now",
        tool_calls = { {} } }, { role = "tool", content = "a" } }, "")[3].content == "a")
    -- Calls without a word are followed by a reminder at the last result, as often as the style asks for it. Only the
    -- newest result carries it, because a row of reminders without effect teaches the model to pass over them.
    local call = { { id = "1", name = "list", arguments = "{}" } }
    messages = { { role = "user", content = "go" }, { role = "assistant", content = "\n", tool_calls = call }, { role = "tool", content = "a" },
        { role = "tool", content = "b" }, { role = "assistant", content = "", tool_calls = call }, { role = "tool", content = "c" },
        { role = "assistant", content = "so", tool_calls = call }, { role = "tool", content = "d" } }
    -- Join the contents of a request.
    --@param first boolean True when only the first calls need a word.
    --@param count integer Messages that exist when the request is made.
    --@return string Contents in order.
    local function sent(first, count)
        local parts = {}
        for index, message in ipairs((history.remark({ table.unpack(messages, 1, count) }, "", "?", "%S", first))) do parts[index] = message.content end
        return table.concat(parts, "|")
    end
    equal(sent(true, 4), "go|\n|a|b?")
    equal(sent(true, 6), "go|\n|a|b||c")
    equal(sent(false, 6), "go|\n|a|b||c?")
    equal(sent(false, 8), "go|\n|a|b||c|so|d")
    -- A long turn is asked to look back, always at the same place, so that the text before it stays cached.
    messages = { { role = "user", content = "build it", at = 1000 } }
    for step = 1, 2 * history.PACE + 1 do
        messages[#messages + 1] = { role = "assistant", content = "", tool_calls = call }
        messages[#messages + 1] = { role = "tool", content = "r" .. step, at = 1000 + step * 60 }
    end
    view = history.remark(messages, "")
    for index = 3, #view, 2 do
        local step = (index - 1) // 2
        local note = view[index].content:match("%[yaca: (%d+ steps and %d+ minutes) since")
        equal(note, step % history.PACE == 0 and step .. " steps and " .. step .. " minutes" or nil, "step " .. step)
    end
    messages[#messages + 1] = { role = "user", content = "next" }
    messages[#messages + 1] = { role = "assistant", content = "", tool_calls = call }
    messages[#messages + 1] = { role = "tool", content = "last" }
    equal(history.remark(messages, "")[#messages], messages[#messages], "a new message starts over")
    local _, _, plan = prompt.cue("Codewhale")
    -- A style that wants remarks asks for one after five silent replies until it comes. A remark starts the count again.
    for style, wanted in pairs({ Codewhale = "5 6 7 8 9 10 11 12 18", CodeX = "5 6 7 8 9 10 11 12 18", DSH = "", Pi = "", OpenCode = "" }) do
        messages = { { role = "user", content = "看日志" } }
        for step = 1, 18 do
            messages[#messages + 1] = { role = "assistant", content = step == 13 and "2/4 已找到最早的错误" or "", tool_calls = call }
            messages[#messages + 1] = { role = "tool", content = "r" }
        end
        local _, missing, pattern, first, lull = prompt.cue(style)
        local found = {}
        for step = 1, 18 do
            view = history.remark({ table.unpack(messages, 1, 1 + 2 * step) }, "", missing, pattern, first, lull)
            for index = 3, #view - 2, 2 do equal(view[index].content, "r", "an older result") end
            local since = view[#view].content:match("read nothing for (%d+) steps")
            if since then
                equal(tonumber(since), step > 13 and step - 13 or step, "silent steps")
                found[#found + 1] = step
                assert(view[#view].content:find("in Chinese", 1, true), view[#view].content)
            end
        end
        equal(table.concat(found, " "), wanted, style)
    end
    assert(("计划：\n1. 看日志"):find(plan) and ("1、看日志"):find(plan) and not ("先看 21 行"):find(plan))
end)

-- A damaged conversation gives back every message that is still complete, in an order that can be sent and saved again.
--@param none No arguments.
--@return nil No return value.
--@error Raises on a lost complete message, an invented one or a call without a result.
test("messages of a damaged conversation", function()
    local context, history = require("yaca.context"), require("yaca.agent.history")
    local calls = { { id = "1", name = "list", arguments = "{}" }, { id = "2", name = "read", arguments = '{"path":"a <b>"}' } }
    local session = { hash = ("A"):rep(16), created = 1700000000, usage = { input = 1, output = 2 }, messages = {
        { role = "user", content = "看看 </Message> 和 <Message seq=\"9\"" }, { role = "assistant", content = "先列出", tool_calls = calls },
        { role = "tool", tool_call_id = "1", name = "list", content = "a\0b" }, { role = "tool", tool_call_id = "2", name = "read", content = "text" },
        { role = "assistant", content = "好了" }, { role = "user", content = "再看" }, { role = "assistant", content = "完成" } } }
    local good = context.encode(session, "Sample", 3, 1700000100)
    local ends, position = {}, 1
    while true do
        local _, stop = good:find("</Message>", position, true)
        if not stop then break end
        ends[#ends + 1], position = stop, stop + 1
    end
    equal(#ends, 7)
    -- Describe messages by their contents.
    --@param messages table Messages in order.
    --@return string One line.
    local function told(messages)
        local parts = {}
        for index, message in ipairs(messages) do parts[index] = message.content == history.INTERRUPTED and "?" or message.content end
        return table.concat(parts, "|")
    end
    local whole = { "", "看看 </Message> 和 <Message seq=\"9\"" }
    whole[3] = whole[2] .. "|先列出|?|?"
    whole[4] = whole[2] .. "|先列出|a\0b|?"
    whole[5] = whole[2] .. "|先列出|a\0b|text"
    for index, more in ipairs({ "好了", "再看", "完成" }) do whole[5 + index] = whole[4 + index] .. "|" .. more end
    for cut = 0, #good do
        local complete = 0
        for _, stop in ipairs(ends) do if stop <= cut then complete = complete + 1 end end
        for _, tail in ipairs(cut % 40 == 0 and { "", ("\0"):rep(#good - cut) } or { "" }) do
            local messages, header = context.salvage(good:sub(1, cut) .. tail)
            equal(told(messages), whole[complete + 1], "cut at " .. cut)
            assert(history.restore(messages))
            assert(complete == 0 or header.name == "Sample" and header.created == 1700000000)
        end
    end
    -- A hole in the middle costs the messages it touches, a broken header none.
    local first = ends[1] + 30
    local messages = context.salvage(good:sub(1, first) .. ("\0"):rep(20) .. good:sub(first + 21))
    equal(told(messages), whole[2] .. "|好了|再看|完成")
    local all, header = context.salvage(("\0"):rep(100) .. good:sub(101))
    assert(told(all) == whole[8] and not header)
    session.messages = messages
    assert(context.encode(session, "Recovered", 1, 1700000200))
    equal(#context.salvage("no conversation at all"), 0)
end)

-- Texts that no page shows any more stay behind when a page changes.
--@param none Reads the sources of the program.
--@return nil No return value.
--@error Raises with the keys that neither appear in the sources nor begin or end like a key put together there.
test("every text is used", function()
    local parts, used, prefixes, endings, unused = {}, {}, {}, {}, {}
    -- Collect the sources below one folder, without the texts themselves.
    --@param folder string Relative folder.
    --@return nil No return value.
    --@effect Extends the list of source texts.
    local function collect(folder)
        for _, entry in ipairs(native.fs_list(folder)) do
            local path = folder .. "/" .. entry.name
            if entry.dir then collect(path)
            elseif entry.name:find("%.lua$") and entry.name ~= "i18n.lua" then parts[#parts + 1] = assert(native.fs_read(path)) end
        end
    end
    collect("src")
    local source = table.concat(parts, "\n")
    for word in source:gmatch("[%a_][%w_]*") do used[word] = true end
    for prefix in source:gmatch('"([%a_][%w_]*_)"%s*%.%.') do prefixes[prefix] = true end
    for ending in source:gmatch('%.%.%s*"(_%l+)"') do endings[ending] = true end
    for key in assert(native.fs_read("src/yaca/i18n.lua")):gmatch('[\n ]([%a_][%w_]*) = "') do
        local known = used[key]
        for prefix in pairs(prefixes) do known = known or key:sub(1, #prefix) == prefix end
        for ending in pairs(endings) do known = known or key:sub(-#ending) == ending end
        if not known and key ~= "text" then unused[key] = true end
    end
    local names = {}
    for key in pairs(unused) do names[#names + 1] = key end
    table.sort(names)
    equal(table.concat(names, " "), "", "texts without a use")
end)

-- A check that no suite starts is forgotten and stops working unnoticed.
--@param none Reads the test folder and the two suites.
--@return nil No return value.
--@error Raises with the names of scripts that neither suite runs and that are not known to be started by hand.
test("every check belongs to a suite", function()
    local manual, forgotten = {}, {}
    -- Helpers, recordings for the documents, and checks that need a real service, a spare drive letter or a second job.
    for name in ("fixture regression_result live scenarios styles interactive manual_details manual_motion "
        .. "manual_screens orbits form_bounds large_context shells stop_job unplug jobs stick"):gmatch("%S+") do manual[name] = true end
    local suites = assert(native.fs_read("test/regression.lua")) .. assert(native.fs_read("test/run.lua"))
    for _, entry in ipairs(native.fs_list("test")) do
        local name = entry.name:match("^([%w_]+)%.lua$")
        if name and not manual[name] and not suites:find('"' .. name .. '"', 1, true) and not suites:find("test/" .. name, 1, true)
            and not suites:find("test." .. name, 1, true) then forgotten[#forgotten + 1] = name end
    end
    equal(table.concat(forgotten, " "), "", "scripts without a suite")
end)

-- The status bar tells a working service from a silent one and follows a summary.
--@param none No arguments.
--@return nil No return value.
--@effect Replaces the clock and the language while it runs.
--@error Raises on a missing, early or wrong hint.
test("silent service and summary progress", function()
    local timeline, native, i18n = require("yaca.ui.timeline"), require("yaca.native"), require("yaca.i18n")
    local now, language, clock = native.now_ms, i18n.language, 0xfffffff0
    -- Give the replaced time, which passes the 32-bit limit.
    --@param none No arguments.
    --@return integer Milliseconds.
    native.now_ms = function() return clock end
    i18n.language = "en"
    local request, progress = { tick = clock }, { tick = clock, last = 0, tokens = 24000, written = 0 }
    local seen = {}
    -- Read the status after a delay.
    --@param after integer Milliseconds since the start.
    --@param view table Page with a request or a summary.
    --@param state string Status set by the controller.
    --@return nil No return value.
    --@effect Moves the clock and appends the text.
    local function at(after, view, state)
        clock = (request.tick + after) & 0xffffffff
        seen[#seen + 1] = timeline.waiting(view, state)
    end
    -- Walk through a reply and a summary.
    --@param none Uses the replaced clock.
    --@return nil No return value.
    local ok, err = pcall(function()
        at(2000, { request = request }, i18n.t("thinking"))
        at(29000, { request = request }, i18n.t("thinking"))
        at(31000, { request = request, session = { last_input = 75298 } }, i18n.t("thinking"))
        -- Two requests of other tasks may be served first.
        --@param none No arguments.
        --@return integer Requests.
        request.peers = function() return 2 end
        at(31000, { request = request }, i18n.t("thinking"))
        request.first, request.last, request.kind, request.estimate = 30000, 30000, "reasoning", 640.4
        at(31000, { request = request }, i18n.t("thinking"))
        request.kind, request.estimate = "tool", 1300
        at(61000, { request = request }, i18n.t("thinking"))
        at(90000, { request = request }, "Running: exec")
        request.done = true
        at(90000, { request = request }, i18n.t("thinking"))
        at(90000, { compacting = progress }, i18n.t("compacting"))
        progress.last, progress.written = 91000, 330
        at(92000, { compacting = progress }, i18n.t("compacting"))
        at(131000, { compacting = progress }, i18n.t("compacting"))
    end)
    native.now_ms, i18n.language = now, language
    assert(ok, err)
    equal(table.concat(seen, "|"), "Thinking...|Waiting for the model|"
        .. "Waiting while the model reads about 75.3k tokens, nothing received for 31 s|"
        .. "Waiting for the model, nothing received for 31 s. 2 more on this model, so it may be queued|"
        .. "Thinking, about 640 tokens so far|Preparing a step, about 1.3k tokens so far, nothing received for 31 s|"
        .. "Running: exec|Thinking...|"
        .. "Compacting: the model reads about 24k tokens|Compacting: 330 characters written|"
        .. "Compacting: 330 characters written, nothing received for 40 s", "status")
end)

-- Three slow PowerShell calls in a turn bring one note about the start, quick ones none.
--@param none No arguments.
--@return nil No return value.
--@effect Replaces the clock and the command tool while it runs.
--@error Raises on a wrong or missing note.
test("slow shell note", function()
    local tools, native = require("yaca.agent.tools"), require("yaca.native")
    local clock, now, run = 0, native.now_ms, tools.exec.run
    -- Run calls of the given durations in one turn and join their results.
    --@param durations integer[] Milliseconds of each call.
    --@return string Results separated by a bar.
    --@effect Moves the replaced clock.
    local function turn(durations)
        local context, results = { shells = { powershell = "ps" } }, {}
        for index, duration in ipairs(durations) do
            -- Stand in for a command that takes the given time.
            --@param none No arguments.
            --@return string Output of the command.
            --@return boolean False, the command did not fail.
            --@effect Moves the replaced clock.
            tools.exec.run = function()
                clock = clock + duration
                return "out", false
            end
            results[index] = tools.powershell.run(context, { command = "x" })
        end
        return table.concat(results, "|")
    end
    -- Give the replaced time.
    --@param none No arguments.
    --@return integer Milliseconds.
    native.now_ms = function() return clock end
    local fine, slow = pcall(turn, { 9000, 6700, 8000, 9000 })
    local good, quick = pcall(turn, { 9000, 900, 8000, 9000 })
    native.now_ms, tools.exec.run = now, run
    assert(fine and good, slow .. quick)
    assert(slow:find("^out|out|out\n%[PowerShell is slow[^\n]* 6 s%.[^\n]*%]|out$"), slow)
    equal(quick, "out|out|out|out")
end)

-- A search says how many lines it found, in all and by file, so nobody has to count the rows.
--@param none No arguments.
--@return nil No return value.
--@effect Creates and removes a small folder.
--@error Raises on a wrong or missing count.
test("search totals", function()
    local root = util.join(scratch, "totals")
    assert(fsx.mkdirs(root))
    assert(native.fs_write(util.join(root, "a.log"), ("ERROR\nINFO\n"):rep(19), true))
    assert(native.fs_write(util.join(root, "b.log"), ("ERROR\nINFO\n"):rep(18), true))
    local context = { workspace = root }
    local text = tools.search.run(context, { query = "ERROR" })
    assert(text:find("\n[37 matching lines in 2 files: a.log 19, b.log 18]", 1, true), text)
    text = tools.search.run(context, { query = "ERROR", path = "a.log" })
    assert(text:find("\n[19 matching lines]", 1, true), text)
    assert(native.fs_write(util.join(root, "a.log"), ("ERROR\n"):rep(400)))
    text = tools.search.run(context, { query = "ERROR", path = "a.log" })
    assert(text:find("\n[400 matching lines]", 1, true), text)
    for _, name in ipairs({ "a.log", "b.log" }) do assert(native.fs_remove(util.join(root, name))) end
    assert(native.fs_remove(root))
end)

-- A long web search is asked to come to an end, at some distance and not for other scripts.
--@param none No arguments.
--@return nil No return value.
--@error Raises when the remark comes at another count, for downloads or for scripts without web pages.
test("remark on long web searches", function()
    local context, seen = {}, {}
    for index = 1, 52 do
        equal(tools.lookups(context, "print(fs.usage('.').size)"), "")
        equal(tools.lookups(context, "http.get(url, { file = 'setup.exe' })"), "")
        local text = tools.lookups(context, "local http = require('http')\nprint(http.get_all(urls))")
        if text ~= "" then
            seen[#seen + 1] = index
            assert(text:find("^\n%[" .. index .. " scripts"), text)
        end
    end
    equal(table.concat(seen, " "), "20 35 50")
end)

-- A script that looks for Chinese words in the bytes of a GBK file finds none. The result says so.
--@param none No arguments.
--@return nil No return value.
--@effect Creates files in the disposable test directory.
--@error Raises when the remark is missing, or shown for a script that converts the text or has no such words.
test("lua words and file encoding", function()
    local directory = util.join(scratch, "lua-words")
    assert(fsx.mkdirs(directory))
    local text = ("2026-12-26 INFO start\r\n"):rep(300) .. "2026-12-26 \u{9519}\u{8BEF} 112\r\n"
    assert(native.fs_write(util.join(directory, "gbk.log"), assert(require("yaca.text").encode(text, "GBK"))))
    assert(native.fs_write(util.join(directory, "wide.log"), assert(require("yaca.text").encode(text, "UTF-16 LE"))))
    assert(native.fs_write(util.join(directory, "utf8.log"), text .. ("\u{9519}"):rep(3000)))
    assert(native.fs_write(util.join(directory, "data.bin"), "MZ\0\0\255\0\1\0\200\0"))
    -- Run a script and tell whether its result has the remark.
    --@param code string Lua source code.
    --@return boolean True with the remark.
    --@return string Result of the script.
    --@error Raises when the script fails.
    local function remark(code)
        local out, failed = tools.lua.run({ workspace = directory }, { code = code })
        assert(not failed, out)
        return out:find("[fs.read: ", 1, true) ~= nil or out:find("[io.open: ", 1, true) ~= nil, out
    end
    local count = "local _, n = %s:gsub('\u{9519}\u{8BEF}', '') print(n)"
    local shown, out = remark(count:format("fs.read('gbk.log')"))
    assert(shown and out:find("^0\n%[fs.read: gbk.log is not in UTF%-8"), out)
    assert(remark("print(fs.read('wide.log'):find('\u{9519}', 1, true))"))
    -- A heading that is used as a key or compared fails to match just as well, whichever function reads the file.
    shown, out = remark("local file <close> = io.open('gbk.log', 'rb') local columns = { [file:read('a')] = 1 } print(columns['\u{9519}'])")
    assert(shown and out:find("io.open: gbk.log is not in UTF-8", 1, true), out)
    assert(remark("for line in io.lines('gbk.log') do if line == '\u{9519}' then print(line) end end"))
    -- The first error of a long log comes late.
    local calm = ("2026-12-26 12:00:00 INFO ok\r\n"):rep(40000)
    local alarm = "2026-12-26 13:00:00 ERROR \u{9519}\u{8BEF}\r\n"
    assert(native.fs_write(util.join(directory, "late.log"), calm .. assert(require("yaca.text").encode(alarm, "GBK")):rep(2000)))
    assert(native.fs_write(util.join(directory, "late8.log"), calm .. alarm:rep(2000)))
    local scan = "local n = 0 for line in io.lines('%s') do if line:find('\u{9519}', 1, true) then n = n + 1 end end print(n)"
    shown, out = remark(scan:format("late.log"))
    assert(shown and out:find("^0\n") and out:find('text.encode("word", "' .. require("yaca.text").legacy(native.text_ansi(alarm, 936)) .. '")', 1, true), out)
    shown, out = remark(scan:format("late8.log"))
    assert(not shown and out:find("^2000"), out)
    shown, out = remark("print('\u{9519}') print(#io.open('gbk.log', 'rb'):read('a'))")
    assert(not shown, out)
    shown, out = remark(count:format("text.decode(fs.read('gbk.log'))"))
    assert(not shown and out:find("^1"), out)
    shown, out = remark(count:format("fs.read('utf8.log')"))
    assert(not shown and out:find("^1"), out)
    -- A script file that its interpreter would read in another encoding.
    for name, noted in pairs({ ["a.bat"] = true, ["a.ps1"] = true, ["a.txt"] = false }) do
        shown, out = remark("fs.write('" .. name .. "', 'echo \u{9519}')")
        assert(out:find("fs.write: " .. name .. " now holds UTF-8", 1, true) ~= nil == noted, name .. ": " .. out)
    end
    shown, out = remark("fs.write('b.bat', text.encode('echo \u{9519}', 'GBK')) fs.write('c.bat', 'echo ok')")
    assert(not out:find("fs.write: ", 1, true), out)
    for _, code in ipairs({ "print(fs.read('data.bin'):find('\u{9519}', 1, true))", "print(select(2, fs.read('gbk.log'):gsub('INFO', '')))",
        "-- \u{9519}\nprint(fs.read('gbk.log'):find('INFO'))", "print('\u{9519}', #fs.read('gbk.log'))" }) do
        shown, out = remark(code)
        assert(not shown, code .. ": " .. out)
    end
end)

-- The sizes of folders are those on the disk, and a count that takes too long still gives what it has.
--@param none No arguments.
--@return nil No return value.
--@error Raises when the folder that a 32-bit program sees counts for System32, or when an unfinished count says nothing.
test("folder sizes", function()
    local windows = native.env_get("SystemRoot") or "C:\\Windows"
    if native.sys_info().wow64 and native.fs_stat(windows .. "\\Sysnative\\ntdll.dll") then
        local seen = assert(fsx.usage(windows .. "\\system32\\drivers"))
        equal(seen.files, assert(fsx.usage(windows .. "\\Sysnative\\drivers")).files)
        assert(seen.files > assert(fsx.usage(windows .. "\\SysWOW64\\drivers")).files)
    end
    local directory = util.join(scratch, "sizes")
    for _, name in ipairs({ "a", "b", "c" }) do
        assert(fsx.mkdirs(util.join(directory, name .. "\\deep")))
        assert(native.fs_write(util.join(directory, name .. "\\deep\\x.bin"), ("x"):rep(100)))
    end
    local asked = 0
    -- Allow the first folder and the beginning of the second one.
    --@param none Counts the questions.
    --@return boolean True from the fourth question on.
    local function late()
        asked = asked + 1
        return asked > 3
    end
    local entries, remark = fsx.usage(directory, late)
    equal(entries[1].name .. entries[1].size .. " " .. entries.size, "a100 100")
    assert(remark:find("counted: b, c. Give", 1, true), remark)
    assert(select("#", fsx.usage(directory)) == 1)
    local out, failed = tools.lua.run({ workspace = directory, lua_seconds = 1 }, { code = "print(#fs.usage('.'))" })
    assert(not failed and out:find("^3\n%[fs%.usage: the time limit") and out:find("a, b, c", 1, true), out)
    out = tools.lua.run({ workspace = directory, lua_seconds = 30 }, { code = "print(fs.usage('.').size)" })
    equal(out, "300")
    -- A folder closed to this account is named, without a second result that a script could take for a failure.
    if native.sys_info().major >= 6 then
        local shut = util.join(directory, "c\\deep")
        assert(os.execute('icacls "' .. shut .. '" /deny *S-1-1-0:(RX) >nul 2>nul'))
        -- A service with the backup privilege, such as an SSH server, may read it all the same.
        local open = native.fs_list(shut) ~= nil
        out, failed = tools.lua.run({ workspace = directory, lua_seconds = 30 }, { code = "print(fs.usage('.').size, select('#', fs.usage('.')))" })
        local alone = tools.lua.run({ workspace = directory, lua_seconds = 30 }, { code = "local u = fs.usage('c/deep') print(#u, u.size, u.unreadable)" })
        os.execute('icacls "' .. shut .. '" /remove:d *S-1-1-0 >nul 2>nul')
        assert(not failed and (open and out == "300\t1" or out:find("^200\t1\n%[fs%.usage: could not read ")
            and out:find("c\\deep]", 1, true)), out)
        assert(open and alone == "1\t100\t0" or alone:find("^0\t0\t1\n%[fs%.usage: could not read "), alone)
    end
    -- Several changes of one file succeed together or not at all, and keep its line ends and encoding.
    local listing = util.join(directory, "level.cs")
    local former = assert(require("yaca.text").encode("int a = 1;\r\n// 关卡\r\nint b = 2;\r\nint c = 3;\r\n", "GBK"))
    assert(native.fs_write(listing, former))
    out, failed = tools.lua.run({ workspace = directory, lua_seconds = 30 },
        { code = "print(fs.replace('level.cs', { { 'int a = 1;', 'int a = 5;' }, { 'int b = 7;', 'x' }, { 'int d;', 'y' } }))" })
    assert(not failed and out:find("^nil\tlevel%.cs: Change 2 of 3: ") and out:find("Change 3 of 3: ", 1, true)
        and out:find("Nothing was changed.", 1, true), out)
    equal(native.fs_read(listing), former)
    out, failed = tools.lua.run({ workspace = directory, lua_seconds = 30 },
        { code = "print(fs.replace('level.cs', { { 'int a = 1;\\n// 关卡', 'int a = 5;\\n// 第一关' }, { 'int b = 2;', 'int b = 6;' } }), fs.replace('level.cs', 'c = 3', 'c = 4'))" })
    equal(out:gsub("%s+$", ""), "2\t1")
    equal(native.fs_read(listing), require("yaca.text").encode("int a = 5;\r\n// 第一关\r\nint b = 6;\r\nint c = 4;\r\n", "GBK"))
    out, failed = tools.lua.run({ workspace = directory, lua_seconds = 30 }, { code = "fs.replace('level.cs', { 'a', 'b' })" })
    assert(failed and out:find("change 1 is no pair", 1, true), out)
    -- The edit tool does the same from a plain list, without the quoting of a script.
    local json, place = require("yaca.json"), { workspace = directory }
    local call = { path = "level.cs", changes = { { old = "int a = 5;\n// 第一关", new = "int a = 1;\n// [[关]]" }, { old = "int c = 4;", new = "" } } }
    local args = assert(tools.arguments(tools.edit, json.encode(call)))
    out = tools.edit.describe(place, args)
    assert(out:find("^edit level%.cs %(2 changes%)\n") and out:find("// [[关]]", 1, true) and out:find("--- before 2\nint c = 4;\n", 1, true), out)
    out, failed = tools.edit.run(place, args)
    assert(not failed and out:find("(2 replacements)", 1, true), out)
    former = require("yaca.text").encode("int a = 1;\r\n// [[关]]\r\nint b = 6;\r\n\r\n", "GBK")
    equal(native.fs_read(listing), former)
    -- A list that arrives as a text, one failing change and requests that do not fit together.
    args = assert(tools.arguments(tools.edit, json.encode({ path = "level.cs", old = "", new = "",
        changes = json.encode({ { old = "a = 1", new = "a = 2" }, { old = "missing text", new = "x" } }) })))
    out, failed = tools.edit.run(place, args)
    assert(failed and out:find("Change 2 of 2: ", 1, true) and out:find("Nothing was changed.", 1, true), out)
    equal(native.fs_read(listing), former)
    for request, expected in pairs({ ['{"path":"a","old":"x"}'] = "Missing required argument: new", ['{"path":"a","changes":[]}'] = "Missing required argument: old",
        ['{"path":"a","old":"x","new":"y","changes":[{"old":"a","new":"b"}]}'] = "not both", ['{"path":"a","changes":[{"old":"","new":"b"}]}'] = "Change 1 needs old",
        ['{"path":"a","changes":[{"old":"a"}]}'] = "Change 1 needs old", ['{"path":"a","changes":["a"]}'] = "Change 1 needs old",
        ['{"path":"a","all":true,"changes":[{"old":"a","new":"b"}]}'] = "belong to a single", ['{"path":"a","changes":{"old":"a","new":"b"}}'] = "must be a list" }) do
        local accepted, reason = tools.arguments(tools.edit, request)
        assert(not accepted and reason:find(expected, 1, true), request .. ": " .. tostring(reason))
    end
    assert(tools.arguments(tools.edit, '{"path":"a","old":"x","new":"","changes":[]}').changes == nil)
    assert(native.fs_remove(listing))
    -- A file with a second name is counted twice. The remark says so, and a script can ask for any file.
    local whole, twin = util.join(directory, "a\\whole.bin"), util.join(directory, "b\\twin.bin")
    assert(native.fs_write(whole, ("w"):rep(1 << 20)))
    equal(assert(fsx.usage(directory)).gaps, nil)
    if native.sys_info().major >= 6 and os.execute('mklink /h "' .. twin .. '" "' .. whole .. '" >nul 2>nul') then
        local doubled = assert(fsx.usage(directory))
        equal(doubled.size, 2 * (1 << 20) + 300)
        assert(doubled.gaps:find("^2 of the 2 largest files have more than one name"), doubled.gaps)
        out, failed = tools.lua.run({ workspace = directory, lua_seconds = 30 }, { code = "local n, a = fs.links('a/whole.bin') local m, b = fs.links('b/twin.bin')"
            .. " print(n, m, a == b, (fs.links('a/deep/x.bin')), select(2, fs.links('a/deep/x.bin')) == a, (fs.links('none')))" })
        assert(not failed and out:find("^2\t2\ttrue\t1\tfalse\tnil"), out)
        assert(native.fs_remove(twin))
    end
    assert(native.fs_remove(whole))
    -- So is a drive that holds much more than its folders, usually in restore points.
    local list, drives = native.fs_list, native.script_drives
    -- Show a drive with one file.
    --@param path string Folder of the made-up drive.
    --@return table Entries.
    native.fs_list = function(path)
        return path == "Q:\\" and { { name = "a", dir = true, size = 0 } } or { { name = "x.bin", size = 2 << 30 } }
    end
    for used, expected in pairs({ [2] = false, [9] = "9.0 GB of this drive are in use, but only 2.0 GB were found",
        [0] = "only 0.0 GB of this drive are in use, although the files add up to 2.0 GB" }) do
        -- Describe the made-up drive.
        --@param letter string Drive letter.
        --@return table One drive.
        native.script_drives = function(letter) return { { root = letter .. ":\\", total = 20 << 30, free = (20 - used) << 30 } } end
        local ok, seen = pcall(fsx.usage, "q:\\")
        if not ok then native.fs_list, native.script_drives = list, drives end
        assert(ok, seen)
        equal(expected and seen.gaps:sub(1, #expected) or seen.gaps or false, expected)
    end
    native.fs_list, native.script_drives = list, drives
    equal(#native.script_drives("C"), 1)
end)

-- An error that begins inside a library function names the line of the script, and the function as the script calls it.
--@param none No arguments.
--@return nil No return value.
--@error Raises when a message names a line of the library or when an error of the script itself is altered.
test("lua errors name the script line", function()
    local directory = util.join(scratch, "script-lines")
    assert(fsx.mkdirs(directory))
    assert(native.fs_write(util.join(directory, "part.lua"), "local M = {}\nfunction M.save()\n  fs.write('a.txt')\nend\nreturn M\n"))
    local budget = "local n = 0\nwhile true do n = n + 1 end"
    for code, expected in pairs({
        ['\nprint(net.tcp({ host = "a", port = 1 }))'] = "lua:2: bad argument #1 to 'tcp' (string expected, got table)",
        ['\nfs.write("a.txt")'] = "lua:2: bad argument #2 to 'write' (string expected, got nil)",
        ['\n\nlocal t = json.decode(nil)'] = "lua:3: in decode: attempt to index a nil value",
        ['\ntext.decode("a", "utf-99")'] = "lua:2: text: unknown encoding utf-99",
        ['\ntoml.decode("a = 1\\nb")'] = "lua:2: toml: line 2: ",
        ['\nlocal save = fs.write\nlocal function f() save("a.txt") end\nf()'] = "lua:3: bad argument #2 to 'save'",
        ['local part = dofile("part.lua")\npart.save()'] = "part.lua:3: bad argument #2 to 'write'",
        ['error({ code = 5 })'] = "Error: table: ",
        ['\nerror("mine", 0)'] = "Error: mine",
        ['\nerror("mine")'] = "Error: lua:2: mine",
        ['\n("x"):rep("a")'] = "lua:2: bad argument #1 to 'rep'",
        ['\nlocal list = { 1, "a" }\ntable.sort(list, function(a, b)\n  return a < b end)'] = "lua:4: attempt to compare",
        [budget] = "lua:2: stopped: the code used its instruction budget",
    }) do
        local out, failed = tools.lua.run({ workspace = directory, lua_budget = 1 }, { code = code })
        assert(failed and out:find(expected, 1, true), code .. "\n" .. out)
    end
    -- A script that catches the error sees the same.
    local out, failed = tools.lua.run({ workspace = directory }, { code = [==[
        local function fail() fs.write("a.txt") end
        print(select(2, pcall(fail)))
        print(select(2, pcall(fs.write, "a.txt")))
        print(select(2, xpcall(fail, function(problem) return "<" .. problem .. ">" end)))
        print(select(2, pcall(error, "own", 0)), (select(2, pcall(error, { 7 })))[1], (select(2, xpcall(error, function(p) return p end, "own", 0))))
        print(pcall(function() error("deep") end))
        print(pcall(5))
    ]==] })
    local lines = {}
    for line in out:gmatch("[^\n]+") do lines[#lines + 1] = line end
    assert(not failed, out)
    equal(lines[1], "lua:1: bad argument #2 to 'write' (string expected, got nil)")
    equal(lines[2], "lua:3: bad argument #2 to 'fs_write' (string expected, got nil)")
    equal(lines[3], "<lua:1: bad argument #2 to 'write' (string expected, got nil)>")
    equal(lines[4], "own\t7\town")
    equal(lines[5], "false\tlua:6: deep")
    assert(lines[6]:find("^false\tattempt to call a number value"), lines[6])
end)

-- Many scripts change the variable of a loop, which earlier versions of Lua allowed. They run as they were meant.
--@param none No arguments.
--@return nil No return value.
--@error Raises when such a script does not run, when its loops count differently, when a string of it is altered, or when
-- the line of an error moves.
test("lua scripts that change a loop variable", function()
    -- Run a script in the test workspace.
    --@param code string Lua source.
    --@return string Output or diagnostic.
    --@return boolean True on failure.
    local function run(code) return tools.lua.run({ workspace = scratch }, { code = code }) end
    local out, failed = run([==[
        local rows = {}
        for line in ("  a\n b \n\nc"):gmatch("[^\n]+") do
            line = line:gsub("%s", "") -- as in: for line in x do
            rows[#rows + 1] = line
        end
        for i = 1, 4 do i = i * 2 if i > 100 then break end rows[#rows + 1] = i end
        for k, line in pairs((function() for line = 1, 1 do line = line + 1 end if rows then return { x = "v" } end end)()) do
            while line == "v" do line = "for line in x do" end
            k = k .. "!" rows[#rows + 1] = k .. line
        end
        rows[#rows + 1] = [[for line in x do]] .. 'for line in \'x\' do' --[=[ for line in x do ]] ' ]=]
        repeat local line = 1 until line
        return table.concat(rows, "|")
    ]==])
    equal(out, "=> a|b|c|2|4|6|8|x!for line in x do|for line in x dofor line in 'x' do")
    assert(not failed)
    out, failed = run("for line in ('x'):gmatch('.') do\n  line = line .. 'y'\n  error(line)\nend")
    assert(failed and out:find("lua:3: xy", 1, true), out)
    -- What the script itself has declared constant stays so.
    out, failed = run("local limit <const> = 1\nfor limit = 1, 2 do limit = 3 end\nlimit = 2")
    assert(failed and out:find("Syntax error: lua:3: attempt to assign to const variable 'limit'", 1, true), out)
    -- A mistake in the syntax is reported before anybody is asked to approve the script.
    local args, problem = tools.arguments(tools.lua, json.encode({ code = "local ok = 1\nlocal t = { a=1, 7z=1 }" }))
    assert(not args and problem:find("^Syntax error: lua:2: ") and problem:find("Nothing was run.", 1, true), problem)
    assert(tools.arguments(tools.lua, json.encode({ code = "for i = 1, 2 do i = i + 1 end return x.y" })))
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
        assert(math.abs(date.now() - os.time()) <= 1 and date.diff(date.now(), t) > 0)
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

-- PCRE2 patterns follow the string library's conventions, handle UTF-8 and stop runaway backtracking.
--@param none No arguments.
--@return nil No return value.
--@error Raises when a match, replacement, split, flag or error report differs.
test("lua regex library", function()
    local text, failed = tools.lua.run({ workspace = scratch }, { code = [==[
        local regex = require("regex")
        assert(regex.version:match("^10%."))
        local first, last, word = regex.find("id 42: disk full", "(\\d+):")
        assert(first == 4 and last == 6 and word == "42")
        assert(regex.find("abc", "x") == nil and regex.find("abcabc", "b", 3) == 5 and regex.find("abc", "c", -1) == 3)
        assert(regex.match("2026-12-14 ERROR disk", "\\d{4}-\\d\\d-\\d\\d") == "2026-12-14")
        local key, value = regex.match("name = value", "(\\w+)\\s*=\\s*(\\w+)")
        assert(key == "name" and value == "value")
        local a, b = regex.match("x", "(x)|(y)")
        assert(a == "x" and b == false)
        local seen = {}
        for k, v in regex.gmatch("a=1;b=22;c=333", "(\\w)=(\\d+)") do seen[#seen + 1] = k .. v end
        assert(table.concat(seen, ",") == "a1,b22,c333")
        local words = {}
        for w in regex.gmatch("one two  three", "\\S+") do words[#words + 1] = w end
        assert(#words == 3 and words[3] == "three")
        assert(select(2, regex.gsub("abc", "x*", "-")) == 4 and regex.gsub("abc", "x*", "-") == "-a-b-c-")
        assert(regex.gsub("John Smith", "(?<first>\\w+) (?<last>\\w+)", "${last}, $1 $$") == "Smith, John $")
        assert(regex.gsub("a1b22", "\\d+", function(d) return "<" .. #d .. ">" end) == "a<1>b<2>")
        assert(regex.gsub("cat dog", "\\w+", { cat = "feline" }) == "feline dog")
        assert(regex.gsub("aaa", "a", "b", 2) == "bba")
        assert(not pcall(regex.gsub, "a", "a", "$9") and not pcall(regex.gsub, "a", "a", function() return {} end))
        local parts = regex.split("a, b,,c ;d", "\\s*[,;]\\s*")
        assert(#parts == 5 and parts[3] == "" and parts[5] == "d")
        assert(#regex.split("a b c d", " ", 2) == 2 and regex.split("a b c d", " ", 2)[2] == "b c d")
        local m = regex.exec("on 2026-12-14", "(?<y>\\d{4})-(?<m>\\d\\d)-(?<d>\\d\\d)")
        assert(m[0] == "2026-12-14" and m.y == "2026" and m[3] == "14" and m.start == 4 and m.stop == 13)
        assert(regex.match("ERROR", "error", 1, "i") == "ERROR" and regex.match("ERROR", "error") == nil)
        assert(regex.match("a\nb", "^b$", 1, "m") == "b" and regex.match("a\nb", "a.b", 1, "s") == "a\nb")
        assert(regex.match("line1\r\nline2", "^line1$", 1, "m") == "line1")
        assert(regex.match("错误: 磁盘已满", "错误:\\s*(.{2})") == "磁盘")
        assert(regex.match("\255\254OK\255", "[A-Z]+") == "OK" and regex.find("\200\201", "\\x{c8}", 1, "b") == 1)
        assert(regex.match("ÉCOLE", "école", 1, "i") == "ÉCOLE" and regex.match("über", "^\\w+$", 1, "u") == "über")
        local compiled = regex.compile("(\\d+)-(\\d+)")
        assert(compiled:match("10-20") == "10" and compiled:gsub("1-2 3-4", "$2-$1") == "2-1 4-3")
        assert(regex.escape("a.b*c?") == "a\\.b\\*c\\?" and regex.find("a.b*c?", regex.escape("b*c")) == 3)
        local ok, err = pcall(regex.find, "x", "(unclosed")
        assert(not ok and err:find("missing closing parenthesis", 1, true), err)
        ok, err = pcall(regex.match, string.rep("a", 40) .. "!", "(a+)+$")
        assert(not ok and err:find("limit", 1, true), err)
        assert(not pcall(regex.find, "x", "x", 1, "q"))
        print("regex OK")
    ]==] })
    assert(not failed and text:find("regex OK", 1, true), text)
end)

-- Continue a multi-line pattern exactly where the previous match ended, right after a line break. PCRE2 10.50
-- skips such a line start unless the build applies its patch.
--@param none Uses synthetic text with LF, CRLF and empty lines.
--@return nil No return value.
--@error Raises when a line is skipped or an assertion with the largest repeat count disturbs the matcher.
test("lua regex multi-line starts", function()
    local regex = require("yaca.agent.scriptlib.regex")
    equal((regex.gsub("# one\n# two\n# three\nkeep\n", "^#.*\n", "", nil, "m")), "keep\n")
    equal((regex.gsub("# one\r\n# two\r\n# three\r\nkeep\r\n", "^#.*\\R", "", nil, "m")), "keep\r\n")
    equal((regex.gsub("a\n\nb\nc", "^", "> ", nil, "m")), "> a\n> \n> b\n> c")
    equal((regex.gsub("一=1\n二=2\n三=3\n", "^(\\w)=(\\d)\\n", "$2$1;", nil, "mu")), "1一;2二;3三;")
    equal((regex.find("x\ny", "^", 3, "m")), 3)
    equal(regex.find("x\ny", "^", 2, "m"), 3)
    equal(regex.find("xy", "^", 2, "m"), nil)
    for _, subject in ipairs({ "aaa", "bbb", "" }) do
        for _, pattern in ipairs({ "(?=a){65535,}", "(?:(?=a){65535,}+a)+", "(?!a){65535,}b" }) do
            local ok, first = pcall(regex.find, subject, pattern)
            assert(not ok or first == nil or math.type(first) == "integer", pattern)
        end
    end
end)

-- Unified diffs round-trip through apply, glob finds files in a nested tree and fmt aligns wide text.
--@param none No arguments.
--@return nil No return value.
--@effect Creates a small directory tree in the test workspace.
--@error Raises when a diff, patch, search or formatted value differs.
test("lua diff, glob and format libraries", function()
    local directory = util.join(scratch, "glob 树")
    for _, path in ipairs({ "logs\\2026", "logs\\old", "src" }) do assert(fsx.mkdirs(util.join(directory, path))) end
    for _, path in ipairs({ "logs\\a.log", "logs\\2026\\b.LOG", "logs\\old\\c.txt", "src\\main.lua", "readme.md" }) do
        assert(native.fs_write(util.join(directory, path), path))
    end
    local text, failed = tools.lua.run({ workspace = directory }, { code = [==[
        local diff = require("diff")
        local old, new = "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\n", "a\nB\nc\nd\ne\nf\ng\nh\ni\nj\nk"
        local patch = diff.unified(old, new, { from = "a/x.txt", to = "b/x.txt" })
        assert(patch == "--- a/x.txt\n+++ b/x.txt\n@@ -1,5 +1,5 @@\n a\n-b\n+B\n c\n d\n e\n@@ -8,3 +8,4 @@\n h\n i\n j\n+k\n"
            .. "\\ No newline at end of file\n", patch)
        assert(diff.unified(old, old) == "" and diff.apply(old, patch) == new)
        assert(diff.apply(old:gsub("\n", "\r\n"), patch) == "a\r\nB\r\nc\r\nd\r\ne\r\nf\r\ng\r\nh\r\ni\r\nj\r\nk")
        assert(diff.apply("intro\n" .. old, patch) == "intro\n" .. new)
        local missing, message = diff.apply("a\nz\nc\n", patch)
        assert(missing == nil and message:find("hunk 1", 1, true))
        local ops = diff.lines("x\ny\n", "x\nz\n")
        assert(#ops == 3 and ops[1].op == " " and ops[2].op == "-" and ops[2].line == "y" and ops[3].b == 2)
        local files = diff.parse(patch .. "--- a/y.txt\n+++ b/y.txt\n@@ -0,0 +1 @@\n+new\n")
        assert(#files == 2 and files[1].path == "x.txt" and files[2].path == "y.txt" and diff.apply("", files[2]) == "new\n")
        local big_a, big_b = {}, {}
        for i = 1, 3000 do big_a[i] = "line " .. i big_b[i] = i % 100 == 0 and "changed " .. i or "line " .. i end
        local big = diff.unified(table.concat(big_a, "\n"), table.concat(big_b, "\n"), { context = 0 })
        assert(select(2, big:gsub("\n%-line", "")) == 30 and diff.apply(table.concat(big_a, "\n"), big) == table.concat(big_b, "\n"))

        local glob = require("glob")
        assert(glob.match("logs/2026/b.LOG", "logs/**/*.log") and glob.match("a.TXT", "*.{log,txt}"))
        assert(not glob.match("logs/a/b.log", "logs/*.log") and glob.match("x1", "x[0-9]") and not glob.match("xa", "x[!a]"))
        local found = glob.find("logs/**/*.log")
        assert(#found == 2 and found[1] == "logs/2026/b.LOG" and found[2] == "logs/a.log", table.concat(found, " "))
        assert(#glob.find("*.md") == 1 and #glob.find("**/*.{lua,txt}") == 2 and #glob.find("logs/*") == 1)
        assert(#glob.find("logs/*", { dirs = true }) == 3 and #glob.find("src/main.lua") == 1 and #glob.find("nope.txt") == 0)
        assert(#glob.find(workspace .. "/**/*.lua") == 1 and glob.find(workspace .. "/src/*.lua")[1]:find("/src/main.lua$"))
        local walked = {}
        for path, entry in glob.walk("logs", { depth = 1 }) do walked[#walked + 1] = path .. (entry.dir and "/" or "") end
        assert(table.concat(walked, " ") == "logs/2026/ logs/a.log logs/old/", table.concat(walked, " "))
        local count = 0
        for _ in glob.walk() do count = count + 1 end
        assert(count == 9 and not pcall(glob.walk, "missing"))

        local fmt = require("fmt")
        assert(fmt.table({ { "disk", 1024 }, { "中文", 7 } }, { header = { "Name", "Bytes" } })
            == "Name  Bytes\n----  -----\ndisk   1024\n中文" .. string.rep(" ", 6) .. "7")
        assert(fmt.table({ { name = "a", n = 1 } }, { header = { "name", "n" }, align = "rl" }) == "name  n\n----  -\n   a  1")
        assert(fmt.width("中文ab") == 6 and fmt.size(512) == "512 B" and fmt.size(1536) == "1.5 KB" and fmt.size(3 * 1024 ^ 3, 0) == "3 GB")
        assert(fmt.duration(0.25) == "250 ms" and fmt.duration(12.34) == "12.3 s" and fmt.duration(3725) == "1h 02m")
        assert(fmt.duration(190) == "3m 10s" and fmt.duration(200000) == "2d 07h")
        assert(fmt.number(9007199254740993) == "9,007,199,254,740,993" and fmt.number(1234567) == "1,234,567" and fmt.number(-1234.5) == "-1,234.50" and fmt.number(12.345, 1) == "12.3")
        assert(fmt.hexdump("AB\0", { offset = 16 }) == "00000010  41 42 00" .. string.rep(" ", 41) .. "|AB.|")
        assert(fmt.hexdump(string.rep("x", 20), { limit = 16 }):find("... 4 more bytes", 1, true))
        print("diff glob fmt OK")
    ]==] })
    assert(not failed and text:find("diff glob fmt OK", 1, true), text)
end)

-- YAML and TOML documents decode to Lua values, YAML output reads back, and URL, version and UUID helpers behave as described.
--@param none No arguments.
--@return nil No return value.
--@error Raises when a decoded value, encoded document or helper result differs.
test("lua yaml, toml, url, version and uuid libraries", function()
    local text, failed = tools.lua.run({ workspace = scratch }, { code = [==[
        local yaml, json = require("yaml"), require("json")
        local doc = yaml.decode([[
defaults: &defaults
  adapter: postgres
  host: localhost
  port: 5432
development:
  <<: *defaults
  database: dev
  port: 5433
list: [1, -2.5, 0x1F, 0o17, .inf, ~, true, "true", 'x', 010, 1e3]
empty:
nested:
  - name: a
    tags: [x, y]
  - name: b
text: |
  line 1
  line 2
folded: >
  a
  b
"quoted key": 'it''s'
"1": one
]])
        assert(doc.development.adapter == "postgres" and doc.development.port == 5433 and doc.development.database == "dev")
        assert(doc.defaults.port == 5432 and doc.empty == nil and doc["quoted key"] == "it's" and doc["1"] == "one")
        assert(json.encode({ 5, 6, year = 7 }) == '{"1":5,"2":6,"year":7}' and json.encode({ json.null }) == "[null]")
        local l = doc.list
        assert(l[1] == 1 and math.type(l[1]) == "integer" and l[2] == -2.5 and l[3] == 31 and l[4] == 15)
        assert(l[5] == math.huge and l[6] == yaml.null and l[7] == true and l[8] == "true" and l[9] == "x" and l[10] == 10 and l[11] == 1000.0)
        assert(#doc.nested == 2 and doc.nested[1].tags[2] == "y" and doc.text == "line 1\nline 2\n" and doc.folded == "a b\n")
        assert(yaml.decode("") == nil and yaml.decode("~") == nil and yaml.decode("plain") == "plain")
        -- Written strings must read back unchanged, also when they begin with a line break or hold Unicode breaks.
        for _, sample in ipairs({ "\n", "\n\n", "\n  indented\nnext", "line\n\n", "a\n  b\n ", "end \n", "a\194\133b",
            "a\226\128\168b\nc", "\239\187\191text", "\194\155x", "\239\191\191", "<<", "- x", "a: b", "tab\there\n" }) do
            local copy = yaml.decode(yaml.encode(json.object({ k = sample, list = json.array({ sample }), [sample] = 1 })))
            assert(copy.k == sample and copy.list[1] == sample and copy[sample] == 1, ("%q"):format(sample))
        end
        local all = yaml.decode_all("--- 1\n--- two\n--- ~\n")
        assert(#all == 3 and all[1] == 1 and all[2] == "two" and all[3] == yaml.null)
        local ok, err = pcall(yaml.decode, "a: [1, 2\nb: 3\n")
        assert(not ok and err:find("yaml: line", 1, true), err)
        assert(not pcall(yaml.decode, "a: *missing") and not pcall(yaml.decode, "? [a, b]\n: 1\n"))
        local value = { name = "srv", ports = { 80, 443 }, opts = { yes = "yes", empty = "", list = json.array({}) },
            script = "echo 1\necho 2\n", ratio = 0.5, ok = false, n = json.null, items = { { a = 1, b = "x: y" } } }
        local out = yaml.encode(value)
        assert(out:find('  "yes": "yes"\n', 1, true) and out:find("script: |\n  echo 1\n  echo 2\n", 1, true), out)
        assert(out:find("items:\n  - a: 1\n    b: \"x: y\"\n", 1, true), out)
        local back = yaml.decode(out)
        assert(back.name == "srv" and back.ports[2] == 443 and back.opts.yes == "yes" and back.opts.empty == "")
        assert(back.script == value.script and back.ratio == 0.5 and back.ok == false and back.n == nil and back.items[1].b == "x: y")

        local toml = require("toml")
        assert(not pcall(toml.decode, "a = [ 1 ]\n[a]\nb = 2\n") and not pcall(toml.decode, "a = []\n[[a]]\n"))
        local t = toml.decode([=[
# comment
title = "TOML \"test\" \u00e9"
literal = 'C:\path'
multi = """
first \
  second"""
lines = '''
raw\n'''
[owner]
name = "Tom"
dob = 1979-05-27T07:32:00-08:00
day = 1979-05-27
[database]
ports = [ 8000, 8001,
  8002, ]
enabled = true
limits = { max = 1_000, ratio = 0.75, hex = 0xff, oct = 0o17, bin = 0b101 }
"quoted.key" = 1
a.b.c = 2
[[products]]
name = "Hammer"
[[products]]
name = "Nail"
size = -1.5e3
[products.extra]
color = "gray"
]=])
        assert(t.title == 'TOML "test" é' and t.literal == "C:\\path" and t.multi == "first second" and t.lines == "raw\\n")
        assert(t.owner.dob == "1979-05-27T07:32:00-08:00" and t.owner.day == "1979-05-27")
        assert(#t.database.ports == 3 and t.database.ports[3] == 8002 and t.database.enabled == true)
        assert(t.database.limits.max == 1000 and t.database.limits.hex == 255 and t.database.limits.oct == 15 and t.database.limits.bin == 5)
        assert(t.database["quoted.key"] == 1 and t.database.a.b.c == 2 and math.type(t.database.limits.ratio) == "float")
        assert(#t.products == 2 and t.products[2].size == -1500.0 and t.products[2].extra.color == "gray")
        for _, bad in ipairs({ "a = 1\na = 2", "[x]\n[x]", "a = 01", "a = 1__0", "a = { b = 1 }\na.c = 2", "a = \"open", "a = [1 2]" }) do
            local good, problem = pcall(toml.decode, bad)
            assert(not good and problem:find("toml: line", 1, true), bad)
        end
        assert(select(2, pcall(toml.decode, "x = 1\ny = ?")):find("line 2", 1, true))

        local url = require("url")
        local u = url.parse("https://user:p%40ss@example.com:8443/a%20b/c?x=1&y=a+b&y=2#frag")
        assert(u.scheme == "https" and u.user == "user" and u.password == "p@ss" and u.host == "example.com" and u.port == 8443)
        assert(u.path == "/a%20b/c" and u.fragment == "frag" and url.decode(u.path) == "/a b/c")
        local q = url.query(u.query)
        assert(q.x == "1" and q.y[1] == "a b" and q.y[2] == "2")
        assert(url.parse("http://[::1]:8080/").host == "::1" and url.parse("http://[::1]:8080/").port == 8080)
        assert(url.build({ scheme = "http", host = "h", port = 81, path = "/p", query = { b = "x y", a = { "1", "2" } } })
            == "http://h:81/p?a=1&a=2&b=x%20y")
        assert(url.encode("a b/ü") == "a%20b%2F%C3%BC" and url.form({ k = "v" }) == "k=v")

        local version = require("version")
        assert(version.compare("1.2.10", "1.2.9") == 1 and version.compare("1.0", "1.0.0") == 0 and version.compare("v2", "2.0") == 0)
        assert(version.compare("1.0.0-rc.1", "1.0.0") == -1 and version.compare("1.0.0-alpha", "1.0.0-alpha.1") == -1)
        assert(version.compare("1.0.0-alpha.2", "1.0.0-alpha.10") == -1 and version.compare("1.0.0-beta", "1.0.0-alpha") == 1)
        assert(version.compare("6.1.7601.23403", "6.1.7601.17514") == 1 and version.compare("1.0+build5", "1.0") == 0)
        assert(table.concat(version.sort({ "1.10", "1.2", "1.9.1", "1.2-beta" }), " ") == "1.2-beta 1.2 1.9.1 1.10")
        assert(version.sort({ "1", "3", "2" }, true)[1] == "3")

        local uuid = require("uuid")
        local id = uuid()
        assert(id:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") and uuid() ~= id, id)
        print("documents OK")
    ]==] })
    assert(not failed and text:find("documents OK", 1, true), text)
end)

-- Digests match published vectors, zlib handles gzip streams, text converts encodings and line ends,
-- and archives are written, listed and read back, including a hand-built gzip tarball.
--@param none No arguments.
--@return nil No return value.
--@effect Writes files and archives in a test workspace.
--@error Raises when a digest, conversion, archive listing or member differs.
test("lua hash, zlib, text and archive libraries", function()
    local directory = util.join(scratch, "archive 包")
    assert(fsx.mkdirs(util.join(directory, "data\\sub")))
    assert(native.fs_write(util.join(directory, "data\\a.txt"), "alpha\n"))
    assert(native.fs_write(util.join(directory, "data\\sub\\b 文件.txt"), string.rep("beta ", 400)))
    local text, failed = tools.lua.run({ workspace = directory }, { code = [==[
        local hash = require("hash")
        assert(hash.md5("abc") == "900150983cd24fb0d6963f7d28e17f72" and hash.sha1("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d")
        assert(hash.sha256("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        assert(hash.sha512("abc"):sub(1, 16) == "ddaf35a193617aba" and hash.crc32("123456789") == 0xCBF43926)
        assert(hash.hmac("sha256", "key", "The quick brown fox jumps over the lazy dog")
            == "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")
        local big = string.rep("0123456789abcdef", 300000)
        assert(fs.write("big.bin", big))
        assert(hash.file("big.bin") == hash.sha256(big) and hash.file("big.bin", "md5") == hash.md5(big))
        assert(hash.file("big.bin", "crc32") == hash.crc32(big) and hash.file("missing.bin") == nil)
        assert(not pcall(hash.file, "big.bin", "sha3"))

        local zlib = require("zlib")
        local packed = zlib.gzip(big, 9)
        assert(packed:sub(1, 2) == "\31\139" and zlib.gunzip(packed) == big and zlib.decompress(zlib.compress(big)) == big)
        assert(zlib.decompress(zlib.gzip("one ") .. zlib.gzip("two")) == "one two" and zlib.inflate(zlib.deflate("raw data")) == "raw data")
        local none, problem = zlib.decompress(packed, 1000)
        assert(none == nil and problem:find("limit", 1, true))
        none, problem = zlib.decompress(packed:sub(1, 100))
        assert(none == nil and problem:find("truncated", 1, true) and zlib.decompress("junk") == nil)

        local text = require("text")
        assert(text.eol("a\r\nb\r\n") == "crlf" and text.eol("a\nb") == "lf" and text.eol("a\r\nb\n") == "mixed" and text.eol("x") == "none")
        assert(text.eol("a\r\nb\rc\n", "crlf") == "a\r\nb\r\nc\r\n" and text.eol("a\r\nb", "lf") == "a\nb")
        assert(text.decode("\255\254A\0\45\78") == "A中" and text.detect("\255\254A\0") == "UTF-16 LE")
        assert(text.decode("\130\160", "shift_jis") == "あ" and text.decode("\233", "windows-1252") == "é" and text.decode("\200", 1251) == "И")
        assert(text.encode("é", "cp1252") == "\233" and text.encode("中文", "GBK") == "\214\208\206\196")
        assert(text.encode("中", "cp1252") == nil and not pcall(text.decode, "x", "klingon"))
        assert(text.encode("A", "UTF-16 LE") == "\255\254A\0")

        assert(require("help") == help and require("fs") == fs)
        local archive = require("archive")
        local count, total, size = archive.zip("out.zip", { "data" })
        assert(count == 2 and total == 6 + 2000 and size < total, tostring(size))
        local list, format = archive.list("out.zip")
        assert(format:find("ZIP", 1, true) and #list == 2 and list[1].name == "data/a.txt" and list[2].name == "data/sub/b 文件.txt")
        assert(list[2].size == 2000 and list[2].type == "file" and list[1].mtime > 1700000000)
        assert(archive.read("out.zip", "DATA\\SUB\\B 文件.TXT") == string.rep("beta ", 400) and archive.read("out.zip", "data/a.txt") == "alpha\n")
        local nothing, why = archive.read("out.zip", "data/none.txt")
        assert(nothing == nil and why:find("no member", 1, true))
        assert(archive.read("out.zip", "data/sub/b 文件.txt", 100) == string.rep("beta ", 20))
        assert(archive.zip("flat.zip", { "data/a.txt", workspace .. "/big.bin" }, { base = "data", level = 0 }) == 2)
        assert(archive.list("flat.zip")[1].name == "a.txt" and archive.read("flat.zip", "big.bin") == big)
        -- Build a ustar header block for the hand-made tarball.
        --@param name string Member name.
        --@param body string Member contents (empty for links).
        --@param kind string Type flag: "0" file, "2" symbolic link.
        --@param link string|nil Link target.
        --@return string 512-byte header.
        local function header(name, body, kind, link)
            local fields = name .. string.rep("\0", 100 - #name) .. "0000644\0" .. "0000000\0" .. "0000000\0"
                .. string.format("%011o\0", #body) .. string.format("%011o\0", 1797237000) .. "        " .. kind
                .. (link or "") .. string.rep("\0", 100 - #(link or "")) .. "ustar\0" .. "00"
            fields = fields .. string.rep("\0", 512 - #fields)
            local sum = 0
            for i = 1, 512 do sum = sum + fields:byte(i) end
            return fields:sub(1, 148) .. string.format("%06o\0 ", sum) .. fields:sub(157)
        end
        local body = "tar member\n"
        local tar = header("dir/file.txt", body, "0") .. body .. string.rep("\0", 512 - #body)
            .. header("dir/link", "", "2", "file.txt") .. string.rep("\0", 1024)
        assert(fs.write("pack.tar.gz", zlib.gzip(tar)))
        local members = archive.list("pack.tar.gz")
        assert(#members == 2 and members[1].mtime == 1797237000 and members[2].type == "link" and members[2].target == "file.txt")
        assert(archive.read("pack.tar.gz", "dir/file.txt") == body and archive.read("pack.tar.gz", "dir/link") == "file.txt")
        assert(fs.write("note.log.gz", zlib.gzip("compressed log\n")) and archive.read("note.log.gz") == "compressed log\n")
        assert(archive.read("out.zip") == nil and archive.list("data/a.txt") == nil and archive.list("missing.zip") == nil)
        print("archive OK")
    ]==] })
    assert(not failed and text:find("archive OK", 1, true), text)
end)

-- Archives seldom say in which encoding their names are. Both readers show the names that were meant.
--@param none No arguments.
--@return nil No return value.
--@effect Writes archives in a test workspace.
--@error Raises when a name is garbled.
test("names in archives", function()
    -- Build a tar archive with one member of one byte per name.
    --@param entries table Lists of name bytes and optional pax name in UTF-8.
    --@param magic string Signature with version, which tells GNU tar from POSIX tar.
    --@return string Archive bytes.
    local function tar(entries, magic)
        -- Add one header with its contents.
        --@param name string Name bytes.
        --@param kind string Type flag.
        --@param body string Contents of less than one block.
        --@return string Two blocks of 512 bytes.
        local function member(name, kind, body)
            local fields = string.pack("c100c8c8c8c12c12c8c1c100c8c247", name, "0000644", "0000000", "0000000",
                ("%011o"):format(#body), ("%011o"):format(1797237000), "        ", kind, "", magic, "")
            local sum = 0
            for i = 1, 512 do sum = sum + fields:byte(i) end
            return fields:sub(1, 148) .. ("%06o\0 "):format(sum) .. fields:sub(157) .. body .. ("\0"):rep(512 - #body)
        end
        local out = {}
        for _, entry in ipairs(entries) do
            if entry[2] then
                local record = " path=" .. entry[2] .. "\n"
                out[#out + 1] = member("PaxHeader", "x", (#record + 2) .. record)
            end
            out[#out + 1] = member(entry[1], "0", "x")
        end
        return table.concat(out) .. ("\0"):rep(1024)
    end
    -- Build a ZIP archive without compression.
    --@param entries table Lists of name bytes and general purpose flags.
    --@return string Archive bytes.
    local function zip(entries)
        local out, directory, at = {}, {}, 0
        for _, entry in ipairs(entries) do
            local common = ("<I2I2I2I2I4I4I4I2I2"):pack(entry[2], 0, 0, 0x5D9D, native.script_digest("crc32", "x"), 1, 1, #entry[1], 0)
            out[#out + 1] = "PK\3\4\20\0" .. common .. entry[1] .. "x"
            directory[#directory + 1] = "PK\1\2\20\0\20\0" .. common .. ("<I2I2I2I4I4"):pack(0, 0, 0, 0, at) .. entry[1]
            at = at + #out[#out]
        end
        local list = table.concat(directory)
        return table.concat(out) .. list .. "PK\5\6" .. ("<I2I2I2I2I4I4I2"):pack(0, 0, #entries, #entries, #list, at, 0)
    end
    local plain, latin = "目录/约 说明.txt", "Informação Müller.txt"
    local gbk = native.text_ansi(plain, 936)
    local directory = util.join(scratch, "names")
    assert(fsx.mkdirs(directory))
    local cases = { ["utf8.tar"] = { tar({ { plain } }, "ustar  "), plain }, ["gbk.tar"] = { tar({ { gbk } }, "ustar  "), plain },
        ["git.tar"] = { tar({ { "a.txt", "a.txt" }, { plain } }, "ustar\00000"), plain },
        ["pax.tar"] = { tar({ { "x", latin } }, "ustar\00000"), latin },
        ["gbk.zip"] = { zip({ { gbk, 0 } }), plain }, ["utf8.zip"] = { zip({ { plain, 0 } }), plain },
        ["marked.zip"] = { zip({ { gbk, 0 }, { latin, 0x800 } }), latin } }
    -- The same rule on computers with other code pages: console and system page of western Europe, Japan and UTF-8.
    assert(native.text_name(gbk, 1252, 850) == plain and native.text_name(gbk, 65001, 65001) == plain)
    assert(native.text_name(native.text_ansi(latin, 850), 1252, 850) == latin and native.text_name(native.text_ansi(latin, 1252), 1252, 1252) == latin)
    assert(native.text_name(native.text_ansi("報告.txt", 932), 932, 932) == "報告.txt" and native.text_name(plain, 936, 936) == plain)
    for name, case in pairs(cases) do
        assert(native.fs_write(util.join(directory, name), case[1]))
        local parsed, issue = require("yaca.archive").inspect(case[1])
        assert(parsed, name .. ": " .. tostring(issue))
        local found = parsed.entries[#parsed.entries].path
        assert(found == case[2]:gsub("/", "\\"), name .. " is shown as " .. found)
        local text, failed = tools.lua.run({ workspace = directory }, { code = ([[
            local archive = require("archive")
            local list = archive.list(%q)
            print(list[#list].name, archive.read(%q, %q))]]):format(name, name, case[2]) })
        assert(not failed and text:find(case[2] .. "\tx", 1, true), name .. ": " .. text)
    end
end)

-- Read-only inspection reports this system, PE files and loopback network results consistently.
--@param none No arguments.
--@return nil No return value.
--@effect Opens a loopback listener and reads system information, the registry and the System event log.
--@error Raises when a structure field, registry value, PE property or connection result is missing.
test("lua windows, pe and network libraries", function()
    local driver = require("yaca.test")
    local port = driver.listen()
    local text, failed = tools.lua.run({ workspace = scratch }, { code = ([==[
        local win = require("win")
        local product, kind = win.reg("HKLM\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion", "ProductName")
        assert(type(product) == "string" and #product > 0 and kind == "REG_SZ")
        local key = win.reg("HKEY_LOCAL_MACHINE/SOFTWARE/Microsoft/Windows NT")
        local listed = false
        for _, name in ipairs(key.keys) do if name == "CurrentVersion" then listed = true end end
        assert(listed and type(key.values) == "table" and type(key.types) == "table")
        local current = win.reg("HKLM\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion")
        assert(current.values.ProductName == product and current.types.ProductName == "REG_SZ")
        assert(win.reg("HKLM\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion", "ProductName", "32") ~= nil)
        local none, message = win.reg("HKLM\\SOFTWARE\\yaca-missing-key")
        assert(none == nil and message:find("RegOpenKeyEx", 1, true) and not pcall(win.reg, "HKXX\\a"))
        local self = false
        for _, process in ipairs(win.processes()) do
            if process.name:lower() == "lua.exe" and process.path and process.memory and process.start then self = true end
        end
        assert(self)
        for _, window in ipairs(win.windows()) do
            assert((window.title ~= "" or window.class == "#32770") and window.pid > 0 and type(window.enabled) == "boolean"
                and window.width and window.minimized ~= nil and window.foreground ~= nil)
        end
        assert(#win.windows(4) == 0 and not pcall(win.windows, "x"))
        local services = win.services()
        assert(#services > 10 and services[1].name and services[1].display and services[1].state and services[1].kind == "service")
        assert(#win.services(true) > #services)
        -- The path of a driver opens as it is given.
        local files, opened = 0, 0
        for _, entry in ipairs(win.services(true)) do
            if entry.kind ~= "service" and entry.path and entry.path ~= "" then
                assert(entry.path:find("^%a:\\"), entry.name .. ": " .. entry.path)
                files = files + 1
                if fs.stat(entry.path) then opened = opened + 1 end
            end
        end
        assert(files > 20 and opened > files * 0.8, opened .. " of " .. files .. " drivers")
        local needed = false
        for _, service in ipairs(services) do
            for _, name in ipairs(service.depends or {}) do if name:lower() == "rpcss" then needed = true end end
        end
        assert(needed, "no service depends on RpcSs")
        local events, problem = win.events("System", { max = 3 })
        assert(events and #events <= 3, problem)
        for _, event in ipairs(events) do assert(event.time > 0 and event.source and event.type and event.id and type(event.strings) == "table") end
        local recent = win.events("Application", { max = 5, since = "2000-01-01", level = { "error", "warning" } })
        for _, event in ipairs(recent or {}) do assert(event.type == "error" or event.type == "warning" or event.type == "critical") end
        local info = win.info()
        assert(info.major >= 5 and info.uptime > 0 and info.memory.total > 0 and info.windows and info.system and info.temp)
        assert(info.memory_mb == info.memory.total // 1048576, "a 32-bit view of the memory: " .. info.memory_mb)
        local fixed = false
        for _, drive in ipairs(win.drives()) do if drive.kind == "fixed" and drive.total and drive.free then fixed = true end end
        assert(fixed)
        -- A computer without a battery has an empty list. Values the battery does not know are left out.
        local power = win.battery()
        assert(type(power.batteries) == "table" and (power.ac == nil or type(power.ac) == "boolean"))
        for _, battery in ipairs(power.batteries) do
            assert(battery.state == "charging" or battery.state == "discharging" or battery.state == "idle", battery.state)
            assert(battery.voltage_mv == nil or battery.voltage_mv > 1000, battery.voltage_mv)
            assert(battery.percent == nil or battery.percent >= 0 and battery.percent <= 110, battery.percent)
        end
        local fields = {}
        for _, list in ipairs({ win.processes(), services, events, win.drives(), { info, info.memory, power, key }, power.batteries }) do
            for _, item in ipairs(list) do for name in pairs(item) do fields[name] = true end end
        end
        for name in pairs(fields) do print("field " .. name) end

        local pe = require("pe")
        local exe = assert(pe.read(HOST))
        assert(exe.machine == "x86" and exe.bits == 32 and not exe.dll and exe.subsystem == "console" and exe.timestamp > 0)
        local kernel = false
        for _, item in ipairs(exe.imports) do if item.dll:upper() == "KERNEL32.DLL" and #item.functions > 10 then kernel = true end end
        assert(kernel and #exe.sections > 2)
        local dll = assert(pe.read(win.info().system .. "\\kernel32.dll"))
        local exported = false
        for _, name in ipairs(dll.exports) do if name == "CreateFileW" then exported = true end end
        assert(dll.dll and exported and dll.export_name:upper() == "KERNEL32.DLL" and dll.version.file:match("^%d+%.%d+%.%d+%.%d+$"))
        assert(dll.version.CompanyName and dll.version.FileDescription)
        local bad, why = pe.read("missing.exe")
        assert(bad == nil and why)
        assert(fs.write("fake.exe", "MZ" .. string.rep("\0", 100)))
        assert(select(2, pe.read("fake.exe")):find("not a PE file", 1, true))

        local net = require("net")
        local addresses = assert(net.resolve("localhost"))
        assert(#addresses >= 1)
        local elapsed, address = net.tcp("127.0.0.1", PORT, 3000)
        assert(elapsed and elapsed >= 0 and address == "127.0.0.1", address)
        local closed, reason = net.tcp("127.0.0.1", 1, 300)
        assert(closed == nil and reason:find("port 1", 1, true))
        assert(net.resolve("yaca-no-such-host.invalid") == nil and not pcall(net.tcp, "127.0.0.1", 0))
        print("system OK")
    ]==]):gsub("HOST", string.format("%q", native.fs_exe_path())):gsub("PORT", tostring(port)) })
    driver.finish()
    assert(not failed and text:find("system OK", 1, true), text)
    -- The help names every field, so that no script has to print a sample first.
    local notes, count = require("yaca.agent.scriptlib.manual").win, 0
    for name in text:gmatch("field (%S+)") do
        count = count + 1
        assert(notes:find("%f[%w_]" .. name .. "%f[^%w_]"), "the help does not mention " .. name)
    end
    assert(count > 40, count)
end)

-- Windows 2000 and systems for one language lack code pages that files name. Their bytes must not pass for text.
--@param none Takes the page of GB18030 away for a moment.
--@return nil No return value.
--@effect Replaces two native functions and restores them.
--@error Raises when text of GB18030 is not read by way of GBK or a missing page goes unnoticed.
test("encodings without a code page", function()
    local decode, ansi = native.text_decode, native.text_ansi
    -- Return the bytes as they are, like the real function does for a page that Windows lacks.
    --@param bytes string Encoded text.
    --@param page any Code page.
    --@return string Text, or the bytes.
    native.text_decode = function(bytes, page) return page == 54936 and bytes or decode(bytes, page) end
    -- Refuse the page.
    --@param text string UTF-8 text.
    --@param page any Code page.
    --@return string|nil Bytes, nil for the missing page.
    native.text_ansi = function(text, page) return page ~= 54936 and ansi(text, page) or nil end
    -- Use the libraries as a script does.
    --@param none Uses the replaced functions.
    --@return nil No return value.
    --@error Raises on a wrong or missing text.
    local ok, why = pcall(function()
        -- Leave paths as they are; none is used here.
        --@param path string Path.
        --@return string The same path.
        local load = require("yaca.agent.scriptlib").loader(function(path) return path end)
        local text, xml = load("text"), load("xml")
        equal(text.decode("\214\208\206\196", "gb18030"), "中文")
        equal(text.encode("中文", "gb18030"), "\214\208\206\196")
        equal(xml.parse('<?xml version="1.0" encoding="gb18030"?><a>\214\208</a>').value, "中")
        local value, reason = text.decode("\214\208", 12345)
        assert(value == nil and reason:find("12345", 1, true), tostring(value))
        equal(text.decode("plain", 12345), "plain")
        value, reason = text.encode("中", 12345)
        assert(value == nil and reason:find("12345", 1, true))
    end)
    native.text_decode, native.text_ansi = decode, ansi
    assert(ok, why)
end)

-- Event logs give the message of every source, take times as the logs show them, and refuse what they do not know.
--@param none No arguments.
--@return nil No return value.
--@effect Reads the System log and saves a part of it in the test folder where Windows has wevtutil.
--@error Raises for a missing message, a shifted time, a filter that is ignored or a silent empty answer.
test("lua event logs", function()
    if native.sys_info().major >= 6 then
        native.fs_mkdir(scratch)
        os.execute('wevtutil epl System "' .. util.join(scratch, "saved.evtx") .. '" "/q:*[System[(Level=4 or Level=0) and TimeCreated[timediff(@SystemTime) <= 864000000]]]" /ow:true >nul 2>nul')
    end
    for _, classic in ipairs({ "false", "true" }) do
        local text, failed = tools.lua.run({ workspace = scratch }, { code = ([==[
            local classic = CLASSIC
            local function events(options, log) options.classic = classic return assert(win.events(log or "System", options)) end
            local list = events({ max = 40 })
            assert(#list > 5)
            for index, event in ipairs(list) do
                assert(type(event.message) == "string" and event.level == event.type, event.source)
                assert(index == 1 or event.record < list[index - 1].record)
            end
            local services, texts = events({ source = "service control manager", max = 20 }), 0
            for _, event in ipairs(services) do
                assert(event.source == "Service Control Manager")
                if event.message ~= table.concat(event.strings, " | ") then texts = texts + 1 end
            end
            -- The older interface finds no text for sources that came with Vista.
            assert(classic or texts == #services, texts .. " of " .. #services)
            local middle = list[5]
            local shown = os.date("%Y-%m-%d %H:%M:%S", middle.time)
            local later = events({ since = shown, max = 1000 })
            assert(later[#later].time == middle.time and later[1].time >= list[1].time, #later)
            for _, event in ipairs(events({ before = shown, max = 5 })) do assert(event.time < middle.time) end
            assert(events({ since = os.date("!%Y-%m-%dT%H:%M:%SZ", middle.time), max = 1000 })[1].time >= list[1].time)
            local other
            for _, event in ipairs(list) do if event.id ~= middle.id then other = event.id end end
            for _, event in ipairs(events({ id = { middle.id, other }, max = 30 })) do assert(event.id == middle.id or event.id == other) end
            for _, event in ipairs(events({ id = middle.id, max = 5 })) do assert(event.id == middle.id) end
            for _, event in ipairs(events({ level = "Error, WARN", max = 20 })) do assert(event.level ~= "information") end
            for _, event in ipairs(events({ level = 3, max = 5 })) do assert(event.level == "warning") end
            assert(middle.date == shown, middle.date)
            local single = assert(win.events({ log = "System", limit = 7, level = { 1, 2, 3, 4 }, classic = classic }))
            assert(#single == 7 and single[1].level ~= "verbose", #single)
            local known, wrong = pcall(win.events, "System", { from = 1 })
            assert(not known and wrong:find("unknown option 'from'", 1, true), wrong)
            local ok, why = pcall(win.events, "System", { level = "bad" })
            assert(not ok and why:find("unknown level 'bad'", 1, true), why)
            assert(not pcall(win.events, "System", { id = "x" }) and not pcall(win.events, "System", { since = "soon" }))
            local absent, unknown = win.events("No such log", { classic = classic })
            assert(absent == nil and unknown:find("(Windows error", 1, true), unknown)
            if not classic and win.info().major >= 6 then
                local none, reason = win.events("No such log")
                assert(none == nil and reason:find("15007", 1, true), reason)
                assert(win.events("Microsoft-Windows-TaskScheduler/Operational", { max = 1 }))
                if fs.stat("saved.evtx") then
                    local saved = assert(win.events("saved.evtx", { max = 3 }))
                    assert(#saved == 3 and saved[1].level == "information" and saved[1].message ~= "", #saved)
                end
            end
            print("events OK", #services, texts)
        ]==]):gsub("CLASSIC", classic) })
        assert(not failed and text:find("events OK", 1, true) and not text:find("[win.events:", 1, true), text)
        text = tools.lua.run({ workspace = scratch }, { code = "local list, more = win.events('System', { classic = " .. classic
            .. " }) print(#list, more)" })
        assert(text:find("50\tnil", 1, true) and text:find("[win.events: without max these are the newest 50 only", 1, true), text)
        -- Without time left the search ends at once and says so.
        for _, limit in ipairs({ 0, 60000 }) do
            local list, reached = native.script_events("System", { source = "no such source", scan = 1000, limit = limit, classic = classic == "true" })
            assert(#list == 0 and (reached ~= nil) == (limit == 0), tostring(reached))
        end
    end
    -- Critical events count as errors, and a long list of ids or levels does not go beyond what Windows accepts.
    local many = {}
    for id = 1, 64 do many[id] = id end
    for _, count in ipairs({ 10, 11, 64 }) do
        assert(native.script_events("System", { ids = table.move(many, 1, count, 1, {}), since = 1, before = 4000000000, max = 3,
            levels = "critical,error,warning,information,verbose" }))
    end
end)

-- The startup list finds every place with its state and program, against a made-up system in the test folder.
--@param none No arguments.
--@return nil No return value.
--@effect Replaces functions of the native module during the check and writes the files of the made-up system.
--@error Raises for a missing, wrong or superfluous entry.
test("lua startup list", function()
    local startup = require("yaca.agent.scriptlib.startup")
    local root = util.join(scratch, "startup")
    local windows, programs = root .. "\\Windows", root .. "\\Program Files"
    -- Write a file of the made-up system.
    --@param path string Absolute path.
    --@param bytes string|nil Content.
    --@return nil No return value.
    --@effect Creates its folder.
    local function put(path, bytes)
        assert(fsx.mkdirs(util.dirname(path)))
        assert(native.fs_write(path, bytes or "x"))
    end
    for _, name in ipairs({ windows .. "\\System32\\svchost.exe", windows .. "\\System32\\userinit.exe", windows .. "\\explorer.exe",
        windows .. "\\System32\\own.dll", windows .. "\\System32\\tool.exe", windows .. "\\System32\\rundll32.exe", programs .. "\\Some Tool\\tool.exe",
        programs .. "\\Other\\other.dll", programs .. "\\nssm.exe", root .. "\\user\\desktop.ini", root .. "\\user\\note.cmd" }) do put(name) end
    -- Build a shortcut with a target in Unicode and arguments.
    --@param target string Path in ASCII.
    --@param arguments string Arguments in ASCII.
    --@return string Bytes of the .lnk file.
    local function link(target, arguments)
        local info = string.pack("<I4I4I4I4I4I4I4I4", 36, 1, 0, 36, 0, 36, 36 + #target + 1, 0) .. target .. "\0" .. target:gsub(".", "%0\0") .. "\0\0"
        info = string.pack("<I4", #info + 4) .. info
        return string.pack("<I4c16I4", 76, "", 1 | 2 | 4 | 32 | 128) .. ("\0"):rep(52) .. string.pack("<I2", 3) .. "abc" .. info
            .. string.pack("<I2", 2) .. "h\0i\0" .. string.pack("<I2", #arguments) .. arguments:gsub(".", "%0\0")
    end
    put(root .. "\\common\\Tool.lnk", link(programs .. "\\Some Tool\\tool.exe", "-tray"))
    put(root .. "\\common\\Broken.lnk", "L\0\0\0")
    -- Shortcuts without a stored path name the target with variables or from their own folder.
    local head = ("\0"):rep(16)
    put(root .. "\\common\\Env.lnk", string.pack("<I4c16I4", 76, head, 128) .. ("\0"):rep(52) .. string.pack("<I4I4c260", 788, 0xA0000001, "x")
        .. ("%ProgramFiles%\\nssm.exe"):gsub(".", "%0\0") .. ("\0"):rep(520 - 2 * #"%ProgramFiles%\\nssm.exe") .. "\0\0\0\0")
    local near = "..\\Program Files\\nssm.exe"
    put(root .. "\\common\\Near.lnk", string.pack("<I4c16I4", 76, head, 8 | 128) .. ("\0"):rep(52) .. string.pack("<I2", #near) .. near:gsub(".", "%0\0") .. "\0\0\0\0")
    -- Write a scheduled task.
    --@param name string Path below the task folder.
    --@param trigger string Trigger element.
    --@param command string Program.
    --@param enabled string|nil Text of the setting.
    --@return nil No return value.
    local function task(name, trigger, command, enabled)
        local text = '<?xml version="1.0" encoding="UTF-16"?><Task xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task"><Triggers><' .. trigger
            .. "><Enabled>true</Enabled></" .. trigger .. "></Triggers><Settings><Enabled>" .. (enabled or "true")
            .. "</Enabled></Settings><Actions><Exec><Command>" .. command .. "</Command><Arguments>/a</Arguments></Exec></Actions></Task>"
        put(windows .. "\\System32\\Tasks\\" .. name, "\xff\xfe" .. text:gsub(".", "%0\0"))
    end
    task("Vendor\\Update", "LogonTrigger", programs .. "\\Some Tool\\tool.exe", "false")
    task("Daily", "CalendarTrigger", programs .. "\\Some Tool\\tool.exe")
    task("Microsoft\\Windows\\Own", "BootTrigger", "%SystemRoot%\\System32\\tool.exe")
    local run, folders = "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run", "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Explorer\\"
    local node, services = "HKLM\\SOFTWARE\\Wow6432Node\\Microsoft\\Windows\\CurrentVersion\\Run", "HKLM\\SYSTEM\\CurrentControlSet\\Services\\"
    local store = "HKCU\\Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\CurrentVersion\\AppModel\\SystemAppData"
    local keys = {
        ["HKLM\\" .. run] = { A = programs .. "\\Some Tool\\tool.exe /x", B = "rundll32.exe \"" .. programs .. "\\Other\\other.dll\",Start", C = "gone.exe", D = 5, E = "other.dll /s" },
        ["HKCU\\" .. run] = { U = "gone.exe" },
        ["HKCU\\SOFTWARE\\Wow6432Node\\Microsoft\\Windows\\CurrentVersion\\Run"] = { U = "gone.exe", V = "gone2.exe" },
        [node] = { A = '"%ProgramFiles%\\Some Tool\\tool" -m' },
        ["HKLM\\" .. folders .. "StartupApproved\\Run"] = { A = "\3\0\0\0", B = "\2\0\0\0" },
        ["HKLM\\" .. folders .. "StartupApproved\\Run32"] = { A = "\2\0\0\0" },
        ["HKLM\\" .. folders .. "StartupApproved\\StartupFolder"] = { ["Tool.lnk"] = "\3\0\0\0" },
        ["HKLM\\" .. folders .. "User Shell Folders"] = { ["Common Startup"] = "%Made%\\common" },
        ["HKCU\\" .. folders .. "User Shell Folders"] = { Startup = root .. "\\user" },
        ["HKLM\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Winlogon"] = { Shell = "explorer.exe, extra.exe", Userinit = windows .. "\\system32\\userinit.exe," },
        ["HKLM\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Windows"] = { AppInit_DLLs = " " },
        [store] = {}, [store .. "\\Vendor.App_8wekyb3d8bbwe"] = {}, [store .. "\\Vendor.App_8wekyb3d8bbwe\\Start"] = { State = 1 }, [store .. "\\Vendor.App_8wekyb3d8bbwe\\Other"] = {},
        [services .. "Own\\Parameters"] = { ServiceDll = "%SystemRoot%\\System32\\own.dll" },
        [services .. "Guest\\Parameters"] = { ServiceDll = programs .. "\\Other\\other.dll" },
        [services .. "Guest"] = { DelayedAutoStart = 1 },
        [services .. "Wrapped\\Parameters"] = { Application = "C:\\app\\server.exe", AppParameters = "--port 1" },
    }
    local below = { [store] = { "Vendor.App_8wekyb3d8bbwe" }, [store .. "\\Vendor.App_8wekyb3d8bbwe"] = { "Start", "Other" } }
    local kept = {}
    local fake = {
        -- Answer from the made-up registry.
        --@param path string Key.
        --@param name string|nil Value name.
        --@return any Value, or the key without a name, nil when missing.
        --@return string|nil Message for a missing key.
        script_reg = function(path, name)
            local values = keys[path]
            if name then return values and values[name] end
            if not values then return nil, "missing" end
            local types = {}
            for key, value in pairs(values) do types[key] = type(value) == "string" and "REG_SZ" or "REG_DWORD" end
            return { keys = below[path] or {}, values = values, types = types }
        end,
        -- Name the made-up services.
        --@param none No arguments.
        --@return table Services.
        script_services = function()
            local host = windows .. "\\system32\\svchost.exe -k netsvcs"
            return { { name = "Own", display = "Own service", start = "auto", state = "running", path = host }, { name = "Guest", start = "auto", state = "stopped", path = host },
                { name = "Wrapped", start = "auto", state = "running", pid = 40, path = programs .. "\\nssm.exe" }, { name = "Manual", start = "demand", state = "stopped", path = host } }
        end,
        -- Name the made-up processes.
        --@param none No arguments.
        --@return table Processes.
        script_processes = function()
            return { { path = programs:upper() .. "\\SOME TOOL\\TOOL.EXE", memory = 100 }, { path = programs .. "\\Some Tool\\tool.exe", memory = 20 }, { name = "closed" },
                { pid = 40, ppid = 4, path = programs .. "\\nssm.exe", memory = 1, start = 10 }, { pid = 41, ppid = 40, memory = 7, start = 11 }, { pid = 42, ppid = 41, memory = 9 },
                { pid = 43, ppid = 40, memory = 500, start = 9 }, { pid = 50, ppid = 4, path = programs .. "\\nssm.exe", memory = 300 } }
        end,
        -- Describe a 64-bit Windows 10.
        --@param none No arguments.
        --@return table Version.
        sys_info = function() return { major = 10, minor = 0, wow64 = true } end,
        -- Answer the variables of the made-up system.
        --@param name string Variable.
        --@return string|nil Value.
        env_get = function(name) return ({ systemroot = windows, programw6432 = programs, made = root, path = "relative;" .. programs .. "\\Other" })[name:lower()] end,
    }
    for name, replacement in pairs(fake) do kept[name], native[name] = native[name], replacement end
    local pe = {
        -- Name the maker by the folder.
        --@param path string Program.
        --@return table Description.
        read = function(path) return { version = { CompanyName = path:find("\\Windows\\", 1, true) and "Microsoft Corporation" or "Maker", FileDescription = "About" } } end,
    }
    local ok, list = pcall(startup.list, pe, false)
    local whole, every = pcall(startup.list, pe, true)
    fake.sys_info = native.sys_info
    -- Describe Windows XP, which has no such task files.
    --@param none No arguments.
    --@return table Version.
    native.sys_info = function() return { major = 5, minor = 1 } end
    local early, old = pcall(startup.list, pe, false)
    for name, original in pairs(kept) do native[name] = original end
    assert(ok, list)
    assert(whole, every)
    assert(early, old)
    local lines = {}
    for _, entry in ipairs(list) do
        lines[#lines + 1] = table.concat({ entry.kind, entry.name, tostring(entry.enabled), entry.missing and "missing" or util.basename(entry.path or "-"), entry.maker or "-",
            tostring(entry.memory), entry.runs or (entry.delayed and "delayed") or "" }, " ")
    end
    equal(table.concat(lines, "\n"), table.concat({
        "run A false tool.exe Maker 120 ", "run B true other.dll Maker nil ", "run C true missing - nil ", "run E true other.dll Maker nil ", "run A true tool.exe Maker 120 ",
        "folder Broken.lnk true - - nil ", "folder Env.lnk true nssm.exe Maker 301 ", "folder Near.lnk true nssm.exe Maker 301 ", "folder Tool.lnk false tool.exe Maker 120 ", "logon Shell true explorer.exe Microsoft Corporation nil ",
        "run U true missing - nil ", "run V true missing - nil ",
        "folder note.cmd true note.cmd Maker nil ", "app Vendor.App false - - nil ", "service Guest true other.dll Maker nil delayed",
        "service Wrapped true nssm.exe Maker 17 C:\\app\\server.exe --port 1", "task \\Vendor\\Update false tool.exe Maker 120 " }, "\n"))
    equal(list[9].command, '"' .. programs .. '\\Some Tool\\tool.exe" -tray')
    equal(list.windows .. " " .. #every - #list .. " " .. every.windows .. " " .. tostring(list.gaps), "2 2 0 nil")
    assert(old.gaps:find("scheduled tasks are not read", 1, true) and #old < #list, old.gaps)
    for key in pairs(list) do assert(math.type(key) == "integer", key) end
    -- On the real system the list is complete enough to be useful, and the help names every field.
    local text, failed = tools.lua.run({ workspace = scratch }, { code = [==[
        local list, more = win.startup(true)
        assert(more == nil and list.windows == 0)
        local kinds, fields = {}, {}
        for _, entry in ipairs(list) do
            kinds[entry.kind] = (kinds[entry.kind] or 0) + 1
            assert(type(entry.name) == "string" and type(entry.enabled) == "boolean" and type(entry.where) == "string", entry.name)
            for field in pairs(entry) do fields[field] = true end
        end
        assert(kinds.service > 5, kinds.service)
        local own = win.startup()
        assert(own.windows > 0 and #own + own.windows == #list, #own .. " " .. own.windows .. " " .. #list)
        for field in pairs(fields) do print("field " .. field) end
    ]==] })
    assert(not failed and text:find("field command", 1, true), text)
    -- Without the rights of an administrator a remark on closed task folders follows.
    for field in text:gmatch("field ([%w_]+)") do
        assert(require("yaca.agent.scriptlib.manual").win:find("%f[%w_]" .. field .. "%f[^%w_]"), "the help does not mention " .. field)
    end
    -- The 32-bit part of the registry has its own programs. Asked for by its name it must not answer with the 64-bit part.
    if native.sys_info().wow64 then
        local tail = "Microsoft\\Windows\\CurrentVersion\\Uninstall"
        -- Name the keys below a key.
        --@param ... string Arguments of script_reg.
        --@return string Names, one per line.
        local function names(...) return table.concat(assert(native.script_reg(...)).keys, "\n") end
        local narrow = names("HKLM\\SOFTWARE\\" .. tail, nil, "32")
        equal(names("HKLM\\SOFTWARE\\Wow6432Node\\" .. tail), narrow)
        equal(names("HKLM/software/wow6432node/" .. tail:gsub("\\", "/")), narrow)
        assert(narrow ~= names("HKLM\\SOFTWARE\\" .. tail))
        assert(native.script_reg("HKLM\\SOFTWARE\\Wow6432Node") and native.script_reg("HKCR\\Wow6432Node\\CLSID"))
    end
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
    session.messages = { { role = "user", content = "hi" } }
    assert(require("yaca.agent.history").append(session.messages, {
        text = "", tool_calls = { { id = "1", name = "list", arguments = "{}" } } }))
    assert(sessions.save(data, session))
    local loaded = sessions.load(data, session.id)
    equal(loaded.title, session.title, "title")
    equal(loaded.messages[2].tool_calls[1].name, "list", "tool calls")
    equal(loaded.messages[3].tool_call_id, "1")
    assert(loaded.messages[3].is_error and loaded.messages[3].content:find("Interrupted"))
    local path = assert(sessions.path(data, session.id))
    local original = assert(native.fs_read(path))
    local context = require("yaca.context")
    assert(not pcall(context.decode, (original:gsub("<Tool>list</Tool>", "<Tool>read</Tool>"))))
    assert(not pcall(context.decode, (original:gsub('<Call>', '<Call extra="unknown">'))))
    assert(not pcall(context.decode, (original:gsub('<Message seq="3".-</Message>', ''))))
    assert(not pcall(context.decode, (original:gsub('<Id>%x+</Id>', '', 1))))
    loaded.messages[3] = nil
    assert(not sessions.save(data, loaded) and native.fs_read(path) == original)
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
    placeholder.title = "普通标题"
    assert(sessions.save(data, placeholder))
    equal(placeholder.id, before, "title text must not implicitly move a file")
    assert(sessions.save(data, placeholder, "恢复标题"))
    assert(placeholder.id ~= before and not sessions.path(data, before))
    equal(sessions.load(data, placeholder.id).hash, stable)
    equal(placeholder.title, "恢复标题")
    assert(sessions.delete(data, assert(sessions.prepare_delete(data, sessions.list(data)[1]))))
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
    assert(sessions.delete(data, assert(sessions.prepare_delete(data, sessions.list(data)[1]))))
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
    assert(sessions.delete(data, assert(sessions.prepare_delete(data, sessions.list(data)[1]))))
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
    equal(ini.get(first.document, "Yaca", "Format"), "1")
    equal(ini.get(first.document, "Interface", "LightStart"), "07:15")
    local text = "; user comment\r\n[Yaca]\r\nFormat=1\r\n[Connection.1]\r\nName=chosen\r\nPrivate=kept\r\n"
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
    for _, invalid in ipairs({ "[Yaca]\r\nFormat=0", "[Model]\nName=a\nName=b", "bad", "\255" }) do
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
    assert(updates.newer("v1.10", "1.9") and updates.newer("2.0", "1.99"))
    for _, tag in ipairs({ "v1.0", "0.9", "v1.1-beta", "v1.02", "1.1+data", "2.0/dir", "v2.0.0",
        "v2", "2.00", "65536.0", "2.65536" }) do
        assert(not updates.newer(tag, "1.0"))
    end
    local response = { status = 200, body = '{"tag_name":"v1.2","prerelease":false,"draft":false,'
        .. '"assets":[{"name":"yaca.exe","state":"uploaded","size":42}]}' }
    equal(updates.parse(response), "1.2")
    for _, body in ipairs({ "invalid", "null", response.body:gsub("false", "true"),
        (response.body:gsub("yaca.exe", "other.exe")) }) do
        assert(not updates.parse({ status = 200, body = body }))
    end
    local _, missing = updates.parse({ status = 404 })
    equal(missing, "update_empty")
    local root = util.join(scratch, "update-" .. util.hex(native.random_bytes(4)))
    local settings = assert(config.load(root))
    settings.api_key, settings.automatic = "never-send-this", false
    local state = { current = "1.0", settings = settings }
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
    equal(settings.latest, "1.2")
    -- A renamed project answers with its new address. No other server is asked, and a circle ends.
    for _, case in ipairs({ { "https://api.github.com/repositories/1/releases/latest", 2, "1.2" }, { "https://example.com/x", 1, "" },
        { false, 4, "" } }) do
        local asked = 0
        settings.latest = ""
        -- Redirect the first request, or every one.
        --@param options table HTTP options.
        --@return table Simulated redirection or release.
        --@effect Counts the requests.
        http.request = function(options)
            asked = asked + 1
            if asked > 1 and case[1] then return response end
            return { status = 301, headers = { location = case[1] or updates.URL }, body = "" }
        end
        ok, result = pcall(updates.check, state)
        http.request = old
        assert(ok and result and asked == case[2] and settings.latest == case[3], asked .. " " .. settings.latest)
    end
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
    assert(native.fs_write(util.join(root, "config.ini"), "[Yaca]\r\nFormat=1\r\n[Interface]\r\nTheme=bad\r\nLightStart=oops\r\nLightEnd=05:00\r\n"))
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

-- Check adaptive date display across month and year boundaries with a fixed local reference.
--@param none Uses synthetic local times and restores the previous display preferences.
--@return nil No return value.
--@effect Temporarily selects the three conversation date formats.
--@error Rejects truncated seconds or a date chosen using the wrong calendar boundary.
test("message time and calendar boundaries", function()
    local timeline = require("yaca.ui.timeline")
    local saved = timeline.prefs
    local today = os.time({ year = 2026, month = 3, day = 12, hour = 12, min = 34, sec = 56 })
    local yesterday = os.time({ year = 2026, month = 3, day = 11, hour = 13, min = 14, sec = 15 })
    local month = os.time({ year = 2026, month = 2, day = 15, hour = 8, min = 9, sec = 10 })
    local year = os.time({ year = 2025, month = 12, day = 31, hour = 8, min = 9, sec = 10 })
    timeline.prefs = { date_style = 1, message_date = 1 }
    local a, b = timeline.when(today, today), timeline.when(yesterday, today)
    local c, d = timeline.when(month, today), timeline.when(year, today)
    local first = timeline.when(today, today, true)
    local head = {}
    for i, stamp in ipairs({ today, yesterday, month, year }) do head[i] = timeline.brief(stamp, today) end
    local half = os.time({ year = 2026, month = 3, day = 11, hour = 23, min = 59, sec = 59 })
    timeline.prefs = { date_style = 3, message_date = 1, clock12 = true }
    local other = timeline.brief(half, today)
    timeline.prefs = { date_style = 1, message_date = 1 }
    timeline.prefs.message_date = 2
    local full = timeline.when(today, today)
    timeline.prefs.message_date = 3
    local time = timeline.when(year, today)
    timeline.prefs = saved
    equal(a, "12:34:56")
    assert(b:find("11", 1, true) and b:find("13:14:15", 1, true))
    equal(c, "02-15 08:09:10")
    assert(first:find("12", 1, true) and first:find("12:34:56", 4, true), "the first message of a new day needs its date")
    equal(table.concat(head, "|"), "12:34:56|03-11 13:14|02-15 08:09|2025-12-31")
    equal(other, "11/03 11:59 PM")
    equal(d, "2025-12-31 08:09:10")
    equal(full, "2026-03-12 12:34:56")
    equal(time, "08:09:10")
end)

-- Check custom wire choices, URL completion and preservation of nonstandard routes.
--@param none Uses example authorities without contacting any service.
--@return nil No return value.
--@error Rejects malformed identifiers, duplicate suffixes or a changed explicit path.
test("custom reasoning levels and endpoints", function()
    local profiles = require("yaca.providers.catalog")
    local row = { protocol = "openai", variant = "custom", endpoint = "http://localhost:9999/v1/",
        effort = "deep-v2", effort_levels = "low,deep-v2,high" }
    equal(profiles.endpoint(row), "http://localhost:9999/v1/chat/completions")
    equal(profiles.effort(row), "deep-v2")
    row.endpoint, row.protocol = "https://local.example/proxy/v1?k=x", "anthropic"
    equal(profiles.endpoint(row), "https://local.example/proxy/v1/messages?k=x")
    row.endpoint = "https://local.example"
    equal(profiles.endpoint(row), "https://local.example/v1/messages")
    row.auto_endpoint = "0"
    equal(profiles.endpoint(row), row.endpoint)
    row.auto_endpoint, row.endpoint = "1", "https://local.example/explicit/path"
    equal(profiles.endpoint(row), row.endpoint)
    assert(not profiles.custom_levels('bad<value'))
    equal(#profiles.custom_levels("deep,deep,default"), 2)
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

-- Keep the orbit delayed for quick responses, distinguish both speakers and stop for approval.
--@param none Uses the actual expression evaluator at chosen times within one revolution.
--@return nil No return value.
--@error Rejects premature motion, a moving approval, incorrect speech ownership or leaked activity.
test("independent planet and satellite activity", function()
    local motion = require("yaca.ui.motion")
    equal(motion.pose("waiting", 249, 0), 0)
    equal(motion.pose("waiting", 1850, 0), 0.5)
    equal(motion.pose("waiting", 1550, 0, true), 0.5)
    equal(motion.pose("waiting", 3450, 0), 0)
    local _, _, _, _, planet, moon = motion.pose("speaking", 140, 0, true)
    assert(moon > 1 and planet == 0.5)
    local _, _, _, _, _, _, next_frame = motion.pose("approval", 900, 0)
    equal(next_frame, 0)
    equal(motion.quiet({ busy = true, approval = {} }), "approval")
    equal(motion.quiet({ side = true, active = true }), "waiting")
    equal(motion.quiet({ side = true, active = false, busy = true }), "idle")
end)

-- Replay the previously failing quiet interval with independent clocks and no real window.
--@param none Uses temporary clock, timer and orbit bindings.
--@return nil No return value.
--@effect Replaces and restores the test process's timing and drawing functions.
--@error Rejects duplicate timers, activity loss after 520 ms or a timer surviving cancellation.
test("side request stays active during a pause", function()
    local motion, scheduler = require("yaca.ui.motion"), require("yaca.sched")
    local clock, draw, after = native.now_ms, native.ui_orbit, scheduler.after
    local now, callback, held = 0, nil, false
    -- Read the controlled test time.
    --@param none Uses the current synthetic tick.
    --@return integer Elapsed milliseconds.
    native.now_ms = function() return now end
    -- Model a visible satellite or a drag temporarily suppressing presentation.
    --@param ... any Arguments supplied to the native orbit renderer.
    --@return boolean Animation enabled.
    --@return boolean Local session.
    --@return boolean Whether drag capture prevents presentation.
    --@error Rejects a primary pose submitted to the satellite control.
    native.ui_orbit = function(...)
        assert(select(9, ...))
        return true, false, held
    end
    -- Retire a pending frame.
    --@param none Uses the test timer slot.
    --@return nil No return value.
    --@effect Clears the scheduled callback.
    local function disarm() callback = nil end
    -- Emulate the scheduler's one-shot timer.
    --@param delay integer Requested interval in milliseconds.
    --@param fn function Next animation frame.
    --@return function Cancellation hook.
    --@effect Stores the single pending callback.
    --@error Rejects queued duplicate frames.
    scheduler.after = function(delay, fn)
        assert(not callback and delay > 0)
        callback = fn
        return disarm
    end
    -- Run one scheduled frame after advancing the clock.
    --@param at integer New elapsed time in milliseconds.
    --@return nil No return value.
    --@effect Clears the old timer before allowing the next one to be armed.
    --@error Fails on missing callbacks.
    local function advance(at)
        local next_frame = assert(callback)
        callback, now = nil, at
        next_frame()
    end
    -- Drive the independent request across a quiet period, drag and hide.
    --@param none Uses only the temporary timing hooks.
    --@return nil No return value.
    --@effect Samples local poses without touching any real window.
    --@error Rejects invalid transitions or duplicate presentation.
    local function exercise()
        local side = { hero = 1, shown = true, side = true, active = true }
        motion.set(side, "speaking")
        motion.set(side, "speaking")
        advance(521)
        equal(side.motion, "waiting")
        local pose = side.pose
        held = true
        advance(900)
        equal(side.pose, pose)
        held = false
        advance(1200)
        assert(side.pose[1] > 0)
        motion.stop(side)
        assert(not callback)
        side.reduced = true
        motion.set(side, "waiting")
        assert(side.motion == "static" and not callback)
    end
    local ok, err = pcall(exercise)
    native.now_ms, native.ui_orbit, scheduler.after = clock, draw, after
    assert(ok, err)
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
        { role = "tool", content = "Access denied", is_error = true },
        { role = "tool", content = require("yaca.agent.history").INTERRUPTED, is_error = true },
        { role = "tool", content = "log" },
    }, "stream", 100)
    assert(#excerpt <= 100 and utf8.len(excerpt))
    assert(excerpt:find("log") and excerpt:find("stream") and not excerpt:find("hidden") and not excerpt:find("Interrupted"))
    assert(excerpt:find("tool failed: Access denied", 1, true), excerpt)
end)

-- Verify that read, write and external edit all reject the same malformed profile list.
--@param none Uses a temporary profile with no actual credentials.
--@return nil No return value.
--@effect Writes isolated INI samples and checks that rejected input is never rewritten.
--@error Rejects numbering gaps, stale credentials or inconsistent validation.
test("one numbered INI profile layout", function()
    local directory = util.join(scratch, "numbered-profiles")
    local current = assert(config.load(directory))
    local prefix = "[Yaca]\r\nFormat=1\r\n"
    local one = "[Connection.1]\r\nName=one\r\nTimeoutSeconds=87\r\nProxyUrl=fixture-one\r\n"
    local two = "[Connection.2]\r\nName=two\r\nProtocol=anthropic\r\nTimeoutSeconds=52\r\nProxyUrl=fixture-two\r\n"
    for _, invalid in ipairs({ "[Yaca]\nFormat=2\n[Model]\nName=old", "[Connection.1]\nName=none",
        prefix .. two, prefix .. "[Connection.01]\nName=x", prefix .. one .. one,
        prefix .. "[Connection.1]\nProtocol=unknown", prefix .. "[Connection.1]\nApiKey=a\nProtectedKey=b",
        prefix .. "[Agent]\nMaxSteps=0", prefix .. "[Model]\nName=ignored" }) do
        assert(not config.replace(current, current.source, invalid))
        assert(native.fs_write(current.path, invalid))
        assert(not config.load(directory) and not config.adopt(current) and native.fs_read(current.path) == invalid)
    end
    assert(native.fs_write(current.path, prefix .. two .. one))
    assert(config.adopt(current))
    assert(current.model == "one" and current.timeout == 87 and current.proxy == "fixture-one")
    local alt = current.alternatives[1]
    assert(alt.model == "two" and alt.timeout == 52 and alt.proxy == "fixture-two" and alt.protocol == "anthropic")
    assert(config.change(current, { alternatives = {} }))
    assert(not current.source:find("[Connection.2]", 1, true))
    assert(not current.source:find("fixture-two", 1, true))
    assert(config.load(directory).source == current.source)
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
    assert(not final.source:find("[Connection.2]", 1, true) and not final.source:find("[Model]", 1, true))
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
    -- Return what the model reads about the command line tool.
    --@param shells table Shells found on this computer.
    --@return string|nil Description sent with a request, or nil when the tool is not offered.
    local function command_line(shells)
        for _, definition in ipairs(tools.definitions("standard", nil, shells)) do
            if definition.name == "exec" then return definition.description end
        end
    end
    assert(command_line({ powershell = "powershell" }):find("to the powershell tool", 1, true))
    assert(command_line({ pwsh = "pwsh" }):find("to the pwsh tool", 1, true))
    assert(not command_line({}):find("PowerShell", 1, true), "mentions a tool that is not offered")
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
assert(loadfile("test/sounds.lua"))(test)
assert(loadfile("test/document_tools.lua"))(test, equal, scratch)
assert(loadfile("test/tool_process.lua"))(test, equal, scratch)
assert(loadfile("test/connection.lua"))(test, equal, scratch)
assert(loadfile("test/earlier.lua"))(test, equal)
assert(loadfile("test/protocol_cases.lua"))(test, equal)
assert(loadfile("test/agent_loop.lua"))(test, equal, scratch)
assert(loadfile("test/audit.lua"))(test, equal, scratch)
assert(loadfile("test/migration.lua"))(test, equal, scratch)
assert(loadfile("test/legacy.lua"))(test, equal, scratch)
assert(loadfile("test/publication.lua"))(test, equal, scratch)
assert(loadfile("test/media.lua"))(test, equal, scratch)

print(string.format("tests: %d passed, %d failed", passed, failed))
for _, line in ipairs(failures) do print("  FAIL " .. line) end
os.exit(failed == 0 and 0 or 1)
