--[[
Author: WaterRun
Date: 2026-12-14
File: diff.lua
Description: The lua tool's diff module: line differences by Myers' linear-space algorithm with a cost cap, unified diff output, parsing of unified patches and applying them with line offsets. Line endings are kept; a patch without carriage returns applies to a CRLF file.
]]

local M = {}

-- The middle-snake search gives up beyond this many differences and treats the rest of the block as replaced.
local COST_LIMIT = 4000

-- Split text into lines without their final line feed.
--@param text string Text to split.
--@return table Lines; a carriage return before the line feed stays part of the line.
--@return boolean True when the text ends with a line feed or is empty.
local function split(text)
    local lines, at = {}, 1
    while at <= #text do
        local stop = text:find("\n", at, true)
        if not stop then lines[#lines + 1] = text:sub(at) return lines, false end
        lines[#lines + 1] = text:sub(at, stop - 1)
        at = stop + 1
    end
    return lines, true
end

-- Map equal lines of both files to the same small integers so comparisons are cheap. A last line
-- without a line feed differs from the same text with one.
--@param a table Old lines.
--@param a_final boolean True when the old text ends with a line feed.
--@param b table New lines.
--@param b_final boolean True when the new text ends with a line feed.
--@return table Old line identifiers.
--@return table New line identifiers.
local function intern(a, a_final, b, b_final)
    local ids, next_id, x, y = {}, 0, {}, {}
    for _, side in ipairs({ { a, a_final, x }, { b, b_final, y } }) do
        local lines, final, out = side[1], side[2], side[3]
        for index, line in ipairs(lines) do
            local key = (index == #lines and not final) and line or line .. "\n"
            local id = ids[key]
            if not id then next_id = next_id + 1 id = next_id ids[key] = id end
            out[index] = id
        end
    end
    return x, y
end

-- Record matching line pairs between x[lo1+1..hi1] and y[lo2+1..hi2], recursing on middle snakes.
--@param x table Old line identifiers.
--@param y table New line identifiers.
--@param lo1 integer Old range start (exclusive).
--@param hi1 integer Old range end (inclusive).
--@param lo2 integer New range start (exclusive).
--@param hi2 integer New range end (inclusive).
--@param pairs_out table Receives {old, new} index pairs of equal lines.
--@return nil No return value.
--@effect Appends to pairs_out in increasing order.
local function compare(x, y, lo1, hi1, lo2, hi2, pairs_out)
    while lo1 < hi1 and lo2 < hi2 and x[lo1 + 1] == y[lo2 + 1] do
        lo1, lo2 = lo1 + 1, lo2 + 1
        pairs_out[#pairs_out + 1] = { lo1, lo2 }
    end
    local tail = {}
    while hi1 > lo1 and hi2 > lo2 and x[hi1] == y[hi2] do
        tail[#tail + 1] = { hi1, hi2 }
        hi1, hi2 = hi1 - 1, hi2 - 1
    end
    local n, m = hi1 - lo1, hi2 - lo2
    if n > 0 and m > 0 then
        local max = math.min((n + m + 1) // 2, COST_LIMIT)
        local offset, delta = max + 1, n - m
        local front = delta % 2 ~= 0
        local v1, v2 = {}, {}
        for index = 0, 2 * max + 2 do v1[index], v2[index] = -1, -1 end
        v1[offset + 1], v2[offset + 1] = 0, 0
        local k1start, k1end, k2start, k2end = 0, 0, 0, 0
        local split_x, split_y
        for d = 0, max - 1 do
            for k1 = -d + k1start, d - k1end, 2 do
                local index = offset + k1
                local px
                if k1 == -d or (k1 ~= d and v1[index - 1] < v1[index + 1]) then px = v1[index + 1]
                else px = v1[index - 1] + 1 end
                local py = px - k1
                while px < n and py < m and x[lo1 + px + 1] == y[lo2 + py + 1] do px, py = px + 1, py + 1 end
                v1[index] = px
                if px > n then k1end = k1end + 2
                elseif py > m then k1start = k1start + 2
                elseif front then
                    local other = offset + delta - k1
                    if other >= 0 and other <= 2 * max + 2 and v2[other] ~= -1 and px >= n - v2[other] then
                        split_x, split_y = px, py
                        break
                    end
                end
            end
            if split_x then break end
            for k2 = -d + k2start, d - k2end, 2 do
                local index = offset + k2
                local px
                if k2 == -d or (k2 ~= d and v2[index - 1] < v2[index + 1]) then px = v2[index + 1]
                else px = v2[index - 1] + 1 end
                local py = px - k2
                while px < n and py < m and x[hi1 - px] == y[hi2 - py] do px, py = px + 1, py + 1 end
                v2[index] = px
                if px > n then k2end = k2end + 2
                elseif py > m then k2start = k2start + 2
                elseif not front then
                    local other = offset + delta - k2
                    if other >= 0 and other <= 2 * max + 2 and v1[other] ~= -1 then
                        local fx = v1[other]
                        if fx >= n - px then
                            split_x, split_y = fx, offset + fx - other
                            break
                        end
                    end
                end
            end
            if split_x then break end
        end
        if split_x then
            compare(x, y, lo1, lo1 + split_x, lo2, lo2 + split_y, pairs_out)
            compare(x, y, lo1 + split_x, hi1, lo2 + split_y, hi2, pairs_out)
        end
    end
    for index = #tail, 1, -1 do pairs_out[#pairs_out + 1] = tail[index] end
end

-- Compute the edit script between two line lists.
--@param a table Old lines.
--@param a_final boolean True when the old text ends with a line feed.
--@param b table New lines.
--@param b_final boolean True when the new text ends with a line feed.
--@return table Operations {op = " ", "-" or "+", a = old line number or nil, b = new line number or nil, line = text}.
local function script(a, a_final, b, b_final)
    local x, y = intern(a, a_final, b, b_final)
    local matched = {}
    compare(x, y, 0, #a, 0, #b, matched)
    local ops, i, j = {}, 1, 1
    matched[#matched + 1] = { #a + 1, #b + 1 }
    for _, pair in ipairs(matched) do
        while i < pair[1] do ops[#ops + 1] = { op = "-", a = i, line = a[i] } i = i + 1 end
        while j < pair[2] do ops[#ops + 1] = { op = "+", b = j, line = b[j] } j = j + 1 end
        if pair[1] <= #a then ops[#ops + 1] = { op = " ", a = i, b = j, line = a[i] } end
        i, j = pair[1] + 1, pair[2] + 1
    end
    return ops
end

-- Compare two texts line by line.
--@param old string Old text.
--@param new string New text.
--@return table Operations {op, a, b, line}; op is " " for an unchanged line, "-" for a removed one and "+" for an added one.
function M.lines(old, new)
    local a, a_final = split(old)
    local b, b_final = split(new)
    return script(a, a_final, b, b_final)
end

-- Format a hunk range as unified diff numbers.
--@param start integer First line number, or the line before an empty range.
--@param count integer Number of lines.
--@return string "start" for one line, otherwise "start,count".
local function range(start, count)
    if count == 1 then return tostring(start) end
    return start .. "," .. count
end

-- Produce a unified diff.
--@param old string Old text.
--@param new string New text.
--@param options table|nil context lines (default 3), from and to file names (default "a" and "b").
--@return string Unified diff, or "" when the texts are equal.
function M.unified(old, new, options)
    local o = type(options) == "table" and options or {}
    local context = math.max(0, math.tointeger(o.context) or 3)
    if old == new then return "" end
    local a, a_final = split(old)
    local b, b_final = split(new)
    local ops = script(a, a_final, b, b_final)
    local out = { "--- " .. (o.from or "a"), "+++ " .. (o.to or "b") }
    local index = 1
    while index <= #ops do
        while index <= #ops and ops[index].op == " " do index = index + 1 end
        if index > #ops then break end
        local first = math.max(1, index - context)
        local last, quiet = index, 0
        local cursor = index
        while cursor <= #ops do
            if ops[cursor].op == " " then
                quiet = quiet + 1
                if quiet > 2 * context then break end
            else
                quiet, last = 0, cursor
            end
            cursor = cursor + 1
        end
        last = math.min(#ops, last + context)
        local a_start, b_start, a_count, b_count = nil, nil, 0, 0
        local body = {}
        for k = first, last do
            local op = ops[k]
            if op.op ~= "+" then a_count = a_count + 1 a_start = a_start or op.a end
            if op.op ~= "-" then b_count = b_count + 1 b_start = b_start or op.b end
            body[#body + 1] = op.op .. op.line
            if op.op ~= "+" and op.a == #a and not a_final or op.op == "+" and op.b == #b and not b_final then
                body[#body + 1] = "\\ No newline at end of file"
            end
        end
        if not a_start then
            a_start = 0
            for k = first, 1, -1 do if ops[k].a then a_start = ops[k].a break end end
        end
        if not b_start then
            b_start = 0
            for k = first, 1, -1 do if ops[k].b then b_start = ops[k].b break end end
        end
        out[#out + 1] = "@@ -" .. range(a_start, a_count) .. " +" .. range(b_start, b_count) .. " @@"
        for _, line in ipairs(body) do out[#out + 1] = line end
        index = last + 1
    end
    return table.concat(out, "\n") .. "\n"
end

-- Parse a unified diff into file sections and hunks.
--@param patch string Unified diff text, possibly covering several files, with LF or CRLF line ends.
--@return table Files {old = name, new = name, path = new name without a/ or b/ prefix and timestamp,
-- hunks = {{old_start, old_count, new_start, new_count, lines = {{op, text}}, old_eof, new_eof}}}.
--@error Raises on a malformed hunk header or a hunk shorter than its header says.
function M.parse(patch)
    local lines = split((patch:gsub("\r\n", "\n")))
    local files, current, index = {}, nil, 1
    -- Remove a git a/ or b/ prefix and a trailing timestamp from a file header name.
    --@param name string Name after "--- " or "+++ ".
    --@return string Clean path.
    local function clean(name)
        name = name:gsub("\t.*$", "")
        if name:match('^".*"$') then name = name:sub(2, -2) end
        return (name:gsub("^[ab]/", ""))
    end
    while index <= #lines do
        local line = lines[index]
        if line:sub(1, 4) == "--- " and (lines[index + 1] or ""):sub(1, 4) == "+++ " then
            current = { old = line:sub(5), new = lines[index + 1]:sub(5), hunks = {} }
            current.path = clean(current.new)
            if current.path == "/dev/null" then current.path = clean(current.old) end
            files[#files + 1] = current
            index = index + 2
        elseif line:sub(1, 3) == "@@ " then
            local s1, c1, s2, c2 = line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@")
            if not s1 then error("diff: malformed hunk header: " .. line, 2) end
            if not current then
                current = { hunks = {} }
                files[#files + 1] = current
            end
            local hunk = { old_start = tonumber(s1), old_count = tonumber(c1) or 1, new_start = tonumber(s2),
                new_count = tonumber(c2) or 1, lines = {} }
            local want_old, want_new = hunk.old_count, hunk.new_count
            index = index + 1
            while want_old > 0 or want_new > 0 or (lines[index] or ""):sub(1, 1) == "\\" do
                local text = lines[index]
                if text == nil then error("diff: hunk at '" .. line .. "' ends early", 2) end
                local op = text:sub(1, 1)
                if op == "\\" then
                    local previous = hunk.lines[#hunk.lines]
                    if previous then
                        if previous[1] ~= "+" then hunk.old_eof = true end
                        if previous[1] ~= "-" then hunk.new_eof = true end
                    end
                else
                    if text == "" then op = " " text = " " end
                    if op ~= " " and op ~= "-" and op ~= "+" then error("diff: unexpected line in hunk: " .. text, 2) end
                    hunk.lines[#hunk.lines + 1] = { op, text:sub(2) }
                    if op ~= "+" then want_old = want_old - 1 end
                    if op ~= "-" then want_new = want_new - 1 end
                end
                index = index + 1
            end
            current.hunks[#current.hunks + 1] = hunk
        else
            index = index + 1
        end
    end
    return files
end

-- Compare two lines while ignoring one trailing carriage return on either side.
--@param left string File line.
--@param right string Patch line.
--@return boolean True when the lines are equal apart from CR.
local function same(left, right)
    if left == right then return true end
    return left:gsub("\r$", "") == right:gsub("\r$", "")
end

-- Apply a unified diff to text. Hunks may have moved; each is searched nearest its stated line.
--@param text string Original text.
--@param patch string|table Unified diff for one file, or one file entry from diff.parse.
--@return string|nil Patched text, or nil when a hunk does not apply.
--@return string|nil Message naming the failed hunk.
--@error Raises when a patch string covers several files or is malformed.
function M.apply(text, patch)
    local entry = patch
    if type(patch) == "string" then
        local files = M.parse(patch)
        if #files ~= 1 then error("diff: the patch covers " .. #files .. " files; apply entries of diff.parse one by one", 2) end
        entry = files[1]
    end
    local lines, final = split(text)
    local crlf = #lines > 0 and lines[1]:sub(-1) == "\r"
    local out, cursor, shift = {}, 1, 0
    for number, hunk in ipairs(entry.hunks or {}) do
        local expected = {}
        for _, item in ipairs(hunk.lines) do if item[1] ~= "+" then expected[#expected + 1] = item[2] end end
        local base = (hunk.old_count == 0 and hunk.old_start or hunk.old_start - 1) + 1
        local want = base + shift
        local found
        for distance = 0, #lines do
            for _, start in ipairs(distance == 0 and { want } or { want - distance, want + distance }) do
                if start >= cursor and start + #expected - 1 <= #lines then
                    local ok = true
                    for k = 1, #expected do
                        if not same(lines[start + k - 1], expected[k]) then ok = false break end
                    end
                    if ok then found = start break end
                end
            end
            if found then break end
            if want - distance < cursor and want + distance + #expected - 1 > #lines then break end
        end
        if not found then
            return nil, "diff: hunk " .. number .. " (@@ -" .. hunk.old_start .. "," .. hunk.old_count .. " @@) does not apply"
        end
        for k = cursor, found - 1 do out[#out + 1] = lines[k] end
        local at = found
        for _, item in ipairs(hunk.lines) do
            if item[1] == " " then out[#out + 1] = lines[at] at = at + 1
            elseif item[1] == "-" then at = at + 1
            else
                local added = item[2]
                if crlf and added:sub(-1) ~= "\r" then added = added .. "\r" end
                out[#out + 1] = added
            end
        end
        shift = found - base
        cursor = at
        if hunk.new_eof then final = false elseif hunk.old_eof then final = true end
    end
    for k = cursor, #lines do out[#out + 1] = lines[k] end
    if #out == 0 then return "" end
    if not final and crlf then out[#out] = out[#out]:gsub("\r$", "") end
    local result = table.concat(out, "\n")
    if final then result = result .. "\n" end
    return result
end

return M
