--[[
Author: WaterRun
Date: 2026-12-29
File: media.lua
Description: Exercise detached mirrors, interrupted renames, retained edits and long-lived clocks in private test directories.
]]

local test, equal, scratch = ...
local n = require("yaca.native")
local util = require("yaca.util")
local config = require("yaca.config")
local join = util.join

-- Create a single-generation XML in a separate mirror with a configurable removable letter.
--@param label string Unique directory under this unit run.
--@param letter string|nil Simulated removable drive of the isolated session store.
--@return table Fresh store with no catalog from another test.
--@return string Absolute test data directory.
--@return table Persisted conversation.
--@effect Creates a disposable configuration and a conversation with a known title.
--@error Raises if the first generation cannot be committed.
local function setup(label, letter)
    local store = assert(loadfile("src/yaca/sessions.lua"))()
    local data = join(scratch, label)
    assert(config.load(data))
    store.portable_drive = letter
    local item = store.new("X:\\work")
    item.messages = { { role = "user", content = "Sample" } }
    assert(store.save(data, item))
    return store, data, item
end

-- Preserve real messages when a legacy provider supplied an invalid optional cache count.
--@param none Uses one fixture with a normal duration and an invalid cached statistic.
--@return nil No returned values.
--@effect Saves two generations and injects a negative counter into the first XML.
--@error Fails if an invalid statistic blocks loading, survives saving or masks broken structural fields.
test("optional cache count never invalidates a conversation", function()
    local store, data, item = setup("old-usage")
    item.messages[2] = { role="assistant", content="answer", metrics={duration=17, cached=-1} }
    assert(store.save(data, item))
    local path = assert(store.path(data, item.id))
    local bytes = assert(n.fs_read(path))
    assert(not bytes:find('cached="', 1, true))
    local old = bytes:gsub('duration="17"', 'duration="17" cached="-1"')
    assert(old ~= bytes and n.fs_write(path, old))
    local restored = assert(store.load(data, item.id))
    equal(restored.messages[2].content, "answer")
    equal(restored.metrics.duration, 17)
    equal(restored.metrics.cached, nil)
    assert(store.save(data, restored))
    local clean = assert(n.fs_read(path))
    assert(not clean:find('cached="', 1, true))
    assert(n.fs_write(path, (clean:gsub('generation="%d+"', 'generation="-1"'))))
    assert(not store.load(data, item.id))
end)

-- Keep the last second of the signed 32-bit epoch and the following years round-trippable.
--@param none Uses fixed UTC values without changing the system time.
--@return nil No return value.
--@effect Commits several generations and parses their XML.
--@error Rejects overflow, invalid leap days or a lost second.
test("XML and Lua clocks survive 2038", function()
    local store, data, item = setup("year2038")
    for _, pair in ipairs({{2147483647,"2038-01-19 03:14:07"},{2147483648,"2038-01-19 03:14:08"},
        {4107542400,"2100-03-01 00:00:00"},{13574563200,"2400-02-29 00:00:00"}}) do
        local at = pair[1]
        equal(os.date("!%Y-%m-%d %H:%M:%S", at), pair[2])
        equal(os.difftime(at, at - 1), 1)
        equal(os.time(os.date("*t", at)), at)
        item.updated, item.messages[1].at = at, at
        assert(store.save(data, item))
        local restored = assert(store.load(data, item.id))
        equal(restored.updated, at)
        equal(restored.messages[1].at, at)
    end
end)

