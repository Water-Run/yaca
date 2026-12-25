--[[
Author: WaterRun
Date: 2026-12-25
File: xml.lua
Description: Bounded reader for the element-only YacaContext profile, with text or Base64 leaves. DTDs, external entities, processing instructions and mixed content are not supported.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local M = {}

M.LIMIT = 32 * 1024 * 1024
local active_readers = {}

-- Close any suspended cooperative reader handles targeting path or a path below it before writes.
--@param target string Absolute XML file path or directory prefix.
--@param prefix boolean|nil True to release every open reader below target.
--@return nil No return value.
--@effect Marks matching readers cancelled and closes their file handles immediately.
function M.release(target, prefix)
    if not target then return end
    local key = util.normalize(target):lower()
    for reader in pairs(active_readers) do
        local match = reader.key == key or (prefix and util.is_within(reader.path, target))
        if match then
            reader.aborted = true
            active_readers[reader] = nil
            if reader.file then
                local handle = reader.file
                reader.file = nil
                pcall(handle.close, handle)
            end
        end
    end
end

-- Encode one leaf and retain non-XML control bytes with the historical Base64 carrier.
--@param name string Trusted internal element name.
--@param value string|integer Text or numeric metadata.
--@return string Complete element without indentation.
--@error Propagates native encoding or digest failures.
function M.leaf(name, value)
    local text = tostring(value)
    local attr = ""
    local escaped = utf8.len(text) and native.xml_text(text)
    if escaped then
        text = escaped
    else
        assert(#text <= M.LIMIT // 4 * 3, "Context exceeds 32 MiB")
        attr = string.format(' representation="base64" rawBytes="%d" digest="%s"', #text, util.hex(native.sha256(text)))
        text = native.base64(text, false)
    end
    return "<" .. name .. attr .. ">" .. text .. "</" .. name .. ">"
end

-- Validate only the encoded leaves reported by Expat, avoiding a second tree traversal.
--@param root table Parsed Context or partial header.
--@param digest string Raw SHA-256 of the input.
--@param encoded table Nodes with a representation attribute.
--@param progress function|nil Optional cooperative callback between binary fields.
--@return table Document root.
--@return string Revision hash of the exact bytes read.
--@error Rejects corrupt, ambiguous or unknown encodings.
local function unpack_document(root, digest, encoded, progress)
    for _, node in ipairs(encoded) do
        local attrs = node.attrs
        assert(#node.children == 0, "encoded XML field must be a leaf")
        if attrs.representation == "base64" then
            local raw = native.base64(node.value, true)
            assert(#raw == tonumber(attrs.rawBytes) and attrs.digest == util.hex(native.sha256(raw))
                and native.base64(raw, false) == node.value, "damaged XML byte field")
            node.value = raw
            if progress then progress() end
        else
            assert(attrs.representation == "text", "unknown XML representation")
        end
    end
    return root, digest
end

-- Parse a bounded UTF-8 string, typically the catalog header prefix.
--@param source string Complete XML document.
--@return table Parsed root element.
--@error Raises on malformed markup, unsupported declarations or limits.
function M.parse(source)
    return (unpack_document(native.xml_parse(source)))
end

-- Stream a file directly through Expat and SHA-256 or verify only its revision under a writer lock.
--@param path string Absolute XML filename.
--@param hash_only boolean|nil Skip parsing when comparing with a loaded revision.
--@param progress function|nil Scheduled callback between complete file blocks and binary leaves.
--@return table|nil Root element, nil in hash-only mode.
--@return string Revision hash of the bytes read through the same handle.
--@effect Opens and closes one read-only file even if the parser fails.
--@error Propagates read, parser and byte-carrier errors.
function M.read(path, hash_only, progress)
    local file <close> = assert(native.fs_open_read(path))
    local entry = progress and { path = path, key = util.normalize(path):lower(), file = file, aborted = false } or nil
    local wrapped = progress
    if entry then
        active_readers[entry] = true
        -- Wrap cooperative yield callbacks so a writer can close the handle safely before MoveFileExW.
        --@param none Captures the active reader record and caller progress callback.
        --@return nil No return value.
        --@error Raises "cancelled" when a foreground write closed this reader's handle during a yield.
        wrapped = function()
            if entry.aborted then error("cancelled", 0) end
            progress()
            if entry.aborted then error("cancelled", 0) end
        end
    end
    local ok, root, digest, encoded = pcall(native.xml_parse, file, hash_only, false, wrapped)
    if entry then
        active_readers[entry] = nil
        entry.file = nil
    end
    pcall(file.close, file)
    if not ok then error(root, 0) end
    if hash_only then return nil, digest end
    return unpack_document(root, digest, encoded, progress)
end

-- Locate a singleton child, rejecting repeated keys rather than selecting an ambiguous value.
--@param parent table Parsed parent.
--@param name string Required child name.
--@param optional boolean|nil Permit an absent child when true.
--@return table|nil Child, or nil for an absent optional element.
--@error Raises on a duplicate or missing required child.
function M.child(parent, name, optional)
    local found
    for _, node in ipairs(parent.children) do
        if node.name == name then
            assert(not found, "duplicate " .. name)
            found = node
        end
    end
    assert(optional or found, "missing " .. name)
    return found
end

return M
