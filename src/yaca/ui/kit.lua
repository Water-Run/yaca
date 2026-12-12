--[[
Author: WaterRun
Date: 2026-12-12
File: kit.lua
Description: Small layer over the native window functions: event handler registration per window handle, modal dialog bookkeeping and DPI-scaled layout helpers.
]]

local native = require("yaca.native")

local util = require("yaca.util")
local t = require("yaca.i18n").t

local M = {}

local handlers = {}
local owners = {}
local modal_stack = {}
local companions = {}
local pages, fields = {}, {}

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
    if container and (kind == "edit" or kind == "multiline" or kind == "combo" or kind == "check") then
        fields[id] = kind
    end
    return id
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

-- Mark ordered rows as modified, since list selection alone cannot identify a reorder.
--@param id integer Embedded form or transient dialog.
--@return nil No return value.
--@effect Records a pending edit for explicit tab-close confirmation.
function M.modified(id)
    local tab = pages[owners[id]]
    if tab then tab.modified = true end
end

-- Read a control for comparison with its initial state without retaining secret text.
--@param id integer Registered edit, check box or combo.
--@param kind string Native control kind.
--@return string|boolean|integer Digest, checked state or selected index.
local function value(id, kind)
    if kind == "combo" then return native.ui_index(id) end
    if kind == "check" then return native.ui_checked(id) end
    return native.sha256(native.ui_text(id))
end

-- Check whether closing an embedded preferences tab would discard edits.
--@param tab table Open page descriptor.
--@return boolean True when the form has unsaved changes.
function M.changed(tab)
    if tab.modified then return true end
    for id, before in pairs(tab.initial or {}) do
        if value(id, fields[id]) ~= before then return true end
    end
    return false
end

-- Test a saved focus target after the user has switched pages.
--@param child integer Control to focus.
--@param page integer Native page handle.
--@return boolean True when the control still belongs to the page.
function M.belongs(child, page)
    return owners[child] == page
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

-- Deliver a user interface event to its handler.
--@param event table Native event with source "ui".
--@return boolean True when a handler ran, false for missing or inactive handlers.
--@effect Dispatches to the topmost dialog while modal, still allowing its owner to resize.
function M.dispatch(event)
    local modal = modal_stack[#modal_stack]
    if modal and owners[event.id] ~= modal.dialog and event.type ~= "resize" then return false end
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
            handlers[handle], fields[handle] = nil, nil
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
--@effect Records initial form state or disables the owner and shows a modal dialog.
function M.show_modal(dialog, owner)
    if type(owner) == "table" then
        if owner.editable then
            owner.initial = {}
            for id, kind in pairs(fields) do
                if owners[id] == owner.page then owner.initial[id] = value(id, kind) end
            end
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
--@return nil No return value.
--@effect Re-enables the owner, activates it and destroys the dialog.
function M.close_modal(dialog)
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
            native.ui_show(entry.owner, true)
            return
        end
    end
    M.destroy(dialog)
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
    local left, top = M.px(x), M.px(y)
    native.ui_move(id, left, top, M.px(x + width) - left, M.px(y + height) - top)
end

-- Format a native list item with one title line and one time, XML size and workspace line.
--@param item table Session summary from sessions.list.
--@param compact boolean Use a short date and folder name for the sidebar.
--@return string Two UTF-8 lines bounded to the native list renderer's buffer.
function M.session_row(item, compact)
    local title = item.title ~= "" and item.title or t("untitled")
    local folder = compact and util.basename(item.workspace) or item.workspace
    local size = item.size and ("   " .. util.format_size(item.size)) or ""
    local stamp = os.date(compact and "%m-%d %H:%M" or "%Y-%m-%d %H:%M", item.updated)
    return util.truncate(title:gsub("%c", " "), 350) .. "\n" .. stamp .. size .. "   " .. util.truncate(folder:gsub("%c", " "), 515)
end

return M
