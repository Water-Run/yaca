--[[
Author: WaterRun
Date: 2026-12-12
File: sessions.lua
Description: Private XML contexts in a mirror of the workspace under __yaca__\CONTEXT. A logical path is the address, not a persistent session id. No separate index or credentials are stored.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local context = require("yaca.context")
local xml = require("yaca.xml")

local M = {}
local catalog = {}

-- Reject traversal, aliases and non-file Win32 names before reading a stored or supplied address.
--@param part string One component in the mirror.
--@return boolean True for an ordinary directory or file stem.
local function valid(part)
    if part == "" or part:find('[%c<>:"/\\|?*]') or part:find("[ .]$") then return false end
    local base = part:match("^[^.]*"):upper()
    return not (base == "CON" or base == "NUL" or base == "AUX" or base == "PRN" or base:match("^COM%d$")
        or base:match("^LPT%d$"))
end

-- Map the selected Windows volume and folder to the historical relative Context tree.
--@param workspace string Absolute drive or UNC directory.
--@return string|nil Relative directory with a canonical drive letter, or nil for unsupported names.
function M.mirror(workspace)
    local path = util.normalize(workspace)
    if path:sub(1, 8):upper() == "\\\\?\\UNC\\" then path = "\\\\" .. path:sub(9)
    elseif path:sub(1, 4) == "\\\\?\\" then path = path:sub(5) end
    if not util.is_absolute(path) then return nil end
    path = util.canonical(path)
    local drive, tail = path:match("^(%a):\\(.*)$")
    local segments = { drive and drive:upper() or "UNC" }
    for part in (tail or path):gmatch("[^\\]+") do
        if not valid(part) then return nil end
        segments[#segments + 1] = part
    end
    if not drive and #segments < 3 then return nil end
    return table.concat(segments, "\\")
end

-- Decode an exact mirror address. The parent directory is the authority for the workspace.
--@param id string Relative path beneath CONTEXT without the .xml extension.
--@return string|nil Canonical workspace, or nil for a malformed address.
--@return string|nil File stem when valid.
function M.location(id)
    local parent, stem = id:match("^(.+)\\([^\\]+)$")
    if not parent or not valid(stem) then return nil end
    local drive, tail = parent:match("^([A-Z])\\(.*)$")
    local path
    if parent:match("^[A-Z]$") then path = parent .. ":\\"
    elseif drive then path = drive .. ":\\" .. tail
    elseif parent:sub(1, 4) == "UNC\\" then path = "\\\\" .. parent:sub(5)
    else return nil end
    if M.mirror(path) ~= parent then return nil end
    return util.canonical(path), stem
end

-- Derive the legacy 16-hex address from the exact slash-rooted UTF-8 path.
--@param id string Relative Context path without extension.
--@return string Short SHA-256 lookup value, recalculated after a move or rename.
function M.hash(id)
    return util.hex(native.sha256("/" .. id:gsub("\\", "/") .. ".xml")):sub(1, 16):upper()
end

-- Allocate an in-memory name without reserving a disk file until the first message.
--@param workspace string Absolute Windows workspace.
--@return string Relative future address, or a draft-only name on an unsupported root.
--@effect Obtains a short random label from Windows.
local function address(workspace)
    local suffix = util.hex(native.random_bytes(4) or tostring(os.time())):upper()
    return (M.mirror(workspace) or "") .. "\\Untitled Conversation [" .. suffix .. "]"
end

-- Create a draft. No empty context is written on startup.
--@param workspace string Absolute workspace folder.
--@return table New in-memory conversation with no persistent grants.
--@effect Reads random bytes for its temporary name.
function M.new(workspace)
    local now = os.time()
    return { id = address(workspace), title = "", workspace = workspace, created = now, updated = now,
        messages = {}, usage = { input = 0, output = 0 } }
end

-- A deep workspace can exceed MAX_PATH when mirrored beside the executable.
--@param directory string Absolute portable data root, without relative segments.
--@return string Explicit Win32 filesystem path for the internal mirror only.
local function physical(directory)
    directory = util.normalize(directory)
    if directory:sub(1, 4) == "\\\\?\\" then return directory end
    if directory:match("^%a:\\") then return "\\\\?\\" .. directory end
    if directory:sub(1, 2) == "\\\\" then return "\\\\?\\UNC\\" .. directory:sub(3) end
    return directory
end

-- Resolve a validated path without crossing a directory link in the portable data tree.
--@param directory string Portable data folder.
--@param id string Context mirror address.
--@param create boolean Whether to create missing mirror directories.
--@return string|nil Full XML file path on success.
--@return string|nil Failure reason.
--@effect May create directories one at a time, verifying each component.
local function resolve(directory, id, create)
    local workspace, name = M.location(id)
    if not workspace then return nil, "invalid Context address" end
    local parent = physical(directory)
    local root = native.fs_stat(parent)
    if not root or not root.dir or root.reparse then return nil, "invalid data directory" end
    for part in ("CONTEXT\\" .. M.mirror(workspace)):gmatch("[^\\]+") do
        parent = util.join(parent, part)
        local info = native.fs_stat(parent)
        if not info and create then
            local made, why = native.fs_mkdir(parent)
            if not made then return nil, why end
            info = native.fs_stat(parent)
        end
        if not info or not info.dir or info.reparse then return nil, "unavailable Context directory: " .. parent end
    end
    local path = util.join(parent, name .. ".xml")
    local info = native.fs_stat(path)
    if info and (info.dir or info.reparse) then return nil, "invalid Context file: " .. path end
    return path
end

-- Return the checked path of an existing XML for a user-requested desktop operation.
--@param directory string Portable data folder.
--@param id string Conversation address.
--@return string|nil Normal Windows path or nil if the file or its parent is unavailable.
--@return string|nil Diagnostic on failure.
function M.path(directory, id)
    local path, err = resolve(directory, id, false)
    if not path or not native.fs_stat(path) then return nil, err or "XML unavailable" end
    return util.join(directory, "CONTEXT\\" .. id .. ".xml")
end

-- Save one complete XML generation. Imported history and explicitly rebound workspaces fork on write.
--@param data_dir string Absolute portable data directory.
--@param session table In-memory session with its last published revision fingerprint.
--@return boolean|nil True on successful publication.
--@return string|nil Diagnostic on failure, leaving the prior file intact.
--@effect Serializes under a short-lived writer lock, then updates the in-memory generation after commit.
function M.save(data_dir, session)
    if #session.messages == 0 then return true end
    local id = session.id
    local parent = M.location(id)
    local fork = session.imported or not parent or M.mirror(parent) ~= M.mirror(session.workspace)
    if fork then id = address(session.workspace) end
    local path, err = resolve(data_dir, id, true)
    if not path then return nil, err end
    local _, name = M.location(id)
    local generation = fork and 1 or (session.generation or 0) + 1
    local now = math.max(os.time(), session.updated)
    local ok, bytes = pcall(context.encode, session, name, generation, now)
    if not ok then return nil, tostring(bytes) end
    local revision = native.sha256(bytes)
    -- Refuse to overwrite another window's newer generation or an unrelated file.
    --@param none Uses the validated target and expected revision.
    --@return boolean|nil True on atomic commit, nil on a conflict or I/O failure.
    --@return string|nil Diagnostic on failure.
    --@effect Checks the previous generation under the lock and publishes the complete replacement.
    local function publish()
        if generation > 1 then
            local success, _, previous = pcall(xml.read, path, true)
            if not success or previous ~= session.revision then
                return nil, "Context changed or was removed. Reopen it before continuing."
            end
        end
        return native.fs_write(path, bytes, generation == 1)
    end
    local saved, reason = native.fs_locked(path .. ".yaca-lock", publish)
    if not saved then return nil, reason end
    session.id, session.updated, session.imported = id, now, nil
    session.generation, session.revision = generation, revision
    catalog[path] = nil
    return true
end

-- Open XML by its mirror address. Unknown formats never enter the agent loop.
--@param data_dir string Absolute portable data directory.
--@param id string Relative context address.
--@return table|nil Verified conversation with a directory-derived workspace.
--@return string|nil Error for a missing, malformed or unsupported document.
--@effect Reads one bounded XML file without executing recorded operations.
function M.load(data_dir, id)
    local path, err = resolve(data_dir, id, false)
    if not path then return nil, err end
    local parsed, root, digest = pcall(xml.read, path)
    if not parsed then return nil, tostring(root) end
    local ok, record = pcall(context.decode, root)
    if not ok then return nil, "Invalid Context XML: " .. tostring(record) end
    local workspace, name = M.location(id)
    if record.name ~= name then return nil, "Context name does not match its filename" end
    record.id, record.workspace, record.revision = id, workspace, digest
    return record
end

-- Build the disposable catalog from the mirror. Ignore locks, archive directories and links.
--@param data_dir string Portable data folder.
--@param limit integer|nil Maximum displayed rows.
--@return table Ordered summaries with the exact relative address of each XML.
--@effect Reads up to 8192 bytes of each candidate. Malformed headers remain visible by filename.
function M.list(data_dir, limit)
    local root = util.join(physical(data_dir), "CONTEXT")
    local info = native.fs_stat(root)
    if not info or info.reparse or not info.dir then return {} end
    local result, stack, fresh = {}, { "" }, {}
    while #stack > 0 do
        local relative = table.remove(stack)
        local parent = util.join(root, relative)
        for _, entry in ipairs(native.fs_list(parent) or {}) do
            if not entry.reparse then
                if entry.dir and valid(entry.name) then
                    stack[#stack + 1] = relative .. entry.name .. "\\"
                elseif not entry.dir and entry.name:sub(-4):lower() == ".xml" then
                    local id = relative .. entry.name:sub(1, -5)
                    local workspace, name = M.location(id)
                    if workspace then
                        local path = util.join(parent, entry.name)
                        local cached = catalog[path]
                        if not cached or cached.stamp ~= entry.stamp or cached.size ~= entry.size then
                            local head = native.fs_read(path, 8192)
                            local ok, meta = pcall(context.header, head or "")
                            cached = { id = id, workspace = workspace, hash = M.hash(id), size = entry.size,
                                stamp = entry.stamp, title = ok and meta.title or name, updated = ok and meta.updated or entry.mtime,
                                state = not ok and "unreadable" or meta.state or "saved" }
                        end
                        fresh[path] = cached
                        result[#result + 1] = cached
                    end
                end
            end
        end
    end
    catalog = fresh
    table.sort(result, M.newer)
    if limit then for i = #result, limit + 1, -1 do result[i] = nil end end
    return result
end

-- Filter conversation titles, path hashes and paths with literal, ASCII case-insensitive matching.
--@param list table Session summaries in display order.
--@param query string Text typed in the history search field.
--@return table Matching summaries in their original order.
function M.filter(list, query)
    local needle = util.trim(query):lower()
    local result = {}
    for _, item in ipairs(list) do
        if item.title:lower():find(needle, 1, true) or item.workspace:lower():find(needle, 1, true)
            or (item.hash and item.hash:lower() == needle) then
            result[#result + 1] = item
        end
    end
    return result
end

-- Order session summaries newest first.
--@param left table First summary.
--@param right table Second summary.
--@return boolean True when left is newer, using the id as a stable tie-breaker.
function M.newer(left, right)
    if left.updated == right.updated then return left.id > right.id end
    return left.updated > right.updated
end

-- Delete a saved session.
--@param data_dir string Absolute data folder.
--@param id string Session id.
--@return boolean|nil True on success, nil on failure.
--@return string|nil Error message on failure.
--@effect Removes the session file.
function M.delete(data_dir, id)
    local path, err = resolve(data_dir, id, false)
    if not path then return nil, err end
    -- Check the file type again while holding the same lock as the publisher.
    --@param none Uses the selected XML path.
    --@return boolean|nil True after deletion or nil on failure.
    --@return string|nil Diagnostic on failure.
    --@effect Removes an ordinary XML file only.
    local function remove()
        local info = native.fs_stat(path)
        if not info or info.dir or info.reparse then return nil, "unavailable Context file" end
        return native.fs_remove(path)
    end
    return native.fs_locked(path .. ".yaca-lock", remove)
end

return M
