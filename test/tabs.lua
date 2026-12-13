--[[
Author: WaterRun
Date: 2026-12-13
File: tabs.lua
Description: Verify real tab drag hit testing, native order, focus-independent drafts, illustrated chapter navigation, close behavior and text viewer paging in a disposable, private Yaca copy.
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

-- Open a file of about ten pages from the command line and turn pages in the text viewer.
--@param root string Disposable installation.
--@param data string Synthetic blank settings directory.
--@return nil No return value.
--@effect Writes one sample file and reads it only through the viewer.
--@error Raises when the viewer loads the whole file or a page does not change.
f.case("Text viewer pages through a large file", function(root, data)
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
    assert(#op(view, "text") < 200000, "the viewer must not load the whole file")
    f.click(main, "Next page")
    -- Wait for the second page, which starts on a later line.
    --@param none Uses the viewer document.
    --@return boolean True once the page changed.
    f.until_ready(function()
        local first = tonumber(op(view, "text"):match("^line (%d+)"))
        return first and first > 3000
    end, "second page")
    f.click(main, "Previous page")
    -- Wait for the first page again.
    --@param none Uses the viewer document.
    --@return boolean True once the first line is shown again.
    f.until_ready(function() return op(view, "text"):find("^line 00001") ~= nil end, "back to the first page")
    op(main, "close")
    f.exit(0)
end)
