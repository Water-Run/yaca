--[[
Author: WaterRun
Date: 2026-12-23
File: migration.lua
Description: Transfer an entire profile using exclusive staging files, exact byte checks and a configuration published last. Rollback never traverses an existing user tree.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local join = util.join
local M = {}

-- Use wide extended paths for histories whose directory mirrors exceed MAX_PATH.
--@param path string Canonical absolute drive or UNC path.
--@return string Native path for the transfer.
local function extended(path)
    if path:sub(1, 4) == "\\\\?\\" then return path end
    if path:sub(1, 2) == "\\\\" then return "\\\\?\\UNC\\" .. path:sub(3) end
    return "\\\\?\\" .. path
end

-- Reject redirected or non-directory ancestors before creating a destination.
--@param path string Absolute canonical destination.
--@return boolean True if every existing component is an ordinary directory.
--@effect Queries directory attributes without creating any entry.
function M.ordinary(path)
    local current = path
    while current do
        local entry = native.fs_stat(current)
        if entry and (entry.reparse or not entry.dir) then return false end
        if current:match("^%a:\\$") or current:match("^\\\\[^\\]+\\[^\\]+\\?$") then return true end
        local parent = util.dirname(current)
        if parent == current then return false end
        current = parent
    end
    return false
end

-- Compare a staged copy with the same source revision in bounded blocks.
--@param file table Source, destination, original size and write timestamp.
--@return boolean True only if both files match byte for byte and no page changed.
--@effect Opens and closes one handle for each page.
local function identical(file)
    local offset = 0
    repeat
        local a, size, _, stamp = native.fs_read_at(file.source, offset, 262144)
        if not a or size ~= file.size or stamp ~= file.stamp then return false end
        local b, copied, id, time = native.fs_read_at(file.path, offset, 262144)
        if a ~= b or copied ~= size or id .. time ~= file.selection or (#a == 0 and offset < size) then return false end
        offset = offset + #a
    until offset >= file.size
    return true
end

-- Remove only files created by this attempt and only directories that remain empty.
--@param move table Private transfer journal, also valid after a partially completed copy.
--@return string|nil First entry kept because it changed or could not be removed.
--@effect Removes unchanged private copies, in reverse order, without following links.
function M.rollback(move)
    local kept
    for i = #move.files, 1, -1 do
        local file = move.files[i]
        local entry = native.fs_stat(file.path)
        if entry and (entry.reparse or entry.dir or not file.revision or entry.size ~= (file.written or file.size)
            or not native.fs_discard_copy(file.path, file.selection, file.revision)) then kept = kept or file.path end
    end
    for i = #move.directories, 1, -1 do
        local folder = move.directories[i]
        local entry = native.fs_stat(folder.path)
        if entry and (entry.reparse or not entry.dir or not folder.identity
            or not native.fs_discard_copy(folder.path, folder.identity)) then kept = kept or folder.path end
    end
    return kept
end

-- Record each newly created directory before placing files beneath it.
--@param move table Rollback journal for this transfer.
--@param path string Extended absolute directory name.
--@return string|nil Created directory identity, nil if creation or identification failed.
--@effect Creates an exclusive directory and records even an unidentifiable entry for diagnostics.
local function create_folder(move, path)
    if not native.fs_mkdir(path, true) then return nil end
    local identity = native.fs_identity(path)
    move.directories[#move.directories + 1] = {path=path, identity=identity}
    return identity
end

-- Create a missing directory path exclusively and remember only directories this operation created.
--@param move table Current transfer journal.
--@param path string Absolute target directory.
--@return boolean True when the requested directory exists and is not a reparse point.
--@effect May create empty parent directories.
local function ensure(move, path)
    local missing = {}
    while true do
        if path:match("^\\\\%?\\%a:$") then path = path .. "\\" end
        local entry = native.fs_stat(path)
        if entry then
            if not entry.dir or entry.reparse then return false end
            break
        end
        local parent = util.dirname(path)
        if parent == path or path:match("^\\\\%?\\%a:\\$") or path:match("^\\\\%?\\UNC\\[^\\]+\\[^\\]+\\?$") then return false end
        missing[#missing + 1], path = path, parent
    end
    for i = #missing, 1, -1 do
        if not create_folder(move, missing[i]) then return false end
    end
    return true
end

-- Check an unconfigured target without traversing arbitrary non-profile subtrees.
--@param target string Destination root.
--@param directories table Map of canonical destination directories in the source manifest.
--@return string|nil First foreign entry or unreadable directory.
--@effect Enumerates only existing directories required for this transfer.
local function conflict(target, directories)
    local stack = {target}
    while #stack > 0 do
        local current = table.remove(stack)
        local entries = native.fs_list(current)
        if not entries then return current end
        for _, entry in ipairs(entries) do
            local path = join(current, entry.name)
            if entry.reparse or not entry.dir or not directories[path:lower()] then return path end
            stack[#stack + 1] = path
        end
    end
end

-- Recheck every published file and both directory inventories before enabling a copied profile.
--@param move table Journal populated by copy, including the two spellings of a converted configuration.
--@return boolean|nil True for the originally verified trees, nil on a changed or inaccessible entry.
--@return string|nil First conflicting path.
--@effect Streams the current files without holding a complete profile or a large log in memory.
function M.verify(move)
    for _, file in ipairs(move.files) do
        local source, selected = native.fs_snapshot(file.source)
        if source ~= (file.original_revision or file.revision) or selected ~= file.source_selection then
            return nil, file.source
        end
        local target, written = native.fs_snapshot(file.path)
        if target ~= file.revision or written ~= file.selection then return nil, file.path end
    end
    for _, folder in ipairs(move.tree) do
        for _, side in ipairs({"source", "target"}) do
            local path = folder[side]
            local info = native.fs_stat(path)
            local entries = info and info.dir and not info.reparse and native.fs_identity(path) == folder[side .. "_id"]
                and native.fs_list(path)
            if not entries or #entries ~= folder.count then return nil, path end
        end
    end
    return true
end

-- Copy real directories, including workspaces whose names are normally excluded from search.
--@param move table Journal for the caller to unwind on any failure.
--@param from string Current canonical data folder.
--@param to string Empty or new canonical destination.
--@param letter string|nil Source removable drive letter for expanding the tilde mirror.
--@return boolean|nil True after the complete configuration is published, otherwise nil.
--@return string|nil Failure category.
--@return string|nil Path involved in a failure.
--@effect Publishes checked ordinary files without replacement and leaves a rollback journal.
--@error Propagates unexpected native exceptions to the transaction owner.
function M.copy(move, from, to, letter)
    local source, target = extended(from), extended(to)
    local queue = { { source = source, target = target } }
    move.tree = queue
    local dirs, files, config = {}, {}, nil
    local index = 1
    while index <= #queue do
        local folder = queue[index]
        index = index + 1
        folder.source_id = native.fs_identity(folder.source)
        local entries = folder.source_id and native.fs_list(folder.source)
        if not entries then return nil, "copy", folder.source end
        folder.count = #entries
        for _, entry in ipairs(entries) do
            local path = join(folder.source, entry.name)
            if entry.reparse then return nil, "link", path end
            local name = entry.name
            if folder.context and name == "~" and letter then name = letter end
            local dest = join(folder.target, name)
            if entry.dir then
                if dirs[dest:lower()] then return nil, "conflict", dest end
                dirs[dest:lower()] = true
                queue[#queue + 1] = { source = path, target = dest,
                    context = folder.source == source and name:lower() == "context" }
            else
                local file = { source = path, target = dest, size = entry.size, stamp = entry.stamp }
                local identity = native.fs_identity(path)
                if not identity or not entry.stamp then return nil, "copy", path end
                file.source_selection = identity .. entry.stamp
                if folder.source == source and name:lower() == "config.ini" then config = file
                else files[#files + 1] = file end
            end
        end
    end
    if not config then return nil, "invalid", from end
    files[#files + 1] = config
    if not ensure(move, target) then return nil, "create", to end
    local foreign = conflict(target, dirs)
    if foreign then return nil, "conflict", foreign end
    local stage = join(target, ".yaca-copy-" .. util.hex(native.random_bytes(8)))
    local staging_id = create_folder(move, stage)
    if not staging_id then return nil, "create", stage end
    for i, file in ipairs(files) do
        file.path = join(stage, tostring(i))
        local converted
        if file == config and letter then
            local bytes, truncated = native.fs_read(file.source, 1048576)
            if not bytes or truncated then return nil, "copy", file.source end
            converted = require("yaca.config").expand_workspaces(bytes, letter)
            if not converted then return nil, "invalid", file.source end
            file.written, file.original = #converted, bytes
            file.original_revision = native.sha256(bytes)
            if not native.fs_write(file.path, converted, true) then return nil, "copy", file.source end
        elseif not native.fs_copy_new(file.source, file.path) then return nil, "copy", file.source end
        move.files[#move.files + 1] = file
        file.revision, file.selection = native.fs_snapshot(file.path)
        if not file.revision then return nil, "copy", file.path end
        if converted then
            if file.revision ~= native.sha256(converted) or native.fs_read(file.path, #converted + 1) ~= converted then
                return nil, "copy", file.path
            end
        elseif not identical(file) then return nil, "copy", file.source end
    end
    for i, folder in ipairs(queue) do
        -- Check for additions and removals before publishing the files from the initial scan.
        local info = native.fs_stat(folder.source)
        local entries = info and info.dir and not info.reparse and native.fs_list(folder.source)
        if not entries or #entries ~= folder.count then return nil, "copy", folder.source end
        if i > 1 and not ensure(move, folder.target) then return nil, "create", folder.target end
        folder.target_id = native.fs_identity(folder.target)
        if not folder.target_id then return nil, "copy", folder.target end
    end
    for _, file in ipairs(files) do
        local current = native.fs_stat(file.source)
        if not current or current.reparse or current.size ~= file.size or current.stamp ~= file.stamp
            or file.original and native.fs_read(file.source, file.size + 1) ~= file.original then
            return nil, "copy", file.source
        end
        if not native.fs_rename(file.path, file.target) then return nil, "conflict", file.target end
        file.path = file.target
    end
    if not native.fs_discard_copy(stage, staging_id) then return nil, "copy", stage end
    return true
end

return M
