--[[
Author: WaterRun
Date: 2026-12-12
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
--@return integer Dialog handle.
--@return function Close callback, also used by the built-in window test.
--@effect Opens an embedded or owned reader and streams large formatted documents to its read-only control in batches.
function M.show(owner, title, source)
    local dialog = kit.form(owner, { text = t("reader"), width = 780, height = 600,
        resize = true, min_width = 456, min_height = 300 })
    local heading = kit.create("label", dialog, { text = title, heading = true, end_ellipsis = true })
    local mode = kit.create("check", dialog, { text = t("reader_source") })
    local view = { transcript = kit.create("rich", dialog) }
    local status = kit.create("label", dialog, { small = true, rail = true, muted = true, end_ellipsis = true })
    local copy = kit.create("button", dialog, { text = t("reader_copy"), symbol = "copy" })
    local done = kit.create("button", dialog, { text = t("close"), primary = true })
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
        kit.place(heading, 20, 12, w - 194, 32)
        kit.place(mode, w - 156, 14, 140, 28)
        kit.place(view.transcript, 20, 58, w - 40, h - 132)
        kit.place(status, 20, h - 42, w - 326, 24)
        kit.place(copy, w - 292, h - 48, 156, 36)
        kit.place(done, w - 128, h - 48, 108, 36)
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
        local literal = native.ui_checked(mode)
        if not literal and not runs then runs, fallback = markdown.render(source, true) end
        local segments = literal and { { text = source, style = { mono = true, scale = 95 } } } or runs
        local index = 1
        -- Yield between run batches on slow systems.
        --@param none Uses the current document and next segment index.
        --@return nil No return value.
        --@effect Appends formatted text or posts a continuation until the document is complete.
        local function batch()
            cancel = nil
            local last = math.min(index + 119, #segments)
            while index <= last do
                local run = segments[index]
                window.append(view, run.text, run.style)
                index = index + 1
            end
            if index <= #segments then
                native.ui_text(status, string.format("%d%%", 100 * last // #segments))
                cancel = sched.after(16, batch)
            else
                native.ui_rich_top(view.transcript)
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
    kit.on(copy, "click", function(event)
        local copied = native.ui_copy(dialog, (source:gsub("\n", "\r\n")))
        native.ui_text(status, t(copied and "copied" or "copy_failed"))
    end)
    kit.on(dialog, "resize", layout)
    kit.on(dialog, "cancel", close)
    kit.on(dialog, "close", close)
    kit.on(done, "click", close)
    kit.on(mode, "click", render)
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