-- Leave two distinct histories visible when a portable letter is also an older absolute address.
--@param none Uses logical letters and real XML directories.
--@return nil No return value.
--@effect Relocates only the detached group after a simulated confirmation.
--@error Rejects an implicit rebind, a hidden sibling or a move of the active mirror.
test("ambiguous drive history requires explicit relocation", function()
    local store, data, local_item = setup("two-volumes")
    store.portable_drive = "X"
    local travel = store.new("X:\\work")
    travel.messages = {{role="user",content="Sample"}}
    assert(store.save(data, travel))
    local list = store.list(data)
    equal(#list, 2)
    local old = list[1].hash == local_item.hash and list[1] or list[2]
    assert(old.detached and not store.load(data, old.id))
    -- What cannot be opened can still be deleted, and nothing else goes with it.
    local spare = store.new("X:\\work")
    spare.messages = {{role="user",content="Unwanted"}}
    store.portable_drive = nil
    assert(store.save(data, spare))
    store.portable_drive = "X"
    local unwanted
    for _, item in ipairs(store.list(data)) do if item.hash == spare.hash then unwanted = item end end
    assert(unwanted.detached and not store.prepare_delete(data, unwanted))
    assert(store.delete(data, assert(store.prepare_delete(data, unwanted, unwanted.detached))))
    equal(#store.list(data), 2)
    assert(store.relocate(data, old.workspace, {old}, "Y:\\recovered"))
    equal(assert(store.load(data, "Y\\recovered\\Sample")).hash, local_item.hash)
    equal(assert(store.load(data, travel.id)).hash, travel.hash)
    store.portable_drive = nil
    equal(#store.list(data), 2)
end)

-- Never move an unrelated absolute mirror merely because the profile now has that drive letter.
--@param none Uses the volume letter of the private test tree.
--@return nil No return value.
--@effect Temporarily overrides drive classification while exercising startup with a real XML.
--@error Rejects a directory rename or an unguarded adoption of a previous project's workspace.
test("old drive mirror is not automatically claimed", function()
    local store, data = setup("old-volume")
    local dir = assert(loadfile("src/yaca/datadir.lua"))()
    dir.current = {dir=data}
    local letter = data:sub(1,1):upper()
    local original = join(data, "CONTEXT\\" .. letter)
    if letter ~= "X" then assert(n.fs_rename(join(data, "CONTEXT\\X"), original)) end
    local real = n.fs_drive_info
    -- Return removable classification for the sole volume requested by this test.
    --@param path string Expected root.
    --@return table Simulated drive information.
    --@error Rejects any attempt to probe another drive.
    n.fs_drive_info = function(path)
        equal(path, letter .. ":\\")
        return {kind="removable"}
    end
    local ok, result = pcall(dir.adopt_volume, store)
    n.fs_drive_info = real
    assert(ok and result == letter)
    assert(n.fs_stat(original) and not n.fs_stat(join(data, "CONTEXT\\~")))
    local rows = store.list(data)
    assert(#rows == 1 and rows[1].detached)
end)

-- Name the read-only mark. Windows gives the same error for it as for a missing permission.
--@param none Uses a file in the temporary folder of the tests.
--@return nil No return value.
--@error Rejects a refused change without its reason, and a changed file.
test("read-only file is named", function()
    local path = join(scratch, "marked.ini")
    assert(n.fs_write(path, "old", true))
    os.execute('attrib +r "' .. path .. '"')
    local ok, why = n.fs_write(path, "new")
    os.execute('attrib -r "' .. path .. '"')
    assert(not ok and why:find("marked read-only", 1, true), why)
    equal(n.fs_read(path, 10), "old")
    assert(n.fs_write(path, "new"))
end)

-- Follow every disk that people carry around, whatever Windows calls it, but not the one that Windows runs from.
--@param none Overrides the drive classification.
--@return nil No return value.
--@error Rejects a USB hard disk that is taken for a built-in one, or the reverse.
test("disks outside the computer", function()
    local dir, media = assert(loadfile("src/yaca/datadir.lua"))(), assert(loadfile("src/yaca/media.lua"))()
    local real, path, hold, info, held = n.fs_drive_info, n.fs_exe_path, n.sys_hold_image, nil, 0
    local system = (n.env_get("SystemDrive") or "C:"):sub(1, 1):upper()
    -- Describe any drive as the present case wants it.
    --@param none Ignores the root.
    --@return table Simulated drive information.
    n.fs_drive_info = function() return info end
    -- Count the requests to stay in memory.
    --@param none Accepts no arguments.
    --@return integer Bytes held.
    n.sys_hold_image = function() held = held + 1 return 0 end
    -- Go through the kinds of drives.
    --@param none Uses the overrides above.
    --@return nil No return value.
    --@error Raises for the first wrong decision, after which the real functions return.
    local ok, why = pcall(function()
        for _, case in ipairs({ { "removable", nil, true, true }, { "fixed", true, true, true }, { "fixed", nil, false, false },
            { "ramdisk", nil, false, false }, { "remote", nil, false, true }, { "cdrom", nil, false, true } }) do
            info = { kind = case[1], external = case[2] }
            equal(dir.travels(system == "Q" and "R" or "Q"), case[3], case[1])
            equal(media.hold_program(), case[4], case[1])
        end
        info = { kind = "fixed", external = true }
        equal(dir.travels(system), false, "Windows on a USB disk")
        -- A program on a share has no drive letter.
        --@param none Accepts no arguments.
        --@return string Path of the program.
        n.fs_exe_path = function() return "\\\\server\\tools\\yaca.exe" end
        equal(media.hold_program(), true)
        equal(held, 5)
    end)
    n.fs_drive_info, n.fs_exe_path, n.sys_hold_image = real, path, hold
    assert(ok, why)
    assert(real(system .. ":\\").kind == "fixed")
    -- The work is done in the background. The whole image of this host is several megabytes.
    local before = n.sys_hold_image()
    for _ = 1, 100 do
        if n.sys_hold_image() > 3 * 1024 * 1024 then break end
        require("yaca.test").wait(50)
    end
    assert(n.sys_hold_image() > math.max(before - 1, 3 * 1024 * 1024), "held " .. n.sys_hold_image())
end)

-- Reopen an interrupted rename only if the staged generation is unambiguous.
--@param none Uses a private Context with one staged original.
--@return nil No return value.
--@effect Simulates the gap between staging and publishing, then adds a stale stage.
--@error Fails if the original vanishes or a second address becomes visible after success.
test("recover interrupted rename by stable identifier", function()
    local store, data, item = setup("rename-recovery")
    local path = assert(store.path(data, item.id))
    local tmp = path .. ".rename-1234567890abcdef"
    local bytes = assert(n.fs_read(path))
    assert(n.fs_rename(path, tmp))
    equal(#store.list(data), 1)
    equal(n.fs_read(path), bytes)
    assert(store.save(data, item, "New title"))
    assert(n.fs_write(tmp, bytes, true))
    equal(#store.list(data), 1)
    assert(not n.fs_stat(path))
    equal(assert(store.load(data, item.id)).generation, 2)
end)

-- Keep the revision shown in a deletion prompt distinct from later writers, even for damaged XML.
--@param none Uses a disposable catalog and two different writers at one path.
--@return nil No return value.
--@effect Replaces, modifies and finally removes only synthetic documents.
--@error Rejects deletion of another ID or generation, lost damaged data or missing lock coordination.
test("delete only the selected file revision", function()
    local store, data, first = setup("delete-selection")
    local row = assert(store.list(data)[1])
    local approved = assert(store.prepare_delete(data, row))
    assert(store.save(data, first, "Moved"))
    local other = store.new(first.workspace)
    other.messages = {{role="user", content="Sample"}}
    assert(store.save(data, other))
    assert(other.hash ~= first.hash and other.id == row.id)
    assert(not store.delete(data, approved) and not store.prepare_delete(data, row))
    equal(assert(store.load(data, other.id)).hash, other.hash)
    -- Obtain a new confirmation snapshot for the second chat, independent of list order.
    --@param none Uses the latest catalog for the private mirror.
    --@return table Deletion snapshot for the current owner of the reused filename.
    --@effect Reads the selected XML.
    --@error Raises on an unexpected disappearance or an unreadable snapshot.
    local function select_other()
        for _, entry in ipairs(store.list(data)) do
            if entry.id == other.id then return (assert(store.prepare_delete(data, entry))) end
        end
        error("missing replacement")
    end
    approved = select_other()
    other.messages[1].content = "newer!"
    assert(store.save(data, other))
    assert(not store.delete(data, approved))
    equal(assert(store.load(data, other.id)).generation, 2)
    local damaged = assert(store.path(data, other.id))
    assert(n.fs_write(damaged, "broken"))
    local selection = select_other()
    assert(selection and n.fs_write(damaged, "edited"))
    assert(not store.delete(data, selection))
    equal(n.fs_read(damaged), "edited")
    selection = select_other()
    -- Acquire a competing workspace lock while attempting the approved removal.
    --@param none Uses the latest damaged fixture.
    --@return boolean True when the competing operation was blocked.
    --@effect Attempts to remove a synthetic file while its directory is locked.
    local function compete() return not store.delete(data, selection) end
    assert(n.fs_locked(join(data, "CONTEXT\\.workspace-lock"), compete))
    assert(store.delete(data, selection))
    equal(#store.list(data), 1)
    equal(assert(store.load(data, first.id)).generation, 2)
end)

-- A published rename must stay committed after the current generation leaves its directory.
--@param none Uses three isolated mirrors with real copies of their previous generations.
--@return nil No return value.
--@effect Recreates stale stages, removes or moves the active XML and rescans twice.
--@error Rejects a resurrected chat, lost current revision or duplicate stable identifier.
test("stale rename stages cannot undo removal or relocation", function()
    for _, action in ipairs({"delete", "remove", "move"}) do
        local store, data, item = setup("stale-" .. action)
        local saved = assert(store.path(data, item.id))
        local bytes = assert(n.fs_read(saved))
        local stage = saved .. ".rename-1234567890abcdef"
        assert(store.save(data, item, "Published"))
        assert(n.fs_write(stage, bytes, true))
        local rows = store.list(data)
        equal(#rows, 1)
        equal(rows[1].hash, item.hash)
        if action == "delete" then
            assert(store.delete(data, assert(store.prepare_delete(data, rows[1]))))
        elseif action == "remove" then
            assert(store.remove_workspace(data, item.workspace, rows))
        else
            assert(store.relocate(data, item.workspace, rows, "Y:\\moved"))
            equal(assert(store.load(data, "Y\\moved\\Published")).hash, item.hash)
        end
        for _ = 1, 2 do equal(#store.list(data), action == "move" and 1 or 0, action) end
        assert(not n.fs_stat(saved))
    end
end)

-- Reject a different file with the same bytes and write time, including a damaged XML at the end of a batch.
--@param none Uses two ordinary conversations in each disposable directory.
--@return nil No return value.
--@effect Replaces the last selected file with a Windows copy and tries both directory operations.
--@error Rejects a changed or missing sibling, a consumed registration or acceptance of the replacement.
test("workspace changes require every confirmed file identity", function()
    -- FAT has no file numbers, so a copy with the same times and bytes counts as the file itself.
    if n.fs_drive_info(scratch:sub(1, 3)).format ~= "NTFS" then return end
    for _, action in ipairs({"move","remove"}) do
        local store, data, first = setup("group-" .. action)
        assert(store.register(data, first.workspace))
        local extra = store.new(first.workspace)
        extra.messages = {{role="user",content="Other"}}
        assert(store.save(data, extra))
        local path = assert(store.path(data, extra.id))
        if action == "remove" then assert(n.fs_write(path, "damaged")) end
        local rows = store.list(data)
        local original = assert(n.fs_stat(path))
        assert(n.fs_rename(path, path .. ".held") and n.fs_copy_new(path .. ".held",path))
        equal(n.fs_stat(path).stamp, original.stamp)
        local ok, why
        if action == "move" then ok, why = store.relocate(data, first.workspace, rows, "Y:\\other")
        else ok, why = store.remove_workspace(data, first.workspace, rows) end
        assert(not ok and why == "workspace_changed")
        assert(n.fs_stat(join(util.dirname(path),".yaca-workspace")))
        equal(n.fs_read(path), n.fs_read(path .. ".held"))
        equal(assert(store.load(data, first.id)).hash, first.hash)
        equal(#store.list(data),2)
    end
end)

-- Keep the digest captured before confirmation authoritative even if all file metadata still matches.
--@param none Uses isolated documents whose synthetic old contents are the same length.
--@return nil No return value.
--@effect Supplies a stale digest for one member of an otherwise valid relocation, then repeats with fresh approval.
--@error Rejects movement of a sibling or creation of a destination before validating the complete selection.
test("workspace approval requires all original digests", function()
    local store, data, first = setup("group-digest")
    local extra = store.new(first.workspace)
    extra.messages = {{role="user",content="Other"}}
    assert(store.save(data,extra))
    local rows = store.list(data)
    rows[#rows+1] = { workspace=first.workspace, transient=true }
    local preview = assert(store.prepare_workspace(data, first.workspace, rows, true))
    equal(#preview, 2)
    local path = assert(store.path(data, preview[2].id))
    local bytes = n.fs_read(path)
    preview[2].revision = n.sha256(bytes:sub(1,-2) .. "!")
    local ok, err = store.relocate(data, first.workspace, preview, "Y:\\new-place")
    assert(not ok and err == "workspace_changed")
    equal(n.fs_read(path), bytes)
    assert(not n.fs_stat(join(data,"CONTEXT\\Y\\new-place")))
    equal(#store.list(data),2)
    local fresh = assert(store.prepare_workspace(data, first.workspace, rows, true))
    assert(store.relocate(data, first.workspace, fresh, "Y:\\new-place"))
    for _, item in ipairs(store.list(data)) do equal(item.workspace, "Y:\\new-place") end
end)

-- Replace the original after encoding starts, then change a staged file before deletion.
--@param none Uses an isolated Context store for each phase.
--@return nil No return value.
--@effect Substitutes encoding or rename briefly and restores both even if the save fails.
--@error Rejects publication over a changed original or loss of an external save.
test("rename guards the source and the staged generation", function()
    local context = require("yaca.context")
    for _, phase in ipairs({"encode", "stage", "cleanup"}) do
        local store, data, item = setup("rename-" .. phase)
        local path = assert(store.path(data, item.id))
        local chosen = assert(store.prepare_delete(data, store.list(data)[1]))
        local other = assert(store.load(data, item.id))
        other.messages[1].content = "external"
        local bytes = context.encode(other, other.title, 2, other.updated)
        local encode, rename, write, staged = context.encode, n.fs_rename, n.fs_write
        -- Complete a separate save between validation and publication.
        --@param ... any Original encoding arguments.
        --@return string Encoded conversation.
        --@effect Replaces only the private original during the encoding case.
        --@error Fails on a fixture write error.
        context.encode = function(...)
            if phase == "encode" then assert(write(path, bytes)) end
            return encode(...)
        end
        -- Intervene after moving the file and before checking the staged contents.
        --@param from string Source path.
        --@param to string Destination path.
        --@return boolean|nil Native move result.
        --@return string|nil Failure diagnostic.
        --@effect Updates only the fixture staging file in the second case.
        --@error Raises if the external edit fails.
        n.fs_rename = function(from, to)
            local ok, why = rename(from, to)
            if ok and util.basename(from) == util.basename(path) and to:match("%.xml%.rename%-%x+$") then
                staged = to
                if phase == "stage" then assert(write(staged, bytes)) end
            end
            return ok, why
        end
        -- Change the retired source after the new name is already published.
        --@param target string New conversation path.
        --@param ... any Remaining publication arguments.
        --@return boolean|nil Publication result.
        --@return string|nil Optional diagnostic or creation identity.
        --@effect Replaces only the private stage in the last case.
        --@error Fails if the external save cannot be simulated.
        n.fs_write = function(target, ...)
            local ok, why = write(target, ...)
            if phase == "cleanup" and ok and staged then assert(write(staged, bytes)) end
            return ok, why
        end
        local ran, saved, why = pcall(store.save, data, item, "Next", false, chosen)
        context.encode, n.fs_rename, n.fs_write = encode, rename, write
        assert(ran, saved)
        if phase == "cleanup" then
            assert(saved and why == "rename_cleanup" and n.fs_read(staged) == bytes)
        else
            assert((phase == "encode" or staged) and not saved and n.fs_read(path) == bytes
                and not n.fs_stat(join(util.dirname(path), "Next.xml")), phase)
        end
    end
end)

-- A workspace directory may have a file-like name.
--@param none Uses a private mirror and a nested workspace.
--@return nil No return value.
--@effect Simulates interruption between retiring the original and publishing its new name.
--@error Rejects hidden history or an unconsumed unique stage.
test("recover rename beside a directory ending in xml", function()
    local store, data, item = setup("xml-folder")
    local path = assert(store.path(data, item.id))
    assert(n.fs_mkdir(join(util.dirname(path), "configs.xml"), true))
    assert(n.fs_rename(path, path .. ".rename-1234567890abcdef"))
    equal(#store.list(data), 1)
    equal(assert(store.load(data, item.id)).hash, item.hash)
end)

-- A failed cleanup must not undo a committed rename or allow the new XML to disappear prematurely.
--@param none Uses a private mirror and a one-shot failure for clearing the previous generation.
--@return nil No return value.
--@effect Injects storage errors, restores the original functions and retries the confirmed deletion.
--@error Rejects a missing warning, a deletion while cleanup fails or leftover recoverable history.
test("interrupted rename cleanup remains retryable", function()
    local store, data, item = setup("cleanup-failure")
    local checked, stage = n.fs_remove_revision
    -- Fail removal of the real staging file produced by the rename.
    --@param path string File passed by the publisher.
    --@param ... any Revision and identity of the file to be removed.
    --@return boolean|nil True if an unrelated removal succeeded.
    --@return string|nil Injected or native diagnostic.
    --@effect Records the private stage name and otherwise delegates to Windows.
    n.fs_remove_revision = function(path, ...)
        if path:match("%.xml%.rename%-%x+$") then stage = path return nil, "busy" end
        return checked(path, ...)
    end
    local ran, saved, warning = pcall(store.save, data, item, "Current")
    n.fs_remove_revision = checked
    assert(ran and saved and warning == "rename_cleanup" and stage and n.fs_stat(stage))
    local plan = assert(store.prepare_delete(data, store.list(data)[1]))
    -- Keep the previous generation locked through the first attempt to retire it.
    --@param path string Checked XML path.
    --@param ... any Digest and identity arguments.
    --@return boolean|nil True after the native operation, nil for a blocked removal.
    --@return string|nil Injected failure or Windows diagnostic.
    --@effect Executes the underlying verified removal only for other test paths.
    n.fs_remove_revision = function(path, ...)
        if path == stage then return nil, "busy" end
        return checked(path, ...)
    end
    local called, deleted, reason = pcall(store.delete, data, plan)
    n.fs_remove_revision = checked
    assert(called and not deleted and reason == "busy" and n.fs_stat(stage))
    equal(assert(store.load(data, item.id)).generation, 2)
    assert(store.delete(data, plan))
    assert(not n.fs_stat(stage) and #store.list(data) == 0)
end)

-- Recover an empty orphan lock while preserving unrelated or actively locked entries.
--@param none Uses only the disposable mirror.
--@return nil No return value.
--@effect Writes lock samples and attempts saves while native locks are held.
--@error Rejects modification of nonempty files or admission of a second writer.
test("orphan and live mirror locks", function()
    local store, data, item = setup("orphan")
    local lock = join(data, "CONTEXT\\.workspace-lock")
    -- Attempt a competing write while the original exclusive handle remains open.
    --@param none Uses the outer test's mirror.
    --@return boolean True only if the nested transaction was rejected.
    --@effect Tries to acquire the same writer lock.
    local function compete() return not store.save(data, item) end
    assert(n.fs_locked(lock, compete))
    assert(n.fs_write(lock, "keep", true))
    assert(not store.save(data, item))
    equal(n.fs_read(lock), "keep")
    assert(n.fs_write(lock, ""))
    assert(store.save(data, item))
    equal(item.generation, 2)
end)

-- Detect a replacement even when the new folder contains a byte-identical configuration.
--@param none Uses two separate synthetic profile directories on one volume.
--@return nil No return value.
--@effect Replaces a disposable directory and attempts a preference edit and a log append.
--@error Fails on any modification of the replacement.
test("same path and INI cannot substitute a different profile", function()
    local path = join(scratch, "media-identity")
    local settings = assert(config.load(path))
    local source = assert(n.fs_read(settings.path))
    assert(n.fs_rename(path, path .. "-old"))
    assert(n.fs_mkdir(path))
    assert(n.fs_write(settings.path, source, true))
    assert(not config.change(settings, { language = "en" }))
    assert(not require("yaca.log").write(settings, "exit"))
    equal(n.fs_read(settings.path), source)
    assert(not n.fs_stat(join(path, "LOG")))
end)
