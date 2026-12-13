--[[
Author: WaterRun
Date: 2026-12-13
File: history.lua
Description: Keeps each assistant tool batch paired with its results, including on disk during execution and after reopening an interrupted conversation.
]]

local M = {}

-- Validate the identity of every call before any part of this batch can run.
--@param calls table Ordered tool calls from a model reply or a saved assistant message.
--@return boolean|nil True for distinct nonempty ids and usable names and argument strings.
--@return string|nil Explanation of an ambiguous or malformed call.
local function validate(calls)
    local seen = {}
    for index, call in ipairs(calls) do
        if type(call) ~= "table" or type(call.id) ~= "string" or not call.id:find("%S")
            or type(call.name) ~= "string" or not call.name:find("%S") or type(call.arguments) ~= "string" then
            return nil, "invalid tool call " .. index
        end
        if seen[call.id] then return nil, "duplicate tool call id: " .. call.id end
        seen[call.id] = true
    end
    return true
end

-- Reserve a result for an action whose outcome was not recorded. Never assume it is safe to retry.
--@param call table Tool call with id and name.
--@return table Error result suitable for either model protocol.
local function interrupted(call)
    return {
        role = "tool", tool_call_id = call.id, name = call.name, is_error = true,
        content = "Interrupted before a result was saved. The action may have run. Check its effects before continuing.",
    }
end

-- Append one assistant reply and reserve its result slots before dispatching any tools.
--@param messages table Session history to extend.
--@param reply table Completed model reply with text and an ordered tool_calls list.
--@return table|nil Result records in call order, or nil for an invalid batch.
--@return string|nil Error explaining why the whole batch was rejected.
--@effect On success extends messages; the caller replaces the reserved outcomes in place.
function M.append(messages, reply)
    local ok, err = validate(reply.tool_calls)
    if not ok then return nil, err end
    messages[#messages + 1] = { role = "assistant", content = reply.text, tool_calls = reply.tool_calls,
        at = reply.at, metrics = reply.metrics, model = reply.model,
        truncated = reply.stop_reason == "max_tokens" or nil,
        continuation = reply.continuation, continuation_key = reply.continuation_key }
    local results = {}
    for index, call in ipairs(reply.tool_calls) do
        results[index] = interrupted(call)
        messages[#messages + 1] = results[index]
    end
    return results
end

-- Pair adjacent tool results by id, filling gaps left by older interrupted sessions.
--@param messages table Decoded messages after field and role checks.
--@return table|nil Ordered history with one result per call, or nil for inconsistent data.
--@return string|nil Error for an orphan, duplicate or invalid call or result.
function M.restore(messages)
    local restored, index = {}, 1
    while index <= #messages do
        local message = messages[index]
        if message.role == "tool" then return nil, "orphan tool result at message " .. index end
        restored[#restored + 1] = message
        index = index + 1
        local calls = message.tool_calls or {}
        if #calls > 0 then
            if message.role ~= "assistant" then return nil, "tool calls outside an assistant reply" end
            local ok, err = validate(calls)
            if not ok then return nil, err end
            local results = {}
            while messages[index] and messages[index].role == "tool" do
                local result = messages[index]
                if results[result.tool_call_id] then return nil, "duplicate tool result at message " .. index end
                results[result.tool_call_id] = result
                index = index + 1
            end
            for _, call in ipairs(calls) do
                restored[#restored + 1] = results[call.id] or interrupted(call)
                results[call.id] = nil
            end
            if next(results) then return nil, "tool result does not match the preceding calls" end
        end
    end
    return restored
end

return M
