--[[
Author: WaterRun
Date: 2026-12-29
File: crash.lua
Description: End the packaged application by force during a summary, a reply, a running command and repeated saves, then check that every conversation can be read, contains all completed steps and can be continued.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local n = require("yaca.native")
local op = f.op
local ROUNDS = 12
-- Set by the regression on systems whose jobs do not nest. There the command cannot be tied to the program.
local outer = arg[2] == "outer"

-- Write the settings for a new listener. Ending the program also closes the previous one.
--@param data string Disposable profile.
--@param window integer Context window of the model.
--@return nil No return value.
--@effect Opens the loopback listener and replaces the configuration.
local function listen(data, window)
    f.configure(data, f.wire.listen(), "openai", "en", "ContextWindow=" .. window .. "\r\nMaxTokens=2048\r\n"
        .. "[Agent]\r\nDefaultMode=yolo\r\nConfirmYolo=0\r\n[Sound]\r\nEnabled=0\r\n")
end

-- Open the saved conversation in a new process.
--@param root string Isolated test installation.
--@param title string Conversation title.
--@return integer Main window.
--@error Raises when the conversation does not open.
local function open(root, title)
    f.start(root, "--reopen", root, title)
    return f.control(nil, nil, title .. "  -  yaca")
end

-- Submit a message.
--@param main integer Main window.
--@param text string Message.
--@return nil No return value.
--@effect Starts a task.
local function send(main, text)
    op(f.control(main, "Edit"), "text", text)
    f.click(main, "Send")
end

-- Create a conversation with completed turns.
--@param data string Disposable profile.
--@param root string Workspace.
--@param title string Conversation title.
--@param turns integer Number of completed turns.
--@return string Conversation id.
--@error Propagates a failed save.
local function prepare(data, root, title, turns)
    local chat = sessions.new(root)
    chat.title, chat.messages = title, {}
    for i = 1, turns do
        chat.messages[2 * i - 1] = { role = "user", content = "Question_" .. i .. "_" }
        chat.messages[2 * i] = { role = "assistant", content = "Answer_" .. i .. "_ " .. ("Checked entry 4711. "):rep(200) }
    end
    assert(sessions.save(data, chat))
    return chat.id
end

-- Read a conversation as the next start of the program would.
--@param data string Disposable profile.
--@param id string Conversation id.
--@return table Session.
--@error Raises when the only file of the conversation cannot be read.
local function read(data, id)
    local rows = sessions.list(data)
    assert(#rows == 1 and rows[1].state ~= "unreadable", "unreadable conversation after a forced end")
    return assert(sessions.load(data, id))
end

-- A summary that never arrived leaves the complete conversation, and the task can be resumed.
--@param root string Isolated test installation.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Ends the application by force once.
--@error Raises on a lost message or a task that does not go on.
f.case("Forced end during a summary", function(root, data)
    listen(data, 16384)
    local id = prepare(data, root, "Crash", 16)
    local main = open(root, "Crash")
    send(main, "Go on")
    local peer, request = f.request()
    assert(request.messages[#request.messages].content:find("Summarize this conversation:", 1, true))
    f.wire.finish()
    local saved = read(data, id)
    assert(#saved.messages == 33 and saved.messages[33].content == "Go on" and (saved.compactions or 0) == 0)
    listen(data, 16384)
    main = open(root, "Crash")
    f.expect(main, "The previous task did not finish. Choose Resume task")
    op(main, "menu", 1103)
    peer, request = f.request()
    assert(request.messages[#request.messages].content:find("Summarize this conversation:", 1, true))
    f.answer(peer, f.stream("openai", "SUMMARY of the checks"))
    peer, request = f.request()
    f.answer(peer, f.stream("openai", "RESUMED_AFTER_SUMMARY"))
    f.finished(main, "RESUMED_AFTER_SUMMARY")
    op(main, "close")
    f.exit(0)
    saved = read(data, id)
    assert(#saved.facts == 34 and saved.compactions == 1)
end)

-- A reply cut off with the program does not enter the record. The question does and is answered after a restart.
--@param root string Isolated test installation.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Ends the application by force once.
--@error Raises on a lost question or a half reply presented as a complete one.
f.case("Forced end during a reply", function(root, data)
    listen(data, 65536)
    local id = prepare(data, root, "Crash", 2)
    local main = open(root, "Crash")
    send(main, "Third question")
    local peer = f.request()
    f.answer(peer, f.stream("openai", "HALF_A_REPLY", nil, true), 200, " ")
    f.expect(main, "HALF_A_REPLY")
    f.wire.finish()
    local saved = read(data, id)
    assert(#saved.messages == 5 and saved.messages[5].content == "Third question")
    -- Someone who just starts the program again learns that something was left undone.
    listen(data, 65536)
    f.start(root)
    main = f.control()
    f.control(main, "Static", '"Crash" is not finished. Open it below to resume.')
    f.wire.finish()
    listen(data, 65536)
    main = open(root, "Crash")
    f.expect(main, "The previous task did not finish. Choose Resume task")
    op(main, "menu", 1103)
    peer = f.request()
    f.answer(peer, f.stream("openai", "WHOLE_REPLY"))
    f.finished(main, "WHOLE_REPLY")
    op(main, "close")
    f.exit(0)
    assert(#read(data, id).messages == 6)
    f.wire.finish()
    listen(data, 65536)
    f.start(root)
    main = f.control()
    f.control(main, "Static", "Enter a task or edit an example before sending.")
    op(main, "close")
    f.exit(0)
end)

-- A command ends with the program instead of changing files later, and its result is recorded as unknown.
--@param root string Isolated test installation.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Ends the application by force while a command waits, then waits longer than the command would have.
--@error Raises on a surviving command or a result that hides the interruption.
f.case("Forced end during a command", function(root, data)
    listen(data, 65536)
    local id = prepare(data, root, "Crash", 2)
    local main = open(root, "Crash")
    send(main, "Run it")
    local peer = f.request()
    f.answer(peer, f.stream("openai", nil, { { "exec",
        { command = "echo early>early.txt& ping -n 6 127.0.0.1 >nul& echo late>late.txt" } } }))
    -- The first file shows that the command runs.
    --@param none Uses the private workspace.
    --@return table|nil File information once it exists.
    f.until_ready(function() return n.fs_stat(util.join(root, "early.txt")) end, "start of the command")
    f.wire.finish()
    f.wait(7000)
    if outer then print("command after a forced end: NOT VERIFIED in the job of the regression, run test/crash.lua directly")
    else assert(not n.fs_stat(util.join(root, "late.txt")), "the command outlived the program") end
    local saved = read(data, id)
    assert(#saved.messages == 7 and saved.messages[7].is_error
        and saved.messages[7].content:find("Interrupted before a result was saved", 1, true), "result of the command")
    listen(data, 65536)
    main = open(root, "Crash")
    op(main, "menu", 1103)
    local request
    peer, request = f.request()
    assert(request.messages[#request.messages].content:find("The action may have run", 1, true))
    f.answer(peer, f.stream("openai", "CHECKED_FIRST"))
    f.finished(main, "CHECKED_FIRST")
    op(main, "close")
    f.exit(0)
end)

-- An action that was still waiting for its approval has not run and does not run after a restart without being asked for again.
--@param root string Isolated test installation.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Ends the application by force while it asks for an approval.
--@error Raises when the action ran, the step is lost or the task cannot go on.
f.case("Forced end during an approval", function(root, data)
    -- Write settings that ask before every change.
    --@param none Uses the private profile.
    --@return nil No return value.
    --@effect Opens the loopback listener and replaces the configuration.
    local function asking()
        f.configure(data, f.wire.listen(), "openai", "en", "ContextWindow=65536\r\nMaxTokens=2048\r\n"
            .. "[Agent]\r\nDefaultMode=user\r\n[Permission.User]\r\nWrite=confirm\r\n[Sound]\r\nEnabled=0\r\n")
    end
    asking()
    local id = prepare(data, root, "Crash", 2)
    local main = open(root, "Crash")
    send(main, "Write it")
    f.answer(f.request(), f.stream("openai", nil, { { "write", { path = "asked.txt", content = "x" } } }))
    f.control(main, "Button", "Allow")
    f.wire.finish()
    assert(not n.fs_stat(util.join(root, "asked.txt")))
    local saved = read(data, id)
    assert(#saved.messages == 7 and saved.messages[7].is_error, "the pending step")
    asking()
    main = open(root, "Crash")
    f.expect(main, "The previous task did not finish. Choose Resume task")
    assert(not n.fs_stat(util.join(root, "asked.txt")), "the action ran without an answer")
    op(main, "menu", 1103)
    f.answer(f.request(), f.stream("openai", nil, { { "write", { path = "asked.txt", content = "x" } } }))
    f.click(main, "Allow")
    f.answer(f.request(), f.stream("openai", "WRITTEN_AFTER_ALL"))
    f.finished(main, "WRITTEN_AFTER_ALL")
    assert(n.fs_stat(util.join(root, "asked.txt")))
    op(main, "close")
    f.exit(0)
end)

-- What a finished command has started runs on, because only an unfinished command ends with the program.
--@param root string Isolated test installation.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Runs one command that leaves a short background process, which writes a file after the command has ended.
--@error Raises when the background process ends together with its command.
f.case("Program started by a finished command", function(root, data)
    listen(data, 65536)
    prepare(data, root, "Crash", 2)
    local main = open(root, "Crash")
    send(main, "Start it")
    f.answer(f.request(), f.stream("openai", nil, { { "exec",
        { command = 'start "" /b cmd /c "ping -n 4 127.0.0.1 >nul& echo kept>kept.txt" >nul 2>&1 <nul' } } }))
    f.answer(f.request(), f.stream("openai", "STARTED"))
    f.finished(main, "STARTED")
    assert(not n.fs_stat(util.join(root, "kept.txt")), "the command waited for the background process")
    -- The background process writes its file after about three seconds.
    --@param none Uses the private workspace.
    --@return table|nil File information once it exists.
    f.until_ready(function() return n.fs_stat(util.join(root, "kept.txt")) end, "background process", 10000)
    op(main, "close")
    f.exit(0)
end)

-- Ending the program at arbitrary moments of a task that keeps saving never damages the file or loses a saved step.
--@param root string Isolated test installation.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Starts and ends the application by force repeatedly.
--@error Raises on an unreadable file, a lost step or a remaining temporary file.
f.case("Forced end while saving", function(root, data)
    listen(data, 1000000)
    local id = prepare(data, root, "Crash", 250)
    local count, calls = 500, 0
    for round = 1, ROUNDS do
        local main = open(root, "Crash")
        send(main, "Round " .. round)
        local wait, start = 40 * round, nil
        repeat
            local peer = f.wire.request(8000)
            assert(peer, "no request")
            start = start or n.now_ms()
            calls = calls + 1
            f.wire.respond(peer, "HTTP/1.1 200 Fixture\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"
                .. f.stream("openai", nil, { { "write", { path = "step.txt", content = "step " .. calls }, "call_" .. calls } }))
        until util.elapsed_ms(start, n.now_ms()) >= wait
        f.wait(round * 37 % 90)
        f.wire.finish()
        local saved = read(data, id)
        local now = #(saved.facts or saved.messages)
        assert(now > count, "round " .. round .. " lost its message")
        count = now
        listen(data, 1000000)
    end
    print("rounds", ROUNDS, "tool calls", calls, "messages", count)
    local main = open(root, "Crash")
    send(main, "Last")
    f.answer(f.request(), f.stream("openai", "STILL_WORKING"))
    f.finished(main, "STILL_WORKING")
    op(main, "close")
    f.exit(0)
    assert(#read(data, id).messages == count + 2)
    local left, rest = 0, 0
    -- Count what an interrupted save left behind.
    --@param folder string Folder below the conversations.
    --@return nil No return value.
    --@effect Adds to the enclosing counts and removes the files as a later start of the program would.
    local function look(folder)
        for _, item in ipairs(n.fs_list(folder) or {}) do
            if item.dir then look(util.join(folder, item.name))
            elseif item.name:find("%.tmp$") then
                left = left + 1
                -- A young copy stays, one of an earlier run goes.
                assert(sessions.sweep(folder, { item.name }) == 0)
                rest = rest + 1 - sessions.sweep(folder, { item.name }, os.time() + 3600)
            end
        end
    end
    look(util.join(data, "CONTEXT"))
    print("temporary files left", left, "after an hour", rest)
    assert(rest == 0, "interrupted saves pile up")
    assert(#read(data, id).messages == count + 2)
end)
