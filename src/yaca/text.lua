--[[
Author: WaterRun
Date: 2026-12-30
File: text.lua
Description: Lossless conversions for editable Windows text. BOMs take precedence over guesses. Legacy code pages are accepted only after an exact round trip. Console output, which mixes encodings, is decoded line by line.
]]

local native = require("yaca.native")
local M = { names = { "UTF-8", "UTF-8 BOM", "UTF-16 LE", "UTF-16 BE", "ANSI", "GBK", "Big5" } }
local pages = { ANSI = 0, GBK = 936, Big5 = 950 }
-- cmd.exe reads batch files and writes its output in the OEM code page. In China, Japan and Korea both pages are the same.
local system = native.sys_info()
if system.oemcp and system.oemcp ~= system.acp and system.acp ~= 65001 then pages.OEM = system.oemcp end
local latin = { [1250] = true, [1252] = true, [1254] = true, [1257] = true }
-- An older Windows for Europe or America may come without the Chinese code page.
if pages.OEM and native.text_decode("\214\208", 936) ~= "中" then latin = {} end
local double = { [932] = true, [936] = true, [949] = true, [950] = true }
-- Small letters outside ASCII of the languages behind a Windows code page. The capital ones follow from them.
local alphabets = {
    [1250] = "áâăäąçćčďđéęëěíîĺľłńňóôőöŕřśšşţťúůűüýźżžß",
    [1252] = "àáâãäåæçèéêëìíîïñòóôõöøùúûüýß",
    [1254] = "âçéğıîöşûü",
    [1257] = "āąäåæčēéęėģīįķļłńņóōõöøŗśšūųüźżžß",
}
local marks = { open = "„‚¿¡", quote = "“”‘«»", stop = "…", dash = "–—", mark = "’€§°©®™£·•ºª\u{A0}½¼²³±" }
local openers = { [34] = true, [39] = true, [40] = true, [45] = true, [47] = true, [91] = true }
local closers = { [33] = true, [34] = true, [39] = true, [41] = true, [44] = true, [45] = true, [46] = true, [47] = true, [58] = true, [59] = true, [63] = true, [93] = true }
local kinds = {}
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
    if normalized == "OEM" then return pages.OEM and "OEM" or "ANSI" end
    for _, item in ipairs(M.names) do
        if item:upper():gsub("[%s_%-]", "") == normalized then return item end
    end
    return nil, "Unknown encoding. Choose UTF-8, UTF-8 BOM, UTF-16 LE, UTF-16 BE, ANSI, " .. (pages.OEM and "OEM, " or "") .. "GBK or Big5."
end

-- Name the encoding in which cmd.exe reads batch files.
--@param none Uses the code pages of this computer.
--@return string OEM, or ANSI where both pages are the same.
function M.batch() return pages.OEM and "OEM" or "ANSI" end

-- Recognize Chinese text on a computer of Europe or America, such as the logs of a Chinese program on a server with an English
-- Windows. Letters with accents stand alone between others there, while Chinese comes in pairs of bytes, several in a row.
--@param bytes string Text that is not UTF-8.
--@return boolean True when nearly all of it are common characters of GB 2312. Always false for the other languages.
local function chinese(bytes)
    if not latin[system.acp] or not bytes:find("[\176-\215][\161-\254][\176-\215][\161-\254]") then return false end
    local all, common, lines, from = 0, 0, 0, 1
    while all < 4000 do
        local start, stop = bytes:find("[\128-\255]+", from)
        if not start then break end
        from = stop + 1
        if (stop - start) % 2 == 0 then
            -- A character without its second byte counts against Chinese, except where the text was cut.
            if stop < #bytes then all = all + 1 end
            stop = stop - 1
        end
        for at = start, stop, 2 do
            local first, second = bytes:byte(at, at + 1)
            all = all + 1
            if second >= 161 and (first >= 176 and first <= 215 or first >= 161 and first <= 163) then common = common + 1 end
            -- The lines around a table in the code page of the console.
            if first == 196 or first == 205 or second == 196 or second == 205 then lines = lines + 1 end
        end
    end
    return common >= all * 0.9 and lines * 2 < all
end

-- Sort the bytes of a code page into letters of the languages that use it, marks and everything else.
--@param name string OEM or ANSI.
--@return table|nil Kind of each byte: "lower", "upper", "digit", "line" for a piece of a frame, the name of a group of marks, or nil.
-- Its field words tells the letters that are a word of their own. Nil without a list of letters.
--@effect Keeps the result, since the code pages do not change while the program runs.
local function classes(name)
    if kinds[name] then return kinds[name] end
    local letters = alphabets[system.acp]
    if not letters then return nil end
    local by_code, result = {}, { words = {} }
    for kind, text in pairs(marks) do
        for _, code in utf8.codes(text) do by_code[code] = kind end
    end
    for _, code in utf8.codes(letters) do
        by_code[code] = "lower"
        if code ~= 223 then by_code[code < 256 and code - 32 or code - 1] = "upper" end
    end
    for byte = 0, 255 do
        local character = string.char(byte)
        if byte < 128 then result[byte] = character:find("%l") and "lower" or character:find("%u") and "upper" or character:find("%d") and "digit" or nil
        else
            local text = M.convert(character, name)
            local code = utf8.len(text) == 1 and utf8.codepoint(text) or 0
            result[byte] = by_code[code] or code >= 0x2500 and code < 0x25A0 and "line" or nil
            if code > 0 and ("àáèéíòóùúå"):find(text, 1, true) then result.words[byte] = true end
        end
    end
    kinds[name] = result
    return result
end

