--[[
Author: WaterRun
Date: 2026-12-13
File: tabs.lua
Description: Verify real tab drag hit testing, native order, focus-independent drafts, illustrated chapter navigation and close behavior in a disposable, private Yaca copy.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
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
    local text = f.find(guide, "RICHEDIT50W") or f.control(guide, "RichEdit20W")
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
    assert(chapters >= 100 and op(topics, "selection") == 2)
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

-- Verify that the Settings link opens an independent editor, not the normal unsaved source tab.
--@param root string Disposable installation.
--@param data string Synthetic blank settings directory.
--@return nil No return value.
--@effect Edits one safe numeric property and checks the visible editor on return.
--@error Raises for a lost draft, incorrect save path or inaccessible INI page.
f.case("Configuration link and independent editor", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local page = f.menu(main, 1022, "Code editor")
    local source = f.find(page, "RICHEDIT50W") or f.control(page, "RichEdit20W")
    op(source, "text", "local draft = 42")
    local general = f.menu(main, 1206, "General")
    f.click(general, "Open configuration file")
    f.control(nil, nil, "config.ini  -  yaca")
    local edit = f.find(main, "RICHEDIT50W") or f.control(main, "RichEdit20W")
    local raw = op(edit, "text")
    assert(raw:find("[Yaca]", 1, true))
    op(edit, "text", (raw:gsub("RecentCount%s*=%s*12", "RecentCount = 27")))
    f.click(main, "Save")
    -- Wait for the real editor replacement and typed reload.
    --@param none Uses the synthetic application directory.
    --@return boolean True when the changed count is visible on disk.
    f.until_ready(function() return require("yaca.config").load(data).recent_limit == 27 end, "config editor")
    f.menu(main, 1022, "Code editor")
    assert(op(source, "text") == "local draft = 42")
    op(source, "text", "")
    f.wait(420)
    op(main, "close")
    f.exit(0)
end)
