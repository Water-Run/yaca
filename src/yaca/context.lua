--[[
Author: WaterRun
Date: 2026-12-12
File: context.lua
Description: Versioned YacaContext XML. Original messages form the durable facts. The model view stores a summary and references to the retained messages. Older terminal documents are read as import sources only.
]]

local xml = require("yaca.xml")
local history = require("yaca.agent.history")
local parameters = require("yaca.agent.parameters")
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
    assert(root.name == "YacaContext" and (version == M.VERSION or version == "0.1.0"), "unsupported Context schema")
    local hdr = child(root, "Header")
    local title = child(hdr, "Title", true)
    local state = child(hdr, "State", true)
    local name = child(hdr, "Name").value
    local generation = count(root.attrs.generation)
    assert(generation > 0 and name ~= "", "invalid Context header")
    return { name = name, title = title and title.value or name, generation = generation,
        created = seconds(child(hdr, "CreatedAt").value), updated = seconds(child(hdr, "UpdatedAt").value),
        imported = version == "0.1.0", state = state and state.value }
end

-- Parse only the bounded header portion of a Context for the conversation list.
--@param head string Prefix up to and including the Header closing tag.
--@return table Common metadata plus the schema import flag.
--@error Raises for a truncated or malformed header.
function M.header(head)
    local stop = assert(head:find("</Header>", 1, true), "missing Context header")
    return metadata(xml.parse(head:sub(1, stop - 1) .. "</Header></YacaContext>"))
end

-- Encode one complete message and its tool relationships as explicit XML fields.
--@param message table User, assistant or tool message.
--@param seq integer One-based position in the full transcript.
--@return string Message element, with no connection credentials or reusable permission grants.
--@error Propagates XML conversion errors.
local function message_xml(message, seq)
    local delivery = message.delivery and (' delivery="' .. message.delivery .. '"') or ""
    local out = { string.format('    <Message seq="%d" role="%s"%s>', seq, message.role, delivery),
        leaf("Content", message.content or "") }
    for _, call in ipairs(message.tool_calls or {}) do
        out[#out + 1] = "<Call>" .. leaf("Id", call.id) .. leaf("Name", call.name)
            .. parameters.write(call.arguments) .. (call.signature and leaf("Signature", call.signature) or "") .. "</Call>"
    end
    if message.role == "tool" then
        out[#out + 1] = leaf("CallId", message.tool_call_id) .. leaf("Tool", message.name or "")
            .. leaf("Failed", message.is_error and "true" or "false")
    end
    return table.concat(out) .. "</Message>"
end

-- Serialize a complete generation, storing a compact view as references rather than duplicating facts.
--@param session table In-memory conversation.
--@param name string Filename stem of the target context.
--@param generation integer Next generation number.
--@param updated integer UTC seconds for the new generation.
--@return string UTF-8 XML with Windows line endings.
--@error Raises for malformed messages, detached model-view entries or excessive document size.
function M.encode(session, name, generation, updated)
    local facts, view = session.facts or session.messages, session.messages
    local last = facts[#facts]
    local status = last and last.role == "assistant" and "done" or "paused"
    local time_format = "!%Y-%m-%dT%H:%M:%SZ"
    local out = { '<?xml version="1.0" encoding="UTF-8"?>',
        string.format('<YacaContext schemaVersion="%s" generation="%d">', M.VERSION, generation),
        "  <Header>" .. leaf("Name", name) .. leaf("Title", session.title or "")
           .. leaf("CreatedAt", os.date(time_format, session.created))
           .. leaf("UpdatedAt", os.date(time_format, updated)) .. leaf("State", status) .. "</Header>",
        string.format('  <Session input="%d" output="%d"%s/>', session.usage.input, session.usage.output,
            session.last_input and (' lastInput="' .. session.last_input .. '"') or ""),
        "  <Facts>" }
    local indices = {}
    for seq, message in ipairs(facts) do
        assert(message.role == "assistant" or message.role == "tool" or message.role == "user", "invalid role")
        if session.facts then indices[message] = seq end
        out[#out + 1] = message_xml(message, seq)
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
    if role == "tool" then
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
            calls[#calls + 1] = { id = child(node, "Id").value, name = child(node, "Name").value,
                arguments = parameters.read(child(node, "Arguments")), signature = signature and signature.value }
            message.tool_calls = calls
        elseif node.name ~= "Content" then
            assert(role == "tool" and (node.name == "CallId" or node.name == "Tool" or node.name == "Failed"),
                "unknown message field")
        end
    end
    return message
end

-- Import the main text and tool evidence from a 0.1.0 terminal event stream.
--@param events table Sequence of parsed legacy Event elements.
--@return table Dialogue for review and continuation in a new file.
--@error Rejects unordered events, duplicate fields and missing message bodies.
local function terminal(events)
    local messages, purposes, tools = {}, {}, {}
    for seq, event in ipairs(events) do
        assert(event.name == "Event" and count(event.attrs.seq) == seq, "invalid terminal event sequence")
        local fields, kind = {}, event.attrs.type
        for _, field in ipairs(event.children) do
            local key = field.attrs.name
            assert(field.name == "Field" and key and fields[key] == nil, "invalid terminal field")
            fields[key] = field.value
        end
        if kind == "model_request" then
            purposes[fields.requestId] = fields.purpose
        elseif kind == "user_message" and fields.source ~= "ask" then
            messages[#messages + 1] = { role = "user", content = assert(fields.text, "missing user text") }
        elseif kind == "model_message" and fields.role == "assistant" and fields.status == "complete"
            and purposes[fields.requestId] == "main" then
            messages[#messages + 1] = { role = "assistant", content = assert(fields.body, "missing reply") }
        elseif kind == "tool_call" then
            tools[fields.toolCallId] = fields.name
        elseif kind == "tool_result" and tools[fields.toolCallId] then
            -- Legacy calls have different capabilities and identifiers. Preserve their evidence as inert text.
            messages[#messages + 1] = { role = "assistant",
                content = "[" .. tools[fields.toolCallId] .. "]\n" .. assert(fields.body, "missing tool result") }
        end
    end
    assert(#messages > 0, "no readable terminal messages")
    return messages
end

-- Read a stored conversation, separating full facts from any compressed model view.
--@param bytes string|table Complete UTF-8 XML or a streamed document root.
--@return table Conversation without a workspace or permanent identifier.
--@error Rejects malformed data and mismatched history rather than silently discarding it.
function M.decode(bytes)
    local root = type(bytes) == "table" and bytes or xml.parse(bytes)
    local session = metadata(root)
    local options = child(root, "Session").attrs
    local facts, view = child(root, "Facts").children, child(root, "ModelView").children
    session.usage = { input = 0, output = 0 }
    if session.imported then
        session.messages = terminal(facts)
        return session
    end
    session.usage = { input = count(options.input), output = count(options.output) }
    if options.lastInput then session.last_input = count(options.lastInput) end
    local messages = {}
    for index, item in ipairs(facts) do messages[index] = message_from(item, index) end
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