-- Judge how well a character suits its place when the text is read in one code page.
--@param kind table Result of classes for this page.
--@param before integer Byte in front of it.
--@param byte integer The character, above ASCII.
--@param after integer Byte behind it.
--@return integer One where it is likely, minus one where it is not, zero where nothing can be said.
local function weigh(kind, before, byte, after)
    local own, left, right = kind[byte], kind[before], kind[after]
    if own == "line" then return 0 end
    local starts, ends = left ~= "lower" and left ~= "upper", right ~= "lower" and right ~= "upper"
    if own == "lower" then
        if starts and ends then return (before > 32 or after > 32) and -1 or kind.words[byte] and 1 or 0 end
        return left == "upper" and right == "upper" and -1 or 1
    end
    if own == "upper" then return left == "lower" and -1 or 1 end
    -- Marks keep to the end of a word that they belong to.
    local opens, closes = before <= 32 or openers[before] ~= nil, after <= 32 or closers[after] ~= nil
    if own == "open" then return opens and not closes and 1 or -1 end
    if own == "quote" then return opens ~= closes and 1 or opens and 0 or -1 end
    if own == "stop" then return closes and 1 or -1 end
    if own == "dash" then return opens == closes and 1 or 0 end
    if own == "mark" then return (not starts or left == "digit") and 1 or 0 end
    return -1
end

-- Name the encoding of text that is neither UTF-8 nor marked, where more than one is likely. cmd.exe and old programs use
-- another code page than Windows programs. What is a letter in one of them is in the other a sign that does not stand inside
-- a word, or no character at all.
--@param bytes string Text that is not UTF-8.
--@return string OEM, GBK or ANSI. Always ANSI where Windows and cmd.exe use the same code page.
function M.legacy(bytes)
    if not pages.OEM then return "ANSI" end
    -- Lines in UTF-8 say nothing about the others.
    --@param line string One line.
    --@return string|nil Empty for a line in UTF-8, nil to keep it.
    bytes = bytes:gsub("[^\r\n]+", function(line) return utf8.len(line) and "" or nil end)
    if chinese(bytes) then return "GBK" end
    local page = system.acp
    local upper = page == 1251 or page == 1253 or page == 1255 or page == 1256
    -- The lines around a table of an old program are capital letters in the other page.
    if upper then bytes = bytes:gsub("[\196\205][\196\205][\196\205]+", "") end
    -- Count the places that fit a pattern.
    --@param pattern string Lua pattern.
    --@return integer Number of matches.
    local function count(pattern) return (select(2, bytes:gsub(pattern, ""))) end
    -- Russian, Greek, Hebrew and Arabic have their letters in the upper half of one page and in the lower half of the other.
    if upper then return count("[\128-\175]") > count("[\192-\223\240-\255]") and "OEM" or "ANSI" end
    local windows, console = classes("ANSI"), classes("OEM")
    if not windows then return "ANSI" end
    local first, second, seen = 0, 0, 0
    for at in bytes:gmatch("()[\128-\255]") do
        local before, byte, after = at > 1 and bytes:byte(at - 1) or 32, bytes:byte(at), bytes:byte(at + 1) or 32
        first, second, seen = first + weigh(windows, before, byte, after), second + weigh(console, before, byte, after), seen + 1
        if seen == 4000 then break end
    end
    -- One doubtful character is no reason to leave the page of most files.
    return second > first + 1 and "OEM" or "ANSI"
end

-- Decode bytes in an encoding that M.legacy named. Every byte gets a character.
--@param bytes string Text in a code page.
--@param name string OEM, GBK or ANSI.
--@return string UTF-8 text.
function M.convert(bytes, name) return native.text_decode(bytes, pages[name]) end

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
        if utf8.len(bytes) and not native.text_double(bytes, "ansi") then return bytes, "UTF-8" end
        local likely = M.legacy(bytes)
        for _, name in ipairs(likely ~= "ANSI" and { likely } or { "ANSI", "GBK", "Big5" }) do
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
    if chinese(line) then return M.convert(line, "GBK"), false end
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
--@return boolean|nil True when at least one line holds text in the code page.
function M.console(bytes)
    if bytes:sub(1, 2) == "\255\254" then bytes = bytes:sub(3) end
    if bytes:find("^[\t\r\n -~]%z") and #bytes % 2 == 0 and #bytes <= 8388608 then
        -- sfc and wsl write UTF-16 LE even to a pipe.
        local wide = native.text_utf16(bytes, false, false)
        if wide then return wide end
    end
    if bytes:find("\0", 1, true) then bytes = bytes:gsub("%z", "") end
    if utf8.len(bytes) and not native.text_double(bytes, "oem") then return bytes end
    local mixed, foreign = false, false
    -- A single legacy line must not turn the UTF-8 around it into garbage, so decide line by line. Two-byte
    -- UTF-8 is too weak a sign against a double-byte code page: require one longer sequence there.
    --@param line string One complete line.
    --@return string|nil Decoded line, or nil to keep the bytes.
    --@effect Notes a line in the code page and one written in two encodings.
    local text = bytes:gsub("[^\n]+", function(line)
        if not line:find("[\128-\255]") then return nil end
        if utf8.len(line) then return double[system.oemcp] and not line:find("[\224-\244]") and native.text_decode(line, "oem") or nil end
        -- A script that takes the first bytes of a text may cut its last character. The rest of the line is still UTF-8.
        local repaired = native.text_cut(line)
        if repaired then return repaired end
        local decoded, both = legacy_line(line)
        mixed, foreign = mixed or both, true
        return decoded
    end)
    return text, mixed, foreign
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
