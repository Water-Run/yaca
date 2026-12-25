--[[
Author: WaterRun
Date: 2026-12-25
File: text.lua
Description: Lossless conversions for editable Windows text. BOMs take precedence over guesses. Legacy code pages are accepted only after an exact round trip.
]]

local native = require("yaca.native")
local M = { names = { "UTF-8", "UTF-8 BOM", "UTF-16 LE", "UTF-16 BE", "ANSI", "GBK", "Big5" } }
local pages = { ANSI = 0, GBK = 936, Big5 = 950 }
local signatures = { ["UTF-8 BOM"] = "\239\187\191", ["UTF-16 LE"] = "\255\254", ["UTF-16 BE"] = "\254\255" }

-- Resolve user and provider spelling differences without choosing an arbitrary code page.
--@param value string|nil Optional encoding such as UTF-16LE, GBK, Big5 or auto.
--@return string|nil Canonical codec name, nil for automatic selection or an unsupported name.
--@return string|nil Diagnostic only for an unsupported value.
function M.name(value)
    if value == nil then return nil end
    local normalized = tostring(value):upper():gsub("[%s_%-]", "")
    if normalized == "" or normalized == "AUTO" then return nil end
    for _, item in ipairs(M.names) do
        if item:upper():gsub("[%s_%-]", "") == normalized then return item end
    end
    return nil, "Unknown encoding. Choose UTF-8, UTF-8 BOM, UTF-16 LE, UTF-16 BE, ANSI, GBK or Big5."
end

-- Recognize a leading byte-order mark without reading or guessing the rest of a file.
--@param bytes string File bytes including the first code unit.
--@return string|nil Signed encoding, or nil when no signature is present.
--@return integer Length in bytes of the recognized signature.
function M.signature(bytes)
    for name, signature in pairs(signatures) do
        if bytes:sub(1, #signature) == signature then return name, #signature end
    end
    return nil, 0
end

-- Convert large documents in bounded calls that end on complete Unicode scalars.
--@param source string Input UTF-8 or unsigned UTF-16 bytes.
--@param encode boolean True to produce UTF-16, false to produce UTF-8.
--@param big boolean True for big-endian UTF-16.
--@return string|nil Concatenated output or nil for malformed input.
local function wide(source, encode, big)
    local chunk = 4194304
    if #source <= chunk then return native.text_utf16(source, encode, big) end
    local parts, pos = {}, 1
    while pos <= #source do
        local last = math.min(pos + chunk - 1, #source)
        if last < #source then
            if encode then
                last = utf8.offset(source, 0, last + 1) - 1
            else
                local high = source:byte(big and last - 1 or last)
                if high >= 0xd8 and high <= 0xdb then last = last - 2 end
            end
        end
        local part = native.text_utf16(source:sub(pos, last), encode, big)
        if not part then return nil end
        parts[#parts + 1], pos = part, last + 1
    end
    return table.concat(parts)
end

-- Encode a complete text document without best-fit or substitution loss.
--@param text string UTF-8 content with the requested line endings.
--@param encoding string Encoding name from the list of supported editor formats.
--@return string|nil Encoded bytes including any required byte order mark.
function M.encode(text, encoding)
    if not utf8.len(text) or text:find("\0", 1, true) then return nil end
    if encoding == "UTF-8" then return text end
    if encoding == "UTF-8 BOM" then return signatures[encoding] .. text end
    if signatures[encoding] then
        local bytes = wide(text, true, encoding == "UTF-16 BE")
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
        local signature = M.signature(bytes)
        if signature then return M.decode(bytes, signature) end
        if bytes:find("\0", 1, true) then return nil end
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
        local text = wide(bytes, false, preferred == "UTF-16 BE")
        if text then return text, preferred end
    elseif not bytes:find("\0", 1, true) then
        if (preferred == "UTF-8" or preferred == "UTF-8 BOM") and utf8.len(bytes) then return bytes, preferred end
        if pages[preferred] then
            local text = native.text_decode(bytes, pages[preferred])
            if utf8.len(text) and native.text_ansi(text, pages[preferred]) == bytes then return text, preferred end
        end
    end
end

return M
