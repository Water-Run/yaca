--[[
Author: WaterRun
Date: 2027-01-01
File: documents.lua
Description: Lossless whole-document writes and exact replacements for agent tools. Decoded matches keep unrelated Windows line endings, signatures and untouched text intact.
]]

local native = require("yaca.native")
local codec = require("yaca.text")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local sched = require("yaca.sched")
local M = {}
local limit = 32 * 1024 * 1024

-- List words with their counts, the most frequent first.
--@param words table Counts keyed by word.
--@return string Text such as "192.168.1.100 (2), 8080x (14)", shortened after eight words.
function M.words(words)
    local list = {}
    for word, count in pairs(words) do list[#list + 1] = { word, count } end
    -- Order by count, then by name for a stable result.
    --@param left table Word and count.
    --@param right table Word and count.
    --@return boolean True when left comes first.
    table.sort(list, function(left, right)
        if left[2] ~= right[2] then return left[2] > right[2] end
        return left[1] < right[1]
    end)
    local parts = {}
    for index = 1, math.min(8, #list) do parts[index] = list[index][1] .. " (" .. list[index][2] .. ")" end
    if #list > 8 then parts[#parts + 1] = "and " .. #list - 8 .. " more" end
    return table.concat(parts, ", ")
end

-- Get a line's own separator, using the surrounding document's style for a single-line replacement.
--@param text string Unnormalized Unicode text.
--@param fallback string|nil Default separator when the input has no line ending.
--@return string One of CRLF, LF or CR.
local function ending(text, fallback)
    local at = text:find("[\r\n]")
    if not at then return fallback or "\n" end
    return text:sub(at, at + 1) == "\r\n" and "\r\n" or text:sub(at, at)
end

-- Files whose interpreter does not read UTF-8 without a signature, with the encoding for text beyond ASCII.
local native_formats = { bat = codec.batch(), cmd = codec.batch(), vbs = "ANSI", ps1 = "UTF-8 BOM", psm1 = "UTF-8 BOM", psd1 = "UTF-8 BOM" }

-- Name the encoding that the interpreter of a script expects for text beyond ASCII.
--@param path string File name.
--@return string|nil Encoding, nil when UTF-8 does no harm.
function M.suited(path) return native_formats[(path:match("%.(%w+)$") or ""):lower()] end

-- Tell whether a match lies inside a longer word, number or address, such as 192.168.1.10 in 192.168.1.100.
--@param text string Source text.
--@param first integer Position of the match.
--@param after integer Position after the match.
--@return string|nil The whole word around the match, or nil when the match stands alone.
local function embedded(text, first, after)
    local before, head = text:sub(first - 1, first - 1), text:sub(first, first)
    local tail, following = text:sub(after - 1, after - 1), text:sub(after, after)
    if first > 1 and before:find("[%w_]") and head:find("[%w_]") or tail:find("[%w_]") and following:find("[%w_]")
        or tail:find("%d") and text:find("^%.%d", after) or first > 2 and head:find("%d") and text:find("^%d%.", first - 2) then
        local left, right = first, after
        while left > 1 and first - left < 40 and text:find("^[%w_.%-]", left - 1) do left = left - 1 end
        while right - after < 40 and text:find("^[%w_.%-]", right) do right = right + 1 end
        return text:sub(left, right - 1)
    end
end

-- Cut a text into its lines.
--@param text string LF text.
--@return table Lines without their ends. A final line end gives an empty last line.
local function rows(text)
    local list = {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do list[#list + 1] = line end
    return list
end

-- Move a block of lines by the indentation in which the file differs from the request.
--@param block table Lines of the request.
--@param add string Blanks that the file has in addition, empty when it has fewer.
--@param drop string Blanks that the file does not have, empty when it has more.
--@return table|nil Moved lines, or nil when a line does not begin with the blanks to drop.
local function moved(block, add, drop)
    local list = {}
    for index, line in ipairs(block) do
        if line == "" or index < #block and not line:find("%S") then list[index] = line
        elseif line:sub(1, #drop) ~= drop then return nil
        else list[index] = add .. line:sub(#drop + 1) end
    end
    return list
end

-- Find the one place that differs from the request only by the same indentation on every line. Models often lose or add
-- a level when they copy from a numbered listing. All other characters have to agree.
--@param text string LF source text.
--@param old string LF text that does not occur.
--@param new string LF replacement text.
--@return string|nil Text of the file to replace, nil without exactly one such place.
--@return string|nil Replacement with the indentation of the file.
--@return string|nil Difference in words for the model.
local function shifted(text, old, new)
    local block, fresh = rows(old), rows(new)
    local indent, wanted = block[1]:match("^([ \t]*)(.*)$")
    if select(2, old:gsub("%S", "")) < 4 or wanted == "" then return nil end
    local from, found, result, words = 1
    for _ = 1, 10000 do
        local at = text:find(wanted, from, true)
        if not at then return found, result, words end
        from = at + 1
        local start = at
        while start > 1 and text:find("^[ \t]", start - 1) do start = start - 1 end
        local prefix = text:sub(start, at - 1)
        local add, drop = "", ""
        if #prefix > #indent and prefix:sub(#prefix - #indent + 1) == indent then add = prefix:sub(1, #prefix - #indent)
        elseif #indent > #prefix and indent:sub(#indent - #prefix + 1) == prefix then drop = indent:sub(1, #indent - #prefix) end
        local lines = (start == 1 or text:byte(start - 1) == 10) and add ~= drop and moved(block, add, drop)
        local cursor = start
        for index, line in ipairs(lines or {}) do
            local stop = text:find("\n", cursor, true) or #text + 1
            local actual = text:sub(cursor, stop - 1)
            if index == #lines then
                if actual:sub(1, #line) ~= line then lines = nil else cursor = cursor + #line end
            elseif stop > #text or actual ~= line and (line:find("%S") or actual:find("%S")) then lines = nil
            else cursor = stop + 1 end
            if not lines then break end
        end
        local target = lines and moved(fresh, add, drop)
        if target then
            if found then return nil end
            found, result = text:sub(start, cursor - 1), table.concat(target, "\n")
            local blanks = add .. drop
            words = #blanks .. (blanks:find("\t", 1, true) and " blank" or " space") .. (#blanks == 1 and "" or "s")
                .. (add ~= "" and " more" or " fewer")
        end
    end
end

-- Find where a longer request stops agreeing with the file.
--@param text string LF source text.
--@param old string LF text that does not occur, although its first line does.
--@param wanted string First line of the request without its indentation.
--@return integer Position of the first line at the place that agrees longest.
--@return integer|nil Number of lines after it that agree, nil when the lines differ only in blanks.
--@return string|nil Line of the request at the first difference.
--@return integer|nil Position of the line that the file has there, just behind the text when the file ends.
local function differing(text, old, wanted)
    local block = rows(old:sub(old:find("%S"), -1))
    local from, place, agreed, line, position = 1, nil, -1, nil, nil
    for _ = 1, 200 do
        local at = text:find(wanted, from, true)
        if not at then break end
        from = at + 1
        local cursor, count = at, #block
        for index = 1, #block do
            local stop = text:find("\n", cursor, true) or #text + 1
            local actual, request = util.trim(text:sub(cursor, stop - 1)), util.trim(block[index])
            if index > 1 and actual ~= request and not (index == #block and actual:sub(1, #request) == request) then
                count = index - 1
                break
            end
            cursor = math.min(stop + 1, #text + 1)
        end
        if count > agreed then place, agreed, line, position = at, count, block[count + 1], cursor end
    end
    if agreed == #block then return place end
    return place, agreed, line, position
end

-- Find the line of a file that shares the most words with a line of the request. Text written from memory is wrong in
-- some words, often from its first line on.
--@param text string LF source text.
--@param old string LF text that does not occur.
--@return integer|nil Start of that line, nil when no line has at least three of the words and half of them.
--@return integer|nil Number of the similar line in the request.
local function nearest(text, old)
    if #text > 0x100000 then return nil end
    local holders, sizes, number = {}, {}, 0
    for line in (old .. "\n"):gmatch("([^\n]*)\n") do
        number = number + 1
        if number > 40 then break end
        local seen = {}
        sizes[number] = 0
        for word in line:gmatch("[%w_\128-\255]+") do
            if not seen[word] then
                seen[word], sizes[number] = true, sizes[number] + 1
                holders[word] = holders[word] or {}
                table.insert(holders[word], number)
            end
        end
    end
    local place, similar, best = nil, nil, 0
    for start, line in text:gmatch("()([^\n]+)") do
        local shared, seen = {}, {}
        for word in line:sub(1, 4096):gmatch("[%w_\128-\255]+") do
            if holders[word] and not seen[word] then
                seen[word] = true
                for _, index in ipairs(holders[word]) do shared[index] = (shared[index] or 0) + 1 end
            end
        end
        for index, count in pairs(shared) do
            local score = count * count / sizes[index]
            if count >= 3 and count * 2 >= sizes[index] and (score > best or score == best and start == place and index < similar) then
                place, similar, best = start, index, score
            end
        end
    end
    return place, similar
end

-- Explain a failed match with the place that looks like it.
--@param text string LF source text.
--@param old string LF text that does not occur.
--@return string Diagnostic for the model.
local function missing(text, old)
    local message = "old text not found. Read the file again and copy the text exactly."
    if old:find("^ *%d+  ") and not text:find(old:match("^[^\n]*"), 1, true) then
        return message .. " Leave out the line numbers that read adds."
    end
    local wanted = old:match("[^%s][^\n]*")
    wanted = wanted and util.trim(wanted)
    local at = wanted and #wanted >= 4 and text:find(wanted, 1, true)
    if at then
        local agreed, request, position
        at, agreed, request, position = differing(text, old, wanted)
        if agreed and agreed > 1 then
            -- The beginning would look right to the model again. Only the line that differs helps.
            local _, before = text:sub(1, at):gsub("\n", "")
            local stop = position
            for _ = 1, 6 do stop = (text:find("\n", stop, true) or #text) + 1 end
            return message .. " Line " .. before + 1 .. " begins alike, but line " .. before + 1 + agreed
                .. " differs. There old has:\n" .. util.truncate(request, 400) .. "\nThe file has from that line:\n"
                .. (position > #text and "(end of the file)" or util.truncate(text:sub(position, stop - 1), 800))
        end
    end
    -- Look for the line that differs only in blanks or in the case of its letters.
    local key, alike = not at and wanted and wanted:gsub("%s", ""):lower() or "", " begins alike."
    if #key >= 4 and #text <= 0x100000 then
        for start, line in text:gmatch("()([^\n]+)") do
            if #line < 4096 and line:gsub("%s", ""):lower():find(key, 1, true) then
                at, alike = start, " is like its first line apart from blanks or the case of letters."
                break
            end
        end
    end
    if not at then
        local similar
        at, similar = nearest(text, old)
        if not at then return message end
        alike = " is the most similar to line " .. similar .. " of old."
    end
    local _, line = text:sub(1, at):gsub("\n", "")
    local start, stop = at, at
    while start > 1 and text:byte(start - 1) ~= 10 do start = start - 1 end
    local _, count = old:gsub("\n", "")
    for _ = 0, math.min(count, 7) do stop = (text:find("\n", stop, true) or #text) + 1 end
    return message .. " Line " .. line + 1 .. alike .. " The file has:\n" .. (util.truncate(text:sub(start, stop - 1), 800))
end

-- Name the places of a text that was expected only once, so that the next call can choose without another look.
--@param text string LF source text.
--@param old string LF text that occurs several times.
--@return string Diagnostic for the model with the lines of the first five places.
local function repeated(text, old)
    local places, total, alone, line, counted, from = {}, 0, 0, 1, 1, 1
    while total < 1000 do
        local at = text:find(old, from, true)
        if not at then break end
        local _, passed = text:sub(counted, at - 1):gsub("\n", "")
        total, line, counted, from = total + 1, line + passed, at, at + #old
        if not embedded(text, at, from) then alone = alone + 1 end
        if total <= 5 then
            local start = at
            while start > 1 and text:byte(start - 1) ~= 10 and (at - start < 60 or text:byte(start) & 0xC0 == 0x80) do start = start - 1 end
            local shown = util.valid_utf8(text:sub(start, start + 160)):match("^[^\n]*")
            places[total] = "\n" .. line .. "  " .. util.truncate(util.trim(shown), 120)
        end
    end
    return "old text occurs " .. (total < 1000 and total or "1000 or more") .. " times. Add surrounding lines to choose one place"
        .. (alone == 1 and not old:find("\n", 1, true) and ", set whole to true for the one that is not part of a longer word" or "")
        .. ", or set all to true for every place:" .. table.concat(places) .. (total > 5 and "\n..." or "")
end

-- Match with normalized newlines, then map boundaries back to original byte positions in increasing order.
--@param text string Complete decoded source with its original CR and LF characters.
--@param args table Exact old and new text and optional all and whole flags.
--@param cancelled function|nil Read-only cancellation probe from the active tool context.
--@return string|nil Updated Unicode text, or nil if no safe match was available.
--@return integer|string Number of replacements on success or diagnostic on failure.
--@return table|nil Longer words around matches with their counts: left alone with whole, otherwise changed.
--@return string|nil How the indentation of the file differs from the request, when both texts were moved to fit.
--@effect Yields during dense replacements and discards partial output if the turn stops.
local function replace(text, args, cancelled)
    local old, new = util.lf(args.old), util.lf(args.new)
    if old == "" then return nil, "old must not be empty" end
    local normalized = text:find("\r", 1, true) and util.lf(text) or text
    local pair, extra = text:find("\r\n", 1, true), 0
    -- Advance the monotonic cursor over CRLF pairs omitted by normalization.
    --@param position integer One-based boundary in the LF-only text.
    --@return integer Corresponding one-based boundary in the original source.
    --@effect Advances the offset counter only as far as the next requested boundary.
    local function original(position)
        while pair and pair < position + extra do
            extra, pair = extra + 1, text:find("\r\n", pair + 2, true)
        end
        return position + extra
    end
    local default = ending(text)
    local chunks, blocks = {}, {}
    local cursor, offset, count, size = 1, 1, 0, 0
    local inside, checked = {}, #old <= 80 and not old:find("\n", 1, true)
    while true do
        local at = normalized:find(old, offset, true)
        if not at then break end
        local word = checked and embedded(normalized, at, at + #old)
        if word then inside[word] = (inside[word] or 0) + 1 end
        if word and args.whole then
            offset = at + #old
            goto continue
        end
        if count > 0 and not args.all then
            return nil, repeated(normalized, old)
        end
        local first, after = original(at), original(at + #old)
        local replacement = new
        if new:find("\n", 1, true) then
            local separator = ending(text:sub(first, after - 1), default)
            if separator ~= "\n" then replacement = new:gsub("\n", separator) end
        end
        size = size + first - cursor + #replacement
        if size > limit then return nil, "Replacement exceeds the 32 MiB in-memory edit limit." end
        chunks[#chunks + 1] = text:sub(cursor, first - 1)
        chunks[#chunks + 1] = replacement
        count, cursor, offset = count + 1, after, at + #old
        if #chunks >= 4096 then
            blocks[#blocks + 1], chunks = table.concat(chunks), {}
            if coroutine.isyieldable() then sched.tick() end
            if cancelled and cancelled() then return nil, "Edit cancelled." end
        end
        ::continue::
    end
    if count == 0 then
        if next(inside) then return nil, "old text occurs only inside longer words: " .. M.words(inside) end
        local found, fitted, shift
        if not args.all then found, fitted, shift = shifted(normalized, old, new) end
        if found then
            local updated, number, words = replace(text, { old = found, new = fitted }, cancelled)
            return updated, number, words, updated and shift
        end
        return nil, missing(normalized, old)
    end
    if size + #text - cursor + 1 > limit then return nil, "Edited text exceeds the 32 MiB in-memory limit." end
    chunks[#chunks + 1] = text:sub(cursor)
    blocks[#blocks + 1] = table.concat(chunks)
    return table.concat(blocks), count, inside
end

-- Make several exact replacements one after the other, or none of them.
--@param text string Complete decoded source.
--@param args table List of pairs, each with the old and the new text, in the field changes.
--@param cancelled function|nil Read-only cancellation probe from the active tool context.
--@return string|nil Updated Unicode text, or nil when at least one pair has no safe match.
--@return integer|string Number of replacements on success or one diagnostic for every pair that failed.
--@effect May yield during dense replacements.
local function series(text, args, cancelled)
    local count, problems = 0, {}
    for index, pair in ipairs(args.changes) do
        local updated, result = replace(text, { old = pair[1], new = pair[2] }, cancelled)
        if updated then text, count = updated, count + result
        else problems[#problems + 1] = "Change " .. index .. " of " .. #args.changes .. ": " .. tostring(result) end
    end
    if #problems > 0 then return nil, table.concat(problems, "\n") .. "\nNothing was changed." end
    return text, count
end

-- Prepare and publish a checked text generation, retaining the exact original for conflict detection. The encoding of
-- the arguments decides how a new or completely replaced file is stored. For a replacement or an addition it only
-- helps to read the original, whose encoding stays.
--@param path string Resolved Windows file path.
--@param args table Complete write content, optionally with append, or a validated exact replacement, or a list of them in the
-- field changes.
--@param cancelled function|nil Cancellation callback from the issuing conversation.
--@param keep function|nil Receives the original bytes just before they are replaced and returns true, or nil and a
-- diagnostic to leave the file unchanged. Without bytes the change has failed and the copy is of no use.
--@return integer|nil Encoded byte length on success, nil on failure.
--@return integer|string Number of replacements or a diagnostic for the model.
--@return string|nil Encoding of the published file.
--@return table|nil Longer words around the matches of a replacement, with their counts.
--@return string|nil Former encoding of a file that was converted.
--@return string|nil How the indentation of the file differs from the request, when both texts were moved to fit.
--@effect Creates missing parents only for a new document. Publishes via a sibling temporary file.
function M.publish(path, args, cancelled, keep)
    local preferred, problem = codec.name(args.encoding)
    if problem then return nil, problem end
    local entry = fsx.stat(path)
    if entry and (entry.dir or entry.reparse) then return nil, "Expected an ordinary text file." end
    local before, text, format, signature, selection
    if entry then
        local identity = native.fs_identity(path)
        if not identity or not entry.stamp then return nil, "Cannot identify the original file." end
        selection = identity .. entry.stamp
        local truncated
        before, truncated = native.fs_read(path, limit)
        if not before then return nil, tostring(truncated) end
        if truncated then return nil, "File exceeds the 32 MiB in-memory edit limit. Read it in pages." end
        signature = codec.signature(before)
        text, format = codec.decode(before, signature or preferred)
        if not text and preferred then text, format = codec.decode(before) end
        local plain = args.content ~= nil or args.changes ~= nil or not args.old:find("[\128-\255]")
        if preferred and plain and not signature and utf8.len(before) and not before:find("\0", 1, true)
            and not native.text_double(before, "ansi")
            and (before:find("[\128-\255]") or preferred:find("^UTF%-16")) then
            -- The same bytes also pass as another encoding. Without a match in the text itself only this reading is
            -- safe: new text in the other encoding would not fit the rest of the file.
            text, format = before, "UTF-8"
        end
        if not text then return nil, "Not lossless text. Check the file and encoding before editing." end
    elseif args.content == nil then return nil, fsx.missing(path)
    else format = preferred or "UTF-8" end
    local updated, count, inside, former, shift
    local change = args.changes and series or replace
    if args.content ~= nil then
        if entry and preferred and not args.append and preferred ~= format then
            if codec.label(preferred) ~= codec.label(format) then former = format end
            format, signature = preferred, preferred
        end
        updated, count = args.content, 1
        if text and text:find("[\r\n]") then updated = util.lf(updated):gsub("\n", ending(text)) end
        if args.append and text then updated = text .. updated end
        -- With other line ends cmd.exe loses its place behind a character of two bytes and runs parts of lines.
        if path:lower():find("%.bat$") or path:lower():find("%.cmd$") then updated = util.lf(updated):gsub("\n", "\r\n") end
    else
        updated, count, inside, shift = change(text, args, cancelled)
        if not updated and preferred and not signature then
            -- UTF-8 bytes often pass as text of a code page. The match proves which reading is right.
            local other, detected = codec.decode(before)
            if other and other ~= text then
                local result, number, words, moved_by = change(other, args, cancelled)
                if result then updated, count, inside, format, shift = result, number, words, detected, moved_by end
            end
        end
        if not updated then return nil, count end
    end
    -- Give text beyond ASCII the form its interpreter expects, unless the file or the call has already chosen one.
    local suited = M.suited(path)
    if suited and format == "UTF-8" and not preferred and updated:find("[\128-\255]") and not (text and text:find("[\128-\255]"))
        and codec.encode(updated, suited) then format = suited end
    if cancelled and cancelled() then return nil, "Write cancelled." end
    local encoded = codec.encode(updated, format)
    if not encoded then return nil, "Text cannot be represented in " .. format .. ". The file was not changed." end
    if before and not signature and (format == "UTF-16 LE" or format == "UTF-16 BE") then encoded = encoded:sub(3) end
    if before then
        if #encoded > limit then return nil, "Encoded file exceeds the 32 MiB edit limit." end
        local current = fsx.stat(path)
        if not current or current.reparse or current.dir or current.size ~= #before or
            current.stamp ~= entry.stamp or native.fs_read(path, #before + 1) ~= before then
            return nil, fsx.differs(path, "File changed during the operation. Read it again before editing.")
        end
        if encoded == before then return #encoded, count, format, inside, former, shift end
        if keep then
            local kept, reason = keep(before)
            if not kept then return nil, reason end
        end
    else
        local ok, err = fsx.mkdirs(util.dirname(path))
        if not ok then return nil, tostring(err) end
    end
    local ok, err = native.fs_write(path, encoded, not entry, before and native.sha256(before), selection, true)
    if not ok then
        if before and keep then keep() end
        return nil, tostring(err)
    end
    return #encoded, count, format, inside, former, shift
end

return M
