--[[
Author: WaterRun
Date: 2026-12-30
File: outage.lua
Description: Take the network, the model behind a gateway or the conversation file away from the real program, bring it back and check that every task goes on by itself without losing or repeating anything.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local n, op = require("yaca.native"), f.op
local sessions = require("yaca.sessions")
local util = require("yaca.util")

-- Start a program with one local connection and send a first message that needs a command.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return integer Main window.
--@return integer Port of the service.
--@return integer Peer of the first request.
--@effect Starts the private program in Yolo mode.
local function begin(root, data)
    local port = f.wire.listen()
    f.configure(data, port, "openai", "en", "[Agent]\r\nDefaultMode=yolo\r\nConfirmYolo=0\r\n")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "Count the runs")
    f.click(main, "Send")
    return main, port, (f.request())
end

-- Describe a command that leaves one line in a file each time it runs.
--@param root string Working folder.
--@return table Tool call.
local function mark(root)
    return { "exec", { command = "echo ran>> runs.txt", cwd = root }, "call_once" }
end

-- Count how often the command ran.
--@param root string Working folder.
--@return integer Lines in the file.
local function runs(root)
    return select(2, (n.fs_read(util.join(root, "runs.txt")) or ""):gsub("ran", ""))
end

-- The service disappears while a command runs and comes back on the same address.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Refuses connections for several seconds.
--@error Raises when the task ends, a command repeats or the history changes.
f.case("Service gone and back during a task", function(root, data)
    local main, port, peer = begin(root, data)
    f.wire.unlisten()
    f.answer(peer, f.stream("openai", nil, { mark(root) }))
    f.expect(main, "Retrying automatically")
    f.wait(5000)
    assert(op(f.control(main, "Button", "Stop"), "enabled") == 1, "the task gave up during the outage")
    f.wire.listen(port)
    local request
    peer, request = f.request()
    assert(request.messages[#request.messages].role == "tool", "the result of the command is missing")
    f.answer(peer, f.stream("openai", "BACK_AGAIN"))
    f.finished(main, "BACK_AGAIN")
    assert(runs(root) == 1, "the command ran " .. runs(root) .. " times")
    op(main, "close")
    f.exit(0)
    local list = sessions.list(data)
    local saved = assert(sessions.load(data, list[1].id))
    assert(#list == 1 and #saved.messages == 4 and saved.state == "done", "the saved conversation is not complete")
end)

-- A reply breaks off in the middle. Its shown part goes away and the next attempt replaces it.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Closes one connection halfway through a reply.
--@error Raises when the fragment stays or the reply appears twice.
f.case("Reply cut off halfway", function(root, data)
    local main, _, peer = begin(root, data)
    -- The header promises more than arrives before the connection closes.
    local half = f.stream("openai", "FRAGMENT_ONLY", nil, true)
    f.wire.respond(peer, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: " .. (#half + 4000)
        .. "\r\nConnection: close\r\n\r\n" .. half, true)
    f.expect(main, "FRAGMENT_ONLY")
    f.wire.respond(peer, "")
    peer = f.request()
    f.answer(peer, f.stream("openai", "WHOLE_REPLY"))
    f.finished(main, "WHOLE_REPLY")
    local text = op(f.rich(main), "text")
    assert(not text:find("FRAGMENT_ONLY", 1, true), "a broken reply stayed on screen")
    assert(select(2, text:gsub("WHOLE_REPLY", "")) == 1)
    op(main, "close")
    f.exit(0)
end)

-- A server on the way loses the model behind it, answers with an error for a while and recovers.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Answers three requests with HTTP 502 and 504.
--@error Raises when the task ends before the model is back.
f.case("Gateway without its model", function(root, data)
    local main, _, peer = begin(root, data)
    f.answer(peer, f.stream("openai", nil, { mark(root) }))
    for _, status in ipairs({ 502, 504, 502 }) do f.answer(f.request(), "<html>Bad Gateway</html>", status) end
    f.answer(f.request(), f.stream("openai", "MODEL_IS_BACK"))
    f.finished(main, "MODEL_IS_BACK")
    assert(runs(root) == 1)
    op(main, "close")
    f.exit(0)
end)

-- A proxy on this computer restarts or loses its own way out while the program goes through it. A proxy that asks for a
-- password will not change its mind, so that is reported at once.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Answers CONNECT requests for a name that does not exist. No encrypted connection is made.
--@error Raises when a passing failure is final or a refusal is repeated.
f.case("Proxy without a way out", function(root, data)
    local port = f.wire.listen()
    f.configure(data, port, "openai", "en", "ProxyUrl=http://127.0.0.1:" .. port .. "\r\n")
    local path = util.join(data, "config.ini")
    assert(n.fs_write(path, (assert(n.fs_read(path)):gsub("Endpoint=[^\r\n]*", "Endpoint=https://model.invalid/v1/chat/completions"))))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "Through the proxy")
    f.click(main, "Send")
    for index, answer in ipairs({ "HTTP/1.1 502 Bad Gateway\r\n\r\n", "", "HTTP/1.1 407 Proxy Authentication Required\r\n\r\n" }) do
        local peer, header = f.wire.request(15000)
        assert(peer and header:find("^CONNECT model%.invalid:443 "), "attempt " .. index .. " did not reach the proxy")
        f.wire.respond(peer, answer)
        if index == 1 then f.expect(main, "Retrying automatically") end
    end
    f.finished(main, "407")
    assert(not f.wire.request(2500), "a refused tunnel was asked for again")
    op(main, "close")
    f.exit(0)
end)

-- Another program reads the conversation file while a step ends. The task waits for it instead of stopping.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Holds the file open without sharing deletion, as the command prompt does, for longer than the first attempts.
--@error Raises when the task ends, a command repeats or the finished conversation is not saved.
f.case("Conversation file in use", function(root, data)
    local main, _, peer = begin(root, data)
    local list = sessions.list(data)
    local hold = assert(io.open(assert(sessions.path(data, list[1].id)), "rb"))
    f.answer(peer, f.stream("openai", nil, { mark(root) }))
    f.expect(main, "Another program has the conversation file open")
    f.wait(2500)
    assert(op(f.control(main, "Button", "Stop"), "enabled") == 1, "the task ended while the file was in use")
    hold:close()
    f.answer(f.request(), f.stream("openai", "SAVED_AFTER_ALL"))
    f.finished(main, "SAVED_AFTER_ALL")
    assert(runs(root) == 1, "the command ran " .. runs(root) .. " times")
    op(main, "close")
    f.exit(0)
    local saved = assert(sessions.load(data, sessions.list(data)[1].id))
    assert(#saved.messages == 4 and saved.state == "done", "the saved conversation is not complete")
end)

-- Going on later, and asking in a new chat, also wait for a connection that has worked before. Stop ends the wait at once.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Restarts the program without a network and sends the next message.
--@error Raises when a used connection is given up after seconds or Stop has to wait for a timer.
f.case("First message without a network", function(root, data)
    local main, port, peer = begin(root, data)
    f.answer(peer, f.stream("openai", "FIRST_DONE"))
    f.finished(main, "FIRST_DONE")
    op(main, "close")
    f.exit(0)
    f.start(root, root)
    main = f.control(nil, nil, "New chat  -  yaca")
    local list = f.control(f.control(main, nil, "Navigation"), "ListBox")
    op(list, "row", 1)
    f.control(nil, nil, "Count the runs  -  yaca")
    f.wire.unlisten()
    op(f.control(main, "Edit"), "text", "And now")
    f.click(main, "Send")
    -- Two repetitions, as for an unknown address, would be over after three seconds.
    f.wait(6000)
    f.wire.listen(port)
    f.answer(f.request(), f.stream("openai", "SECOND_DONE"))
    f.finished(main, "SECOND_DONE")
    -- A new chat over the same connection.
    f.wire.unlisten()
    op(main, "menu", 1001)
    f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "New subject")
    f.click(main, "Send")
    f.wait(6000)
    local stop = f.control(main, "Button", "Stop")
    local tick = n.now_ms()
    f.click(main, "Stop")
    -- Wait for the button to go away.
    --@param none Captures the button.
    --@return boolean True once the task has ended.
    f.until_ready(function() return op(stop, "visible") == 0 end, "stop during an outage")
    assert(((n.now_ms() - tick) & 0xffffffff) < 1500, "Stop waited for the next attempt")
    -- The network returns, and the interrupted task can go on.
    f.wire.listen(port)
    op(main, "menu", 1103)
    f.answer(f.request(), f.stream("openai", "THIRD_DONE"))
    f.finished(main, "THIRD_DONE")
    op(main, "close")
    f.exit(0)
end)

-- Start while the server of the last work folder is away. Windows alone waits about half a minute for it.
--@param root string Private copy of the application.
--@param data string Private folder with settings that name a folder at an address reserved for documentation.
--@return nil No return value.
--@effect Opens and closes the application once.
--@error Raises when the first window takes long or does not answer.
f.case("Start without the server of the last workspace", function(root, data)
    f.configure(data, nil, nil, "en", "[Agent]\r\nWorkspace=\\\\192.0.2." .. n.random_bytes(1):byte() .. "\\data\\web\r\n")
    local tick = n.now_ms()
    f.start(root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "sync")
    local spent = (n.now_ms() - tick) & 0xffffffff
    print("offline server", spent, "ms")
    assert(spent < 15000, "the window waited for a server")
    op(main, "close")
    f.exit(0)
end)
