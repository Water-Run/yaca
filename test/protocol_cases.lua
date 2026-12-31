--[[
Author: WaterRun
Date: 2027-01-01
File: protocol_cases.lua
Description: Exercise provider completion boundaries and error handling with deterministic response bytes. No secrets, files or external services are used.
]]

local test, equal = ...
local http = require("yaca.http")
local model = require("yaca.model")
local json = require("yaca.json")
local native = require("yaca.native")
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

-- An event that lost bytes on the way must not end a task with a parser message.
--@param none Uses one damaged event for each protocol and one damaged reply without a stream.
--@return nil No return value.
--@error Rejects a final failure, or a message without an explanation and the received text.
test("a damaged reply may be asked for again", function()
    for _, item in ipairs({ { "openai", 'data: {"choices":[{"index":0,"delta":{"content" "Hello"}}]}\n\ndata: [DONE]\n\n' },
        { "openai", 'data: {"choices":[{"index":0,"delta":{"content":"a"}}]}\n\ndata: {"choices":[{"ind\n\ndata: [DONE]\n\n' },
        { "openai", '{"choices":[{"index":0,"message":{"role":"assistant","content":"Hel' },
        { "anthropic", 'event: message_start\ndata: {"type":"message_start","message":{"role" "assistant"}}\n\n' } }) do
        local reply, why, delay, kind = complete(item[1], item[2])
        assert(reply == nil and kind == "reply" and delay == 0, tostring(why) .. " " .. tostring(kind))
        assert(why:find("damaged", 1, true) and why:find("byte", 1, true) and why:find('Received: {"', 1, true), why)
    end
end)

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

-- Ask again when the model wrote a tool call that the service cannot read, but not when the request is at fault.
--@param none Uses errors as services report them, inside a stream or with a status.
--@return nil No return value.
--@error Rejects a task that ends because of one bad reply, or a refused request that is sent again.
test("tool call that the service cannot read", function()
    for text, expected in pairs({
        ["Model output contains an unrecoverable tool call. Previously delivered tool calls must not be executed again on retry."] = "reply",
        ["Failed to parse input at pos 66: <tool_call>"] = "reply",
        ["Invalid function call arguments"] = "reply",
        ["The server is overloaded"] = "service",
        ["[METAL] Command buffer execution failed: Discarded (victim of GPU error/recovery) (00000005:kIOGPUCommandBufferCallbackErrorInnocentVictim)."] = "service",
        ["CUDA error: an illegal memory access was encountered"] = "service",
        ["Worker 3 went away"] = "strange",
        ["This model does not support tools"] = false,
        ["账户余额不足"] = false,
        ["Insufficient balance"] = false,
    }) do
        local reply, err, delay, kind = complete("openai", 'data: {"error":{"message":' .. json.encode(text) .. '}}\n\n')
        assert(not reply and err:find(text:sub(1, 20), 1, true), err)
        equal(delay and kind or false, expected)
    end
    for reason, expected in pairs({ error = "service", ["function_call_filter: MALFORMED_FUNCTION_CALL"] = "reply", content_filter = false }) do
        local reply, _, delay, kind = complete("openai", 'data: {"choices":[{"delta":{"content":"a"},"finish_reason":"' .. reason .. '"}]}\n\ndata: [DONE]\n\n')
        assert(not reply)
        equal(delay and kind or false, expected)
    end
    local _, _, delay, kind = complete("openai", '{"error":{"message":"Failed to call a function.","code":"tool_use_failed","failed_generation":"<x>"}}', 400)
    equal(delay and kind, "reply")
    _, _, delay = complete("openai", '{"error":{"message":"Invalid parameter: a tool message must follow tool_calls"}}', 400)
    equal(delay, nil)
    local _, err = complete("openai", 'data: {"error":{"message":"This model has a maximum context length of 32768 tokens"}}\n\n')
    equal(model.overflow(err), 32768)
end)

