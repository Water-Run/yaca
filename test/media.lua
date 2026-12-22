--[[
Author: WaterRun
Date: 2026-12-22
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
