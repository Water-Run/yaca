--[[
Author: WaterRun
Date: 2027-01-02
File: attachments.lua
Description: Unit tests for the context menu of the composer's attachments: captions, disabled entries and the native call of every choice.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local attachments = require("yaca.ui.attachments")
local i18n = require("yaca.i18n")
local png = require("tools.png")
local util = require("yaca.util")

-- Native call that a choice of the file menu must make.
--@param index integer One-based position in the menu.
--@param path string Path of the attachment's file.
--@param folder boolean The path names a folder.
--@return table Name of the native function followed by its arguments.
local function expected(index, path, folder)
    if index == 1 or index == 2 then
        return { "ui_file", 1, path, index == 1 and "open" or folder and "folder" or "locate" }
    end
    if index == 3 then return { "ui_copy_file", 1, path } end
    if index == 4 then return { "ui_copy", 1, path } end
    return { "ui_edit", 1, 1395 + index, true }
end

-- The context menu of an attachment offers the actions of its file, or a single Copy for a picture without one.
--@param none Replaces the native and kit functions that the menu uses.
--@return nil No return value.
--@effect Restores every replaced function and the language before returning.
--@error Raises for a caption, a disabled entry or a native call that differs from the expected one.
test("attachment context menu", function()
    local language = i18n.language
    i18n.language = "en"
    local calls, handlers, created, swapped = {}, {}, {}, {}
    local choice, broken, usable = 0, {}, { [1401] = false }
    -- Replace one function of a module until this test ends.
    --@param module table Module that owns the function.
    --@param name string Name of the function.
    --@param value function Replacement.
    --@return nil No return value.
    local function swap(module, name, value)
        swapped[#swapped + 1] = { module, name, module[name] }
        module[name] = value
    end
    -- Answer one action the way Windows does, or fail it when the test asks for a failure.
    --@param name string Name of the native function.
    --@return function Result of a call to that function.
    local function outcome(name)
        -- Return the values of one call.
        --@param none Uses the failure flags of the test.
        --@return boolean|nil True, or nil when this action is set to fail.
        --@return string|nil Message of the failure.
        return function()
            if broken[name] then return nil, "refused" end
            return true
        end
    end
    -- Replace a native function with one that records its arguments.
    --@param name string Name of the native function.
    --@param result function|nil Returns the values of the call, defaulting to true.
    --@return nil No return value.
    local function record(name, result)
        -- Append this call to the list and answer it.
        --@param ... any Arguments of the call.
        --@return any First value of the replacement.
        --@return any Second value of the replacement.
        swap(native, name, function(...)
            local row = { ... }
            row.name = name
            calls[#calls + 1] = row
            if result then return result(...) end
            return true
        end)
    end
    -- Create a fake control and remember its options.
    --@param kind string Control kind.
    --@param parent integer|nil Parent handle.
    --@param options table|nil Options of the control.
    --@return integer Handle of the fake control.
    swap(kit, "create", function(kind, parent, options)
        created[#created + 1] = { kind = kind, parent = parent, options = options }
        return 100 + #created
    end)
    -- Remember the handler of one event of a fake control.
    --@param id integer Handle of the fake control.
    --@param event_type string Event type.
    --@param handler function Handler of the event.
    --@return nil No return value.
    swap(kit, "on", function(id, event_type, handler)
        handlers[id] = handlers[id] or {}
        handlers[id][event_type] = handler
    end)
    -- Return the chosen position of the menu.
    --@param none Uses the position that the test set.
    --@return integer One-based position, zero for a dismissed menu.
    record("ui_popup", function() return choice end)
    -- Return whether an editor command is usable.
    --@param owner integer Main window id.
    --@param command integer Menu command id.
    --@param perform boolean Whether the command is to be run.
    --@return boolean True unless the test marked the command unusable.
    record("ui_edit", function(owner, command, perform) return usable[command] ~= false end)
    -- Return what the file system knows about the path.
    --@param path string Path of a file or folder.
    --@return table Entry whose dir field tells a folder from a file.
    record("fs_stat", function(path) return { dir = path == "C:\\files\\folder" } end)
    for _, name in ipairs({ "ui_file", "ui_copy", "ui_copy_file", "ui_copy_image" }) do record(name, outcome(name)) end
    for _, name in ipairs({ "ui_picture", "ui_tip", "ui_show", "ui_focus", "ui_message" }) do record(name) end
    local view = { window = 1, page = 2, input = 3, transcript = 4, slots = {},
        chat_tab = { chat = { agent = { guides = {}, queue = {}, inserts = {}, initial = {} } } } }
    -- Lay out the picture strip of the fake conversation.
    --@param owner table Conversation window.
    --@return nil No return value.
    view.arrange_photos = function(owner) end
    -- Answer the composer of the fake conversation.
    --@param refresh boolean|nil Unused.
    --@return nil No return value.
    view.suggest = function(refresh) end

    -- Check every menu and every choice with the replaced functions in place.
    --@param none Uses a generated picture in the scratch folder.
    --@return nil No return value.
    --@error Raises with the first difference.
    local ok, err = pcall(function()
        attachments.mount(view, view.chat_tab, view.arrange_photos)
        calls = {}
        local file, folder, photo = "C:\\files\\note.txt", "C:\\files\\folder", "C:\\files\\photo.png"
        local source = util.join(scratch, "menu-" .. util.hex(native.random_bytes(4)) .. ".png")
        png.write(source, 2, 2, ("\0" .. string.char(9, 8, 7):rep(2)):rep(2))
        local bytes = assert(native.fs_read(source))
        local captions = table.concat({ "&Open file", "Open folder in E&xplorer", "Copy &file", "Copy &path", "",
            "&Undo", "Cu&t", "&Copy", "&Paste", "&Delete", "Select &all" }, "|")

        -- A path in the composer offers the file actions and the editor's own commands in a submenu.
        choice = 0
        handlers[view.input].path_context({ id = view.input, number = 0, data = file })
        equal(#calls, 8)
        local popup = calls[#calls]
        equal(popup.name, "ui_popup")
        equal(popup[1], view.input)
        equal(table.concat(popup[2], "|"), captions)
        equal(popup[3].pointer, true)
        equal(table.concat(popup[3].disabled, ","), "6")
        equal(popup[4], nil)
        equal(popup[5], 6)
        equal(popup[6], "&Edit")
        for index = 1, 11 do
            if index ~= 5 then
                calls, choice = {}, index
                handlers[view.input].path_context({ id = view.input, number = 0, data = file })
                equal(#calls, 9, "choice " .. index)
                local want = expected(index, file, false)
                equal(calls[#calls].name, want[1], "choice " .. index)
                equal(#calls[#calls], #want - 1, "choice " .. index)
                for position = 2, #want do equal(calls[#calls][position - 1], want[position], "choice " .. index) end
            end
        end

        -- The keyboard menu key opens the same menu below the composer.
        calls, choice = {}, 4
        handlers[view.input].path_context({ id = view.input, number = 1, data = file })
        equal(calls[#calls - 1][3].pointer, false)
        equal(calls[#calls].name, "ui_copy")
        equal(calls[#calls][2], file)

        -- A folder cannot be opened as a file, and Explorer opens the folder itself.
        calls, choice = {}, 2
        handlers[view.input].path_context({ id = view.input, number = 0, data = folder })
        equal(table.concat(calls[#calls - 1][3].disabled, ","), "1,6")
        equal(calls[#calls].name, "ui_file")
        equal(calls[#calls][2], folder)
        equal(calls[#calls][3], "folder")

        -- A picture from a local file offers the actions of that file.
        assert(attachments.add(view, bytes, photo))
        local thumb = view.slots[1].thumb
        equal(created[3].kind, "button")
        equal(created[3].options.context, true)
        calls, choice = {}, 2
        handlers[thumb].context({ id = thumb })
        local menu = calls[#calls - 1]
        equal(menu[1], thumb)
        equal(table.concat(menu[2], "|"), "&Open file|Open folder in E&xplorer|Copy &file|Copy &path")
        equal(menu[3].pointer, true)
        equal(#menu[3].disabled, 0)
        equal(menu[5], 0)
        equal(calls[#calls].name, "ui_file")
        equal(calls[#calls][2], photo)
        equal(calls[#calls][3], "locate")

        -- A picture from the clipboard offers a single command, and the first picture keeps its own file.
        assert(attachments.add(view, bytes))
        local second = view.slots[2].thumb
        calls, choice = {}, 1
        handlers[second].context({ id = second, data = "key" })
        equal(table.concat(calls[#calls - 1][2], "|"), "Copy")
        equal(calls[#calls - 1][3].pointer, false)
        equal(calls[#calls - 1][5], 0)
        equal(calls[#calls].name, "ui_copy_image")
        equal(calls[#calls][2], bytes)
        calls, choice = {}, 4
        handlers[thumb].context({ id = thumb })
        equal(calls[#calls].name, "ui_copy")
        equal(calls[#calls][2], photo)

        -- A picture that was restored without a file offers the same single command.
        assert(attachments.set(view, { assert(require("yaca.images").parse(bytes)) }))
        calls, choice = {}, 1
        handlers[view.slots[1].thumb].context({ id = view.slots[1].thumb })
        equal(table.concat(calls[#calls - 1][2], "|"), "Copy")
        equal(calls[#calls].name, "ui_copy_image")

        -- A refusal of Windows is reported with the name of the action, and an unusable clipboard with a fixed text.
        broken.ui_file, choice, calls = true, 1, {}
        handlers[view.input].path_context({ id = view.input, number = 0, data = file })
        equal(calls[#calls].name, "ui_message")
        equal(calls[#calls][2], "Open file")
        equal(calls[#calls][3], "refused")
        equal(calls[#calls][4], "error")
        broken.ui_file, broken.ui_copy_file, choice, calls = false, true, 3, {}
        handlers[view.input].path_context({ id = view.input, number = 0, data = file })
        equal(calls[#calls].name, "ui_message")
        equal(calls[#calls][2], "Copy file")
        equal(calls[#calls][3], "Clipboard unavailable. Try again.")
    end)
    for _, row in ipairs(swapped) do row[1][row[2]] = row[3] end
    i18n.language = language
    assert(ok, err)
end)
