--[[
Author: WaterRun
Date: 2026-12-29
File: datadir.lua
Description: Where yaca keeps its data. Startup looks, in order, at a --data argument, the __yaca__ folder beside the program, a yaca-data.txt pointer beside the program and the user's local application data folder; a first run settles beside the program when it can write there. Switching copies the data, keeps the old folder renamed as a backup and restarts; a factory reset sets config.ini aside.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local config = require("yaca.config")
local media = require("yaca.media")
local M = { current = nil }

-- The fixed places yaca considers, computed from the running program.
--@param none Reads the program path and the user folders.
--@return table exe, portable, device (nil when Windows cannot name it) and pointer paths.
function M.candidates()
    local exe = util.dirname(assert(native.fs_exe_path()))
    local local_app = native.fs_known("local_appdata") or native.env_get("LOCALAPPDATA")
    if local_app and not util.is_absolute(local_app) then local_app = nil end
    return { exe = exe, portable = util.join(exe, "__yaca__"), device = local_app and util.join(local_app, "yaca") or nil,
        pointer = util.join(exe, "yaca-data.txt") }
end

-- Tell whether a path is an ordinary, existing directory.
--@param path string|nil Absolute path.
--@return boolean True for a directory that is not a link.
local function folder(path)
    local info = path and native.fs_stat(path)
    return info ~= nil and info.dir == true and not info.reparse
end

-- Resolve the data folder for this run and remove a --data argument from the command line.
--@param argv table Command line arguments; a --data pair is taken out.
--@param probe boolean|nil True for a command-line query: create nothing and return nil when no data folder exists.
--@return table|nil {mode, dir, reason, others, candidates}, or nil when a query has no valid target.
--@error Rejects a missing, repeated or unusable explicit data path on interactive startup.
--@effect May create the portable folder on a first run. Shares the selected location with config.
function M.locate(argv, probe)
    M.unreachable = nil
    local places, result = M.candidates(), nil
    for i = 1, #argv do
        if argv[i] == "--data" then
            local value = argv[i + 1]
            local path = value and value:find("%S") and not value:match("^%-%-") and native.fs_full_path(value)
            for j = i + 2, #argv do if argv[j] == "--data" then path = nil break end end
            if not path then
                if probe then return nil end
                error("Expected one folder after --data.")
            end
            table.remove(argv, i + 1)
            table.remove(argv, i)
            result = { mode = "custom", dir = util.canonical(path), reason = "argument" }
            break
        end
    end
    if not result and folder(places.portable) then result = { mode = "portable", dir = places.portable, reason = "found" } end
    if not result then
        local text, truncated = native.fs_read(places.pointer, 4096)
        local path = text and util.trim(text:match("^[^\r\n]*") or "")
        if path and not truncated and util.is_absolute(path) and (folder(path) or not probe and fsx.mkdirs(path)) then
            result = { mode = "custom", dir = util.canonical(path), reason = "pointer" }
        elseif path or native.fs_stat(places.pointer) then
            M.unreachable = path or places.pointer
        end
    end
    if not result and folder(places.device) then result = { mode = "device", dir = places.device, reason = "found" } end
    -- A query from the command line never creates a data folder; there is nothing to report yet.
    if not result and probe then return nil end
    if not result then
        -- First run: beside the program when its folder is writable, otherwise for this Windows user.
        if M.unreachable then
            -- Never create a higher priority portable folder during a transient outage.
            if not places.device then error("Data folder unavailable: " .. M.unreachable) end
            result = { mode = "device", dir = places.device, reason = "fallback" }
        elseif fsx.mkdirs(places.portable) or not places.device then
            result = { mode = "portable", dir = places.portable, reason = "first" }
        else
            result = { mode = "device", dir = places.device, reason = "first" }
        end
    end
    -- A second copy in the other standard place is reported, never merged or deleted.
    result.others = {}
    for _, key in ipairs({ "portable", "device" }) do
        local path = places[key]
        if path and path:lower() ~= result.dir:lower() and folder(path) then result.others[#result.others + 1] = { mode = key, dir = path } end
    end
    result.candidates = places
    M.current = result
    config.location = result
    return result
end

-- Commit the startup pointer only after the selected data root is ready.
--@param pointer string Fixed yaca-data.txt location.
--@param bytes string|nil Pointer bytes to install, or nil to remove it.
--@param previous string|nil Exact prior bytes, nil for an absent pointer.
--@return boolean|nil True when unchanged or committed, otherwise nil.
--@effect Replaces or removes only the known regular pointer file.
local function publish(pointer, bytes, previous)
    local entry = native.fs_stat(pointer)
    if previous then
        if not entry or entry.dir or entry.reparse or native.fs_read(pointer, 4097) ~= previous then return nil end
    elseif entry then return nil end
    if bytes == previous then return true end
    if bytes then return (native.fs_write(pointer, bytes, not previous, previous and native.sha256(previous))) end
    return (native.fs_remove(pointer))
end

-- Switch the startup location after a checked copy or reuse of a valid existing profile.
--@param mode string portable, device or custom.
--@param custom string|nil Absolute path for a custom location.
--@return string|nil Destination on success.
--@return string Copy or reuse result, or the step that failed.
--@return string|nil Affected path or rollback diagnostic.
--@effect Validates startup precedence, publishes a checked profile, then changes the pointer
-- and retires the old standard directory. Failures unwind only this attempt's files.
--@error Raises if location discovery was never performed.
function M.relocate(mode, custom)
    local now = assert(M.current, "data folder not located")
    if not media.attached(now.dir) or not media.same_program() then return nil, "media_changed", now.dir end
    local places = now.candidates
    local source_id = native.fs_identity(now.dir)
    if not source_id then return nil, "media_changed", now.dir end
    local target = mode == "portable" and places.portable or mode == "device" and places.device
        or mode == "custom" and custom
    if not target or not util.is_absolute(target) or target:find('[%c"<>|*?]') then return nil, "unavailable" end
    target = util.canonical(target)
    if target:lower() == now.dir:lower() then return nil, "same" end
    local portable = target:lower() == places.portable:lower()
    if not portable and util.is_within(target, places.portable) then
        return nil, "nested_portable", places.portable
    end
    if util.is_within(target, now.dir) or util.is_within(now.dir, target) then return nil, "inside" end
    local migration = require("yaca.migration")
    if not migration.ordinary(target) or not migration.ordinary(now.dir) then return nil, "link", target end
    if not portable and folder(places.portable) and now.mode ~= "portable" then
        return nil, "shadowed", places.portable
    end
    local pointer = places.pointer
    local old
    local present = native.fs_stat(pointer)
    if present then
        if present.dir or present.reparse then return nil, "pointer", pointer end
        local truncated
        old, truncated = native.fs_read(pointer, 4096)
        if not old or truncated then return nil, "pointer", pointer end
    end
    local wanted = mode == "custom" and not portable and target .. "\r\n" or nil
    if wanted and #wanted > 4096 then return nil, "pointer", target end
    if now.reason == "argument" and old and not portable and mode == "device"
        and util.trim(old):lower() ~= now.dir:lower() then return nil, "shadowed", pointer end
    -- Ensure no background backup worker or suspended XML reader keeps handles open inside now.dir.
    native.fs_wait_backup(0, 2000)
    require("yaca.xml").release(util.join(now.dir, "CONTEXT"), true)
    local reuse = native.fs_stat(util.join(target, "config.ini")) ~= nil
    local move = { files = {}, directories = {} }
    -- Retain unknown or changed files, identifying the first entry that could not be unwound.
    --@param step string Original failure category.
    --@param detail string|nil Path or diagnostic from the attempted operation.
    --@return nil Always indicates failure.
    --@return string Original category or rollback.
    --@return string|nil Detail or first retained path.
    --@effect Removes only unchanged copies and empty directories created by this attempt.
    local function cancel(step, detail)
        local kept = migration.rollback(move)
        if kept then return nil, "rollback", kept end
        return nil, step, detail
    end
    if not reuse then
        local letter = require("yaca.sessions").portable_drive
        if letter and target:sub(1, 2):upper() == letter .. ":"
            and M.travels(letter) then
            -- Another location on the same USB drive still needs relative workspace addresses.
            letter = nil
        end
        local safe, ok, step, where = pcall(migration.copy, move, now.dir, target, letter)
        if not safe then return cancel("copy", tostring(ok)) end
        if not ok then return cancel(step, where) end
    end
    local profile = folder(util.join(target, "CONTEXT")) and config.load(target, true)
    if not profile then return cancel("invalid", target) end
    if not media.attached(now.dir) or not media.same_program() then return cancel("media_changed", now.dir) end
    -- Check the ordinary startup order again after creating parent directories. The old portable
    -- directory alone will be retired by this switch. Do not let another location hide the copy.
    local next_dir = now.mode ~= "portable" and folder(places.portable) and places.portable
        or wanted and util.trim(wanted) or places.device
    if not next_dir or native.fs_identity(next_dir) ~= profile.data_identity then
        return cancel("shadowed", next_dir)
    end
    -- Check for changes after publication and again after any wait before retiring the original.
    --@param none Uses the original identities and transfer journal.
    --@return boolean|nil Whether the same two roots and verified copies are still available.
    --@return string|nil Path or diagnostic for a changed profile.
    --@effect Reads the roots, configuration and copied documents without modifying them.
    local function ready()
        if not media.same_program() or native.fs_identity(now.dir) ~= source_id then return nil, now.dir end
        if native.fs_identity(target) ~= profile.data_identity then return nil, target end
        if reuse then
            local file = util.join(target, "config.ini")
            if native.fs_read(file, 1048577) ~= profile.source then return nil, file end
            return true
        end
        local checked, ok, path = pcall(migration.verify, move)
        if not checked then return nil, tostring(ok) end
        return ok, path
    end
    local valid, issue = ready()
    if not valid then return cancel("copy", issue) end
    if not publish(pointer, wanted, old) then return cancel("pointer", pointer) end
    if now.mode ~= "custom" then
        local retired = now.dir .. ".moved-" .. os.date("%Y%m%d-%H%M%S")
        local ok, err, code = native.fs_rename(now.dir, retired, true)
        for _, delay in ipairs({25, 60, 100}) do
            if ok or (code ~= 5 and code ~= 32 and code ~= 33) then break end
            native.fs_retry_wait(delay)
            valid, issue = ready()
            if not valid or not publish(pointer, wanted, wanted) then break end
            ok, err, code = native.fs_rename(now.dir, retired, true)
        end
        if not ok then
            if not publish(pointer, old, wanted) then return nil, "rollback", pointer end
            if not valid then return cancel("copy", issue) end
            return cancel("retire", tostring(err))
        end
    end
    return target, reuse and "reused" or "copied"
end

-- Tell whether a volume goes from one computer to another and may have another letter there. Windows reports hard disks
-- and some memory sticks on USB as fixed.
--@param letter string Upper-case drive letter.
--@return boolean True for a removable volume and for a disk outside the computer that Windows was not started from.
--@effect Asks the driver of the volume.
function M.travels(letter)
    local info = native.fs_drive_info(letter .. ":\\")
    return info.kind == "removable" or info.external == true and letter ~= (native.env_get("SystemDrive") or "C:"):sub(1, 1):upper()
end

-- Record workspaces on the removable volume that holds the data relative to that volume.
--@param sessions table Session store whose mirror rule is configured.
--@return string|nil Drive letter of the volume, or nil when the data is not on a removable drive.
--@effect Sets only the current volume rule. A letter alone never proves ownership of an older mirror.
function M.adopt_volume(sessions)
    sessions.portable_drive = nil
    local current = M.current
    local letter = current and current.dir:match("^(%a):\\")
    if not letter then return nil end
    letter = letter:upper()
    if not M.travels(letter) then return nil end
    sessions.portable_drive = letter
    return letter
end

-- Set config.ini aside so the next start uses defaults, including models and keys. Chats stay.
--@param settings table Live preferences; further saves are suspended until the restart.
--@return boolean|nil True when the file was set aside.
--@return string|nil Error.
--@effect Renames config.ini with a time stamp and freezes the in-memory settings.
function M.reset(settings)
    if not media.attached(settings.data_dir, settings.data_identity) or not media.same_program() then return nil, media.error() end
    local path = util.join(settings.data_dir, "config.ini")
    if native.fs_stat(path) then
        local ok, err = native.fs_rename(path, path .. ".reset-" .. os.date("%Y%m%d-%H%M%S"))
        if not ok then return nil, tostring(err) end
    end
    settings.frozen = true
    return true
end

return M
