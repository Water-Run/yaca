--[[
Author: WaterRun
Date: 2026-12-12
File: xml.lua
Description: Bounded reader for the element-only YacaContext profile, with text or Base64 leaves. DTDs, external entities, processing instructions and mixed content are not supported.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local M = {}

M.LIMIT = 32 * 1024 * 1024
local escape = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&apos;", ["\r"] = "&#13;" }

-- Check the XML 1.0 character set before emitting literal text or accepting a decoded reference.
--@param text string Input bytes.
--@return boolean True for valid UTF-8 without prohibited XML characters.
local function legal(text)
    return utf8.len(text) ~= nil and not text:find("[%z\1-\8\11\12\14-\31]")
        and not text:find("\239\191[\190\191]")
end

-- Encode one leaf and retain non-XML control bytes with the historical Base64 carrier.
--@param name string Trusted internal element name.
--@param value string|integer Text or numeric metadata.
--@return string Complete element without indentation.
--@error Propagates native encoding or digest failures.
function M.leaf(name, value)
    local text = tostring(value)
    local attr = ""
    if legal(text) then
        text = text:gsub("[&<>\"'\r]", escape)
    else
        attr = string.format(' representation="base64" rawBytes="%d" digest="%s"', #text, util.hex(native.sha256(text)))
        text = native.base64(text, false)
    end
    return "<" .. name .. attr .. ">" .. text .. "</" .. name .. ">"
end

-- Validate only the encoded leaves reported by Expat, avoiding a second tree traversal.
--@param root table Parsed Context or partial header.
--@param digest string Raw SHA-256 of the input.
--@param encoded table Nodes with a representation attribute.
--@return table Document root.
--@return string Revision hash of the exact bytes read.
--@error Rejects corrupt, ambiguous or unknown encodings.
local function unpack_document(root, digest, encoded)
    for _, node in ipairs(encoded) do
        local attrs = node.attrs
        assert(#node.children == 0, "encoded XML field must be a leaf")
        if attrs.representation == "base64" then
            local raw = native.base64(node.value, true)
            assert(#raw == tonumber(attrs.rawBytes) and attrs.digest == util.hex(native.sha256(raw))
                and native.base64(raw, false) == node.value, "damaged XML byte field")
            node.value = raw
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
--@return table|nil Root element, nil in hash-only mode.
--@return string Revision hash of the bytes read through the same handle.
--@effect Opens and closes one read-only file even if the parser fails.
--@error Propagates read, parser and byte-carrier errors.
function M.read(path, hash_only)
    local file <close> = assert(native.fs_open_read(path))
    local root, digest, encoded = native.xml_parse(file, hash_only)
    if hash_only then return nil, digest end
    return unpack_document(root, digest, encoded)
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
