--[[
Author: WaterRun
Date: 2026-12-12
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

-- Retry only explicit transient HTTP failures before any successful stream was delivered.
--@param response table Failed HTTP response including lower-case headers.
--@return integer|nil Minimum wait in seconds, or nil to surface the error without retrying.
local function retry_delay(response)
    local status = response.status
    if status ~= 408 and status ~= 429 and status ~= 500 and status ~= 502 and status ~= 503
        and status ~= 504 and status ~= 529 then return nil end
    local value = response.headers["retry-after"]
    if not value then return 0 end
    local seconds = tonumber(value:match("^%s*(%d+)%s*$"))
    if seconds and seconds <= 30 then return math.tointeger(seconds) end
    return nil
end

-- Perform one streamed completion from inside a scheduled coroutine.
--@param model table Model settings: protocol, endpoint, name, api_key, max_tokens, proxy, timeout_ms.
--@param system string System prompt.
--@param messages table yaca conversation messages.
--@param tools table Tool definitions.
--@param hooks table on_event(delta), on_start(request_id), optional max_bytes bound and require_finish for review.
--@return table|nil Reply with text, tool_calls, stop_reason and usage.
--@return string|nil Error message, or "cancelled".
--@return integer|nil Minimum wait in seconds for a safe HTTP retry, otherwise nil.
--@effect Sends the conversation to the configured model service.
function M.complete(model, system, messages, tools, hooks)
    local adapter = M.PROTOCOLS[model.protocol]
    if not adapter then return nil, "unknown protocol: " .. tostring(model.protocol) end
    local request = adapter.build(model, system, messages, tools)
    local state = adapter.new_state()
    local catalog = require("yaca.providers.catalog")
    state.continuation_key = tools and #tools > 0 and catalog.continuation_key(model) or nil
    state.keep_continuation = state.continuation_key ~= nil
    local stream_error
    local emit = hooks.on_event or ignore
    -- Forward one parsed SSE event to the adapter and remember the first stream error.
    --@param event_name string SSE event name.
    --@param data string SSE data payload.
    --@return nil No return value.
    local feed = http.sse_parser(function(event_name, data)
        if stream_error then return end
        local ok, err = pcall(adapter.feed, state, event_name, data, emit)
        if ok then stream_error = err else stream_error = "Invalid model event: " .. tostring(err) end
    end)
    local response, err, partial = http.request({
        url = request.url,
        method = "POST",
        headers = request.headers,
        body = request.body,
        proxy = model.proxy,
        timeout_ms = model.timeout_ms,
        max_bytes = hooks.max_bytes,
        on_start = hooks.on_start,
        on_data = feed,
    })
    if not response then
        if err == "cancelled" then return nil, "cancelled" end
        local status = partial and partial.status or 0
        if status ~= 0 and status ~= 200 then
            return nil, string.format("HTTP %d: %s", status, adapter.error_message(partial.body) or err),
                retry_delay(partial)
        end
        return nil, err
    end
    if response.status < 200 or response.status >= 300 then
        local message = adapter.error_message(response.body) or response.body:sub(1, 300)
        return nil, string.format("HTTP %d: %s", response.status, message), retry_delay(response)
    end
    feed("\n\n")
    if stream_error then return nil, stream_error end
    if hooks.require_finish and (not state.stop_reason or not state.done) then return nil, "Incomplete review." end
    return adapter.finish(state)
end

return M
