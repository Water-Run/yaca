--[[
Author: WaterRun
Date: 2026-12-13
File: manual_backup.lua
Description: Verify the effect of each backup action in a private fixture when automatic copying is off. The generated destination is a sibling of the temporary data directory.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local config = require("yaca.config")
local native = require("yaca.native")
local backup = require("yaca.backup")
local sessions = require("yaca.sessions")

-- Check no implicit writes, filtered selection, explicit all and later task isolation.
--@param root string Private test installation.
--@param data string Source data folder, outside the destination tree.
--@return nil No return value.
--@effect Copies only two test conversations inside the fixture, then answers one synthetic task over loopback.
--@error Fails if verification writes files or the manual command silently enables automatic copies.
f.case("Manual backup with automatic copying off", function(root, data)
    f.configure(data, f.wire.listen())
    local preferences = assert(config.load(data))
    assert(config.change(preferences, { backup = false, backup_dir = root .. "\\manual" }))
    local one = f.session(data, root, "One needle")
    local two = f.session(data, root, "Two")
    local folder = backup.root(preferences, native.sys_info().computer) .. "\\CONTEXT\\"
    local a, b = folder .. one.id .. ".xml", folder .. two.id .. ".xml"
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local page = f.menu(main, 1019, "Backup and logs")
    local search = f.control(page, "Edit", "")
    f.click(page, "Check status")
    f.wait(350)
    assert(not native.fs_stat(a) and not native.fs_stat(b))
    op(search, "text", "absent")
    f.wait(120)
    assert(op(f.control(page, "Button", "Clear filter"), "point", 1) == 1)
    f.wait(100)
    assert(op(search, "text") == "")
    op(search, "text", "needle")
    f.wait(120)
    f.control(page, "Static", "0 selected, 1 shown, 2 total    Back up all includes hidden rows (1)")
    op(main, "menu", 1101)
    f.wait(120)
    assert(f.control(main, nil, "Backup and logs") == page and op(search, "text") == "")
    op(search, "text", "needle")
    f.wait(150)
    f.click(page, "Select all")
    f.click(page, "Back up selected")
    -- Wait for an atomic publication rather than assuming a local disk speed.
    --@param none Captures the first expected output filename.
    --@return table|nil Destination metadata after the worker completes.
    f.until_ready(function() return native.fs_stat(a) end, "selected backup")
    assert(not native.fs_stat(b))
    assert(native.fs_read(a) == native.fs_read(sessions.path(data, one.id)))
    f.click(page, "Back up all")
    -- The complete command includes the hidden item and keeps the filter in place.
    --@param none Captures the second fixture path.
    --@return table|nil Destination metadata once available.
    f.until_ready(function() return native.fs_stat(b) end, "all backups")
    assert(op(search, "text") == "needle" and not config.load(data).backup)
    f.close(main, page)
    op(f.control(main, "Edit"), "text", "Synthetic later task")
    f.click(main, "Send")
    local peer = f.request()
    f.answer(peer, f.stream("openai", "LATER_TASK_DONE"))
    f.expect(main, "LATER_TASK_DONE")
    f.wait(500)
    local current = sessions.list(data)
    assert(#current == 3)
    for _, item in ipairs(current) do
        if item.hash ~= one.hash and item.hash ~= two.hash then assert(not native.fs_stat(folder .. item.id .. ".xml")) end
    end
    op(main, "close")
    f.exit(0)
end)
