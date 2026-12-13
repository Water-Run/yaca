--[[
Author: WaterRun
Date: 2026-12-13
File: timeline.lua
Description: Per-message actions, timestamps, response timing and source-only copying. All measurements come from this conversation or the provider's own usage report.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local t = require("yaca.i18n").t
local util = require("yaca.util")
local appearance = require("yaca.ui.appearance")
local M = { prefs = {} }

-- Format a known wall time in full, following the user's date order and 12- or 24-hour clock.
--@param stamp integer|nil UTC epoch seconds.
--@return string Local date and time with seconds, or an unavailable marker for legacy records.
function M.date(stamp)
    if not stamp then return "—" end
    local ok, result = pcall(appearance.stamp, M.prefs, stamp)
    return ok and result or "—"
end

-- Format a wall time for a transcript label with only as much calendar context as it needs:
-- the clock today, a relative word yesterday, day and month this year, the full date otherwise.
--@param stamp integer|nil UTC epoch seconds.
--@return string|nil Local time without seconds, or nil when the record has no time.
function M.when(stamp)
    if not stamp then return nil end
    local ok, parts = pcall(os.date, "*t", stamp)
    if not ok or type(parts) ~= "table" then return nil end
    local now = os.date("*t")
    local clock = appearance.clock(parts.hour * 60 + parts.min, M.prefs.clock12)
    local midnight = os.time({ year = now.year, month = now.month, day = now.day, hour = 0 })
    if stamp >= midnight and stamp < midnight + 86400 then return clock end
    if stamp >= midnight - 86400 and stamp < midnight then return t("yesterday") .. " " .. clock end
    local style = M.prefs.date_style or 1
    local pattern = parts.year == now.year and ({ "%m-%d", "%m/%d", "%d/%m", "%m/%d" })[style]
        or ({ "%Y-%m-%d", "%Y/%m/%d", "%d/%m/%Y", "%m/%d/%Y" })[style]
    return os.date(pattern, stamp) .. " " .. clock
end

-- Format a measured interval at the precision a reader can use.
--@param ms integer|nil Milliseconds.
--@return string|nil Tenths below ten seconds, whole seconds below a minute, then minutes and seconds.
-- Nil for intervals too short to read as anything but zero.
function M.span(ms)
    if not ms or ms < 50 then return nil end
    if ms < 9950 then return t("duration_tenths", ms / 1000) end
    local seconds = (ms + 500) // 1000
    if seconds < 60 then return t("elapsed_seconds", seconds) end
    return t("duration_minutes", seconds // 60, seconds % 60)
end

-- Compute request latency and post-first-event output rate, excluding waits between tool calls.
--@param metrics table|nil Timing and usage for one provider request.
--@return string First event latency and output speed, with unavailable values left blank.
function M.measure(metrics)
    if not metrics then return "" end
    local first = metrics.ttft and string.format("%.2f s", metrics.ttft / 1000) or "—"
    local speed = metrics.output and metrics.output > 0 and metrics.generation and metrics.generation > 0
        and string.format("%.1f", metrics.output * 1000 / metrics.generation) or "—"
    return "TTFT " .. first .. "    " .. speed .. " tok/s"
end

-- Show the selected message's own records in a separate, read-only window.
--@param view table Owning chat view.
--@param index integer Visible speaker index. A user's entry can have an adjacent completed reply.
--@return nil No return value.
--@effect Creates a transient owned window. No model calls or credential reads are performed.
local function details(view, index)
    local session, item = view.session, view.speakers[index]
    if not session or not item then return end
    local dialog = kit.form(view.window, { text = t("message_info"), width = 550, height = 394,
        resize = true, min_width = 332, min_height = 255 })
    local doc = kit.create("rich", dialog)
    local close = kit.create("button", dialog, { text = t("close"), primary = true })
    local reply = item.role == "assistant" and item or view.speakers[index + 1]
    if reply and (reply.role ~= "assistant" or view.stream and view.stream.speaker == reply) then reply = nil end
    local metrics = reply and reply.metrics
    local history = session.facts or session.messages
    local bytes = #item.content
    for _, image in ipairs(item.images or {}) do bytes = bytes + #image.bytes end
    local rows = {
        { t("message_sender"), t(item.role == "user" and "you" or "assistant") .. "   " .. M.date(item.at) },
        { t("message_size"), util.format_size(bytes) },
        { t("started_at"), M.date(history[1] and history[1].at or session.created) },
        { t("ended_at"), M.date(session.finished) },
    }
    if reply then
        if reply ~= item then rows[#rows + 1] = { t("assistant"), M.date(reply.at) } end
        rows[#rows + 1] = { t("model_name"), reply.model or "—" }
        rows[#rows + 1] = { t("message_metrics"), metrics and M.measure(metrics) or "—" }
        rows[#rows + 1] = { t("message_tokens"), metrics and
            t("tokens", tostring(metrics.input or "—"), tostring(metrics.output or "—")) or "—" }
    end
    rows[#rows + 1] = { t("total_tokens"), t("tokens", tostring(session.usage.input), tostring(session.usage.output)) }
    rows[#rows + 1] = { t("workspace_path"), session.workspace }
    rows[#rows + 1] = { "ID", session.hash or "—" }
    native.ui_reading(doc, true)
    native.ui_rich_append(doc, (session.title ~= "" and session.title or t("untitled")) .. "\n\n", { bold = true, scale = 122 })
    for _, pair in ipairs(rows) do
        native.ui_rich_append(doc, pair[1] .. "\t", { bold = true, tab = 150 })
        native.ui_rich_append(doc, pair[2] .. "\n", { tab = 150 })
    end
    if metrics then native.ui_rich_append(doc, "\n" .. t("metrics_tip"), { scale = 90 }) end
    native.ui_reading(doc, false, 0)
    -- Keep the close button below a scrollable text area.
    --@param w integer Width in logical pixels.
    --@param h integer Height in logical pixels.
    --@return nil No return value.
    --@effect Sizes the current message dialog.
    kit.reflow(dialog, function(w, h)
        kit.place(doc, 16, 15, w - 32, h - 74)
        kit.place(close, w - 122, h - 44, 106, 32)
    end)
    -- Return to the same chat without moving the reading selection.
    --@param event table Close or keyboard event.
    --@return nil No return value.
    --@effect Destroys the transient information window.
    local function dismiss(event) kit.close_modal(dialog) end
    for _, key in ipairs({ "close", "ok", "cancel" }) do kit.on(dialog, key, dismiss) end
    kit.on(close, "click", dismiss)
    kit.show_modal(dialog, view.window)
    native.ui_focus(close)
end

-- Associate the completed speaker rows with two shared buttons without allocating controls per message.
--@param view table Chat page containing a RichEdit and two hover buttons.
--@return nil No return value.
--@effect Exposes only completed rows, never the active streaming speaker.
function M.sync(view)
    if view.copy_message then
        native.ui_actions(view.transcript, view.copy_message, view.info_message,
            #view.speakers - (view.stream and 1 or 0))
    end
end

-- Install message actions independent of text selection.
--@param view table One conversation page.
--@return nil No return value.
--@effect Binds two hidden inline actions that appear after the time of the hovered message.
function M.mount(view)
    view.speakers, view.thoughts = {}, {}
    view.copy_message = kit.create("button", view.page, { tab = 4, text = t("action_copy"), symbol = "copy" })
    view.info_message = kit.create("button", view.page, { tab = 4, text = t("action_details"), symbol = "info" })
    native.ui_tip(view.copy_message, t("message_copy"))
    native.ui_tip(view.info_message, t("message_info"))
    native.ui_show(view.copy_message, false)
    native.ui_show(view.info_message, false)
    -- Copy only the original message text, leaving tool arguments and reasoning out.
    --@param event table Copy activation.
    --@return nil No return value.
    --@effect Writes the selected payload to the system clipboard on explicit request.
    kit.on(view.copy_message, "click", function(event)
        local item = view.speakers[native.ui_actions(view.transcript)]
        if not item then return end
        if item.content == "" then native.ui_text(view.status, t("copy_empty")) return end
        local ok = native.ui_copy(view.window, (util.lf(item.content):gsub("\n", "\r\n")))
        native.ui_text(view.status, t(ok and "message_copied" or "copy_failed"))
        if ok then require("yaca.sound").play("copied") end
    end)
    -- Inspect the same message that owns the visible controls.
    --@param event table Information button click.
    --@return nil No return value.
    --@effect Opens the information window only while its message still exists.
    kit.on(view.info_message, "click", function(event)
        details(view, native.ui_actions(view.transcript))
    end)
    M.sync(view)
end

-- Paint measured task progress and cumulative usage without continually re-laying out the page.
--@param view table Chat page with an attached session.
--@return nil No return value.
--@effect Updates only labels whose displayed seconds or token totals can change.
function M.refresh(view)
    local session = view.session
    if not session then return end
    local messages = session.facts or session.messages or {}
    local first = messages[1] and messages[1].at or session.created
    local timing = session.metrics
    if view.busy and view.first_event then timing = { ttft = view.first_event } end
    local elapsed = view.busy and view.started and ((native.now_ms() - view.started) & 0xffffffff) or session.elapsed
    local time = elapsed and t("elapsed_seconds", elapsed // 1000) or ""
    local status = view.busy and "running" or session.state or "done"
    if #messages > 0 then
        native.ui_text(view.opened, t("started_at") .. "  " .. (M.when(first) or "—"))
        local end_label = session.finished and t("ended_at") or t("updated_at")
        local line = view.busy and t("status_running") .. "  " .. time
            or end_label .. "  " .. (M.when(session.finished or session.updated) or "—")
        native.ui_text(view.progress, line)
        native.ui_tip(view.opened, t("started_at") .. "  " .. M.date(first))
        native.ui_tip(view.progress, view.busy and line or end_label .. "  " .. M.date(session.finished or session.updated))
    end
    local state = view.state_text or ""
    if #messages > 0 and time ~= "" then
        if not view.busy and state == t("ready") then state = t("status_" .. status) end
        state = state .. "  ·  " .. time
    end
    native.ui_text(view.status, state)
    local metrics = M.measure(timing)
    local totals = view.totals or ""
    local detail = metrics ~= "" and metrics .. "    " .. totals or totals
    native.ui_text(view.usage, view.short_footer and metrics ~= "" and metrics or detail)
    native.ui_tip(view.usage, detail .. (metrics ~= "" and "\n" .. t("metrics_tip") or ""))
end

return M
