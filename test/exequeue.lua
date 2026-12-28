--[[
Author: WaterRun
Date: 2026-12-29
File: exequeue.lua
Description: Check the selected next model on the packaged GUI using two local model names.
]]

package.path = "src/?.lua;" .. package.path
local sessions = require("yaca.sessions")
local f = require("test.fixture")
-- Exercise the visible model chooser and the next task sent by the actual package.
--@param root string Isolated copy of the executable.
--@param data string Its disposable profile.
--@return nil No result.
--@effect Exchanges local replies with the child and checks the resulting XML.
--@error Rejects wrong routing, an absent confirmation or a non-queued message.
f.case("queued route", function(root, data)
    local port = f.wire.listen()
    f.configure(data, port, "openai", "en", "[Connection.2]\r\nProtocol=openai\r\nName=alternate\r\n"
        .. "Endpoint=http://127.0.0.1:" .. port .. "/v1/chat/completions\r\n[Input]\r\nPriority=queue,guide,insert\r\n")
    f.start(root, root)
    local main = f.control()
    local edit = f.control(main, "Edit")
    f.op(edit, "text", "First task")
    f.click(main, "Send")
    local pending, one = f.request()
    local combo = f.control(main, "ComboBox")
    assert(f.op(combo, "choices") == 3 and f.op(combo, "enabled") == 1)
    f.op(combo, "choose", 2)
    local box = f.control(nil, "#32770", "Model connections")
    local seen = false
    for _, child in ipairs(f.op(box, "children")) do
        if f.op(child, "class") == "Static" and f.op(child, "text"):find("alternate is used from the next message on", 1, true) then seen = true end
    end
    assert(seen and f.op(box, "menu", 1) == 1)
    f.wait(200)
    assert(f.op(combo, "index") == 2)
    f.op(edit, "text", "Queued task")
    f.click(main, "Send")
    f.answer(pending, f.stream("openai", "FIRST_DONE"))
    local other, two = f.request()
    f.answer(other, f.stream("openai", "SECOND_DONE"))
    f.finished(main, "SECOND_DONE")
    f.op(edit, "text", "Manual comparison")
    f.click(main, "Send")
    local last, three = f.request()
    f.answer(last, f.stream("openai", "THIRD_DONE"))
    f.finished(main, "THIRD_DONE")
    f.op(main, "close")
    f.exit(0)
    local doc = assert(sessions.load(data, sessions.list(data)[1].id))
    print("confirmed selection", 2, "model names", one.model, two.model, three.model, "delivery", doc.messages[3].delivery)
    assert(doc.messages[3].delivery == "queue" and doc.messages[3].content == "Queued task")
    assert(one.model == "local-chat" and three.model == "alternate" and two.model == "alternate", "queued task used previous connection")
end)
