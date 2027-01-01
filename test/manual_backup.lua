--[[
Author: WaterRun
Date: 2026-12-23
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
    f.control(page, "Static", "0 selected, 1 shown, 2 total    Back up all includes hidden rows (1)    Not backed up 2")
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

-- A restored XML and its renamed successor share the conversation ID but remain separate rows.
--@param root string Private installation and working directory.
--@param data string Synthetic source profile.
--@return nil No returned values.
--@effect Selects each generation, then both, and checks the actual local backup files.
--@error Rejects expanded selections, lost selections or a copy containing unselected content.
f.case("Manual backup preserves individual generations", function(root, data)
    f.configure(data)
    local prefs = assert(config.load(data))
    assert(config.change(prefs, {backup=false, backup_dir=root .. "\\copies"}))
    local chat = f.session(data, root, "Earlier")
    local original = chat.id
    local path = assert(sessions.path(data, original))
    local first = assert(native.fs_read(path))
    chat.messages[2] = {role="assistant", content="Later content only"}
    assert(sessions.save(data, chat, "Later"))
    local second = assert(native.fs_read(sessions.path(data, chat.id)))
    assert(first ~= second and native.fs_write(path, first, true))
    local rows = sessions.list(data)
    assert(#rows == 2 and rows[1].hash == rows[2].hash)
    local index = rows[1].id == original and 1 or 2
    local base = backup.root(prefs, native.sys_info().computer) .. "\\CONTEXT\\"
    local a, b = base .. original .. ".xml", base .. chat.id .. ".xml"
    f.start(root, root)
    local main = f.control()
    local page = f.menu(main, 1019, "Backup and logs")
    local list = f.control(page, "ListBox")
    -- Wait for the initial cooperative scan before selecting any rows.
    --@param none Uses the private list box.
    --@return boolean True once both files appear.
    f.until_ready(function() return op(list, "count") == 2 end, "restored generations")
    for _, choice in ipairs({index, 3 - index, 0}) do
        if choice == 0 then f.click(page, "Select all") else op(list, "select_more", choice) end
        f.wait(100)
        local count = choice == 0 and 2 or 1
        assert(op(list, "selected_count") == count)
        f.click(page, "Back up selected")
        -- Observe each requested publication and allow the completion repaint to occur.
        --@param none Uses the expected output paths and this iteration's row selection.
        --@return boolean True once all explicitly requested files exist.
        f.until_ready(function()
            return (choice == 3 - index or native.fs_stat(a) ~= nil) and (choice == index or native.fs_stat(b) ~= nil)
        end, "manual backup of restored chat")
        f.wait(300)
        assert(op(list, "selected_count") == count, "selection expanded to the other generation")
        assert(native.fs_read(a) == ((choice == 0 or choice == index) and first or nil))
        assert(native.fs_read(b) == ((choice == 0 or choice ~= index) and second or nil))
        f.click(page, "Clear")
        if native.fs_stat(a) then assert(native.fs_remove(a)) end
        if native.fs_stat(b) then assert(native.fs_remove(b)) end
    end
    f.close(main, page)
    op(main, "close")
    f.exit(0)
end)

-- Keep an existing backup when the source of a later queued selection changes owner.
--@param root string Private installation with a synthetic backup folder.
--@param data string Local profile used only by this case.
--@return nil No return value.
--@effect Delays the first worker with a private lock, swaps the second XML and checks both logs and outputs.
--@error Rejects an unselected backup, a false successful event or a lost previous copy.
f.case("Queued backup keeps selected identity", function(root, data)
    f.configure(data)
    local settings = assert(config.load(data))
    assert(config.change(settings, {backup=false, backup_dir=root .. "\\copies"}))
    local second = f.session(data, root, "later")
    local first = f.session(data, root, "first")
    first.updated = first.updated + 60
    assert(sessions.save(data, first))
    assert(sessions.list(data)[1].hash == first.hash)
    local base = backup.root(settings, native.sys_info().computer) .. "\\CONTEXT\\"
    local a, b = base .. first.id .. ".xml", base .. second.id .. ".xml"
    assert(require("yaca.fsx").mkdirs(require("yaca.util").dirname(a)))
    local previous = assert(native.fs_read(sessions.path(data, second.id)))
    local lock = a .. ".yaca-lock"
    assert(native.fs_write(b, previous, true) and native.fs_write(lock, "", true))
    f.start(root, root)
    local main = f.control()
    local page = f.menu(main, 1019, "Backup and logs")
    f.click(page, "Select all")
    f.click(page, "Back up selected")
    assert(not native.fs_stat(a))
    assert(sessions.save(data, second, "moved"))
    local other = f.session(data, root, "later")
    assert(other.hash ~= second.hash and b == base .. other.id .. ".xml")
    assert(native.fs_remove(lock))
    -- Wait for both terminal events. The old program publishes the wrong file before reporting success.
    --@param none Uses the synthetic profile log and the two selected IDs.
    --@return boolean True after the correct success and conflict events.
    --@effect Reads only completed log segments and this fixture's private output, excluding transient writer locks.
    --@error Rejects publication of a different chat or a success event for the reused name.
    f.until_ready(function()
        local log = ""
        for _, entry in ipairs(native.fs_list(data .. "\\LOG") or {}) do
            if not entry.dir and not entry.reparse and entry.name:match("%.txt$") then
                log = log .. assert(native.fs_read(data .. "\\LOG\\" .. entry.name))
            end
        end
        assert(native.fs_read(b) == previous, "unselected conversation exported")
        assert(not log:find("\tsynced\t" .. second.hash, 1, true), "wrong chat reported synced")
        return log:find("\tsynced\t" .. first.hash, 1, true) ~= nil
            and log:find("\tbackup_failed\t" .. second.hash, 1, true) ~= nil
    end, "queued conflict")
    assert(native.fs_read(a) == native.fs_read(sessions.path(data, first.id)))
    assert(not native.fs_stat(base .. second.id .. ".xml"))
    f.close(main, page)
    op(main, "close")
    f.exit(0)
end)
