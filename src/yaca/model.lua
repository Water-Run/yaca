--[[
Author: WaterRun
Date: 2027-01-01
File: model.lua
Description: Runs one streamed model call for either protocol: builds the request, feeds the SSE stream to the protocol adapter, forwards live deltas and returns the final reply or a readable error.
]]

local http = require("yaca.http")
local util = require("yaca.util")
local json = require("yaca.json")
local codec = require("yaca.text")
local t = require("yaca.i18n").t
local openai = require("yaca.providers.openai")
local anthropic = require("yaca.providers.anthropic")

local M = {}

-- Ignore a live delta when the caller does not display output.
--@param delta table Live delta (unused).
--@return nil No return value.
local function ignore(delta)
end

M.PROTOCOLS = { openai = openai, anthropic = anthropic }

-- The longest pause in seconds that a service may ask for before its answer counts as a failure.
M.RETRY_AFTER = 600

-- Retry only explicit transient HTTP failures before any successful stream was delivered.
--@param response table Failed HTTP response including lower-case headers.
--@return integer|nil Minimum wait in seconds, or nil to surface the error without retrying.
local function retry_delay(response)
    local status = response.status
    -- Servers in front of a service add numbers of their own from 520 on. 501 and 505 are final.
    if status ~= 408 and status ~= 429 and (status < 500 or status > 599 or status == 501 or status == 505) then return nil end
    -- A date instead of a number is rare and depends on the clock of this computer. The usual pauses do in that case.
    local seconds = tonumber((response.headers["retry-after"] or ""):match("^%s*(%d+%.?%d*)%s*$") or 0)
    if seconds <= M.RETRY_AFTER then return math.ceil(seconds) end
    return nil
end

-- Tell a server that has lost the model behind it from a service that answers with an error itself.
--@param status integer HTTP status of a failed request.
--@return string "gateway" for 502 to 504 and the numbers of Cloudflare, 520 to 527 and 530, otherwise "service".
function M.failure_kind(status)
    return (status >= 502 and status <= 504 or status >= 520 and status <= 527 or status == 530) and "gateway" or "service"
end

-- Recognize a service that is short of memory right now. Local services report that with any status, often as a refusal.
--@param text any Message of a failed request or stream.
--@return boolean True when the same request may succeed once other work is done.
local function strained(text)
    local lower = tostring(text or ""):lower()
    for _, word in ipairs({ "memory guard", "out of memory", "insufficient memory", "not enough memory", "more system memory",
        "memory pressure" }) do
        if lower:find(word, 1, true) then return true end
    end
    return false
end

-- Recognize an overloaded or failing service from the error it reports inside a successful stream.
--@param text any Message or serialized event supplied by the provider.
--@return boolean True when the same request may succeed a little later.
local function overloaded(text)
    local lower = tostring(text or ""):lower()
    for _, word in ipairs({ "overload", "unavailable", "try again", "trying again", "server_error", "internal server", "rate limit",
        "rate_limit", "too many requests", "timeout", "timed out",
        -- The graphics processor of a local service was reset, often because of another program on that computer.
        "command buffer", "kiogpu", "gpu error", "gpu hang", "cuda", "device lost", "devicelost" }) do
        if lower:find(word, 1, true) then return true end
    end
    return strained(lower)
end

-- Tell an error that nobody has seen before from one that says what is wrong with the request or the account.
--@param text any Message of an error inside a successful stream.
--@return boolean True when nothing in it speaks against asking once more.
local function unfamiliar(text)
    local lower = tostring(text or ""):lower()
    for _, word in ipairs({ "balance", "quota", "billing", "credit", "payment", "context", "token", "length", "too l", "content", "policy", "safety",
        "filter", "moderation", "support", "invalid", "unknown model", "unknown p", "unknown f", "not found", "permission", "denied", "forbidden", "auth", "key", "image",
        "余额", "额度", "欠费", "上下文", "长度", "内容", "敏感", "不支持", "权限", "无效" }) do
        if lower:find(word, 1, true) then return false end
    end
    return M.overflow(lower) == nil
