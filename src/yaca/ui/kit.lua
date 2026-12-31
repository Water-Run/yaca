--[[
Author: WaterRun
Date: 2027-01-01
File: kit.lua
Description: Small layer over the native window functions: event handler registration per window handle, modal dialog bookkeeping and DPI-scaled layout helpers.
]]

local native = require("yaca.native")

local t = require("yaca.i18n").t

local M = {}

local handlers = {}
local owners = {}
local list_state = {}
local numbers = {}
local eyes = {}
local modal_stack = {}
local companions = {}
local pages = {}
local sched = require("yaca.sched")

-- Report a failed action in a dialog that first says what happened and what helps.
--@param owner integer Window that the dialog belongs to.
--@param title string Localized name of the action.
--@param err any Message key, localized text or original error.
--@return string Choice of the closed dialog.
--@effect Opens a modal message box. The original error follows the explanation.
function M.failed(owner, title, err)
    return native.ui_message(owner, title, require("yaca.failure").explain(t(tostring(err)), "\n\n"), "error")
end

-- Show in a label of a settings page whether a change was saved.
--@param label integer Label of the page.
--@param text string Localized text after a success.
--@param err any Message key, localized text or original error, nil after a success.
--@return nil No return value.
--@effect A failure says that the setting was not saved, why, and what helps. The original error stands in the hint of the label.
function M.verdict(label, text, err)
    if err then
        local message, failure = t(tostring(err)), require("yaca.failure")
        native.ui_text(label, t("setting_unsaved", failure.cause(message) or message))
        native.ui_tip(label, t("setting_unsaved", failure.explain(message, "\n\n")))
    else
        native.ui_text(label, text)
        native.ui_tip(label, text)
    end
end

-- Tell a programmatic action to wait for the user instead of addressing a modal surface.
--@param none Uses the private dialog stack.
--@return boolean True while a modal prompt owns input.
function M.modal()
    return #modal_stack > 0
end

-- Report that a page has started, finished or changed something that closing Windows would discard.
--@param none Uses the listener that the application frame stored in work_changed.
--@return nil No return value.
--@effect Lets the frame update its answer to a logoff request. Does nothing without a frame.
function M.work()
    if M.work_changed then M.work_changed() end
end

-- Create a window or control and remember its top-level owner.
--@param kind string Control kind accepted by ui_create.
--@param parent integer|nil Parent handle, or nil for a top-level window.
--@param options table|nil Text, geometry, font, button role and edit control options.
--@return integer New handle id.
--@effect Creates a native window.
--@error Propagates native window creation and invalid-handle errors.
function M.create(kind, parent, options)
    local container = pages[owners[parent]]
    if kind == "dialog" and container then parent = container.root end
    local id = native.ui_create(kind, parent or 0, options or {})
    if kind == "window" or kind == "dialog" or kind == "page" then
        owners[id] = id
    else
        owners[id] = owners[parent] or parent
    end
    if options and options.eye then
        local key = options.eye == "key"
        local show = key and "show_key" or "tip_password"
        local toggle = M.create("button", parent, { text = t(show), symbol = "eye", tab = 3 })
        eyes[id] = { button = toggle, shown = false, show = show, hide = key and "hide_key" or "tip_hide" }
        -- Reveal only the adjacent secret. Never copy its value into the tooltip, caption or log.
        --@param event table Eye button activation.
        --@return nil No return value.
        --@effect Changes only this edit's masking and the matching accessible button name.
        M.on(toggle, "click", function(event) M.mask(id, not eyes[id].shown) end)
    end
    if options and (options.tip or options.history or options.reorder or
        ((kind == "button" or kind == "check") and options.text and options.text ~= "")) then
        native.ui_tip(id, options.tip or options.history and t("tip_history") or options.reorder and t("order_hint") or options.text)
    end
    return id
end

-- Apply the mask state and synchronize the paired reveal control.
--@param id integer Password edit with an optional eye.
--@param show boolean True only after an explicit reveal action.
--@return nil No return value.
--@effect Updates both the native password character and the screen reader caption.
function M.mask(id, show)
    local eye = eyes[id]
    if not eye or eye.shown == show then return end
    eye.shown = show
    local text = t(show and eye.hide or eye.show)
    native.ui_password(id, not show)
    native.ui_flag(eye.button, show and 1 or 0)
    native.ui_text(eye.button, text)
    native.ui_tip(eye.button, text)
