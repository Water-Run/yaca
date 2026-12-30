--[[
Author: WaterRun
Date: 2026-12-29
File: anthropic.lua
Description: Anthropic Messages protocol adapter: maps yaca messages and tools to content blocks (merging consecutive same-role turns as the API requires), marks the cacheable prefix of a tool conversation, returns signed thinking to the service that wrote it and folds streamed events into text, thinking and tool calls.
]]

local json = require("yaca.json")
local native = require("yaca.native")
local tokens = require("yaca.util").token_count
local history = require("yaca.agent.history")
local images = require("yaca.images")
local wire = require("yaca.providers.wire")

local M = {}

M.API_VERSION = "2023-06-01"
-- Accepted by every Messages service. Thinking counts toward the limit, so later Claude models get more.
M.OUTPUT, M.LONG_OUTPUT = 8192, 64000

-- Read the family and version from a Claude model name, with or without a gateway prefix or date suffix.
--@param name string|nil Wire model name such as claude-opus-5-5 or claude-sonnet-4-20250514.
--@return string|nil Lower-case family, or nil for another vendor's model or the older naming scheme.
--@return number Version as major plus tenths, zero when unknown.
local function claude(name)
    local family, major, minor = tostring(name or ""):lower():match("claude%-(%a+)%-(%d+)[%-%.]?(%d*)")
    if not family or #major > 2 then return nil, 0 end
    return family, tonumber(major) + (#minor == 1 and tonumber(minor) / 10 or 0)
end

-- Choose the output limit sent when the connection leaves it to the program.
--@param name string|nil Wire model name.
--@return integer Token limit the named model is documented to accept.
function M.output_limit(name)
    local _, version = claude(name)
    return version >= 4.5 and M.LONG_OUTPUT or M.OUTPUT
end

-- Select the replies whose signed blocks may go back. A block is bound to the instructions, tools and turns
-- before it and to the block it followed, so only an unbroken run at the end of the conversation is valid. A reply that
-- only thought is always sent as an empty one, because a message must not end with thinking.
--@param messages table yaca messages.
--@param scope string|nil Fingerprint of the connection, instructions and tools of this request.
--@return table Set of assistant messages to send from their original blocks.
--@return integer Number of selected messages.
local function replayable(messages, scope)
    local chosen, count = {}, 0
    for index = scope and #messages or 0, 1, -1 do
        local message = messages[index]
        if type(message.continuation) == "table" and not history.blank(message) then
            if message.continuation_key ~= scope then break end
            chosen[message], count = true, count + 1
        end
    end
    return chosen, count
end

-- What shapes the wire form of a message besides its own fields. The numbers differ from those of the other protocol,
-- because both keep their forms in one place.
local PLAIN, ORIGINAL, HIDDEN = 16, 17, 18

-- Convert one yaca message to content blocks.
--@param message table User, assistant or tool message.
--@param variant integer PLAIN, ORIGINAL for a reply sent from its signed blocks, or HIDDEN for a user message whose
-- pictures are left out.
--@return table List of blocks.
local function wire_blocks(message, variant)
    if message.role == "user" then return images.parts(message, true, variant == HIDDEN) end
    if message.role == "tool" then
        return { {
            type = "tool_result",
            tool_use_id = message.tool_call_id,
            content = message.content ~= "" and history.model_text(message) or "(no output)",
            is_error = message.is_error or nil,
        } }
    end
    if variant == ORIGINAL then return message.continuation.blocks end
    local blocks = {}
    -- The service rejects text blocks without a visible character.
    if message.content and message.content:find("%S") then blocks[#blocks + 1] = { type = "text", text = message.content } end
    for _, call in ipairs(message.tool_calls or {}) do
        local input = json.decode(call.arguments ~= "" and call.arguments or "{}")
        if not json.is_object(input) then input = {} end
        blocks[#blocks + 1] = { type = "tool_use", id = call.id, name = call.name, input = json.object(input) }
    end
    if #blocks == 0 then blocks[1] = { type = "text", text = "(no reply)" } end
    return blocks
end

-- What follows a reply that did not end its turn, by its text.
local FOLLOW_UPS = {}
for _, text in ipairs({ history.CONTINUE, history.UNFINISHED, history.EMPTY }) do FOLLOW_UPS[text] = json.freeze({ type = "text", text = text }) end

-- Convert yaca conversation messages to alternating Messages API turns.
--@param messages table yaca messages.
--@param scope string|nil Fingerprint of this request, nil when signed thinking must stay out.
--@param progress function|nil Called after every message, may suspend a caller that only prepares a request.
--@return table Wire messages whose content is always an array of blocks, which must not be changed.
--@return integer Number of replies sent from their original signed blocks.
local function wire_messages(messages, scope, progress)
    local out = {}
    local chosen, replayed = replayable(messages, scope)
    local pictures = images.window(messages)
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
            -- Copy the list: later merges must not extend blocks kept with a message.
            out[#out + 1] = { role = role, content = json.array(table.move(blocks, 1, #blocks, 1, {})) }
        end
    end
    for index, message in ipairs(messages) do
        local more = history.follow_up(messages, index)
        local variant = chosen[message] and ORIGINAL or message.images and index < pictures and HIDDEN or PLAIN
        push(message.role == "assistant" and "assistant" or "user", wire.form(message, variant, wire_blocks))
        if more then push("user", { FOLLOW_UPS[more] }) end
        if progress then progress() end
    end
    return out, replayed
end

-- Make the wire form of a conversation ahead of its next request.
--@param model table Model settings, not needed here.
--@param messages table yaca messages.
--@param progress function Called after every message, may suspend the caller.
--@return nil No return value.
--@effect Keeps the encoded messages for the request.
function M.prepare(model, messages, progress)
    wire_messages(messages, nil, progress)
end

-- Build the HTTP request for one streamed message.
--@param model table Model settings: endpoint, name, api_key, max_tokens.
--@param system string System prompt.
--@param messages table yaca messages.
--@param tools table Tool definitions with name, description and parameters.
--@return table Request with url, headers and body, the continuation_key that scopes its reply and the number
-- of replies replayed with signed thinking.
function M.build(model, system, messages, tools)
    local body = {
        model = model.name,
        max_tokens = (model.max_tokens and model.max_tokens > 0) and model.max_tokens or M.output_limit(model.name),
        system = system,
        stream = true,
    }
    local family, version = claude(model.name)
    local effort = require("yaca.providers.catalog").effort(model)
    -- Of the 4.5 generation only Opus accepts an effort level. Older models accept none.
    if effort ~= "default" and (not family or version > 4.5 or family == "opus" and version == 4.5) then
        body.output_config = { effort = effort }
        -- Some models think only when asked, and none returns readable thinking unless asked.
        if version >= 4.6 then body.thinking = { type = "adaptive", display = "summarized" } end
    end
    local scope
    if tools and #tools > 0 then
        body.tools = json.array()
        for _, tool in ipairs(tools) do
            body.tools[#body.tools + 1] = { name = tool.name, description = tool.description, input_schema = tool.parameters }
        end
        -- Leaving out older pictures changes what came before a signed block, so it starts a new scope.
        scope = native.sha256(table.concat({ model.endpoint or "", model.name or "", model.api_key or "", system,
            json.encode(body.tools), images.window(messages) }, "\0"))
    end
    local replayed
    body.messages, replayed = wire_messages(messages, scope)
    local catalog = require("yaca.providers.catalog")
    local marks = scope and not catalog.lacks(model, "cache_control")
    if marks then
        -- A tool conversation sends its whole history at every step. Mark the instructions and the newest
        -- block so that the service reads the unchanged part from its cache.
        body.system = json.array({ { type = "text", text = system, cache_control = { type = "ephemeral" } } })
        local last = body.messages[#body.messages]
        if last and last.role == "user" then
            local marked = { cache_control = { type = "ephemeral" } }
            for key, value in pairs(last.content[#last.content]) do marked[key] = value end
            last.content[#last.content] = marked
        end
    end
    local headers = {
        { "Content-Type", "application/json" },
        { "Accept", "text/event-stream" },
        { "anthropic-version", M.API_VERSION },
    }
    if model.api_key and model.api_key ~= "" then headers[#headers + 1] = { "x-api-key", model.api_key } end
    local optional = catalog.trim(body, model)
    optional.cache_control = marks or nil
    return { url = model.endpoint, headers = headers, body = json.encode(body), continuation_key = scope, replayed = replayed, optional = optional }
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

-- Keep the signature that lets a thinking block return to its service.
--@param block table Accumulating block.
--@param signature any Field from the wire.
--@return nil No return value.
--@effect Extends the signature of the block. Empty and foreign values are ignored.
local function signed(block, signature)
    if type(signature) == "string" and signature ~= "" then block.signature = (block.signature or "") .. signature end
end

-- Rebuild the exact content of a finished reply when it holds signed thinking.
--@param state table Completed stream state with continuation_key.
--@return table|nil Record with blocks in wire order and an approximate size, or nil when there is nothing to
-- return or a block cannot be repeated faithfully.
local function continuation(state)
    if not state.continuation_key then return nil end
    local blocks, size, thought = json.array(), 0, false
    for _, block in ipairs(state.blocks) do
        local text = table.concat(block.text or {})
        if block.type == "thinking" and block.signature then
            blocks[#blocks + 1] = { type = "thinking", thinking = text, signature = block.signature }
            -- The signature carries the encrypted reasoning, which is longer than the summary shown.
            size, thought = size + #block.signature // 2, true
        elseif block.type == "redacted_thinking" and type(block.data) == "string" then
            blocks[#blocks + 1] = { type = "redacted_thinking", data = block.data }
            size, thought = size + #block.data // 2, true
        elseif block.type == "text" then
            if text:find("%S") then blocks[#blocks + 1] = { type = "text", text = text } end
        elseif block.type == "tool_use" then
            local input = block.input
            if #block.json > 0 then input = json.decode(table.concat(block.json)) end
            if not block.id or not json.is_object(input) then return nil end
            blocks[#blocks + 1] = { type = "tool_use", id = block.id, name = block.name, input = json.object(input) }
        else return nil end
    end
    return thought and { blocks = blocks, size = size } or nil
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
        -- Keep the machine-readable type: it tells an overloaded service from a rejected request.
        return (type(err.type) == "string" and err.type .. ": " or "") .. tostring(err.message or data)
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
            input = json.value(block.input), json = {}, text = {}, data = json.value(block.data) }
        signed(state.blocks[index + 1], block.signature)
        if block.type == "tool_use" then
            emit({ type = "tool", name = block.name })
        elseif block.type == "text" and type(block.text) == "string" and block.text ~= "" then
            state.text[#state.text + 1] = block.text
            state.blocks[index + 1].text[1] = block.text
            emit({ type = "text", text = block.text })
        elseif block.type == "thinking" and type(block.thinking) == "string" and block.thinking ~= "" then
            state.blocks[index + 1].text[1] = block.thinking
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
            if block then block.text[#block.text + 1] = delta.text end
            emit({ type = "text", text = delta.text })
        elseif delta.type == "thinking_delta" and type(delta.thinking) == "string" then
            if block then block.text[#block.text + 1] = delta.thinking end
            emit({ type = "reasoning", text = delta.thinking })
        elseif delta.type == "signature_delta" then
            if block then signed(block, delta.signature) end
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
            state.blocks[#state.blocks + 1] = { type = "text", json = {}, text = { block.text }, closed = true }
            emit({ type = "text", text = block.text })
        elseif block.type == "thinking" and type(block.thinking) == "string" then
            local kept = { type = "thinking", json = {}, text = { block.thinking }, closed = true }
            signed(kept, block.signature)
            state.blocks[#state.blocks + 1] = kept
            if block.thinking ~= "" then emit({ type = "reasoning", text = block.thinking }) end
        elseif block.type == "redacted_thinking" then
            state.blocks[#state.blocks + 1] = { type = "redacted_thinking", json = {}, data = block.data, closed = true }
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
--@return table|nil Reply or nil on failure. Output or context limits return partial text, no calls and max_tokens,
-- with dropped set when an unfinished tool call was discarded.
--@return string|nil Error for an interrupted or refused reply or an incomplete tool batch.
--@return string|nil "network" or "reply" when the same request may be sent again.
-- A complete reply with signed thinking also carries its original blocks as continuation.
function M.finish(state)
    if not state.done and not state.stop_reason then
        return nil, "Model stream ended before the reply was complete.", "network"
    end
    if state.stop_reason == "max_tokens" or state.stop_reason == "model_context_window_exceeded" then
        local dropped
        for _, block in ipairs(state.blocks) do dropped = dropped or block.type == "tool_use" or nil end
        return { text = table.concat(state.text), tool_calls = {}, stop_reason = "max_tokens", usage = state.usage, dropped = dropped }
    end
    if state.stop_reason == "refusal" then return nil, "Model refused the request." end
    if state.stop_reason == "schema_enforcement_failed" then return nil, "The tool call did not match its schema.", "reply" end
    if state.stop_reason and state.stop_reason ~= "end_turn" and state.stop_reason ~= "stop_sequence" and state.stop_reason ~= "tool_use" then
        -- As in the other protocol, a reason of the future that names neither a filter nor a limit ends a text only.
        local kind, called = wire.reason(state.stop_reason), false
        for _, block in ipairs(state.blocks) do called = called or block.type == "tool_use" end
        if kind == "filter" then return nil, "Model refused the request." end
        if kind == "service" then return nil, "Model service aborted the response.", "service" end
        if kind == "limit" then
            return { text = table.concat(state.text), tool_calls = {}, stop_reason = "max_tokens", usage = state.usage, dropped = called or nil }
        end
        if called then return nil, "Incomplete Messages response.", "reply" end
        state.stop_reason = "end_turn"
    end
    local calls = {}
    for index = 1, #state.blocks do
        local block = state.blocks[index]
        if block and block.type == "tool_use" then
            if not block.closed or type(block.name) ~= "string" or not block.name:find("%S") then
                return nil, "Incomplete Messages tool block.", "reply"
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
    if reason == "tool_use" and #calls == 0 then return nil, "Missing Messages tool calls.", "reply" end
    if reason ~= "tool_use" and #calls > 0 then return nil, "Messages tool call did not finish normally.", "reply" end
    if reason == "end_turn" or reason == "stop_sequence" then reason = "end" end
    if #calls > 0 then reason = "tool_use" end
    local kept = continuation(state)
    return { text = table.concat(state.text), tool_calls = calls, stop_reason = reason or "end", usage = state.usage,
        continuation = kept, continuation_key = kept and state.continuation_key or nil }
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
