--[[
Author: WaterRun
Date: 2026-12-13
File: markdown.lua
Description: Render the embedded MD4C event stream to native RichEdit runs. The chat, side answers and document reader share nested styles, tables, lists, diagnostics and fenced code.
]]

local native = require("yaca.native")
local ink = require("yaca.ui.ink")
local util = require("yaca.util")
local M = {}

local styles = {
    em = { italic = true }, strong = { bold = true }, del = { strike = true, color = ink.muted },
    ins = { underline = true, color = ink.green }, mark = { bold = true, color = ink.yellow, back = ink.highlight },
    code = { mono = true, back = ink.path, color = ink.sky, scale = 96 },
    a = { color = ink.sky, underline = true }, image = { color = ink.purple, italic = true },
    quote = { italic = true, color = ink.muted }, th = { mono = true, bold = true, color = ink.indigo, back = ink.code },
    td = { mono = true }, footnote = { color = ink.muted, scale = 92 },
}
local alert_colors = { note = ink.sky, tip = ink.green, important = ink.purple, warning = ink.orange, caution = ink.red }

-- Compose a style without mutating shared palette entries.
--@param parent table Current formatting attributes.
--@param changes table Fields introduced by this nested span.
--@return table Merged style.
local function combine(parent, changes)
    local style = {}
    for k, v in pairs(parent) do style[k] = v end
    for k, v in pairs(changes) do style[k] = v end
    return style
end

-- Count approximate monospace cells, retaining full-width CJK alignment.
--@param text string UTF-8 cell content.
--@return integer Display columns, excluding common combining marks.
local function columns(text)
    local width = 0
    for _, c in utf8.codes(text) do
        if c >= 0x1100 and (c <= 0x115f or c >= 0x2e80 and c <= 0xa4cf
            or c >= 0xac00 and c <= 0xd7a3 or c >= 0xf900 and c <= 0xfaff
            or c >= 0xff01 and c <= 0xff60 or c >= 0x1f300) then width = width + 2
        elseif c < 0x300 or c > 0x36f then width = width + 1 end
    end
    return width
end

