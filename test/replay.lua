--[[
Author: WaterRun
Date: 2026-12-25
File: replay.lua
Description: Measure many short turns separately from a single long response. Verify that switching the palette and reopening an active transcript retain its selection and position.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local native = require("yaca.native")
local sessions = require("yaca.sessions")
local evidence = arg[3] and assert(native.fs_full_path(arg[3]))
if evidence then assert(require("yaca.fsx").mkdirs(evidence)) end

-- Check the code highlight in a generated conversation before and after a long jump.
--@param main integer Top-level fixture frame supplying a complete print surface.
--@param reader integer RichEdit window belonging to the test process.
--@param theme string Current test palette.
--@param position string Synthetic viewport label included in the screenshot name.
--@return nil No return value.
--@effect Captures only the generated document when explicitly asked to collect evidence.
--@error Rejects missing markup or a previous palette surviving in the visible area.
local function verify_ink(main, reader, theme, position)
    local w, h, pixels = f.wire.capture(main)
    local colors = require("yaca.ui.ink").path
    local index = theme == "dark" and 2 or 1
    local current, old = string.pack(">I3", colors[index]), string.pack(">I3", colors[3 - index])
    local sample = position .. "-" .. theme
    require("tools.png").write(evidence .. "\\" .. sample .. ".png", w, h, pixels)
    local x, y = op(main, "bounds")
    local left, top, right, bottom = op(reader, "bounds")
    local found = false
    for line = top - y, bottom - y - 1 do
        local start = line * (w * 3 + 1) + 2 + 3 * (left - x)
        local row = pixels:sub(start, start + 3 * (right - left) - 1)
        if row:find(current:rep(3), 1, true) then found = true end
        assert(not row:find(old:rep(3), 1, true), "stale code background in " .. sample)
    end
    assert(found, "code background missing in " .. sample)
    print("verified", sample)
end

-- Reopen a fully generated context, read earlier answers and change theme via the local command interface.
--@param root string Fixture installation and workspace.
--@param data string Synthetic preferences and XML.
--@return nil No return value.
--@effect Creates a bounded history and opens it without any model or tool request.
--@error Raises if opening fails, input is blocked, a selection disappears or theme activation jumps.
f.case("Many-turn replay and palette", function(root, data)
    local turns = math.tointeger(tonumber(arg[2]) or 180)
    assert(turns and turns >= 30 and turns <= 5000)
    f.configure(data)
    local chat = sessions.new(root)
    chat.title = "Conversation record"
    for i = 1, turns do
        chat.messages[#chat.messages + 1] = { role = "user", content = "Check task " .. i }
        chat.messages[#chat.messages + 1] = { role = "assistant",
            content = "Checked **entry " .. i .. "**. No changes to " .. string.char(96) .. "文件.txt" .. string.char(96) .. "." }
    end
    assert(sessions.save(data, chat))
    local tick = native.now_ms()
    f.start(root, "--reopen", root, chat.title)
    local main = f.control(nil, nil, chat.title .. "  -  yaca")
    local reader = f.rich(main)
    assert(op(reader, "readonly") == 1)
    local size = op(reader, "length")
    local ready = (native.now_ms() - tick) & 0xffffffff
    print("turns", turns, "startup ms", ready, "length", size)
    io.stdout:flush()
    if op(reader, "text"):find("^[^\r\n]*Load more") then
        local text = op(reader, "text")
        assert(size > 1500 and size < 60000 and text:find("Check task " .. turns, 1, true))
        assert(not text:find("Check task 1\r", 1, true))
    else
        assert(size > turns * 50)
    end
    f.wait(220)
    local current, end_at = op(reader, "viewport")
    print("open scroll position", current, end_at)
    assert(current >= end_at - 8 and not f.find(main, "Button", "Follow latest"), "new transcript opened above its tail")
    local split = f.control(main, "Button", "Resize navigation pane")
    op(split, "split_drag", 95)
    f.wait(240)
    current, end_at = op(reader, "viewport")
    assert(current >= end_at - 8, "lost follow while resizing the pane")
    op(reader, "scrollbar", 6)
    op(reader, "scrollbar", 3)
    op(reader, "highlight", 128, 142)
    f.wait(250)
    local before = op(reader, "first_line")
    local input = f.control(main, "Edit")
    for _, theme in ipairs({ "dark", "light" }) do
        op(input, "text", "/theme " .. theme)
        tick = native.now_ms()
        op(f.control(main, "Button", "Send"), "click")
        -- Wait until the command has been fully processed by this specific editor.
        --@param none Captures the main editor.
        --@return boolean True if the local command was consumed.
        f.until_ready(function() return op(input, "text") == "" end, "theme applied")
        local a, b = op(reader, "highlighted")
        local at = op(reader, "first_line")
        assert(op(reader, "readonly") == 1, "theme left the document editable")
        print(theme, "ms", (native.now_ms() - tick) & 0xffffffff, "lines", before, at, "range", a, b)
        assert(op(reader, "length") == size and a == 128 and b == 142 and math.abs(before - at) <= 1, "theme lost reading state")
        if evidence then
            verify_ink(main, reader, theme, "start")
            op(reader, "scrollbar", 7)
            f.wait(75)
            local bottom = op(reader, "first_line")
            assert(bottom > at, "long jump did not reach later messages")
            verify_ink(main, reader, theme, "tail")
            op(reader, "scrollbar", 6)
            op(reader, "scrollbar", 3)
            f.wait(125)
            verify_ink(main, reader, theme, "return")
            local start, finish = op(reader, "highlighted")
            assert(start == 128 and finish == 142, "jump altered the selection")
            before = op(reader, "first_line")
            assert(before >= 0 and before < bottom, "jump did not return to earlier messages")
        end
    end
    op(main, "close")
    f.exit(0)
end)