-- Say what came back when the address does not lead to a model service.
--@param none Plays pages, redirections and errors in other forms.
--@return nil No return value.
--@error Rejects markup in a message, a repeated request and a stream mistaken for a page.
test("answers that are no model replies", function()
    local t = require("yaca.i18n").t
    local fixed, answer, count = http.request, nil, 0
    -- Give the prepared answer, a successful one in two pieces.
    --@param request table Adapter request.
    --@return table HTTP response.
    --@effect Counts the request.
    http.request = function(request)
        count = count + 1
        local body = answer.body
        if answer.status == 200 then
            request.on_data(body:sub(1, 5))
            request.on_data(body:sub(6))
            body = ""
        end
        return { status = answer.status, headers = answer.headers or {}, body = body }
    end
    -- Ask once and return the failure.
    --@param status integer HTTP status.
    --@param body string Response body.
    --@param headers table|nil Response headers.
    --@return string Failure.
    --@return integer|nil Wait before another attempt.
    --@return string|nil Kind of the failure.
    --@error Raises when a reply was made of it or more than one request was sent.
    local function ask(status, body, headers)
        answer, count = { status = status, body = body, headers = headers }, 0
        local reply, why, delay, kind = model.complete({ name = "m", endpoint = "http://127.0.0.1:1/page", api_key = marker,
            protocol = "openai", max_tokens = 0 }, "fixture", { { role = "user", content = "q" } }, nil, {})
        assert(not reply and count == 1, why)
        return why, delay, kind
    end
    -- Go through the answers.
    --@param none Uses the enclosing server.
    --@return nil No return value.
    --@error Raises at the first wrong message.
    local function cases()
        local page = "<!DOCTYPE html>\r\n<html><head><script>data: 1;\n</script><title>\r\n %s </title></head><body><p>x</p></body></html>"
        local why, delay = ask(200, page:format("上网认证 &amp; 登录"))
        assert(why == t("reply_page", "上网认证 & 登录") and not delay, why)
        -- Computers with a Cyrillic or Greek code page take such a title for their own letters.
        if (require("yaca.text").decode("\201\207\205\248\200\207\214\164")) == "上网认证" then
            equal((ask(200, page:format("\201\207\205\248\200\207\214\164"))), t("reply_page", "上网认证"))
        end
        equal((ask(200, "<html><body><h1>It works!</h1></body></html>")), t("reply_page", "It works!"))
        equal((ask(200, "Ollama is running")), t("reply_page", "Ollama is running"))
        -- A stream that ends early is one, also before its first event.
        for _, body in ipairs({ ": waiting\n\n", 'data: {"choices":[', "event: ping\n" }) do
            local early, wait, kind = ask(200, body)
            assert(not early:find(t("reply_page", ""):sub(1, 20), 1, true) and wait and kind, early)
        end
        equal((ask(302, "", { location = "https://login.example/portal?user=1&token=2" })), t("reply_moved", 302, "https://login.example/portal"))
        why, delay = ask(502, "<html><head><title>502 Bad Gateway</title></head><body><center>nginx</center></body></html>")
        assert(why == "HTTP 502: 502 Bad Gateway" and delay == 0, why)
        -- Servers in front of a service have their own numbers for one that does not answer. Its pause may also be a date.
        for _, status in ipairs({ 500, 502, 503, 504, 520, 521, 522, 523, 524, 529, 530, 599 }) do
            local kind
            why, delay, kind = ask(status, "")
            equal(delay, 0, status)
            equal(kind, (status == 500 or status == 529 or status == 599) and "service" or "gateway", status)
        end
        for _, status in ipairs({ 400, 401, 403, 404, 501, 505 }) do equal(select(2, ask(status, "")), nil, status) end
        for value, wait in pairs({ ["7"] = 7, ["300"] = 300, ["0"] = 0, ["1.5"] = 2, ["Wed, 21 Oct 2026 07:28:00 GMT"] = 0, soon = 0 }) do
            equal(select(2, ask(429, "", { ["retry-after"] = value })), wait, value)
        end
        equal(select(2, ask(429, "", { ["retry-after"] = "86400" })), nil)
        -- Too many tokens in a minute is no request that is too long.
        equal(model.overflow("HTTP 429: Too many tokens, please wait before trying again."), nil)
        equal(model.overflow("HTTP 429: Rate limit reached: context size 200000 exceeded per minute"), nil)
        equal(model.overflow("Too many tokens, please wait before trying again."), nil)
        equal((ask(404, '{"detail":"Not Found"}')), "HTTP 404: Not Found")
        -- A service on a computer without free memory refuses for a while. That is neither a wrong nor a too long request.
        local guard = "prefill memory guard rejected this prompt. Free system memory or reduce context length."
        for _, status in ipairs({ 400, 413, 500 }) do
            local text, wait, kind = ask(status, '{"error":{"message":"' .. guard .. '"}}')
            equal(text, "HTTP " .. status .. ": " .. guard)
            equal(wait, 0, status)
            equal(kind, "memory", status)
            equal(model.overflow(text), nil)
        end
        -- The user reads what happened first and the original message after it.
        local failure = require("yaca.failure")
        for text, key in pairs({ ["HTTP 400: " .. guard] = "fail_memory", ["HTTP 400: no"] = "fail_refused",
            ["HTTP 401: x"] = "check_auth", ["HTTP 402: x"] = "fail_balance", ["HTTP 503: x"] = "fail_service",
            ["cannot connect (socket error 10061)"] = "fail_refusal", ["cannot connect (socket error 10060)"] = "fail_timeout",
            ["cannot connect (socket error 10051)"] = "fail_network", ["timed out waiting for the server"] = "fail_timeout",
            ["connection closed before the response ended"] = "fail_broken",
            ["write failed (Windows error 5): x"] = "fail_access",
            ["replace failed (Windows error 5): x (the file is marked read-only)"] = "fail_readonly", ["write failed (Windows error 32): x"] = "fail_locked",
            ["write failed (Windows error 112): x"] = "fail_full", ["open failed (Windows error 53): x"] = "fail_gone",
            ["open failed (Windows error 2): x"] = "fail_missing",
            ["[METAL] Command buffer execution failed: Discarded"] = "fail_gpu", ["CUDA error: out of memory"] = "fail_memory",
            ["config.ini changed. Reopen yaca before saving settings."] = "fail_changed" }) do
            equal(failure.cause(text), t(key), text)
            equal(failure.explain(text, "\n"), t(key) .. "\n" .. t("fail_detail", text), text)
        end
        equal(failure.cause("open failed (Windows error 1326): x"), nil)
        equal(failure.explain("Something else."), "Something else.")
        equal((ask(403, '{"code":1,"msg":"账号已停用"}')), "HTTP 403: 账号已停用")
        equal((ask(401, "")), "HTTP 401: " .. t("reply_silent"))
        equal((ask(400, '{"unknown":true}')), 'HTTP 400: {"unknown":true}')
        equal((ask(200, '{"code":500,"msg":"404 NOT_FOUND","success":false}')), "404 NOT_FOUND")
    end
    local ok, why = pcall(cases)
    http.request = fixed
    assert(ok, why)
end)

