--[[
Author: WaterRun
Date: 2026-12-25
File: anthropic.lua
Description: Anthropic Messages protocol adapter: maps yaca messages and tools to content blocks (merging consecutive same-role turns as the API requires) and folds streamed events into text, thinking and tool calls.
]]

local json = require("yaca.json")
local tokens = require("yaca.util").token_count
local history = require("yaca.agent.history")

local M = {}

M.API_VERSION = "2023-06-01"

-- Convert yaca conversation messages to alternating Messages API turns.
--@param messages table yaca messages.
--@return table Wire messages whose content is always an array of blocks.
local function wire_messages(messages)
    local out = {}
    -- Append blocks to the last turn when it has the same role, otherwise start a new turn.
    --@param role string "user" or "assistant".
    --@param blocks table Content blocks to add.
    --@return nil No return value.
    local function push(role, blocks)
        if #blocks == 0 then return end
        local last = out[#out]
        if last and last.role == role then
            for _, block in ipairs(blocks) do last.content[#last.content + 1] = block end
        else
            out[#out + 1] = { role = role, content = json.array(blocks) }
        end
    end
    for _, message in ipairs(messages) do
        if message.role == "user" then
            push("user", require("yaca.images").parts(message, true))
        elseif message.role == "assistant" then
            local blocks = {}
            if message.content and message.content ~= "" then blocks[#blocks + 1] = { type = "text", text = message.content } end
            for _, call in ipairs(message.tool_calls or {}) do
                local input = json.decode(call.arguments ~= "" and call.arguments or "{}")
                if not json.is_object(input) then input = {} end
                blocks[#blocks + 1] = { type = "tool_use", id = call.id, name = call.name, input = json.object(input) }
            end
            if #blocks == 0 then blocks[1] = { type = "text", text = "(no reply)" } end
            push("assistant", blocks)
        elseif message.role == "tool" then
            push("user", { {
                type = "tool_result",
                tool_use_id = message.tool_call_id,
                content = message.content ~= "" and history.model_text(message) or "(no output)",
                is_error = message.is_error or nil,
            } })
        end
    end
    return out
end

-- Build the HTTP request for one streamed message.
--@param model table Model settings: endpoint, name, api_key, max_tokens.
--@param system string System prompt.
--@param messages table yaca messages.
--@param tools table Tool definitions with name, description and parameters.
--@return table Request with url, headers and body.
function M.build(model, system, messages, tools)
    local body = {
        model = model.name,
        max_tokens = (model.max_tokens and model.max_tokens > 0) and model.max_tokens or 8192,
        system = system,
        messages = wire_messages(messages),
        stream = true,
    }
    local effort = require("yaca.providers.catalog").effort(model)
    if effort ~= "default" then body.output_config = { effort = effort } end
    if tools and #tools > 0 then
        body.tools = json.array()
        for _, tool in ipairs(tools) do
            body.tools[#body.tools + 1] = { name = tool.name, description = tool.description, input_schema = tool.parameters }
        end
    end
    local headers = {
        { "Content-Type", "application/json" },
        { "Accept", "text/event-stream" },
        { "anthropic-version", M.API_VERSION },
    }
    if model.api_key and model.api_key ~= "" then headers[#headers + 1] = { "x-api-key", model.api_key } end
    return { url = model.endpoint, headers = headers, body = json.encode(body) }
end

-- Create the accumulation state for one streamed reply.
--@param none No arguments.
--@return table Empty stream state.
function M.new_state()
    return { text = {}, blocks = {}, stop_reason = nil, usage = {}, done = false }
end

-- Count uncached, cached and newly cached input consistently for streamed and complete replies.
--@param state table Current message state.
--@param usage table|nil Provider-reported counters.
--@return nil No return value.
--@effect Replaces available totals without discarding counters omitted in a later delta.
local function usage_totals(state, usage)
    if type(usage) ~= "table" then return end
    local input = tokens(usage.input_tokens)
    if input then
        local cached = tokens(usage.cache_read_input_tokens)
        state.usage.input = tokens(input + (cached or 0) + (tokens(usage.cache_creation_input_tokens) or 0))
        state.usage.cached = cached
    end
    state.usage.output = tokens(usage.output_tokens) or state.usage.output
end

-- Fold one Server-Sent Event into the stream state.
--@param state table Stream state from new_state.
--@param event_name string SSE event name such as content_block_delta.
--@param data string SSE data payload.
--@param emit function Receives live deltas: {type="text"|"reasoning"|"arguments", text=} and {type="tool", name=}.
--@return string|nil Error message for a malformed payload or provider failure.
--@effect Updates state and emits live deltas to the caller.
function M.feed(state, event_name, data, emit)
    local event, decode_err = json.decode(data)
    if not json.is_object(event) then return decode_err or "Invalid Messages event." end
    local kind = event.type or event_name
    if state.done and kind ~= "ping" then return "Unexpected data after message_stop." end
    if state.stop_reason and kind:match("^content_block_") then return "Content arrived after the stop reason." end
    if kind == "error" then
        local err = type(event.error) == "table" and event.error or {}
        return tostring(err.message or data)
    elseif kind == "message_start" then
        local usage = type(event.message) == "table" and event.message.usage or nil
        usage_totals(state, usage)
    elseif kind == "content_block_start" then
        local block = type(event.content_block) == "table" and event.content_block or {}
        local index = math.tointeger(json.value(event.index) or 0)
        if index ~= #state.blocks then return "Unexpected Messages content block index." end
        local block_id = json.value(block.id)
        if type(block_id) ~= "string" or block_id == "" then block_id = nil end
        state.blocks[index + 1] = { type = block.type, id = block_id, name = block.name,
            input = json.value(block.input), json = {} }
        if block.type == "tool_use" then
            emit({ type = "tool", name = block.name })
        elseif block.type == "text" and type(block.text) == "string" and block.text ~= "" then
            state.text[#state.text + 1] = block.text
            emit({ type = "text", text = block.text })
        elseif block.type == "thinking" and type(block.thinking) == "string" and block.thinking ~= "" then
            emit({ type = "reasoning", text = block.thinking })
        end
    elseif kind == "content_block_delta" then
        local index = math.tointeger(json.value(event.index) or 0)
        if not index or index < 0 then return "Invalid Messages content block index." end
        local delta = type(event.delta) == "table" and event.delta or {}
        local block = state.blocks[index + 1]
        if block and block.closed then return "Content arrived after the end of a Messages block." end
        if delta.type == "text_delta" and type(delta.text) == "string" then
            if block and block.type ~= "text" then return "Unexpected text in a Messages block." end
            state.text[#state.text + 1] = delta.text
            emit({ type = "text", text = delta.text })
        elseif delta.type == "thinking_delta" and type(delta.thinking) == "string" then
            emit({ type = "reasoning", text = delta.thinking })
        elseif delta.type == "input_json_delta" then
            if not block or block.type ~= "tool_use" or type(delta.partial_json) ~= "string" then
                return "Unexpected Messages tool arguments."
            end
            block.json[#block.json + 1] = delta.partial_json
            -- Count argument bytes toward the live output rate; no view displays them.
            emit({ type = "arguments", text = delta.partial_json })
        end
    elseif kind == "content_block_stop" then
        local index = math.tointeger(json.value(event.index) or 0)
        local block = index and state.blocks[index + 1]
        if not block or block.closed then return "Unexpected end of a Messages block." end
        block.closed = true
    elseif kind == "message_delta" then
        local delta = type(event.delta) == "table" and event.delta or {}
        if state.stop_reason and type(delta.stop_reason) == "string" and delta.stop_reason ~= state.stop_reason then
            return "Conflicting Messages stop reasons."
        end
        if type(delta.stop_reason) == "string" then state.stop_reason = delta.stop_reason end
        usage_totals(state, event.usage)
    elseif kind == "message_stop" then
        state.done = true
    end
    return nil
end

-- Accept a complete Messages object without giving incomplete input a synthetic stop reason.
--@param state table Fresh Messages state.
--@param body string One UTF-8 JSON envelope.
--@param emit function Live text, thought and tool callback shared with the normal adapter.
--@return string|nil Diagnostic for an invalid or failed message, otherwise nil.
--@effect Emits the completed blocks and supplies usage to the normal finalizer.
function M.single(state, body, emit)
    local item, err = json.decode(body)
    if not json.is_object(item) then return err or "Invalid Messages response." end
    if json.value(item.error) then return M.error_message(body) or "Messages request failed." end
    if item.type ~= "message" or item.role ~= "assistant" or type(item.content) ~= "table"
        or type(item.stop_reason) ~= "string" then return "Incomplete Messages response." end
    for _, block in ipairs(item.content) do
        if not json.is_object(block) then return "Invalid Messages content." end
        if block.type == "text" and type(block.text) == "string" then
            state.text[#state.text + 1] = block.text
            emit({ type = "text", text = block.text })
        elseif block.type == "tool_use" then
            if not json.is_object(block.input) then return "Invalid Messages tool input." end
            local block_id = json.value(block.id)
            if type(block_id) ~= "string" or block_id == "" then block_id = nil end
            state.blocks[#state.blocks + 1] = { type = "tool_use", id = block_id, name = block.name,
                input = block.input, json = {}, closed = true }
        end
    end
    usage_totals(state, item.usage)
    state.stop_reason, state.done = item.stop_reason, true
    return nil
end

-- Produce the final reply from the stream state.
--@param state table Stream state after the last event.
--@return table|nil Reply or nil on failure. Output or context limits return partial text, no calls and max_tokens.
--@return string|nil Error for an interrupted or refused reply or an incomplete tool batch.
function M.finish(state)
    if not state.done and not state.stop_reason then
        return nil, "Model stream ended before the reply was complete."
    end
    if state.stop_reason == "max_tokens" or state.stop_reason == "model_context_window_exceeded" then
        return { text = table.concat(state.text), tool_calls = {}, stop_reason = "max_tokens", usage = state.usage }
    end
    if state.stop_reason == "refusal" then return nil, "Model refused the request." end
    if state.stop_reason and state.stop_reason ~= "end_turn" and state.stop_reason ~= "stop_sequence"
        and state.stop_reason ~= "tool_use" then return nil, "Incomplete Messages response." end
    local calls = {}
    for index = 1, #state.blocks do
        local block = state.blocks[index]
        if block and block.type == "tool_use" then
            if not block.closed or type(block.name) ~= "string" or not block.name:find("%S") then
                return nil, "Incomplete Messages tool block."
            end
            local arguments = table.concat(block.json)
            if arguments ~= "" and json.is_object(block.input) and next(block.input) then
                return nil, "Conflicting Messages tool arguments."
            end
            if arguments == "" and json.is_object(block.input) then arguments = json.encode(block.input) end
            local call_id = (type(block.id) == "string" and block.id ~= "") and block.id or ("toolu_" .. index)
            calls[#calls + 1] = { id = call_id, name = block.name or "", arguments = arguments ~= "" and arguments or "{}" }
        end
    end
    local reason = state.stop_reason
    if reason == "tool_use" and #calls == 0 then return nil, "Missing Messages tool calls." end
    if reason ~= "tool_use" and #calls > 0 then return nil, "Messages tool call did not finish normally." end
    if reason == "end_turn" or reason == "stop_sequence" then reason = "end" end
    if #calls > 0 then reason = "tool_use" end
    return { text = table.concat(state.text), tool_calls = calls, stop_reason = reason or "end", usage = state.usage }
end

-- Extract a readable message from an error response body.
--@param body string Response body.
--@return string|nil Error message when the body has the usual shape.
function M.error_message(body)
    local decoded = json.decode(body or "")
    if type(decoded) == "table" and json.is_object(decoded.error) then
        local msg = json.value(decoded.error.message)
        if type(msg) == "string" and msg ~= "" then return msg end
    end
    return nil
end

return M
