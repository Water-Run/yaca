--[[
Author: WaterRun
Date: 2026-12-28
File: long_chat.lua
Description: Scroll up through a long conversation with a compact model view, add earlier messages on request, measure the real UI and verify all original messages after a loopback turn.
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

-- Activate the first line of the transcript, which adds the messages before it.
--@param main integer Main window.
--@param reader integer Transcript window.
--@param marker string Text of a message that must appear.
--@return string Transcript after the addition.
--@return integer Milliseconds from the click to the new text.
--@effect Scrolls to the top and clicks one line.
--@error Raises when the line is missing or the messages do not appear.
local function load_more(main, reader, marker)
    op(reader, "scrollbar", 6)
    f.wait(60)
    assert(op(reader, "text"):find("^[^\r\n]*Load more"), "no request for earlier messages at the top")
    local tick = n.now_ms()
    op(reader, "point", 1, 60, 14)
    local text = f.expect(main, marker)
    return text, elapsed(tick)
end

-- Check first paint, continuous scrolling, draft retention and the actual POST for a reopened long chat.
--@param root string Isolated test installation.
--@param data string Disposable profile.
--@return nil No results.
--@effect Creates a synthetic Context, launches the packaged application and answers one local request.
--@error Fails on a missing, duplicated or reordered message, excessive replay, a moved reader, a lost draft
-- or a changed model context.
f.case("Long conversation scrolling", function(root, data)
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
    chat.compactions = 3
    assert(sessions.save(data, chat))
    local path = assert(sessions.path(data, chat.id))
    local bytes = assert(n.fs_stat(path)).size
    local start = n.now_ms()
    f.start(root, "--reopen", root, chat.title)
    local main = f.control(nil, nil, chat.title .. "  -  yaca")
    local reader, input = f.rich(main), f.control(main, "Edit")
    assert(op(input, "sync") == 1, "input did not respond within three seconds")
    local text = op(reader, "text")
    print("open", turns, "bytes", bytes, "ms", elapsed(start), "cpu_ms", op(main, "cpu") / 10000, "display_bytes", #text)
    io.stdout:flush()
    assert(text:find("Answer_" .. turns .. "_", 1, true), "missing tail")
    assert(#text < 240000 and not text:find("Question_1_", 1, true), "unbounded history replay")
    for _, caption in ipairs({ "Earlier", "Later", "Latest" }) do
        assert(not f.find(main, "Button", caption), "page controls are still shown")
    end
    f.control(main, "Static", "Compacted")
    f.control(main, "Static", "Elapsed")
    local draft = "new question"
    op(input, "text", draft)
    -- Every request extends the same document upwards and leaves the text below it unchanged.
    local shown, first = text, assert(tonumber(text:match("Question_(%d+)_")))
    for round = 1, 3 do
        local more, ms = load_more(main, reader, "Answer_" .. (first-1) .. "_")
        local from = assert(shown:find("Question_" .. first .. "_", 1, true))
        local tail = shown:sub(from)
        assert(more:sub(-#tail) == tail, "text that was already shown changed")
        local earlier = assert(tonumber(more:match("Question_(%d+)_")))
        assert(earlier < first)
        local expected = earlier
        for number in more:gmatch("Question_(%d+)_") do
            assert(tonumber(number) == expected, "missing or repeated question")
            expected = expected + 1
        end
        assert(expected == turns + 1)
        -- The reader stays at the line that was on top, with the added messages above it.
        assert(op(reader, "first_line") > 0, "the view jumped to the new top")
        print("load_more_ms", ms, "from", first, "to", earlier, "display_bytes", #more)
        shown, first = more, earlier
    end
    assert(op(input, "text") == draft and n.fs_stat(path).size == bytes)
    local send = f.control(main, "Button", "Send")
    local tick = n.now_ms()
    assert(op(send, "click") == 1)
    local peer, request = f.request()
    print("to_post_ms", elapsed(tick))
    -- Sending from an earlier message shows the question that was just sent.
    --@param none Captures the transcript.
    --@return boolean True at the end of the document.
    f.until_ready(function()
        local position, last = op(reader, "viewport", 0)
        return position and position >= last - 2
    end, "return to the sent question")
    assert(#request.messages == 6 and request.messages[2].content == "COMPACT_VIEW")
    assert(f.said(request.messages[6].content) == draft and request.messages[5].content == chat.facts[2*turns].content)
    -- Earlier messages can be added while a reply arrives. Stream first, then load, then finish.
    local head = 'data: {"choices":[{"delta":{"content":"FRESH_"}}]}\n\n'
    local tail = f.stream("openai", "FINAL_REPLY", nil, false)
    f.answer(peer, head, 200, tail)
    f.expect(main, "FRESH_")
    load_more(main, reader, "Answer_" .. (first-1) .. "_")
    tick = n.now_ms()
    assert(f.wire.respond(peer, tail, false))
    f.finished(main, "FRESH_FINAL_REPLY")
    print("response_to_idle_ms", elapsed(tick), "gdi", op(main, "gdi"))
    assert(not f.wire.request(180))
    local final = op(reader, "text")
    local _, copies = final:gsub("FRESH_FINAL_REPLY", "")
    assert(copies == 1 and final:find("Question_" .. (first-1) .. "_", 1, true) and final:find("Question_" .. turns .. "_", 1, true))
    op(main, "close")
    f.exit(0)
    local saved = assert(sessions.load(data, chat.id))
    assert(#saved.facts == #chat.facts + 2 and #saved.messages == 6 and saved.compactions == 3)
    for i, original in ipairs(chat.facts) do assert(saved.facts[i].content == original.content) end
    assert(saved.facts[#saved.facts].content == "FRESH_FINAL_REPLY")
end)
