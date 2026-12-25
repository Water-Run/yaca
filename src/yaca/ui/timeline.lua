--[[
Author: WaterRun
Date: 2026-12-25
File: timeline.lua
Description: Per-message actions, timestamps, response timing, the header's conversation facts and source-only copying. Measurements come from this conversation or the provider's own usage report; a rate marked ≈ is estimated from streamed text until the provider reports its count, or when it never does.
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

-- Format a message to the second, comparing local calendar fields across daylight-saving boundaries.
--@param stamp integer|nil Saved epoch seconds.
--@param reference integer|nil Optional comparison time for deterministic previews and tests.
--@return string|nil Local timestamp or nil when the stored time is unavailable.
function M.when(stamp, reference)
    if not stamp then return nil end
    local ok, parts = pcall(os.date, "*t", stamp)
    if not ok or not parts then return nil end
    local clock = appearance.clock(parts.hour * 60 + parts.min, M.prefs.clock12, parts.sec)
    local mode = M.prefs.message_date or 1
    if mode == 3 then return clock end
    local now = os.date("*t", reference or os.time())
    if mode == 2 or parts.year ~= now.year then return M.date(stamp) end
    if parts.month == now.month then
        if parts.day == now.day then return clock end
        return t("message_day", parts.day) .. " " .. clock
    end
    local pattern = ({ "%m-%d", "%m/%d", "%d/%m", "%m/%d" })[M.prefs.date_style or 1]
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
--@param metrics table|nil Timing and usage for one provider request, or a live sample.
--@return string First event latency and output speed. A reported token count gives an exact
-- rate, an estimate is marked ≈, and a dash means there is not enough data.
function M.measure(metrics)
    if not metrics then return "" end
    local first = metrics.ttft and string.format("%.2f s", metrics.ttft / 1000) or "—"
    local span = metrics.generation and metrics.generation > 0 and metrics.generation
    local speed = "—"
    if span and metrics.output and metrics.output > 0 then
        speed = string.format("%.1f", metrics.output * 1000 / span)
    elseif span and metrics.estimate and metrics.estimate >= 1 then
        speed = "≈" .. string.format("%.0f", metrics.estimate * 1000 / span)
    end
    return "TTFT " .. first .. "    " .. speed .. " tok/s"
end

-- Abbreviate a token count for a narrow label.
--@param value integer Token count.
--@return string Plain below a thousand, then thousands or millions with one decimal.
local function amount(value)
    if value >= 999950 then return (string.format("%.1fM", value / 1000000):gsub("%.0M$", "M")) end
    if value >= 1000 then return (string.format("%.1fk", value / 1000):gsub("%.0k$", "k")) end
    return tostring(value)
end

-- Format the length of a task or conversation with its two largest units.
--@param ms integer Milliseconds.
--@return string Seconds, then minutes with seconds, hours with minutes, or days with hours.
local function length(ms)
    local seconds = ms // 1000
    if seconds < 60 then return t("elapsed_seconds", seconds) end
    if seconds < 3600 then return t("duration_minutes", seconds // 60, seconds % 60) end
    if seconds < 86400 then return t("duration_hours", seconds // 3600, seconds % 3600 // 60) end
    return t("duration_days", seconds // 86400, seconds % 86400 // 3600)
end

-- Count the tool steps of a conversation, caching the result per message count.
--@param view table Chat page that owns the cache.
--@param messages table Complete history.
--@return integer Number of tool calls the model has made.
local function steps(view, messages)
    local cache = view.step_cache
    if cache and cache.messages == messages and cache.count == #messages then return cache.steps end
    local total = 0
    for _, message in ipairs(messages) do total = total + #(message.tool_calls or {}) end
    view.step_cache = { messages = messages, count = #messages, steps = total }
    return total
end

-- Preserve seconds in a narrow header; the tooltip carries its complete calendar date.
--@param stamp integer|nil Time of the recorded event.
--@return string Local clock or a dash for an unavailable timestamp.
local function header_time(stamp)
    if not stamp then return "—" end
    local ok, fields = pcall(os.date, "*t", stamp)
    if not ok or not fields then return "—" end
    return appearance.clock(fields.hour * 60 + fields.min, M.prefs.clock12, fields.sec)
end

-- Fill the header columns: task time, conversation time, context, counts and totals.
--@param view table Chat page with its ten header facts, two per column.
--@param session table Attached conversation.
--@param messages table Complete history.
--@param elapsed integer|nil Running or recorded task length in milliseconds.
--@return nil No return value.
--@effect Updates captions and hints of the header fact labels.
local function facts(view, session, messages, elapsed)
    local rows = view.facts
    if not rows then return end
    local first = messages[1] and messages[1].at or session.created
    local finished = session.finished or session.updated
    local last
    for i = #messages, 1, -1 do
        if messages[i].role == "assistant" and (messages[i].content or "") ~= "" then last = messages[i].at break end
    end
    local values = {
        { t("started_at"), header_time(first), t("started_at") .. "  " .. M.date(first) },
    }
    if view.busy then
        local text = elapsed and length(elapsed) or "—"
        values[2] = { t("status_running"), text, t("status_running") .. "  " .. text }
    elseif elapsed then
        values[2] = { t("facts_duration"), length(elapsed), t("ended_at") .. "  " .. M.date(finished) }
    else
        local label = session.finished and t("ended_at") or t("updated_at")
        values[2] = { label, header_time(finished), label .. "  " .. M.date(finished) }
    end
    -- The conversation lasts from its first message to its latest activity, or to now while a task runs.
    local newest = view.busy and os.time() or math.max(finished, messages[#messages].at or 0)
    local lasted = length(math.max(0, newest - first) * 1000)
    values[3] = { t("last_reply"), header_time(last), t("last_reply") .. "  " .. M.date(last) }
    values[4] = { t("facts_span"), lasted, t("facts_span_tip", M.date(first), M.date(newest), lasted) }
    local trigger = view.compact_percent or math.floor(require("yaca.agent.compact").TRIGGER * 100 + 0.5)
    local compactions = session.compactions or 0
    values[6] = { t("facts_compactions"), tostring(compactions), compactions > 0
        and t("facts_compactions_tip", compactions) or t("facts_compactions_none", trigger) }
    local count = steps(view, messages)
    values[7] = { t("facts_steps"), tostring(count), t("facts_steps_tip", count, #messages) }
    local window, used = view.context_window, session.last_input
    if window and window > 0 and used then
        local share = math.min(999, (used * 100 + window // 2) // window)
        values[5] = { t("facts_context"), (share < 1 and used > 0 and "<1" or tostring(share)) .. "%",
            t("facts_context_tip", amount(used), amount(window), trigger) }
    else
        values[5] = { t("facts_context"), "—", t("facts_context_none") }
    end
    local usage = session.usage or {}
    local spent = (usage.input or 0) + (usage.output or 0)
    values[9] = { t("facts_tokens"), spent > 0 and amount(spent) or "—",
        t("facts_tokens_tip", amount(usage.input or 0), amount(usage.output or 0)) }
    -- The file size changes only when the conversation is saved, so it is read once per save.
    if view.xml_stamp ~= session.generation or view.xml_id ~= session.id then
        local stat = session.id and native.fs_stat(util.join(require("yaca.config").data_dir(), "CONTEXT\\" .. session.id .. ".xml"))
        view.xml_size, view.xml_stamp, view.xml_id = stat and stat.size, session.generation, session.id
    end
    values[10] = { t("facts_xml"), view.xml_size and util.format_size(view.xml_size) or "—", t("facts_xml_tip") }
    values[8] = { t("facts_messages"), tostring(#messages), t("facts_steps_tip", count, #messages) }
    for i, row in ipairs(rows) do
        native.ui_text(row.key, values[i][1])
        native.ui_text(row.value, values[i][2])
        native.ui_tip(row.key, values[i][3])
        native.ui_tip(row.value, values[i][3])
    end
end

-- Show the selected message's own records in a separate, read-only window.
--@param view table Chat view with an optional saved session. Temporary chats supply only their own message data.
--@param index integer Visible speaker index. A user's entry can have an adjacent completed reply.
--@return nil No return value.
--@effect Creates a transient owned window. No model calls or credential reads are performed.
local function details(view, index)
    local session, item = view.session, view.speakers[index]
    if not item then return end
    local dialog = kit.form(view.window, { text = t("message_info"), width = 550, height = 394,
        resize = true, min_width = 332, min_height = 255 })
    local doc = kit.create("rich", dialog)
    local close = kit.create("button", dialog, { text = t("close"), primary = true })
    local reply = item.role == "assistant" and item or view.speakers[index + 1]
    if reply and (reply.role ~= "assistant" or view.stream and view.stream.speaker == reply) then reply = nil end
    local metrics = reply and reply.metrics
    local bytes = #item.content
    for _, image in ipairs(item.images or {}) do bytes = bytes + #image.bytes end
    local rows = {
        { t("message_sender"), t(item.role == "user" and "you" or "assistant") .. "   " .. M.date(item.at) },
        { t("message_size"), util.format_size(bytes) },
    }
    local title = view.detail_title or t("trial")
    if session then
        local history = session.facts or session.messages
        title = session.title ~= "" and session.title or t("untitled")
        rows[#rows + 1] = { t("started_at"), M.date(history[1] and history[1].at or session.created) }
        rows[#rows + 1] = { t("ended_at"), M.date(session.finished) }
    end
    if reply then
        if reply ~= item then rows[#rows + 1] = { t("assistant"), M.date(reply.at) } end
        if session or reply.model then rows[#rows + 1] = { t("model_name"), reply.model or "—" } end
        if session or metrics then
            rows[#rows + 1] = { t("message_metrics"), metrics and M.measure(metrics) or "—" }
            rows[#rows + 1] = { t("message_tokens"), metrics and
                t("tokens", tostring(metrics.input or "—"), tostring(metrics.output or "—")) or "—" }
        end
        if metrics and metrics.cached then
            rows[#rows + 1] = { t("message_cache"), t("cache_share", metrics.cached, metrics.input or 0,
                metrics.input and metrics.input > 0 and (metrics.cached * 100 // metrics.input) or 0) }
        end
    end
    if session then
        rows[#rows + 1] = { t("total_tokens"), t("tokens", tostring(session.usage.input), tostring(session.usage.output)) }
        rows[#rows + 1] = { t("workspace_path"), session.workspace }
        rows[#rows + 1] = { "ID", session.hash or "—" }
    end
    native.ui_reading(doc, true)
    native.ui_rich_append(doc, title .. "\n\n", { bold = true, scale = 122 })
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
    local timing = session.metrics
    if view.busy then
        -- While a request streams, estimate its rate from the text so far. Between requests show
        -- the last one completed in this task, and nothing before the task's first output.
        local sample = view.sample
        if sample and sample.first and not sample.done then
            local span = ((native.now_ms() - sample.tick) & 0xffffffff) - sample.first
            timing = { ttft = sample.first, estimate = sample.estimate, generation = span >= 300 and span or nil }
        elseif not sample then
            timing = nil
        end
    end
    local elapsed = view.busy and view.started and ((native.now_ms() - view.started) & 0xffffffff) or session.elapsed
    local time = elapsed and t("elapsed_seconds", elapsed // 1000) or ""
    local status = view.busy and "running" or session.state or "done"
    if #messages > 0 then facts(view, session, messages, elapsed) end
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
