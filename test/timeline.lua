--[[
Author: WaterRun
Date: 2026-12-25
File: timeline.lua
Description: Drive a split provider response to verify timestamps, measured streaming speed, transient reasoning disclosure and message actions without writing to the user clipboard.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local op = f.op
local sessions = require("yaca.sessions")

-- Capture only a private program showing the synthetic messages below.
--@param main integer Test-owned window.
--@param name string Screenshot stem.
--@return nil No return value.
--@effect Writes a PNG only when explicitly requested.
local function shot(main, name)
    if not arg[2] then return end
    local w, h, rgb = f.wire.capture(main)
    require("tools.png").write(arg[2] .. "-" .. name .. ".png", w, h, rgb)
end

-- Check the actual control while receiving and after the saved generation can be reopened.
--@param root string Private child and working folder.
--@param data string Isolated configuration.
--@return nil No return value.
--@effect Uses the loopback server and test desktop only.
--@error Rejects a visible collapsed note, leaked reasoning, missing metrics or unusable controls.
f.case("Conversation timing and disclosure", function(root, data)
    f.configure(data, f.wire.listen())
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "Read the sample")
    f.click(main, "Send")
    local peer = f.request()
    local head = 'data: {"choices":[{"delta":{"reasoning_content":"synthetic reasoning sample"}}]}\n\n'
    local tail = f.stream("openai", "## Result\n\nThe sample contains **two** records.", nil, true)
        .. 'data: {"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":41,"completion_tokens":13}}\n\ndata: [DONE]\n\n'
    f.answer(peer, head, 200, tail)
    f.expect(main, "synthetic reasoning sample")
    f.wait(1090)
    assert(f.wire.respond(peer, tail, false))
    f.finished(main, "Show reasoning")
    f.wait(300)
    -- Hide the navigation pane, so that even a small test desktop has room for every pair of facts.
    f.menu(main, 1013)
    for _, caption in ipairs({ "Last reply", "Elapsed", "Compacted", "Messages", "Tokens", "XML" }) do
        f.control(main, "Static", caption)
    end
    local rich = f.rich(main)
    local text = op(rich, "text")
    assert(not text:find("synthetic reasoning sample", 1, true))
    assert(text:find("%d%d:%d%d") and text:find("two"))
    local item = assert(sessions.list(data)[1])
    local raw = assert(native.fs_read(assert(sessions.path(data, item.id))))
    assert(not raw:find("synthetic reasoning sample", 1, true))
    local session = assert(sessions.load(data, item.id))
    assert(session.finished and session.elapsed >= 900 and session.metrics.ttft and session.metrics.output == 13)
    assert(session.messages[#session.messages].model == "local-chat", "saved model should match the connection at send time")
    assert(session.metrics.generation > 0)
    shot(main, "done")
    local _, y, _, b = op(rich, "bounds")
    op(rich, "point", 1, 45, 10)
    f.wait(100)
    assert(not f.find(main, "Button", "Follow latest"), "clicking a short transcript paused following")
    local hit
    for pos = 20, math.min(b - y - 3, 390), 9 do
        op(rich, "point", 1, 45, pos)
        f.wait(20)
        if op(rich, "text"):find("Hide reasoning", 1, true) then hit = pos break end
    end
    assert(hit and op(rich, "text"):find("synthetic reasoning sample", 1, true), "disclosure not clickable")
    shot(main, "open")
    op(rich, "point", 1, 45, hit)
    f.wait(130)
    assert(not op(rich, "text"):find("synthetic reasoning sample", 1, true))
    op(rich, "hover")
    local info = f.control(main, "Button", "Info")
    assert(op(f.control(main, "Button", "Copy"), "point", 0) == 1)
    shot(main, "hover")
    op(rich, "hover")
    assert(op(info, "point", 1) == 1)
    local dialog = f.control(nil, nil, "Conversation details")
    f.expect(dialog, "Read the sample")
    f.expect(dialog, "local-chat")
    f.expect(dialog, "TTFT")
    shot(dialog, "details")
    f.click(dialog, "Close")
    op(main, "close")
    f.exit(0)
end)