end

-- Recognize that a service could make no tool call of what its model wrote. Another reply is usually in order.
--@param text any Message or serialized event supplied by the provider.
--@param status integer HTTP status. A refused request may also complain about calls, but about those it was sent.
--@return boolean True when the reply failed, not the request.
local function garbled(text, status)
    local lower = tostring(text or ""):lower()
    if lower:find("failed_generation", 1, true) or lower:find("tool_use_failed", 1, true) then return true end
    if status ~= 200 then return false end
    if lower:find("failed to parse", 1, true) then return true end
    if not lower:find("tool[ _]call") and not lower:find("function[ _]call") then return false end
    for _, word in ipairs({ "unrecoverable", "parse", "malformed", "invalid", "incomplete", "failed" }) do
        if lower:find(word, 1, true) then return true end
    end
    return false
end

-- Keep reflected credentials and control bytes out of diagnostics, before applying the length limit.
--@param model table Active request settings. The secret is compared in memory only.
--@param text any Provider or transport failure.
--@return string Short UTF-8 error safe to show in a status line.
local function diagnostic(model, text)
    local message = tostring(text or "Model request failed.")
    local key = model.api_key
    if type(key) == "string" and key ~= "" and message:find(key, 1, true) then
        message = message:gsub(util.escape_pattern(key), "[redacted]")
    end
    message = message:gsub("[Bb]earer%s+[^%s,;]+", "Bearer [redacted]")
        :gsub("%f[%a]sk%-[%w_%-]+", "[redacted]")
    message = util.valid_utf8(message:sub(1, 1024)):gsub("%c", " ")
    return (util.truncate(util.trim(message), 600))
end

-- Read what a web page is about, so that nobody has to look for it between the tags.
--@param body string Page in any common encoding, or its beginning.
--@return string Title or first words on one line, empty when the page shows nothing.
local function gist(body)
    local text = codec.decode(body) or util.valid_utf8(body)
    local lower = text:lower()
    local _, open = lower:find("<title[^>]*>")
    local close = open and lower:find("</title", open + 1, true)
    local title = close and text:sub(open + 1, close - 1) or ""
    if not title:find("%S") then
        title = text:gsub("<!%-%-.-%-%->", " "):gsub("<[Ss][Cc][Rr][Ii][Pp][Tt].-</[^>]*>", " ")
            :gsub("<[Ss][Tt][Yy][Ll][Ee].-</[^>]*>", " "):gsub("<[^>]*>", " ")
    end
    title = title:gsub("&nbsp;", " "):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&"):gsub("%s+", " ")
    return (util.truncate(util.trim(title), 160))
end

-- Find the explanation in the body of a failed request.
--@param adapter table Protocol of the connection.
--@param body any Body as received: the form of the protocol, that of a server in between, a web page or plain text.
--@return string Explanation, or the body itself when its form is not known.
local function reason(adapter, body)
    body = tostring(body or "")
    local message = adapter.error_message(body)
    if message then return message end
    local first = body:match("%S")
    if first == "{" then
        local decoded = json.decode(body)
        for _, key in ipairs(json.is_object(decoded) and { "message", "msg", "detail" } or {}) do
            if type(decoded[key]) == "string" and decoded[key]:find("%S") then return decoded[key] end
        end
    elseif first == "<" then body = gist(body:sub(1, 16384)) end
    return body:find("%S") and body or t("reply_silent")
end

-- Tell a stream of events from the text of a server that is no model service.
--@param opening string Beginning of a successful response without a single event.
--@return boolean True when it does not even begin like a stream.
local function stray(opening)
    if not opening:find("%S") then return false end
    local field = opening:match("^%s*(%a*):")
    return not (field and (field == "" or field == "data" or field == "event" or field == "id" or field == "retry"))
