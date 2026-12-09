--[[
Author: WaterRun
Date: 2026-12-09
File: model.lua
Description: Runs one streamed model call for either protocol: builds the request, feeds the SSE stream to the protocol adapter, forwards live deltas and returns the final reply or a readable error.
]]

local http = require("yaca.http")
local openai = require("yaca.providers.openai")
local anthropic = require("yaca.providers.anthropic")

local M = {}

-- Ignore a live delta when the caller does not display output.
--@param delta table Live delta (unused).
--@return nil No return value.
local function ignore(delta)
end

M.PROTOCOLS = { openai = openai, anthropic = anthropic }

-- Perform one streamed completion from inside a scheduled coroutine.
--@param model table Model settings: protocol, endpoint, name, api_key, max_tokens, proxy, timeout_ms.
--@param system string System prompt.
--@param messages table yaca conversation messages.
--@param tools table Tool definitions.
--@param hooks table on_event(delta) for live output and on_start(request_id) for cancellation.
--@return table|nil Reply with text, tool_calls, stop_reason and usage.
--@return string|nil Error message, or "cancelled".
--@effect Sends the conversation to the configured model service.
function M.complete(model, system, messages, tools, hooks)
    local adapter = M.PROTOCOLS[model.protocol]
    if not adapter then return nil, "unknown protocol: " .. tostring(model.protocol) end
    local request = adapter.build(model, system, messages, tools)
    local state = adapter.new_state()
    local stream_error
    local emit = hooks.on_event or ignore
    -- Forward one parsed SSE event to the adapter and remember the first stream error.
    --@param event_name string SSE event name.
    --@param data string SSE data payload.
    --@return nil No return value.
    local feed = http.sse_parser(function(event_name, data)
        if stream_error then return end
        stream_error = adapter.feed(state, event_name, data, emit)
    end)
    local response, err, partial = http.request({
        url = request.url,
        method = "POST",
        headers = request.headers,
        body = request.body,
        proxy = model.proxy,
        timeout_ms = model.timeout_ms,
        on_start = hooks.on_start,
        on_data = feed,
    })
    if not response then
        if err == "cancelled" then return nil, "cancelled" end
        local status = partial and partial.status or 0
        if status ~= 0 and status ~= 200 then
            return nil, string.format("HTTP %d: %s", status, adapter.error_message(partial.body) or err)
        end
        return nil, err
    end
    if response.status < 200 or response.status >= 300 then
        local message = adapter.error_message(response.body) or response.body:sub(1, 300)
        return nil, string.format("HTTP %d: %s", response.status, message)
    end
    feed("\n\n")
    if stream_error then return nil, stream_error end
    return adapter.finish(state)
end

return M
