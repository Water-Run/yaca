--[[
Author: WaterRun
Date: 2027-01-02
File: attachments.lua
Description: Per-conversation picture drafts, file and clipboard intake, attachment context menus, previews and bounded static illustrations in saved chat history.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local images = require("yaca.images")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = {}

--@metatable sources Absolute paths of the local files that pictures were read from, by picture.
--@field __mode string Weak keys release the path together with the picture that no longer exists.
local sources = setmetatable({}, { __mode = "k" })

-- Editor commands of the main menu, in the order of their native command numbers.
local EDIT = { "edit_undo", "edit_cut", "edit_copy", "edit_paste", "edit_delete", "edit_all" }

-- Show one local picture without launching an external viewer or writing a temporary file.
--@param view table Owning conversation window.
--@param picture table Validated in-memory image.
--@return nil No return value.
--@effect Opens a transient preview and restores the composer on dismissal.
local function preview(view, picture)
    local caption = t("image_preview") .. "    " .. picture.width .. " × " .. picture.height
        .. "    " .. util.format_size(#picture.bytes)
    local form = kit.form(view.window, { text = caption, width = 730, height = 518, resize = true,
        min_width = 280, min_height = 190 })
    local image = kit.create("button", form, { flat = true, text = t("image_close") })
    native.ui_picture(image, picture.bytes)
    -- Leave a narrow frame around the whole image.
    --@param w integer Available width in logical pixels.
    --@param h integer Available height in logical pixels.
    --@return nil No return value.
    --@effect Sizes the preview while preserving the source aspect ratio during painting.
    kit.reflow(form, function(w, h) kit.place(image, 5, 5, w - 10, h - 10) end)
    -- Discard the preview, retaining the attachment owned by the draft or history.
    --@param event table Close, key or image click event.
    --@return nil No return value.
    --@effect Destroys only this transient window.
    local function close(event) kit.close_modal(form) end
    for _, event in ipairs({ "close", "ok", "cancel" }) do kit.on(form, event, close) end
    kit.on(image, "click", close)
    kit.show_modal(form, view.window)
    native.ui_focus(image)
end

-- Say why an action on an attachment did not happen.
--@param view table Owning conversation window.
--@param key string Name of the action among the interface strings.
--@param err any|nil Windows message, or nil when the clipboard could not be used.
--@return nil No return value.
--@effect Opens one message box above the conversation, titled without the mnemonic of the menu.
local function refuse(view, key, err)
    local title = t(key):gsub("&", "")
    if err then kit.failed(view.window, title, err)
    else native.ui_message(view.window, title, t("copy_failed"), "error") end
end

-- Carry out one chosen action on the file of an attachment.
--@param view table Owning conversation window.
--@param path string Absolute path of an existing file or folder.
--@param choice integer One-based position in the file menu.
--@param folder boolean The path names a folder rather than a file.
--@return nil No return value.
--@effect Opens, locates or copies the file and reports a failure of Windows.
local function act(view, path, choice, folder)
    if choice == 1 or choice == 2 then
        local ok, err = native.ui_file(view.window, path, choice == 1 and "open" or folder and "folder" or "locate")
        if not ok then refuse(view, choice == 1 and "attach_open" or "attach_locate", err) end
    elseif choice == 3 then
        if not native.ui_copy_file(view.window, path) then refuse(view, "attach_copy_file") end
    elseif choice == 4 then
        if not native.ui_copy(view.window, path) then refuse(view, "attach_copy_path") end
    end
end

-- Offer the actions of one attachment and carry out the choice.
--@param view table Owning conversation window.
--@param anchor integer Control that the menu belongs to.
--@param path string|nil Absolute path of the attachment's file, nil for a picture without one.
--@param picture table|nil Picture to put back on the clipboard, nil for a path in the composer.
--@param pointer boolean Open the menu at the pointer instead of below the control.
--@return nil No return value.
--@effect Opens a file menu with the editor's commands in a submenu, or a single Copy for a clipboard picture, and acts only on a choice.
local function offer(view, anchor, path, picture, pointer)
    local captions, disabled = { t("action_copy") }, {}
    local folder = false
    if path then
        local info = native.fs_stat(path)
        folder = info and info.dir or false
        captions = { t("attach_open"), t("attach_locate"), t("attach_copy_file"), t("attach_copy_path") }
        if folder then disabled[1] = 1 end
        if not picture then
            captions[5] = ""
            for id, key in ipairs(EDIT) do
                captions[5 + id] = t(key)
                if not native.ui_edit(view.window, 1400 + id, false) then disabled[#disabled + 1] = 5 + id end
            end
        end
    end
    local choice = native.ui_popup(anchor, captions, { pointer = pointer, disabled = disabled }, nil,
        path and not picture and 6 or 0, t("menu_edit"))
    if choice == 0 then return end
    if not path then
        if not native.ui_copy_image(view.window, picture.bytes) then refuse(view, "action_copy") end
    elseif choice <= 4 then act(view, path, choice, folder)
    elseif choice > 5 then native.ui_edit(view.window, 1400 + choice - 5, true) end
end

-- Create a pair of accessible controls for a single picture on first use.
--@param view table Conversation view with a picture strip.
--@param index integer Slot in the current immutable draft list.
--@return table Thumbnail and remove button.
--@effect Routes clicks to the current contents of the slot.
local function slot(view, index)
    local thumb = kit.create("button", view.page, { text = t("image_preview") .. " " .. index, flat = true, context = true })
    local remove = kit.create("button", view.page, { text = t("image_remove") .. " " .. index, symbol = "close", tab = 3 })
    -- Open the image currently assigned to this slot.
    --@param event table Thumbnail click.
    --@return nil No return value.
    --@effect Opens a preview without consuming the draft.
    kit.on(thumb, "click", function(event)
        if view.images and view.images[index] then preview(view, view.images[index]) end
    end)
    -- Offer the actions of the picture currently assigned to this slot.
    --@param event table Right-click on the thumbnail.
    --@return nil No return value.
    --@effect Opens the file menu of a local picture, or a single Copy for a picture that came from the clipboard.
    kit.on(thumb, "context", function(event)
        local picture = view.images and view.images[index]
        if picture then offer(view, thumb, sources[picture], picture, event.data ~= "key") end
    end)
    -- Copy the remaining references so an already queued message cannot be changed.
    --@param event table Remove button activation.
    --@return nil No return value.
    --@effect Drops one unsent attachment and returns focus to the editor.
    kit.on(remove, "click", function(event)
        if not view.images or not view.images[index] then return end
        local next_set = { table.unpack(view.images) }
        table.remove(next_set, index)
        M.set(view, #next_set > 0 and next_set or nil)
        native.ui_focus(view.input)
    end)
    return { thumb = thumb, remove = remove }
end

-- Update the picture strip without decoding untouched thumbnails again.
--@param view table Owning conversation view.
--@param list table|nil Validated draft pictures or nil to clear.
--@return boolean False if a newly selected file could not be decoded.
--@effect Adjusts layout, pending-work markers and the state of the add button.
function M.set(view, list)
    if view.images == list then return true end
    local previous = view.images
    local limit = math.max(#view.slots, list and #list or 0)
    for i = 1, limit do
        local row = view.slots[i] or slot(view, i)
        view.slots[i] = row
        local picture = list and list[i]
        if row.picture ~= picture then
            if picture and not native.ui_picture(row.thumb, picture.bytes, true) then
                -- Roll back any earlier thumbnails modified in this batch so UI slots stay matched to view.images.
                for j = 1, i do
                    local back = view.slots[j]
                    local old = previous and previous[j]
                    if back.picture ~= old then
                        if old then
                            native.ui_picture(back.thumb, old.bytes, true)
                            native.ui_tip(back.thumb, t("image_preview") .. "    " .. old.width .. " × " .. old.height
                                .. "    " .. util.format_size(#old.bytes))
                        else
                            native.ui_picture(back.thumb, 0)
                        end
                        back.picture = old
                    end
                    native.ui_show(back.thumb, old ~= nil)
                    native.ui_show(back.remove, old ~= nil)
                end
                return false
            end
            if not picture then native.ui_picture(row.thumb, 0) end
            row.picture = picture
            if picture then
                native.ui_tip(row.thumb, t("image_preview") .. "    " .. picture.width .. " × " .. picture.height
                    .. "    " .. util.format_size(#picture.bytes))
            end
        end
        native.ui_show(row.thumb, picture ~= nil)
        native.ui_show(row.remove, picture ~= nil)
    end
    view.images = list
    view.arrange_photos(view)
    view.suggest(true)
    return true
end

-- Budget one image against this chat's draft and any messages that may be returned on stop.
--@param view table Conversation owning this draft.
--@param data string|nil Bounded local picture.
--@return table|nil New picture list ending with the candidate, without changing the draft.
--@return string|nil Localized failure key for a missing, invalid or excessive image.
function M.prepare(view, data)
    local list, problem = images.add(view.images, data)
    if list and math.max(list[#list].width, list[#list].height) > images.edge then return nil, "image_large" end
    if list then
        local count, bytes = #list, 0
        for _, item in ipairs(list) do bytes = bytes + #item.bytes end
        local agent = view.chat_tab.chat.agent
        for _, pending in ipairs({ agent.guides, agent.queue, agent.inserts or {}, {agent.initial} }) do
            for _, entry in ipairs(pending) do
                if type(entry) == "table" then
                    for _, item in ipairs(entry.images or {}) do count, bytes = count + 1, bytes + #item.bytes end
                end
            end
        end
        if count > images.limit or bytes > images.total then return nil, "image_limit" end
    end
    return list, problem
end

-- Add a picture without sending it.
--@param view table Conversation owning this draft.
--@param data string|nil Bounded file, desktop snapshot or clipboard PNG.
--@param path string|nil Absolute path of the local file the picture was read from, nil for the clipboard.
--@return boolean True if the user can now inspect the new thumbnail.
--@effect Reports unsupported input without changing the previous draft or network state. The path is remembered only
-- while the picture exists in memory and is never saved with the conversation.
function M.add(view, data, path)
    local list, problem = M.prepare(view, data)
    if list and not M.set(view, list) then problem = "image_invalid" end
    if list and not problem and path then sources[list[#list]] = path end
    if problem then native.ui_message(view.window, t("image_add"), t(problem), "error") end
    native.ui_focus(view.input)
    return problem == nil
end

-- Bind only the primary composer and its own transcript to image actions.
--@param view table Chat controls.
--@param tab table Owning tab and agent.
--@param arrange function Standard chat layout entry point.
--@return nil No return value.
--@effect Installs a file chooser, a user-initiated paste handler and history previews.
function M.mount(view, tab, arrange)
    view.slots, view.chat_tab, view.arrange_photos = {}, tab, arrange
    view.attach = kit.create("button", view.page, { text = t("add_content"), symbol = "plus", tab = 3,
        tip = t("add_content_tip") })
    view.image_note = kit.create("label", view.page, { text = t("image_note"), muted = true, small = true })
    native.ui_show(view.image_note, false)
    -- Report a failed shell drop without sending a partial path list.
    --@param event table Native drop or paste error.
    --@return nil No return value.
    --@effect Shows the supported limits and keeps the existing message editable.
    kit.on(view.input, "path_error", function(event)
        native.ui_message(view.window, t("file_path_add"), t("file_path_limit"), "error")
    end)
    -- Present both actions above the toolbar, keeping path insertion available at the image limit.
    --@param event table Add button activation.
    --@return nil No return value.
    --@effect Inserts a quoted path or reads an image. Cancellation retains the editor selection.
    kit.on(view.attach, "click", function(event)
        local full = view.images and #view.images >= images.limit
        local choice = native.ui_popup(view.attach, { t("image_add") .. "…", t("file_path_add") .. "…" },
            { above = true, disabled = full and 1 or 0 }, { "photo", "file" })
        native.ui_focus(view.input)
        if choice == 0 or choice == 1 and full then return end
        local title = t(choice == 1 and "image_add" or "file_path_add")
        local path, reason = native.ui_markdown_file(view.window, title, choice == 1 and "picture" or "path")
        if reason then native.ui_message(view.window, title, reason, "error") end
        native.ui_focus(view.input)
        if not path then return end
        if choice == 2 then
            if not native.ui_insert_path(view.input, path) then
                native.ui_message(view.window, title, t("file_path_limit"), "error")
            end
            return
        end
        local info = native.fs_stat(path)
        if not info or info.dir or info.size > images.bytes then
            native.ui_message(view.window, t("image_add"), t(info and "image_large" or "image_invalid"), "error")
            return
        end
        M.add(view, native.fs_read(path, images.bytes + 1), path)
    end)
    -- Offer the file actions of a path in the composer, keeping the editor's own commands in a submenu.
    --@param event table Right-click on a quoted path of an existing file or folder, with the path as its data.
    --@return nil No return value.
    --@effect Opens the menu at the pointer, or below the composer for the keyboard menu key.
    kit.on(view.input, "path_context", function(event)
        offer(view, view.input, event.data, nil, event.number == 0)
    end)
    -- A native paste event carries the sequence number, never the shared clipboard handle.
    --@param event table User paste request from this composer.
    --@return nil No return value.
    --@effect Adds a bitmap only if it is still the one the user requested.
    kit.on(view.input, "paste_image", function(event)
        M.add(view, native.ui_paste_image(view.input, event.number))
    end)
    -- Look up only positions registered by this conversation's own image renderer.
    --@param event table Click on a static picture inside the transcript.
    --@return nil No return value.
    --@effect Opens a full-size preview when the position still exists.
    kit.on(view.transcript, "figure", function(event)
        local item = view.pictures and view.pictures[event.number]
        if item then preview(view, item) end
    end)
end

-- Insert a small static picture without handing a local file name to RichEdit.
--@param view table Conversation with an active document transaction.
--@param item table Validated user image.
--@return boolean True if a clickable illustration was inserted.
--@effect Records the exact document offset for subsequent preview clicks.
function M.inline(view, item)
    local width = math.min(kit.px(248), math.max(1, math.floor(kit.px(136) * item.width / item.height)))
    local offset = native.ui_inline(view.transcript, item.bytes, width)
    if not offset then return false end
    view.pictures = view.pictures or {}
    view.pictures[offset] = item
    return true
end

return M
