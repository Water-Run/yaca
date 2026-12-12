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

-- Create a window or control and remember its top-level owner.
--@param kind string Control kind accepted by ui_create.
--@param parent integer|nil Parent handle, or nil for a top-level window.
--@param options table|nil Text, geometry, font, button role and edit control options.
--@return integer New handle id.
--@effect Creates a native window.
--@error Propagates native window creation and invalid-handle errors.
function M.create(kind, parent, options)
    local id = native.ui_create(kind, parent or 0, options or {})
    if kind == "window" or kind == "dialog" then
        owners[id] = id
    else
        owners[id] = owners[parent] or parent
    end
    return id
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
    companions[id] = nil
    for handle, owner in pairs(owners) do
        if owner == id then
            handlers[handle] = nil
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

-- Show a dialog modally over its owner window.
--@param dialog integer Dialog handle.
--@param owner integer Owner window handle, disabled while the dialog is open.
--@return nil No return value.
--@effect Disables the owner and shows the dialog.
function M.show_modal(dialog, owner)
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
