--[[
Author: WaterRun
Date: 2026-12-23
File: backup_integrity.lua
Description: Verify that the packaged backup page never replaces a readable conversation with an incomplete XML body.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local s = require("yaca.sessions")
local config = require("yaca.config")
local backup = require("yaca.backup")
local n = require("yaca.native")
-- Check a second real backup with a truncated source and a separate valid control.
--@param root string Test installation directory.
--@param data string Isolated profile.
--@return nil No value.
--@effect Runs the packaged application and damages only a generated test conversation.
--@error Rejects a missing backup, a changed good copy or an unexpected exit.
f.case("Readable backup", function(root, data)
    f.configure(data)
    local prefs = assert(config.load(data))
    assert(config.change(prefs, {backup = false, backup_dir = root .. "\\copies"}))
    local doc = f.session(data, root, "Archive")
    local file = s.path(data, doc.id)
    local good = assert(n.fs_read(file))
    local base = backup.root(prefs, n.sys_info().computer) .. "\\CONTEXT\\"
    local target = base .. doc.id .. ".xml"
    f.start(root, root)
    local main = f.control()
    local page = f.menu(main, 1019, "Backup and logs")
    f.click(page, "Back up all")
    -- Wait for the initial complete copy.
    --@param none Uses the known private target.
    --@return boolean True when all initial bytes are visible.
    f.until_ready(function() return n.fs_read(target) == good end, "initial backup")
    f.wait(350)
    local control = f.session(data, root, "Control")
    assert(n.fs_write(file, good:sub(1, assert(good:find("<Facts>", 1, true)) + 8)))
    assert(not s.load(data, doc.id))
    f.click(page, "Back up all")
    -- Require evidence of another successful job on this second click.
    --@param none Uses the new record.
    --@return boolean True after the control is backed up.
    f.until_ready(function() return n.fs_stat(base .. control.id .. ".xml") ~= nil end, "second backup")
    f.wait(500)
    assert(n.fs_read(target) == good, "readable backup overwritten")
    -- Look for the counts of both conversations below the list.
    --@param none Uses the open page.
    --@return boolean True once one copy is identical and the damaged conversation is reported.
    f.until_ready(function()
        for _, child in ipairs(f.op(f.control(page, "YacaWindow", "Backup and logs"), "children")) do
            local text = f.op(child, "class") == "Static" and f.op(child, "text") or ""
            if text:find("2 total", 1, true) then return text:find("Synced 1", 1, true) and text:find("Failed 1", 1, true) end
        end
    end, "counts of the backup states")
    f.close(main, page)
    -- Deleting a conversation with an identical copy says that the copy stays.
    page = f.menu(main, 1002, "All chats")
    f.op(f.control(page, "Edit"), "text", "Control")
    -- Narrow the page to the copied conversation.
    --@param none Uses the open page.
    --@return boolean True with one result.
    f.until_ready(function() return f.op(f.control(page, "ListBox"), "count") == 1 end, "one match")
    f.click(page, "Delete")
    local box, said = f.control(nil, "#32770"), ""
    for _, child in ipairs(f.op(box, "children")) do
        if f.op(child, "class") == "Static" then said = said .. f.op(child, "text") end
    end
    assert(said:find("identical copy", 1, true) and not said:find("cannot be undone", 1, true), said)
    f.op(box, "menu", 6)
    local path = assert(s.path(data, control.id))
    -- Wait for the confirmed removal.
    --@param none Uses the captured path.
    --@return boolean True once the conversation has gone.
    f.until_ready(function() return not n.fs_stat(path) end, "deleted conversation")
    assert(n.fs_stat(base .. control.id .. ".xml"), "the backup was deleted too")
    f.op(main, "close")
    f.exit(0)
end)