end

-- Hide every revealed password when a section leaves the foreground.
--@param page integer Page whose secret fields should be concealed.
--@return nil No return value.
--@effect Restores masking without writing or clearing drafts.
function M.conceal(page)
    for id in pairs(eyes) do if owners[id] == page then M.mask(id, false) end end
end

-- Apply visibility to a field and its separate eye control.
--@param id integer Edit control.
--@param visible boolean Requested field visibility.
--@param locked boolean|nil Suppress the reveal action for a stored credential until unlocked.
--@return nil No return value.
--@effect Conceals hidden passwords even if the section is reactivated later.
function M.show_field(id, visible, locked)
    if eyes[id] then
        eyes[id].hidden = not visible or locked == true
        if eyes[id].hidden then M.mask(id, false) end
        native.ui_show(eyes[id].button, not eyes[id].hidden)
    end
    -- A number field's arrows and reset button come and go with it.
    if numbers[id] then
        native.ui_show(numbers[id].spin, visible)
        native.ui_show(numbers[id].reset, visible)
    end
    native.ui_show(id, visible)
end

-- Resolve a tab or owned modal editor to its actual top-level owner.
--@param owner table|integer Tab descriptor or native handle.
--@return integer Top-level window id.
function M.root(owner)
    if type(owner) == "table" then return owner.root end
    local page = pages[owners[owner]]
    return page and page.root or owner
end

-- Build an embedded form inside a document page, or a child editor when a native owner is supplied.
--@param owner table|integer Tab descriptor or native handle for a transient editor.
--@param options table Caption and logical dimensions.
--@return integer Form or dialog handle for the existing control builders.
--@effect Registers the embedded form for closing, focus restoration and change detection.
function M.form(owner, options)
    if type(owner) ~= "table" then return M.create("dialog", owner, options) end
    pages[owner.page] = owner
    owner.body = M.create("form", owner.page, options)
    return owner.body
end

-- Split a property editor into a scrollable document and a fixed row of commands.
--@param owner table Section whose callbacks and focus must survive viewport scrolling.
--@param options table Body geometry and accessible title.
--@return integer Scrollable document for ordinary fields.
--@return integer Stationary frame for commands and validation messages.
--@return integer Clipping viewport above those commands.
--@effect Creates one lifetime for both parts, preserving keyboard traversal and close handling.
function M.action_form(owner, options)
    pages[owner.page] = owner
    local frame = M.create("form", owner.page, { resize = true, text = options.text })
    local viewport = M.create("page", frame)
    owners[viewport] = owner.page
    owner.body = M.create("form", viewport, options)
    native.ui_show(viewport, true)
    native.ui_show(frame, true)
    return owner.body, frame, viewport
end

