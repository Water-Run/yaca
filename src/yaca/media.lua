--[[
Author: WaterRun
Date: 2026-12-29
File: media.lua
Description: Bind live storage to Windows object identities, independently of drive letters and mutable directory timestamps.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local M = {}
local profile, identity, recovered
local executable, image

-- Set the one live profile after startup has validated its contents.
--@param settings table Loaded preferences for this desktop process.
--@return nil No return value.
--@effect Pins the original identity for the lifetime of the window, including after a disconnection.
--@error Rejects a profile without a verified directory handle.
function M.activate(settings)
    profile, identity = settings.data_dir, assert(settings.data_identity)
    recovered = nil
    executable = native.fs_exe_path()
    image = executable and native.fs_identity(executable)
end

-- Prevent a restart or a pointer update at a recycled program path.
--@param none Uses the original executable path and its startup identity.
--@return boolean True for the same image, or when no desktop has been activated yet.
--@effect Opens executable metadata without running another process.
function M.same_program()
    return not profile or image ~= nil and native.fs_identity(executable) == image
end

-- Keep the program itself in memory when it was started from a disk that can be unplugged or from a network share. It
-- could not go on without its file otherwise, and an answer that is not saved yet would be lost.
--@param none Uses the path of the running program.
--@return boolean True when the program is kept in memory.
--@effect Starts a background thread that reads the program once.
function M.hold_program()
    local path = native.fs_exe_path()
    if not path then return false end
    local info = path:match("^%a:\\") and native.fs_drive_info(path:sub(1, 3)) or { kind = "remote" }
    if info.kind == "fixed" and not info.external or info.kind == "ramdisk" then return false end
    native.sys_hold_image()
    return true
end

-- Require the original directory whenever the operation targets the live profile.
--@param directory string Absolute path to be used for the operation.
--@param expected string|nil Explicit identity for a preference snapshot, even before activation.
--@return boolean False for a lost or substituted volume, renamed directory or inaccessible object.
--@effect Queries the on-disk identity when a binding applies.
function M.attached(directory, expected)
    if directory == profile or directory == recovered then expected = identity end
    return not expected or native.fs_identity(directory) == expected
end

-- Find the original directory for a disk-only retry of a previously committed conversation.
--@param directory string Data root bound at startup.
--@return string|nil Original path or a single verified local alias with the same relative path.
--@effect Checks ready local drives only after failure. Never changes the live work folder or grants.
function M.retry_directory(directory)
    if M.attached(directory) then return directory end
    if directory ~= profile or not directory:match("^%a:\\") then return nil end
    local found
    for _, root in ipairs(native.fs_drives()) do
        local info = native.fs_drive_info(root)
        if info.ready and (info.kind == "fixed" or info.kind == "removable") then
            local candidate = root .. directory:sub(4)
            if native.fs_identity(candidate) == identity then
                if found then return nil end
                found = candidate
            end
        end
    end
    recovered = found
    return found
end

-- Pin the nearest existing parent so approval for a new file also has a concrete identity.
--@param path string Absolute operation target.
--@return string|nil Existing parent path or nil when the root cannot be verified.
--@return string|nil Binary identity, including volume serial number and file index.
--@effect Opens ancestor metadata without creating directories or reading file contents.
function M.parent(path)
    local parent = util.dirname(path)
    while util.is_absolute(parent) do
        local key = native.fs_identity(parent)
        if key then return parent, key end
        local next_path = util.dirname(parent)
        if next_path == parent then break end
        parent = next_path
    end
    return nil, nil
end

-- Common failure reason for an operation whose original medium cannot be confirmed.
--@param none Uses the current interface language.
--@return string User-facing instruction to reconnect the original storage.
function M.error()
    return require("yaca.i18n").t("media_changed")
end

return M
