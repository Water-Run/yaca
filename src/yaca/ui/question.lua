--[[
Author: WaterRun
Date: 2026-12-30
File: question.lua
Description: Resizable side questions with independent cancellation, a bounded in-memory answer history and a separate draft. Only recent main-chat context accompanies each question.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local window = require("yaca.ui.window")
local motion = require("yaca.ui.motion")
local markdown = require("yaca.ui.markdown")
local ink = require("yaca.ui.ink")
local btw = require("yaca.agent.btw")
local config = require("yaca.config")
local keys = require("yaca.ui.keys")
local sched = require("yaca.sched")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = {}

-- Change visibility with the owning chat. A hidden request continues without a running logo.
--@param app table Chat controller associated with the companion.
--@param shown boolean True only when the chat is selected and the application is visible.
--@return nil No return value.
--@effect Changes companion visibility and pauses or resumes its own animation.
function M.visible(app, shown)
    local view = app.question
    if not view then return end
    view.shown, view.reduced = shown, app.window.reduced
    if shown then
        local name = app.session.title ~= "" and app.session.title or t("new")
        native.ui_text(view.heading, name)
        native.ui_tip(view.heading, name)
        native.ui_reverse(view.input, app.settings.reverse)
        native.ui_text(view.hint, t("btw_keys", app.settings.reverse and "Shift+Enter" or "Enter",
            app.settings.reverse and "Enter" or "Shift+Enter"))
        if #view.records == 0 then native.ui_text(view.model, app.settings.model) end
    end
    native.ui_show(view.dialog, shown)
    if shown then motion.set(view, motion.quiet(view))
    else motion.stop(view) end
end

-- Cancel pending partial text updates before replacing the displayed answer.
--@param view table Side window state.
--@return nil No return value.
--@effect Disarms the short update timer and drops pending fragments.
local function clear_stream(view)
    if view.flush then view.flush() end
    view.flush, view.fragments = nil, {}
end

-- Release the private record list and retire network callbacks before handle reuse.
--@param app table Chat controller holding the optional companion window.
--@return nil No return value.
--@effect Cancels just this question and destroys its native controls.
function M.close(app)
    local view = app.question
    if not view then return end
    app.question = nil
    btw.cancel(view)
    clear_stream(view)
    motion.stop(view)
    view.records = {}
    kit.destroy(view.dialog)
end

-- Normalize only the visible summary. The original multi-line prompt stays available for reuse.
--@param question string Body of one submitted question.
--@return string Single-line excerpt with a visible continuation marker when clipped.
local function summary(question)
    local text, more = util.truncate(question, 560)
    return text:gsub("%s+", " ") .. (more and "…" or "")
end

-- Keep the draft and navigation separate from the request currently being displayed.
--@param view table Companion with an input area and temporary history.
--@return nil No return value.
--@effect Refreshes action availability after typing, navigation or network completion.
local function buttons(view)
    local entry = view.records[view.index]
    local draft = util.trim(native.ui_text(view.input)) ~= ""
    local active = view.active
    native.ui_enable(view.send, not active and draft)
    native.ui_enable(view.copy, not active and entry ~= nil and entry.answer ~= nil)
    native.ui_enable(view.reuse, not active and not draft and entry ~= nil)
    kit.enable(view.previous, not active and view.index > 1, view.input)
    kit.enable(view.following, not active and view.index < #view.records, view.input)
    for _, id in ipairs(view.examples) do native.ui_enable(id, not draft) end
end

-- Place the selected question above the answer, leaving the user's next draft untouched.
--@param view table Companion with its own selected index and bounded history.
--@param status string Localized status of this record.
--@return nil No return value.
--@effect Updates the model, question summary and control states for only this window.
local function update(view, status)
    local entry = view.records[view.index]
    local any = entry ~= nil
    local pending = view.active
    native.ui_text(view.status, status)
    native.ui_tip(view.status, status)
    native.ui_flag(view.status, entry and entry.error and 1 or 0)
    native.ui_show(view.send, not pending)
    native.ui_show(view.stop, pending)
    native.ui_text(view.model, any and entry.model or view.connection)
    native.ui_text(view.count, any and (view.index .. " / " .. #view.records) or "")
    native.ui_text(view.prompt, any and summary(entry.question) or "")
    if entry then native.ui_tip(view.prompt, summary(entry.question)) end
    for _, id in ipairs({ view.previous, view.following, view.count, view.copy, view.reuse, view.transcript,
        view.prompt, view.status }) do
        native.ui_show(id, any)
    end
    for _, id in ipairs(view.examples) do native.ui_show(id, not any) end
    native.ui_show(view.empty, not any)
    native.ui_show(view.greeting, not any)
    buttons(view)
    motion.set(view, motion.quiet(view))
end

-- Show a completed record or a recoverable failure without resubmitting any question.
--@param view table Independent question display.
--@param index integer Existing record selected by number.
--@param keep boolean|nil Retain the selection and viewport when replacing streamed text.
--@return nil No return value.
--@effect Replaces only this window's answer and status. Cached formatting is bound to one record.
local function display(view, index, keep)
    local entry = view.records[index]
    if not entry or view.active then return end
    view.index = index
    native.ui_reading(view.transcript, true)
    window.truncate(view, 0)
    if entry.answer then
        if not entry.runs then entry.runs = markdown.render(util.lf(entry.answer)) end
        window.append_runs(view, entry.runs)
    elseif entry.error then
        window.append(view, entry.error, { color = ink.red })
    end
    if keep and not entry.error then native.ui_reading(view.transcript, false)
    else native.ui_reading(view.transcript, false, 0) end
    update(view, entry.status)
end

-- Stop only the side request and retain any partial output for the current window.
--@param view table Companion with an outstanding request.
--@return nil No return value.
--@effect Disarms late network and display callbacks, retaining any unsent replacement draft.
local function stop(view)
    if not view.active then return end
    btw.cancel(view)
    clear_stream(view)
    local entry = view.records[view.index]
    view.active = false
    entry.status = t("stopped")
    entry.answer = table.concat(entry.parts)
    entry.parts = nil
    if entry.answer == "" then entry.answer = nil end
    display(view, view.index, true)
    native.ui_focus(view.input)
end

-- Submit a question, using an independent provider request and a snapshot of the primary conversation only.
--@param app table Owning conversation.
--@param view table Active side window.
--@param supplied string|nil Inline command argument. A separate draft in the side window is never replaced.
--@return boolean True once this question has been accepted for dispatch.
--@effect Streams into the local answer surface. No question history is appended to the parent session.
local function ask(app, view, supplied)
    local text = util.trim(util.lf(supplied or native.ui_text(view.input)))
    if text == "" or view.active or app.question ~= view then return false end
    local missing = config.missing(app.settings)
    if not missing and btw.space(app.settings, text) == 0 then missing = "question_too_long" end
    if missing then
        native.ui_text(view.status, t(missing))
        native.ui_show(view.status, true)
        native.ui_flag(view.status, 1)
        return false
    end
    -- Retry a still-current typed question only after an explicit unlock.
    --@param none Captures the initiating input and companion identity.
    --@return nil No return value.
    --@effect Ignores a replaced draft or a closed companion.
    local function unlocked()
        if app.question == view and view.shown and not supplied and util.trim(util.lf(native.ui_text(view.input))) == text then
            ask(app, view)
        end
    end
    if not keys.ready(view.dialog, app.settings, unlocked) then return false end
    local partial = app.window.stream and table.concat(app.window.stream.text) or nil
    local entry = { question = text, model = app.settings.model, parts = {} }
    if #view.records == 8 then table.remove(view.records, 1) end
    view.records[#view.records + 1] = entry
    view.index, view.active = #view.records, true
    clear_stream(view)
    if not supplied then native.ui_text(view.input, "") end
    window.truncate(view, 0)
    native.ui_rich_top(view.transcript)
    update(view, t("btw_wait"))
    native.ui_focus(view.input)
    -- Consolidate small token events without resetting a reader's selection on each token.
    --@param none Uses this request's fragment buffer.
    --@return nil No return value.
    --@effect Appends to the active RichEdit at most once per frame interval.
    local function flush()
        view.flush = nil
        if app.question ~= view or not view.active or view.records[view.index] ~= entry then return end
        native.ui_reading(view.transcript, true)
        window.append(view, util.lf(table.concat(view.fragments)))
        native.ui_reading(view.transcript, false)
        view.fragments = {}
        motion.set(view, "speaking")
    end
    -- Never forward partial text to the main answer or to the next side request.
    --@param fragment string Decoded UTF-8 provider delta.
    --@return nil No return value.
    --@effect Buffers only the current record's answer and schedules one repaint.
    local function delta(fragment)
        if #entry.parts == 0 then
            native.ui_text(view.status, t("btw_streaming"))
            native.ui_tip(view.status, t("btw_streaming"))
        end
        entry.parts[#entry.parts + 1] = fragment
        view.fragments[#view.fragments + 1] = fragment
        if not view.flush then view.flush = sched.after(44, flush) end
    end
    -- Render one final Markdown answer or retain a local retryable error.
    --@param answer string|nil Completed provider text, if available.
    --@param err string|nil Localized error key or provider failure description.
    --@param truncated boolean True when the provider reached the output limit.
    --@return nil No return value.
    --@effect Ends this request without moving focus out of another chat or overwriting a newer draft.
    local function finish(answer, err, truncated)
        if app.question ~= view or view.records[view.index] ~= entry then return end
        clear_stream(view)
        view.active, entry.parts = false, nil
        entry.answer = answer
        if not answer then entry.error = t("error", require("yaca.failure").explain(t(err or "btw_empty"))) end
        entry.status = t(truncated and "max_tokens" or answer and "btw_done" or "btw_failed")
        display(view, view.index, true)
        if answer then require("yaca.sound").play("answer") end
    end
    return btw.ask(view, app.settings, app.session.messages, partial, text, delta, finish)
end

-- Build a modeless reader with a fixed input area, resizable answer page and local history controls.
--@param app table Chat supplying the live connection, draft and recent context.
--@return table Companion independent of the main transcript.
--@effect Installs controls and keyboard handlers, without starting any model request.
local function create(app)
    local dialog = kit.create("dialog", app.window.window, { text = t("btw_title", app.settings.prefix),
        width = 662, height = 516, min_width = 448, min_height = 370, resize = true })
    kit.companion(dialog, app.window.window)
    local view = { dialog = dialog, index = 0, records = {}, examples = {}, connection = app.settings.model,
        active = false, side = true }
    view.hero = kit.create("logo", dialog)
    view.heading = kit.create("label", dialog, { strong = true, end_ellipsis = true })
    view.model = kit.create("label", dialog, { muted = true, small = true, right = true, end_ellipsis = true })
    local note = kit.create("label", dialog, { text = t("btw_desc"), small = true, muted = true, end_ellipsis = true, tip = t("btw_desc") })
    view.prompt = kit.create("label", dialog, { heading = true, end_ellipsis = true })
    view.previous = kit.create("button", dialog, { text = t("btw_previous"), symbol = "prev", tab = 3 })
    view.count = kit.create("label", dialog, { small = true, muted = true, center = true })
    view.following = kit.create("button", dialog, { text = t("btw_next"), symbol = "next", tab = 3 })
    view.transcript = kit.create("rich", dialog, { chat = true })
    view.empty = kit.create("label", dialog, { text = t("btw_intro"), muted = true, center = true })
    view.greeting = kit.create("label", dialog, { text = t("btw_start"), heading = true, center = true })
    view.status = kit.create("label", dialog, { small = true, muted = true, end_ellipsis = true })
    view.reuse = kit.create("button", dialog, { text = t("btw_reuse"), flat = true, symbol = "reset" })
    view.copy = kit.create("button", dialog, { text = t("copy"), flat = true, symbol = "copy" })
    view.input = kit.create("input", dialog, { tip = t("btw_input") })
    view.send = kit.create("button", dialog, { primary = true, text = t("btw_ask"), tip = t("btw_send_tip") })
    view.stop = kit.create("button", dialog, { danger = true, text = t("stop"), tip = t("btw_stop_tip") })
    view.hint = kit.create("label", dialog, { small = true, rail = true, muted = true, end_ellipsis = true })
    local prompts = #app.session.messages > 0 and { "btw_explain", "btw_check" } or { "btw_access", "btw_log" }
    for index, key in ipairs(prompts) do
        local button = kit.create("button", dialog, { text = t(key), left = true, symbol = index == 1 and "chat" or "search",
            tile = true, tip = t("btw_example") })
        view.examples[index] = button
        -- Insert a sample as an editable draft without making an implicit request or overwriting typed text.
        --@param event table Sample command activation.
        --@return nil No return value.
        --@effect Prefills and focuses only the companion's editor.
        kit.on(button, "click", function(event)
            if util.trim(native.ui_text(view.input)) ~= "" then return end
            native.ui_text(view.input, t(key .. "_text"))
            buttons(view)
            native.ui_focus(view.input)
        end)
    end
    -- Pin the footer and resize only the available answer surface, never positioning controls outside the window.
    --@param w integer Logical width of the client area.
    --@param h integer Logical height of the client area.
    --@return nil No return value.
    --@effect Places controls using the current DPI and allocates compact widths when necessary.
    kit.reflow(dialog, function(w, h)
        local edge = w < 510 and 13 or 18
        local span = w - 2 * edge
        local input_h = math.max(58, math.min(106, h // 7))
        local footer = h - input_h - 49
        local actions = footer - 39
        local model_width = math.min(209, span // 3)
        local action_width = math.min(132, (span - 146) // 2)
        local send_width = w < 540 and 86 or 106
        native.ui_frame(dialog, 0, kit.px(footer))
        kit.place(view.hero, edge, 10, 46, 46)
        kit.place(view.heading, edge + 57, 11, span - 67 - model_width, 22)
        kit.place(view.model, w - edge - model_width, 12, model_width, 22)
        kit.place(note, edge + 57, 36, span - 57, 22)
        kit.place(view.prompt, edge, 70, span - 125, 28)
        kit.place(view.previous, w - edge - 117, 68, 30, 30)
        kit.place(view.count, w - edge - 85, 73, 53, 22)
        kit.place(view.following, w - edge - 30, 68, 30, 30)
        kit.place(view.transcript, edge, 108, span, actions - 114)
        local middle = 102 + math.max(0, (footer - 204) // 2)
        kit.place(view.greeting, edge, middle - 36, span, 30)
        kit.place(view.empty, edge, middle, span, 26)
        local cell = math.min(243, (span - 10) // 2)
        kit.place(view.examples[1], w // 2 - cell - 5, middle + 34, cell, 37)
        kit.place(view.examples[2], w // 2 + 5, middle + 34, cell, 37)
        kit.place(view.status, edge, actions + 5, span - 2 * action_width - 12, 23)
        kit.place(view.reuse, w - edge - 2 * action_width - 5, actions, action_width, 31)
        kit.place(view.copy, w - edge - action_width, actions, action_width, 31)
        kit.place(view.input, edge, footer + 12, span - send_width - 10, input_h)
        kit.place(view.send, w - edge - send_width, footer + 12, send_width, input_h)
        kit.place(view.stop, w - edge - send_width, footer + 12, send_width, input_h)
        kit.place(view.hint, edge, h - 29, span, 21)
    end)
    -- Retire the companion without sending a draft or redirecting focus away from another tab.
    --@param event table Window close or Escape event.
    --@return nil No return value.
    --@effect Escape stops an active request first. Closing an idle window returns focus to the parent editor.
    local function close(event)
        if view.active and event.type == "cancel" then stop(view) return end
        M.close(app)
        if app.tab.selected and not app.closed then native.ui_focus(app.window.input) end
    end
    -- Submit an explicit question. Repeated Enter presses never cancel or resubmit an in-flight request.
    --@param event table Keyboard submission or button event.
    --@return nil No return value.
    --@effect Changes only this companion's draft and active request.
    local function submit(event)
        if event.id == view.stop then stop(view)
        elseif not view.active then ask(app, view) end
    end
    kit.on(dialog, "close", close)
    kit.on(dialog, "cancel", close)
    kit.on(view.send, "click", submit)
    kit.on(view.stop, "click", submit)
    kit.on(view.input, "submit", submit)
    -- Preserve a draft prepared while the previous question is still being answered.
    --@param event table Editor change notification.
    --@return nil No return value.
    --@effect Refreshes only the available actions.
    kit.on(view.input, "change", function(event) buttons(view) end)
    -- Move through the local answers without changing the draft or invoking the provider.
    --@param event table Previous or next button press.
    --@return nil No return value.
    --@effect Restores just one stored answer, including its original status.
    local function browse(event)
        display(view, view.index + (event.id == view.previous and -1 or 1))
    end
    kit.on(view.previous, "click", browse)
    kit.on(view.following, "click", browse)
    -- Edit a previous question without silently sending it again.
    --@param event table Explicit reuse command.
    --@return nil No return value.
    --@effect Copies the question only into an empty editor.
    kit.on(view.reuse, "click", function(event)
        local entry = view.records[view.index]
        if not entry or view.active or util.trim(native.ui_text(view.input)) ~= "" then return end
        native.ui_text(view.input, (entry.question:gsub("\n", "\r\n")))
        buttons(view)
        native.ui_focus(view.input)
    end)
    -- Copy the selected record's original plain source, never the parent transcript.
    --@param event table Copy-reply activation.
    --@return nil No return value.
    --@effect Updates the clipboard and shows a local success or failure message.
    kit.on(view.copy, "click", function(event)
        local entry = view.records[view.index]
        if not entry or not entry.answer or view.active then return end
        local copied = native.ui_copy(dialog, (util.lf(entry.answer):gsub("\n", "\r\n")))
        native.ui_text(view.status, t(copied and "answer_copied" or "copy_failed"))
    end)
    update(view, t("btw_ready"))
    return view
end

-- Present a new question or reuse one modeless companion belonging to the selected conversation.
--@param app table Main chat controller.
--@param text string Optional inline command body. Empty text opens the editor.
--@return boolean True once handled, false when an inline command should stay in its main editor.
--@effect Opens this window, updating its context label, and optionally submits an explicit inline question.
function M.open(app, text)
    -- The window takes 20 controls. The rest is for an approval of the running task.
    if not app.question and not app.host.room(40) then return false end
    local view = app.question or create(app)
    app.question = view
    M.visible(app, true)
    native.ui_focus(view.input)
    if text == "" then return true end
    if view.active then native.ui_text(view.status, t("btw_busy")) return false end
    return ask(app, view, text)
end

return M
