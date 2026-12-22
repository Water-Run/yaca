--[[
Author: WaterRun
Date: 2026-12-22
File: tabs.lua
Description: Verify tab dragging, order, drafts, guide navigation, closing, code and text paging and Markdown preview in a disposable, private yaca copy.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local op = f.op

-- Move the oldest document past two tabs without activating it or disturbing a draft.
--@param root string Temporary installation.
--@param data string Synthetic application data.
--@return nil No return value.
--@effect Uses only fixture-owned child windows and waits for posted strip operations.
--@error Raises if a drag changes active document, loses input or moves the wrong tab.
f.case("Tab drag, draft and keyboard order", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local editor = f.control(main, "Edit")
    op(editor, "text", "draft kept through drag")
    f.menu(main, 1301, "About")
    f.menu(main, 1302, "Getting started")
    local first = f.control(main, "Button", "New chat")
    local about = f.control(main, "Button", "About")
    local last = f.control(main, "Button", "Getting started")
    -- The plus button exposes the same accessible name as the initial document.
    if op(first, "left") > op(about, "left") then first = f.control(main, "Button", "New chat", 2) end
    assert(op(first, "left") < op(about, "left") and op(about, "left") < op(last, "left"))
    op(first, "tab_drop", last, true)
    -- Compare final screen coordinates, independent of theme, DPI and title length.
    --@param none Captures the title controls.
    --@return boolean True after layout has processed the drop.
    f.until_ready(function() return op(first, "left") > op(last, "left") end, "drag tab to end")
    assert(op(main, "text") == "Getting started  -  yaca")
    op(first, "tab_drop", about, false)
    -- Confirm the reverse move before requesting a keyboard reorder.
    --@param none Captures the same live controls.
    --@return boolean True after the inactive source is first.
    f.until_ready(function() return op(first, "left") < op(about, "left") end, "drag tab back")
    op(main, "menu", 1025)
    f.wait(170)
    assert(op(last, "left") < op(about, "left"))
    op(main, "menu", 1008)
    f.wait(170)
    assert(op(editor, "visible") == 1 and op(editor, "text") == "draft kept through drag")
    op(editor, "text", "")
    op(last, "click")
    local guide = f.control(main, nil, "Getting started")
    local topics = f.control(guide, "ListBox")
    local previous = f.control(guide, "Button", "Previous")
    assert(op(previous, "enabled") == 0)
    local text = f.rich(guide)
    op(text, "scrollbar", 7)
    f.wait(180)
    local line = op(text, "first_line")
    op(text, "center")
    local shrink = f.control(guide, "Button", "Zoom out  (Esc)")
    op(shrink, "click")
    f.wait(210)
    assert(op(shrink, "visible") == 0 and op(text, "first_line") == line)
    op(text, "center")
    f.control(guide, "Button", "Zoom out  (Esc)")
    op(main, "menu", 1101)
    f.wait(180)
    assert(op(shrink, "visible") == 0 and op(text, "first_line") == line)
    local last_row = op(topics, "count")
    local chapters = last_row - 2
    assert(chapters == f.guide_topics("en") and op(topics, "selection") == 2)
    f.click(guide, "Next")
    f.control(guide, "Static", "2 / " .. chapters)
    assert(op(topics, "selection") == 3)
    f.click(guide, "Previous")
    f.control(guide, "Static", "1 / " .. chapters)
    assert(op(topics, "selection") == 2)
    op(topics, "row", last_row)
    f.control(guide, "Static", chapters .. " / " .. chapters)
    assert(op(f.control(guide, "Button", "Next"), "enabled") == 0)
    op(main, "close")
    f.exit(0)
end)

-- Check explicit source selection, including Markdown files also supported by the formatted reader.
--@param root string Disposable installation.
--@param data string Synthetic blank settings directory.
--@return nil No return value.
--@effect Cancels and accepts the native file picker, then switches between source and preview.
--@error Raises on unexpected tab changes or a lost source position, selection or preview.
f.case("View code/text preserves the source through preview and cancel", function(root, data)
    f.configure(data)
    local file = root .. "\\notes.md"
    assert(native.fs_write(file, "# Original\r\n" .. ("- **demo** item\r\n"):rep(240), true))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    f.menu(main, 1036)
    f.browse("View code/text", nil)
    -- The picker can disappear before Windows re-enables its owner on the test desktop.
    --@param none Captures the original application frame.
    --@return boolean True once the frame accepts another menu command.
    f.until_ready(function() return op(main, "enabled") == 1 end, "file picker returned control to the frame")
    op(main, "sync")
    assert(f.control(nil, nil, "New chat  -  yaca") == main)
    f.menu(main, 1036)
    f.browse("View code/text", file)
    local page = f.control(main, nil, "View code/text")
    local source = f.rich(page)
    assert(op(source, "text"):find("^# Original"))
    op(source, "highlight", 80, 91)
    op(source, "scroll", 38)
    local first = op(source, "first_line")
    assert(first > 0)
    op(f.control(page, "ComboBox"), "choose", 2)
    f.wait(170)
    assert(op(source, "first_line") == first, "highlighting moved the view")
    for round = 1, 2 do
        f.click(page, "Markdown preview")
        local back = f.control(page, "Button", "Back to source")
        if round == 1 then
            f.menu(main, 1036)
            f.browse("View code/text", nil)
            f.click(page, "Back to source")
        else
            op(back, "key", 27)
        end
        f.control(page, "Button", "Markdown preview")
        local start, stop = op(source, "highlighted")
        assert(start == 80 and stop == 91, "source selection lost")
        assert(op(source, "first_line") == first, "preview moved the view")
    end
    op(main, "close")
    f.exit(0)
end)

-- Open a file of about ten pages from the command line and turn pages in the source tab.
--@param root string Disposable installation.
--@param data string Synthetic blank settings directory.
--@return nil No return value.
--@effect Writes one sample file and reads it only through the viewer.
--@error Raises when the viewer loads the whole file or a page does not change.
f.case("View code/text pages through a large file", function(root, data)
    f.configure(data)
    local lines = {}
    for i = 1, 30000 do lines[i] = string.format("line %05d local value = %d -- note", i, i) end
    local file = root .. "\\sample.lua"
    assert(native.fs_write(file, table.concat(lines, "\r\n"), true))
    f.start(root, file)
    local main = f.control(nil, nil, "sample.lua  -  yaca")
    local view = f.rich(main)
    -- Wait for the first page.
    --@param none Uses the viewer document.
    --@return boolean True once the first line is shown.
    f.until_ready(function() return op(view, "text"):find("^line 00001") ~= nil end, "first page")
    local limit = require("yaca.ui.viewer").PAGE
    local next_line, used = 1, 0
    while used + #lines[next_line] + 2 <= limit do
        used = used + #lines[next_line] + 2
        next_line = next_line + 1
    end
    assert(op(view, "length") == used, "first page must end at the last complete line")
    local syntax = f.control(main, "ComboBox")
    for _, distance in ipairs({ 48, 70, -32 }) do
        local before = op(view, "first_line")
        op(view, "scroll", distance)
        local first = op(view, "first_line")
        assert(first > 0 and (first - before) * distance > 0, "source did not scroll in the requested direction")
        for _, choice in ipairs({ 2, 1 }) do
            op(syntax, "choose", choice)
            f.wait(290)
            assert(op(view, "first_line") == first, "syntax change shifted a long page")
        end
    end
    f.click(main, "Next page")
    -- Wait for the second page, which starts on a later line.
    --@param none Uses the viewer document.
    --@return boolean True once the page changed.
    f.until_ready(function()
        local first = tonumber(op(view, "text"):match("^line (%d+)"))
        return first == next_line
    end, "second page")
    f.click(main, "Previous page")
    -- Wait for the first page again.
    --@param none Uses the viewer document.
    --@return boolean True once the first line is shown again.
    f.until_ready(function() return op(view, "text"):find("^line 00001") ~= nil end, "back to the first page")
    op(main, "close")
    f.exit(0)
end)
