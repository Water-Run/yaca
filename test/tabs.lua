--[[
Author: WaterRun
Date: 2026-12-12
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
    f.click(guide, "Next")
    assert(op(topics, "selection") == 2)
    f.click(guide, "Previous")
    assert(op(topics, "selection") == 1)
    op(topics, "row", 12)
    f.wait(200)
    assert(op(f.control(guide, "Button", "Next"), "enabled") == 0)
    op(main, "close")
    f.exit(0)
end)
