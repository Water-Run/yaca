--[[
Author: WaterRun
Date: 2026-12-10
File: kit.lua
Description: Small layer over the native window functions: event handler registration per window handle, modal dialog bookkeeping and DPI-scaled layout helpers.
]]

local native = require("yaca.native")

local M = {}

local handlers = {}
local owners = {}
local modal_stack = {}

-- Create a window or control and remember its top-level owner.
--@param kind string Control kind accepted by ui_create.
--@param parent integer|nil Parent handle, or nil for a top-level window.
--@param options table|nil Creation options (text, width, height, default, password, readonly, mono...).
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
--@return boolean True when a handler ran.
--@effect Runs the handler.
function M.dispatch(event)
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
    for handle, owner in pairs(owners) do
        if owner == id then
            handlers[handle] = nil
            owners[handle] = nil
        end
    end
    native.ui_destroy(id)
end

-- Show a dialog modally over its owner window.
--@param dialog integer Dialog handle.
--@param owner integer Owner window handle, disabled while the dialog is open.
--@return nil No return value.
--@effect Disables the owner and shows the dialog.
function M.show_modal(dialog, owner)
    modal_stack[#modal_stack + 1] = { dialog = dialog, owner = owner }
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

-- Lay out a vertical form of label/control rows inside a dialog.
--@param rows table Array of {label=handle|nil, control=handle, height=dip|nil, drop=true for drop-down lists}.
--@param x integer Left edge in dip.
--@param y integer Top edge in dip.
--@param label_width integer Label column width in dip.
--@param control_width integer Control column width in dip.
--@return integer Next free y in dip.
--@effect Moves controls.
function M.form(rows, x, y, label_width, control_width)
    for _, row in ipairs(rows) do
        local height = row.height or 23
        if row.label then native.ui_move(row.label, M.px(x), M.px(y + 4), M.px(label_width), M.px(height - 4)) end
        -- A drop-down list's window height includes its open list.
        local window_height = row.drop and 220 or height
        native.ui_move(row.control, M.px(x + label_width + 8), M.px(y), M.px(control_width), M.px(window_height))
        y = y + height + 8
    end
    return y
end

return M
