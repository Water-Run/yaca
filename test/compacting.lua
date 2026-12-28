--[[
Author: WaterRun
Date: 2026-12-29
File: compacting.lua
Description: Switch a long conversation to a model with a small context window, follow the summary in the status bar, interrupt its connection, stop it, survive a service that returns no summary and check which model the page names.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local n = require("yaca.native")
local op = f.op
local TURNS = 30

-- Look for a label below a window. The controls of a conversation belong to its page.
--@param window integer Window or page.
--@param pattern string Lua pattern.
--@return string|nil Complete text of the first match.
local function search(window, pattern)
    for _, child in ipairs(op(window, "children")) do
        local known, class = pcall(op, child, "class")
        if known and class == "Static" then
            local ok, text = pcall(op, child, "text")
            if ok and text:find(pattern) then return text end
        elseif known and class == "YacaWindow" then
            local text = search(child, pattern)
            if text then return text end
        end
    end
end

-- Wait for a text in one of the labels of a window.
--@param main integer Main window or dialog.
--@param pattern string Lua pattern.
--@param timeout integer|nil Milliseconds.
--@return string Complete text of the label.
--@error Raises when the text does not appear.
local function label(main, pattern, timeout)
    -- Look through the labels once.
    --@param none Captures the window and the pattern.
    --@return string|nil Text of the first match.
    return f.until_ready(function() return search(main, pattern) end, "label " .. pattern, timeout)
end

-- Write a conversation of about 30,000 tokens answered by the first model and two connections, the second with a
-- window of 32,768 tokens.
--@param root string Isolated test installation, also the workspace.
--@param data string Disposable profile.
--@return string Conversation id.
--@return integer Port of the service.
--@effect Opens the loopback listener and saves the fixture.
--@error Propagates a failed save.
local function prepare(root, data)
    local port = f.wire.listen()
    f.configure(data, port, "openai", "en", "[Connection.2]\r\nProtocol=openai\r\nName=small-window\r\n"
        .. "Endpoint=http://127.0.0.1:" .. port .. "/v1/chat/completions\r\nContextWindow=32768\r\nMaxTokens=2048\r\n"
        .. "[Sound]\r\nEnabled=0\r\n")
    local chat = sessions.new(root)
    chat.title, chat.messages = "Model switch", {}
    local body = ("The service was checked and restarted, see entry 4711. "):rep(75)
    for i = 1, TURNS do
        chat.messages[2 * i - 1] = { role = "user", content = "Question_" .. i .. "_" }
        chat.messages[2 * i] = { role = "assistant", content = "Answer_" .. i .. "_ " .. body, model = "local-chat" }
    end
    assert(sessions.save(data, chat))
    return chat.id, port
end

-- Tell whether a request asks for a summary of the conversation.
--@param request table Parsed request.
--@return boolean True for a summary request.
local function summary(request)
    local last = request.messages[#request.messages].content
    return type(last) == "string" and last:find("Summarize this conversation:", 1, true) == 1
end

-- Choosing a model whose window is too small announces the summary, which then can be followed and distinguished from
-- the reply. The page names the model that answers, also while another one is already selected for the next message.
--@param root string Isolated test installation.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Runs one packaged application against scripted replies.
--@error Raises on a missing indication, a wrong model name or a changed record.
f.case("Compaction after a model switch", function(root, data)
    local id, port = prepare(root, data)
    f.start(root, "--reopen", root, "Model switch")
    local main = f.control(nil, nil, "Model switch  -  yaca")
    local edit, combo = f.control(main, "Edit"), f.control(main, "ComboBox")
    f.expect(main, "Answer_30_")
    op(combo, "choose", 2)
    f.expect(main, "small-window has a context window of 32.8k tokens")
    label(main, "^Model  small%-window")
    op(edit, "text", "Go on")
    f.click(main, "Send")
    local peer, request = f.request()
    assert(summary(request) and request.model == "small-window", "no summary before the reply")
    f.expect(main, "The full record stays. You can stop at any time.")
    print("status", label(main, "Compacting: the model reads about [%d.]+k tokens"))
    -- The service goes away while it reads and is back soon after. The summary is asked for again by itself.
    f.wire.unlisten()
    f.wire.respond(peer, "")
    f.expect(main, "Retrying automatically")
    f.wait(600)
    f.wire.listen(port)
    peer, request = f.request()
    assert(summary(request), "the summary was given up")
    label(main, "Compacting: the model reads")
    local text = f.stream("openai", ("Restarted. "):rep(30), nil, true)
    local head = "HTTP/1.1 200 Fixture\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"
    assert(f.wire.respond(peer, head .. text, true))
    print("status", label(main, "Compacting: 330 characters written"))
    assert(f.wire.respond(peer, f.stream("openai", "SUMMARY_END")))
    local other, next_request = f.request()
    assert(not summary(next_request) and #util.trim(next_request.messages[2].content) > 300)
    f.expect(main, "Context compacted: about")
    assert(not f.rich(main) or not op(f.rich(main), "text"):find("SUMMARY_END", 1, true), "the summary is shown as a reply")
    -- The wait for the first output is named after a few seconds.
    label(main, "^Waiting %a+ the model")
    -- A model chosen during the task applies to the next message, and the page says so.
    op(combo, "choose", 1)
    local box = f.control(nil, "#32770", "Model connections")
    label(box, "^small%-window finishes the running task%. local%-chat is used")
    -- The script library reads the same box from outside, with its buttons.
    local read = false
    for _, window in ipairs(n.script_windows()) do
        local said = table.concat(window.texts or {}, "|")
        if window.title == "Model connections" and said:find("finishes the running task", 1, true) then read = #window.texts >= 3 end
    end
    assert(read, "the message box is missing from the list of windows")
    assert(op(box, "menu", 1) == 1)
    print("status", label(main, "small%-window is working, local%-chat is next"))
    f.answer(other, f.stream("openai", "SMALL_DONE"))
    local shown = f.finished(main, "SMALL_DONE")
    assert(shown:find("yaca   [^\r\n]*small%-window[\r\n]"), "the heading does not name the new model")
    assert(select(2, shown:gsub("yaca   [^\r\n]*local%-chat[\r\n]", "")) == 0, "a model is named without a change")
    label(main, "^[^·]*$")
    op(main, "close")
    f.exit(0)
    local saved = assert(sessions.load(data, id))
    assert(#saved.facts == 2 * TURNS + 2 and saved.compactions == 1 and saved.facts[#saved.facts].model == "small-window")
end)

-- Stop ends a summary at once and loses nothing. A service that returns no summary does not hold up the task.
--@param root string Isolated test installation.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Runs one packaged application against scripted replies.
--@error Raises on a slow stop, a changed record or an endless repetition.
f.case("Stopped and failed compaction", function(root, data)
    local id = prepare(root, data)
    f.start(root, "--reopen", root, "Model switch")
    local main = f.control(nil, nil, "Model switch  -  yaca")
    local edit = f.control(main, "Edit")
    f.expect(main, "Answer_30_")
    op(f.control(main, "ComboBox"), "choose", 2)
    op(edit, "text", "Go on")
    f.click(main, "Send")
    local held, request = f.request()
    assert(summary(request))
    label(main, "Compacting: the model reads")
    local start = n.now_ms()
    f.click(main, "Stop")
    f.finished(main, "Stopped.")
    local took = util.elapsed_ms(start, n.now_ms())
    print("stop_ms", took)
    assert(took < 2000, "stopping the summary took " .. took .. " ms")
    f.wire.respond(held, "")
    local saved = assert(sessions.load(data, id))
    assert(#saved.messages == 2 * TURNS + 1 and (saved.compactions or 0) == 0, "a stopped summary changed the conversation")
    op(main, "menu", 1103)
    -- Three attempts without a summary end in an error that says what to do, because the conversation does not fit.
    local peer
    for _ = 1, 3 do
        peer, request = f.request()
        assert(summary(request))
        f.answer(peer, f.stream("openai", ""))
    end
    f.expect(main, "No summary was obtained. yaca tries again")
    f.finished(main, "or select a larger model")
    assert(not f.wire.request(1500), "summary requests without end")
    op(f.control(main, "ComboBox"), "choose", 1)
    op(main, "menu", 1103)
    peer, request = f.request()
    assert(request.model == "local-chat" and not summary(request) and #request.messages == 2 * TURNS + 2, "history for the larger model")
    f.answer(peer, f.stream("openai", "WITHOUT_SUMMARY"))
    f.finished(main, "WITHOUT_SUMMARY")
    op(main, "close")
    f.exit(0)
    saved = assert(sessions.load(data, id))
    assert(#saved.messages == 2 * TURNS + 2 and (saved.compactions or 0) == 0)
end)