-- Go on without an optional field that a service refuses, and let every other refusal through unchanged.
--@param none Plays services that check their requests.
--@return nil No return value.
--@error Rejects a connection that is lost over one field, a field dropped for no reason or a refusal that is not remembered.
test("optional fields that a service refuses", function()
    local fixed, bodies, checks = http.request, {}, nil
    local good = { openai = '{"choices":[{"message":{"role":"assistant","content":"A"},"finish_reason":"stop"}]}',
        anthropic = '{"type":"message","role":"assistant","content":[{"type":"text","text":"A"}],"stop_reason":"end_turn"}' }
    local options
    -- Refuse a request with the first complaint that applies, or answer it.
    --@param request table Adapter request.
    --@return table HTTP response.
    --@effect Extends the list of request bodies.
    http.request = function(request)
        bodies[#bodies + 1] = json.decode(request.body)
        for _, check in ipairs(checks) do
            if request.body:find(check[1], 1, true) then return { status = check[3] or 400, headers = {}, body = check[2] } end
        end
        request.on_data(good[options.protocol])
        return { status = 200, headers = {}, body = "" }
    end
    local tools = { { name = "list", description = "List", parameters = json.object({ type = "object" }) } }
    -- Send one question and count the requests it takes.
    --@param rules table Pairs of a text in the request and the complaint about it.
    --@param changes table Settings of the connection.
    --@return table|nil Reply.
    --@return string|nil Failure.
    --@return integer Number of requests.
    --@effect Selects the rules for the played service.
    local function ask(rules, changes)
        checks, options = rules, { name = "m", endpoint = "http://127.0.0.1:1/" .. #bodies, api_key = marker, protocol = "openai", max_tokens = 0 }
        for key, value in pairs(changes) do options[key] = value end
        local before = #bodies
        local reply, why = model.complete(options, "fixture", { { role = "user", content = "q" } }, tools, {})
        return reply, why, #bodies - before
    end
    -- Go through the complaints of real services.
    --@param none Uses the enclosing service.
    --@return nil No return value.
    --@error Raises at the first wrong request.
    local function cases()
        local usage = { '"stream_options"', '{"error":{"message":"Unrecognized request argument supplied: stream_options"}}' }
        local reply, why, count = ask({ usage }, { endpoint = "http://127.0.0.1:1/old" })
        assert(reply and count == 2 and not bodies[#bodies].stream_options, why)
        -- The next request to the same service knows it already, another service is asked in full.
        reply, why, count = ask({ usage }, { endpoint = "http://127.0.0.1:1/old" })
        assert(reply and count == 1 and not bodies[#bodies].stream_options, why)
        assert(ask({}, {}) and bodies[#bodies].stream_options.include_usage)
        -- One name of the token limit gives way to the other, and the number stays.
        reply, why, count = ask({ usage, { '"max_tokens"', [[{"error":{"message":"Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead."}}]] } }, { max_tokens = 900 })
        assert(reply and count == 3 and bodies[#bodies].max_completion_tokens == 900 and not bodies[#bodies].max_tokens, why)
        -- A level that is too high becomes a common one first, and goes when no level is known.
        local levels = { effort = "xhigh", effort_levels = "low,medium,high,xhigh" }
        reply, why, count = ask({ { '"xhigh"', '{"detail":[{"loc":["body","reasoning_effort"],"msg":"Input should be low, medium or high"}]}', 422 } }, levels)
        assert(reply and count == 2 and bodies[#bodies].reasoning_effort == "high", why)
        reply, why, count = ask({ { '"reasoning_effort"', '{"error":{"message":"This model does not support reasoning effort."}}' } }, levels)
        assert(reply and count == 3 and not bodies[#bodies].reasoning_effort, why)
        -- The other protocol: thinking, levels, cache marks and a limit that the program chose itself.
        local claude = { protocol = "anthropic", name = "claude-opus-9", effort = "max", endpoint = "https://api.anthropic.com/v1/messages" }
        reply, why, count = ask({ { '"adaptive"', '{"error":{"message":"thinking.type: Input should be x"}}' },
            { '"effort"', '{"error":{"message":"output_config: Extra inputs are not permitted"}}' },
            { '"cache_control"', '{"error":{"message":"system.0.cache_control: Extra inputs are not permitted"}}' },
            { '"max_tokens":64000', '{"error":{"message":"max_tokens: 64000 > 32000, which is the maximum allowed number of output tokens"}}' } }, claude)
        local last = bodies[#bodies]
        assert(reply and last.max_tokens == 32000 and not last.thinking and not last.output_config
            and not json.encode(last):find("cache_control", 1, true), why)
        equal(count, 6)
        -- Anything else is reported as it is, after one request. A complaint that never ends does not end the attempts later.
        for _, text in ipairs({ "model not found", "maximum context length is 8192 tokens, reduce max_tokens", "Invalid tool schema" }) do
            reply, why, count = ask({ { '"messages"', json.encode({ error = { message = text } }) } }, { max_tokens = 50 })
            assert(not reply and count == 1 and why:find(text:sub(1, 12), 1, true), why)
        end
        reply, why, count = ask({ { '"messages"', '{"error":{"message":"stream_options, max_tokens"}}' } }, { max_tokens = 50, endpoint = "http://127.0.0.1:1/bad" })
        assert(not reply and why:find("stream_options", 1, true) and count <= 4, why)
        assert(ask({}, { max_tokens = 50, endpoint = "http://127.0.0.1:1/bad" }) and bodies[#bodies].stream_options and bodies[#bodies].max_tokens == 50)
    end
    local ok, why = pcall(cases)
    http.request = fixed
    assert(ok, why)
end)

-- A reason to stop that no protocol knows yet must not cost the user a complete reply.
--@param none Uses synthetic replies.
--@return nil No return value.
--@error Rejects a lost reply, or a withheld or shortened one that counts as complete.
test("reasons to stop that are not known yet", function()
    for reason, expected in pairs({ finished_by_plan = "end", MAX_OUTPUT_TOKENS = "max_tokens", sensitive = false, network_error = "service" }) do
        for protocol, text in pairs({ openai = '{"choices":[{"message":{"role":"assistant","content":"A"},"finish_reason":"%s"}]}',
            anthropic = '{"type":"message","role":"assistant","content":[{"type":"text","text":"A"}],"stop_reason":"%s"}' }) do
            local reply, err, delay, kind = complete(protocol, text:format(reason))
            if expected == "end" or expected == "max_tokens" then assert(reply and reply.text == "A" and reply.stop_reason == expected, err)
            else assert(not reply and (delay and kind or false) == expected, tostring(err) .. tostring(kind)) end
        end
    end
    local calls = '{"type":"message","role":"assistant","content":[{"type":"tool_use","id":"a","name":"list","input":{}}],"stop_reason":"schema_enforcement_failed"}'
    local reply, _, delay, kind = complete("anthropic", calls)
    assert(not reply and delay == 0 and kind == "reply")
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

-- Compatible services close a correct reply in several ways. Accept the known ones without accepting a damaged one.
--@param none Uses one synthetic list call or text reply for each dialect.
--@return nil No return value.
--@error Rejects a discarded complete reply, a merged parallel call or a call from a stream with a lost fragment.
test("compatible stream dialects", function()
    -- Wrap one choice object in a stream record.
    --@param choice string JSON choice.
    --@return string Complete SSE record.
    local function record(choice) return 'data: {"choices":[' .. choice .. ']}\n\n' end
    -- Describe one streamed tool call part.
    --@param index string JSON index field with its trailing comma, or an empty string.
    --@param id string Call identifier.
    --@param name string Function name.
    --@return string JSON choice carrying the part.
    local function part(index, id, name)
        return '{"delta":{"tool_calls":[{' .. index .. '"id":"' .. id .. '","function":{"name":"' .. name
            .. '","arguments":"{}"}}]}}'
    end
    local done, text = "data: [DONE]\n\n", record('{"delta":{"content":"hi"}}')
    local stop = record('{"delta":{},"finish_reason":"stop"}')
    for label, bytes in pairs({
        trailing = text .. stop .. record('{"delta":{"content":""},"finish_reason":null}') .. done,
        repeated = text .. stop .. stop .. done,
        eos = text .. record('{"delta":{},"finish_reason":"eos"}') .. done,
    }) do
        local reply, why = complete("openai", bytes)
        equal(assert(reply, label .. ": " .. tostring(why)).text, "hi")
        equal(reply.stop_reason, "end")
    end
    local finish = record('{"delta":{},"finish_reason":"tool_calls"}') .. done
    equal(#assert(complete("openai", record(part('"index":0,', "a", "list")) .. stop .. done)).tool_calls, 1)
    for _, index in ipairs({ "", '"index":0,' }) do
        local calls = assert(complete("openai", record(part(index, "a", "list")) .. record(part(index, "b", "read")) .. finish)).tool_calls
        assert(#calls == 2 and calls[1].id == "a" and calls[2].id == "b" and calls[2].name == "read")
    end
    assert(not complete("openai", text .. stop .. text .. done), "text after the end")
    assert(not complete("openai", record(part('"index":0,', "a", "list")) .. done), "no reason")
    assert(not complete("openai", record(part('"index":0,', "a", "list")) .. record(part('"index":2,', "c", "list")) .. finish), "gap")
    assert(not complete("openai", record(part('"index":0,', "a", "list")) .. record(part('"index":1,', "b", "list"))
        .. record(part('"index":1,', "c", "list")) .. finish), "changed id")
end)

-- Build a stream holding signed thinking, text and one tool call.
--@param signature string Opaque value issued by the service.
--@param id string Tool call identifier.
--@return string Complete Messages stream.
local function thoughtful(signature, id)
    local rows = {
        { type = "content_block_start", index = 0, content_block = { type = "thinking", thinking = "", signature = "" } },
        { type = "content_block_delta", index = 0, delta = { type = "thinking_delta", thinking = "plan" } },
        { type = "content_block_delta", index = 0, delta = { type = "signature_delta", signature = signature } },
        { type = "content_block_stop", index = 0 },
        { type = "content_block_start", index = 1, content_block = { type = "text", text = "" } },
        { type = "content_block_delta", index = 1, delta = { type = "text_delta", text = "Looking." } },
        { type = "content_block_stop", index = 1 },
        { type = "content_block_start", index = 2, content_block = { type = "tool_use", id = id, name = "list", input = json.object() } },
        { type = "content_block_delta", index = 2, delta = { type = "input_json_delta", partial_json = '{"path":"."}' } },
        { type = "content_block_stop", index = 2 },
        { type = "message_delta", delta = { stop_reason = "tool_use" } }, { type = "message_stop" },
    }
    for i, row in ipairs(rows) do rows[i] = "data: " .. json.encode(row) .. "\n\n" end
    return table.concat(rows)
end

-- Drive one tool conversation through the Messages adapter and inspect what it sends.
--@param none Uses a synthetic service that records every body.
--@return nil No return value.
--@error Rejects lost reasoning, reasoning returned to another scope, a missing cache mark or a stuck conversation.
test("signed thinking and cached prefix", function()
    local history, compact = require("yaca.agent.history"), require("yaca.agent.compact")
    local fixed, bodies, refuse = http.request, {}, nil
    -- Record the body and answer with the configured stream, or refuse replayed thinking once.
    --@param options table Adapter request.
    --@return table HTTP response.
    --@effect Extends the list of request bodies.
    http.request = function(options)
        bodies[#bodies + 1] = json.decode(options.body)
        if refuse and options.body:find('"signature"', 1, true) then
            return { status = 400, headers = {}, body = refuse }
        end
        return fixed(options)
    end
    local options = { name = "claude-opus-5-5", endpoint = "https://api.anthropic.com/v1/messages", api_key = marker,
        protocol = "anthropic", max_tokens = 0, effort = "high" }
    local definitions = { { name = "list", description = "List", parameters = json.object({ type = "object" }) } }
    local messages = { { role = "user", content = "look" } }
    -- Request one decision and store it with a result for each call.
    --@param signature string Signature of the simulated thinking.
    --@param system string|nil Instructions, the usual fixture when omitted.
    --@return table Decoded body of the last request.
    --@effect Extends the conversation.
    local function step(signature, system)
        body, status, stride = thoughtful(signature, "id-" .. signature), 200, 4096
        local reply = assert(model.complete(options, system or "fixture", messages, definitions, {}))
        for _, result in ipairs(assert(history.append(messages, reply))) do result.content = "ok" end
        return bodies[#bodies]
    end
    -- Walk through the conversation while the recording transport is installed.
    --@param none Uses the captured conversation and options.
    --@return nil No return value.
    --@effect Extends the conversation and the list of bodies.
    --@error Raises on the first unexpected request, after which the transport is restored.
    local ok, why = pcall(function()
        local first = step("one")
        equal(first.max_tokens, 64000)
        equal(first.thinking.type, "adaptive")
        equal(first.output_config.effort, "high")
        equal(first.system[1].cache_control.type, "ephemeral")
        equal(first.messages[1].content[1].cache_control.type, "ephemeral")
        local second = step("two")
        local kept = second.messages[2].content
        equal(#kept, 3)
        assert(kept[1].type == "thinking" and kept[1].thinking == "plan" and kept[1].signature == "one")
        assert(kept[2].text == "Looking." and kept[3].type == "tool_use" and kept[3].input.path == ".")
        assert(not kept[3].cache_control and second.messages[3].content[1].cache_control)
        equal(#step("three").messages[4].content, 3)
        -- New instructions invalidate every older block. Those written afterwards return again.
        equal(#step("four", "changed").messages[6].content, 2)
        local fifth = step("five", "changed")
        assert(#fifth.messages[6].content == 2 and #fifth.messages[8].content == 3)
        -- A reply under the first instructions cannot bring back blocks from before the change.
        equal(#step("six").messages[4].content, 2)
        -- A service that refuses the blocks gets the same decision without them, once.
        refuse = '{"type":"error","error":{"message":"messages.11.content.0: Invalid `signature` in `thinking` block."}}'
        local count = #bodies
        step("seven")
        equal(#bodies, count + 2)
        for _, item in ipairs(bodies[#bodies].messages) do
            for _, block in ipairs(item.content) do assert(block.type ~= "thinking") end
        end
        refuse = nil
        local size = compact.estimate(messages)
        messages[#messages - 1].continuation = nil
        assert(compact.estimate(messages) <= size)
        options.name, options.effort = "claude-haiku-4-5", "high"
        local old = step("eight")
        assert(not old.thinking and not old.output_config and old.max_tokens == 64000)
        options.name, options.effort = "claude-sonnet-4-20250514", "default"
        equal(step("nine").max_tokens, 8192)
        -- A private request without tools carries neither thinking nor a cache mark.
        body = '{"type":"message","role":"assistant","content":[{"type":"text","text":"A"}],"stop_reason":"end_turn"}'
        messages[#messages + 1] = { role = "assistant", content = " \n" }
        messages[#messages + 1] = { role = "user", content = "next" }
        assert(model.complete(options, "fixture", messages, {}, {}))
        local plain = bodies[#bodies]
        equal(plain.system, "fixture")
        assert(not json.encode(plain):find("cache_control", 1, true) and not json.encode(plain):find('"signature"', 1, true))
        equal(plain.messages[#plain.messages - 1].content[1].text, "(no reply)")
    end)
    http.request = fixed
    assert(ok, why)
end)

-- Hold one request to a bounded number of pictures while the conversation keeps all of them.
--@param none Uses synthetic pictures and builds requests without sending them.
--@return nil No return value.
--@error Rejects unbounded pictures, a silent gap, reasoning that no longer matches, or a side services refuse.
test("pictures carried by one request", function()
    local images, history = require("yaca.images"), require("yaca.agent.history")
    local compact, attachments = require("yaca.agent.compact"), require("yaca.ui.attachments")
    local pixel = native.base64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=", true)
    -- Give the sample picture other dimensions.
    --@param width integer Width in pixels.
    --@param height integer Height in pixels.
    --@return string PNG bytes with a changed header.
    local function sized(width, height)
        return pixel:sub(1, 16) .. string.pack(">I4I4", width, height) .. pixel:sub(25)
    end
    local list
    for _ = 1, 4 do list = assert(images.add(list, sized(3840, 2160))) end
    local options = { name = "claude-opus-5-6", endpoint = "https://api.anthropic.com/v1/messages", api_key = marker,
        protocol = "anthropic", max_tokens = 0, effort = "high" }
    local definitions = { { name = "list", description = "List", parameters = json.object({ type = "object" }) } }
    local messages = {}
    -- Build the next request for one adapter and count its blocks.
    --@param name string Adapter module name.
    --@return integer Pictures in the request.
    --@return integer Notes standing in for older pictures.
    --@return table Unsent request.
    local function count(name)
        local request = require("yaca.providers." .. name).build(options, "fixture", messages, definitions)
        local _, pictures = request.body:gsub('"type":"image[_url]*"', "")
        local _, notes = request.body:gsub("earlier picture%(s%) no longer included", "")
        return pictures, notes, request
    end
    -- Ask with four pictures and store a signed reply for that request.
    --@param none Uses the captured conversation.
    --@return nil No return value.
    --@effect Extends the conversation by one round.
    local function round()
        messages[#messages + 1] = { role = "user", content = "look", images = list }
        local _, _, request = count("anthropic")
        messages[#messages + 1] = { role = "assistant", content = "seen", continuation_key = request.continuation_key,
            continuation = { blocks = json.array({ { type = "thinking", thinking = "", signature = "s" },
                { type = "text", text = "seen" } }), size = 1 } }
    end
    for _ = 1, 5 do round() end
    messages[#messages + 1] = { role = "user", content = "next" }
    local pictures, notes, request = count("anthropic")
    assert(pictures == 20 and notes == 0 and request.replayed == 5, pictures)
    table.remove(messages)
    local full = compact.estimate(messages)
    round()
    messages[#messages + 1] = { role = "user", content = "next" }
    pictures, notes, request = count("anthropic")
    -- The sixth set displaces the first, so only the reply written afterwards still matches its signature.
    assert(pictures == 20 and notes == 1 and request.replayed == 1, pictures .. " " .. notes .. " " .. request.replayed)
    pictures, notes = count("openai")
    assert(pictures == 20 and notes == 1, pictures)
    assert(compact.estimate(messages) - full < 200, "hidden pictures still count")
    equal(#messages[1].images, 4)
    -- Large pictures reach the size limit first, and the newest message always keeps its own.
    local large = assert(images.parse(pixel .. ("x"):rep(images.bytes - #pixel)))
    equal(images.window({ { images = { large, large } }, { images = { large, large } } }), 0)
    equal(images.window({ { images = { large } }, { images = { large, large } }, { images = { large, large } } }), 2)
    equal(images.window({}), 0)
    -- A new picture respects the side limit of the services. A stored one from before still opens.
    local view = { chat_tab = { chat = { agent = { guides = {}, queue = {} } } } }
    assert(attachments.prepare(view, sized(8000, 100)))
    local refused, reason = attachments.prepare(view, sized(8001, 100))
    assert(not refused and reason == "image_large", reason)
    assert(images.add(nil, sized(8192, 100)))
end)

-- A model behind a compatible service sees its own reasoning again while it works on one request of the user.
--@param none Uses a synthetic service that records every body and can refuse the field.
--@return nil No return value.
--@error Rejects reasoning that is lost, sent under another name, kept for the next request, given to another connection
-- or sent again after a refusal.
test("reasoning of the running turn", function()
    local history, compact = require("yaca.agent.history"), require("yaca.agent.compact")
    local catalog = require("yaca.providers.catalog")
    local fixed, bodies, refuse, field = http.request, {}, nil, "reasoning_content"
    -- Record the body and answer with one call after some reasoning, or refuse the returned reasoning.
    --@param options table Adapter request.
    --@return table HTTP response.
    --@effect Extends the list of request bodies.
    http.request = function(options)
        bodies[#bodies + 1] = json.decode(options.body)
        if refuse and options.body:find('"thought ', 1, true) then return { status = refuse, headers = {}, body = '{"error":"no"}' } end
        return fixed(options)
    end
    local options = { name = "local", endpoint = "http://127.0.0.1:8080/v1/chat/completions", api_key = marker, protocol = "openai", max_tokens = 0,
        effort = "default" }
    local definitions = { { name = "list", description = "List", parameters = json.object({ type = "object" }) } }
    local messages, serial = { { role = "user", content = "look" } }, 0
    -- Request one decision, store it with a result and list the reasoning that went along.
    --@param key string|nil Field to read, reasoning_content when omitted.
    --@return string Reasoning of every assistant message of the last request, separated by commas, - for none.
    --@effect Extends the conversation.
    local function step(key)
        serial = serial + 1
        local id = "c" .. serial
        body = "data: " .. json.encode({ choices = { { delta = { [field] = "thought " .. id } } } }) .. "\n\ndata: "
            .. json.encode({ choices = { { delta = { tool_calls = { { index = 0, id = id, ["function"] = { name = "list", arguments = "{}" } } } },
                finish_reason = "tool_calls" } } }) .. "\n\ndata: [DONE]\n\n"
        status, stride = 200, 4096
        local reply = assert(model.complete(options, "fixture", messages, definitions, {}))
        for _, result in ipairs(assert(history.append(messages, reply))) do result.content = "ok" end
        local seen = {}
        for _, item in ipairs(bodies[#bodies].messages) do
            if item.role == "assistant" then seen[#seen + 1] = item[key or "reasoning_content"] or "-" end
        end
        return table.concat(seen, ",")
    end
    -- Walk through the conversation while the recording transport is installed.
    --@param none Uses the captured conversation and options.
    --@return nil No return value.
    --@effect Extends the conversation and the list of bodies.
    --@error Raises on the first unexpected request, after which the transport is restored.
    local ok, why = pcall(function()
        equal(step(), "")
        equal(step(), "thought c1")
        equal(step(), "thought c1,thought c2")
        -- The next message of the user ends the use of what was thought before.
        messages[#messages + 1] = { role = "user", content = "next" }
        equal(step(), "-,-,-")
        equal(step(), "-,-,-,thought c4")
        -- Another credential must not receive it.
        options.api_key = "other"
        equal(step(), "-,-,-,-,-")
        options.api_key = marker
        equal(step(), "-,-,-,thought c4,thought c5,-")
        -- What has become too much is given up from the start, the newest always stays.
        equal(history.hold(messages, 1000), 30, "reasoning of the earlier turn")
        assert(history.hold(messages, 1000) == 0 and history.hold(messages, 20) > 0)
        equal(step(), "-,-,-,-,-,-,thought c7")
        assert(history.hold(messages, 0) > 0)
        equal(step(), "-,-,-,-,-,-,-,thought c8")
        -- Services that call the field differently get it back under their own name.
        options.name, field, messages = "renamed", "reasoning", { { role = "user", content = "look" } }
        equal(step("reasoning"), "")
        equal(step("reasoning"), "thought c10")
        equal(step(), "-,-")
        -- A strict service refuses the unknown field. The same decision is asked for without it, then and later.
        for index, code in ipairs({ 400, 422 }) do
            options.name, field, messages = "strict" .. index, "reasoning_content", { { role = "user", content = "look" } }
            refuse = code
            equal(step(), "")
            local count = #bodies
            equal(step(), "-")
            equal(#bodies, count + 2)
            equal(step(), "-,-")
            equal(#bodies, count + 3)
        end
        refuse = nil
        -- A reply without text or call is followed by the reason to go on and the end of what was thought.
        options.name = "silent"
        local key = assert(catalog.turn_key(options))
        messages = { { role = "user", content = "look" }, { role = "assistant", content = " ", continuation = "call it" , continuation_key = key } }
        equal(step(), "-")
        local list = bodies[#bodies].messages
        equal(list[3].content, "(no reply)")
        assert(list[4].role == "user" and list[4].content:find(history.EMPTY, 1, true) and list[4].content:find("<thinking>\ncall it\n", 1, true))
        messages = { { role = "user", content = "look" }, { role = "assistant", content = "", continuation = ("想"):rep(20000),
            continuation_key = key } }
        step()
        list = bodies[#bodies].messages
        assert(#list[4].content < 25000 and utf8.len(list[4].content) and list[4].content:find("[...]想", 1, true))
        -- Another connection learns only that the reply was empty.
        options.api_key = "other"
        step()
        assert(not bodies[#bodies].messages[4].content:find("想", 1, true))
        options.api_key = marker
        -- Thinking that broke off is no answer, even when the server passes it on as one. A complete text stays.
        local long, list_end = ("I read the file first. "):rep(12), "\n- one\n- two files"
        for text, kept in pairs({ [long .. "Then I look at the\n"] = "", [("先读文件。"):rep(20) .. "再看一下配"] = "", [long] = long,
            [("改好了。"):rep(30)] = ("改好了。"):rep(30), ["42"] = "42", ["C:\\work"] = "C:\\work", [long .. list_end] = long .. list_end,
            [long .. "\n2. two files"] = long .. "\n2. two files" }) do
            local state = require("yaca.providers.openai").new_state()
            state.keep_continuation, state.continuation_key = true, key
            state.text, state.continuation, state.stop_reason, state.done = { text }, { "\n" .. text }, "stop", true
            equal(require("yaca.providers.openai").finish(state).text, kept, text)
            state.continuation = { "Something else" }
            equal(require("yaca.providers.openai").finish(state).text, text)
        end
        -- The official services keep their own rules.
        for _, index in ipairs({ 1, 3, 6 }) do
            local row = catalog.defaults(index)
            row.effort = "default"
            equal(catalog.turn_key(row), nil, catalog.rows[index].title)
        end
        for _, message in ipairs(messages) do assert(not message.continuation or #message.continuation > 0) end
        assert(compact.estimate(messages) > 0)
    end)
    http.request = fixed
    assert(ok, why)
end)

-- Tell the model why its turn goes on in both protocols. A request that ends with a reply is refused by many services.
--@param none Builds requests without contacting a service.
--@return nil No return value.
--@error Rejects a request that ends with a message of the assistant or lacks the reason to go on.
test("reasons to go on in every protocol", function()
    local history = require("yaca.agent.history")
    for protocol, adapter in pairs(model.PROTOCOLS) do
        for name, reply in pairs({ CONTINUE = { content = "half", truncated = true }, UNFINISHED = { content = "Next:" }, EMPTY = { content = "" } }) do
            reply.role = "assistant"
            local request = adapter.build({ name = "test", endpoint = "http://127.0.0.1:1/mock", protocol = protocol, max_tokens = 0 }, "fixture",
                { { role = "user", content = "look" }, reply }, {})
            local list = json.decode(request.body).messages
            local last = list[#list]
            equal(last.role, "user", protocol .. " " .. name)
            assert(json.encode(last):find(json.encode(history[name]):sub(2, -2), 1, true), protocol .. " " .. name)
        end
    end
    -- Signed thinking alone is not a message. The replies before it keep theirs.
    local options = { name = "claude-opus-5-6", endpoint = "https://api.anthropic.com/v1/messages", api_key = "k", protocol = "anthropic", max_tokens = 0 }
    local adapter, definitions = model.PROTOCOLS.anthropic, { { name = "list", description = "List", parameters = json.object({ type = "object" }) } }
    local scope = adapter.build(options, "fixture", { { role = "user", content = "look" } }, definitions).continuation_key
    -- Make signed blocks as a reply keeps them.
    --@param name string Text of the thinking.
    --@return table Continuation of a reply.
    local function signed(name) return { blocks = json.array({ { type = "thinking", thinking = name, signature = "s" } }) } end
    local first = signed("one")
    first.blocks[2] = { type = "tool_use", id = "a", name = "list", input = json.object() }
    local request = adapter.build(options, "fixture", { { role = "user", content = "look" },
        { role = "assistant", content = "", tool_calls = { { id = "a", name = "list", arguments = "{}" } }, continuation = first, continuation_key = scope },
        { role = "tool", tool_call_id = "a", content = "ok" },
        { role = "assistant", content = "", continuation = signed("two"), continuation_key = scope } }, definitions)
    local list = json.decode(request.body).messages
    assert(scope and request.replayed == 1 and list[2].content[1].type == "thinking")
    equal(list[4].content[1].text, "(no reply)")
    equal(list[5].role, "user")
end)

-- Give short private requests room to reason and count what follows the last reported input.
--@param none Uses connection rows without contacting a service.
--@return nil No return value.
--@error Rejects a level the service does not offer, an output limit consumed by reasoning or a late compaction.
test("private request effort and pending input", function()
    local catalog, compact, btw = require("yaca.providers.catalog"), require("yaca.agent.compact"), require("yaca.agent.btw")
    for index, level in pairs({ [1] = "off", [2] = "off", [3] = "low", [4] = "low", [5] = "low", [7] = "low", [8] = "low",
        [9] = "default", [10] = "low", [12] = "default" }) do
        equal(catalog.light_effort(catalog.defaults(index)), level, catalog.rows[index].title)
    end
    local own = { protocol = "openai", endpoint = "http://127.0.0.1:8080/v1/chat/completions", model = "local", effort = "default" }
    equal(catalog.light_effort(own), "default")
    own.effort = "high"
    equal(catalog.light_effort(own), "low")
    local original, seen = model.complete, nil
    -- Capture the options of a side question without sending it.
    --@param options table Request options.
    --@return table Synthetic answer.
    --@effect Stores the options.
    model.complete = function(options)
        seen = options
        return { text = "answer", tool_calls = {}, stop_reason = "end", usage = {} }
    end
    local settings = catalog.defaults(4)
    settings.api_key, settings.proxy, settings.timeout, settings.context_window = marker, "", 10, 128000
    -- Accept the streamed text and the final answer.
    --@param none Arguments are ignored.
    --@return nil No return value.
    local function ignore() end
    local ok, why = pcall(btw.ask, {}, settings, {}, "", "question", ignore, ignore)
    assert(ok and why, why)
    -- A side question may answer as fully as the main chat. Reasoning counts toward the same limit.
    equal(seen.max_tokens, settings.max_tokens or 0)
    equal(seen.effort, "low")
    settings.protocol, settings.max_tokens = "anthropic", 32000
    assert(btw.ask({}, settings, {}, "", "question", ignore, ignore))
    equal(seen.max_tokens, 32000)
    settings.context_window = 4096
    assert(btw.ask({}, settings, {}, "", "question", ignore, ignore))
    assert(seen.max_tokens > 1024 and seen.max_tokens < 4096, seen.max_tokens)
    model.complete = original
    -- The answer being asked about is quoted whole, and older turns still find room.
    local long = "HEAD" .. ("x"):rep(12000) .. "TAIL"
    local quoted = btw.excerpt({ { role = "user", content = "OLDER" }, { role = "assistant", content = long } }, "", btw.CONTEXT)
    assert(quoted:find(long, 1, true) and quoted:find("OLDER", 1, true))
    local session = { last_input = 700, messages = { { role = "user", content = "a" }, { role = "assistant", content = "b" },
        { role = "user", content = "c" }, { role = "assistant", content = "", tool_calls = { { id = "x", name = "read", arguments = "{}" } } },
        { role = "tool", tool_call_id = "x", name = "read", content = ("x"):rep(900) } } }
    assert(not compact.needed({ last_input = 700, messages = { table.unpack(session.messages, 1, 3) } }, 1200, 0))
    assert(compact.needed(session, 1200, 0), "a result after the last request was not counted")
end)

-- Send a changing conversation again and again and compare each body with one made for fresh copies of its messages.
--@param none Uses both protocols, kept reasoning and a reply that was cut off.
--@return nil No return value.
--@error Rejects a remembered message that no longer matches the conversation.
test("remembered messages match the conversation", function()
    local catalog = require("yaca.providers.catalog")
    local definitions = { { name = "read", description = "Read", parameters = { type = "object" } } }
    -- Copy a value together with everything in it.
    --@param value any Plain value.
    --@return any Copy without a shared table.
    local function fresh(value)
        if type(value) ~= "table" then return value end
        local out = {}
        for key, item in pairs(value) do out[key] = fresh(item) end
        return out
    end
    local page = "File: a.txt  (UTF-8, CRLF)\n"
    for line = 1, 40 do page = page .. ("%6d  text \"%d\"\n"):format(line, line) end
    for _, options in ipairs({
        { name = "deepseek-flash", endpoint = "https://api.deepseek.com/chat/completions", effort = "high", protocol = "openai" },
        { name = "test", endpoint = "http://127.0.0.1:1/mock", protocol = "anthropic" },
    }) do
        local adapter, last, scope = model.PROTOCOLS[options.protocol], nil, nil
        local messages = { { role = "user", content = "第一问" },
            { role = "assistant", content = "", tool_calls = { { id = "a", name = "read", arguments = '{"path":"a.txt"}' },
                { id = "b", name = "list", arguments = "{}" } } },
            { role = "tool", tool_call_id = "a", name = "read", content = page },
            { role = "tool", tool_call_id = "b", name = "list", content = "" },
            { role = "assistant", content = "half", truncated = true } }
        for step = 1, 11 do
            if step == 2 then messages[4].content = "b.txt" end
            if step == 3 then messages[3].content = page .. "[end of file, 40 lines]" end
            if step == 4 then messages[2].tool_calls[1].arguments = '{"path":"b.txt"}' end
            if step == 5 then messages[2].tool_calls[2].id, messages[4].tool_call_id = "c", "c" end
            if step == 6 then messages[6] = { role = "user", content = "next" } end
            if step == 7 then messages[1].content = "changed" end
            if step == 8 and options.protocol == "openai" then
                messages[2].continuation, messages[2].continuation_key = "thought", assert(catalog.continuation_key(options))
            elseif step == 8 then
                messages[2].continuation_key = scope
                messages[2].continuation = { size = 9, blocks = { { type = "thinking", thinking = "thought", signature = "s" },
                    { type = "tool_use", id = "a", name = "read", input = { path = "b.txt" } },
                    { type = "tool_use", id = "c", name = "list", input = json.object({}) } } }
            end
            if step == 9 then table.remove(messages, 5) end
            if step == 10 then messages[6] = { role = "assistant", content = "I check the file:" } end
            if step == 11 then
                -- The model sees why its turn goes on, as a message between its two replies.
                assert(last:find("I check the file:", 1, true) and last:find("looks unfinished", 1, true))
                messages[7] = { role = "assistant", content = "", tool_calls = { { id = "d", name = "read", arguments = "{}" } } }
                messages[8] = { role = "tool", tool_call_id = "d", name = "read", content = "" }
            end
            local request = adapter.build(options, "fixture", messages, definitions)
            equal(request.body, adapter.build(options, "fixture", fresh(messages), definitions).body, "body of step " .. step)
            assert(request.body ~= last, "step " .. step .. " changed nothing")
            if step >= 8 then assert(request.body:find('"thought"', 1, true)) end
            if step == 11 then assert(request.body:find("looks unfinished", 1, true)) end
            last, scope = request.body, request.continuation_key
        end
    end
end)

-- Make the wire form of a message once and again only after a change.
--@param none Uses a counting maker.
--@return nil No return value.
--@error Raises when a form is made needlessly or kept too long.
test("wire form is made once", function()
    local wire = require("yaca.providers.wire")
    local made = 0
    -- Count the forms.
    --@param message table Message to convert.
    --@param variant integer Requested form.
    --@return table List with one wire table.
    --@effect Advances the counter.
    local function make(message, variant)
        made = made + 1
        return { { text = message.content, form = variant } }
    end
    local message = { role = "assistant", content = "a" }
    local list = wire.form(message, 1, make)
    assert(wire.form(message, 1, make) == list and made == 1)
    equal(json.encode({ list[1] }), '[{"form":1,"text":"a"}]')
    equal(wire.form(message, 2, make)[1].form, 2)
    message.content = "b"
    equal(wire.form(message, 2, make)[1].text, "b")
    message.tool_calls = { { id = "x", name = "list", arguments = "{}" } }
    wire.form(message, 2, make)
    wire.form(message, 2, make)
    equal(made, 4)
    wire.forget({ message })
    wire.form(message, 2, make)
    equal(made, 5)
    message.images = {}
    wire.form(message, 2, make)
    wire.form(message, 2, make)
    equal(made, 7)
end)

http.request = transport
