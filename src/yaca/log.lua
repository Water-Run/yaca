--[[
Author: WaterRun
Date: 2026-12-26
File: log.lua
Description: Append-only UTF-8 activity log. Entries are constructed from fixed event names, a conversation reference and optional numeric counts. No prompts, paths, command lines or credentials are accepted.
]]

local native = require("yaca.native")
local media = require("yaca.media")
local util = require("yaca.util")
local sessions = require("yaca.sessions")
local M = { modes = { "daily", "hourly", "size" } }
local names = { start = true, exit = true, submitted = true, completed = true, stopped = true, failed = true,
    paused = true, truncated = true,
    permission = true, allow = true, deny = true, marked = true, unmarked = true, deleted = true,
    archived = true, unarchived = true,
    review_manual = true, review_allow = true, review_deny = true, stopping = true, relocated = true, renamed = true,
    synced = true, backup_failed = true, stale = true, probe_ok = true, probe_failed = true,
    update_ok = true, update_failed = true, enabled = true, disabled = true, ui_error = true }

-- Resolve the portable log location and reject a redirected directory.
--@param settings table Active preferences.
--@param create boolean Create LOG if missing.
--@return string|nil Normal absolute folder path.
--@return string|nil Creation or validation error.
--@effect Creates only the direct LOG subdirectory when requested.
function M.folder(settings, create)
    if not media.attached(settings.data_dir, settings.data_identity) then return nil, media.error() end
    local path = util.join(settings.data_dir, "LOG")
    local info = native.fs_stat(path)
    if not info and create then
        local ok, reason = native.fs_mkdir(path)
        info = native.fs_stat(path)
        if not ok and not info then return nil, reason end
    end
    if not info or info.reparse or not info.dir then return nil, "LOG unavailable" end
    return path
end

-- Append one record, rotating without rewriting or truncating an old log.
--@param settings table Configuration and transient log cursor for this process.
--@param event string One of the recognized fixed event labels.
--@param id table|string|nil Stable session reference or a path hashed before use.
--@param number integer|nil Optional count, elapsed time or Windows error.
--@param when integer|nil Local timestamp for deterministic rotation tests.
--@param code integer|nil HTTP status or system error that ended a task, written after the count.
--@return boolean|nil True on success or when disabled.
--@return string|nil Diagnostic when the directory or file is unavailable.
--@effect Writes one CRLF record with append-only access. Concurrent writers choose a separate file on contention.
function M.write(settings, event, id, number, when, code)
    if settings.logging == false then return true end
    if not names[event] then return nil, "Unknown log event" end
    local folder, err = M.folder(settings, true)
    if not folder then settings.log_error = err return nil, err end
    when = when or os.time()
    local ref = type(id) == "table" and (id.hash or sessions.hash(id.id)) or id and sessions.hash(id) or "-"
    local count = math.type(number) == "integer" and ("\t" .. number) or math.type(code) == "integer" and "\t-" or ""
    if math.type(code) == "integer" then count = count .. "\t" .. code end
    local line = os.date("%Y-%m-%d %H:%M:%S", when) .. "\t" .. event .. "\t" .. ref .. count .. "\r\n"
    local size_mode = settings.log_mode == "size"
    local base = size_mode and "size" or os.date(settings.log_mode == "hourly" and "%Y-%m-%d-%H" or "%Y-%m-%d", when)
    local limit = (settings.log_size or 4) * 1024 * 1024
    -- Select a writable current segment with the directory lock held across the size check and append.
    --@param suffix string|nil Unique instance suffix when the shared lock was in use.
    --@return boolean|nil True if the record was appended.
    --@return string|nil File error.
    --@effect Advances only to a new file when the current one would exceed the configured threshold.
    local function append(suffix)
        local segment = settings.log_segment or 1
        if size_mode and not settings.log_segment then
            for _, file in ipairs(native.fs_list(folder) or {}) do
                local n = tonumber(file.name:match("^size%-(%d%d%d%d%d%d)%.txt$"))
                if n then segment = math.max(segment, n) end
            end
        end
        while segment < 1000000 do
            local name = base .. (size_mode and ("-%06d"):format(segment) or "") .. (suffix or "") .. ".txt"
            local path = util.join(folder, name)
            local info = native.fs_stat(path)
            if info and (info.dir or info.reparse) then return nil, "Invalid log file" end
            if not size_mode or not info or info.size + #line <= limit then
                local ok, failure = native.fs_append(path, line)
                if ok then
                    settings.log_current = path
                    if size_mode then settings.log_segment = segment end
                end
                return ok, failure
            end
            segment = segment + 1
        end
        return nil, "Log segment limit reached"
    end
    local acquired = false
    -- Append under the short shared writer lock.
    --@param none Uses the selected file policy.
    --@return boolean|nil True on successful append.
    --@return string|nil Diagnostic on failure.
    --@effect Distinguishes contention from an ordinary write error.
    local function locked() acquired = true return append() end
    local ok, reason = native.fs_locked(util.join(folder, ".write-lock"), locked)
    if not acquired then ok, reason = append("-" .. util.hex(native.random_bytes(6))) end
    settings.log_error = reason
    return ok, reason
end

return M
