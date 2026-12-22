--[[
Author: WaterRun
Date: 2026-12-22
File: publication.lua
Description: Exercise conflicting file saves, exact encoded byte limits, extraction rollback and ZIP naming with disposable data.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local util = require("yaca.util")
local docs = require("yaca.agent.documents")
local archive = require("yaca.archive")
local root = util.join(scratch, "publication")
assert(native.fs_mkdir(root, true))

-- Resolve only fixture-owned paths for the archive writer.
--@param name string Name under this case's scratch directory.
--@return string Absolute canonical path.
local function path(name)
    return util.canonical(util.join(root, name))
end
local writer = require("yaca.agent.scriptlib.archive").new(path)

-- Force another complete save at the Lua/native handoff after the last Lua revision check.
--@param none Uses a local work file and a temporary wrapper around the real publisher.
--@return nil No result.
--@effect Replaces one fixture file, restoring the original native entry point even on failure.
--@error Rejects stale edits, stale whole-file overwrites and leaked temporary files.
test("publish checks the previous version at replacement", function()
    local file, write = path("editor.txt"), native.fs_write
    for _, args in ipairs({{ old = "before", new = "after" }, { content = "overwrite" }}) do
        assert(write(file, "before"))
        local changed
        -- Install an independent editor's version before the checked native commit.
        --@param target string Work file in this fixture.
        --@param ... any Payload, exclusive flag and optional revision information.
        --@return boolean|nil Native publication result.
        --@return string|nil Native error.
        --@effect Writes two competing versions of this disposable file.
        --@error Rejects an unexpected target or failed competing write.
        native.fs_write = function(target, ...)
            assert(target == file and write(target, "edited"))
            changed = true
            return write(target, ...)
        end
        local ok, size, reason = pcall(docs.publish, file, args)
        native.fs_write = write
        assert(ok and changed and not size and reason, "stale editor overwrote an external save")
        equal(native.fs_read(file), "edited")
        for _, row in ipairs(assert(native.fs_list(root))) do assert(not row.name:match("^~yaca%-")) end
    end
end)

-- Exercise the final byte limit after BOM and UTF-16 conversion for both edit and write.
--@param none Uses the private work file.
--@return nil No result.
--@effect Writes an exactly 32 MiB fixture then removes it.
--@error Rejects publication above the limit or loss of the previous bytes.
test("edit bounds the encoded result", function()
    local file, limit = path("wide.txt"), 32 * 1024 * 1024
    local before = "\255\254" .. ("A\0"):rep(limit // 2 - 2) .. "B\0"
    assert(native.fs_write(file, before, true))
    assert(not docs.publish(file, { old = "B", new = "BCD" }), "oversized edit accepted")
    assert(not docs.publish(file, { content = ("a"):rep(limit // 2) }), "oversized write accepted")
    assert(native.fs_read(file) == before)
    equal(docs.publish(file, { old = "B", new = "C" }), limit)
    assert(native.fs_remove(file))
end)

for _, folder in ipairs({"alpha", "beta"}) do
    assert(native.fs_mkdir(path(folder), true))
    assert(native.fs_write(path(folder .. "/run.log"), folder, true))
end

-- Preserve a prior archive when inputs collapse to the same output member.
--@param none Uses ordinary fixture logs inside and outside the base.
--@return nil No result.
--@effect Attempts to replace a disposable archive, then reads back a valid one.
--@error Rejects ambiguous names or a change to a pre-existing archive on error.
test("zip rejects colliding relative names", function()
    local file = path("bundle.zip")
    assert(native.fs_write(file, "prior", true))
    for _, sources in ipairs({{"alpha", "beta"}, {"alpha", "alpha/run.log"}}) do
        local count, reason = writer.zip("bundle.zip", sources, {base = "alpha"})
        assert(not count and reason:find("run.log", 1, true), "duplicate member published")
        equal(native.fs_read(file), "prior")
    end
    equal(writer.zip("bundle.zip", {"alpha", "beta"}), 2)
    assert(archive.inspect(assert(native.fs_read(file))))
    equal(writer.read("bundle.zip", "beta/run.log"), "beta")
end)

-- Cancel after a staged member is replaced, modified or left alone.
--@param none Uses a two-member ZIP created inside the test folder.
--@return nil No result.
--@effect Substitutes a file in an extraction callback and checks rollback ownership.
--@error Rejects deletion of a replacement, a leaked clean member or partial publication.
test("cancel extract keeps external changes", function()
    assert(writer.zip("two.zip", {"alpha", "beta"}) == 2)
    local sample = assert(archive.inspect(assert(native.fs_read(path("two.zip")))))
    for _, mode in ipairs({"clean", "replace", "modify", "folder"}) do
        local parent = path(mode)
        assert(native.fs_mkdir(parent, true))
        local member
        -- Intervene between first and second member, before the destination exists.
        --@param done integer Number of completed members.
        --@return boolean False after observing the first member.
        --@effect Rewrites a test member or substitutes its parent in two of the cases.
        --@error Rejects missing staging data or an unexpected file identity.
        local function cancel(done)
            if done == 0 then return true end
            local row = assert(native.fs_list(parent))[1]
            assert(row and row.name:match("^yaca%-unzip%-"))
            local folder = util.join(parent, row.name .. "\\alpha")
            member = util.join(folder, "run.log")
            equal(native.fs_read(member), "alpha")
            if mode == "replace" then
                assert(native.fs_rename(member, member .. ".old"))
                assert(native.fs_write(member, "alpha", true))
            elseif mode == "modify" then
                assert(native.fs_write(member, "later"))
            elseif mode == "folder" then
                assert(native.fs_rename(folder, folder .. "-old"))
                assert(native.fs_mkdir(folder, true))
            end
            return false
        end
        local destination = util.join(parent, "output")
        local ok, reason = archive.extract(sample, destination, cancel)
        assert(not ok and reason == "zip_cancel" and member and not native.fs_stat(destination))
        if mode == "clean" then equal(#assert(native.fs_list(parent)), 0)
        elseif mode == "folder" then assert(native.fs_stat(util.dirname(member)))
        else equal(native.fs_read(member), mode == "replace" and "alpha" or "later") end
    end
end)

-- Emulate a same-file, same-length and same-time source change at the worker boundary.
--@param none Uses one selected revision and a real background copy.
--@return nil No result.
--@effect Changes only the private XML and substitutes its fresh metadata for the simulated preserved identity.
--@error Rejects export of either a newer generation or different bytes from the selected generation.
test("backup binds the clicked XML bytes", function()
    local backup = require("yaca.backup")
    local sessions = require("yaca.sessions")
    local sched = require("yaca.sched")
    local settings = assert(require("yaca.config").load(path("data")))
    settings.backup_dir, settings.logging = path("copies"), false
    local doc = sessions.new(root)
    doc.title, doc.messages = "entry", {{role = "user", content = "FIRST"}}
    assert(sessions.save(settings.data_dir, doc))
    local source = assert(sessions.path(settings.data_dir, doc.id))
    local before = assert(native.fs_read(source))
    local app = {settings = settings, catalog = {}}
    -- Exit only on a terminal comparison or copy event.
    --@param none Captures the one queued source.
    --@return nil No result.
    --@effect Ends the current nested test event loop.
    function app.backup_changed()
        if not app.backups.id then native.ui_quit(0) end
    end
    native.events_set_handler(sched.dispatch)
    for _, generation in ipairs({"2", "1"}) do
        assert(native.fs_write(source, before))
        local row = sessions.list(settings.data_dir)[1]
        backup.configure(app, true)
        local target = util.join(app.backups.root, "CONTEXT\\" .. row.id .. ".xml")
        assert(require("yaca.fsx").mkdirs(util.dirname(target)))
        assert(native.fs_write(target, before))
        local start, changed = native.fs_backup, false
        -- Simulate a filesystem that preserves the input identity and timestamp on overwrite.
        --@param input string Source XML.
        --@param output string Destination XML.
        --@param copy boolean Copy flag.
        --@param units integer Root prefix length in bytes.
        --@param selection string Original identity and FILETIME.
        --@param ... any Size and selected content reference.
        --@return integer|nil Worker id.
        --@return string|nil Native start error.
        --@effect Rewrites the source, then launches the real worker with equal metadata.
        --@error Rejects a different source selection, length or failed mutation.
        native.fs_backup = function(input, output, copy, units, selection, ...)
            assert(selection == row.identity .. row.stamp)
            local after = before:gsub('generation="1"', 'generation="' .. generation .. '"'):gsub("FIRST", "OTHER")
            assert(#before == #after and native.fs_write(source, after))
            changed = true
            return start(input, output, copy, units, native.fs_identity(source) .. native.fs_stat(source).stamp, ...)
        end
        local ok, err = pcall(backup.request, app, {row}, true)
        native.fs_backup = start
        assert(ok and changed, err)
        -- Bound worker completion without mistaking timeout for a verified failure.
        --@param none Uses the native test loop.
        --@return nil No result.
        --@effect Requests a failing exit after six seconds.
        local cancel = sched.after(6000, function() native.ui_quit(1) end)
        local code = native.ui_run()
        cancel()
        local state = backup.status(app, row)
        backup.stop(app)
        assert(code == 0 and state == "failed" and native.fs_read(target) == before, "unselected XML published")
    end
end)
