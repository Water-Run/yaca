--[[
Author: WaterRun
Date: 2026-12-15
File: trial.lua
Description: Independent short-lived connection chat with bounded memory, streamed text and cancellation. No agent tools, project prompt or transcript files are involved.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local config = require("yaca.config")
local sched = require("yaca.sched")
local model = require("yaca.model")
local compact = require("yaca.agent.compact")
local SYSTEM = "Answer the user's question. You have no tools."
local util = require("yaca.util")
local motion = require("yaca.ui.motion")
local t = require("yaca.i18n").t
local M = {}

-- Open or refocus a trial window bound to the exact selected connection.
--@param app table Frame and shared interface settings.
--@param profile table Unlocked connection selected by the user.
--@return nil No return value.
--@effect Creates a modeless, memory-only conversation. Only pressing Send can contact the model.
function M.open(app, profile)
    app.trials = app.trials or {}
    local existing = app.trials[profile]
    if existing then
        native.ui_show(existing.dialog, true)
        native.ui_focus(existing.input)
        return
    end
    local snapshot = config.connection(profile)
    local title = (snapshot.label or "") ~= "" and snapshot.label or snapshot.model
    local dialog = kit.create("dialog", app.root, { text = t("trial") .. "  ·  " .. title,
        width = 600, height = 492, min_width = 402, min_height = 300, resize = true })
    kit.companion(dialog, app.root)
    local view = { dialog = dialog, shown = true, hero = kit.create("logo", dialog), side = true,
        reduced = not app.settings.animate or app.settings.high_contrast }
    app.trials[profile] = view
    local note = kit.create("label", dialog, { text = t("trial_note"), muted = true, small = true })
    local text = kit.create("rich", dialog, { chat = true })
    local input = kit.create("input", dialog)
    view.input = input
    local send = kit.create("button", dialog, { text = t("send"), primary = true })
    local stop = kit.create("button", dialog, { text = t("stop"), danger = true })
    local clear = kit.create("button", dialog, { text = t("trial_clear") })
    local status = kit.create("label", dialog, { muted = true, small = true, end_ellipsis = true })
    local history, pending = {}, nil
    -- Resize the temporary window without changing the owner's page layout.
    --@param w integer Client width in logical pixels.
    --@param h integer Client height in logical pixels.
    --@return nil No return value.
    --@effect Places the transcript, local composer, status and actions.
    kit.reflow(dialog, function(w, h)
        kit.place(view.hero, 12, 7, 44, 44)
        kit.place(note, 66, 11, w - 78, 40)
        kit.place(text, 12, 58, w - 24, h - 187)
        kit.place(input, 12, h - 120, w - 24, 65)
        kit.place(clear, 12, h - 43, 87, 32)
        kit.place(status, 108, h - 37, w - 236, 24)
        for _, button in ipairs({ send, stop }) do kit.place(button, w - 116, h - 43, 104, 32) end
    end)
    -- Update only this dialog's actions, progress and keyboard focus.
    --@param label string Explanation of the current phase.
    --@return nil No return value.
    --@effect Changes enabled and visible controls and the satellite's expression.
    local function show(label)
        view.active = pending ~= nil
        native.ui_text(status, label)
        native.ui_tip(status, label)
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
        if request and request.timer then request.timer() end
        if request and request.id then native.http_cancel(request.id) end
        if event then show(t("stopped")) end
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
        if pending then return end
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
        if free == 0 then show(t("question_too_long")) return end
        if not require("yaca.ui.keys").ready(dialog, snapshot, submit) then return end
        local options = compact.fit(config.model(snapshot), free)
        local request = { parts = {} }
        pending = request
        native.ui_text(input, "")
        native.ui_rich_append(text, t("you") .. "\n", { bold = true })
        native.ui_rich_append(text, question .. "\n\nyaca\n", {})
        show(t("thinking"))
        -- Publish all currently available deltas in a single UI update.
        --@param none Uses the active request's UTF-8 fragments.
        --@return nil No return value.
        --@effect Appends visible text without touching any persistent conversation.
        local function flush()
            request.timer = nil
            if request ~= pending or #request.parts == 0 then return end
            native.ui_rich_append(text, util.lf(table.concat(request.parts)), {})
            request.parts, request.printed = {}, true
            motion.set(view, "speaking")
        end
        -- Link the network worker to this request's cancellation scope.
        --@param id integer Native HTTP worker number.
        --@return nil No return value.
        --@effect Sets the worker id.
        local function started(id) request.id = id end
        -- Receive answer text only, ignoring provider reasoning and all tool instructions.
        --@param delta table Parsed provider event.
        --@return nil No return value.
        --@effect Arms one deferred flush when bytes arrive.
        local function receive(delta)
            if pending ~= request or delta.type ~= "text" then return end
            request.parts[#request.parts + 1] = delta.text
            if not request.timer then request.timer = sched.after(44, flush) end
        end
        -- Retire a failed exchange while leaving the window available for another request.
        --@param reason string Safe transport or protocol diagnostic.
        --@return nil No return value.
        --@effect Clears the running indicator and keeps the unfinished response out of history.
        local function fail(reason)
            if pending ~= request then return end
            if request.timer then request.timer() end
            flush()
            pending = nil
            native.ui_rich_append(text, "\n" .. reason .. "\n\n", {})
            show(t("status_error"))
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
            if request.timer then request.timer() end
            flush()
            if not request.printed then native.ui_rich_append(text, reply.text, {}) end
            if reply.stop_reason == "max_tokens" then
                native.ui_rich_append(text, "\n" .. t("max_tokens") .. "\n\n", {})
                pending = nil
                show(t("status_truncated"))
                return
            end
            native.ui_rich_append(text, " \n\n", {})
            pending = nil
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
        native.ui_rich_truncate(text, 0)
        show(title)
    end)
    kit.on(dialog, "close", view.close)
    kit.on(dialog, "cancel", view.close)
    kit.on(input, "submit", submit)
    kit.on(send, "click", submit)
    kit.on(stop, "click", cancel)
    native.ui_show(dialog, true)
    show(title)
    native.ui_focus(input)
end

return M
