--[[
Author: WaterRun
Date: 2026-12-22
File: protocol_cases.lua
Description: Exercise provider completion boundaries and error handling with deterministic response bytes. No secrets, files or external services are used.
]]

local test, equal = ...
local http = require("yaca.http")
local model = require("yaca.model")
local json = require("yaca.json")
local transport = http.request
local body, status, stride
local marker = "test-only-credential-112233"

-- Deliver a synthetic complete response through the same callbacks as the Windows HTTP worker.
--@param options table Adapter request, with the normal fragment callback.
--@return table Completed HTTP response with error body or a stream consumed by the adapter.
--@effect Feeds the application parser in small byte fragments without network access.
http.request = function(options)
    if status == 200 then
        for i = 1, #body, stride do options.on_data(body:sub(i, i + stride - 1)) end
    end
    return { status = status, body = status == 200 and "" or body, headers = {} }
end

-- Parse one controlled wire response without revealing a real endpoint.
--@param protocol string Adapter identifier.
--@param bytes string Complete wire bytes, including the original record delimiters.
--@param code integer|nil Simulated HTTP status.
--@param size integer|nil Fragment size in bytes, one by default.
--@return table|nil Complete reply.
--@return string|nil Adapter or stream error.
--@return integer|nil Retry delay.
--@effect Replaces the in-memory fixture reply for one synchronous adapter call.
local function complete(protocol, bytes, code, size)
    body, status, stride = bytes, code or 200, size or 1
    return model.complete({ name = "test", endpoint = "http://127.0.0.1:1/mock", api_key = marker,
        protocol = protocol, max_tokens = 64 }, "fixture", { { role = "user", content = "question" } }, {}, {})
end

-- Preserve stream framing over split byte order marks, CR-only events and multibyte text.
--@param none Uses a fragment size of one byte.
--@return nil No return value.
--@error Rejects a dropped event, corrupted UTF-8 or an empty success.
test("model stream line boundaries", function()
    local text = '\239\187\191data: {"choices":[{"delta":{"content":"收到"},"finish_reason":"stop"}]}\r\rdata: [DONE]\r\r'
    equal(assert(complete("openai", text)).text, "收到")
    assert(not complete("openai", "data: [DONE]\n\n"))
    assert(not complete("anthropic", 'event: message_stop\ndata: {"type":"message_stop"}\n\n'))
end)

-- Distinguish normal termination from interrupted and explicitly aborted tool-bearing responses.
--@param none Uses synthetic list requests only.
--@return nil No return value.
--@error Rejects any execution-ready tool after an invalid terminal event.
test("model interruption never dispatches an action", function()
    local delta = '{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"fixture","function":{"name":"list","arguments":"{}"}}]}}]}'
    local action = "data: " .. delta .. "\n\n"
    for _, reason in ipairs({ "aborted", "insufficient_system_resource", "future_failure" }) do
        local finish = 'data: {"choices":[{"delta":{},"finish_reason":"' .. reason .. '"}]}\n\ndata: [DONE]\n\n'
        assert(not complete("openai", action .. finish), reason)
    end
    assert(not complete("openai", "data: [DONE]\n\n" .. action))
    local block = 'data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"fixture","name":"list","input":{}}}\n\n'
    assert(not complete("anthropic", block .. 'data: {"type":"message_delta","delta":{"stop_reason":"pause_turn"}}\n\n'))
    assert(not complete("anthropic", 'data: {"type":"message_stop"}\n\n' .. block))
end)

