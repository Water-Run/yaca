--[[
Author: WaterRun
Date: 2026-12-25
File: trial.lua
Description: Independent short-lived connection chat with bounded memory, streamed text and cancellation. No agent tools, project prompt or transcript files are involved.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local config = require("yaca.config")
local catalog = require("yaca.providers.catalog")
local sched = require("yaca.sched")
local model = require("yaca.model")
local compact = require("yaca.agent.compact")
local SYSTEM = "Answer the user's question. You have no tools."
local util = require("yaca.util")
local motion = require("yaca.ui.motion")
local window = require("yaca.ui.window")
local timeline = require("yaca.ui.timeline")
local t = require("yaca.i18n").t
local M = {}

-- Suppress leading blank model paragraphs while preserving indentation on the first content line.
--@param value string Provider text or the first combined streaming fragments.
--@return string Text starting immediately after the last initial blank line.
local function body(value)
    local _, last = value:find("^%s*[\r\n]")
    return last and value:sub(last + 1) or value
end

-- Open or refocus a trial window bound to the exact selected connection.
--@param app table Frame and shared interface settings.
--@param profile table Unlocked connection selected by the user.
--@return nil No return value.
--@effect Creates a modeless, memory-only conversation. Only explicit submission contacts the model.
function M.open(app, profile)
    app.trials = app.trials or {}
    local existing = app.trials[profile]
    if existing then
        native.ui_show(existing.dialog, true)
        native.ui_focus(existing.input)
        return
    end
    local snapshot = config.connection(profile)
    local route = catalog.key(snapshot, true)
    local title = (snapshot.label or "") ~= "" and snapshot.label or snapshot.model
    local dialog = kit.create("dialog", app.root, { text = t("trial") .. "  ·  " .. title,
        width = 600, height = 492, min_width = 402, min_height = 300, resize = true })
    kit.companion(dialog, app.root)
    local view = { dialog = dialog, window = dialog, page = dialog, shown = true, side = true,
        hero = kit.create("logo", dialog), current_model = snapshot.model }
    app.trials[profile] = view
    local heading = kit.create("label", dialog, { text = snapshot.model, strong = true, end_ellipsis = true, tip = snapshot.model })
    local note = kit.create("label", dialog, { text = t("trial_note"), small = true, muted = true })
    local greeting = kit.create("label", dialog, { text = snapshot.model, heading = true,
        center = true, end_ellipsis = true, tip = snapshot.model })
    local intro = kit.create("label", dialog, { text = t("trial_note"), muted = true, center = true })
    local clear = kit.create("button", dialog, { text = t("trial_clear"), flat = true, symbol = "reset" })
    window.mount_transcript(view)
    local input = kit.create("input", dialog)
    view.input = input
    local send = kit.create("button", dialog, { text = t("send"), symbol = "send", primary = true })
    local stop = kit.create("button", dialog, { text = t("stop"), danger = true })
    local hint = kit.create("label", dialog, { muted = true, small = true, right = true, rail = true })
    view.status = kit.create("label", dialog, { muted = true, small = true, rail = true, end_ellipsis = true })
    timeline.mount(view)
    local history, pending = {}, nil
    local width, height, empty, warning

    -- Keep a compact model header above the reading area and the two input actions in one footer.
    --@param w integer Logical client width.
    --@param h integer Logical client height.
    --@return nil No return value.
    --@effect Moves the shared satellite between the welcome view and the active transcript.
    local function layout(w, h)
        width, height = w, h
        local edge = w < 500 and 12 or 16
        local span = w - edge * 2
        local input_h = math.max(54, math.min(92, h // 7))
        local footer = h - input_h - 44
        local header = w < 510 and 75 or 60
        local action = w < 500 and 86 or 104
        native.ui_frame(dialog, 0, kit.px(footer))
        if empty then
            local side = math.min(92, math.max(52, footer // 4))
            local top = math.max(4, (footer - side - 84) // 2)
            kit.place(view.hero, (w - side) // 2, top, side, side)
            kit.place(greeting, edge, top + side + 10, span, 30)
            kit.place(intro, edge, top + side + 45, span, 42)
        else
            kit.place(view.hero, edge, 7, 40, 40)
            kit.place(heading, edge + 50, 8, span - 150, 22)
            kit.place(note, edge + 50, 32, span - 50, header - 34)
            kit.place(clear, w - edge - 92, 3, 92, 28)
            kit.place(view.transcript, edge, header, span, footer - header - 8)
            kit.place(view.latest, (w - 34) // 2, footer - 46, 34, 31)
        end
        kit.place(input, edge, footer + 10, span - action - 9, input_h)
        for _, id in ipairs({ send, stop }) do kit.place(id, w - edge - action, footer + 10, action, input_h) end
        local keys = math.min(246, span - 94)
        kit.place(hint, w - edge - keys, h - 27, keys, 21)
        kit.place(view.status, edge, h - 27, warning and span or span - keys - 6, 21)
    end
    kit.reflow(dialog, layout)

    -- Check ownership after a reload without transferring private history to a new endpoint.
    --@param none Captures the opening profile, route and live application list.
    --@return boolean True only while the original connection is still available.
    local function current()
        if not view.shown or view.expired then return false end
        for _, row in ipairs(app.profiles or {}) do
            if row == profile then return catalog.key(row, true) == route end
        end
        return false
    end

    -- Update this independent window when input, animation or connection settings change.
    --@param none Uses the owning application's current preferences.
    --@return nil No return value.
    --@effect Updates the keyboard hint and satellite, disabling stale routes while preserving the draft.
    function view.refresh()
        if not current() then
            view.expired = true
            native.ui_enable(send, false)
            native.ui_text(note, t("trial_expired"))
            native.ui_text(intro, t("trial_expired"))
            native.ui_tip(input, t("trial_expired"))
            if not pending then native.ui_text(view.status, t("trial_expired")) end
        end
        local reverse = app.settings.reverse
        native.ui_reverse(input, reverse)
        native.ui_text(hint, t("input_hint", reverse and "Shift+Enter" or "Enter", t("send"),
            reverse and "Enter" or "Shift+Enter"))
        local reduced = not app.settings.animate or app.settings.high_contrast
        if view.reduced ~= reduced then
            view.reduced = reduced
            motion.stop(view)
            motion.set(view, motion.quiet(view))
        end
    end

    -- Update presentation without replacing the current draft or the message selection.
    --@param label string Localized status.
    --@param problem boolean|nil True for an error or an incomplete answer.
    --@return nil No return value.
    --@effect Switches between the empty view and transcript, updates actions and gives warnings the full footer.
    local function show(label, problem)
        if view.expired and not pending then label, problem = t("trial_expired"), true end
        view.active = pending ~= nil
        local blank = #view.speakers == 0
        if empty ~= blank or warning ~= (problem == true) then
            empty, warning = blank, problem == true
            native.ui_layout(dialog, layout, width, height)
            for _, id in ipairs({ heading, note, clear, view.transcript }) do native.ui_show(id, not empty) end
            native.ui_show(greeting, empty)
            native.ui_show(intro, empty)
            native.ui_show(hint, not warning)
        end
        native.ui_text(view.status, label)
        native.ui_tip(view.status, label)
        native.ui_flag(view.status, warning and 1 or 0)
        native.ui_enable(clear, not pending)
        native.ui_show(send, not pending)
        native.ui_show(stop, pending ~= nil)
        motion.set(view, motion.quiet(view))
    end

    -- Retire the active request before accepting late worker notifications.
    --@param event table|nil Local stop click, or nil on close.
    --@return nil No return value.
    --@effect Cancels only the private HTTP stream and discards its unfinished exchange.
    local function cancel(event)
        local request = pending
        pending = nil
        if request and request.id then native.http_cancel(request.id) end
        if event and request then
            window.notice(view, t("status_stopped"))
            show(t("status_stopped"))
            native.ui_focus(input)
        elseif view.stream then
            if view.stream.cancel then view.stream.cancel() end
            view.stream = nil
        end
    end
    -- Release a temporary conversation and all text when its owner closes or is edited.
    --@param event table|nil Close event or explicit cleanup.
    --@return nil No return value.
    --@effect Stops this stream and releases the native dialog and its animation.
    function view.close(event)
        if not view.shown then return end
        view.shown = false
        app.trials[profile] = nil
        cancel()
        motion.stop(view)
        history = {}
        kit.destroy(dialog)
    end
    -- Submit the current draft with recent complete exchanges from this window only.
    --@param event table Send click or Enter.
    --@return nil No return value.
    --@effect Starts one cancellable request using the private connection and updates the transcript.
    local function submit(event)
        if pending or not view.shown then return end
        if not current() then
            view.refresh()
            show(t("trial_expired"), true)
            return
        end
        local question = util.trim(util.lf(native.ui_text(input)))
        if question == "" then return end
        local messages = { table.unpack(history) }
        messages[#messages + 1] = { role = "user", content = question }
        local free = compact.text_space(snapshot.context_window, SYSTEM, messages)
        while free < 512 and #messages > 1 do
            table.remove(messages, 1)
            table.remove(messages, 1)
            free = compact.text_space(snapshot.context_window, SYSTEM, messages)
        end
        if free == 0 then show(t("question_too_long"), true) return end
        if not require("yaca.ui.keys").ready(dialog, snapshot, submit) then return end
        local options = compact.fit(config.model(snapshot), free)
        local request = { prefix = "" }
        pending = request
        native.ui_text(input, "")
        view.detached = false
        native.ui_show(view.latest, false)
        native.ui_chat(view.transcript, "tail")
        window.user_message(view, question)
        show(t("btw_wait"))
        native.ui_focus(input)
        -- Link the network worker to this request's cancellation scope.
        --@param id integer Native HTTP worker number.
        --@return nil No return value.
        --@effect Sets the worker id.
        local function started(id) request.id = id end
        -- Receive answer text only, ignoring provider reasoning and all tool instructions.
        --@param delta table Parsed provider event.
        --@return nil No return value.
        --@effect Defers the speaker until visible text arrives and batches updates like the main chat.
        local function receive(delta)
            if pending ~= request or delta.type ~= "text" or delta.text == "" then return end
            local text = delta.text
            if not view.stream then
                text = body(request.prefix .. text)
                if not text:find("%S") then request.prefix = text return end
                request.prefix = nil
                show(t("btw_streaming"))
            end
            window.stream_delta(view, "text", text)
        end
        -- Retire a failed exchange while leaving the window available for another request.
        --@param reason string Safe transport or protocol diagnostic.
        --@return nil No return value.
        --@effect Clears the running indicator and keeps the unfinished response out of history.
        local function fail(reason)
            if pending ~= request then return end
            pending = nil
            window.notice(view, reason, true)
            show(t("status_error"), true)
        end
        -- Complete one model call and retain only a bounded set of complete pairs.
        --@param none Uses this window's snapshot and the user-initiated request.
        --@return nil No return value.
        --@effect Contacts the chosen endpoint without tool definitions and streams answer text.
        local function run()
            local reply, err = model.complete(options, SYSTEM,
                messages, {}, { on_start = started, on_event = receive })
            if request ~= pending then return end
            if not reply then fail(err or t("btw_empty")) return end
            if #(reply.tool_calls or {}) > 0 then fail(t("btw_no_tools")) return end
            local answer = body(reply.text or "")
            if answer:find("%S") then window.end_reply(view, answer, reply)
            elseif reply.stop_reason ~= "max_tokens" then fail(t("btw_empty")) return end
            pending = nil
            if reply.stop_reason == "max_tokens" then
                window.notice(view, t("max_tokens"))
                show(t("status_truncated"), true)
                return
            end
            messages[#messages + 1] = { role = "assistant", content = reply.text }
            while #messages > 16 or (#messages > 0 and compact.estimate(messages) > snapshot.context_window // 2) do
                table.remove(messages, 1)
                table.remove(messages, 1)
            end
            history = messages
            show(t("status_done"))
        end
        sched.spawn(run, fail)
    end
    -- Forget previous local messages without closing the selected connection.
    --@param event table Clear click.
    --@return nil No return value.
    --@effect Clears only this temporary transcript.
    kit.on(clear, "click", function(event)
        if pending then return end
        history = {}
        window.truncate(view, 0)
        timeline.sync(view)
        view.detached = false
        native.ui_show(view.latest, false)
        show(t("ready"))
        native.ui_focus(input)
    end)
    kit.on(dialog, "close", view.close)
    -- Escape stops this reply first so the local transcript remains available to read.
    --@param event table Dialog cancellation.
    --@return nil No return value.
    --@effect Stops the private request or closes the idle window.
    kit.on(dialog, "cancel", function(event)
        if pending then cancel(event) else view.close() end
    end)
    kit.on(input, "submit", submit)
    kit.on(send, "click", submit)
    kit.on(stop, "click", cancel)
    view.refresh()
    show(t("ready"))
    native.ui_show(dialog, true)
    native.ui_focus(input)
end

return M
