--[[
Author: WaterRun
Date: 2026-12-15
File: context.lua
Description: Versioned YacaContext XML. Original messages form the durable facts. The model view stores a summary and references to the retained messages.
]]

local xml = require("yaca.xml")
local native = require("yaca.native")
local history = require("yaca.agent.history")
local parameters = require("yaca.agent.parameters")
local team = require("yaca.agent.team")
local M = { VERSION = "1.0.0" }
local leaf, child = xml.leaf, xml.child

-- Convert an ISO UTC timestamp to seconds without applying the machine's timezone twice.
--@param value string Timestamp from a Context header.
--@return integer Unix UTC seconds.
--@error Rejects malformed timestamps, impossible calendar dates and dates outside the supported range.
local function seconds(value)
    local y, m, d, h, minute, s = value:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)Z$")
    assert(y, "invalid Context time")
    y, m, d, h, minute, s = tonumber(y), tonumber(m), tonumber(d), tonumber(h), tonumber(minute), tonumber(s)
    assert(y >= 1970 and y <= 3000 and m >= 1 and m <= 12 and d >= 1 and d <= 31, "invalid Context date")
    local year = y - 1
    local days = year * 365 + year // 4 - year // 100 + year // 400 - 719162
    local months = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
    if y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0) then months[2] = 29 end
    for i = 1, m - 1 do days = days + months[i] end
    assert(d <= months[m] and h < 24 and minute < 60 and s < 60, "invalid Context time")
    return ((days + d - 1) * 24 + h) * 3600 + minute * 60 + s
end

-- Convert a nonnegative XML counter into a Lua integer.
--@param text string Decimal attribute.
--@return integer Exact count.
--@error Rejects negative, fractional, missing or out-of-range values.
local function count(text)
    return (assert(math.tointeger(tonumber((text or ""):match("^%d+$") or "")), "invalid Context number"))
end