-- Dock result text, an optional connection check, Cancel and Save outside the scrolling area.
--@param frame integer Outer property sheet.
--@param viewport integer Inner page holding all fields.
--@param result integer Validation or status label.
--@param cancel integer Cancel button.
--@param save integer Default save action.
--@param test integer|nil Connection check, if present.
--@return nil No return value.
--@effect Keeps all action targets inside the client rectangle and wraps status on narrow displays.
function M.action_bar(frame, viewport, result, cancel, save, test)
    -- Position the scrolling viewport and fixed controls in a single sibling transaction.
    --@param w integer Available logical width.
    --@param h integer Available logical height.
    --@return nil No return value.
    --@effect Recomputes the scrollable height when the result label needs its own row.
    M.reflow(frame, function(w, h)
        local wrap = w < (test and 720 or 542)
        local top = math.max(1, h - (wrap and 86 or 54))
        local row = h - 43
        local gap, unit = 8, math.min(112, (w - 40) // (test and 3 or 2))
        local x = w - 12 - 2 * unit - gap
        M.place(viewport, 0, 0, w, top)
        native.ui_frame(frame, 0, M.px(top))
        local check_width = test and math.min(162, x - 24) or 0
        if test then M.place(test, 12, row, check_width, 32) end
        if result and wrap then M.place(result, 12, top + 5, w - 24, 36)
        elseif result then
            local left = test and check_width + 24 or 12
            M.place(result, left, top + 9, x - left - 10, 38)
        end
        M.place(cancel, x, row, unit, 32)
        M.place(save, x + unit + gap, row, unit, 32)
    end)
end

-- Flush an unfinished text edit before the user leaves the tab.
--@param tab table Owning tab descriptor.
--@return nil No return value.
--@effect Cancels the pending timer and runs its validator once.
function M.flush(tab)
    if tab.current then M.flush(tab.current) end
    if not tab.pending then return end
    local apply = tab.pending
    if tab.stop_edit then tab.stop_edit() end
    tab.pending, tab.stop_edit = nil, nil
    apply()
end

-- Combine the native notifications from a paste or a brief typing burst into one atomic write.
--@param tab table Owning tab descriptor.
--@param apply function Validator and live preference update.
--@return nil No return value.
--@effect Schedules a single write after typing pauses. Tab changes and exit flush it immediately.
function M.edited(tab, apply)
    if tab.stop_edit then tab.stop_edit() end
    tab.pending = apply
    -- Commit the latest complete form and forget the one-shot timer.
    --@param none Captures the owning tab.
    --@return nil No return value.
    --@effect Clears the pending edit before invoking the form validator.
    tab.stop_edit = sched.after(260, function()
        tab.pending, tab.stop_edit = nil, nil
        apply()
    end)
end

-- Check whether an incomplete or failed edit would be lost on close.
--@param tab table Open document.
--@return boolean True only when an edit could not be applied.
--@effect Flushes pending text before checking validation state.
function M.changed(tab)
    M.flush(tab)
    for _, section in pairs(tab.sections or {}) do
        if M.changed(section) then return true end
    end
    if tab.has_edits then tab.dirty = tab.has_edits() end
    return tab.invalid == true or tab.dirty == true or tab.running == true
end

-- Test a saved focus target after the user has switched pages.
--@param child integer Control to focus.
--@param page integer Native page handle.
--@return boolean True when the control still belongs to the page.
function M.belongs(child, page)
    return owners[child] == page
end

-- Give Escape to a focused search before allowing the page to navigate away.
--@param edit integer Search field owned by the current page.
--@return boolean True when a nonempty query was dismissed.
--@effect Clears only the filter and triggers the page's normal change notification.
function M.clear_search(edit)
    if native.ui_focus_id() ~= edit or native.ui_text(edit) == "" then return false end
    native.ui_text(edit, "")
    return true
end

-- Register a handler for one event type of one handle.
--@param id integer Handle id.
--@param event_type string Event type such as "click", "close", "resize", "submit".
--@param handler function Called as handler(event).
--@return nil No return value.
--@effect Replaces the callback for this handle and event type.
function M.on(id, event_type, handler)
    handlers[id] = handlers[id] or {}
    handlers[id][event_type] = handler
end

-- Separate live slider feedback from configuration writes.
--@param owner table Settings section whose pending edits are flushed when leaving.
--@param control integer Trackbar or two-ended interval handle.
--@param commit string Selection event sent on release, keyboard input or reset.
--@param preview function Displays an unsaved value.
--@param apply function Validates and persists the completed selection.
--@return nil No return value.
--@effect Defers a pending save while dragging and resumes normal validation at release.
function M.track(owner, control, commit, preview, apply)
    -- Update feedback on either notification and arm the save timer only at the end.
    --@param event table Drag preview or final selection.
    --@return nil No return value.
    --@effect Updates local labels and the owning settings section's pending timer.
    local function update(event)
        if event.type == "drag" then
            if owner.stop_edit then owner.stop_edit() owner.stop_edit = nil end
        else
            M.edited(owner, apply)
        end
        preview(event)
    end
    M.on(control, "drag", update)
    M.on(control, commit, update)
end

-- Deliver a user interface event to its handler.
--@param event table Native event with source "ui".
--@return boolean True when a handler ran, false for missing or inactive handlers.
--@effect Dispatches to the topmost dialog while modal. Launch requests may raise a pending
-- dialog or wait for it. Only the frame's guarded handlers receive those requests.
function M.dispatch(event)
    local modal = modal_stack[#modal_stack]
    if modal and owners[event.id] ~= modal.dialog and event.type ~= "resize" and event.type ~= "format_blocks" then
        if event.type == "relaunch" then native.ui_show(modal.dialog, true)
        elseif event.type ~= "activate_path" then return false end
    end
    local number = numbers[event.id]
    if number and event.type == "change" then
        local valid = number.parse(number.key, native.ui_text(event.id))
        native.ui_flag(event.id, valid and 0 or 1)
        if valid then number.last = valid end
    end
    -- An event of a list row names the filling that it refers to above its row.
    if list_state[event.id] and event.number and event.number > 0xffffffff then
        event.fill, event.number = event.number >> 32, event.number & 0xffffffff
        -- The two rows of a move mean others once the list has been filled again.
        if event.type == "reorder" and event.fill ~= list_state[event.id].fill then return false end
    end
    local for_id = handlers[event.id]
    local handler = for_id and for_id[event.type]
    if not handler then return false end
    handler(event)
    return true
end

-- Destroy a top-level window and forget the handlers of all its controls.
--@param id integer Top-level handle id.
--@return nil No return value.
--@effect Destroys native windows.
function M.destroy(id)
    companions[id], pages[id] = nil, nil
    for handle, owner in pairs(owners) do
        if owner == id or handle == id then
            handlers[handle], list_state[handle], numbers[handle], eyes[handle] = nil, nil, nil, nil
            owners[handle] = nil
        end
    end
    native.ui_destroy(id)
end

-- Register a modeless window that should be disabled with its owner during modal interaction.
--@param dialog integer Owned window handle.
--@param owner integer Main window handle.
--@return nil No return value.
--@effect Records ownership until the dialog is destroyed.
function M.companion(dialog, owner)
    companions[dialog] = owner
end

-- Finish an embedded page, or show a transient dialog modally over its owner.
--@param dialog integer Dialog handle.
--@param owner integer|table Native owner for a dialog or tab descriptor for an embedded page.
--@return nil No return value.
--@effect Shows a document or disables the owner and shows a modal dialog.
function M.show_modal(dialog, owner)
    if type(owner) == "table" then
        native.ui_show(dialog, true)
        if owner.parent then
            owner.parent.mark = owner.mark
            native.ui_show(owner.page, true, true)
        end
        return
    end
    owner = M.root(owner)
    modal_stack[#modal_stack + 1] = { dialog = dialog, owner = owner }
    for id, parent in pairs(companions) do
        if parent == owner then native.ui_enable(id, false) end
    end
    native.ui_enable(owner, false)
    native.ui_show(dialog, true)
end

-- Close a modal dialog and re-enable its owner.
--@param dialog integer Dialog handle.
--@param quiet boolean|nil Leave the owner's visibility and minimized state unchanged on dismissal.
--@return nil No return value.
--@effect Re-enables the owner, optionally activates it and destroys the dialog.
function M.close_modal(dialog, quiet)
    local tab = pages[owners[dialog]]
    if tab and tab.body == dialog then tab.done() return end
    for index = #modal_stack, 1, -1 do
        local entry = modal_stack[index]
        if entry.dialog == dialog then
            table.remove(modal_stack, index)
            native.ui_enable(entry.owner, true)
            for id, parent in pairs(companions) do
                if parent == entry.owner then native.ui_enable(id, true) end
            end
            M.destroy(dialog)
            if not quiet then native.ui_show(entry.owner, true) end
            return
        end
    end
    M.destroy(dialog)
end

-- Avoid destroying native list content on a selection or focus change.
--@param id integer List or combo handle.
--@param rows table Visible row captions.
--@param selected integer|nil Requested one-based selection or zero for none.
--@param flags table|nil Optional icon or state codes per row.
--@param records table|nil What each row stands for, for record() below.
--@return nil No return value.
--@effect Patches sparse changes on stable lists. Discards retained captions when the owner is retired.
function M.items(id, rows, selected, flags, records)
    local previous = list_state[id]
    local size = #rows
    local same = previous and #previous.rows == size
    local changes = {}
    if same then
        for i = 1, size do
            if previous.rows[i] ~= rows[i] or previous.flags[i] ~= (flags and flags[i] or 0) then
                same = false
                changes[#changes + 1] = i
                if #changes > 24 then break end
            end
        end
    end
    selected = selected or 1
    if same then
        if native.ui_index(id) ~= selected then native.ui_index(id, selected) end
        previous.records[previous.fill] = records
        return
    end
    -- Keep what the rows stood for in a few earlier fillings: a click on one of them can still wait in the queue.
    --@param state table Remembered list.
    --@param fill integer Number of the new filling.
    --@return nil No return value.
    --@effect Forgets the oldest records.
    local function remember(state, fill)
        state.fill = fill
        state.records[fill], state.records[fill - 8] = records, nil
    end
    if #changes > 0 and #changes <= 24 and #changes * 3 < size then
        remember(previous, native.ui_items(id, rows, selected, flags, changes))
        for _, i in ipairs(changes) do
            previous.rows[i], previous.flags[i] = rows[i], flags and flags[i] or 0
        end
        return
    end
    local state = { rows = {}, flags = {}, records = previous and previous.records or {} }
    remember(state, native.ui_items(id, rows, selected, flags))
    for i = 1, size do
        state.rows[i], state.flags[i] = rows[i], flags and flags[i] or 0
    end
    list_state[id] = state
end

-- Tell what the row of an event stood for when the event happened. The list may have changed since: the event before it
-- in the queue can be the one that sorts the rows anew.
--@param event table Event of a list that was filled with records.
--@return any Record of the row, nil outside all rows.
function M.record(event)
    local state = list_state[event.id]
    local records = state and state.records[event.fill]
    return records and records[event.number]
end

-- Define a labelled property frame and return its content origin and width.
--@param form integer Native property page.
--@param slot integer Stable group index within this page.
--@param title string Localized title.
--@param x integer Left edge in logical pixels.
--@param y integer Top of the label in logical pixels.
--@param width integer Outer width.
--@param height integer Outer height.
--@return integer Content left edge.
--@return integer Content top edge.
--@return integer Usable row width.
--@effect Updates the parent's passive frame without adding a child window.
function M.group(form, slot, title, x, y, width, height)
    native.ui_group(form, slot, title, x, y, width, height)
    return x + 12, y + 25, width - 24
end

-- Allocate equal property columns with the same outer margins as a single full-width group.
--@param width integer Logical form width.
--@param minimum integer Minimum usable width of one group, including its padding.
--@return integer Group width, expanded to the whole row when the pair cannot fit.
--@return integer|nil Left edge of the second column, nil when groups must stack.
function M.pair(width, minimum)
    local column = (width - 36) // 2
    if column < minimum then return width - 24, nil end
    return column, column + 24
end

-- Start a separate native radio group so arrow keys cannot change an adjacent preference.
--@param form integer Parent property page.
--@param captions table Translated labels in preference order.
--@param selected integer One-based initial selection.
--@return table Ordered radio button identifiers.
--@effect Creates adjacent BS_AUTORADIOBUTTON controls with a new WS_GROUP boundary.
function M.radios(form, captions, selected)
    local items = {}
    for i, text in ipairs(captions) do
        items[i] = M.create("check", form, { text = text, radio = true, first = i == 1 })
        native.ui_checked(items[i], i == selected)
    end
    return items
end

-- Resolve the checked option after a mouse click or keyboard change.
--@param items table Radio button identifiers in display order.
--@return integer Selected one-based position, defaulting to the first option during initialization.
function M.radio_index(items)
    for i, id in ipairs(items) do if native.ui_checked(id) then return i end end
    return 1
end

-- Keep a short choice group together rather than stretching it across the entire page.
--@param items table Radio button identifiers in display order.
--@param x integer Left edge in logical pixels.
--@param y integer Top edge in logical pixels.
--@param available integer Width available to the whole group.
--@param maximum integer Preferred maximum width of each choice.
--@return nil No return value.
--@effect Aligns the group to the property page's label baseline.
function M.radio_row(items, x, y, available, maximum)
    local step = math.min(maximum, available // #items)
    for i, id in ipairs(items) do M.place(id, x + (i - 1) * step, y, step - 3, 25) end
end

-- Center a short informational document inside a growing page.
--@param w integer Available logical width.
--@param h integer Available logical height.
--@param limit integer Maximum convenient reading width.
--@param content integer Height of the complete group.
--@return integer Left margin.
--@return integer Top margin.
--@return integer Usable width inside the margins.
function M.block(w, h, limit, content)
    local width = math.max(1, math.min(limit, w - 32))
    return (w - width) // 2, math.max(8, (h - content) // 2), width
end

-- Bind a document's adaptive layout to its native client rectangle.
--@param form integer Resizable document body.
--@param draw function Receives logical width and height, respecting the form's minimum dimensions.
--@return nil No return value.
--@effect Places controls immediately and on actual size changes only.
function M.reflow(form, draw)
    local previous_w, previous_h, previous_dpi
    -- Convert the viewport once rather than rounding each control independently.
    --@param event table|nil Native resize notification or initial layout.
    --@return nil No return value.
    --@effect Recomputes the document only after a dimension change.
    local function update(event)
        local w, h = native.ui_size(form)
        local dpi = native.ui_scale(96)
        if w == previous_w and h == previous_h and dpi == previous_dpi then return end
        previous_w, previous_h, previous_dpi = w, h, dpi
        native.ui_layout(form, draw, w * 96 // dpi, h * 96 // dpi)
    end
    M.on(form, "resize", update)
    update()
end

-- Scale a 96-DPI length to the screen.
--@param value integer Device-independent pixels.
--@return integer Physical pixels.
function M.px(value)
    return native.ui_scale(value)
end

-- Position a child using scaled edges so adjacent rectangles share the same pixel boundary.
--@param id integer Control id.
--@param x integer Left edge in 96-DPI units.
--@param y integer Top edge in 96-DPI units.
--@param width integer Control width in 96-DPI units.
--@param height integer Control height in 96-DPI units.
--@return nil No return value.
--@effect Moves and repaints the native child.
function M.place(id, x, y, width, height)
    if eyes[id] and not eyes[id].hidden then
        width = width - 34
        native.ui_move(eyes[id].button, x + width + 3, y, 31, height, true)
    end
    local number = numbers[id]
    if number then
        width = width - 52
        native.ui_move(number.spin, x + width, y, 21, height, true)
        native.ui_move(number.reset, x + width + 24, y, 28, height, true)
    end
    native.ui_move(id, x, y, width, height, true)
end

-- Attach a Windows up-down control and a separate restore command to an existing integer field.
--@param form integer Owning property page.
--@param id integer Numeric edit control.
--@param key string Bounds table key shared with the INI parser.
--@param caption string Fully translated field name for native accessibility.
--@param default integer Initial factory value for the current service or protocol.
--@return nil No return value.
--@effect Supplies arrows and reset without silently coercing incomplete user input.
function M.number(form, id, key, caption, default)
    local config = require("yaca.config")
    local range = config.LIMITS[key]
    local spin = M.create("stepper", form, { buddy = id })
    local title = t("reset_value", caption, default)
    local reset = M.create("button", form, { text = title, tab = 3, symbol = "reset" })
    local state = { key = key, parse = config.number, default = default,
        last = config.number(key, native.ui_text(id)) or default, spin = spin, reset = reset, caption = caption }
    numbers[id] = state
    native.ui_tip(reset, title)
    local limits = t("number_range", caption, range[1], range[2])
    native.ui_tip(id, limits)
    native.ui_tip(spin, limits)
    -- Apply a single requested increment through the field's normal validation and notification path.
    --@param event table Native signed delta or reset click.
    --@return nil No return value.
    --@effect Uses the last valid value when recovering from an invalid edit and clamps only explicit steps.
    local function step(event)
        local value = state.default
        if event.id == spin then
            value = config.number(key, native.ui_text(id)) or state.last
            value = math.max(range[1], math.min(range[2], value + event.number))
        end
        native.ui_text(id, tostring(value))
        native.ui_focus(id)
    end
    M.on(spin, "step", step)
    M.on(reset, "click", step)
end

-- Change the reset value when a field belongs to a newly selected protocol.
--@param id integer Existing numeric edit.
--@param value integer New factory value.
--@return nil No return value.
--@effect Updates the spoken label and the visible hover explanation.
function M.number_default(id, value)
    local state = numbers[id]
    state.default = value
    local title = t("reset_value", state.caption, value)
    native.ui_tip(state.reset, title)
    native.ui_text(state.reset, title)
end

-- Apply one enabled state to a control and any numeric or reveal companions.
--@param id integer Native control being updated.
--@param enabled boolean True while the whole field can be edited.
--@param fallback integer|nil Live keyboard target when disabling the currently focused button.
--@param reveal boolean|nil Keep a password's reveal button usable while the field itself is locked.
--@return nil No return value.
--@effect Moves focus before Windows drops it, then updates the control and related buttons.
function M.enable(id, enabled, fallback, reveal)
    if not enabled and fallback and native.ui_focus_id() == id then native.ui_focus(fallback) end
    native.ui_enable(id, enabled)
    if eyes[id] then native.ui_enable(eyes[id].button, enabled or reveal == true) end
    if numbers[id] then
        native.ui_enable(numbers[id].spin, enabled)
        native.ui_enable(numbers[id].reset, enabled)
    end
end

return M
