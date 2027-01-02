--[[
Author: WaterRun
Date: 2026-12-23
File: migration.lua
Description: Exercise profile transfers, fallback selection, file rotation and connection aliases in disposable directories without changing the running profile.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local config = require("yaca.config")
local util = require("yaca.util")
local fs = require("yaca.fsx")
local sessions = require("yaca.sessions")
local join = util.join

-- Simulate only the installation locations, keeping the production lookup and I/O functions.
--@param name string Unique child name in this unit run.
--@return table Independent data location module.
--@return table Paths to the test program directory, two standard profiles and the pointer.
--@effect Creates a fresh portable configuration below scratch.
--@error Rejects a failed initial configuration or unexpected location.
local function setup(name)
    local dir = assert(loadfile("src/yaca/datadir.lua"))()
    local root = join(scratch, name)
    local p = { exe = root, portable = join(root, "__yaca__"), device = join(root, "device"),
        pointer = join(root, "yaca-data.txt") }
    -- Resolve every lookup to the same isolated candidates.
    --@param none Uses the private profile paths.
    --@return table Fixture locations.
    dir.candidates = function() return p end
    assert(config.load(p.portable))
    equal(dir.locate({}).dir, p.portable)
    return dir, p
end

-- Save a synthetic conversation in the chosen mirror.
--@param data string Fixture profile.
--@param workspace string Synthetic working directory.
--@return table Saved conversation with its stable identifier.
--@effect Writes one XML within the fixture.
--@error Raises if the fixture cannot be committed.
local function chat(data, workspace)
    local item = sessions.new(workspace)
    item.messages = { { role = "user", content = "fixture" } }
    assert(sessions.save(data, item))
    return item
end

-- Simulate a temporarily unavailable custom folder on a machine without a local profile.
--@param none Uses three independent startup resolutions.
--@return nil No return value.
--@effect Moves private profile folders and installs a temporary path obstruction.
--@error Fails if transient fallback masks the original pointer after recovery.
test("pointer returns after a temporary outage", function()
    local dir, p = setup("pointer-return")
    local target = join(p.exe, "custom")
    assert(native.fs_rename(p.portable, target))
    assert(native.fs_write(p.pointer, target .. "\r\n", true))
    equal(dir.locate({}).dir, target)
    assert(native.fs_rename(target, target .. "-off"))
    assert(native.fs_write(target, "offline", true))
    local temporary = dir.locate({})
    assert(config.load(temporary.dir))
    assert(native.fs_rename(target, target .. "-blocked"))
    assert(native.fs_rename(target .. "-off", target))
    equal(dir.locate({}).dir, target)
    assert(not native.fs_stat(p.portable) and not dir.unreachable)
end)

-- A final profile switch must account for earlier files, newly created children and changed copies.
--@param none Uses separate source and target roots per mutation.
--@return nil No return value.
--@effect Intervenes at config publication and restores the real Windows rename immediately afterwards.
--@error Rejects stale activation, loss of an outside edit or failure to restore startup priority.
test("migration verifies both trees after the last publication", function()
    for _, mode in ipairs({"source","extra","target","missing"}) do
        local dir, p = setup("late-" .. mode)
        local item = chat(p.portable, p.exe)
        local source = assert(sessions.path(p.portable, item.id))
        local after = assert(native.fs_read(source)):gsub("fixture","changed")
        local rename, changed = native.fs_rename
        -- Change a previously copied document or directory entry during the final publication.
        --@param from string Staged source.
        --@param to string Destination path.
        --@return boolean|nil Native rename result.
        --@return string|nil Failure diagnostic.
        --@effect Writes or removes only the chosen test path.
        --@error Raises if the late edit cannot be made.
        native.fs_rename = function(from, to)
            if util.basename(to) == "config.ini" then
                changed = mode == "target" and assert(sessions.path(p.device, item.id))
                    or mode == "extra" and join(p.portable, "after.txt") or source
                if mode == "missing" then assert(native.fs_remove(changed))
                else assert(native.fs_write(changed, after)) end
            end
            return rename(from, to)
        end
        local ran, target, why = pcall(dir.relocate, "device")
        native.fs_rename = rename
        assert(ran and changed and not target and (why == "copy" or why == "rollback"), mode)
        equal(dir.locate({}).dir, p.portable)
        if mode ~= "missing" then equal(native.fs_read(changed), after) end
    end
end)

-- Distinguish a transient directory lock from a permanent error and a concurrent pointer edit.
--@param none Uses the same valid target in each private scenario.
--@return nil No result.
--@effect Returns Windows access-denied for selected retirement attempts only.
--@error Rejects an unbounded retry, a missing retry or a clobbered pointer.
test("bounded retirement retry validates the pointer", function()
    for _, mode in ipairs({"short", "long", "pointer"}) do
        local dir, p = setup("lock-" .. mode)
        assert(config.load(p.device))
        local rename, attempts = native.fs_rename, 0
        -- Inject a blocked move of the old directory while keeping other moves real.
        --@param from string Source path.
        --@param to string New path.
        --@return boolean|nil Whether the move succeeded.
        --@return string|nil Error message.
        --@return integer|nil Windows error code.
        --@effect May create a foreign pointer while a move is blocked.
        --@error Rejects repeated attempts after pointer replacement or more than six attempts.
        native.fs_rename = function(from, to)
            if from == p.portable then
                attempts = attempts + 1
                assert(attempts <= 6)
                if mode == "pointer" then assert(native.fs_write(p.pointer, "other", true)) end
                if mode ~= "short" or attempts == 1 then return nil, "busy", 5 end
            end
            return rename(from, to)
        end
        local ran, target, why = pcall(dir.relocate, "device")
        native.fs_rename = rename
        assert(ran, target)
        if mode == "short" then assert(target == p.device and attempts == 2)
        elseif mode == "long" then assert(not target and why == "retire" and attempts > 1 and native.fs_stat(p.portable))
        else assert(not target and attempts == 1 and native.fs_read(p.pointer) == "other" and native.fs_stat(p.portable)) end
    end
end)

-- Keep unsupported proxy settings editable while blocking requests for the affected route.
--@param none Uses a disposable INI and never opens a socket.
--@return nil No result.
--@effect Writes valid and invalid proxy variants for startup and live reload.
--@error Rejects a silent direct connection, a lost proxy or a rejected valid connection.
test("nonempty invalid proxy cannot become direct", function()
    local _, p = setup("proxy-route")
    local path = join(p.portable, "config.ini")
    local base = "[Yaca]\nFormat=1\n[Connection.1]\nName=local\nEndpoint=http://127.0.0.1:1/v1\nProxyUrl="
    assert(native.fs_write(path, base .. "127.0.0.1:7890"))
    local settings = assert(config.load(p.portable))
    equal(config.model(settings).proxy.port, 7890)
    for _, bad in ipairs({"127.0.0.1:78900","ftp://127.0.0.1:90","socks5://me@example.invalid:80","socks4://user@127.0.0.1:1080","http://example.invalid:70000"}) do
        assert(native.fs_write(path, base .. bad))
        assert(config.adopt(settings))
        for _, profile in ipairs({settings, (assert(config.load(p.portable, true)))}) do
            equal(config.missing(profile), "invalid_proxy")
            assert(not pcall(config.model, profile))
        end
    end
    for _, good in ipairs({ {"https://127.0.0.1:443", "https", 443},
        {"socks5://user:pass@127.0.0.1:1080", "socks5", 1080}, {"http://127.0.0.1", "http", 80} }) do
        assert(native.fs_write(path, base .. good[1]))
        assert(config.adopt(settings))
        for _, profile in ipairs({settings, (assert(config.load(p.portable, true)))}) do
            assert(not config.missing(profile))
            local proxy = config.model(profile).proxy
            assert(proxy and proxy.kind == good[2] and proxy.port == good[3])
        end
    end
    assert(native.fs_write(path, base))
    assert(config.adopt(settings))
    assert(not config.missing(settings) and config.model(settings).proxy == nil)
end)

-- Preserve all directory names, including ones that searches deliberately skip.
--@param none Uses four disposable conversations and a file in an archive.
--@return nil No return value.
--@effect Copies the profile and verifies the selected catalog and retained backup.
--@error Rejects missing files or a different active location.
test("migration copies the entire profile", function()
    local dir, p = setup("complete")
    for _, name in ipairs({"ordinary", "node_modules", ".venv", ".git"}) do
        chat(p.portable, join(p.exe, name))
    end
    local extra = "Archive\\old\\__yaca__\\sample"
    assert(fs.mkdirs(util.dirname(join(p.portable, extra))))
    assert(native.fs_write(join(p.portable, extra), "archive"))
    local target, result = dir.relocate("device")
    equal(target, p.device, result)
    equal(dir.locate({}).dir, p.device)
    equal(#sessions.list(p.device), 4)
    equal(native.fs_read(join(p.device, extra)), "archive")
    assert(not native.fs_stat(p.portable))
end)

-- Refuse a foreign file, a malformed existing profile and an invalid pointer.
--@param none Uses three private targets.
--@return nil No return value.
--@effect Attempts three transfers without editing the source.
--@error Rejects an overwrite, a changed startup selection or a retired source.
test("migration never replaces existing data or loses the pointer", function()
    local dir, p = setup("collision")
    local target = join(p.exe, "elsewhere")
    assert(fs.mkdirs(target))
    assert(native.fs_write(join(p.portable, "AGENTS.md"), "source"))
    assert(native.fs_write(join(target, "AGENTS.md"), "foreign"))
    assert(not dir.relocate("custom", target))
    equal(native.fs_read(join(target, "AGENTS.md")), "foreign")
    assert(native.fs_write(join(target, "config.ini"), "[bad"))
    assert(not dir.relocate("custom", target))
    assert(fs.mkdirs(p.pointer))
    assert(not dir.relocate("custom", join(p.exe, "another")))
    equal(native.fs_read(join(p.portable, "AGENTS.md")), "source")
    equal(dir.locate({}).dir, p.portable)
end)

-- Prevent a partial target from being adopted on a second attempt.
--@param none Uses a synthetic directory in place of a destination XML.
--@return nil No return value.
--@effect Removes only the empty obstacle, retries and verifies the new session.
--@error Rejects an incomplete configuration or lost conversation.
test("retry after conflicting XML", function()
    local dir, p = setup("retry-copy")
    local item = chat(p.portable, p.exe)
    local target = join(p.exe, "destination")
    local block = join(target, "CONTEXT\\" .. item.id .. ".xml")
    assert(fs.mkdirs(block))
    assert(not dir.relocate("custom", target))
    assert(not native.fs_stat(join(target, "config.ini")))
    assert(native.fs_remove(block))
    local moved, result = dir.relocate("custom", target)
    equal(moved, target, result)
    equal(result, "copied")
    equal(dir.locate({}).dir, target)
    equal(assert(sessions.load(target, item.id)).hash, item.hash)
end)

-- Creating the portable parent must never divert the next launch away from the selected profile.
--@param none Uses synthetic local-appdata and installation directories.
--@return nil No return value.
--@effect Migrates a chat to the local profile and tries nested targets before switching back.
--@error Rejects a shadowed pointer, a retired source or loss of the original chat.
test("custom switch cannot create its own higher-priority parent", function()
    local dir, p = setup("nested-target")
    local item = chat(p.portable, p.exe)
    assert(dir.relocate("device"))
    for _, leaf in ipairs({"profile", "CONTEXT", "other\\child"}) do
        equal(dir.locate({}).dir, p.device)
        local target, reason = dir.relocate("custom", join(p.portable, leaf))
        assert(not target and reason == "nested_portable", tostring(reason))
        assert(not native.fs_stat(p.portable) and not native.fs_stat(p.pointer))
        equal(dir.locate({}).dir, p.device)
        equal(assert(sessions.load(p.device, item.id)).hash, item.hash)
    end
    assert(dir.relocate("custom", p.portable))
    equal(dir.locate({}).dir, p.portable)
    equal(assert(sessions.load(p.portable, item.id)).hash, item.hash)
end)

-- Preserve the higher-priority portable profile during a one-run override.
--@param none Uses a private --data argument.
--@return nil No return value.
--@effect Attempts a switch with an independent portable folder present.
--@error Rejects a false success or changed files.
test("one-run override cannot shadow a permanent switch", function()
    local dir, p = setup("override")
    local other = join(p.exe, "temporary")
    assert(config.load(other))
    equal(dir.locate({"--data",other}).dir, other)
    assert(not dir.relocate("device"))
    assert(not native.fs_stat(p.device))
    equal(dir.locate({}).dir, p.portable)
end)

-- Abort at different publication steps and verify that retries see the original profile.
--@param none Uses failure injection confined to a private host and private fixture folders.
--@return nil No return value.
--@effect Simulates a failed copy, failed pointer write and failed retirement, restoring native calls each time.
--@error Rejects a leaked partial destination, changed startup selection or missing original record.
test("migration rollback on I/O failures", function()
    for _, step in ipairs({"fs_copy_new", "fs_write", "fs_rename"}) do
        local dir, p = setup("inject-" .. step)
        local item = chat(p.portable, p.exe)
        local target = join(p.exe, "custom")
        local previous = join(p.exe, "prior") .. "\r\n"
        assert(native.fs_write(p.pointer, previous, true))
        local original, count = native[step], 0
        -- Fail only the second copy, the pointer publication or the retirement of this profile.
        --@param path string Source of a rename or copy, or path to write.
        --@param ... any Remaining arguments of the intercepted native function.
        --@return boolean|nil Original result unless deliberately interrupted.
        --@return string|nil Native or simulated diagnostic.
        --@effect Performs the ordinary operation outside the precise test failure.
        native[step] = function(path, ...)
            count = count + 1
            if step == "fs_copy_new" and count == 2 or step == "fs_write" and path == p.pointer
                or step == "fs_rename" and path == p.portable then return nil, "expected interruption" end
            return original(path, ...)
        end
        local ran, result, reason = pcall(dir.relocate, "custom", target)
        native[step] = original
        assert(ran and not result and reason ~= "rollback", tostring(reason))
        equal(dir.locate({}).dir, p.portable)
        equal(native.fs_read(p.pointer), previous)
        equal(assert(sessions.load(p.portable, item.id)).hash, item.hash)
        assert(not native.fs_stat(target), step)
        assert(dir.relocate("custom", target))
        equal(dir.locate({}).dir, target)
        equal(assert(sessions.load(target, item.id)).hash, item.hash)
    end
end)

-- Exercise the journal after publication but before the data pointer can be changed.
--@param none Uses fresh portable profiles, copied files and empty directories in scratch.
--@return nil No returned values.
--@effect Substitutes a timestamp-preserving copy or an empty directory, or simulates a stale content digest.
--@error Rejects deletion of a replacement, acceptance of a wrong digest or failure to clean unchanged siblings.
test("migration rollback checks published identity and content", function()
    local migration = require("yaca.migration")
    local numbered = native.fs_drive_info(scratch:sub(1, 3)).format == "NTFS"
    for _, mode in ipairs({"file", "digest", "directory"}) do
        local _, p = setup("rollback-" .. mode)
        local journal = {files={}, directories={}}
        assert(native.fs_write(join(p.portable, "AGENTS.md"), "original", true))
        assert(migration.copy(journal, p.portable, p.device))
        local path = join(p.device, mode == "directory" and "CONTEXT" or "AGENTS.md")
        if mode == "digest" then
            for _, file in ipairs(journal.files) do
                if util.basename(file.path) == "AGENTS.md" then file.revision = native.sha256("external") end
            end
        else
            local held = join(p.exe, "held")
            assert(native.fs_rename(path, held))
            if mode == "directory" then assert(native.fs_mkdir(path, true))
            else
                assert(native.fs_copy_new(held, path))
                equal(native.fs_stat(held).stamp, native.fs_stat(path).stamp)
            end
            -- FAT has no file numbers. A copy with the same times and bytes counts as the file itself there.
            if not numbered then goto next_mode end
            assert(native.fs_identity(path) ~= native.fs_identity(held))
        end
        assert(migration.rollback(journal), mode)
        assert(native.fs_stat(path) and not native.fs_stat(join(p.device, "config.ini")))
        equal(native.fs_read(join(p.portable, "AGENTS.md")), "original")
        ::next_mode::
    end
end)

-- Large log cleanup must not inherit the XML reader's 32 MiB limit.
--@param none Uses a single large file in a fresh scratch directory.
--@return nil No returned values.
--@effect Creates a large log, verifies the XML guard and removes it by its verified copy identity.
--@error Fails on truncated hashing, an ineffective XML cap or a refused unchanged rollback.
test("large profile snapshot stays separate from XML limits", function()
    local path = join(scratch, "large-profile.log")
    assert(native.fs_write(path, ("12345678"):rep(4194305), true))
    local digest, selection = native.fs_snapshot(path)
    assert(digest and #digest == 32 and #selection == 28)
    assert(not native.fs_check_revision(path, digest, selection))
    assert(native.fs_discard_copy(path, selection, digest))
    assert(not native.fs_stat(path))
end)

-- Interrupt a transfer with a new file after the source catalog was enumerated.
--@param none Uses a private fixture and one temporary native wrapper.
--@return nil No return value.
--@effect Adds one synthetic file during staging and restores the original copying function.
--@error Rejects retiring the source while a new record would be missing at the destination.
test("migration detects additions during staging", function()
    local dir, p = setup("source-changed")
    local copy = native.fs_copy_new
    local added = join(p.portable, "added.txt")
    -- Simulate an independent editor publishing a new file after the initial scan.
    --@param from string Existing input path.
    --@param to string Exclusive private staging file.
    --@return boolean|nil Whether copying succeeded.
    --@return string|nil Failure description.
    --@effect Adds one fixture file and invokes the original copier.
    --@error Fails on a fixture write error.
    native.fs_copy_new = function(from, to)
        if not native.fs_stat(added) then assert(native.fs_write(added, "new", true)) end
        return copy(from, to)
    end
    local ran, target, why = pcall(dir.relocate, "device")
    native.fs_copy_new = copy
    assert(ran and not target and why == "copy")
    equal(native.fs_read(added), "new")
    assert(not native.fs_stat(p.device))
end)

-- Archive confirmation must cover the current root and the entire current conflict set.
--@param none Uses only disposable malformed profiles and files.
--@return nil No returned values.
--@effect Repairs the INI, changes a second conflict or substitutes the root before archive submission.
--@error Rejects moving even one child when the original confirmation is stale.
test("startup archive rechecks the complete conflict set", function()
    local numbered = native.fs_drive_info(scratch:sub(1, 3)).format == "NTFS"
    for _, mode in ipairs(numbered and {"fixed", "last", "root", "extra"} or {"fixed", "root", "extra"}) do
        local _, p = setup("archive-" .. mode)
        local path = join(p.portable, "config.ini")
        local valid = assert(native.fs_read(path))
        assert(native.fs_write(path, "[broken"))
        local other = join(p.portable, "sessions")
        assert(native.fs_write(other, "foreign"))
        local _, _, conflicts = config.load(p.portable)
        assert(conflicts and #conflicts == 2)
        if mode == "fixed" then assert(native.fs_write(path, valid))
        elseif mode == "last" then
            assert(native.fs_rename(other, other .. ".old"))
            assert(native.fs_copy_new(other .. ".old", other))
        elseif mode == "root" then
            assert(native.fs_rename(p.portable, p.portable .. ".prior"))
            assert(native.fs_mkdir(p.portable))
            assert(native.fs_write(path, "[broken") and native.fs_write(other, "foreign"))
        else
            assert(native.fs_remove(join(p.portable, "CONTEXT")))
            assert(native.fs_write(join(p.portable, "CONTEXT"), "obstruction"))
        end
        assert(not config.archive(p.portable, conflicts), mode)
        assert(native.fs_stat(path) and native.fs_stat(other) and not native.fs_stat(join(p.portable, "Archive")))
    end
end)

-- Switch to an existing profile without merging or replacing either catalog.
--@param none Uses two valid private profiles.
--@return nil No return value.
--@effect Selects an existing destination and reads its retained XML.
--@error Fails if the selected location does not survive ordinary startup.
test("reuse a valid data root", function()
    local dir, p = setup("reuse")
    assert(config.load(p.device))
    chat(p.portable, p.exe)
    local keep = chat(p.device, join(p.exe, "keep"))
    local target, result = dir.relocate("device")
    equal(result, "reused")
    equal(dir.locate({}).dir, target)
    local entries = sessions.list(target)
    equal(#entries, 1)
    equal(entries[1].hash, keep.hash)
end)

-- Materialize the source letter when leaving the same-volume portable mirror.
--@param none Uses a simulated drive recorded in the source session store.
--@return nil No return value.
--@effect Saves a tilde address and opens its transferred counterpart with a fresh store.
--@error Rejects an inaccessible XML or silently redirected workspace.
test("removable mirror copied to fixed storage", function()
    local dir, p = setup("fixed")
    -- When the tests themselves run from a stick, the target is on it as well and keeps its relative addresses.
    if dir.travels(p.exe:sub(1, 1)) then return end
    local previous = sessions.portable_drive
    -- Restore the host's drive rule even when the test fails.
    --@param none Captures the private profile and volume override.
    --@return nil No return value.
    --@effect Writes one profile and a transferred copy.
    --@error Propagates failed mapping or migration.
    local ok, failure = pcall(function()
        sessions.portable_drive = p.exe:sub(1, 1):upper()
        local prefs = assert(config.load(p.portable))
        local other = "\\\\server\\shared"
        assert(config.change(prefs, {workspace=p.exe, folders={p.exe, other}}))
        local original = assert(native.fs_read(prefs.path))
        assert(original:find("~\\", 1, true))
        local item = chat(p.portable, p.exe)
        assert(item.id:sub(1, 2) == "~\\")
        assert(dir.relocate("device"))
        local fixed = assert(loadfile("src/yaca/sessions.lua"))()
        local entry = assert(fixed.list(p.device)[1])
        equal(entry.hash, item.hash)
        equal(entry.workspace, p.exe)
        local ini = require("yaca.ini")
        local transferred = ini.parse(assert(native.fs_read(join(p.device, "config.ini"))))
        equal(ini.get(transferred, "Agent", "Workspace"), p.exe)
        equal(ini.get(transferred, "Workspaces", "1"), p.exe)
        equal(ini.get(transferred, "Workspaces", "2"), other)
        equal(ini.get(transferred, "Workspaces", "Drive"), nil)
    end)
    sessions.portable_drive = previous
    assert(ok, failure)
end)

-- Verify that conversion touches only same-volume fields and preserves unknown settings and comments.
--@param none Uses synthetic configuration bytes including non-workspace tilde strings.
--@return nil No return value.
--@error Rejects damaged keys, foreign drive changes, missing tail entries or a retained drive alias.
test("moving data expands only portable workspace preferences", function()
    local ini = require("yaca.ini")
    local bytes = "[Yaca]\r\nFormat=1\r\n; retained\r\n[Agent]\r\nWorkspace=~\\work\r\n"
        .. "[Workspaces]\r\nDrive=F\r\n1=~\\work\r\n2=C:\\elsewhere\r\n12=~\\last\r\nOther=~\\keep\r\n"
    local changed = assert(config.expand_workspaces(bytes, "X"))
    local doc = ini.parse(changed)
    assert(changed:find("; retained", 1, true))
    equal(ini.get(doc, "Agent", "Workspace"), "X:\\work")
    equal(ini.get(doc, "Workspaces", "1"), "X:\\work")
    equal(ini.get(doc, "Workspaces", "2"), "C:\\elsewhere")
    equal(ini.get(doc, "Workspaces", "12"), "X:\\last")
    equal(ini.get(doc, "Workspaces", "Other"), "~\\keep")
    equal(ini.get(doc, "Workspaces", "Drive"), nil)
end)

-- Distinguish an appended log from a replacement, a truncation and a cleared file.
--@param none Uses a private 160000-byte log.
--@return nil No return value.
--@effect Appends, replaces and truncates only this file.
--@error Rejects stale offsets, or a change to the visible page on failure.
test("viewer refuses stale line offsets", function()
    local viewer = require("yaca.ui.viewer")
    local path = join(scratch, "rotating.log")
    assert(native.fs_write(path, ("AAA\n"):rep(40000)))
    local doc = { path = path, pages = { { offset=0, line=0 } } }
    assert(viewer.page(doc, 1))
    assert(native.fs_append(path, "new\n"))
    assert(viewer.page(doc, 2))
    assert(doc.text:find("new\n", 1, true))
    for _, replacement in ipairs({("BBB-bbb\n"):rep(20000) .. "end\n", "small", ""}) do
        local current = { path = path, pages = { { offset=0, line=0 } } }
        assert(viewer.page(current, 1))
        assert(native.fs_write(path, replacement))
        local ok, problem = viewer.page(current, 2)
        assert(not ok and problem == "viewer_changed")
        equal(current.page, 1)
        assert(current.text:sub(1, 3) == "AAA")
        assert(native.fs_write(path, ("AAA\n"):rep(40000) .. "new\n"))
    end
end)

-- Match aliases independently of the shared model ID without disclosing endpoints.
--@param none Uses only two synthetic connection names.
--@return nil No return value.
--@error Rejects missing aliases, changed row numbers or extra connection details.
test("model suggestions include display aliases", function()
    local commands = require("yaca.commands")
    local chat = { connections = { { label="East", model="shared" }, { label="West Office", model="shared" } } }
    local rows = commands.suggest("/model west", "/", chat)
    equal(#rows, 1)
    equal(rows[1].value, "/model 2")
    assert(rows[1].label:find("West",1,true) and rows[1].label:find("shared",1,true))
    equal(#commands.suggest("/model shared","/",chat),2)
    equal(commands.suggest("/model west off", "/", chat)[1].value, "/model 2")
end)