-- Read the version and canonical header. Current workspace authority stays with the parent directory.
--@param root table Parsed document or header-only projection.
--@return table Common header fields and generation.
--@error Rejects unsupported versions and missing or invalid metadata.
local function metadata(root)
    local version = root.attrs.schemaVersion
    assert(root.name == "YacaContext" and version == M.VERSION, "unsupported Context schema")
    local hdr = child(root, "Header")
    local state = child(hdr, "State").value
    assert(state == "done" or state == "error" or state == "paused" or state == "stopped" or state == "truncated",
        "invalid Context state")
    local timing = child(hdr, "Timing", true)
    local reference = child(hdr, "Id").value
    assert(#reference == 16 and reference:match("^[0-9A-F]+$"), "invalid Context identifier")
    local name = child(hdr, "Name").value
    local generation = count(root.attrs.generation)
    assert(generation > 0 and name ~= "", "invalid Context header")
    return { name = name, title = name, generation = generation, hash = reference,
        created = seconds(child(hdr, "CreatedAt").value), updated = seconds(child(hdr, "UpdatedAt").value),
        elapsed = timing and count(timing.attrs.elapsed), finished = timing and timing.attrs.finished and seconds(timing.attrs.finished),
        state = state }
end

-- Parse only the bounded header portion of a Context for the conversation list.
--@param head string Prefix up to and including the Header closing tag.
--@return table Validated catalog metadata.
--@error Raises for a truncated or malformed header.
function M.header(head)
    local stop = assert(head:find("</Header>", 1, true), "missing Context header")
    return metadata(xml.parse(head:sub(1, stop - 1) .. "</Header></YacaContext>"))
end

local outcomes = { allow = true, deny = true, review_allow = true, review_deny = true }

-- Encode one complete message and its tool relationships as explicit XML fields.
--@param message table User, assistant or tool message.
--@param seq integer One-based position in the full transcript.
--@return string Message element, with no connection credentials or reusable permission grants.
--@error Propagates XML conversion errors.
local function message_xml(message, seq)
    local delivery = message.delivery and (' delivery="' .. message.delivery .. '"') or ""
    if message.role == "assistant" and message.truncated then delivery = ' truncated="true"' end
    if message.role == "tool" and outcomes[message.decision] then
        delivery = ' decision="' .. message.decision .. '"'
    end
    if message.at then delivery = delivery .. ' at="' .. os.date("!%Y-%m-%dT%H:%M:%SZ", message.at) .. '"' end
    if message.role == "tool" and message.elapsed then delivery = delivery .. string.format(' elapsed="%d"', message.elapsed) end
    -- Retain only the requested model identifier. Connection addresses and credentials stay out of XML.
    if message.role == "assistant" and message.model and #message.model <= 4096
        and utf8.len(message.model) and not message.model:find("%c") then
        local escaped = native.xml_text(message.model)
        if escaped then delivery = delivery .. ' model="' .. escaped .. '"' end
    end
    if message.role == "assistant" and message.metrics then
        for _, key in ipairs({ "ttft", "duration", "generation", "estimate", "input", "output", "cached" }) do
            local value = message.metrics[key]
            if value then delivery = delivery .. string.format(' %s="%d"', key, value) end
        end
    end
    local out = { string.format('    <Message seq="%d" role="%s"%s>', seq, message.role, delivery),
        leaf("Content", message.content or "") }
    for _, picture in ipairs(message.images or {}) do
        assert(message.role == "user", "only user messages may include images")
        out[#out + 1] = leaf("Image", picture.bytes)
    end
    for _, call in ipairs(message.tool_calls or {}) do
        out[#out + 1] = (call.manual and '<Call origin="user">' or "<Call>") .. leaf("Id", call.id) .. leaf("Name", call.name)
            .. parameters.write(call.arguments) .. (call.signature and leaf("Signature", call.signature) or "") .. "</Call>"
    end
    if message.role == "tool" then
        out[#out + 1] = leaf("CallId", message.tool_call_id) .. leaf("Tool", message.name or "")
            .. leaf("Failed", message.is_error and "true" or "false")
    end
    return table.concat(out) .. "</Message>"
end

-- Classify the last durable message in the original history, independently of any model summary.
--@param session table A complete in-memory generation with optional interruption information.
--@return string Shared status for the catalog, live application tool and XML header.
function M.status(session)
    local history = session.facts or session.messages
    local last = history[#history]
    if last and last.role == "assistant" then return last.truncated and "truncated" or "done" end
    if session.state == "error" or session.state == "stopped" then return session.state end
    return "paused"
end

-- Serialize a complete generation, storing a compact view as references rather than duplicating facts.
--@param session table In-memory conversation.
--@param name string Filename stem of the target context.
--@param generation integer Next generation number.
--@param updated integer UTC seconds for the new generation.
--@param progress function|nil Optional cooperative yield after each sufficiently large block of facts.
--@return string UTF-8 XML with Windows line endings.
--@error Raises for malformed messages, detached model-view entries or excessive document size.
--@effect Invokes progress only while no filesystem locks are held by the asynchronous caller.
function M.encode(session, name, generation, updated, progress)
    local facts, view = session.facts or session.messages, session.messages
    assert(session.hash and #session.hash == 16 and session.hash:match("^[0-9A-F]+$"), "invalid Context identifier")
    assert(history.restore(facts))
    if session.facts then assert(history.restore(view)) end
    local status = M.status(session)
    local time_format = "!%Y-%m-%dT%H:%M:%SZ"
    local timing = session.elapsed and string.format(' <Timing elapsed="%d"%s/>', session.elapsed,
        session.finished and (' finished="' .. os.date(time_format, session.finished) .. '"') or "") or ""
    local out = { '<?xml version="1.0" encoding="UTF-8"?>',
        string.format('<YacaContext schemaVersion="%s" generation="%d">', M.VERSION, generation),
        "  <Header>" .. leaf("Name", name) .. leaf("Id", session.hash)
           .. leaf("CreatedAt", os.date(time_format, session.created))
           .. leaf("UpdatedAt", os.date(time_format, updated)) .. leaf("State", status) .. timing .. "</Header>",
        string.format('  <Session input="%d" output="%d" effort="%s"%s/>', session.usage.input, session.usage.output,
            session.effort and session.effort:match("^[%w_%.%-]+$") or "default",
            session.last_input and (' lastInput="' .. session.last_input .. '"') or ""),
        "  <Facts>" }
    local indices = {}
    local fact_bytes, next_block = 0, 262144
    for seq, message in ipairs(facts) do
        assert(message.role == "assistant" or message.role == "tool" or message.role == "user", "invalid role")
        if session.facts then indices[message] = seq end
        local record = message_xml(message, seq)
        fact_bytes = fact_bytes + #record + 2
        assert(fact_bytes <= xml.LIMIT, "Context exceeds 32 MiB")
        out[#out + 1] = record
        if progress and fact_bytes >= next_block then
            next_block = fact_bytes + 262144
            progress()
        end
    end
    out[#out + 1] = "  </Facts>"
    if session.facts then
        assert(view[1].summary and view[2].role == "assistant", "missing summary")
        out[#out + 1] = "  <ModelView>" .. leaf("Summary", view[1].content) .. leaf("Reply", view[2].content)
        for i = 3, #view do
            out[#out + 1] = string.format('    <Ref seq="%d"/>', assert(indices[view[i]], "detached message"))
        end
        out[#out + 1] = "  </ModelView>"
    else
        out[#out + 1] = "  <ModelView/>"
    end
    if session.workers and #session.workers > 0 then
        out[#out + 1] = "  <Subagents>"
        for _, job in ipairs(session.workers) do
            local attributes = job.closed and ' closed="true"' or ""
            assert(team.valid(job.role), "invalid subagent role")
            if job.role and job.role ~= "general" then attributes = attributes .. ' role="' .. job.role .. '"' end
            if job.failure then
                assert(job.failure:match("^%d%d%d$"), "invalid subagent HTTP status")
                attributes = attributes .. ' http="' .. job.failure .. '"'
            end
            if job.usage then
                attributes = attributes .. (' input="%d" output="%d"'):format(
                    count(tostring(job.usage.input)), count(tostring(job.usage.output)))
            end
            if job.cap then
                assert(job.cap == "readonly" or job.cap == "standard" or job.cap == "user", "invalid subagent ceiling")
                attributes = attributes .. ' cap="' .. job.cap .. '"'
            end
            local parts = { "    <Child" .. attributes .. ">", leaf("Title", job.title), leaf("Task", job.task),
                leaf("State", job.state), leaf("Mode", job.mode), leaf("Requested", job.requested),
                leaf("Started", job.at), leaf("Finished", job.finished or 0), leaf("Steps", job.steps),
                leaf("Trace", job.trace), leaf("Answer", job.answer) }
            -- Intermediate turns contain only visible text. Never serialize a child tool call or its arguments.
            for _, entry in ipairs(job.dialogue or {}) do
                assert(entry.role == "user" or entry.role == "assistant", "invalid subagent speaker")
                parts[#parts + 1] = '<Turn role="' .. entry.role .. '" at="' .. count(tostring(entry.at)) .. '">'
                    .. leaf("Content", entry.content) .. "</Turn>"
            end
            local row = table.concat(parts) .. "</Child>"
            fact_bytes = fact_bytes + #row
            assert(fact_bytes <= xml.LIMIT, "Context exceeds 32 MiB")
            out[#out + 1] = row
        end
        out[#out + 1] = "  </Subagents>"
    end
    out[#out + 1] = "</YacaContext>\r\n"
    local bytes = table.concat(out, "\r\n")
    assert(#bytes <= xml.LIMIT, "Context exceeds 32 MiB")
    return bytes
end

-- Read one message and reconstruct typed tool calls without invoking tools.
--@param item table Message element.
--@param index integer Expected fact sequence.
--@return table Internal message.
--@error Raises on missing, malformed or inconsistent fields.
local function message_from(item, index)
    local role = item.attrs.role
    assert(item.name == "Message" and count(item.attrs.seq) == index, "invalid message sequence")
    assert(role == "user" or role == "assistant" or role == "tool", "invalid message role")
    local delivery = item.attrs.delivery
    assert(not delivery or (role == "user" and (delivery == "guide" or delivery == "insert" or delivery == "queue")),
        "invalid delivery mode")
    local message = { role = role, content = child(item, "Content").value, delivery = delivery }
    if item.attrs.at then message.at = seconds(item.attrs.at) end
    if role == "assistant" then message.model = item.attrs.model end
    if role == "assistant" and item.attrs.duration then
        message.metrics = {}
        for _, key in ipairs({ "ttft", "duration", "generation", "estimate", "input", "output", "cached" }) do
            if item.attrs[key] then message.metrics[key] = count(item.attrs[key]) end
        end
    end
    if role == "assistant" and item.attrs.truncated == "true" then message.truncated = true end
    if role == "tool" then
        if outcomes[item.attrs.decision] then message.decision = item.attrs.decision end
        if item.attrs.elapsed then message.elapsed = count(item.attrs.elapsed) end
        message.tool_call_id = child(item, "CallId").value
        message.name = child(item, "Tool").value
        local failed = child(item, "Failed").value
        assert(failed == "true" or failed == "false", "invalid tool status")
        if failed == "true" then message.is_error = true end
    end
    for _, node in ipairs(item.children) do
        if node.name == "Call" then
            assert(role == "assistant", "tool calls outside assistant reply")
            local calls = message.tool_calls or {}
            local signature = child(node, "Signature", true)
            assert(not node.attrs.origin or node.attrs.origin == "user", "invalid tool origin")
            calls[#calls + 1] = { id = child(node, "Id").value, name = child(node, "Name").value,
                manual = node.attrs.origin == "user" or nil,
                arguments = parameters.read(child(node, "Arguments")), signature = signature and signature.value }
            message.tool_calls = calls
        elseif node.name == "Image" then
            assert(role == "user" and #node.children == 0, "invalid image attachment")
            message.images = assert(require("yaca.images").add(message.images, node.value))
        elseif node.name ~= "Content" then
            assert(role == "tool" and (node.name == "CallId" or node.name == "Tool" or node.name == "Failed"),
                "unknown message field")
        end
    end
    return message
end

-- Read a stored conversation, separating full facts from any compressed model view.
--@param bytes string|table Complete UTF-8 XML or a streamed document root.
--@return table Conversation with its stable identifier. The directory provides its workspace.
--@error Rejects malformed data and mismatched history rather than silently discarding it.
function M.decode(bytes)
    local root = type(bytes) == "table" and bytes or xml.parse(bytes)
    local session = metadata(root)
    local archive = child(root, "Subagents", true)
    if archive then
        session.workers = {}
        for i, node in ipairs(archive.children) do
            assert(node.name == "Child", "invalid subagent record")
            local state = child(node, "State").value
            if state == "running" or state == "wait" then state = "interrupted" end
            assert(({ done = true, error = true, stopped = true, paused = true, interrupted = true })[state],
                "invalid subagent status")
            local finished = count(child(node, "Finished").value)
            local cap = node.attrs.cap
            local specialist = node.attrs.role or "general"
            assert(team.valid(specialist), "invalid subagent role")
            assert(not node.attrs.http or node.attrs.http:match("^%d%d%d$"), "invalid subagent HTTP status")
            assert((node.attrs.input == nil) == (node.attrs.output == nil), "incomplete subagent usage")
            assert(not cap or cap == "readonly" or cap == "standard" or cap == "user", "invalid subagent ceiling")
            local dialogue = {}
            for _, part in ipairs(node.children) do
                if part.name == "Turn" then
                    local role = part.attrs.role
                    assert(role == "user" or role == "assistant", "invalid subagent speaker")
                    dialogue[#dialogue + 1] = { role = role, content = child(part, "Content").value, at = count(part.attrs.at) }
                end
            end
            session.workers[i] = { title = child(node, "Title").value, task = child(node, "Task").value,
                role = specialist, failure = node.attrs.http,
                usage = { input = count(node.attrs.input or "0"), output = count(node.attrs.output or "0") },
                dialogue = dialogue, closed = node.attrs.closed == "true", cap = cap, number = i,
                state = state, mode = child(node, "Mode").value, requested = child(node, "Requested").value,
                at = count(child(node, "Started").value), finished = finished > 0 and finished or nil,
                steps = count(child(node, "Steps").value), trace = child(node, "Trace").value,
                answer = child(node, "Answer").value }
        end
    end
    local options = child(root, "Session").attrs
    session.effort = options.effort
    local facts, view = child(root, "Facts").children, child(root, "ModelView").children
    session.usage = { input = count(options.input), output = count(options.output) }
    if options.lastInput then session.last_input = count(options.lastInput) end
    local messages = {}
    for index, item in ipairs(facts) do
        messages[index] = message_from(item, index)
        if messages[index].metrics then session.metrics = messages[index].metrics end
    end
    session.messages = assert(history.restore(messages))
    if #view > 0 then
        assert(#view >= 3 and view[1].name == "Summary" and view[2].name == "Reply", "invalid model view")
        session.facts = session.messages
        local active = { { role = "user", content = view[1].value, summary = true },
            { role = "assistant", content = view[2].value } }
        local last = 0
        for i = 3, #view do
            local index = count(view[i].attrs.seq)
            assert(view[i].name == "Ref" and index > last and messages[index], "invalid model reference")
            active[#active + 1] = messages[index]
            last = index
        end
        assert(last == #messages and active[3].role == "user", "incomplete model view")
        session.messages = assert(history.restore(active))
    end
    return session
end

return M
