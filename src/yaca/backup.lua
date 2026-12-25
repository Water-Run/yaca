--[[
Author: WaterRun
Date: 2026-12-25
File: backup.lua
Description: Optional XML-only backup mirror. A single Lua queue prioritizes requested writes over background comparisons. Stale callbacks cannot update another destination.
]]

local native = require("yaca.native")
local media = require("yaca.media")
local sched = require("yaca.sched")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local xml = require("yaca.xml")
local log = require("yaca.log")
local M = {}

-- Validate a backup root without a synchronous drive or network probe.
--@param value string Entered destination.
--@param data string Portable data directory to keep out of the backup mirror.
--@return string|nil Canonical absolute destination or nil on unsafe or incomplete input.
function M.destination(value, data)
    local path = util.trim(value)
    if not util.is_absolute(path) or path:find('[%c"<>|*?]') or path:sub(1, 4) == "\\\\.\\" then return nil end
    path = util.canonical(path)
    if not sessions.mirror(path) or util.is_within(path, data) then return nil end
    return path
end

-- Derive a stable, collision-resistant namespace per machine and actual portable source directory.
--@param settings table Validated backup preferences and data folder.
--@param computer string Windows computer name.
--@return string Absolute folder containing just this instance's XML mirror.
function M.root(settings, computer)
    local identity = computer:lower() .. "\0" .. util.canonical(settings.data_dir):lower()
    local name = "yaca-" .. util.hex(native.sha256(identity)):sub(1, 24)
    return util.join(util.canonical(settings.backup_dir), name)
end

-- Convert an absolute path to a Unicode extended-length path without accepting device aliases.
--@param path string Validated file name.
--@return string Path for the background Windows file API.
local function extended(path)
    if path:sub(1, 4) == "\\\\?\\" then return path end
    if path:sub(1, 2) == "\\\\" then return "\\\\?\\UNC\\" .. path:sub(3) end
    return "\\\\?\\" .. path
end

-- Compare the catalog generation and physical source before reusing a result or a queued job.
--@param record table Prior worker selection.
--@param item table Current catalog entry at the same relative address.
--@return boolean True when both entries describe the same physical generation.
local function same_source(record, item)
    return record.item.hash == item.hash and record.item.identity == item.identity
        and record.item.generation == item.generation and record.stamp == item.stamp and record.size == item.size
end

-- Return the display state, checking that the local XML still has the compared revision.
--@param app table Application and queue.
--@param item table Catalog entry including last-write FILETIME and byte count.
--@return string Backup status.
--@return integer|nil Last Windows error, if any.
function M.status(app, item)
    local queue = app.backups
    if not queue then return "off" end
    local record = queue.records[item.id]
    if not record then return queue.manual and "off" or "missing" end
    if not same_source(record, item) then return "stale" end
    return record.state, record.code
end

-- Retire a queue after a directory change, on disable or at shutdown.
--@param app table Current application.
--@param wait boolean|nil True to wait briefly for active backup file handles to close before file moves.
--@return nil No return value.
--@effect Cancels future work, closes open verification readers and detaches the previous worker listener.
function M.stop(app, wait)
    local queue = app.backups
    if not queue then return end
    app.backups = nil
    if app.settings and app.settings.data_dir then
        xml.release(util.join(app.settings.data_dir, "CONTEXT"), true)
    end
    if queue.refresh then queue.refresh() end
    if queue.timer then queue.timer() end
    if queue.id then
        sched.off("backup", queue.id)
        if wait then native.fs_wait_backup(queue.id, 2000)
        else native.fs_cancel_backup(queue.id) end
    end
end

-- Release open read or worker handles on one conversation (or all) before live XML replacement or removal.
--@param app table Application owning the backup queue.
--@param id string|nil Specific conversation id, or nil to wait for any active backup handle to close.
--@return nil No return value.
--@effect Cancels matching in-flight reads/workers so foreground saves and renames do not hit Windows sharing errors.
function M.release(app, id)
    local queue = app.backups
    if not queue then return end
    local same = not id or queue.active_id == id
    if app.settings and app.settings.data_dir then
        if id then xml.release(sessions.path(app.settings.data_dir, id))
        else xml.release(util.join(app.settings.data_dir, "CONTEXT"), true) end
    end
    if not same then return end
    if queue.reading and queue.active_id then
        queue.records[queue.active_id] = nil
        queue.reading, queue.active_copy, queue.active_id = nil, false, nil
    end
    if queue.id then
        local wid = queue.id
        sched.off("backup", wid)
        if queue.timer then queue.timer() end
        queue.id, queue.timer, queue.active_copy, queue.active_id = nil, nil, false, nil
        native.fs_wait_backup(wid, 2000)
    end
