--[[
Author: WaterRun
Date: 2026-12-22
File: redact.lua
Description: Mask common credential fields and PEM blocks in new tool results before history, model delivery and transcript rendering.
]]

local M = {}
local fields = {
    password = true, passwd = true, pwd = true, token = true, secret = true, apikey = true,
    accesstoken = true, refreshtoken = true, clientsecret = true, privatekey = true,
    authorization = true, cookie = true, setcookie = true, accesskey = true,
}

-- Keep the key and separator, suppressing the rest of a sensitive line including embedded spaces.
--@param line string Single line of tool output, possibly prefixed by a source path or line number.
--@return string Original line or a line with the sensitive suffix masked.
local function mask_line(line)
    local lower = line:lower()
    local first = lower:find("%f[%a]bearer%s+%S") or #line + 1
    local key = lower:find("%f[%w]sk%-[%w_%-]+")
    if key then first = math.min(first, key) end
    for start, name, after in lower:gmatch("()([%w_%-]+)()") do
        if start >= first then break end
        local normal = name:gsub("[_%-]", "")
        if fields[normal] or name:match("[_%-]password$") or name:match("[_%-]token$")
            or name:match("[_%-]api[_%-]?key$") or name:match("[_%-]secret$") then
            local value = lower:match("^[\"']?%s*[:=]%s*()", after)
            if value then first = math.min(first, value) break end
        end
    end
    if first <= #line then return line:sub(1, first - 1) .. "[redacted]" end
    return line
end

-- Mask recognized credentials without mutating file contents or the arguments of any action.
--@param text string UTF-8 tool result or instruction text.
--@return string Text for a new conversation record or request, retaining line breaks.
function M.mask(text)
    local lines, private = {}, false
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        if line:find("-----BEGIN ", 1, true) and line:find("PRIVATE KEY-----", 1, true) then
            private = true
        end
        if private then
            lines[#lines + 1] = "[redacted]"
            if line:find("-----END ", 1, true) and line:find("PRIVATE KEY-----", 1, true) then private = false end
        else
            lines[#lines + 1] = mask_line(line)
        end
    end
    return table.concat(lines, "\n")
end

return M
