--[[
Author: WaterRun
Date: 2026-12-25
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

-- Get a line's own separator, using the surrounding document's style for a single-line replacement.
--@param text string Unnormalized Unicode text.
--@param fallback string|nil Default separator when the input has no line ending.
--@return string One of CRLF, LF or CR.
local function ending(text, fallback)
    local at = text:find("[\r\n]")
    if not at then return fallback or "\n" end
    return text:sub(at, at + 1) == "\r\n" and "\r\n" or text:sub(at, at)
end

-- Match with normalized newlines, then map boundaries back to original byte positions in increasing order.
--@param text string Complete decoded source with its original CR and LF characters.
--@param args table Exact old and new text and optional all flag.
--@param cancelled function|nil Read-only cancellation probe from the active tool context.
--@return string|nil Updated Unicode text, or nil if no safe match was available.
--@return integer|string Number of replacements on success or diagnostic on failure.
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
    while true do
        local at = normalized:find(old, offset, true)
        if not at then break end
        if count > 0 and not args.all then
            return nil, "old text occurs more than once. Add surrounding lines or set all to true."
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
    end
    if count == 0 then return nil, "old text not found. Read the file again and copy the text exactly." end
    if size + #text - cursor + 1 > limit then return nil, "Edited text exceeds the 32 MiB in-memory limit." end
    chunks[#chunks + 1] = text:sub(cursor)
    blocks[#blocks + 1] = table.concat(chunks)
    return table.concat(blocks), count
end

-- Prepare and publish a checked text generation, retaining the exact original for conflict detection.
--@param path string Resolved Windows file path.
--@param args table Complete write content or a validated exact replacement.
--@param cancelled function|nil Cancellation callback from the issuing conversation.
--@return integer|nil Encoded byte length on success, nil on failure.
--@return integer|string Number of replacements or a diagnostic for the model.
--@effect Creates missing parents only for a new document. Publishes via a sibling temporary file.
function M.publish(path, args, cancelled)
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
        if not text then return nil, "Not lossless text. Check the file and encoding before editing." end
    elseif args.content == nil then return nil, "File not found: " .. path
    else format = preferred or "UTF-8" end
    local updated, count
    if args.content ~= nil then
        updated, count = args.content, 1
        if text and text:find("[\r\n]") then updated = util.lf(updated):gsub("\n", ending(text)) end
    else
        updated, count = replace(text, args, cancelled)
        if not updated then return nil, count end
    end
    if cancelled and cancelled() then return nil, "Write cancelled." end
    local encoded = codec.encode(updated, format)
    if not encoded then return nil, "Text cannot be represented in " .. format .. ". The file was not changed." end
    if before and not signature and (format == "UTF-16 LE" or format == "UTF-16 BE") then encoded = encoded:sub(3) end
    if before then
        if #encoded > limit then return nil, "Encoded file exceeds the 32 MiB edit limit." end
        local current = fsx.stat(path)
        if not current or current.reparse or current.dir or current.size ~= #before or
            current.stamp ~= entry.stamp or native.fs_read(path, #before + 1) ~= before then
            return nil, "File changed during the operation. Read it again before editing."
        end
        if encoded == before then return #encoded, count end
    else
        local ok, err = fsx.mkdirs(util.dirname(path))
        if not ok then return nil, tostring(err) end
    end
    local ok, err = native.fs_write(path, encoded, not entry, before and native.sha256(before), selection, true)
    if not ok then return nil, tostring(err) end
    return #encoded, count
end

return M
