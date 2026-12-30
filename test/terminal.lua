--[[
Author: WaterRun
Date: 2026-12-30
File: terminal.lua
Description: Exercise the selected persistent local interpreter in a disposable test copy. No model, personal configuration or network connection is used.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local op = f.op

-- Verify that a second command sees the first command's environment and history stays per shell.
--@param root string Private working folder.
--@param data string Test-only settings folder.
--@return nil No return value.
--@effect Starts a CMD child, switches interpreters, stops the child and closes this private frame.
--@error Rejects lost input, missing output, unexpected shell startup or unresponsive cancellation.
f.case("Interactive local interpreter", function(root, data)
    f.configure(data)
    local place = root .. "\\[work] 1"
    assert(native.fs_mkdir(place))
    f.start(root, place)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local page = f.menu(main, 1211, "Command shells")
    local list = f.control(page, "ComboBox")
    local edit = f.rich(page)
    -- Submit only through the live prompt, never through the scrollback document.
    --@param text string Single synthetic local command.
    --@return nil No return value.
    --@effect Types into the editable tail and posts Enter to the selected shell.
    local function line(text)
        op(edit, "replace", text)
        op(edit, "key", 13)
    end
    local stop = f.control(page, "Button", "Stop")
    op(list, "choose", 3)
    f.wait(180)
    assert(op(stop, "enabled") == 0)
    assert(op(edit, "text") == "cmd>> ")
    line("set YACA_LOCAL_SAMPLE=seventeen")
    -- Wait for the posted Enter before a synchronous paste can change the same command.
    --@param none Reads the private terminal and Stop button.
    --@return boolean True when CMD owns a new empty prompt after the assignment.
    f.until_ready(function()
        return op(stop, "enabled") == 1 and op(edit, "text"):find("seventeen[\r\n]+cmd>> $") ~= nil
    end, "CMD assignment accepted")
    line("echo value-%YACA_LOCAL_SAMPLE%")
    f.expect(page, "value-seventeen")
    assert(not op(edit, "text"):find("cmd>> cmd>>", 1, true), "duplicate prompt")
    op(edit, "key", 38)
    f.wait(160)
    assert(op(edit, "text"):find("cmd>> echo value%-%%YACA_LOCAL_SAMPLE%%$"), "command recall")
    op(edit, "key", 40)
    f.wait(160)
    op(list, "choose", 1)
    f.wait(120)
    assert(op(stop, "enabled") == 0 and op(edit, "text") == "pwsh>> ")
    op(list, "choose", 3)
    f.wait(130)
    f.expect(page, "value-seventeen")
    if arg[2] then
        local w, h, pixels = f.wire.capture(main)
        require("tools.png").write(arg[2], w, h, pixels)
    end
    -- One batch can hold a UTF-8 file next to a system message in the console code page.
    local words = {}
    for i = 1, 12 do words[i] = "第" .. i .. "行：磁盘检查完成，没有发现坏扇区。" end
    assert(native.fs_write(place .. "\\words.txt", table.concat(words, "\r\n") .. "\r\n"))
    line("type words.txt & dir no-such-file")
    local shown = f.expect(page, "磁盘检查完成")
    for _, word in ipairs(words) do assert(shown:find(word, 1, true), "garbled line " .. word) end
    -- A slow program can pause in the middle of a character. The first part ends after two of its three bytes.
    local whole = "进度：正在读取第二块磁盘 END_OF_SPLIT"
    local cut = assert(whole:find("盘", 1, true)) + 1
    assert(native.fs_write(place .. "\\one.bin", whole:sub(1, cut)))
    assert(native.fs_write(place .. "\\two.bin", whole:sub(cut + 1) .. "\r\n"))
    line("type one.bin & ping -n 2 127.0.0.1 >nul & type two.bin")
    shown = f.expect(page, "END_OF_SPLIT\r")
    assert(shown:find(whole, 1, true), "a character cut by a pause was not joined")
    f.click(page, "Stop")
    -- Wait for the actual child to terminate before retiring its settings page.
    --@param none Uses the fixture stop button.
    --@return boolean True after the shell has exited.
    f.until_ready(function() return op(stop, "enabled") == 0 end, "terminal exit")
    f.click(page, "Clear")
    assert(op(edit, "text") == "cmd>> ")
    for index = 1, 2 do
        op(list, "choose", index)
        f.wait(200)
        if op(edit, "enabled") == 1 then
            line("$sample = 12; 'READY_' + $sample")
            f.expect(page, "READY_12")
            line("'SAVED_' + ($sample + 7)")
            f.expect(page, "SAVED_19")
            line("Set-Content here.txt " .. index .. "; 'WRITTEN_' + (2 + 3)")
            f.expect(page, "WRITTEN_5")
            assert(native.fs_read(place .. "\\here.txt", 100):find("^" .. index), "PowerShell ran in another folder")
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
