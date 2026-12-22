--[[
Author: WaterRun
Date: 2026-12-22
File: bookmarks.lua
Description: Test pinned conversation order on a live private desktop, including filtered drag, cancellation, draft isolation, original workspace paths and a fresh restart.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local native = require("yaca.native")
local config = require("yaca.config")
local navigation = require("yaca.ui.navigation")

-- Verify the committed rank sequence using a new read of the disposable settings.
--@param data string Root of the test profile.
--@param items table Original contexts indexed by digit.
--@param sequence string Expected visible references from top to bottom.
--@return nil No return value.
--@effect Polls only the synthetic INI while the application commits a change.
--@error Fails for lost, duplicated or displaced conversations.
local function verify(data, items, sequence)
    -- Wait until all affected ranks have been written.
    --@param none Captures the disposable profile and expected order.
    --@return boolean True when each reference occupies its intended slot.
    f.until_ready(function()
        local cfg = config.load(data)
        if not cfg then return false end
        for i = 1, #sequence do
            if cfg.marked[items[tonumber(sequence:sub(i, i))].hash] ~= i then return false end
        end
        return true
    end, "bookmark ranks " .. sequence)
end

-- Exercise a sidebar drag without opening the dragged item. Move two filtered rows and restart.
--@param root string Test installation, also the synthetic working folder.
--@param data string Disposable settings and XML.
--@return nil No return value.
--@effect Mixes four marked records with an ordinary recent chat and reopens a moved item by pointer.
--@error Raises for a lost draft, a wrong hit target, a hidden-slot reorder or an incorrect reopened item.
f.case("Bookmark layout and stable drag", function(root, data)
    f.configure(data)
    local items, marks = {}, {}
    for i, title in ipairs({"Trace alpha", "Server", "Trace beta", "Trace gamma"}) do
        items[i] = f.session(data, root, title)
        marks[items[i].hash] = i
    end
    local recent = f.session(data, root, "Ordinary recent chat")
    local prefs = assert(config.load(data))
    assert(config.change(prefs, { marked = marks, animate = true }))
    -- Keep the process directory stable for input services which can outlive this private desktop.
    f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
    local main = f.control(nil, nil, "New chat  -  yaca")
    local input = f.control(main, "Edit")
    op(input, "text", "Keep this draft")
    local dock = f.control(main, nil, "Navigation")
    local pins = f.control(dock, "ListBox")
    assert(op(pins, "count") == 5 and not f.find(dock, "ListBox", nil, 2))
    assert(op(pins, "option", 5):find(recent.title, 1, true))
    assert(f.find(dock, "Button", "Recent and marked"))
    f.click(dock, "Recent and marked")
    -- Wait for the folded end state instead of sampling during the transition.
    --@param none Captures the private navigation dock.
    --@return boolean True when only the tree remains visible.
    f.until_ready(function()
        return not f.find(dock, "ListBox") and f.find(dock, "SysTreeView32") ~= nil
    end, "recent list collapsed with tree visible", 5000)
    f.click(dock, "Recent and marked")
    -- The drag target must be visible again and large enough to accept a pointer.
    --@param none Captures the list with five synthetic rows.
    --@return boolean True when its first row can receive input.
    f.until_ready(function()
        return f.find(dock, "ListBox") == pins and op(pins, "count") == 5 and op(pins, "point", 0, 25, 20) == 1
    end, "recent list restored", 5000)
    f.wait(280)
    if arg[2] then
        f.wait(350)
        local w, h, rgb = f.wire.capture(main)
        require("tools.png").write(assert(native.fs_full_path(arg[2])), w, h, rgb)
    end
    local catalog = require("yaca.sessions").list(data)
    local text = navigation.row({ tabs = {items = {}}, settings = prefs }, catalog[1], true)
    assert(text:match("\n[^\n]+\n(.+)$") == root, "workspace must be on its own line")
    assert(op(pins, "point", 0, 25, 20) == 1)
    op(pins, "drag", 1, 2)
    verify(data, items, "2134")
    assert(op(main, "text") == "New chat  -  yaca" and op(input, "text") == "Keep this draft")
    local page = f.menu(main, 1017, "Marked chats")
    local search = f.control(page, "Edit")
    local results = f.control(page, "ListBox")
    op(search, "text", "Trace")
    -- Select only the three matching labels. The first full-list slot must remain intact.
    --@param none Uses the visible native list.
    --@return boolean Whether the filtered result count is correct.
    f.until_ready(function() return op(results, "count") == 3 end, "filtered bookmark list")
    op(results, "drag", 3, 1)
    verify(data, items, "2413")
    op(results, "drag", 2, 0)
    f.wait(250)
    verify(data, items, "2413")
    f.close(main, page)
    assert(op(input, "text") == "Keep this draft")
    op(input, "text", "")
    op(main, "close")
    f.exit(0)
    f.wire.finish()
    f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
    main = f.control(nil, nil, "New chat  -  yaca")
    pins = f.control(f.control(main, nil, "Navigation"), "ListBox")
    assert(op(pins, "point", 1, 28, 21) == 1)
    f.control(nil, nil, "Server  -  yaca")
    op(main, "close")
    f.exit(0)
end)
