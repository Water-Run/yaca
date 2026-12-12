--[[
Author: WaterRun
Date: 2026-12-12
File: preferences.lua
Description: Native multiline category tabs inside a single Settings document. Each property page owns its controls, validation state, focus and pending edits.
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
    { "storage", "storage", "disk" }, { "shells", "shells_title", "monitor" }, { "lua", "lua_title", "file" },
}

-- Return the embedded page, if it has already been opened.
--@param app table Application frame.
--@param key string|table Category name or profile row.
--@return table|nil Matching document within the settings tab.
function M.find(app, key)
    local tab = tabs.find(app.tabs, "options")
    return tab and tab.sections and tab.sections[key]
end

-- Install the native property selector and a resizable viewport for each category.
--@param tab table Settings tab.
--@param app table Application controller.
--@param menu table Common menu command ids.
--@return nil No return value.
--@effect Registers navigation, reload and cleanup with the outer document.
local function create(tab, app, menu)
    local form = kit.form(tab, { text = t("options"), resize = true })
    local labels, positions = {}, {}
    tab.sections = {}
    for i, category in ipairs(M.categories) do
        labels[i], positions[category[1]] = t(category[2]), i
    end
    local book = kit.create("book", form)
    -- Dispatch native mouse and keyboard selection through the existing shared settings routes.
    --@param event table One-based category index.
    --@return nil No return value.
    --@effect Switches the current property page without creating a document tab.
    kit.on(book, "select", function(event)
        local category = M.categories[event.number]
        if category then app.menu(menu[category[1]]) end
    end)
    -- Size the property area without recreating or resetting its controls.
    --@param none Uses the selected section and last frame size.
    --@return nil No return value.
    --@effect Moves only the active section.
    function tab.place_section()
        local selected = tab.current and (positions[tab.current.key] or positions.connections)
        local top = native.ui_book(book, tab.w, labels, selected)
        labels = nil
        if tab.current then kit.place(tab.current.page, 8, top, tab.w - 16, math.max(1, tab.h - top - 6)) end
    end
    -- Fit categories and the active page to the available size.
    --@param w integer Logical client width.
    --@param h integer Logical client height.
    --@return nil No return value.
    --@effect Preserves the display area of the settings controls on smaller monitors.
    kit.reflow(form, function(w, h)
        tab.w, tab.h = w, h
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
        tab.place_section()
        native.ui_show(page.page, true)
        if page.mark then
            page.mark.reduced = not app.settings.animate or app.settings.high_contrast
            page.mark.shown = true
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
