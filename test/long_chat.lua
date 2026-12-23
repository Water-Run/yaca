--[[
Author: WaterRun
Date: 2026-12-23
File: long_chat.lua
Description: Exercise a paged conversation with a compact model view, measure the real UI and verify all original messages after a loopback turn.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local n = require("yaca.native")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local op = f.op
local turns = assert(math.tointeger(tonumber(arg[2] or "420")))
local repeats = assert(math.tointeger(tonumber(arg[3] or "32")))
assert(turns >= 200 and turns <= 5000 and repeats >= 1 and repeats <= 600)

-- Return milliseconds measured by the test host across a potential timer wrap.
--@param start integer Reference tick.
--@return integer Elapsed milliseconds.
local function elapsed(start)
    return util.elapsed_ms(start, n.now_ms())
end

-- Check first paint, browsing, draft retention and the actual POST for a reopened large chat.
--@param root string Isolated test installation.
--@param data string Disposable profile.
--@return nil No results.
--@effect Creates a synthetic Context, launches the packaged application and answers one local request.
--@error Fails on a missing, duplicated or reordered page, excessive replay, lost draft or changed model context.
f.case("Large conversation paging", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en", "[Sound]\r\nEnabled=0\r\n")
    local chat = sessions.new(root)
    chat.title, chat.facts = "Long record", {}
    local body = ("Test rows with markup & Unicode 中文. No external files. \n"):rep(repeats)
    for i = 1, turns do
        chat.facts[2*i-1] = {role="user", content="Question_" .. i .. "_"}
        chat.facts[2*i] = {role="assistant", content="Answer_" .. i .. "_\n" .. body}
    end
    chat.messages = {{role="user", summary=true, content="COMPACT_VIEW"}, {role="assistant", content="Ready"},
        chat.facts[2*turns-1], chat.facts[2*turns]}
    assert(sessions.save(data, chat))
    local path = assert(sessions.path(data, chat.id))
    local bytes = assert(n.fs_stat(path)).size
    local start = n.now_ms()
    f.start(root, "--reopen", root, chat.title)
    local main = f.control(nil, nil, chat.title .. "  -  yaca")
    local reader, input = f.rich(main), f.control(main, "Edit")
    assert(op(input, "sync") == 1, "input did not respond within three seconds")
    assert(op(reader, "length") < 120000, "unbounded history replay")
    local text = op(reader, "text")
    print("open", turns, "bytes", bytes, "ms", elapsed(start), "cpu_ms", op(main, "cpu") / 10000, "display_bytes", #text)
    io.stdout:flush()
    assert(text:find("Answer_" .. turns .. "_", 1, true), "missing tail")
    assert(#text < 120000 and not text:find("Question_1_", 1, true), "unbounded history replay")
    local earlier = f.control(main, "Button", "Earlier")
    local later = f.control(main, "Button", "Later")
    local latest = f.control(main, "Button", "Latest")
    local draft = "new question"
    op(input, "text", draft)
    local first = tonumber(text:match("Question_(%d+)_"))
    assert(first and first > 1 and op(earlier, "enabled") == 1)
    local tick = n.now_ms()
    assert(op(earlier, "click") == 1)
    local old = f.expect(main, "Answer_" .. (first-1) .. "_")
    assert(not old:find("Question_" .. first .. "_", 1, true))
    print("earlier_ms", elapsed(tick))
    -- Legacy replies have no saved timestamp. A different wall second must not change their text.
    f.wait(1100)
    assert(op(later, "click") == 1)
    assert(f.expect(main, "Answer_" .. turns .. "_") == text, "replay changed a legacy message")
    assert(op(earlier, "click") == 1)
    f.expect(main, "Answer_" .. (first-1) .. "_")
    assert(op(latest, "click") == 1)
    assert(f.expect(main, "Answer_" .. turns .. "_") == text)
    assert(op(input, "text") == draft and n.fs_stat(path).size == bytes)
    assert(op(earlier, "click") == 1)
    f.expect(main, "Answer_" .. (first-1) .. "_")
    local send = f.control(main, "Button", "Send")
    tick = n.now_ms()
    assert(op(send, "click") == 1)
    local peer, request = f.request()
    print("to_post_ms", elapsed(tick))
    assert(#request.messages == 6 and request.messages[2].content == "COMPACT_VIEW")
    assert(request.messages[6].content == draft and request.messages[5].content == chat.facts[2*turns].content)
    tick = n.now_ms()
    f.answer(peer, f.stream("openai", "FRESH_FINAL_REPLY"))
    f.expect(main, "FRESH_FINAL_REPLY")
    print("response_to_text_ms", elapsed(tick))
    f.finished(main, "FRESH_FINAL_REPLY")
    print("response_to_idle_ms", elapsed(tick), "gdi", op(main, "gdi"))
    assert(not f.wire.request(180))
    -- An appended turn can make the live page longer than a fresh backward scan would choose.
    local boundary = assert(tonumber(op(reader, "text"):match("Question_(%d+)_")))
    assert(op(earlier, "click") == 1)
    f.expect(main, "Answer_" .. (boundary-1) .. "_")
    assert(op(later, "click") == 1)
    assert(f.expect(main, "FRESH_FINAL_REPLY"):find("Question_" .. boundary .. "_", 1, true), "page gap after append")
    op(main, "close")
    f.exit(0)
    local saved = assert(sessions.load(data, chat.id))
    assert(#saved.facts == #chat.facts + 2 and #saved.messages == 6)
    for i, original in ipairs(chat.facts) do assert(saved.facts[i].content == original.content) end
    assert(saved.facts[#saved.facts].content == "FRESH_FINAL_REPLY")
end)
