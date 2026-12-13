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
    code = { mono = true, back = ink.code, color = ink.indigo, scale = 92, inline_code = true },
    a = { color = ink.sky, underline = true }, image = { color = ink.purple, italic = true },
    quote = { color = ink.muted, bar = ink.rule }, th = { bold = true, color = ink.indigo },
    td = {}, footnote = { color = ink.muted, scale = 92 },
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

-- Keep an entire table in one insertion so measured columns survive batch boundaries.
--@param rows table MD4C rows with a list of styled runs per cell.
--@param out table Destination document segments.
--@return nil No return value.
--@effect Retains a delimited text representation for older controls and oversized tables.
local function table_rows(rows, out)
    if #rows == 0 or #rows[1] == 0 then return end
    local grid, lines = {}, {}
    for r, row in ipairs(rows) do
        local cells = {}
        for c, cell in ipairs(row) do
            local text = {}
            if #cell == 0 then cell[1] = { text = " ", style = cell.style } end
            for k, part in ipairs(cell) do
                local value = part.text:gsub("[\t\r\n]", " ")
                local style = combine(part.style, { column = k == 1 and c or 0, align = cell.align or 0 })
                grid[#grid + 1] = { text = value, style = style }
                text[k] = value
            end
            cells[c] = table.concat(text)
        end
        lines[r] = "│ " .. table.concat(cells, " │ ") .. " │"
    end
    out[#out + 1] = { text = table.concat(lines, "\n") .. "\n", style = { mono = true },
        grid = grid, columns = #rows[1] }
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

-- Keep fenced source separate from normal paragraphs, including its internal whitespace and blank lines.
--@param out table Document run array.
--@param source string Literal source returned by MD4C.
--@param language string Language token, empty for an unlabelled or indented block.
--@return nil No return value.
--@effect Adds a bounded, independently styled block. The unmodified text remains available to older controls.
local function fence(out, source, language)
    local lines = util.lines(source)
    local parts = {}
    local label = language:match("^[%w%+%#%.%-_]+$") and language:sub(1, 32) or ""
    if label ~= "" and label ~= "text" and label ~= "plaintext" then
        parts[1] = { text = label:lower() .. "\n", style = { mono = true, scale = 84, color = ink.muted, back = ink.panel } }
    end
    local detailed = #source <= 192 * 1024 and #lines <= 2000
    local state = {}
    for _, line in ipairs(lines) do
        if detailed and #line < 8192 and #parts < 12000 then
            for _, part in ipairs(ink.line(line, false, true, language, state)) do
                if part.style.back == ink.code then part.style.back = ink.panel end
                parts[#parts + 1] = part
            end
        else
            parts[#parts + 1] = { text = line .. "\n", style = { mono = true, color = ink.body, scale = 96 } }
        end
    end
    local last = parts[#parts]
    if last and last.text:sub(-1) == "\n" then
        last.text = last.text:sub(1, -2)
        if last.text == "" then parts[#parts] = nil end
    end
    if #parts == 0 then parts[1] = { text = " ", style = { mono = true } } end
    out[#out + 1] = { text = source:sub(-1) == "\n" and source or source .. "\n", style = { mono = true, indent = 12 },
        language = language, fence = parts }
end

-- Translate balanced parser events using explicit stacks for nested emphasis and lists.
--@param text string Markdown source, using LF line endings.
--@param plain boolean|nil Use standard Markdown without additional emphasis extensions.
--@param pictures table|nil Trusted in-memory image destinations supplied only by the built-in guide.
--@param reference boolean|nil Retain paired code and heading colors in built-in reference pages.
--@return table Text segments containing text and style tables. Oversized input falls back to literal source.
--@return string|nil Explanation of any parser fallback.
function M.render(text, plain, pictures, reference)
    local events, reason = native.markdown(text, plain)
    if not events then return { { text = text, style = { mono = true } } }, reason end
    local out, parents, lists, style = {}, {}, {}, {}
    local rows, cell, code, language, destination, label
    local at_start, item_start, soft = true, false, false
    -- Add text to the current document or table cell, coalescing same-style fragments.
    --@param value string Literal display text.
    --@param extra table|nil Additional formatting for this fragment.
    --@return nil No return value.
    --@effect Appends a run and records line state for subsequent paragraph breaks.
    local function emit(value, extra)
        if value == "" then return end
        local target = cell or out
        local last = target[#target]
        if soft then
            soft = false
            local previous = last and last.text or ""
            local tail = utf8.offset(previous, -1)
            local left = tail and utf8.codepoint(previous, tail) or 0
            local right = utf8.codepoint(value)
            if not at_start and value:sub(1, 1) ~= "\n" and not
                (left >= 0x2e80 and left <= 0xffef and right >= 0x2e80 and right <= 0xffef) then
                if last and last.style == style and not last.grid then value = " " .. value
                else
                    target[#target + 1] = { text = " ", style = {} }
                    last = nil
                end
            end
        end
        if label then
            label[#label + 1] = value
            if pictures and pictures[destination] and not cell then return end
        end
        local format = extra and combine(style, extra) or style
        if last and not last.grid and last.style == format and #last.text < 4096 then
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
        elseif key == "soft" then soft = true
        elseif key == "br" then emit("\n")
        elseif key:sub(1, 1) ~= "/" then
            parents[#parents + 1] = style
            if styles[key] then style = combine(style, styles[key]) end
            if key == "code" and cell then style.scale = 100 end
            -- A non-breaking space on each side keeps the shaded inline code clear of adjacent text.
            if key == "code" and not cell and not code then emit("\194\160") end
            if reference and key == "th" then style.back = nil end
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
                else item_start = true end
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
                code, language = {}, value:lower():gsub("^language%-", "")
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
                fence(out, table.concat(code), language)
                code, at_start, item_start = nil, true, false
            elseif key == "/ul" or key == "/ol" then
                lists[#lists] = nil
                newline()
            elseif key == "/li" or key == "/p" or key == "/quote" or key == "/alert"
                or key == "/h" or key == "/footnote" then newline()
            elseif key == "/th" or key == "/td" then cell = nil
            elseif key == "/code" and not cell and not code then emit("\194\160")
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
            if not copy.inline_code then copy.color, copy.back = nil, nil end
            part.style = copy
            for _, segment in ipairs(part.grid or {}) do
                segment.style.color, segment.style.back = nil, nil
            end
        end
    end
    return out
end

return M