end

-- Coalesce multiple small-file completions so list repaints do not dominate startup.
--@param app table Application controller.
--@param queue table Queue owning the pending redraw.
--@return nil No return value.
--@effect Updates visible rows once per burst and only while this queue remains current.
local function repaint(app, queue)
    if queue.refresh then return end
    -- Paint completed status changes together.
    --@param none Captures the original queue.
    --@return nil No return value.
    --@effect Releases the scheduled callback and updates any open backup view.
    queue.refresh = sched.after(140, function()
        queue.refresh = nil
        if app.backups == queue then app.backup_changed() end
    end)
end

-- Authorize replacement only for an XML revision that reopens as the chosen conversation.
--@param app table Application owning this queue.
--@param queue table Backup queue currently being serviced.
--@param job table Pending write with the selected byte digest.
--@return boolean True if the source is readable and matches the selected generation.
--@effect Reads one document at a time. Only the digest and metadata survive the call.
local function readable(app, queue, job)
    local item = job.item
    -- Stop verification if a different backup or destination has superseded this item.
    --@param none Captures the active queue and original document.
    --@return boolean True if this job has been invalidated.
    local function cancelled()
        return app.backups ~= queue or queue.records[item.id] ~= job
    end
    local load_record = item.size < 65536 and sessions.load or sessions.load_scheduled
    local record = load_record(app.settings.data_dir, item.id, item.size >= 65536 and cancelled or nil)
    return record ~= nil and record.revision == job.reference and record.hash == item.hash
        and record.generation == item.generation
end

