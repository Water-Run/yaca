--[[
Author: WaterRun
Date: 2026-12-29
File: stall.lua
Description: A connection that has died without being closed. A reply that began and then brings nothing is asked for again after two minutes in real time, not earlier, and the first half does not stay on screen.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local f = require("test.fixture")
local op = f.op

-- Stop in the middle of a reply and keep the connection open.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Takes a little over two minutes, because the real limit is waited for.
--@error Raises when the request is repeated too early, too late or not at all, or when the fragment remains.
f.case("Silent connection", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "Tell me something")
    f.click(main, "Send")
    local peer = f.request()
    local half = f.stream("openai", "FIRST_HALF", nil, true)
    f.wire.respond(peer, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: " .. (#half + 4000)
        .. "\r\nConnection: close\r\n\r\n" .. half, true)
    f.expect(main, "FIRST_HALF")
    local start = native.now_ms()
    assert(not f.wire.request(105000), "asked again before the limit")
    -- The status line says how long nothing has come.
    --@param none Reads the labels of the window.
    --@return boolean True once the silence is mentioned.
    f.until_ready(function()
        for _, child in ipairs(op(main, "children")) do
            for _, part in ipairs(op(child, "children")) do
                if op(part, "class") == "Static" and op(part, "text"):lower():find("nothing received for", 1, true) then return true end
            end
        end
        return false
    end, "silence in the status line")
    local again = assert(f.wire.request(40000), "the silent connection was never replaced")
    local waited = (native.now_ms() - start) & 0xffffffff
    print("asked again after ms", waited)
    f.answer(again, f.stream("openai", "COMPLETE_REPLY"))
    f.finished(main, "COMPLETE_REPLY")
    assert(not op(f.rich(main), "text"):find("FIRST_HALF", 1, true), "the first half stayed on screen")
    op(main, "close")
    f.exit(0)
end)
