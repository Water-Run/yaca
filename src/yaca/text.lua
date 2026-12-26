--[[
Author: WaterRun
Date: 2026-12-26
File: text.lua
Description: Lossless conversions for editable Windows text. BOMs take precedence over guesses. Legacy code pages are accepted only after an exact round trip. Console output, which mixes encodings, is decoded line by line.
]]

local native = require("yaca.native")
local M = { names = { "UTF-8", "UTF-8 BOM", "UTF-16 LE", "UTF-16 BE", "ANSI", "GBK", "Big5" } }
local pages = { ANSI = 0, GBK = 936, Big5 = 950 }
local leads = {}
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

-- Name the encoding behind "ANSI" on this computer where the name says more.
--@param name string Canonical codec name.
--@return string GBK or Big5 for "ANSI" on a Chinese system, otherwise the same name.
function M.label(name)
    if name ~= "ANSI" then return name end
    local page = native.sys_info().acp
    return page == 936 and "GBK" or page == 950 and "Big5" or name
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

-- Remove what only a terminal understands: colors, cursor movement, window titles and redrawn progress lines.
--@param text string Decoded console output.
--@return string Plain text with LF or CRLF line ends. A line redrawn many times keeps its last state and says so.
function M.plain(text)
    if text:find("\27", 1, true) then
        text = text:gsub("\27%][^\7\27]*\7?", ""):gsub("\27%[[0-?]*[ -/]*[@-~]", ""):gsub("\27[ -/]*[0-~]", "")
    end
    text = text:gsub("\r+\n", "\n")
    if not text:find("\r", 1, true) then return text end
    -- Shorten one progress line. The pattern takes each line as a whole: one that names the CR would start again at every
    -- character of a line without it, which takes minutes for a long one.
    --@param line string Line without its LF.
    --@return string|nil Replacement, or nil to keep a line with few redraws.
    return (text:gsub("[^\n]+", function(line)
        if not line:find("\r", 1, true) then return nil end
        local _, count = line:gsub("\r", "")
        local stop = #line
        while stop > 0 and line:find("^%s", stop) do stop = stop - 1 end
        if count <= 4 or stop == 0 then return nil end
        return "[" .. count .. " earlier states of this line omitted]\n" .. line:sub(line:sub(1, stop):match("^.*\r()") or 1, stop)
    end))
end

-- Decode one line that is not valid UTF-8. A script saved as UTF-8 that also prints its arguments writes both
-- encodings on one line, and decoding all of it with the code page hides which part is wrong.
--@param line string Bytes without LF.
--@return string UTF-8 text.
--@return boolean True when the line holds words of both encodings.
local function legacy_line(line)
    local out, from, mixed = {}, 1, false
    for start, run, stop in line:gmatch("()([\128-\255]+)()") do
        -- One character is too weak a sign: its three bytes are also one and a half of the code page.
        if #run >= 6 and utf8.len(run) and not run:find("[\192-\223]") then
            out[#out + 1] = native.text_decode(line:sub(from, start - 1), "oem") .. run
            from, mixed = stop, true
        end
    end
    local rest = line:sub(from)
    if not mixed then return native.text_decode(line, "oem"), false end
    return table.concat(out) .. native.text_decode(rest, "oem"), true
end

-- Decode console output. Tools on one machine may answer in UTF-8, the OEM code page or UTF-16.
--@param bytes string Raw bytes from the merged output pipe.
--@return string UTF-8 text without NUL characters.
--@return boolean|nil True when at least one line mixes UTF-8 with the code page.
function M.console(bytes)
    if bytes:sub(1, 2) == "\255\254" then bytes = bytes:sub(3) end
    if bytes:find("^[\t\r\n -~]%z") and #bytes % 2 == 0 and #bytes <= 8388608 then
        -- sfc and wsl write UTF-16 LE even to a pipe.
        local wide = native.text_utf16(bytes, false, false)
        if wide then return wide end
    end
    if bytes:find("\0", 1, true) then bytes = bytes:gsub("%z", "") end
    if utf8.len(bytes) then return bytes end
    local mixed = false
    -- A single legacy line must not turn the UTF-8 around it into garbage, so decide line by line. Two-byte
    -- UTF-8 is too weak a sign against a double-byte code page: require one longer sequence.
    --@param line string One complete line.
    --@return string|nil Decoded line, or nil to keep the bytes.
    --@effect Notes a line written in two encodings.
    local text = bytes:gsub("[^\n]+", function(line)
        if not line:find("[\128-\255]") then return nil end
        if utf8.len(line) then return not line:find("[\224-\244]") and native.text_decode(line, "oem") or nil end
        -- A script that takes the first bytes of a text may cut its last character. The rest of the line is still UTF-8.
        local repaired = native.text_cut(line)
        if repaired then return repaired end
        local decoded, both = legacy_line(line)
        mixed = mixed or both
        return decoded
    end)
    return text, mixed
end

-- Recognize the first byte of a double-byte character in the console code page.
--@param byte integer Value above ASCII.
--@return boolean True when this byte needs a second one.
--@effect Remembers the answer for each byte, since the code page cannot change while the program runs.
local function lead(byte)
    if leads[byte] == nil then leads[byte] = utf8.len(native.text_decode(string.char(byte, 0x41), "oem")) == 1 end
    return leads[byte]
end

-- Count the bytes at the end of a running program's output that begin a character still being written.
--@param bytes string Output received so far, ending wherever the pipe was read.
--@return integer Bytes to keep for the next batch, zero when the output ends with a complete character.
function M.unfinished(bytes)
    local line = bytes:sub((bytes:find("\n[^\n]*$") or 0) + 1)
    if utf8.len(line) then return 0 end
    local tail = line:match("[\194-\244][\128-\191]?[\128-\191]?$")
    if tail then
        local first, before = tail:byte(), line:sub(1, -#tail - 1)
        local need = first < 224 and 2 or first < 240 and 3 or 4
        -- After plain ASCII, two bytes can also be one complete character of the code page. Showing that character
        -- a little later is harmless, while a wrong guess garbles the whole line.
        if #tail < need and utf8.len(before) and (before:find("[\224-\244]") or not before:find("[\128-\255]")) then
            return #tail
        end
    end
    local at = 1
    while at <= #line do
        local byte = line:byte(at)
        at = at + (byte >= 128 and lead(byte) and 2 or 1)
    end
    return at - #line - 1
end

return M
