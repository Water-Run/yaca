--[[
Author: WaterRun
Date: 2026-12-12
File: text.lua
Description: Lossless conversions for editable Windows text. BOMs take precedence over guesses. Legacy code pages are accepted only after an exact round trip.
]]

local native = require("yaca.native")
local M = { names = { "UTF-8", "UTF-8 BOM", "UTF-16 LE", "UTF-16 BE", "ANSI", "GBK", "Big5" } }
local pages = { ANSI = 0, GBK = 936, Big5 = 950 }
local signatures = { ["UTF-8 BOM"] = "\239\187\191", ["UTF-16 LE"] = "\255\254", ["UTF-16 BE"] = "\254\255" }

-- Encode a complete text document without best-fit or substitution loss.
--@param text string UTF-8 content with the requested line endings.
--@param encoding string Encoding name from the list of supported editor formats.
--@return string|nil Encoded bytes including any required byte order mark.
function M.encode(text, encoding)
    if not utf8.len(text) or text:find("%z") then return nil end
    if encoding == "UTF-8" then return text end
    if encoding == "UTF-8 BOM" then return signatures[encoding] .. text end
    if signatures[encoding] then
        local bytes = native.text_utf16(text, true, encoding == "UTF-16 BE")
        return bytes and signatures[encoding] .. bytes
    end
    local cp = pages[encoding]
    if not cp then return nil end
    local encoded = native.text_ansi(text, cp)
    if encoded and native.text_decode(encoded, cp) == text then return encoded end
end

-- Decode an editable byte string. Explicit legacy pages can resolve ambiguous single-byte input.
--@param bytes string Original file bytes, with any signature intact.
--@param preferred string|nil Forced encoding for an explicit reopen command.
--@return string|nil UTF-8 text, nil for binary or non-round-trippable data.
--@return string|nil Effective encoding when conversion succeeds.
function M.decode(bytes, preferred)
    if not preferred then
        for name, signature in pairs(signatures) do
            if bytes:sub(1, #signature) == signature then return M.decode(bytes, name) end
        end
        if bytes:find("%z") then return nil end
        if utf8.len(bytes) then return bytes, "UTF-8" end
        for _, name in ipairs({ "ANSI", "GBK", "Big5" }) do
            local value = M.decode(bytes, name)
            if value then return value, name end
        end
        return nil
    end
    local signature = signatures[preferred]
    if signature and bytes:sub(1, #signature) == signature then bytes = bytes:sub(#signature + 1) end
    if preferred == "UTF-16 LE" or preferred == "UTF-16 BE" then
        local text = native.text_utf16(bytes, false, preferred == "UTF-16 BE")
        if text then return text, preferred end
    elseif not bytes:find("%z") then
        if (preferred == "UTF-8" or preferred == "UTF-8 BOM") and utf8.len(bytes) then return bytes, preferred end
        if pages[preferred] then
            local text = native.text_decode(bytes, pages[preferred])
            if utf8.len(text) and native.text_ansi(text, pages[preferred]) == bytes then return text, preferred end
        end
    end
end

return M
