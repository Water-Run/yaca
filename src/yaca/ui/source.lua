--[[
Author: WaterRun
Date: 2026-12-30
File: source.lua
Description: Unicode source buffer with lossless text conversion, delayed syntax coloring, conflict checks and native open and save dialogs, used by the Lua page; the text viewer reuses its lexer.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local ink = require("yaca.ui.ink")
local util = require("yaca.util")
local sched = require("yaca.sched")
local t = require("yaca.i18n").t
local M = { limit = 2097152 }
local codec = require("yaca.text")

-- Decode a complete small source file. Unsupported data remains untouched.
--@param raw string Original file bytes.
--@param preferred string|nil Explicit reopen encoding, or nil for automatic detection.
--@return table|nil Normalized editor state with original bytes, encoding and line ending.
--@return string|nil Localizable diagnostic when opening fails.
function M.decode(raw, preferred)
    if #raw > M.limit then return nil, "code_limit" end
    local text, encoding = codec.decode(raw, preferred)
    if not text then return nil, "code_unrepresentable" end
    local newline = text:match("\r\n") or text:match("[\n\r]") or "\r\n"
    return { text = util.lf(text), raw = raw, encoding = encoding, newline = newline }
end

-- Write one edited generation using the original encoding and a checked, atomic file replacement.
--@param state table Original document metadata.
--@param path string Destination selected by the user.
--@param text string Normalized UTF-8 source.
--@return table|nil New document state after saving.
--@return string|nil Diagnostic on conflict or conversion failure.
--@effect Refuses changed, missing or linked originals. Does not create a partial output on failure.
function M.write(state, path, text)
    local same = state.path and state.path:lower() == path:lower()
    local entry = native.fs_stat(path)
    if entry and (entry.reparse or entry.dir) then return nil, "code_conflict" end
    if same and (not entry or native.fs_read(path, M.limit + 1) ~= state.raw) then return nil, "code_conflict" end
    local bytes = text:gsub("\n", state.newline or "\r\n")
    if same and text == state.text then bytes = state.raw
    elseif same then bytes = codec.encode(bytes, state.encoding) end
    if not bytes then return nil, "code_unrepresentable" end
    local record, problem = M.decode(bytes, same and state.encoding or nil)
    if not record then return nil, problem end
    local ok, err = native.fs_write(path, bytes, not entry, same and native.sha256(state.raw) or nil, nil, true)
    if not ok then return nil, err end
    record.path = path
    return record
end

-- Convert exact token positions to UTF-16 character offsets without changing whitespace.
--@param text string UTF-8 document normalized to LF.
--@param language string File extension selecting the shared language lexer.
--@return table Visible syntax runs. Large documents stay editable without an unbounded formatting pass.
function M.tokens(text, language)
    local spans, offset = {}, 0
    local state = {}
    if #text > 262144 then return spans end
    for line in (text .. "\n"):gmatch("(.-)\n") do
        if #line > 8192 then return {} end
        for _, part in ipairs(ink.line(line, false, true, language, state)) do
            local style = part.style
            local length = utf8.len(part.text) or 0
            local _, supplementary = part.text:gsub("[\240-\244]", "")
            local last = math.min(offset + length + supplementary, #text)
            if style.color and style.color ~= ink.body and last > offset then
                spans[#spans + 1] = { offset, last, style.color[1], style.color[2], style.bold and 1 or 0, style.italic and 1 or 0 }
                if #spans >= 4096 then return spans end
            end
            offset = last
        end
    end
    return spans
end

-- Bind a source buffer to an editor tab or a manual interpreter pane.
--@param owner table Page holding dirty state and the main window.
--@param form integer Form containing the source field.
--@param language string|nil Fixed language for the interpreter, or inferred from the file extension.
--@return table Source field, status label and editing operations.
--@effect Installs bounded, delayed text analysis and preserves the original file until the user explicitly saves.
function M.buffer(owner, form, language)
    local view = { edit = kit.create("rich", form, { code = true, mono = true }),
        status = kit.create("label", form, { small = true, muted = true, ellipsis = true }) }
    local gutter = kit.create("gutter", form, { buddy = view.edit })
    local state, cancel = { text = "", encoding = "UTF-8", newline = "\r\n" }
    -- Align the non-editable line numbers beside this source field.
    --@param x integer Logical left edge.
    --@param y integer Logical top edge.
    --@param width integer Combined width.
    --@param height integer Available height.
    --@return nil No return value.
    --@effect Keeps the same viewport height for the two peer windows.
    function view.place(x, y, width, height)
        kit.place(gutter, x, y, 57, height)
        kit.place(view.edit, x + 57, y, width - 57, height)
    end
    -- Read exactly the current source without exposing it to the model.
    --@param none Uses this buffer's editable RichEdit.
    --@return string UTF-8 text with normalized newlines.
    function view.text() return util.lf(native.ui_text(view.edit)) end
    -- Resolve a close or restart against actual text even before the delayed highlighting pass.
    --@param none Captures this editor and its last accepted file snapshot.
    --@return boolean True only for content different from that snapshot.
    --@effect Reads the live control without modifying the native undo stack or the pending paint timer.
    function owner.has_edits() return view.text() ~= state.text end
    -- Update the file status and apply the shared lexer while preserving native undo.
    --@param none Uses the current document.
    --@return nil No return value.
    --@effect Colors text only and synchronizes the close guard.
    local function paint()
        if cancel then cancel() cancel = nil end
        local text = view.text()
        local ext = language or (state.path and ink.language(state.path)) or "lua"
        native.ui_tokens(view.edit, M.tokens(text, ext:lower()))
        owner.dirty = text ~= state.text
        kit.work()
        local _, lines = text:gsub("\n", "")
        native.ui_text(view.status, (owner.dirty and "* " or "") .. (state.path or t("code_new")) ..
            "    " .. state.encoding .. "    " .. t("code_lines", lines + 1))
    end
    -- Cancel pending highlighting before destroying the underlying native window.
    --@param none Uses this page's pending timer.
    --@return nil No return value.
    --@effect Retires the delayed callback.
    function view.close()
        if cancel then cancel() cancel = nil end
    end
    -- Protect dirty text even during a burst of keystrokes.
    --@param event table User edit or palette update.
    --@return nil No return value.
    --@effect Combines text analysis and highlighting into one idle pass.
    local function edited(event)
        -- Showing the page or a new file reports a change too, although nobody has written anything.
        if event.type == "change" and not owner.dirty and owner.has_edits() then
            owner.dirty = true
            kit.work()
        end
        view.close()
        cancel = sched.after(180, paint)
    end
    -- Start a new buffer or open a file after explicit confirmation.
    --@param empty boolean True for a blank document.
    --@param file string|nil Known local path to open without another chooser.
    --@param encoding string|nil Explicit reinterpretation of the original on-disk bytes.
    --@return nil No return value.
    --@effect Reads only a user-selected file and never executes its contents.
    function view.open(empty, file, encoding)
        if view.text() ~= state.text and native.ui_message(owner.root, t("editor_title"), t("code_discard"), "yesno") ~= "yes" then return end
        local record = { text = "", encoding = "UTF-8", newline = "\r\n" }
        if not empty then
            local path, err = file
            if not path then path, err = native.ui_markdown_file(owner.root, t("code_open"), language or "source") end
            if not path then
                if err then native.ui_message(owner.root, t("code_open"), err, "error") end
                return
            end
            local raw, problem = native.fs_read(path, M.limit + 1)
            if raw then record, problem = M.decode(raw, encoding) else record = nil end
            if not record then native.ui_message(owner.root, t("code_open"), t(tostring(problem)), "error") return end
            record.path = path
        end
        state = record
        if view.encoding then view.encoding(state.encoding, state.path) end
        native.ui_text(view.edit, state.text)
        native.ui_rich_top(view.edit)
        paint()
        native.ui_focus(view.edit)
    end
    -- Save to the known current file or a path explicitly confirmed by the user.
    --@param as boolean True to request a new destination.
    --@return nil No return value.
    --@effect Reports conflicts and leaves unsaved edits available for another try.
    function view.save(as)
        local path, issue = state.path
        if as or not path then path, issue = native.ui_markdown_file(owner.root, t("code_as"), "save") end
        if not path then
            if issue then native.ui_message(owner.root, t("code_save"), issue, "error") end
            return
        end
        local record, err = (view.publish or M.write)(state, path, view.text())
        if record then
            state = record
            if view.encoding then view.encoding(state.encoding, state.path) end
            paint()
        else native.ui_message(owner.root, t("code_save"), t(tostring(err)), "error") end
    end
    -- Reopen saved bytes using a deliberately chosen encoding, protecting an unsaved draft.
    --@param encoding string Name of the selected text encoding.
    --@return nil No return value.
    --@effect Restores the actual encoding in the chooser if the user cancels.
    function view.reopen(encoding)
        if state.path then view.open(false, state.path, encoding) end
        if view.encoding then view.encoding(state.encoding, state.path) end
    end
    -- Save with Ctrl+S from this specific buffer.
    --@param event table Native command notification.
    --@return nil No return value.
    --@effect Preserves the existing file unless validation succeeds.
    kit.on(view.edit, "save", function(event) view.save(false) end)
    kit.on(view.edit, "change", edited)
    kit.on(view.edit, "restyle", edited)
    paint()
    return view
end

return M
