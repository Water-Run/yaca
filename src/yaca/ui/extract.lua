--[[
Author: WaterRun
Date: 2027-01-01
File: extract.lua
Description: Local ZIP viewer and cancellable extraction to a new folder. Opening an archive never runs its contents or sends them to any service.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local failure = require("yaca.failure")
local sched = require("yaca.sched")
local zip = require("yaca.archive")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = {}

-- Display a dedicated local archive page.
--@param owner table Stable document tab.
--@param initial string|nil Optional file explicitly selected at startup.
--@return nil No return value.
--@effect Owns one immutable archive snapshot and a cooperative extraction worker.
function M.show(owner, initial)
    local form = kit.form(owner, { text = t("zip"), resize = true, min_width = 495, min_height = 320 })
    local open = kit.create("button", form, { text = t("zip_open"), symbol = "folder", left = true })
    local file = kit.create("label", form, { ellipsis = true })
    local encoding = kit.create("combo", form)
    kit.items(encoding, { t("zip_auto"), "GBK", "Big5", "ANSI" }, 1)
    native.ui_tip(encoding, t("zip_names"))
    local list = kit.create("list", form, { row_height = 27 })
    local label = kit.create("label", form, { text = t("zip_dest") })
    local output = kit.create("edit", form)
    local status = kit.create("label", form, { muted = true })
    local extract = kit.create("button", form, { text = t("zip_start"), primary = true })
    local reveal = kit.create("button", form, { text = t("zip_show") })
    local snapshot, bytes, path, finished, cancelled, closed
    -- Keep all actions next to the file or folder that they affect.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Expands the listing to the available viewport.
    kit.reflow(form, function(w, h)
        kit.place(open, 12, 12, 145, 31)
        kit.place(file, 168, 18, w - 327, 25)
        kit.place(encoding, w - 151, 12, 139, 186)
        kit.place(list, 12, 53, w - 24, h - 189)
        kit.place(label, 12, h - 125, w - 24, 21)
        kit.place(output, 12, h - 99, w - 24, 29)
        kit.place(status, 12, h - 60, w - 294, 55)
        kit.place(reveal, w - 276, h - 47, 132, 32)
        kit.place(extract, w - 136, h - 47, 124, 32)
    end)
    -- Change action availability without letting another file replace a running snapshot.
    --@param running boolean True until extraction or rollback completes.
    --@return nil No return value.
    --@effect Enables cancellation and protects the destination while busy.
    local function busy(running)
        owner.running = running
        kit.work()
        native.ui_enable(open, not running)
        native.ui_enable(encoding, not running and bytes ~= nil and bytes:sub(1, 2) == "PK")
        native.ui_enable(output, not running and snapshot ~= nil)
        native.ui_enable(reveal, not running and finished ~= nil)
        native.ui_enable(extract, snapshot ~= nil)
        native.ui_text(extract, t(running and "stop" or "zip_start"))
    end
    -- Resolve names again from the immutable input if a user changes the legacy encoding.
    --@param event table|nil Encoding notification or initial load.
    --@return nil No return value.
    --@effect Populates the list and shows bounded format or path diagnostics.
    local function inspect(event)
        if owner.running then return end
        local legacy = ({ false, "GBK", "Big5", "ANSI" })[native.ui_index(encoding)]
        local issue, names = nil, {}
        if bytes then snapshot, issue = zip.inspect(bytes, legacy) else snapshot = nil end
        if snapshot then
            for i, row in ipairs(snapshot.entries) do
                names[i] = (row.directory and "   <DIR>" or string.format("%10d B", row.size)) .. "    " .. row.path
            end
        end
        kit.items(list, names, #names > 0 and 1 or 0)
        native.ui_text(status, snapshot and t("zip_count", #names, snapshot.total) or t(issue or "zip_hint"))
        busy(false)
    end
    -- Read only a bounded ordinary file. Invalid archives cannot reach the extraction button.
    --@param selected string Absolute path provided by the open dialog or application startup.
    --@return nil No return value.
    --@effect Replaces the isolated preview and proposes a new sibling folder.
    local function load_file(selected)
        local info = native.fs_stat(selected)
        bytes, finished, path = nil, nil, selected
        if info and not info.dir and not info.reparse and info.size <= zip.input then
            local raw, truncated = native.fs_read(path, zip.input)
            if raw and not truncated then bytes = raw end
        end
        native.ui_text(file, path)
        native.ui_tip(file, path)
        local proposed = path:gsub("%.[Tt][Aa][Rr]%.[Gg][Zz]$", "")
        if proposed == path then proposed = path:gsub("%.[%a%d]+$", "") end
        if proposed == path or native.fs_stat(proposed) then proposed = proposed .. "-files" end
        native.ui_text(output, proposed)
        inspect()
        if not bytes then native.ui_text(status, t(info and info.size > zip.input and "zip_limit" or "zip_bad")) end
    end
    -- Choose an archive through the ordinary Windows file picker.
    --@param event table Open command.
    --@return nil No return value.
    --@effect Leaves the previous snapshot unchanged on cancellation.
    kit.on(open, "click", function(event)
        local selected, err = native.ui_markdown_file(owner.root, t("zip_open"), "zip")
        if selected then load_file(selected) elseif err then native.ui_text(status, failure.explain(err)) end
    end)
    kit.on(encoding, "select", inspect)
    -- Reveal the last successfully published folder only.
    --@param event table Open folder click.
    --@return nil No return value.
    --@effect Opens Explorer without invoking a stored file.
    kit.on(reveal, "click", function(event)
        if not finished then return end
        local ok, err = native.ui_file(owner.root, finished, "folder")
        if not ok then native.ui_text(status, failure.explain(err)) end
    end)
    -- Start a new extraction or request cancellation of the current one.
    --@param event table Extract or Stop click.
    --@return nil No return value.
    --@effect Validates the new folder and cooperatively yields between members.
    kit.on(extract, "click", function(event)
        if owner.running then cancelled = true return end
        if not snapshot then return end
        local target = util.trim(native.ui_text(output))
        finished, cancelled = nil, false
        busy(true)
        local stamp = native.now_ms()
        -- Periodically hand control back to the window manager while keeping UI access on this thread.
        --@param done integer Number of fully written members.
        --@return boolean False on cancellation or tab closure.
        --@effect Refreshes progress without queuing one UI event per member.
        local function progress(done)
            if closed or cancelled then return false end
            if done == 0 or ((native.now_ms() - stamp) & 0xffffffff) >= 20 then
                native.ui_text(status, done .. " / " .. #snapshot.entries)
                sched.tick()
                stamp = native.now_ms()
            end
            return not closed and not cancelled
        end
        -- Publish a result only while this is still the active job on the original tab.
        --@param none Captures the immutable archive, progress callback and requested output.
        --@return nil No return value.
        --@effect Writes files only through the bounded ZIP extraction module.
        sched.spawn(function()
            local ran, ok, issue, kept = pcall(zip.extract, snapshot, target, progress)
            if closed then return end
            if not ran then
                finished = nil
                local message = tostring(ok)
                native.ui_text(status, message)
                native.ui_tip(status, message)
                busy(false)
                return
            end
            finished = ok and target or nil
            local message = t(ok and "zip_done" or issue)
            if kept then message = message .. "  " .. t("zip_kept", kept) end
            native.ui_text(status, message)
            native.ui_tip(status, message)
            busy(false)
        end)
    end)
    -- Retire the page without allowing delayed work to address reused native ids.
    --@param event table Page-close notification.
    --@return nil No return value.
    --@effect Requests rollback if the worker is between members.
    kit.on(form, "close", function(event)
        closed, cancelled = true, true
        kit.close_modal(form)
    end)
    kit.show_modal(form, owner)
    if initial then load_file(initial) else inspect() end
    native.ui_focus(open)
end

return M
