--[[
Author: WaterRun
Date: 2026-12-22
File: surface.lua
Description: Check a posted second launch, draft navigation, the live clock, the last sound option and reader mode reversal.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local util = require("yaca.util")
local f = require("test.fixture")
local op = f.op

-- Find the live time sample in one visible General section.
--@param parent integer Settings document or viewport.
--@return string|nil Current date and time or nil until controls finish loading.
local function stamp(parent)
    for _, child in ipairs(op(parent, "children")) do
        if op(child, "class") == "Static" then
            local text = op(child, "text")
            if text:match("%d%d:%d%d:%d%d") then return text end
        elseif op(child, "class") == "YacaWindow" then
            local found = stamp(child)
            if found then return found end
        end
    end
end

-- Exercise only the staged program and the native launch path used by a second instance.
--@param root string Isolated program and workspace directory.
--@param data string Private settings and history.
--@return nil No return value.
--@effect Creates a Markdown file, changes tabs, waits through a clock tick and exits.
--@error Raises for a lost draft, duplicate owner, stale clock, clipped switch or reader mode error.
f.case("Navigation and repeated launch", function(root, data)
    f.configure(data)
    local path = util.join(root, "sample.md")
    assert(native.fs_write(path, "# Marker\n\nBody", true))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local dpi = op(main, "dpi")
    op(main, "resize", 1080 * dpi // 96, 760 * dpi // 96)
    op(main, "menu", 1001)
    f.control(nil, nil, "New chat 2  -  yaca")
    local list = f.control(f.control(main, nil, "Navigation"), "ListBox")
    assert(op(list, "count") == 1 and #require("yaca.sessions").list(data) == 0)
    local options = f.menu(main, 1206, "General")
    local initial = assert(stamp(options))
    f.wait(1350)
    assert(stamp(options) ~= initial, "clock sample did not advance")
    local sounds = f.menu(main, 1213, "Sounds")
    for _, cue in ipairs({ "Test failed", "Copied", "Backup finished" }) do
        assert(op(f.control(sounds, "Button", cue), "point", 0) == 1, "clipped sound: " .. cue)
    end
    local key = util.hex(native.sha256(util.canonical(native.fs_full_path(data)):lower()))
    local first, reason = native.ui_instance(key, path, false)
    assert(first == false, reason or "second launch acquired a duplicate profile")
    local page = f.control(main, nil, "Markdown viewer")
    assert(not f.find(0, "YacaWindow", "yaca is already running"), "explicit file launch interrupted")
    f.expect(page, "Marker")
    f.click(page, "Show source")
    f.expect(page, "# Marker")
    op(main, "menu", 1101)
    f.wait(180)
    assert(not op(f.rich(page), "text"):find("# Marker", 1, true))
    op(main, "menu", 1005)
    f.exit(0)
end)
