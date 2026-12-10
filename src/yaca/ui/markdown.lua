--[[
Author: WaterRun
Date: 2026-12-10
File: markdown.lua
Description: Converts the Markdown subset models usually write (headings, lists, quotes, fenced code, inline code, bold, italic, links) into styled text segments for the RichEdit transcript.
]]

local M = {}

M.THEME = {
    code_back = 0xF2F3F5,
    inline_back = 0xEDEEF0,
    quote = 0x57606A,
    heading = 0x1F2328,
    link = 0x0969DA,
}

-- Split one line into inline-styled segments.
--@param line string Line text without its terminator.
--@param base table Style inherited by every segment (copied, not changed).
--@param out table Segment list receiving {text, style} entries.
--@return nil No return value.
--@effect Appends newly styled segments to out.
local function inline(line, base, out)
    local position = 1
    -- Append text with a style derived from the base style.
    --@param text string Segment text.
    --@param extra table|nil Style fields to add.
    --@return nil No return value.
    --@effect Appends a segment with a copied style to the enclosing output list.
    local function emit(text, extra)
        if text == "" then return end
        local style = {}
        for key, value in pairs(base) do style[key] = value end
        for key, value in pairs(extra or {}) do style[key] = value end
        out[#out + 1] = { text = text, style = style }
    end
    while position <= #line do
        local code_start, code_end, code = line:find("^`([^`]+)`", position)
        local bold_start, bold_end, bold = line:find("^%*%*(.-%S)%*%*", position)
        local italic_start, italic_end, italic = line:find("^%*([^%*%s][^%*]-)%*", position)
        local link_start, link_end, label, url = line:find("^%[([^%]]+)%]%(([^%)%s]+)%)", position)
        if code_start then
            emit(code, { mono = true, back = M.THEME.inline_back })
            position = code_end + 1
        elseif bold_start then
            emit(bold, { bold = true })
            position = bold_end + 1
        elseif italic_start then
            emit(italic, { italic = true })
            position = italic_end + 1
        elseif link_start then
            emit(label, { color = M.THEME.link })
            if url ~= label then emit(" (" .. url .. ")", { color = M.THEME.quote }) end
            position = link_end + 1
        else
            local next_special = line:find("[`%*%[]", position + 1) or (#line + 1)
            emit(line:sub(position, next_special - 1))
            position = next_special
        end
    end
end

-- Render Markdown text into styled segments.
--@param text string Markdown with LF line ends.
--@return table Array of {text, style}; style fields: bold, italic, mono, color, back, scale, indent.
function M.render(text)
    local out = {}
    local in_code = false
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
    while #lines > 0 and lines[#lines]:match("^%s*$") do lines[#lines] = nil end
    for _, line in ipairs(lines) do
        if line:match("^%s*```") then
            in_code = not in_code
        elseif in_code then
            out[#out + 1] = { text = line .. "\n", style = { mono = true, back = M.THEME.code_back, indent = 12 } }
        else
            local level, heading = line:match("^(#+)%s+(.*)$")
            local bullet_indent, bullet_text = line:match("^(%s*)[%-%*%+]%s+(.*)$")
            local number_indent, number, number_text = line:match("^(%s*)(%d+[%.%)])%s+(.*)$")
            local quote = line:match("^>%s?(.*)$")
            if level then
                inline(heading, { bold = true, color = M.THEME.heading, scale = #level == 1 and 130 or (#level == 2 and 117 or 105) }, out)
            elseif bullet_text then
                local indent = 8 + math.min(#bullet_indent, 8) * 6
                out[#out + 1] = { text = "\226\128\162 ", style = { indent = indent } }
                inline(bullet_text, { indent = indent }, out)
            elseif number_text then
                local indent = 8 + math.min(#number_indent, 8) * 6
                out[#out + 1] = { text = number .. " ", style = { indent = indent } }
                inline(number_text, { indent = indent }, out)
            elseif quote then
                inline(quote, { color = M.THEME.quote, indent = 12 }, out)
            elseif line:match("^%s*|") then
                out[#out + 1] = { text = line, style = { mono = true } }
            elseif line:match("^%s*[-*_][-*_%s]*$") and #line:gsub("%s", "") >= 3 then
                out[#out + 1] = { text = string.rep("-", 40), style = { color = M.THEME.quote } }
            else
                inline(line, {}, out)
            end
            out[#out + 1] = { text = "\n", style = {} }
        end
    end
    return out
end

return M
