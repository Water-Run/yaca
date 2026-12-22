--[[
Author: WaterRun
Date: 2026-12-22
File: git.lua
Description: Read local SHA-1 Git history and changed paths from refs, loose objects and v2 pack indexes. Never invoke Git, run repository hooks or open the referenced working tree files.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local M = {}
local limit = 1024 * 1024

-- Read only a bounded portion of an ordinary, non-linked file.
--@param path string Absolute path inside the Git administration directory.
--@param offset integer Zero-based file position.
--@param length integer Maximum bytes requested.
--@return string|nil Binary bytes or nil if the file is unavailable.
--@effect Reads a single file and closes it before returning.
local function read(path, offset, length)
    local info = native.fs_stat(path)
    if not info or info.reparse or info.dir or offset < 0 or offset >= info.size then return nil end
    local file <close> = native.fs_open_read(path)
    if file and file:seek("set", offset) then return file:read(length) end
end

-- Decode a variable-length integer in a Git delta.
--@param bytes string Uncompressed instructions.
--@param pos integer One-based offset.
--@return integer Size.
--@return integer Position after the integer.
--@error Rejects truncated or excessive lengths.
local function number(bytes, pos)
    local n, shift = 0, 0
    repeat
        local b = assert(bytes:byte(pos))
        n = n | ((b & 127) << shift)
        shift, pos = shift + 7, pos + 1
        assert(shift <= 28)
    until b < 128
    return n, pos
end

-- Apply a bounded sequence of copy and literal operations to an immutable base.
--@param base string Verified base object bytes.
--@param data string Inflated Git delta.
--@return string Reconstructed object.
--@error Rejects invalid offsets, lengths, opcodes or resource use before expanding the data.
function M.delta(base, data)
    local original, pos = number(data, 1)
    local size
    size, pos = number(data, pos)
    assert(original == #base and size <= limit)
    local chunks, total = {}, 0
    while pos <= #data do
        local op = data:byte(pos)
        pos = pos + 1
        local source, offset, n = data, pos - 1, op
        if op >= 128 then
            source, offset, n = base, 0, 0
            for i = 0, 6 do
                if op & (1 << i) ~= 0 then
                    local byte = assert(data:byte(pos))
                    pos = pos + 1
                    if i < 4 then offset = offset | (byte << (8 * i))
                    else n = n | (byte << (8 * (i - 4))) end
                end
            end
            if n == 0 then n = 65536 end
        else pos = pos + op end
        total = total + n
        assert(n > 0 and total <= size and offset + n <= #source and #chunks < 32768)
        chunks[#chunks + 1] = source:sub(offset + 1, offset + n)
    end
    assert(total == size)
    return table.concat(chunks)
end

-- Locate one packed object via a fan-out table and binary search.
--@param pack table Pair of a v2 pack index and a pack path.
--@param id string Binary 20-byte object identifier.
--@return integer|nil Object position or nil for a miss.
--@effect Reads a handful of index entries, never the pack in full.
local function lookup(pack, id)
    local header = pack.header
    local byte = id:byte(1)
    local lo = byte == 0 and 0 or string.unpack(">I4", header, 5 + byte * 4)
    local hi = string.unpack(">I4", header, 9 + byte * 4)
    local count = string.unpack(">I4", header, 1029)
    if hi > count or count > 50000000 then return nil end
    while lo < hi do
        local i = (lo + hi) // 2
        local key = read(pack.index, 1032 + i * 20, 20)
        if not key then return nil end
        if key == id then
            local word = string.unpack(">I4", assert(read(pack.index, 1032 + count * 24 + i * 4, 4)))
            if word < 0x80000000 then return word end
            return (string.unpack(">I8", assert(read(pack.index, 1032 + count * 28 + (word & 0x7fffffff) * 8, 8))))
        elseif key < id then lo = i + 1 else hi = i end
    end
end

-- Resolve a packed commit or tree including offset and reference deltas.
--@param repo table Open repository.
--@param pack table Current pack paths.
--@param offset integer Object offset from the pack header.
--@param depth integer Remaining recursion budget.
--@return string Git type name.
--@return string Uncompressed object bytes.
--@error Rejects overlong chains, unsupported types, truncated streams and size mismatches.
local function unpack_object(repo, pack, offset, depth)
    assert(depth > 0 and offset >= 12)
    local head = assert(read(pack.data, offset, 48))
    local byte, pos = assert(head:byte(1)), 2
    local kind, size, shift = (byte >> 4) & 7, byte & 15, 4
    while byte >= 128 do
        byte = assert(head:byte(pos))
        size = size | ((byte & 127) << shift)
        pos, shift = pos + 1, shift + 7
        assert(shift <= 32)
    end
    assert(size > 0 and size <= limit)
    local name, base = ({ "commit", "tree" })[kind]
    if kind == 6 then
        byte = assert(head:byte(pos))
        local distance = byte & 127
        pos = pos + 1
        while byte >= 128 do
            byte = assert(head:byte(pos))
            distance = ((distance + 1) << 7) | (byte & 127)
            pos = pos + 1
            assert(distance > 0 and distance < offset)
        end
        assert(distance > 0)
        name, base = unpack_object(repo, pack, offset - distance, depth - 1)
    elseif kind == 7 then
        name, base = M.object(repo, util.hex(head:sub(pos, pos + 19)), depth - 1)
        pos = pos + 20
    end
    assert(name)
    local content = assert(native.inflate(assert(read(pack.data, offset + pos - 1, size + 2048)), size))
    assert(#content == size)
    return name, base and M.delta(base, content) or content
end

-- Decode an object id octet without using it as a filesystem path.
--@param hex string Two hexadecimal digits.
--@return string One binary byte.
local function octet(hex) return string.char(tonumber(hex, 16)) end

-- Load a small commit or tree object without consulting index hooks, filters or remotes.
--@param repo table Context from open.
--@param hash string Validated SHA-1 object name.
--@param depth integer|nil Remaining delta depth.
--@return string Type name.
--@return string Object data without the loose-object header.
--@error Raises for missing or unsupported objects, bounded by the caller's protected read.
function M.object(repo, hash, depth)
    depth = depth or 32
    assert(depth > 0 and #hash == 40 and hash:match("^%x+$"))
    local part = util.join(repo.objects, hash:sub(1, 2))
    local dir = native.fs_stat(part)
    if dir and dir.dir and not dir.reparse then
        local bytes = read(util.join(part, hash:sub(3)), 0, limit + 2048)
        if bytes then
            local text = assert(native.inflate(bytes, limit + 64))
            local kind, size, pos = text:match("^(%a+) (%d+)%z()")
            assert((kind == "commit" or kind == "tree") and tonumber(size) == #text - pos + 1)
            return kind, text:sub(pos)
        end
    end
    local id = hash:gsub("%x%x", octet)
    for _, pack in ipairs(repo.packs) do
        local offset = lookup(pack, id)
        if offset then return unpack_object(repo, pack, offset, depth) end
    end
    error("Git object unavailable")
end

-- Validate a branch as UTF-8 path components before opening any local reference file.
--@param ref string Full heads reference from HEAD.
--@return boolean True for an ordinary Git branch with no traversal or Windows path syntax.
local function branch_ref(ref)
    if not utf8.len(ref) or ref:find('[%c :?*%[~^\\<>|"]') or ref:find("..", 1, true)
        or ref:find("@{", 1, true) or ref:find("//", 1, true) or ref:sub(-1) == "/" then return false end
    for part in ref:gmatch("[^/]+") do
        local stem = part:upper():match("^[^.]+") or ""
        if part:sub(1, 1) == "." or part:sub(-1) == "." or part:sub(-5) == ".lock"
            or stem == "CON" or stem == "PRN" or stem == "AUX" or stem == "NUL"
            or stem:match("^COM%d$") or stem:match("^LPT%d$") then return false end
    end
    return true
end

-- Find an ordinary local repository and resolve its checked-out branch or detached HEAD.
--@param path string Workspace from the user interface.
--@return table|nil Read-only snapshot or nil outside a supported repository.
--@effect Reads only local administrative files under the nearest .git folder.
function M.open(path)
    if not util.is_absolute(path) or path:sub(1, 2) == "\\\\" then return nil end
    local parent, git = util.canonical(path)
    for _ = 1, 96 do
        local candidate = util.join(parent, ".git")
        local info = native.fs_stat(candidate)
        if info then
            if info.dir and not info.reparse then git = candidate end
            break
        end
        local above = util.dirname(parent)
        if above == parent then break end
        parent = above
    end
    if not git then return nil end
    local head = util.trim(read(util.join(git, "HEAD"), 0, 1024) or "")
    local ref = head:match("^ref: (refs/heads/.+)$")
    if ref then
        if not branch_ref(ref) then return nil end
        local target = git
        for name in ref:gmatch("[^/]+") do
            target = util.join(target, name)
            local info = native.fs_stat(target)
            if info and info.reparse then return nil end
        end
        head = util.trim(read(target, 0, 128) or "")
        if head == "" then
            local refs = read(util.join(git, "packed-refs"), 0, limit) or ""
            for key, name in refs:gmatch("(%x+) ([^\r\n]+)") do if name == ref then head = key break end end
        end
    end
    if #head ~= 40 or not head:match("^%x+$") then return nil end
    local repo = { path = parent, branch = ref and ref:sub(12) or "HEAD", head = head,
        objects = util.join(git, "objects"), packs = {} }
    local objects = native.fs_stat(repo.objects)
    if not objects or not objects.dir or objects.reparse then return nil end
    local root = util.join(repo.objects, "pack")
    local folder = native.fs_stat(root)
    if folder and folder.dir and not folder.reparse then
        for _, entry in ipairs(native.fs_list(root) or {}) do
            if entry.name:match("^pack%-%x+%.idx$") and #repo.packs < 64 then
                local index = util.join(root, entry.name)
                local header = read(index, 0, 1032)
                if header and #header == 1032 and header:sub(1, 8) == "\255tOc\0\0\0\2" then
                    repo.packs[#repo.packs + 1] = { index = index, header = header, data = index:sub(1, -5) .. ".pack" }
                end
            end
        end
    end
    return repo
end

-- Parse commit metadata without opening any paths from a message.
--@param repo table Local repository.
--@param id string SHA-1 hex identifier.
--@return table Commit record with first parent and subject.
--@error Rejects corrupt headers or an unsupported object.
function M.commit(repo, id)
    local kind, text = M.object(repo, id)
    assert(kind == "commit")
    local header, message = text:match("^(.-)\n\n(.*)$")
    assert(header and message)
    local author, time = header:match("\nauthor (.-) <[^\n]*> (%d+)")
    local body = util.valid_utf8(message:gsub("%z", "?"))
    return { id = id, parent = header:match("\nparent (%x+)"), tree = header:match("^tree (%x+)"),
        author = util.valid_utf8(author or "?"), time = tonumber(time) or 0,
        title = util.truncate(body:match("^[^\r\n]*") or "", 250), body = util.truncate(body, 16384) }
end

return M