-- Require an unambiguous end to every tool block and preserve the first streamed text.
--@param none Uses split synthetic Messages and Chat Completions responses.
--@return nil No return value.
--@error Rejects premature or ambiguous tool execution, dropped text and inconsistent token totals.
test("streamed tool boundary and initial text", function()
    local start = 'data: {"type":"content_block_start","index":0,"content_block":'
    local close = 'data: {"type":"content_block_stop","index":0}\n\n'
    local finish = 'data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}\n\ndata: {"type":"message_stop"}\n\n'
    local tool = start .. '{"type":"tool_use","id":"abc","name":"list","input":{}}}\n\n'
    assert(not complete("anthropic", tool .. finish))
    assert(not complete("anthropic", tool .. close .. close .. finish))
    assert(#assert(complete("anthropic", tool .. close .. finish)).tool_calls == 1)
    local text = start .. '{"type":"text","text":"开"}}\n\ndata: {"type":"content_block_delta","index":0,'
        .. '"delta":{"type":"text_delta","text":"始"}}\n\n'
    equal(assert(complete("anthropic", text .. close .. finish:gsub("tool_use", "end_turn"))).text, "开始")
    local single = '{"type":"message","role":"assistant","content":[{"type":"text","text":"A"}],"stop_reason":"end_turn",'
        .. '"usage":{"input_tokens":7,"cache_read_input_tokens":5,"cache_creation_input_tokens":3,"output_tokens":4}}'
    local usage = assert(complete("anthropic", single)).usage
    equal(usage.input, 15)
    equal(usage.cached, 5)
    equal(usage.output, 4)
    local ambiguous = 'data: {"choices":[{"delta":{"tool_calls":[{"function":{"name":"li"}},'
        .. '{"function":{"name":"st","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}\n\ndata: [DONE]\n\n'
    assert(not complete("openai", ambiguous))
end)

-- Some compatible endpoints return one JSON object despite a stream request.
--@param none Uses complete textual replies with a terminal reason.
--@return nil No return value.
--@error Rejects an incomplete envelope or a failure to decode either supported response shape.
test("complete JSON fallback", function()
    local a = '{"choices":[{"index":0,"message":{"role":"assistant","content":"A"},"finish_reason":"stop"}]}'
    local b = '{"type":"message","role":"assistant","content":[{"type":"text","text":"B"}],"stop_reason":"end_turn"}'
    equal(assert(complete("openai", a)).text, "A")
    equal(assert(complete("anthropic", b)).text, "B")
    assert(not complete("openai", (a:gsub(',"finish_reason":"stop"', ""))))
    assert(not complete("anthropic", (b:gsub(',"stop_reason":"end_turn"', ""))))
end)

-- Do not let a provider echo a submitted key into the diagnostic shown to the user.
--@param none Uses a fixed marker that is not a real provider credential.
--@return nil No return value.
--@error Rejects disclosure through either a non-2xx body or an error event.
test("provider diagnostic privacy", function()
    for _, protocol in ipairs({ "openai", "anthropic" }) do
        local error_body = json.encode({ type = "error", error = { message = "Denied " .. marker } })
        local _, why = complete(protocol, error_body, 401)
        assert(why:find("401") and not why:find(marker, 1, true))
        _, why = complete(protocol, "data: " .. error_body .. "\n\n")
        assert(why and not why:find(marker, 1, true))
        local combined = json.encode({ type = "error", error = { message = "disk-full: sk-synthetic-test-key" } })
        _, why = complete(protocol, combined, 403)
        assert(why:find("disk-full", 1, true) and not why:find("synthetic", 1, true))
    end
end)

-- Invalid accounting metadata cannot create an XML generation rejected at the next startup.
--@param none Uses an otherwise successful text response.
--@return nil No return value.
--@error Rejects negative usage or numbers too large for portable counters.
test("usage counter validation", function()
    local bytes = 'data: {"usage":{"prompt_tokens":-9,"completion_tokens":9223372036854775807},"choices":[{"delta":{"content":"OK"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n'
    local result = assert(complete("openai", bytes))
    assert((result.usage.input or 0) == 0 and (result.usage.output or 0) == 0)
    for _, raw in ipairs({"-1", "2147483648", "0.5", "null", "0", "7"}) do
        local valid = raw == "0" or raw == "7"
        local open = 'data: {"usage":{"prompt_tokens":12,"prompt_tokens_details":{"cached_tokens":' .. raw
            .. '}},"choices":[{"delta":{"content":"OK"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n'
        local messages = '{"type":"message","role":"assistant","content":[{"type":"text","text":"OK"}],'
            .. '"stop_reason":"end_turn","usage":{"input_tokens":12,"cache_creation_input_tokens":-1,'
            .. '"cache_read_input_tokens":' .. raw .. '}}'
        local a = assert(complete("openai", open)).usage
        local b = assert(complete("anthropic", messages)).usage
        equal(a.cached, valid and tonumber(raw) or nil)
        equal(b.cached, a.cached)
        equal(b.input, 12 + (a.cached or 0))
    end
end)

http.request = transport