-- Run one comparison or synchronization. The worker holds no Lua state or GUI handles.
--@param app table Application.
--@param queue table Serialized worker queue.
--@param job table Selected copy or comparison reserved for this coroutine.
--@param next_job function Starts the next pending operation after this one finishes.
--@return nil No return value.
--@effect May suspend while verifying an XML, then starts a worker with a bounded deadline.
local function launch(app, queue, job, next_job)
    local item = job.item
    local relative = "CONTEXT\\" .. item.id .. ".xml"
    local root = extended(queue.root)
    local id, failure
    if not queue.remote and not queue.anchor then
        queue.anchor, queue.identity = media.parent(queue.root)
    end
    if job.reference and item.identity and item.stamp and item.size <= 32 * 1024 * 1024
        and media.attached(app.settings.data_dir, app.settings.data_identity)
        and (queue.remote or queue.anchor and native.fs_identity(queue.anchor) == queue.identity) then
        local salvage = job.copy and not item.stable
        if job.copy and not salvage and not readable(app, queue, job) then
            if app.backups ~= queue or queue.records[item.id] ~= job then
                if app.backups == queue then
                    queue.reading, queue.active_copy, queue.active_id = nil, false, nil
                    next_job(app, queue)
                end
                return
            end
            failure = 13
        elseif app.backups ~= queue or queue.records[item.id] ~= job
            or not media.attached(app.settings.data_dir, app.settings.data_identity)
            or not queue.remote and native.fs_identity(queue.anchor) ~= queue.identity then
            if app.backups ~= queue or queue.records[item.id] ~= job then
                if app.backups == queue then
                    queue.reading, queue.active_copy, queue.active_id = nil, false, nil
                    next_job(app, queue)
                end
                return
            end
            failure = 1306
        else
            id = native.fs_backup(extended(util.join(app.settings.data_dir, relative)),
                util.join(root, relative), job.copy, #root, item.identity .. item.stamp, item.size, job.reference, salvage)
        end
    end
    if app.backups ~= queue then return end
    queue.reading, queue.id, queue.active_copy, queue.active_id = nil, id, job.copy, id and item.id or nil
    -- Publish one terminal result, leaving regular conversation storage independent of the backup.
    --@param event table Worker status and optional Win32 error.
    --@return nil No return value.
    --@effect Retires this event sink and starts the next request.
    local function finish(event)
        if app.backups ~= queue then return end
        if id then sched.off("backup", id) end
        if queue.timer then queue.timer() end
        queue.id, queue.timer, queue.active_copy, queue.active_id = nil, nil, false, nil
        job.state, job.code = event.type, event.number
        if job.copy then log.write(app.settings, event.type == "failed" and "backup_failed" or event.type, item, job.code) end
        if job.copy and event.type == "synced" then require("yaca.sound").play("backup") end
        repaint(app, queue)
        next_job(app, queue)
    end
    if id then sched.on("backup", id, finish) end
    -- Prevent a disconnected destination from holding the queue indefinitely.
    --@param none Uses the isolated background job id.
    --@return nil No return value.
    --@effect Requests cancellation, displays a Windows timeout and lets other work proceed.
    queue.timer = sched.after(id and 30000 or 15, function()
        queue.timer = nil
        if id then native.fs_cancel_backup(id) end
        finish({ type = "failed", number = id and 1460 or failure or 170 })
    end)
end

-- Start at most one verification or native transfer for the live destination.
--@param app table Application holding the current backup queue.
--@param queue table Serialized work queue.
--@return nil No value.
--@effect Removes obsolete requests, reserves the slot and schedules the next job.
local function next_job(app, queue)
    if app.backups ~= queue or queue.id or queue.timer or queue.reading then return end
    local job
    repeat
        job = table.remove(queue.writes) or table.remove(queue.checks)
    until not job or queue.records[job.item.id] == job
    if not job then return end
    queue.reading, queue.active_copy, queue.active_id = true, job.copy, job.item.id
    -- Parse the selected document cooperatively before matching its digest in the worker.
    --@param none Captures the reserved queue slot.
    --@return nil No value.
    --@effect Starts a transfer or retires a failed verification.
    local function run() launch(app, queue, job, next_job) end
    sched.spawn(run)
end

-- Schedule a catalog subset or one explicit conversation; no arbitrary files are accepted.
--@param app table Application with optional mirror enabled.
--@param list table Trusted XML catalog entries.
--@param copy boolean True to publish changed or missing files.
--@return nil No return value.
--@effect Pins the bytes of every copy, coalesces identical selections and schedules background work.
function M.request(app, list, copy)
    local queue = app.backups
    if not queue then return end
    for i = #list, 1, -1 do
        local item = list[i]
        local last = queue.records[item.id]
        local pending = last and last.state == "busy" and same_source(last, item) and (last.copy or not copy)
        if (copy or not pending) and sessions.location(item.id) then
            -- Recently committed rows already own the exact revision. For a catalog header
            -- take the same snapshot as deletion before any other queued worker may run.
            local reference = item.revision or (not copy and item.stable and item.hash)
            if not reference then
                local selected = sessions.prepare_delete(app.settings.data_dir, item)
                reference = selected and selected.revision
            end
            if pending and last.reference == reference then goto next_item end
            local job = { item = item, reference = reference, stamp = item.stamp, size = item.size, copy = copy, state = "busy" }
            local jobs = copy and queue.writes or queue.checks
            queue.records[item.id] = job
            jobs[#jobs + 1] = job
        end
        ::next_item::
    end
    next_job(app, queue)
    repaint(app, queue)
end

-- Activate a configured location for automatic checks or an explicit one-time command.
--@param app table Application after loading its portable preferences and XML index.
--@param manual boolean|nil True only when a user has just requested a check or backup.
--@return nil No return value.
--@effect Creates no folder on startup. Keeps an explicit queue local to the chosen destination.
function M.configure(app, manual)
    local settings = app.settings
    local keep = app.backups and app.backups.manual and app.backups.directory == settings.backup_dir
    local enabled = (settings.backup or manual or keep) and M.destination(settings.backup_dir, settings.data_dir)
    local root = enabled and M.root(settings, native.sys_info().computer)
    if (app.backups and app.backups.root) == root then
        if app.backups and not app.backups.remote and not app.backups.anchor then
            app.backups.anchor, app.backups.identity = media.parent(root)
        end
        if app.backups and app.backups.manual and settings.backup then
            app.backups.manual = false
            M.request(app, app.catalog, false)
        end
        return
    end
    M.stop(app)
    if root then
        -- Network probes belong to the existing timed worker, never the window thread.
        local remote = root:sub(1, 2) == "\\\\" or native.fs_drive_info(root:sub(1, 3)).kind == "remote"
        local anchor, identity
        if not remote then anchor, identity = media.parent(root) end
        app.backups = { root = root, directory = settings.backup_dir, manual = not settings.backup,
            remote = remote, anchor = anchor, identity = identity,
            records = {}, checks = {}, writes = {} }
        if settings.backup then M.request(app, app.catalog, false) end
    end
    app.backup_changed()
end

return M
