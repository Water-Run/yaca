--[[
Author: WaterRun
Date: 2026-12-12
File: question.lua
Description: Modeless /btw window. It owns an independent editor, answer surface, clipboard command and cancellation state for the current conversation.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local window = require("yaca.ui.window")
local btw = require("yaca.agent.btw")
local util = require("yaca.util")
local t = require("yaca.i18n").t

local M = {}

-- Close the side window, retiring its callbacks before control ids can be reused.
--@param app table Main controller with an optional question view.
--@return nil No return value.
--@effect Cancels any pending side request and destroys the owned window.
function M.close(app)
    local view = app.question
    if not view then return end
    app.question = nil
    btw.cancel(view)
    kit.destroy(view.dialog)
end

-- Update the side window for an active or completed request.
--@param view table Question controls.
--@param active boolean True while waiting for a side reply.
--@param status string Localized state shown above the answer.
--@return nil No return value.
--@effect Adjusts button states and keyboard focus in the side window only.
local function update(view, active, status)
    native.ui_text(view.status, status)
    native.ui_text(view.send, t(active and "stop" or "btw_ask"))
    native.ui_enable(view.input, not active)
    native.ui_enable(view.copy, view.answer ~= nil and not active)
end

-- Submit one side question from its own editor.
--@param app table Application with the current conversation and configuration.
--@param view table Side question view, including its independent request slot.
--@return nil No return value.
--@effect Starts a single completion, streams and renders the answer or reports a failure.
local function ask(app, view)
    local text = util.trim(util.lf(native.ui_text(view.input)))
    if text == "" or view.request then return end
    local partial = app.window.stream and table.concat(app.window.stream.text) or nil
    view.answer = nil
    window.truncate(view, 0)
    update(view, true, t("btw_wait"))
    native.ui_focus(view.send)
    -- Append one visible delta without touching the primary transcript.
    --@param fragment string UTF-8 response text.
    --@return nil No return value.
    --@effect Updates the side window's RichEdit control.
    local function delta(fragment)
        window.append(view, util.lf(fragment))
    end
    -- Replace the raw text with readable Markdown or a localized error.
    --@param answer string|nil Final reply, available for copying.
    --@param err string|nil Failure description or internal notice key.
    --@param truncated boolean True when the output limit was reached.
    --@return nil No return value.
    --@effect Clears the temporary output and enables the editor and available actions.
    local function finish(answer, err, truncated)
        window.truncate(view, 0)
        view.answer = answer
        if answer then window.append_markdown(view, answer)
        else window.notice(view, t("error", t(err or "btw_empty")), true) end
        update(view, false, t(truncated and "max_tokens" or answer and "btw_done" or "btw_answer"))
    end
    btw.ask(view, app.settings, app.session.messages, partial, text, delta, finish)
end

-- Build an owned, nonmodal window without disabling the main task.
--@param app table Controller supplying settings and the current conversation.
--@return table Side view, initially idle.
--@effect Creates the controls, their handlers and an independent focus scope.
local function create(app)
    local dialog = kit.create("dialog", app.window.window, { text = t("btw_title"), width = 560, height = 440 })
    local view = { dialog = dialog }
    kit.companion(dialog, app.window.window)
    local heading = kit.create("label", dialog, { text = t("btw_title"), heading = true })
    local note = kit.create("label", dialog, { text = t("btw_desc"), small = true, muted = true })
    local label = kit.create("label", dialog, { text = t("btw_label"), small = true })
    view.input = kit.create("input", dialog)
    view.status = kit.create("label", dialog, { small = true, muted = true })
    view.transcript = kit.create("rich", dialog)
    view.copy = kit.create("button", dialog, { text = t("copy"), symbol = "copy" })
    view.close = kit.create("button", dialog, { text = t("close") })
    view.send = kit.create("button", dialog, { primary = true })
    kit.place(heading, 16, 12, 528, 32)
    kit.place(note, 16, 48, 528, 32)
    kit.place(label, 16, 80, 528, 18)
    kit.place(view.input, 16, 100, 528, 64)
    kit.place(view.status, 16, 180, 528, 18)
    kit.place(view.transcript, 16, 200, 528, 176)
    native.ui_frame(dialog, 0, kit.px(380))
    kit.place(view.copy, 16, 392, 152, 36)
    kit.place(view.close, 304, 392, 112, 36)
    kit.place(view.send, 432, 392, 112, 36)
    -- Close only the side question on Esc, Close or the title bar close action.
    --@param event table Native action notification.
    --@return nil No return value.
    --@effect Detaches the private request and destroys the side view.
    local function close(event) M.close(app) end
    -- The primary button cancels the current question or sends a new one.
    --@param event table Native submit, OK or button notification.
    --@return nil No return value.
    --@effect Updates only the side view and its HTTP request.
    local function submit(event)
        if view.request then
            if event.type == "submit" then return end
            btw.cancel(view)
            update(view, false, t("stopped"))
            native.ui_focus(view.input)
        else
            ask(app, view)
        end
    end
    kit.on(dialog, "cancel", close)
    kit.on(dialog, "close", close)
    kit.on(dialog, "ok", submit)
    kit.on(view.close, "click", close)
    kit.on(view.send, "click", submit)
    kit.on(view.input, "submit", submit)
    -- Copy the original side answer, never the main conversation.
    --@param event table Button notification.
    --@return nil No return value.
    --@effect Writes Unicode text to the Windows clipboard and displays the outcome.
    kit.on(view.copy, "click", function(event)
        if not view.answer then return end
        local copied = native.ui_copy(dialog, (util.lf(view.answer):gsub("\n", "\r\n")))
        native.ui_text(view.status, t(copied and "copied" or "copy_failed"))
    end)
    update(view, false, t("btw_answer"))
    return view
end

-- Show or reuse the nonmodal question window and optionally send an inline /btw question.
--@param app table Main controller.
--@param text string Optional question text; an empty string opens the input for editing.
--@return boolean True when the command was handled; false preserves an unsent concurrent question.
--@effect Activates the window and may start an independent HTTP request.
function M.open(app, text)
    local view = app.question or create(app)
    app.question = view
    native.ui_show(view.dialog, true)
    if view.request then
        if text ~= "" then native.ui_text(view.status, t("btw_busy")) end
        return text == ""
    end
    if text ~= "" then
        native.ui_text(view.input, (util.lf(text):gsub("\n", "\r\n")))
        ask(app, view)
    else
        native.ui_focus(view.input)
    end
    return true
end

return M
