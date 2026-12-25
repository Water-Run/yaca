--[[
Author: WaterRun
Date: 2026-12-25
File: scrollback.lua
Description: Choose how much of a conversation is laid out: the newest messages first, then earlier ones on request. Context facts, tool batches and the model view are never changed.
]]

local native = require("yaca.native")
local M = {}

-- One batch: the messages shown on opening and those added by each request for earlier ones.
local RECORDS, BYTES = 192, 65536
-- A view that follows the newest message returns to one batch beyond either of these sizes.
local RECORDS_KEPT, LENGTH_KEPT = 1024, 262144

-- Command number of the line that requests earlier messages, outside the range of reasoning disclosures.
M.MORE = 0x1000000

-- Find a bounded suffix ending at a given message, including the owner of each tool result.
--@param messages table Full chronological history.
--@param last integer Inclusive end of the batch.
--@return integer First message to render. One message and its tools may exceed either budget.
function M.first(messages, last)
    local first, used = last + 1, 0
    while first > 1 do
        local start, cost = first - 1, 0
        while start > 1 and messages[start].role == "tool" do
            cost = cost + math.min(1024, #messages[start].content) + 160
            start = start - 1
        end
        local message = messages[start]
        cost = cost + #(message.content or "") + 128 + #(message.images or {}) * 2048
        if message.role == "assistant" and start > 1 and messages[start-1].role == "user" then
            start = start - 1
            cost = cost + #messages[start].content + 128 + #(messages[start].images or {}) * 2048
        end
        if first <= last and (last - start + 1 > RECORDS or cost + used > BYTES) then break end
        first, used = start, used + cost
    end
    return first
end

-- Return the complete history behind a chat view.
--@param view table Conversation, with a session once it is bound to its editor.
--@return table Chronological messages, never the compacted model view while the full record exists.
local function history(view)
    local session = view.session
    return session and (session.facts or session.messages) or view.shown_messages or {}
end

-- Select the batch before the first message that is laid out.
--@param view table Conversation view.
--@return table|nil Complete history, or nil when everything is already shown.
--@return integer|nil First message of the earlier batch.
--@return integer|nil Last message of the earlier batch.
function M.earlier(view)
    local first = view.shown_first or 1
    if first <= 1 then return nil end
    local messages = history(view)
    return messages, M.first(messages, first - 1), first - 1
end

-- Tell whether the laid out part has outgrown what a live view should keep.
--@param view table Conversation view.
--@param messages table Complete history.
--@return boolean True beyond the record or text limit.
local function oversized(view, messages)
    local count = #messages - (view.shown_first or 1) + 1
    return count > RECORDS_KEPT or count > 4 and native.ui_rich_length(view.transcript) > LENGTH_KEPT
end

-- Choose the first message when the same conversation is laid out again.
--@param view table Conversation view.
--@param messages table Complete history.
--@return integer|nil The current start, or nil to begin with the newest batch.
function M.keep(view, messages)
    if oversized(view, messages) then return nil end
    return view.shown_first
end

-- Release old layout from a very long live conversation. Released messages can be requested again.
--@param view table Conversation with a complete session bound to its editor.
--@param render function Renderer for the newest batch.
--@param boundary boolean True on entry into a task or after a fully resolved tool batch.
--@return nil No value.
--@effect Acts only at a safe boundary while the reader follows the end. A reader who has scrolled up,
-- a stream and a pending tool line are never disturbed.
function M.sync(view, render, boundary)
    if not boundary or not view.session or view.welcome or view.detached or view.stream or view.step then return end
    local messages = history(view)
    if not oversized(view, messages) then return end
    render(view, messages)
    native.ui_chat(view.transcript, "tail")
end

return M