end

-- Encode a conversation ahead of its next request.
--@param model table Model settings with a protocol.
--@param messages table yaca conversation messages.
--@param progress function Called after every message. It may suspend the caller or end the work with an error.
--@return nil No return value.
--@effect Keeps the encoded messages. Nothing is sent.
function M.prepare(model, messages, progress)
    local adapter = M.PROTOCOLS[model.protocol]
    if adapter then adapter.prepare(model, messages, progress) end
end

-- Recognize a request the service refused because it does not fit the model's context.
--@param err any Error text of the failed request.
--@return integer|nil Context limit in tokens named by the service, 0 when it named none, or nil for any other error.
function M.overflow(err)
    local text = tostring(err or ""):lower()
    -- A server in between may answer first and pass the refusal on inside the stream, without a status.
    if text:find("^http %d") and not text:find("^http 4%d%d") then return nil end
    -- A lack of memory passes, and services name a shorter context among the remedies.
    if strained(text) then return nil end
    -- Tokens per minute are counted as well. Waiting helps there, a shorter request does not.
    if text:find("^http 429") or text:find("rate limit", 1, true) or text:find("trying again", 1, true) or text:find("per minute", 1, true) then
        return nil
    end
    local about = text:find("context", 1, true) and (text:find("length", 1, true) or text:find("window", 1, true)
        or text:find("exceed", 1, true) or text:find("size", 1, true))
        or text:find("prompt is too long", 1, true) or text:find("too many tokens", 1, true)
        or text:find("maximum number of tokens", 1, true) or text:find("input is too long", 1, true)
    if not about then return nil end
    local limit = text:match("maximum context length[^%d]*(%d+)") or text:match("context length of[^%d]*(%d+)")
        or text:match("context window[^%d]*(%d+)") or text:match("> (%d+) maximum") or text:match("limit[^%d]*(%d+)")
    limit = math.tointeger(tonumber(limit))
    return limit and limit >= 4096 and limit or 0
end

