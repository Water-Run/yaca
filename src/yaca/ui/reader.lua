--[[
Author: WaterRun
Date: 2026-12-14
File: reader.lua
Description: Offline, resizable Markdown reader for a local file or the most recent reply. Viewing and copying never call the model or activate embedded links.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local markdown = require("yaca.ui.markdown")
local fsx = require("yaca.fsx")
local sched = require("yaca.sched")
local window = require("yaca.ui.window")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = {}

-- Display a frozen Markdown source and let the user switch between original text and native rendering.
--@param owner integer|table Native owner or tab descriptor.
--@param title string File name or localized reply label.
--@param source string Original text in UTF-8 with LF newlines.
--@param options table|nil Built-in document options, with optional navigation and refresh callbacks.
--@return integer Dialog handle.
--@return function Close callback, also used by the built-in window test.
--@effect Opens an embedded or owned reader and streams large formatted documents to its read-only control in batches.
function M.show(owner, title, source, options)
    local dialog = kit.form(owner, { text = options and title or t("reader"), width = 780, height = 600,
        resize = true, min_width = 456, min_height = 300 })
    local heading = kit.create("label", dialog, { text = title, heading = true, end_ellipsis = true })
    local mode, link, back
    if not options then mode = kit.create("check", dialog, { text = t("reader_source") })
    elseif options.back then
        back = kit.create("button", dialog, { text = options.back, symbol = "prev", left = true, flat = true })
        kit.on(back, "click", options.open)
    elseif options.link then
        link = kit.create("button", dialog, { text = options.link, flat = true, symbol = "next" })
        kit.on(link, "click", options.open)
    end
    local view = { transcript = kit.create("rich", dialog) }
    local status = kit.create("label", dialog, { small = true, rail = true, muted = true, end_ellipsis = true })
    local copy
    if not options then copy = kit.create("button", dialog, { text = t("reader_copy"), symbol = "copy" }) end
    local smaller = kit.create("button", dialog, { text = "−" })
    local restore = kit.create("button", dialog, { text = "100%" })
    local larger = kit.create("button", dialog, { text = "+" })
    native.ui_tip(smaller, t("picture_smaller"))
    native.ui_tip(larger, t("picture_larger"))
    local zoom = 100
    -- Apply a reader-only zoom percentage from the toolbar or application tool.
    --@param value integer Requested percentage.
    --@return boolean True when the value is within the reader's supported range.
    --@effect Keeps the zoom label and the two end stops in sync.
    local function set_zoom(value)
        if value < 80 or value > 150 then return false end
        zoom = value
        if type(owner) == "table" then owner.zoom_value = value end
        native.ui_zoom(view.transcript, zoom, true)
        native.ui_text(restore, zoom .. "%")
        kit.enable(smaller, zoom > 80, restore)
        kit.enable(larger, zoom < 150, restore)
        return true
    end
    if type(owner) == "table" then owner.zoom = set_zoom end
    set_zoom(100)
    -- Apply complete Ctrl+wheel detents through the same actions as toolbar and agent commands.
    --@param event table Signed standard wheel steps from the document under the pointer.
    --@return nil No return value.
    --@effect Keeps the zoom label in step with the rendered size and clamps it to supported limits.
    kit.on(view.transcript, "zoom", function(event)
        set_zoom(math.min(150, math.max(80, zoom + 10 * event.number)))
    end)
    -- Keep reading magnification local to this tab, including source and preview switches.
    --@param event table One of the three zoom commands.
    --@return nil No return value.
    --@effect Zooms the existing RichEdit in place without reparsing Markdown.
    local function magnify(event)
        set_zoom(event.id == restore and 100 or math.min(150, math.max(80, zoom + (event.id == larger and 10 or -10))))
    end
    for _, id in ipairs({ smaller, restore, larger }) do kit.on(id, "click", magnify) end
    local runs, fallback, cancel
    -- Keep the text surface between the heading and bottom action row at any supported DPI.
    --@param event table|nil Native resize notification or nil for initial placement.
    --@return nil No return value.
    --@effect Positions all controls within the current client rectangle.
    local function layout(event)
        local w, h = native.ui_size(dialog)
        local dpi = kit.px(96)
        w, h = (w * 96) // dpi, (h * 96) // dpi
        native.ui_frame(dialog, 0, kit.px(h - 60))
        local gap = (link or back) and 216 or mode and 170 or 20
        kit.place(heading, 20, 12, w - gap - 20, 32)
        if mode then kit.place(mode, w - 156, 14, 140, 28) end
        if link or back then kit.place(link or back, w - 200, 12, 184, 31) end
        kit.place(view.transcript, 20, 58, w - 40, h - 132)
        local x = w - (copy and 323 or 155)
        kit.place(status, 20, h - 42, x - 27, 24)
        kit.place(smaller, x, h - 47, 34, 34)
        kit.place(restore, x + 37, h - 47, 62, 34)
        kit.place(larger, x + 102, h - 47, 34, 34)
        if copy then kit.place(copy, w - 176, h - 48, 156, 36) end
    end
    -- Cancel incomplete painting when the view changes or the reader closes.
    --@param none Uses the pending one-shot timer.
    --@return nil No return value.
    --@effect Unregisters a pending callback before controls can be released.
    local function stop()
        if cancel then cancel() cancel = nil end
    end
    -- Select either the original Markdown or parsed paragraphs.
    --@param event table|nil Mode notification or nil at startup.
    --@return nil No return value.
    --@effect Resets the document and renders in bounded batches, leaving the viewport at the start.
    local function render(event)
        stop()
        window.truncate(view, 0)
        local literal = mode and native.ui_checked(mode)
        if not literal and not runs then
            runs, fallback = markdown.render(source, true, options and options.pictures, options ~= nil)
        end
        local segments = runs
        if literal then
            segments = {}
            local first = 1
            while first <= #source do
                local edge = math.min(#source + 1, first + 8192)
                while edge <= #source and source:byte(edge) & 0xc0 == 0x80 do edge = edge + 1 end
                segments[#segments + 1] = { text = source:sub(first, edge - 1), style = { mono = true, scale = 95 } }
                first = edge
            end
        end
        local index = 1
        -- Yield between run batches on slow systems.
        --@param none Uses the current document and next segment index.
        --@return nil No return value.
        --@effect Appends formatted text or posts a continuation until the document is complete.
        local function batch()
            cancel = nil
            native.ui_reading(view.transcript, true)
            local last = math.min(index + (literal and 3 or 191), #segments)
            window.append_runs(view, segments, index, last)
            index = last + 1
            native.ui_reading(view.transcript, false)
            if index <= #segments then
                native.ui_text(status, string.format("%d%%", 100 * (index - 1) // #segments))
                cancel = sched.after(16, batch)
            else
                native.ui_text(status, t(not literal and fallback and "reader_limit" or "reader_local"))
            end
        end
        batch()
    end
    -- Close this viewer without affecting the active conversation or model permissions.
    --@param event table|nil Close notification or nil for the built-in UI test.
    --@return nil No return value.
    --@effect Cancels deferred work and re-enables the owner.
    local function close(event)
        stop()
        kit.close_modal(dialog)
    end
    -- Copy unrendered Markdown, preserving all link destinations and fenced code.
    --@param event table Copy button notification.
    --@return nil No return value.
    --@effect Writes Unicode text to the clipboard on request.
    local function copy_source(event)
        local copied = native.ui_copy(dialog, (source:gsub("\n", "\r\n")))
        native.ui_text(status, t(copied and "source_copied" or "copy_failed"))
    end
    if copy then kit.on(copy, "click", copy_source) end
    kit.on(dialog, "resize", layout)
    kit.on(dialog, "cancel", close)
    kit.on(dialog, "close", close)
    if mode then
        kit.on(mode, "click", render)
        if type(owner) == "table" then
            -- Return from source before closing the reader with Escape.
            --@param none Uses the local document and its mode switch.
            --@return boolean True after switching back to Markdown.
            --@effect Stops deferred source batches and displays the parsed document.
            function owner.back_step()
                if not native.ui_checked(mode) then return false end
                native.ui_checked(mode, false)
                render()
                native.ui_focus(view.transcript)
                return true
            end
        end
    end
    if options and options.refresh then
        -- Refresh a generated document only when its content actually changed.
        --@param event table Page activation.
        --@return nil No return value.
        --@effect Retains scroll position and parsed runs on ordinary tab switches.
        kit.on(dialog, "reload", function(event)
            local updated = options.refresh()
            if updated == source then return end
            source, runs = updated, nil
            render()
        end)
    end
    layout()
    kit.show_modal(dialog, owner)
    render()
    native.ui_focus(view.transcript)
    return dialog, close
end

-- Open a document selected by the user. Reject binary and truncated input instead of presenting an incomplete file.
--@param owner integer Main window handle.
--@param path string|nil Explicit startup document or nil to open the Windows file picker.
--@param present function|nil Tab host receiving the verified absolute path and text.
--@return nil No return value.
--@effect Reads at most 2 MiB and opens a local viewer or an actionable error dialog.
function M.open(owner, path, present)
    local err
    if not path then path, err = native.ui_markdown_file(owner, t("reader_open")) end
    if path then
        local text, truncated, binary = fsx.read_text(path, 2 * 1024 * 1024)
        if text and not binary and not truncated then
            if present then present(path, text) else M.show(owner, util.basename(path), text) end
            return
        end
        err = text and t("reader_invalid") or truncated
    end
    if err then native.ui_message(owner, t("reader"), tostring(err), "error") end
end

return M
