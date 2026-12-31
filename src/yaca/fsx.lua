--[[
Author: WaterRun
Date: 2027-01-01
File: fsx.lua
Description: File system conveniences over yaca.native: recursive directory creation, text reads with encoding repair, reads of large files in pieces, sizes of whole folders and cooperative recursive walks for search.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local codec = require("yaca.text")

local M = {}

-- Bytes of a large file examined at a time. A slow computer needs about ten milliseconds for them.
M.PIECE = 256 * 1024
-- Longest line kept in one piece.
M.LONGEST_LINE = 16 * 1024 * 1024

-- Directories that searches and listings skip because they are large and rarely relevant.
M.SKIP_DIRECTORIES = {
    [".git"] = true, [".svn"] = true, [".hg"] = true, ["node_modules"] = true,
    ["__yaca__"] = true, ["__pycache__"] = true, [".venv"] = true,
}

-- Order directory entries by name, ignoring case, so listings are stable.
--@param left table First directory entry.
--@param right table Second directory entry.
--@return boolean True when left sorts before right.
function M.by_name(left, right)
    return left.name:lower() < right.name:lower()
end

-- Put a listing into the order that NTFS gives it. FAT and exFAT return entries in the order of their creation.
--@param entries table|nil Result of fs_list.
--@param ... any Message of a failed listing.
--@return table|nil The same list.
--@return ... any The message.
--@effect Sorts the list in place, only when it is out of order.
function M.ordered(entries, ...)
    for index = 2, entries and #entries or 0 do
        if entries[index].name:upper() < entries[index - 1].name:upper() then
            -- Compare two names without regard to ASCII case.
            --@param left table Entry.
            --@param right table Entry.
            --@return boolean True when the first one comes first.
            table.sort(entries, function(left, right) return left.name:upper() < right.name:upper() end)
            break
        end
    end
    return entries, ...
end

-- Create a directory and any missing parents.
--@param path string Absolute directory path.
--@return boolean|nil True on success, nil on failure.
--@return string|nil Error message on failure.
--@effect Creates directories.
function M.mkdirs(path)
    path = util.normalize(path)
    local existing, reason = native.fs_stat(path)
    if existing then
        if existing.dir then return true end
        return nil, "not a directory: " .. path
    end
    -- Nobody can create a share from here, and a server that is away gives no better answer for the folders above.
    if path:find("^\\\\[^\\]+\\?[^\\]*$") or not native.fs_answers(path) then return nil, reason end
    local parent = util.dirname(path)
    if parent ~= path then
        local ok, err = M.mkdirs(parent)
        if not ok then return nil, err end
    end
    return native.fs_mkdir(path)
end

-- Tell whether a path exists.
--@param path string Absolute path.
--@return table|nil Stat table (dir, reparse, size, mtime) when it exists and is accessible.
function M.stat(path)
    return (native.fs_stat(path))
end

-- Read where a link leads that is found in place of a folder.
--@param path string Absolute path of the link.
--@return string|nil Absolute target, nil for anything that is no link to another place.
function M.link(path)
    local target = native.fs_link(path)
    if not target or target == "" then return nil end
    return util.canonical(util.join(util.dirname(path), target))
end

-- Follow the links in a path.
--@param path string Absolute path.
--@return string The same place without links, as far as they can be read.
function M.real(path)
    -- Every question to a server that is away takes seconds, and links on a server count from there.
    if path:find("^\\\\") then return path end
    for _ = 1, 16 do
        local at, rest = util.normalize(path), ""
        local target
        while #at > 3 do
            local stat = M.stat(at)
            target = stat and stat.reparse and M.link(at)
            if target then break end
            rest, at = "\\" .. util.basename(at) .. rest, util.dirname(at)
        end
        if not target then return path end
        path = target .. rest
    end
    return path
end

-- Find links in a folder that lead out of it. Several programs that empty a folder follow them and delete what they find.
--@param root string Absolute folder.
--@param milliseconds integer Time to spend at most.
--@param all boolean|nil True to count every link that leads out of the folder in which it lies.
--@param rest function|nil Called for every folder; may yield to keep the window responsive.
--@return string|nil First such link.
--@return string|nil Its target.
function M.leading_out(root, milliseconds, all, rest)
    local began, stack, real = native.now_ms(), { root }, M.real(root)
    while #stack > 0 and ((native.now_ms() - began) & 0xffffffff) < milliseconds do
        local folder = table.remove(stack)
        if rest then rest() end
        for _, entry in ipairs(native.fs_list(folder) or {}) do
            if entry.dir then
                local path = util.join(folder, entry.name)
                local target = entry.reparse and M.link(path)
                local below = all and folder:sub(#util.normalize(root) + 1) or ""
                if target and not util.is_within(target, util.normalize(root) .. below) and not util.is_within(target, util.normalize(real) .. below) then return path, target end
                if not entry.reparse then stack[#stack + 1] = path end
            end
        end
    end
end

-- Find out whether a path leads through a link that lies below a folder.
--@param path string Absolute path.
--@param root string Absolute folder, which may itself be reached through links.
--@return string|nil The first link on the way, not the last part of the path.
--@return string|nil Its target.
function M.behind_link(path, root)
    if not util.is_within(path, root) then return nil end
    local at = util.normalize(root)
    local parts = {}
    for part in path:sub(#at + 1):gmatch("[^\\]+") do parts[#parts + 1] = part end
    for index = 1, #parts - 1 do
        at = util.join(at, parts[index])
        local stat = M.stat(at)
        local target = stat and stat.reparse and M.link(at)
        if target then return at, target end
    end
end

-- Explain why M.stat found nothing. A file that is there but refused, or whose server is away, is not a missing one.
--@param path string Absolute path.
--@param noun string|nil What was expected there, "File" by default.
--@return string Message for the model.
function M.missing(path, noun)
    local _, reason = native.fs_stat(path)
    reason = tostring(reason or "")
    if reason == "" or reason:find("error [23]%)") then return (noun or "File") .. " not found: " .. path end
    return "Cannot open " .. path .. ": " .. reason
end

-- Decode a byte string without mistaking a cut UTF-8 suffix for a legacy code page.
--@param bytes string Raw bytes without an initial BOM.
--@param truncated boolean True when a read limit may have split the last character.
--@param legacy boolean True when the text around it may be in the code page. A few of its words are also valid UTF-8.
--@param name string|nil Encoding of such text from codec.legacy, the Windows ANSI code page by default.
--@return string UTF-8 text, using the code page for legacy files.
local function decode(bytes, truncated, legacy, name)
    local valid, invalid = utf8.len(bytes)
    if not valid and truncated and #bytes - invalid < 3 then
        -- Preserve a valid prefix if the read stopped partway through its next character.
        local lead = bytes:byte(invalid)
        local width
        if lead >= 0xC2 and lead <= 0xDF then width = 2
        elseif lead >= 0xE0 and lead <= 0xEF then width = 3
        elseif lead >= 0xF0 and lead <= 0xF4 then width = 4 end
        if width and #bytes - invalid + 1 < width and not bytes:find("[^\128-\191]", invalid + 1) then
            bytes = bytes:sub(1, invalid - 1)
            valid = true
        end
    end
    if not valid or legacy and native.text_double(bytes, "ansi") then
        local decoded = codec.convert(bytes, name or "ANSI")
        bytes = utf8.len(decoded) and decoded or util.valid_utf8(bytes)
    end
    return bytes
end

-- Read a file as UTF-8 text, converting legacy ANSI text when it is not valid UTF-8.
--@param path string Absolute file path.
--@param limit integer|nil Maximum number of bytes to read.
--@param encoding string|nil Explicit text format for an unsigned full document.
--@return string|nil Text with LF line ends, or nil on failure.
--@return boolean|string Truncated flag on success, error message on failure.
--@return boolean|nil True when the file looks binary.
function M.read_text(path, limit, encoding)
    local bytes, truncated = native.fs_read(path, limit)
    if not bytes then return nil, truncated end
    if not truncated then
        local preferred, err = codec.name(encoding)
        if err then return nil, err end
        local text = codec.decode(bytes, codec.signature(bytes) or preferred)
        if text then return util.lf(text), false, false end
        if preferred or codec.signature(bytes) then return "", false, true end
    end
    if bytes:sub(1, 2) == "\255\254" or bytes:sub(1, 2) == "\254\255" then
        local source = bytes:sub(3)
        if truncated then source = source:sub(1, #source - #source % 2) end
        local decoded = native.text_utf16(source, false, bytes:byte(1) == 254)
        if not decoded and truncated and #source >= 2 then
            decoded = native.text_utf16(source:sub(1, -3), false, bytes:byte(1) == 254)
        end
        if decoded then return util.lf(decoded), truncated, false end
        return "", truncated, true
    end
    if bytes:find("\0", 1, true) then return "", truncated, true end
    bytes = bytes:gsub("^\239\187\191", "")
    return util.lf(decode(bytes, truncated, true, not utf8.len(bytes) and codec.legacy(bytes) or nil)), truncated, false
end

-- Tell text in an older code page from UTF-8 by one block of a file.
--@param block string Bytes as read, possibly beginning or ending inside a character.
--@param first boolean True for the first block.
--@param last boolean True for the final block.
--@return boolean True when the block cannot be part of a UTF-8 file.
local function foreign(block, first, last)
    local from = first and 1 or #block:match("^[\128-\191]?[\128-\191]?[\128-\191]?") + 1
    local length, at = utf8.len(block, from)
    if length then return false end
    -- A character cut off by the end of the block goes on in the next one.
    return last or #block - at > 2 or not block:find("^[\194-\244][\128-\191]*$", at)
end

-- Convert the next block of UTF-16 text, leaving a character that goes on in the following block.
--@param block string Bytes that were not converted yet.
--@param format string "UTF-16 LE" or "UTF-16 BE".
--@param last boolean True when nothing follows.
--@return string|nil UTF-8 text, nil when the bytes are not valid.
--@return string Bytes to put before the next block, or an error message.
local function wide_block(block, format, last)
    local length = #block - #block % 2
    local big = format == "UTF-16 BE"
    if length >= 2 then
        local high = block:byte(big and length - 1 or length)
        if high >= 0xD8 and high <= 0xDB then length = length - 2 end
    end
    if last and length < #block then return nil, "Incomplete " .. format .. " character at EOF." end
    local text = native.text_utf16(block:sub(1, length), false, big)
    if not text then return nil, "Invalid " .. format .. " text." end
    return text, block:sub(length + 1)
end

-- Take long runs of zero bytes out of a block. A power failure or a crash often leaves them in a log or a settings file,
-- where the last writes should be.
--@param block string Bytes with at least one zero byte.
--@return string|nil Text around the runs, nil when the block looks like binary data or unsigned UTF-16.
local function without_gaps(block)
    -- A run at either end may go on in the next block, so its length says nothing.
    local first, stop = block:find("[^\0]"), block:match("^.*[^\0]()")
    if not first then return "" end
    local text = block:sub(first, stop - 1):gsub("\0\0\0\0\0\0\0\0+", "")
    return not text:find("[\0-\8\14-\26\28-\31]") and text or nil
end

-- Visit a text file of any size in pieces that end where a line ends.
--@param path string Absolute UTF-8 path.
--@param size integer Byte length at the start of the operation; ignore subsequent appends.
--@param visit function Receives the bytes of a piece, the number of its first line and a function that converts whole
-- lines of it to UTF-8, given these and true for a single line. Line ends are as in the file. Returning false ends the
-- visit.
--@param checkpoint function Returns false on cancellation and may yield between pieces.
--@param encoding string|nil Optional encoding hint for an unsigned file. A file signature takes precedence.
--@return integer|nil Bytes examined; nil on failure.
--@return string|nil Error message on failure.
--@effect Reads the file in blocks. Only a line beyond M.LONGEST_LINE is divided between two pieces.
function M.read_pieces(path, size, visit, checkpoint, encoding)
    local hint, unsupported = codec.name(encoding)
    if unsupported then return nil, unsupported end
    local file <close>, err = native.fs_open_read(path)
    if not file then return nil, err end
    local remaining, number, signed, wide, odd = size, 1, nil, false, ""
    local parts, held, piece, fits, plain, page = {}, 0, nil, nil, nil, nil
    -- Convert whole lines. A piece that does not fit the hint is taken as without one, although some of its lines may look
    -- right in the wrong encoding. The first piece with other text tells its code page for the whole file.
    --@param bytes string Lines of the current piece.
    --@param single boolean|nil True for one line without its end.
    --@return string The same lines in UTF-8.
    --@effect Remembers whether the current piece fits the hint and whether it is UTF-8 as a whole.
    local function convert(bytes, single)
        if wide then return bytes end
        if hint and fits == nil then fits = codec.decode(piece, hint) or false end
        local text = fits and (bytes == piece and fits or codec.decode(bytes, hint))
        if text then return text end
        if plain == nil then plain = utf8.len(piece) and (signed or not native.text_double(piece, "ansi")) or false end
        if plain then return bytes end
        if signed then return util.valid_utf8(bytes) end
        page = page or codec.legacy(piece)
        -- Each line is taken for itself, as on a page of M.read_lines.
        if page ~= "ANSI" then
            -- Convert a line in the code page.
            --@param line string One line without its end.
            --@return string|nil The same in UTF-8, nil to keep a line that is in UTF-8 already.
            return (bytes:gsub("[^\r\n]+", function(line) return not utf8.len(line) and codec.convert(line, page) or nil end))
        end
        return single and decode(bytes, false, true) or native.text_lines(bytes)
    end
    while remaining > 0 do
        if not checkpoint() then return nil, "cancelled" end
        local block, reason = file:read(math.min(M.PIECE, remaining))
        if reason then return nil, util.valid_utf8(reason) end
        if not block or #block == 0 then return nil, "File changed while it was being read." end
        local first = remaining == size
        remaining = remaining - #block
        if first then
            local skip
            signed, skip = codec.signature(block)
            if signed then hint, block = nil, block:sub(skip + 1) end
            wide = (signed or hint or ""):find("^UTF%-16") ~= nil
        end
        if wide then
            block, odd = wide_block(odd .. block, signed or hint, remaining == 0)
            if not block then return nil, odd end
        elseif block:find("\0", 1, true) then
            block = without_gaps(block)
            if not block then return nil, "looks like a binary file" end
        end
        local _, stop = native.text_breaks(block)
        if remaining == 0 then stop = #block
        elseif stop == 0 and held + #block > M.LONGEST_LINE then
            -- These characters are never the second byte of another one.
            stop = block:match("^.*()[\1-\63]") or #block
        end
        if stop == 0 and remaining > 0 then
            parts[#parts + 1], held = block, held + #block
        else
            parts[#parts + 1] = block:sub(1, stop)
            local text = table.concat(parts)
            parts, held, piece, fits, plain = { block:sub(stop + 1) }, #block - stop, text, nil, nil
            if text ~= "" and visit(text, number, convert) == false then return size - remaining end
            number = number + native.text_breaks(text)
        end
    end
    return size
end

-- Visit a page of lines without retaining skipped text or a long unterminated line.
--@param path string Absolute UTF-8 path.
--@param size integer Byte length at the start of the operation; ignore subsequent appends.
--@param offset integer First requested line, starting at one.
--@param visit function Receives the line number and a UTF-8 preview, returning false when full.
--@param checkpoint function Returns false on cancellation and may yield between blocks.
--@param encoding string|nil Optional encoding hint for unsigned logs. A file signature takes precedence.
--@return integer|nil Last accepted or skipped line number; nil on failure.
--@return boolean|string True when more lines remain, false at EOF or an error message on failure.
--@return string|nil Encoding of the file as far as it was read, "ANSI", "OEM" or "GBK" for unsigned text that is not UTF-8. A page
-- without any special character says nothing about the encoding, so skipped lines and the rest of the block count. If there
-- is none in these either and the file goes on, the result is "ASCII".
--@return string|nil First line ending found: CRLF, LF or CR; nil for a single line without one.
--@return integer|nil Zero bytes left out of the part that was read.
--@effect Reads a single file handle in bounded blocks and closes it on every exit.
--@error Propagates callback failures after closing the reader.
function M.read_lines(path, size, offset, visit, checkpoint, encoding)
    local preferred, unsupported = codec.name(encoding)
    if unsupported then return nil, unsupported end
    local file <close>, err = native.fs_open_read(path)
    if not file then return nil, err end
    local remaining, number, prefix = size, 0, ""
    local after_cr, pending, carry, wide, failure = false, false, "", false, nil
    local legacy, page, newline, zeros, beyond = false, nil, nil, 0, false
    -- Complete one logical line, keeping its preview in the result only if space remains.
    --@param none Uses the current prefix and line counter.
    --@return boolean True when scanning should continue.
    --@effect Delivers the line, increments the counter and discards its buffered bytes.
    local function finish()
        local next_line = number + 1
        if next_line >= offset then
            local value
            if preferred and not wide then
                local format = preferred == "UTF-8 BOM" and "UTF-8" or preferred
                for bytes = #prefix, math.max(0, #prefix - (#prefix > 2000 and 3 or 0)), -1 do
                    value = codec.decode(prefix:sub(1, bytes), format)
                    if value then break end
                end
                if not value then failure = "Line " .. next_line .. " is not valid " .. format return false end
            else
                value = decode(prefix, #prefix > 2000, legacy, page)
            end
            local text, clipped = util.truncate(value, 2000)
            if not visit(next_line, text .. (clipped and " [...]" or "")) then return false end
        end
        number, prefix, pending = next_line, "", false
        return true
    end
    -- Say how far the file was read.
    --@param more boolean True when lines follow.
    --@return integer|nil Last line number, or nil after a line in another encoding.
    --@return boolean|string The argument, or the error message.
    --@return string|nil Encoding.
    --@return string|nil Line ending.
    --@return integer|nil Zero bytes left out.
    local function result(more)
        if failure then return nil, failure end
        -- What follows an ASCII beginning may be in any encoding, which matters to a script that reads the rest.
        return number, more, preferred or legacy and page or (beyond or remaining == 0) and "UTF-8" or "ASCII", newline, zeros
    end
    while remaining > 0 do
        if remaining < size and not checkpoint() then return nil, "cancelled" end
        local block, reason = file:read(math.min(65536, remaining))
        if reason then return nil, util.valid_utf8(reason) end
        if not block or #block == 0 then return nil, "File changed while it was being read." end
        local first = remaining == size
        remaining = remaining - #block
        if first then
            local signed, skip = codec.signature(block)
            preferred = signed or preferred
            wide = preferred == "UTF-16 LE" or preferred == "UTF-16 BE"
            block = block:sub(skip + 1)
        end
        if wide then
            block, carry = wide_block(carry .. block, preferred, remaining == 0)
            if not block then return nil, carry end
        elseif block:find("\0", 1, true) then
            local text = without_gaps(block)
            if not text then return nil, "looks like a binary file" end
            zeros, block = zeros + #block - #text, text
        end
        local pos, breaks, _, high = 1, native.text_breaks(block, after_cr)
        beyond = beyond or high
        if high and not preferred then
            legacy = legacy or foreign(block, first, remaining == 0)
                or first and remaining == 0 and native.text_double(block, "ansi")
            if legacy then page = page or codec.legacy(block) end
        end
        if newline and block ~= "" and number + breaks + 1 < offset then
            -- The page begins later. Counting the whole block is far quicker than going through its lines.
            local final = block:byte(-1)
            number, pending, after_cr, pos = number + breaks, final ~= 10 and final ~= 13, final == 13, #block + 1
        end
        while pos <= #block do
            if after_cr and block:byte(pos) == 10 then pos = pos + 1 end
            after_cr = false
            if pos > #block then break end
            local stop = block:find("[\r\n]", pos)
            if stop and not newline then
                newline = block:byte(stop) == 10 and "LF" or (stop == #block or block:byte(stop + 1) == 10) and "CRLF" or "CR"
            end
            pending = true
            if number + 1 >= offset and #prefix < 2004 then
                local last = stop and stop - 1 or #block
                prefix = prefix .. block:sub(pos, math.min(last, pos + 2003 - #prefix))
            end
            if not stop then break end
            if not finish() then return result(true) end
            after_cr, pos = block:byte(stop) == 13, stop + 1
        end
    end
    if (pending or number == 0) and not finish() then return result(true) end
    return result(false)
end

-- Walk readable directories depth-first, skipping configured directory names and reparse points. The files of a directory
-- come in order of their names, then its subdirectories.
--@param root string Absolute directory to start from.
--@param visit function Called as visit(path, entry); returning false stops the walk.
--@param yield function|nil Called periodically. Returning false cancels the remaining walk.
--@param excluded string|nil Application-owned data folder omitted from a workspace scan.
--@return integer Number of files visited.
--@return integer Count of directories that could not be enumerated.
--@return table Counts of deliberately omitted directory names, links and private data.
--@effect Reads directories; may yield the running coroutine through the supplied function.
function M.walk(root, visit, yield, excluded)
    local stack, count, seen, skipped = { util.normalize(root) }, 0, 0, 0
    local omitted = {}
    while #stack > 0 do
        local directory = table.remove(stack)
        local entries = native.fs_list(directory)
        if not entries then entries, skipped = {}, skipped + 1 end
        table.sort(entries, M.by_name)
        local below = {}
        for _, entry in ipairs(entries) do
            local path = util.join(directory, entry.name)
            seen = seen + 1
            if yield and seen % 256 == 0 and yield() == false then return count, skipped, omitted end
            local name = entry.name:lower()
            local reason = entry.reparse and "links" or entry.dir and
                ((excluded and util.is_within(path, excluded) and "private data") or (M.SKIP_DIRECTORIES[name] and name))
            if reason then
                omitted[reason] = (omitted[reason] or 0) + 1
            elseif entry.dir then
                below[#below + 1] = path
            else
                count = count + 1
                if visit(path, entry) == false then return count, skipped, omitted end
            end
        end
        for index = #below, 1, -1 do stack[#stack + 1] = below[index] end
    end
    return count, skipped, omitted
end

-- Find the way to the real system folder. 64-bit Windows shows a 32-bit program SysWOW64 in the place of System32.
--@param none No arguments.
--@return function Takes a folder and returns the name under which its real content can be listed.
--@effect Reads the version of Windows and file attributes.
function M.unredirected()
    local windows = util.normalize(native.env_get("SystemRoot") or "C:\\Windows")
    local seen, real = (windows .. "\\System32"):lower(), windows .. "\\Sysnative"
    local needed = native.sys_info().wow64 and native.fs_stat(real .. "\\ntdll.dll") ~= nil
    -- Rename the system folder and everything below it.
    --@param folder string Absolute path.
    --@return string Path to list.
    return function(folder)
        if not needed or folder:sub(1, #seen):lower() ~= seen or folder:find("^[^\\]", #seen + 1) then return folder end
        return real .. folder:sub(#seen + 1)
    end
end

-- Largest files whose names are counted, and the size from which a file matters for that.
local NAMED, NAMED_SIZE = 300, 1 << 20

-- Name the large files that have further names. Snapshots and backups often share unchanged files this way, and then
-- deleting one of them frees next to nothing.
--@param largest table Files of at least NAMED_SIZE, each with path and size, in any order.
--@param late function|nil Tells that the time for the count is over.
--@return string|nil Remark, or nil when each file that was looked at has a single name.
--@effect Sorts the list and opens the largest files for their metadata.
local function several_names(largest, late)
    -- Put the largest file first.
    --@param left table File.
    --@param right table File.
    --@return boolean True when the first one comes first.
    table.sort(largest, function(left, right) return left.size > right.size end)
    local looked, shared, size, example = 0, 0, 0, nil
    for index = 1, math.min(#largest, NAMED) do
        if index % 16 == 0 and late and late() then break end
        local names = native.fs_links(largest[index].path)
        looked = index
        if names and names > 1 then
            shared, size, example = shared + 1, size + largest[index].size, example or largest[index].path
        end
    end
    if shared == 0 then return nil end
    return ("%d of the %d largest files have more than one name on the disk (hard links), such as %s. They are counted with %.1f GB under every name, and deleting one name frees nothing while another is left. fs.links(path) returns the number of names")
        :format(shared, looked, example, size / (1 << 30))
end

-- Add up what every entry of a folder takes, for the question of what fills a disk.
--@param root string Absolute path of the folder.
--@param late function|nil Tells that the time for the count is over.
--@return table|nil Directory entries, largest first. The size of a folder is that of all files below it. Every entry, and
-- the list for all of them, also has files, their number, and unreadable, the number of folders that cannot be listed. The
-- list has gaps, a remark on what the count could not see, if there is such a thing.
--@return string|nil Message when there is no such folder, or a remark that names the folders not counted in time.
--@effect Lists all folders below it. Links are not followed. A file with several names counts under each of them, and the
-- largest files are opened to find out whether that is the case.
function M.usage(root, late)
    local real = M.unredirected()
    local entries, message = native.fs_list(real(root))
    local size, files, unreadable, rest, closed, largest = 0, 0, 0, {}, {}, {}
    if not entries then
        -- A folder closed to this account counts like one further down. A script that adds up several goes on.
        if not tostring(message):find("Windows error 5)", 1, true) then return nil, message end
        entries, unreadable, closed[1] = {}, 1, root
    end
    for _, entry in ipairs(entries) do
        entry.files, entry.unreadable = entry.dir and 0 or 1, 0
        if entry.dir then entry.size = 0
        elseif entry.size >= NAMED_SIZE then largest[#largest + 1] = { path = real(util.join(root, entry.name)), size = entry.size } end
        local stack = entry.dir and not entry.reparse and { util.join(root, entry.name) } or {}
        while #stack > 0 do
            if late and late() then
                rest[#rest + 1] = entry.name
                break
            end
            local folder = table.remove(stack)
            local below = native.fs_list(real(folder))
            if not below then
                entry.unreadable = entry.unreadable + 1
                if #closed < 3 then closed[#closed + 1] = folder end
            end
            for _, item in ipairs(below or {}) do
                if not item.dir then
                    entry.size, entry.files = entry.size + item.size, entry.files + 1
                    if item.size >= NAMED_SIZE then largest[#largest + 1] = { path = real(folder) .. "\\" .. item.name, size = item.size } end
                elseif not item.reparse then stack[#stack + 1] = folder .. "\\" .. item.name end
            end
        end
        size, files, unreadable = size + entry.size, files + entry.files, unreadable + entry.unreadable
    end
    -- Put the largest entry first and equal ones in the order of their names.
    --@param left table Entry.
    --@param right table Entry.
    --@return boolean True when the first one comes first.
    table.sort(entries, function(left, right)
        if left.size ~= right.size then return left.size > right.size end
        return left.name < right.name
    end)
    entries.size, entries.files, entries.unreadable = size, files, unreadable
    -- Models also look for the sum under this name.
    entries.total = size
    if #rest == 0 then
        local gaps = {}
        if #closed > 0 then
            gaps[1] = "could not read " .. table.concat(closed, ", ") .. (unreadable > #closed and " and " .. unreadable - #closed
                .. " more folders" or "")
        end
        -- On a whole drive the sum can be compared with what the drive reports.
        local letter = root:match("^(%a):[\\/]*$")
        local drive = letter and native.script_drives(letter:upper())[1]
        local used = drive and drive.total and drive.total - drive.free or size
        if math.abs(used - size) > math.max(1 << 30, used // 20) then
            gaps[#gaps + 1] = (used > size and "%.1f GB of this drive are in use, but only %.1f GB were found. Folders closed to this account, restore points and shadow copies are not counted"
                or "only %.1f GB of this drive are in use, although the files add up to %.1f GB. Compressed and sparse files and files with several names count in full")
                :format(used / (1 << 30), size / (1 << 30))
        end
        gaps[#gaps + 1] = several_names(largest, late)
        entries.gaps = #gaps > 0 and table.concat(gaps, ". ") or nil
        return entries
    end
    return entries, "the time limit of this script ended the count. Not or only in part counted: "
        .. table.concat(rest, ", ", 1, math.min(12, #rest)) .. (#rest > 12 and " and " .. #rest - 12 .. " more" or "")
        .. ". Give the lua tool a larger timeout, or count these one by one"
end

-- Say why a file does not match what was read before. A file that another program holds cannot be compared, and
-- calling it changed would send the user after a change that nobody made.
--@param path string File whose comparison failed.
--@param message string Key or text for a file that really changed or is gone.
--@return string Error of Windows when the file is there but cannot be read, otherwise the message.
function M.differs(path, message)
    if not native.fs_stat(path) then return message end
    local bytes, err = native.fs_read(path, 1)
    return bytes and message or tostring(err)
end

return M
