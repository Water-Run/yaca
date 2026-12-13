--[[
Author: WaterRun
Date: 2026-12-13
File: codecopy.lua
Description: Check the copy action offered on a code block in the transcript: hidden at first, shown while the pointer rests on the block, hidden again elsewhere. The clipboard is not touched.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op

-- Answer with a fenced block and move the pointer over the transcript.
--@param root string Private program copy.
--@param data string Isolated profile.
--@return nil No return value.
--@effect Drives the loopback model and the transcript.
--@error Raises when the action never appears over the block or stays visible elsewhere.
f.case("Code block copy action", function(root, data)
    f.configure(data, f.wire.listen())
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "Show the command")
    f.click(main, "Send")
    local peer = f.request()
    f.answer(peer, f.stream("openai", "Run this:\n\n```bat\ndir /s /b\nwhere lua\n```\n\nThat lists every file."))
    f.expect(main, "every file")
    f.wait(300)
    local rich = f.rich(main)
    -- The fixture finds visible windows only, so a missing button is a hidden one.
    assert(not f.find(main, "Button", "Copy code"), "copy action visible before any pointer movement")
    local _, top, _, bottom = op(rich, "bounds")
    local shown
    for y = 8, bottom - top - 8, 10 do
        op(rich, "hover", 0, 160, y)
        if f.find(main, "Button", "Copy code") then shown = y break end
    end
    assert(shown, "copy action never appeared over the code block")
    op(rich, "hover", 0, 160, 8)
    assert(not f.find(main, "Button", "Copy code"), "copy action stayed visible away from the block")
    op(main, "close")
    f.exit(0)
end)
print("Code block copy action PASS")