-- Align all cells after measuring a table. Keep each cell's styled runs intact.
--@param rows table Parsed rows containing cells and their segment lists.
--@param out table Parent document runs.
--@return nil No return value.
--@effect Appends aligned heading and body rows to out.
local function table_rows(rows, out)
    local widths = {}
    for _, row in ipairs(rows) do
        for i, cell in ipairs(row) do
            cell.width = 0
            for _, part in ipairs(cell) do cell.width = cell.width + columns(part.text) end
            widths[i] = math.min(56, math.max(widths[i] or 0, cell.width))
        end
    end
    for _, row in ipairs(rows) do
        for i, cell in ipairs(row) do
            local gap = math.max(0, widths[i] - cell.width)
            local left = cell.align == 3 and gap or cell.align == 2 and gap // 2 or 0
            if left > 0 then out[#out + 1] = { text = string.rep(" ", left), style = cell.style } end
            for _, part in ipairs(cell) do out[#out + 1] = part end
            if i < #row then
                out[#out + 1] = { text = string.rep(" ", gap - left + 3), style = cell.style }
            end
        end
        out[#out + 1] = { text = "\n", style = {} }
    end
end

-- Decode a numeric entity that was not in the named entity table.
--@param text string Entity including the ampersand and terminator.
--@return string Unicode character, replacement character for an invalid scalar or the original name.
local function entity(text)
    local code = tonumber(text:match("^&#(%d+);$") or "") or tonumber(text:match("^&#[Xx](%x+);$") or "", 16)
    if not code then return text end
    if code <= 0 or code > 0x10ffff or code >= 0xd800 and code <= 0xdfff then return "�" end
    return utf8.char(code)
end

-- Translate balanced parser events using explicit stacks for nested emphasis and lists.
--@param text string Markdown source, using LF line endings.
--@param plain boolean|nil Use the uncolored standard Markdown viewer with no extra emphasis syntax.
--@param pictures table|nil Trusted in-memory image destinations supplied only by the built-in guide.
--@param reference boolean|nil Retain paired code and heading colors in built-in reference pages.
--@return table Text segments containing text and style tables. Oversized input falls back to literal source.
--@return string|nil Explanation of any parser fallback.
function M.render(text, plain, pictures, reference)
    local events, reason = native.markdown(text, plain)
    if not events then return { { text = text, style = { mono = true } } }, reason end
    local out, parents, lists, style = {}, {}, {}, {}
    local rows, cell, code, language, destination, label
    local at_start, item_start = true, false
    -- Add text to the current document or table cell, coalescing same-style fragments.
    --@param value string Literal display text.
    --@param extra table|nil Additional formatting for this fragment.
    --@return nil No return value.
    --@effect Appends a run and records line state for subsequent paragraph breaks.
    local function emit(value, extra)
        if value == "" then return end
        if label then
            label[#label + 1] = value
            if pictures and pictures[destination] and not cell then return end
        end
        local target = cell or out
        local format = extra and combine(style, extra) or style
        local last = target[#target]
        if last and last.style == format and #last.text < 4096 then
            last.text = last.text .. value
        else
            target[#target + 1] = { text = value, style = format }
        end
        at_start, item_start = value:sub(-1) == "\n", false
    end
    -- Finish an open paragraph without doubling nested list and quote separators.
    --@param none Uses the current line state.
    --@return nil No return value.
    --@effect Appends a single line break only when needed.
    local function newline()
        if not at_start then emit("\n") end
    end
    for _, event in ipairs(events) do
        local key, value = event[1], event[2]
        if key == "text" or key == "raw" or key == "entity" then
            if code then code[#code + 1] = value
            elseif key == "entity" then emit(entity(value))
            elseif key == "raw" and value:lower():match("^<br%s*/?>$") then newline()
            elseif key == "raw" then emit(value, { color = ink.muted, mono = true })
            else emit(value) end
        elseif key == "soft" then emit(" ")
        elseif key == "br" then emit("\n")
        elseif key:sub(1, 1) ~= "/" then
            parents[#parents + 1] = style
            if styles[key] then style = combine(style, styles[key]) end
            if key == "code" and cell then style.scale = 100 end
            if reference and (key == "th" or key == "code") then style.back = nil end
            if key == "p" or key == "h" then
                if not item_start then newline() end
                if key == "h" then
                    if reference and #out > 0 then emit("\n", { scale = 55 }) end
                    local scales = { 134, 120, 110, 105, 100, 96 }
                    style = combine(style, { bold = true, scale = scales[value], color = ink.body })
                end
            elseif key == "quote" or key == "alert" then
                newline()
                style = combine(style, { indent = (style.indent or 0) + 14 })
                if key == "alert" then
                    emit(value:upper(), { color = alert_colors[value:lower()] or ink.indigo, bold = true })
                    newline()
                else
                    emit("│ ", { color = ink.sky, bold = true })
                    item_start = true
                end
            elseif key == "ol" or key == "ul" then
                newline()
                lists[#lists + 1] = { number = value }
            elseif key == "li" then
                newline()
                local list = lists[#lists]
                local marker = list.number and (list.number .. ". ") or "• "
                if list.number then list.number = list.number + 1 end
                style = combine(style, { indent = math.min(136, (style.indent or 0) + 14) })
                if value ~= nil then marker = value and "[x] " or "[ ] " end
                emit(marker, { color = value == nil and ink.indigo or value and ink.green or ink.gold, bold = true })
                item_start = true
            elseif key == "hr" then
                newline()
                emit(string.rep("─", 28) .. "\n", { color = ink.muted })
            elseif key == "pre" then
                newline()
                code, language = {}, value:lower()
            elseif key == "a" or key == "image" then
                if key == "image" and not (pictures and pictures[value]) then emit("▧ ") end
                destination, label = value, {}
            elseif key == "ref" or key == "footnote" then
                if key == "footnote" then newline() end
                emit("[" .. value .. "]", { color = ink.sky, bold = true, scale = 88 })
                if key == "footnote" then emit(" ") item_start = true end
            elseif key == "table" then newline() rows = {}
            elseif key == "tr" then rows[#rows + 1] = {}
            elseif key == "td" or key == "th" then
                cell = { style = style, align = value }
                local row = rows[#rows]
                row[#row + 1] = cell
            end
        else
            if key == "/pre" then
                local block = table.concat(code)
                if plain then
                    emit(block .. (block:sub(-1) == "\n" and "" or "\n"), { mono = true, indent = 12 })
                else
                    for _, line in ipairs(util.lines(block)) do
                        for _, part in ipairs(ink.line(line, false, true, language)) do emit(part.text, part.style) end
                    end
                end
                code = nil
            elseif key == "/ul" or key == "/ol" then
                lists[#lists] = nil
                newline()
            elseif key == "/li" or key == "/p" or key == "/quote" or key == "/alert"
                or key == "/h" or key == "/footnote" then newline()
            elseif key == "/th" or key == "/td" then cell = nil
            elseif key == "/table" then
                table_rows(rows, out)
                rows, at_start = nil, true
            end
            style = table.remove(parents)
            if key == "/a" or key == "/image" then
                local shown = table.concat(label or {})
                label = nil
                if pictures and pictures[destination] and not cell then
                    out[#out + 1] = { image = pictures[destination], text = shown, style = { italic = true, scale = 90 } }
                    at_start = true
                elseif destination and destination ~= "" and shown ~= destination and #destination <= 2048 then
                    emit(" (" .. destination .. ")", { color = ink.muted, italic = true, scale = 92 })
                end
                destination = nil
            end
        end
    end
    if plain and not reference then
        for _, part in ipairs(out) do
            local copy = combine(part.style, {})
            copy.color, copy.back = nil, nil
            part.style = copy
        end
    end
    return out
end

return M
