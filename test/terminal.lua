--[[
Author: WaterRun
Date: 2026-12-13
File: terminal.lua
Description: Exercise the selected persistent local interpreter in a disposable test copy. No model, personal configuration or network connection is used.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op

-- Verify that a second command sees the first command's environment and history stays per shell.
--@param root string Private working folder.
--@param data string Test-only settings folder.
--@return nil No return value.
--@effect Starts a CMD child, switches interpreters, stops the child and closes this private frame.
--@error Rejects lost input, missing output, unexpected shell startup or unresponsive cancellation.
f.case("Interactive local interpreter", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local page = f.menu(main, 1211, "Command shells")
    local list = f.control(page, "ListBox")
    local edit = f.control(page, "Edit")
    local stop = f.control(page, "Button", "Stop")
    op(list, "row", 3)
    f.wait(180)
    assert(op(stop, "enabled") == 0)
    op(edit, "text", "set YACA_LOCAL_SAMPLE=seventeen")
    f.click(page, "Run")
    f.wait(380)
    op(edit, "text", "echo value-%YACA_LOCAL_SAMPLE%")
    f.click(page, "Run")
    f.expect(page, "value-seventeen")
    assert(not op(f.rich(page), "text"):find(">> echo", 1, true), "duplicate prompt")
    op(list, "row", 1)
    f.wait(120)
    assert(op(stop, "enabled") == 0 and op(f.rich(page), "length") == 0)
    op(list, "row", 3)
    f.wait(130)
    f.expect(page, "value-seventeen")
    if arg[2] then
        local w, h, pixels = f.wire.capture(main)
        require("tools.png").write(arg[2], w, h, pixels)
    end
    f.click(page, "Stop")
    -- Wait for the actual child to terminate before retiring its settings page.
    --@param none Uses the fixture stop button.
    --@return boolean True after the shell has exited.
    f.until_ready(function() return op(stop, "enabled") == 0 end, "terminal exit")
    f.click(page, "Clear")
    assert(op(f.rich(page), "length") == 0)
    for index = 1, 2 do
        op(list, "row", index)
        f.wait(200)
        if op(edit, "enabled") == 1 then
            op(edit, "text", "$sample = 12")
            f.click(page, "Run")
            f.wait(140)
            op(edit, "text", "'SAVED_' + ($sample + 7)")
            f.click(page, "Run")
            f.expect(page, "SAVED_19")
            print("PowerShell session", index, "PASS")
            f.click(page, "Stop")
            -- Confirm termination of each separately selected interpreter.
            --@param none Captures the current stop button.
            --@return boolean True when this process no longer accepts input.
            f.until_ready(function() return op(stop, "enabled") == 0 end, "PowerShell exit")
        end
    end
    op(main, "close")
    f.exit(0)
end)
