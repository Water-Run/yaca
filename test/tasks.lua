--[[
Author: WaterRun
Date: 2026-12-28
File: tasks.lua
Description: Verify overlapping model requests, side questions, approval routing and independent editor state using a real private GUI, two protocols and synthetic loopback replies.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local json = require("yaca.json")
local sessions = require("yaca.sessions")
local wire = f.wire
local op, click, menu = f.op, f.click, f.menu
local calls = { { "write", { path = "proof.txt", content = "YACA_OK" } }, { "read", { path = "proof.txt" } } }

-- Wait for a visible editor or tab state.
--@param main integer Frame handle.
--@param title string Expected title prefix.
--@return nil No return value.
--@error Raises on a failed switch.
local function active(main, title)
    -- Compare the actual frame title rather than a previously visible control id.
    --@param none Captures the title and frame.
    --@return boolean True after a matching switch.
    f.until_ready(function() return op(main, "text"):sub(1, #title) == title end, title)
end

-- Verify the exact initiating user and available tool list of a request.
--@param request table Decoded OpenAI-compatible request.
--@param subject string Original user text.
--@param can_write boolean Whether write should be advertised.
--@return nil No return value.
--@error Raises on context leakage or a mode mismatch.
local function verify(request, subject, can_write)
    local count, write = 0, false
    for _, message in ipairs(request.messages) do
        if message.role == "user" then count = count + 1 assert(f.said(message.content) == subject) end
    end
    for _, tool in ipairs(request.tools) do if tool["function"].name == "write" then write = true end end
    assert(count == 1 and write == can_write)
end

-- Keep the first request open while another tab finishes, then review a write in the background and decide it in front.
--@param root string Temporary workspace.
--@param data string Synthetic portable data folder.
--@return nil No return value.
--@effect Uses private loopback streams and explicitly refuses the proposed fixture write.
--@error Raises on lost drafts, premature execution, broken XML, or wrong tab routing.
f.case("Concurrent tabs, background approval, XML, history, overflow", function(root, data)
    f.configure(data, wire.listen())
    -- Input services can inherit the process directory and outlive this fixture.
    f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
    local main = f.control()
    local first = f.control(main, "Edit")
    op(first, "text", "FIRST")
    click(main, "Send")
    local pending, request = f.request()
    verify(request, "FIRST", true)
    click(main, "New chat")
    active(main, "New chat")
    local second = f.control(main, "Edit")
    assert(second ~= first)
    click(main, "Readonly")
    op(second, "text", "SECOND")
    click(main, "Send")
    local peer, other = f.request()
    verify(other, "SECOND", false)
    f.answer(peer, f.stream("openai", "SECOND_DONE"))
    assert(not f.finished(main, "SECOND_DONE"):find("FIRST"))
    op(second, "text", "unsent draft")
    f.answer(pending, f.stream("openai", nil, calls))
    -- The review starts although nobody is looking at the chat. Only its outcome calls the user.
    local assessment, assessment_body = f.request()
    assert(not assessment_body.tools and #assessment_body.messages == 2)
    f.control(main, "Button", "Reviewing · FIRST")
    f.answer(assessment, f.stream("openai", "ASK"))
    local attention = "Approval needed · FIRST"
    f.control(main, "Button", attention)
    assert(op(main, "enabled") == 1 and op(second, "text") == "unsent draft")
    active(main, "SECOND")
    click(main, attention)
    f.control(f.control(main, nil, "Approval needed"), "Static", "Review inconclusive. Confirm this action.")
    click(f.control(main, nil, "Approval needed"), "Deny")
    local tail, result = f.request()
    verify(result, "FIRST", true)
    f.answer(tail, f.stream("openai", "FIRST_DONE"))
    assert(not f.finished(main, "FIRST_DONE"):find("SECOND"))
    assert(not native.fs_stat(root .. "\\proof.txt"))
    local scope = menu(main, 1204, "Permissions")
    f.control(scope, "Static", "Std")
    click(main, "SECOND")
    click(main, "Permissions")
    f.control(scope, "Static", "Readonly")
    f.control(scope, "Static", "Blocked", 4)
    f.close(main, scope)
    click(main, "SECOND")
    active(main, "SECOND")
    assert(f.control(main, "Edit") == second and op(second, "text") == "unsent draft")
    local saved = sessions.list(data)
    assert(#saved == 2)
    for _, row in ipairs(saved) do
        local history = assert(sessions.load(data, row.id)).messages
        assert(history[#history].content == history[1].content .. "_DONE")
    end
    local catalog = menu(main, 1002, "Open conversation")
    local query = f.control(catalog, "Edit")
    op(query, "text", "SECOND")
    f.wait(150)
    assert(op(f.control(catalog, "ListBox"), "count") == 1)
    click(catalog, "Mark chat")
    local pins = menu(main, 1017, "Marked chats")
    assert(op(f.control(pins, "ListBox"), "count") == 1)
    f.close(main, pins)
    click(catalog, "Open")
    active(main, "SECOND")
    assert(op(second, "text") == "unsent draft")
    op(second, "text", "")
    menu(main, 1002, "Open conversation")
    f.close(main, catalog)
    click(main, "SECOND")
    op(main, "resize", 560, 480)
    for i = 1, 8 do
        click(main, "New chat")
        active(main, i == 1 and "New chat" or "New chat " .. i)
        -- A blank chat closes when another one comes to the front.
        op(f.control(main, "Edit"), "text", "draft " .. i)
    end
    click(main, "Next tab")
    active(main, "FIRST")
    click(main, "Previous tab")
    active(main, "New chat 8")
    for _ = 1, 8 do
        op(f.control(main, "Edit"), "text", "")
        menu(main, 1006)
    end
    active(main, "SECOND")
    op(main, "close")
    f.exit(0)
end)

for _, protocol in ipairs({ "openai", "anthropic" }) do
    -- Cancel an independent partial answer, refuse a side tool request and complete a second side question.
    --@param root string Test workspace.
    --@param data string Test settings and XML folder.
    --@return nil No return value.
    --@effect Exchanges four scripted requests while the first answer is still streaming.
    --@error Raises on side effects, missing main context, persisted side messages or an interrupted main stream.
    f.case(protocol .. " /ask cancellation and isolation", function(root, data)
        f.configure(data, wire.listen(), protocol)
        f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
        local main = f.control()
        local editor = f.control(main, "Edit")
        op(editor, "text", "PRIMARY_USER")
        click(main, "Send")
        local primary = f.request()
        local tail = f.stream(protocol, "MAIN_FINISHED")
        f.answer(primary, f.stream(protocol, "MAIN_PENDING", nil, true), 200, tail)
        f.expect(main, "MAIN_PENDING")
        op(editor, "text", "/ask SIDE_CANCEL")
        click(main, "Send")
        local side = f.control(nil, nil, "Side question  /ask")
        -- Verify that every independent question sees the main stream but no previous side replies.
        --@param none Uses the current loopback request.
        --@return integer Socket slot.
        --@error Raises on an exposed tool or mixed context.
        local function side_request()
            local socket, body = f.request()
            local messages = json.encode(body.messages)
            assert(not body.tools and messages:find("PRIMARY_USER") and messages:find("MAIN_PENDING"))
            assert(not messages:find("SIDE_STARTED") and not messages:find("SIDE_ANSWER"))
            return socket
        end
        local cancelled = side_request()
        f.answer(cancelled, f.stream(protocol, "SIDE_STARTED", nil, true), 200, tail)
        f.expect(side, "SIDE_STARTED")
        click(side, "Stop")
        wire.respond(cancelled, "")
        local question = f.control(side, "Edit")
        op(question, "text", "SIDE_TOOL")
        click(side, "Ask")
        f.answer(side_request(), f.stream(protocol, nil, calls))
        f.expect(side, "No action was taken")
        assert(not native.fs_stat(root .. "\\proof.txt"))
        op(question, "text", "SIDE_ONLY")
        click(side, "Ask")
        f.answer(side_request(), f.stream(protocol, "SIDE_ANSWER"))
        f.expect(side, "SIDE_ANSWER")
        assert(not f.expect(main, "MAIN_PENDING"):find("SIDE_"))
        op(side, "close")
        assert(wire.respond(primary, tail))
        f.finished(main, "MAIN_FINISHED")
        local records = sessions.list(data)
        assert(#records == 1)
        local history = assert(sessions.load(data, records[1].id)).messages
        assert(#history == 2 and history[2].content:find("MAIN_FINISHED"))
        assert(not native.fs_read(assert(sessions.path(data, records[1].id))):find("SIDE_"))
        op(main, "close")
        f.exit(0)
    end)
end