-- Perform one streamed completion from inside a scheduled coroutine.
--@param model table Model settings: protocol, endpoint, name, api_key, max_tokens, proxy, timeout_ms.
--@param system string System prompt.
--@param messages table yaca conversation messages.
--@param tools table Tool definitions.
--@param hooks table on_event(delta), on_start(request_id), optional max_bytes bound and require_finish for review.
--@return table|nil Reply with text, tool_calls, stop_reason and usage.
--@return string|nil Error message, or "cancelled".
--@return integer|nil Minimum wait in seconds for a safe retry, otherwise nil. No tool of the failed reply has run.
--@return string|nil Kind of a retryable failure: "network", "gateway" when a server in between cannot reach the service,
-- "memory" when its computer has none left, "service", "reply" for an unusable answer or "strange" for an unknown error
-- in the middle of an answer. "limit" comes without a wait: thinking has used up the output.
--@effect Sends the conversation to the configured model service. Drops thinking the service refuses.
function M.complete(model, system, messages, tools, hooks)
    local adapter = M.PROTOCOLS[model.protocol]
    if not adapter then return nil, "unknown protocol: " .. tostring(model.protocol) end
    local request = adapter.build(model, system, messages, tools)
    local state = adapter.new_state()
    local catalog = require("yaca.providers.catalog")
    state.continuation_key = request.continuation_key or tools and #tools > 0 and catalog.reasoning_key(model) or nil
    state.keep_continuation = state.continuation_key ~= nil
    local stream_error, seen, damaged
    local emit = hooks.on_event or ignore
    -- Forward one parsed SSE event to the adapter and remember the first stream error.
    --@param event_name string SSE event name.
    --@param data string SSE data payload.
    --@return nil No return value.
    local events = http.sse_parser(function(event_name, data)
        seen = data
        if stream_error then return end
        local ok, err = pcall(adapter.feed, state, event_name, data, emit)
        if ok then stream_error = err else stream_error = "Invalid model event: " .. tostring(err) end
        if stream_error and json.decode(data) == nil then damaged = data end
    end)
    local mode, prefix, opening, chunks = nil, "", "", {}
    local bom = "\239\187\191"
    -- Some compatible services ignore stream=true. Classify the first payload without a second request.
    --@param bytes string Next successful HTTP body fragment.
    --@return nil No return value.
    --@effect Buffers only a split signature, the beginning or a non-streaming response. SSE is consumed immediately.
    local function feed(bytes)
        if stream_error then return end
        if not mode then
            bytes, prefix = prefix .. bytes, ""
            if #bytes < 3 and bytes == bom:sub(1, #bytes) then prefix = bytes return end
            if bytes:sub(1, 3) == bom then bytes = bytes:sub(4) end
            local first = bytes:match("^%s*(%S)")
            if not first then return end
            mode = first == "{" and "json" or first == "<" and "page" or "sse"
        end
        if mode == "json" then chunks[#chunks + 1] = bytes return end
        if not seen and #opening < 16384 then opening = opening .. bytes:sub(1, 16384) end
        if mode == "sse" then events(bytes) end
    end
    local response, err, partial = http.request({
        url = request.url,
        method = "POST",
        headers = request.headers,
        body = request.body,
        proxy = model.proxy,
        timeout_ms = model.timeout_ms,
        max_bytes = hooks.max_bytes or 32 * 1024 * 1024,
        keep = true,
        on_start = hooks.on_start,
        on_data = feed,
    })
    -- A connection that broke after the last event took nothing away from the reply.
    if not response and partial and partial.lost and partial.status == 200 and state.done and not stream_error then
        response = partial
    end
    if not response then
        if err == "cancelled" then return nil, "cancelled" end
        local status = partial and partial.status or 0
        if status ~= 0 and status ~= 200 then
            return nil, string.format("HTTP %d: %s", status, diagnostic(model, adapter.error_message(partial.body) or err)),
                retry_delay(partial), M.failure_kind(status)
        end
        -- Nothing of an unfinished reply is kept or run, so a broken connection may always be tried again.
        return nil, diagnostic(model, err), partial and (partial.unsent or partial.lost) and 0 or nil, "network"
    end
    if response.status < 200 or response.status >= 300 then
        local target = response.status <= 308 and response.headers.location
        if target then return nil, t("reply_moved", response.status, diagnostic(model, (target:gsub("[?#].*$", "")))) end
        local message = reason(adapter, response.body)
        if strained(message) then
            return nil, string.format("HTTP %d: %s", response.status, diagnostic(model, message)), 0, "memory"
        end
        if response.status == 400 and (request.replayed or 0) > 0 and type(message) == "string"
            and (message:find("thinking", 1, true) or message:find("signature", 1, true))
            and not (hooks.cancelled and hooks.cancelled()) then
            -- Signed thinking is optional context. A service that no longer accepts it must not block the
            -- conversation: forget it and send the same decision once more. Nothing was generated yet.
            for _, item in ipairs(messages) do
                if type(item.continuation) == "table" then item.continuation, item.continuation_key = nil, nil end
            end
            return M.complete(model, system, messages, tools, hooks)
        end
        local turn = state.continuation_key
        if (response.status == 400 or response.status == 422) and (request.replayed or 0) > 0 and turn and turn:sub(1, 5) == "turn:"
            and not M.overflow("HTTP " .. response.status .. ": " .. tostring(message))
            and not (hooks.cancelled and hooks.cancelled()) then
            -- The reasoning may be a field this service does not know. Ask for the same decision without it, and go on
            -- that way when it helps. Nothing was generated yet.
            catalog.refuse(turn, true)
            local reply, reason, delay, kind = M.complete(model, system, messages, tools, hooks)
            if not reply then catalog.refuse(turn, false) end
            return reply, reason, delay, kind
        end
        if (response.status == 400 or response.status == 422) and not M.overflow("HTTP " .. response.status .. ": " .. tostring(message))
            and not (hooks.cancelled and hooks.cancelled()) then
            -- Services differ in the optional fields they accept and change their minds over the years. Go on without the
            -- one named in the refusal when that helps. Nothing was generated yet.
            local part, value = catalog.complaint(model, request.optional or {}, response.body)
            if part then
                catalog.drop(model, part, value)
                local reply, reason, delay, kind = M.complete(model, system, messages, tools, hooks)
                if not reply then catalog.drop(model, part, nil) end
                return reply, reason, delay, kind
            end
        end
        if response.status == 400 or response.status == 413 or response.status == 415 or response.status == 422 then
            local has_image = false
            for _, item in ipairs(messages) do
                if item.images then has_image = true break end
            end
            if has_image then
                local detail = type(message) == "string" and util.trim(message) or ""
                if detail == "" then
                    return nil, t("image_rejected", response.status)
                end
                local lower = detail:lower()
                if lower:find("image", 1, true) or lower:find("vision", 1, true) or
                    lower:find("multimodal", 1, true) or lower:find("media", 1, true) or
                    lower:find("content_type", 1, true) or response.status == 413 or response.status == 415 then
                    return nil, t("image_rejected", response.status) .. " (" .. diagnostic(model, detail) .. ")"
                end
            end
        end
        if garbled(response.body, response.status) then
            return nil, string.format("HTTP %d: %s", response.status, diagnostic(model, message)), 0, "reply"
        end
        return nil, string.format("HTTP %d: %s", response.status, diagnostic(model, message)), retry_delay(response), M.failure_kind(response.status)
    end
    if mode == "json" then
        local ok, issue = pcall(adapter.single, state, table.concat(chunks), emit)
        if ok then stream_error = issue else stream_error = "Invalid model response." end
        if stream_error then
            -- A server in between may report its own failure with a status of success.
            local body = table.concat(chunks)
            if json.decode(body) == nil then damaged = body end
            local said = reason(adapter, body)
            if said ~= body then stream_error = said end
        end
    elseif mode == "sse" and not stream_error then
        -- Some services leave out the end of their last event. What is no whole event was cut off on the way.
        events("\n\n")
        if stream_error and json.decode(seen) == nil then
            return nil, "Model stream ended before the reply was complete.", 0, "network"
        end
    end
    if not seen and stray(opening) then return nil, diagnostic(model, t("reply_page", gist(opening))) end
    -- Bytes were lost or mixed up on the way. Nothing of the reply is kept, so the same request may be sent again.
    if damaged then return nil, diagnostic(model, t("reply_damaged", tostring(stream_error), gist(damaged:sub(1, 4096)))), 0, "reply" end
    if stream_error then
        local again = garbled(stream_error, 200) and "reply" or strained(stream_error) and "memory"
            or overloaded(stream_error) and "service" or unfamiliar(stream_error) and "strange"
        return nil, diagnostic(model, stream_error), again and 0 or nil, again or "service"
    end
    if hooks.require_finish and (not state.stop_reason or not state.done) then return nil, "Incomplete review.", 0, "network" end
    local reply, reason, again = adapter.finish(state)
    if not reply then return nil, diagnostic(model, reason), again and 0 or nil, again end
    if #reply.tool_calls == 0 and not reply.text:find("%S") and not reply.dropped then
        if reply.stop_reason == "max_tokens" then return nil, "The output limit was reached before any answer.", nil, "limit" end
        -- Some models occasionally stop after thinking. The same request usually gets an answer the next time.
        return nil, "The model returned an empty reply.", 0, "reply"
    end
    for _, key in ipairs({"input", "output", "cached"}) do
        reply.usage[key] = util.token_count(reply.usage[key])
    end
    return reply
end

return M
