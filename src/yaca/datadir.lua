--[[
Author: WaterRun
Date: 2026-12-15
File: datadir.lua
Description: Where yaca keeps its data. Startup looks, in order, at a --data argument, the __yaca__ folder beside the program, a yaca-data.txt pointer beside the program and the user's local application data folder; a first run settles beside the program when it can write there. Switching copies the data, keeps the old folder renamed as a backup and restarts; a factory reset sets config.ini aside.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local M = { current = nil }

-- The fixed places yaca considers, computed from the running program.
--@param none Reads the program path and the user folders.
--@return table exe, portable, device (nil when Windows cannot name it) and pointer paths.
function M.candidates()
    local exe = util.dirname(assert(native.fs_exe_path()))
    local local_app = native.fs_known("local_appdata")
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
--@effect May create the portable folder on a first run, and records the result in M.current.
function M.locate(argv, probe)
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
        local text = native.fs_read(places.pointer, 4096)
        local path = text and util.trim(text:match("^[^\r\n]*") or "")
        if path and util.is_absolute(path) and (folder(path) or not probe and fsx.mkdirs(path)) then
            result = { mode = "custom", dir = util.canonical(path), reason = "pointer" }
        elseif path then
            -- A pointer to a folder that cannot be reached is skipped and reported, never fatal.
            M.unreachable = path
        end
    end
    if not result and folder(places.device) then result = { mode = "device", dir = places.device, reason = "found" } end
    -- A query from the command line never creates a data folder; there is nothing to report yet.
    if not result and probe then return nil end
    if not result then
        -- First run: beside the program when its folder is writable, otherwise for this Windows user.
        if fsx.mkdirs(places.portable) or not places.device then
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
    return result
end

-- Copy every file of a data folder into a new one, creating directories as needed.
--@param from string Current data folder.
--@param to string Empty or new target folder.
--@return boolean True when all files were written.
--@return string|nil First file that could not be copied.
--@effect Writes files below the target.
local function copy_tree(from, to)
    local failed
    -- Copy one file below the source to the same relative place in the target.
    --@param path string Absolute source path.
    --@param entry table Directory entry.
    --@return boolean False to stop after a failure.
    fsx.walk(from, function(path, entry)
        if entry.dir then return true end
        local target = util.join(to, path:sub(#from + 2))
        local bytes = fsx.mkdirs(util.dirname(target)) and native.fs_read(path)
        if not bytes or not native.fs_write(target, bytes) then failed = target return false end
        return true
    end)
    return failed == nil, failed
end

-- Move the data to another place for the next start: copy it unless the target already holds yaca
-- data, rename the old standard folder so startup no longer finds it, and maintain the pointer file.
--@param mode string portable, device or custom.
--@param custom string|nil Target folder for the custom mode.
--@return string|nil New data folder, or nil on failure.
--@return string Outcome: copied or reused, or the failing step on failure.
--@return string|nil Detail such as the file that could not be copied.
--@effect Writes the target, renames the old folder and writes or removes yaca-data.txt.
function M.relocate(mode, custom)
    local now = assert(M.current, "data folder not located")
    local places = now.candidates
    local target = mode == "portable" and places.portable or mode == "device" and places.device or custom
    if not target or not util.is_absolute(target) then return nil, "unavailable" end
    target = util.canonical(target)
    if target:lower() == now.dir:lower() then return nil, "same" end
    if (target:lower() .. "\\"):sub(1, #now.dir + 1) == now.dir:lower() .. "\\" then return nil, "inside" end
    local reused = native.fs_stat(util.join(target, "config.ini")) ~= nil
    if not reused then
        if not fsx.mkdirs(target) then return nil, "create", target end
        local ok, where = copy_tree(now.dir, target)
        if not ok then return nil, "copy", where end
    end
    if now.mode ~= "custom" then
        local ok, err = native.fs_rename(now.dir, now.dir .. ".moved-" .. os.date("%Y%m%d-%H%M%S"))
        if not ok then return nil, "retire", tostring(err) end
    end
    if mode == "custom" then
        if not native.fs_write(places.pointer, target .. "\r\n") then return nil, "pointer", places.pointer end
    elseif native.fs_stat(places.pointer) then
        native.fs_remove(places.pointer)
    end
    return target, reused and "reused" or "copied"
end

-- Record workspaces on the removable volume that holds the data relative to that volume.
--@param sessions table Session store whose mirror rule is configured.
--@return string|nil Drive letter of the volume, or nil when the data is not on a removable drive.
--@effect Sets sessions.portable_drive and, the first time, renames CONTEXT\<letter> to CONTEXT\~.
function M.adopt_volume(sessions)
    local current = M.current
    local letter = current and current.dir:match("^(%a):\\")
    if not letter then return nil end
    letter = letter:upper()
    if native.fs_drive_info(letter .. ":\\").kind ~= "removable" then return nil end
    sessions.portable_drive = letter
    local context = util.join(current.dir, "CONTEXT")
    local old, new = util.join(context, letter), util.join(context, "~")
    if folder(old) and not native.fs_stat(new) then native.fs_rename(old, new) end
    return letter
end

-- Set config.ini aside so the next start uses defaults, including models and keys. Chats stay.
--@param settings table Live preferences; further saves are suspended until the restart.
--@return boolean|nil True when the file was set aside.
--@return string|nil Error.
--@effect Renames config.ini with a time stamp and freezes the in-memory settings.
function M.reset(settings)
    local path = util.join(settings.data_dir, "config.ini")
    if native.fs_stat(path) then
        local ok, err = native.fs_rename(path, path .. ".reset-" .. os.date("%Y%m%d-%H%M%S"))
        if not ok then return nil, tostring(err) end
    end
    settings.frozen = true
    return true
end

return M
