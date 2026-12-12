--[[
Author: WaterRun
Date: 2026-12-12
File: ink.lua
Description: Paired light and dark RichEdit colors and a small diagnostic line formatter shared by tool previews and Markdown log blocks.
]]

local M = {}

-- Each pair has the foreground or background for white paper first and dark graphite second.
M.body = { 0x161922, 0xF4F4F4 }
M.muted = { 0x586170, 0xB3BCCE }
M.indigo = { 0x172F9A, 0xAEC1FF }
M.red = { 0xB41933, 0xFF99A5 }
M.orange = { 0xA43F00, 0xFFAE70 }
M.yellow = { 0x5A4000, 0xFFE260 }
M.gold = { 0x806000, 0xDCB654 }
M.green = { 0x086A43, 0x64DBA1 }
M.sky = { 0x006392, 0x81D1FF }
M.purple = { 0x7136AC, 0xCEABFF }
M.highlight = { 0xFFEA88, 0x463B11 }
M.code = { 0xF3F5F9, 0x282D3A }
M.path = { 0xE7F4FD, 0x1D3448 }
M.problem = { 0xFFECEF, 0x46232D }

local levels = {
    ERROR = M.red, ERR = M.red, FATAL = M.red, FAIL = M.red, FAILED = M.red, CRITICAL = M.red,
    WARN = M.orange, WARNING = M.orange, RETRY = M.orange, SKIPPED = M.orange,
    TODO = M.yellow, PENDING = M.yellow, WAIT = M.yellow, WAITING = M.yellow,
    INFO = M.sky, NOTE = M.sky, DEBUG = M.muted, TRACE = M.muted,
    SUCCESS = M.green, OK = M.green, PASS = M.green, DONE = M.green, COMPLETED = M.green,
    WROTE = M.green, RENAMED = M.green, DELETED = M.green, REPLACED = M.green,
    ["错误"] = M.red, ["失败"] = M.red, ["警告"] = M.orange, ["重试"] = M.orange,
    ["待处理"] = M.yellow, ["等待"] = M.yellow, ["信息"] = M.sky, ["提示"] = M.sky,
    ["完成"] = M.green, ["成功"] = M.green,
}

