--[[
Author: WaterRun
Date: 2026-12-22
File: images.lua
Description: Bound user-selected pictures, recover their media types from bytes and prepare inline request parts without sharing filenames or fetching remote images.
]]

local native = require("yaca.native")
local json = require("yaca.json")
local M = { limit = 4, bytes = 4 * 1024 * 1024, total = 8 * 1024 * 1024 }

-- Read the dimensions of a sequential or progressive JPEG before calling a graphics decoder.
--@param data string Bounded candidate beginning with SOI.
--@return integer|nil Width when a valid frame marker precedes the compressed scan.
--@return integer|nil Height for the same frame.
local function jpeg(data)
    local p = 3
    while p + 3 <= #data and data:byte(p) == 255 do
        local marker = data:byte(p + 1)
        if marker == 255 then p = p + 1
        else
            local n = string.unpack(">I2", data, p + 2)
            if n < 2 or p + n + 1 > #data or marker == 218 or marker == 217 then return nil end
            if marker >= 192 and marker <= 194 and n >= 8 then
                local h, w = string.unpack(">I2I2", data, p + 5)
                return w, h
            end
            p = p + n + 2
        end
    end
end

-- Accept only in-memory PNG and JPEG payloads with bounded declared pixel counts.
--@param data string|nil Original file or encoded clipboard pixels.
--@return table|nil Immutable attachment shared by view, request and XML writer.
--@return string|nil Localized failure key.
function M.parse(data)
    if type(data) ~= "string" or #data < 24 then return nil, "image_invalid" end
    if #data > M.bytes then return nil, "image_large" end
    local mime, w, h
    if data:sub(1, 16) == "\137PNG\r\n\26\n\0\0\0\13IHDR" then
        w, h = string.unpack(">I4I4", data, 17)
        mime = "image/png"
    elseif data:sub(1, 2) == "\255\216" then
        w, h = jpeg(data)
        mime = "image/jpeg"
    end
    if not w or w < 1 or h < 1 then return nil, "image_invalid" end
    if w > 8192 or h > 8192 or w * h > 16777216 then return nil, "image_large" end
    return { bytes = data, mime = mime, width = w, height = h }
end

-- Validate the per-message image budget at both submission and storage boundaries.
--@param list table|nil Pictures in a single proposed message.
--@return boolean|nil True only for a valid bounded set.
--@return string|nil Localized reason for rejection.
function M.check(list)
    local bytes = 0
    for i, item in ipairs(list or {}) do
        local parsed, reason = M.parse(item.bytes)
        if not parsed then return nil, reason end
        bytes = bytes + #parsed.bytes
        if i > M.limit or bytes > M.total then return nil, "image_limit" end
    end
    return true
end

-- Extend a message without mutating the attachment set held by an earlier delivery.
--@param current table|nil Ordered pictures already attached.
--@param data string Candidate file bytes.
--@return table|nil New picture list on success.
--@return string|nil Validation failure key.
function M.add(current, data)
    local picture, reason = M.parse(data)
    if not picture then return nil, reason end
    local list, total = {}, #data
    for i, old in ipairs(current or {}) do
        list[i], total = old, total + #old.bytes
    end
    if #list >= M.limit or total > M.total then return nil, "image_limit" end
    list[#list + 1] = picture
    return list
end

-- Convert a local user message to typed content only when images are present.
--@param message table User message with zero or more validated pictures.
--@param anthropic boolean Use Messages base64 sources rather than Chat Completions data URLs.
--@return table Ordered JSON content blocks. No local path, URL or clipboard text is added.
function M.parts(message, anthropic)
    local blocks = json.array({})
    for _, item in ipairs(message.images or {}) do
        local content = native.base64(item.bytes, false)
        blocks[#blocks + 1] = anthropic and { type = "image", source = {
            type = "base64", media_type = item.mime, data = content } } or
            { type = "image_url", image_url = { url = "data:" .. item.mime .. ";base64," .. content } }
    end
    if message.content ~= "" or #blocks == 0 then
        blocks[#blocks + 1] = { type = "text", text = message.content ~= "" and message.content or "(empty)" }
    end
    return blocks
end

return M
