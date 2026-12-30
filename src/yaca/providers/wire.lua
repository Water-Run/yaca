--[[
Author: WaterRun
Date: 2026-12-26
File: wire.lua
Description: Remembers how the messages of a conversation look on the wire. Every step of a task sends the whole history again, of which only the last messages are new.
]]

local json = require("yaca.json")
local history = require("yaca.agent.history")

local M = {}

--@metatable forms Wire form of the messages sent or prepared so far, by message.
--@field __mode string Fixed "k": a form is released together with its message.
local forms = setmetatable({}, { __mode = "k" })

-- Tell whether a message still has the fields its wire form was made from.
--@param message table yaca message.
--@param kept table Remembered form.
--@param variant integer Form wanted now.
--@return boolean True when the form can be sent again.
local function current(message, kept, variant)
    return kept.variant == variant and kept.content == message.content and kept.id == message.tool_call_id
        and kept.name == message.name and kept.failed == message.is_error and kept.continuation == message.continuation
        and history.same_calls(message.tool_calls, kept.calls)
end

-- Return the wire form of one message, made only when it is new or has changed.
--@param message table yaca message.
--@param variant integer Everything outside the message that shapes its form. No two protocols share a number.
--@param make function Creates the list of wire tables from message and variant.
--@return table List of wire tables, which must not be changed.
--@effect Encodes a new form at once and keeps it. A message with pictures is made anew each time.
--@error Propagates an encoding error.
function M.form(message, variant, make)
    if message.images then return make(message, variant) end
    local kept = forms[message]
    if kept and current(message, kept, variant) then return kept.list end
    local list = make(message, variant)
    for _, item in ipairs(list) do json.freeze(item) end
    forms[message] = { list = list, variant = variant, content = message.content, id = message.tool_call_id, name = message.name,
        failed = message.is_error, continuation = message.continuation, calls = history.flat_calls(message.tool_calls) }
    return list
end

-- Words in the reasons with which services end a reply, by what the reason means.
local REASONS = { { "filter", "filter", "safety", "sensitive", "refus", "block", "prohibited", "recitation", "policy", "moderation" },
    { "service", "error", "fail", "abort", "unavailable", "resource", "overload", "timeout" },
    { "limit", "length", "token", "limit", "truncat", "context", "exceed" } }

-- Classify a reason that a protocol does not define, because services add their own.
--@param text string Reason as received.
--@return string|nil "filter" for a withheld reply, "service" for a failure worth another attempt, "limit" for a reply that
-- was cut off, or nil for anything else.
function M.reason(text)
    local lower = text:lower()
    for _, row in ipairs(REASONS) do
        for i = 2, #row do
            if lower:find(row[i], 1, true) then return row[1] end
        end
    end
end

-- Release the forms of messages that will not be sent again.
--@param messages table yaca messages.
--@return nil No return value.
--@effect A message that is sent after all gets a new form.
function M.forget(messages)
    for _, message in ipairs(messages) do forms[message] = nil end
end

return M