-- Identify a severity field near the start of a log entry, avoiding arbitrary words in the body.
--@param line string Original output line.
--@param cursor integer First byte after the optional row number and timestamp.
--@return integer|nil First byte of the marker or nil.
--@return integer|nil Last byte of the marker.
--@return table|nil Corresponding color pair.
local function marker(line, cursor)
    local first, last, code = line:find("^%s*%[exit code (%-?%d+)%]", cursor)
    if first then return first, last, code == "0" and M.green or M.red end
    local start = line:match("^%s*%[?%s*()", cursor)
    local token = line:match("^[a-zA-Z]+", start)
    if token then
        local after = line:sub(start + #token, start + #token)
        if after == "" or after:match("[%s:%],%.]") then
            return start, start + #token - 1, levels[token:upper()]
        end
    else
        for _, size in ipairs({ 9, 6 }) do
            local label = line:sub(start, start + size - 1)
            if #label == size and levels[label] then return start, start + size - 1, levels[label] end
        end
    end
end

local keywords = {}
for word in ("if then else elseif end while for do repeat until function local return break continue in not and or "
    .. "const let var async await class def import from try catch except finally throw switch case default select as "
    .. "true false nil null public static void int string echo set call param foreach process begin export fi done"):gmatch("%a+") do
    keywords[word] = true
end
local scripts = { lua = "--", python = "#", py = "#", ps1 = "#", powershell = "#", pwsh = "#", bash = "#",
    sh = "#", shell = "#", js = "//", javascript = "//", typescript = "//", ts = "//", c = "//", cpp = "//",
    ["c++"] = "//", cs = "//", java = "//", rust = "//", go = "//", sql = "--", bat = "::", cmd = "::" }

-- Color common code tokens conservatively, preserving every unrecognized byte exactly.
--@param line string One line of a fenced code block.
--@param comment string Line comment prefix for its language.
--@param add function Emits one styled run, without editing the source text.
--@return nil No return value.
--@effect Sends bounded token runs to the renderer.
local function script(line, comment, add)
    local position, plain, count = 1, 1, 0
    while position <= #line and count < 80 do
        local start, stop, color, italic = position, nil, nil, nil
        local c = line:sub(position, position)
        if line:sub(position, position + #comment - 1) == comment then
            stop, color, italic = #line, M.muted, true
        elseif c == '"' or c == "'" then
            stop, color = position + 1, M.green
            while stop <= #line and line:sub(stop, stop) ~= c do
                stop = stop + (line:sub(stop, stop) == "\\" and 2 or 1)
            end
            stop = math.min(stop, #line)
        elseif c:match("[%w_$]") then
            local word = line:match("^[%w_$]+", position)
            stop = position + #word - 1
            if keywords[word:lower()] then color = M.purple
            elseif word:match("^%d") then color = M.gold
            elseif word:match("^%$") or line:sub(stop + 1, stop + 1) == "(" then color = M.sky end
        end
        position = (stop or position) + 1
        if color then
            add(line:sub(plain, start - 1), M.body)
            add(line:sub(start, stop), color, color == M.purple, nil, italic)
            plain, count = position, count + 1
        end
    end
    add(line:sub(plain) .. "\n", M.body)
end

-- Split one diagnostic line without altering text, order, whitespace or line numbers.
--@param line string UTF-8 line without the newline.
--@param failed boolean Whether the tool reported failure.
--@param code boolean|nil True for a fenced model reply, false for a tool preview.
--@param language string|nil Optional fenced code language.
--@return table Styled text segments including a final newline.
function M.line(line, failed, code, language)
    local out = {}
    -- Add one run using the same font and indentation as its neighbours.
    --@param text string Unmodified byte range.
    --@param color table Day and night foreground pair.
    --@param bold boolean|nil Emphasize the severity label.
    --@param background table|nil Optional day and night emphasis fill.
    --@param italic boolean|nil Distinguish a source comment.
    --@return nil No return value.
    --@effect Appends one segment without allocating empty runs.
    local function add(text, color, bold, background, italic)
        if text == "" then return end
        out[#out + 1] = { text = text, style = { mono = true, scale = code and 96 or 90, indent = code and 12 or 14,
            color = color, bold = bold, italic = italic, back = background or (code and M.code or nil) } }
    end
    if code and language == "ini" then
        local key, value = line:match("^(%s*[^=%s]+%s*=)(.*)$")
        if line:match("^%s*[;#]") then add(line, M.muted, false, nil, true)
        elseif line:match("^%s*%[.-%]%s*$") then add(line, M.purple, true)
        elseif key then add(key, M.sky, true) add(value, M.body)
        else add(line, M.body) end
        add("\n", M.body)
        return out
    end
    if code and scripts[language] then
        script(line, scripts[language], add)
        return out
    end
    local cursor = 1
    local number = not code and line:match("^%s*%d+[%s]+()")
    if number then
        add(line:sub(1, number - 1), M.muted)
        cursor = number
    end
    local stamp = line:match("^%s*%[?%d%d%d%d%-%d%d%-%d%d[ T]%d%d:%d%d:%d%d[%.%d]*%]?()", cursor)
        or line:match("^%s*%[?%d%d:%d%d:%d%d[%.%d]*%]?()", cursor)
    if stamp then
        add(line:sub(cursor, stamp - 1), M.gold)
        cursor = stamp
    end
    local first, last, color = marker(line, cursor)
    local base = failed and M.red or M.body
    if color then
        add(line:sub(cursor, first - 1), M.muted)
        local back = color == M.yellow and M.highlight or color == M.red and M.problem or nil
        add(line:sub(first, last), color, true, back)
        cursor = last + 1
    elseif line:match("^%[end of file") then
        base = M.muted
    end
    add(line:sub(cursor) .. "\n", base)
    return out
end

return M
