--[[
Author: WaterRun
Date: 2026-12-30
File: large_chat.lua
Description: Open a conversation of 25 MiB in the packaged program, go on with it and check the warning about its size, then fill it to the limit of 32 MiB and check that nothing is lost and a new chat still works. Uses synthetic text and a loopback server on a private desktop.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sessions = require("yaca.sessions")
local op = f.op

-- Save a conversation of many tool steps.
--@param data string Disposable profile.
--@param root string Workspace.
--@param title string Title of the conversation.
--@param size integer Characters of its tool results in total.
--@return table Saved conversation.
--@effect Writes one XML file.
--@error Raises when the conversation cannot be saved.
local function fill(data, root, title, size)
    local session = sessions.new(root)
    session.title = title
    local list = { { role = "user", content = "Look through the logs" } }
    local text = ("08:30:04  ERROR  Access denied: D:\\Archive\\orders.zip\n"):rep(510)
    for step = 1, size // #text do
        list[#list + 1] = { role = "assistant", content = "",
            tool_calls = { { id = "c" .. step, name = "read", arguments = '{"path":"log.txt"}' } } }
        list[#list + 1] = { role = "tool", name = "read", tool_call_id = "c" .. step, content = text }
    end
    list[#list + 1] = { role = "assistant", content = "All logs were read." }
    session.messages, session.state = list, "answered"
    assert(sessions.save(data, session))
    return session
end

-- Count the messages in a file, including those that a summary stands for.
--@param data string Disposable profile.
--@param id string Identifier of the conversation.
--@return integer Number of messages.
--@error Raises when the file cannot be read.
local function stored(data, id)
    local session = assert(sessions.load(data, id))
    return #(session.facts or session.messages)
end

-- Drive both conversations.
--@param root string Test installation and workspace.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Writes two large conversations, sends three messages and answers them from a loopback server.
--@error Raises when the warning or the reason is missing, a step takes too long or a saved message is lost.
f.case("Conversation near its size limit", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en", "[Sound]\r\nEnabled=0\r\n")
    local full = fill(data, root, "Full chat", 28 * 1024 * 1024)
    -- Leave less room than the next message needs.
    local spare = 32 * 1024 * 1024 - native.fs_stat(assert(sessions.path(data, full.id))).size
    assert(spare > 200000)
    full.messages[1].content = full.messages[1].content .. (" and more"):rep((spare - 200000) // 9)
    assert(sessions.save(data, full))
    local large = fill(data, root, "Large chat", 25 * 1024 * 1024)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local list = f.control(f.control(main, nil, "Navigation"), "ListBox")
    -- Wait for both conversations.
    --@param none Captures the list.
    --@return boolean True once they are listed.
    f.until_ready(function() return op(list, "count") == 2 end, "two listed chats")
    -- Open one conversation and send a message.
    --@param row integer One-based row.
    --@param title string Expected title.
    --@param text string Message.
    --@return integer Milliseconds until its last reply was shown.
    --@effect Leaves the message on its way.
    local function send(row, title, text)
        local start = native.now_ms()
        op(list, "pick", row)
        f.control(nil, nil, title .. "  -  yaca")
        f.expect(main, "All logs were read.")
        local shown = (native.now_ms() - start) & 0xffffffff
        op(f.control(main, "Edit"), "text", text)
        f.click(main, "Send")
        return shown
    end
    local start = native.now_ms()
    local shown = send(1, "Large chat", "What was wrong?")
    local peer, request = f.request()
    -- The conversation is far beyond the context window, so a summary comes first.
    while not request.tools do
        f.answer(peer, f.stream("openai", "The logs show that access to an archive was denied."))
        peer, request = f.request()
    end
    print("Open and send (ms)", shown, (native.now_ms() - start) & 0xffffffff, "messages sent", #request.messages)
    f.answer(peer, f.stream("openai", "A permission is missing."))
    f.finished(main, "A permission is missing.")
    f.expect(main, "This conversation has 25 MB of the 32 MB that can be saved.")
    assert(stored(data, large.id) == #large.messages + 2, "a message was not saved")
    -- One long message does not fit into the other conversation any more. It returns to the editor.
    local long = ("The same line again. "):rep(20000)
    send(2, "Full chat", long)
    f.expect(main, "This conversation has reached its size limit")
    assert(not f.wire.request(300), "a message was sent that could not be saved")
    assert(#op(f.control(main, "Edit"), "text") >= #long - 1, "the message was lost")
    assert(stored(data, full.id) == #full.messages, "the saved conversation changed")
    op(f.control(main, "Edit"), "text", "")
    -- A new chat goes on.
    f.menu(main, 1001)
    f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "Hello")
    f.click(main, "Send")
    f.answer(f.request(), f.stream("openai", "Ready here."))
    f.finished(main, "Ready here.")
end)
