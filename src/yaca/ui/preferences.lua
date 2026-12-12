--[[
Author: WaterRun
Date: 2026-12-12
File: preferences.lua
Description: One Settings tab with a persistent category navigator. Each property page owns its controls, validation state, focus and pending edits for exactly one settings window.
]]

local kit = require("yaca.ui.kit")
local native = require("yaca.native")
local motion = require("yaca.ui.motion")
local tabs = require("yaca.ui.tabs")
local t = require("yaca.i18n").t
local M = {}

M.categories = {
    { "options", "general", "settings" }, { "appearance", "appearance", "home" },
    { "connections", "connections", "model" }, { "modes", "permission_modes", "shield" },
    { "priorities", "send_options", "keyboard" }, { "ssh", "ssh_title", "monitor" },
    { "storage", "storage", "disk" },
}

-- Return the embedded page, if it has already been opened.
--@param app table Application frame.
--@param key string|table Category name or profile row.
--@return table|nil Matching document within the settings tab.
function M.find(app, key)
    local tab = tabs.find(app.tabs, "options")
    return tab and tab.sections and tab.sections[key]
end

-- Install the fixed category area and a resizable viewport for each property page.
--@param tab table Settings tab.
--@param app table Application controller.
--@param menu table Common menu command ids.
--@return nil No return value.
--@effect Registers navigation, reload and cleanup with the outer document.
local function create(tab, app, menu)
    local form = kit.form(tab, { text = t("options"), resize = true })
    local labels, buttons = {}, {}
    tab.sections = {}
    for i, category in ipairs(M.categories) do
        local key = category[1]
        local button = kit.create("button", form, { text = t(category[2]), flat = true, left = true,
            symbol = category[3], rail = true })
        buttons[i], labels[key] = button, button
        native.ui_tip(button, t(category[2]))
        -- Select the corresponding property page in this same tab.
        --@param event table Category click.
        --@return nil No return value.
        --@effect Routes to the common settings controller.
        kit.on(button, "click", function(event) app.menu(menu[key]) end)
    end
    -- Size the property area without recreating or resetting its controls.
    --@param none Uses the selected section and last frame size.
    --@return nil No return value.
    --@effect Moves only the active section.
    function tab.place_section()
        if tab.current then kit.place(tab.current.page, tab.rail, 0, tab.w - tab.rail, tab.h) end
    end
    -- Fit categories and the active page to the available size.
    --@param w integer Logical client width.
    --@param h integer Logical client height.
    --@return nil No return value.
    --@effect Preserves the display area of the settings controls on smaller monitors.
    kit.reflow(form, function(w, h)
        tab.w, tab.h, tab.rail = w, h, w < 645 and 42 or math.min(184, math.max(145, w // 5))
        local step = math.min(40, math.max(29, (h - 12) // #buttons))
        for i, button in ipairs(buttons) do kit.place(button, 0, 6 + (i - 1) * step, tab.rail, step - 1) end
        tab.place_section()
    end)
    -- Activate a section while preserving any partially entered values on other pages.
    --@param page table Property page descriptor.
    --@return nil No return value.
    --@effect Flushes edits, switches the content area and restores focus.
    function tab.show_section(page)
        local previous = tab.current
        if previous and previous ~= page then
            kit.flush(previous)
            local focus = native.ui_focus_id()
            if kit.belongs(focus, previous.page) then previous.focus = focus end
            if previous.mark then previous.mark.shown = false motion.stop(previous.mark) end
            native.ui_show(previous.page, false)
        end
        tab.current, tab.mark = page, page.mark
        local current = labels[page.key] or labels.connections
        for _, button in ipairs(buttons) do native.ui_segment(button, button == current) end
        tab.place_section()
        native.ui_show(page.page, true)
        if page.mark then
            page.mark.reduced, page.mark.shown = not app.settings.animate, true
            motion.set(page.mark, "idle")
        end
        if page.body then kit.dispatch({ id = page.body, type = "reload" }) end
        if page.focus and kit.belongs(page.focus, page.page) then native.ui_focus(page.focus) end
    end
    -- Forward a shared catalog or backup status refresh only to its live property page.
    --@param none Uses the visible child.
    --@return nil No return value.
    --@effect Updates the displayed summary when present.
    tab.redraw = function()
        if tab.current and tab.current.redraw then tab.current.redraw() end
    end
    -- Reactivate the current property page after switching documents.
    --@param event table Tab activation.
    --@return nil No return value.
    --@effect Restores section-local focus and any changed list rows.
    kit.on(form, "reload", function(event)
        if tab.current then tab.show_section(tab.current) end
    end)
    -- Retire nested editors before their Win32 parent is destroyed.
    --@param event table Confirmed tab close.
    --@return nil No return value.
    --@effect Cancels probes and releases the entire settings hierarchy.
    kit.on(form, "close", function(event)
        local closing = tab.sections
        tab.sections, tab.current, tab.mark = {}, nil, nil
        for _, section in pairs(closing) do
            if section.mark then motion.stop(section.mark) end
            if not section.body or not kit.dispatch({ id = section.body, type = "close" }) then section.done() end
        end
        kit.close_modal(form)
    end)
    kit.show_modal(form, tab)
end

-- Select an existing section or create its viewport before the caller builds the controls.
--@param app table Application controller.
--@param tab table Outer Settings document.
--@param key string|table Category key or connection identity.
--@param title string Accessible name of the viewport.
--@param menu table Common menu ids.
--@return table|nil New descriptor to populate, or nil when already live.
--@effect Ensures exactly one settings tab and releases per-section handlers on removal.
function M.section(app, tab, key, title, menu)
    if not tab.sections then create(tab, app, menu) end
    local existing = tab.sections[key]
    if existing then tab.show_section(existing) return nil end
    if native.ui_available() < 56 then native.ui_message(app.root, t("options"), t("tab_limit"), "info") return nil end
    local page = { page = kit.create("page", tab.body, { text = title }), key = key, root = tab.root, parent = tab }
    tab.sections[key] = page
    -- Remove exactly this nested viewport, leaving other sections and the outer tab alive.
    --@param none Uses this section identity.
    --@return nil No return value.
    --@effect Removes native handles and registration.
    function page.done()
        if tab.current == page then tab.current = nil end
        tab.sections[key] = nil
        kit.destroy(page.page)
    end
    tab.show_section(page)
    return page
end

return M
