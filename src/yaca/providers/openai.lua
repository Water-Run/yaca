--[[
Author: WaterRun
Date: 2026-12-26
File: openai.lua
Description: OpenAI Chat Completions protocol adapter: maps yaca messages and tools to the wire format and folds streamed chunks into text, reasoning and tool calls. Works with most OpenAI-compatible services and local servers.
]]

local json = require("yaca.json")
local tokens = require("yaca.util").token_count
local history = require("yaca.agent.history")
local images = require("yaca.images")
local catalog = require("yaca.providers.catalog")

local M = {}

-- Convert yaca conversation messages to Chat Completions messages.
--@param system string System prompt.
--@param messages table yaca messages (user, assistant with tool_calls, tool).
--@param provider table|nil Official dialect selected by the endpoint.
--@param scope string|nil In-memory fingerprint for this exact tool connection.
--@return table Wire messages.
local function wire_messages(system, messages, provider, scope)
    local out = { { role = "system", content = system } }
    local pictures = images.window(messages)
    for index, message in ipairs(messages) do
        if message.role == "user" then
            out[#out + 1] = { role = "user", content = message.images and
                images.parts(message, false, index < pictures) or message.content }
        elseif message.role == "assistant" then
            local item = { role = "assistant", content = message.content ~= "" and message.content or json.null }
            if scope and scope == message.continuation_key and message.continuation then
                item.reasoning_content = message.continuation
            end
            if message.tool_calls and #message.tool_calls > 0 then
                item.tool_calls = json.array()
                for _, call in ipairs(message.tool_calls) do
                    item.tool_calls[#item.tool_calls + 1] = {
                        id = call.id,
                        type = "function",
                        extra_content = provider and provider.signed and call.signature
                            and { google = { thought_signature = call.signature } } or nil,
                        ["function"] = { name = call.name, arguments = call.arguments },
                    }
                end
            end
            out[#out + 1] = item
            if history.resumes(messages, index) then out[#out + 1] = { role = "user", content = history.CONTINUE } end
        elseif message.role == "tool" then
            out[#out + 1] = { role = "tool", tool_call_id = message.tool_call_id, content = history.model_text(message) }
        end
    end
    return out
end

-- Build the HTTP request for one streamed completion.
--@param model table Model settings: endpoint, name, api_key, max_tokens.
--@param system string System prompt.
--@param messages table yaca messages.
--@param tools table Tool definitions with name, description and parameters.
--@return table Request with url, headers and body.
function M.build(model, system, messages, tools)
    local body = {
        model = model.name,
        messages = wire_messages(system, messages, catalog.rows[catalog.index(model)],
            tools and #tools > 0 and catalog.continuation_key(model) or nil),
        stream = true,
        stream_options = { include_usage = true },
    }
    if tools and #tools > 0 then
        body.tools = json.array()
        for _, tool in ipairs(tools) do
            body.tools[#body.tools + 1] = {
                type = "function",
                ["function"] = { name = tool.name, description = tool.description, parameters = tool.parameters },
            }
        end
    end
    if model.max_tokens and model.max_tokens > 0 then body.max_tokens = model.max_tokens end
    catalog.adapt(body, model)
    local headers = { { "Content-Type", "application/json" }, { "Accept", "text/event-stream" } }
    if model.api_key and model.api_key ~= "" then headers[#headers + 1] = { "Authorization", "Bearer " .. model.api_key } end
    return { url = model.endpoint, headers = headers, body = json.encode(body, messages[1]) }
end

-- Tell whether a delta carries nothing that belongs to the reply.
--@param delta table Decoded delta object.
--@return boolean True without text, reasoning or tool call parts.
local function blank(delta)
    for _, name in ipairs({ "content", "reasoning_content", "reasoning" }) do
        local value = json.value(delta[name])
        if value ~= nil and value ~= "" then return false end
    end
    return type(delta.tool_calls) ~= "table" or next(delta.tool_calls) == nil
end

-- Find or open the tool call a streamed part belongs to. Services disagree about the index: some leave it
-- out and some send zero for every parallel call. There a new id together with a function name opens a call.
-- Once a service has numbered its calls, a changed id under one number means a damaged stream.
--@param state table Stream state holding calls in arrival order and the current call of each index.
--@param part table One element of delta.tool_calls.
--@return table|nil Accumulating call, or nil for an invalid part.
--@return string|nil Diagnostic for a part that cannot be placed.
--@effect Appends a call to the state when the part starts one.
local function streamed_call(state, part)
    local index = json.value(part.index)
    if index ~= nil then
        index = math.tointeger(index)
        if not index or index < 0 or index >= 1024 then return nil, "Invalid streamed tool index." end
    end
    local id = json.value(part.id)
    if type(id) ~= "string" then id = "" end
    local fn = json.is_object(part["function"]) and part["function"] or {}
    local call
    if index then call = state.slots[index] else call = state.calls[#state.calls] end
    if call and id ~= "" and call.id ~= "" and id ~= call.id then
        local name = json.value(fn.name)
        if type(name) ~= "string" or name == "" or (index and state.top > 0) then
            return nil, "Conflicting streamed tool ids."
        end
        call = nil
    end
    if not call then
        if #state.calls >= 1024 then return nil, "Too many streamed tool calls." end
        call = { id = "", name = "", arguments = {} }
        state.calls[#state.calls + 1] = call
        if index then state.slots[index], state.top = call, math.max(state.top, index) end
    end
    if id ~= "" then call.id = id end
    return call
end

-- Create the accumulation state for one streamed reply.
--@param none No arguments.
--@return table Empty stream state.
function M.new_state()
    return { text = {}, continuation = {}, calls = {}, slots = {}, top = -1, stop_reason = nil, usage = {}, done = false }
end

-- Fold one Server-Sent Event into the stream state.
--@param state table Stream state from new_state.
--@param event_name string SSE event name (unused by this protocol).
--@param data string SSE data payload.
--@param emit function Receives live deltas: {type="text"|"reasoning"|"arguments", text=} and {type="tool", name=}.
--@return string|nil Error message for a malformed payload or provider failure.
--@effect Updates state and emits live deltas to the caller.
function M.feed(state, event_name, data, emit)
    if data == "[DONE]" then
        state.done = true
        return nil
    end
    if state.done then return "Unexpected data after completion." end
    local chunk, err = json.decode(data)
    if not json.is_object(chunk) then return err or "Invalid Chat Completions event." end
    if json.is_object(chunk.error) then
        local msg = json.value(chunk.error.message)
        return type(msg) == "string" and msg ~= "" and msg or data
    elseif type(chunk.error) == "string" and chunk.error ~= "" then
        return chunk.error
    end
    if type(chunk.usage) == "table" then
        state.usage.input = tokens(chunk.usage.prompt_tokens) or state.usage.input
        state.usage.output = tokens(chunk.usage.completion_tokens) or state.usage.output
        -- Prompt tokens served from the provider's cache: DeepSeek and OpenAI report them differently.
        local details = type(chunk.usage.prompt_tokens_details) == "table" and chunk.usage.prompt_tokens_details or {}
        state.usage.cached = tokens(chunk.usage.prompt_cache_hit_tokens) or tokens(details.cached_tokens)
            or state.usage.cached
    end
    local choice = type(chunk.choices) == "table" and chunk.choices[1] or nil
    if type(choice) ~= "table" then return nil end
    local delta = type(choice.delta) == "table" and choice.delta or {}
    if state.stop_reason then
        -- A usage record may repeat an empty choice. Anything of substance means a damaged stream.
        local again = json.value(choice.finish_reason)
        if blank(delta) and (again == nil or again == "" or again == state.stop_reason) then return nil end
        return "Unexpected choice after the finish reason."
    end
    local content = json.value(delta.content)
    if type(content) == "string" and content ~= "" then
        state.text[#state.text + 1] = content
        emit({ type = "text", text = content })
    end
    local reasoning_content = json.value(delta.reasoning_content)
    local reasoning = (type(reasoning_content) == "string" and reasoning_content ~= "") and reasoning_content
        or json.value(delta.reasoning)
    if type(reasoning) == "string" and reasoning ~= "" then
        if state.keep_continuation then state.continuation[#state.continuation + 1] = reasoning end
        emit({ type = "reasoning", text = reasoning })
    end
    if type(delta.tool_calls) == "table" then
        for _, part in ipairs(delta.tool_calls) do
            if not json.is_object(part) then return "Invalid streamed tool call." end
            if #delta.tool_calls > 1 and json.value(part.index) == nil and json.value(part.id) == nil then
                return "Missing index in a parallel tool batch."
            end
            local call, problem = streamed_call(state, part)
            if not call then return problem end
            local google = type(part.extra_content) == "table" and part.extra_content.google
            if type(google) == "table" and type(google.thought_signature) == "string" then call.signature = google.thought_signature end
            local fn = type(part["function"]) == "table" and part["function"] or {}
            if type(json.value(fn.name)) == "string" and fn.name ~= "" then
                call.name = call.name .. fn.name
                emit({ type = "tool", name = call.name })
            end
            if type(json.value(fn.arguments)) == "string" then
                call.arguments[#call.arguments + 1] = fn.arguments
                -- Count argument bytes toward the live output rate; no view displays them.
                emit({ type = "arguments", text = fn.arguments })
            end
        end
    end
    local finish = json.value(choice.finish_reason)
    if type(finish) == "string" and finish ~= "" then state.stop_reason = finish end
    return nil
end

-- Convert a complete Chat Completions object to the same final event used by a streamed reply.
--@param state table Fresh adapter state with the current connection identity.
--@param body string Complete UTF-8 JSON response.
--@param emit function Callback for the same deltas as a streamed request.
--@return string|nil Diagnostic for an error or a partial response, otherwise nil.
--@effect Fills the current response state once. No request is retried.
function M.single(state, body, emit)
    local chunk, err = json.decode(body)
    if not json.is_object(chunk) then return err or "Invalid Chat Completions response." end
    if json.is_object(chunk.error) or (type(chunk.error) == "string" and chunk.error ~= "") then
        return M.error_message(body) or "Chat Completions request failed."
    end
    chunk.error = nil
    local choice = type(chunk.choices) == "table" and chunk.choices[1]
    local message = type(choice) == "table" and choice.message
    if not json.is_object(message) or message.role ~= "assistant" or type(choice.finish_reason) ~= "string" then
        return "Incomplete Chat Completions response."
    end
    if type(message.tool_calls) == "table" then
        for i, call in ipairs(message.tool_calls) do
            if not json.is_object(call) then return "Invalid tool call." end
            call.index = i - 1
        end
    end
    choice.delta, choice.message = message, nil
    local problem = M.feed(state, "message", json.encode(chunk), emit)
    if not problem then state.done = true end
    return problem
end

-- Produce the final reply from the stream state.
--@param state table Stream state after the last event.
--@return table|nil Reply or nil on failure. Length truncation returns partial text, no calls and max_tokens, with
-- dropped set when an unfinished tool call was discarded.
--@return string|nil Error for an interrupted or filtered reply or an incomplete tool batch.
--@return string|nil "network", "service" or "reply" when the same request may be sent again.
function M.finish(state)
    if not state.done and not state.stop_reason then
        return nil, "Model stream ended before the reply was complete.", "network"
    end
    if state.stop_reason == "length" or state.stop_reason == "model_length" then
        return { text = table.concat(state.text), tool_calls = {}, stop_reason = "max_tokens", usage = state.usage,
            dropped = #state.calls > 0 or nil }
    end
    if state.stop_reason == "content_filter" then return nil, "Model response was filtered." end
    if state.stop_reason == "insufficient_system_resource" then return nil, "Model service ran out of resources.", "service" end
    if state.stop_reason == "aborted" then return nil, "Model service aborted the response.", "service" end
    if state.stop_reason == "eos" then state.stop_reason = "stop" end
    if state.stop_reason and state.stop_reason ~= "stop" and state.stop_reason ~= "tool_calls"
        and state.stop_reason ~= "function_call" then return nil, "Unrecognized completion reason." end
    -- A gap in the numbering is a lost fragment, so none of the batch may run.
    for index = 0, state.top do
        if not state.slots[index] then return nil, "Incomplete streamed tool call.", "reply" end
    end
    local calls = {}
    for index, call in ipairs(state.calls) do
        if call.name == "" then return nil, "Incomplete streamed tool call.", "reply" end
        calls[#calls + 1] = {
            id = call.id ~= "" and call.id or ("call_" .. index),
            name = call.name,
            arguments = table.concat(call.arguments), signature = call.signature,
        }
    end
    local expects_calls = state.stop_reason == "tool_calls" or state.stop_reason == "function_call"
    if expects_calls and #calls == 0 then return nil, "Missing streamed tool calls.", "reply" end
    -- "stop" is a normal end too: compatible services use it for tool calls. No reason at all is not.
    if not state.stop_reason and #calls > 0 then return nil, "Tool call did not finish normally.", "reply" end
    local reason = state.stop_reason
    if reason == "stop" then reason = "end"
    elseif reason == "tool_calls" or reason == "function_call" then reason = "tool_use"
    end
    if #calls > 0 then reason = "tool_use" end
    return { text = table.concat(state.text), tool_calls = calls, stop_reason = reason or "end", usage = state.usage,
        continuation_key = state.continuation_key,
        continuation = state.keep_continuation and #state.continuation > 0 and table.concat(state.continuation) or nil }
end

-- Extract a readable message from an error response body.
--@param body string Response body.
--@return string|nil Error message when the body has the usual shape.
function M.error_message(body)
    local decoded = json.decode(body or "")
    if type(decoded) == "table" and json.is_object(decoded.error) then
        local msg = json.value(decoded.error.message)
        if type(msg) == "string" and msg ~= "" then return msg end
        return nil
    end
    if type(decoded) == "table" and type(decoded.error) == "string" and decoded.error ~= "" then return decoded.error end
    return nil
end

return M
