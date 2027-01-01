--[[
Author: WaterRun
Date: 2026-12-29
File: context.lua
Description: Versioned YacaContext XML. Original messages form the durable facts. The model view stores a summary and references to the retained messages.
]]

local xml = require("yaca.xml")
local images = require("yaca.images")
local tokens = require("yaca.util").token_count
local native = require("yaca.native")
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
    assert(root.name == "YacaContext" and version == M.VERSION, "unsupported Context schema")
    local hdr = child(root, "Header")
    local outcome = child(hdr, "State")
    local state = outcome.value
    assert(state == "done" or state == "error" or state == "paused" or state == "stopped" or state == "truncated",
        "invalid Context state")
    if state == "done" and outcome.attrs.evidence == "none" then state = "answered" end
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

-- Compare a message with the fields its earlier record was made from.
--@param message table Message about to be written.
--@param kept table Cached record. Measurements are replaced as a whole and never changed in place.
--@return boolean True when the record would come out the same.
local function unchanged(message, kept)
    return kept.content == (message.content or "") and kept.role == message.role and kept.at == message.at
        and kept.delivery == message.delivery and kept.truncated == message.truncated
        and kept.decision == message.decision and kept.elapsed == message.elapsed
        and kept.id == message.tool_call_id and kept.name == message.name and kept.failed == message.is_error
        and kept.model == message.model and kept.metrics == message.metrics
        and history.same_calls(message.tool_calls, kept.calls)
end

-- Encode one complete message and its tool relationships as explicit XML fields.
--@param message table User, assistant or tool message.
--@param seq integer One-based position in the full transcript.
--@param cache table|nil Records of earlier generations by sequence.
--@return string Message element, with no connection credentials or reusable permission grants.
--@return integer Number of XML elements in it.
--@effect Refreshes the optional cache. A record is reused only when every field it was made from is the same.
-- Messages with pictures always take the full validation path.
--@error Propagates XML conversion errors.
local function message_xml(message, seq, cache)
    local previous = cache and not message.images and cache[seq]
    if previous and unchanged(message, previous) then return previous.xml, previous.nodes end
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
            if key == "cached" or key == "input" or key == "output" then value = tokens(value) end
            if value then delivery = delivery .. string.format(' %s="%d"', key, value) end
        end
    end
    local content = message.content or ""
    local out = { string.format('    <Message seq="%d" role="%s"%s>', seq, message.role, delivery), leaf("Content", content) }
    if message.images then assert(images.check(message.images)) end
    for _, picture in ipairs(message.images or {}) do
        assert(message.role == "user", "only user messages may include images")
        out[#out + 1] = leaf("Image", picture.bytes)
    end
    for _, call in ipairs(message.tool_calls or {}) do
        out[#out + 1] = "<Call>" .. leaf("Id", call.id) .. leaf("Name", call.name)
            .. parameters.write(call.arguments) .. (call.signature and leaf("Signature", call.signature) or "") .. "</Call>"
    end
    if message.role == "tool" then
        out[#out + 1] = leaf("CallId", message.tool_call_id) .. leaf("Tool", message.name or "")
            .. leaf("Failed", message.is_error and "true" or "false")
    end
    out[#out + 1] = "</Message>"
    local record = table.concat(out)
    local _, nodes = native.xml_fits(record)
    if cache and not message.images then
        cache[seq] = { xml = record, nodes = nodes, content = content, role = message.role, at = message.at,
            delivery = message.delivery, truncated = message.truncated, decision = message.decision, elapsed = message.elapsed,
            id = message.tool_call_id, name = message.name, failed = message.is_error, model = message.model,
            metrics = message.metrics, calls = history.flat_calls(message.tool_calls) }
    end
    return record, nodes
end

-- Make the records of a conversation ahead of its next save.
--@param session table Conversation with a checkpoint_cache.
--@param progress function Called after every message. It may suspend the caller or end the work with an error.
--@return nil No return value.
--@effect Fills the cache. Records that were made before are only compared.
--@error Propagates XML conversion errors, which the save reports as well.
function M.prepare(session, progress)
    local cache = session.checkpoint_cache
    for seq, message in ipairs(session.facts or session.messages) do
        message_xml(message, seq, cache)
        progress()
    end
end

-- Classify the last durable message in the original history, independently of any model summary.
--@param session table A complete in-memory generation with optional interruption information.
--@return string Shared status. An answer without any successful tool result for this request is "answered".
function M.status(session)
    local history = session.facts or session.messages
    local last = history[#history]
    local replied = last and last.role == "assistant"
    if replied and last.truncated then return "truncated" end
    -- This also holds for a reply after which the model was asked to go on and the request did not succeed.
    if session.state == "error" or session.state == "stopped" then return session.state end
    if not replied or #(last.tool_calls or {}) == 0 and not (last.content or ""):find("%S") then return "paused" end
    for i = #history - 1, 1, -1 do
        local entry = history[i]
        if entry.role == "user" and entry.delivery ~= "guide" then break end
        if entry.role == "tool" and not entry.is_error then return "done" end
    end
    return "answered"
end

-- Serialize a complete generation, storing a compact view as references rather than duplicating facts.
--@param session table In-memory conversation.
--@param name string Filename stem of the target context.
--@param generation integer Next generation number.
--@param updated integer UTC seconds for the new generation.
--@param progress function|nil Optional cooperative yield after each sufficiently large block of facts.
--@param lines boolean|nil Leave complete lines separate for direct transfer into a worker buffer.
--@return string|table UTF-8 XML with Windows line endings or an ordered array to join with CRLF.
--@error Raises for malformed messages, detached model-view entries or excessive document size.
--@effect Invokes progress only while no filesystem locks are held by the asynchronous caller.
function M.encode(session, name, generation, updated, progress, lines)
    local facts, view = session.facts or session.messages, session.messages
    assert(session.hash and #session.hash == 16 and session.hash:match("^[0-9A-F]+$"), "invalid Context identifier")
    assert(history.restore(facts))
    if session.facts then assert(history.restore(view)) end
    local status = M.status(session)
    -- Keep the 1.0 terminal state readable by older clients while qualifying it for the catalog.
    local outcome = status == "answered" and '<State evidence="none">done</State>' or leaf("State", status)
    local time_format = "!%Y-%m-%dT%H:%M:%SZ"
    local timing = session.elapsed and string.format(' <Timing elapsed="%d"%s/>', session.elapsed,
        session.finished and (' finished="' .. os.date(time_format, session.finished) .. '"') or "") or ""
    local out = { '<?xml version="1.0" encoding="UTF-8"?>',
        string.format('<YacaContext schemaVersion="%s" generation="%d">', M.VERSION, generation),
        "  <Header>" .. leaf("Name", name) .. leaf("Id", session.hash)
           .. leaf("CreatedAt", os.date(time_format, session.created))
           .. leaf("UpdatedAt", os.date(time_format, updated)) .. outcome .. timing .. "</Header>",
        string.format('  <Session input="%d" output="%d" effort="%s"%s/>', session.usage.input, session.usage.output,
            session.effort and session.effort:match("^[%w_%.%-]+$") or "default",
            (session.last_input and (' lastInput="' .. session.last_input .. '"') or "")
            .. ((session.compactions or 0) > 0 and (' compactions="' .. session.compactions .. '"') or "")),
        "  <Facts>" }
    local tail = { "  </Facts>" }
    local _, nodes = native.xml_fits(out)
    local indices, cache = {}, session.checkpoint_cache
    local size, next_block = 0, 65536
    for _, line in ipairs(out) do size = size + #line + 2 end
    for seq, message in ipairs(facts) do
        assert(message.role == "assistant" or message.role == "tool" or message.role == "user", "invalid role")
        if session.facts then indices[message] = seq end
        local record, count = message_xml(message, seq, cache)
        size, nodes = size + #record + 2, nodes + count
        assert(size <= xml.LIMIT, "Context exceeds 32 MiB")
        out[#out + 1] = record
        if progress and (size >= next_block or seq % 16 == 0) then
            next_block = size + 65536
            progress()
        end
    end
    if cache then cache.size = size end
    if session.facts then
        assert(view[1].summary and view[2].role == "assistant", "missing summary")
        tail[2] = "  <ModelView>" .. leaf("Summary", view[1].content) .. leaf("Reply", view[2].content)
        for i = 3, #view do
            tail[#tail + 1] = string.format('    <Ref seq="%d"/>', assert(indices[view[i]], "detached message"))
            if progress and i % 512 == 0 then progress() end
        end
        tail[#tail + 1] = "  </ModelView>"
    else
        tail[2] = "  <ModelView/>"
    end
    tail[#tail + 1] = "</YacaContext>\r\n"
    for _, line in ipairs(tail) do size = size + #line + 2 end
    assert(size - 2 <= xml.LIMIT, "Context exceeds 32 MiB")
    local _, rest = native.xml_fits(tail)
    assert(nodes + rest <= native.xml_nodes, "Context exceeds the XML element limit")
    table.move(tail, 1, #tail, #out + 1, out)
    return lines and out or table.concat(out, "\r\n")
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
            if key == "cached" or key == "input" or key == "output" then
                -- Older builds could persist a service's negative cache count.
                message.metrics[key] = tokens(item.attrs[key])
            elseif item.attrs[key] then message.metrics[key] = count(item.attrs[key]) end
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
    local group = message
    for _, node in ipairs(item.children) do
        if node.name == "Call" then
            assert(role == "assistant", "tool calls outside assistant reply")
            assert(not next(node.attrs), "unexpected tool call attribute")
            local calls = message.tool_calls or {}
            local signature = child(node, "Signature", true)
            calls[#calls + 1] = { id = child(node, "Id").value, name = child(node, "Name").value,
                arguments = parameters.read(child(node, "Arguments")), signature = signature and signature.value }
            message.tool_calls = calls
        elseif node.name == "Image" then
            assert(role == "user" and #node.children == 0, "invalid image attachment")
            local list, reason = images.add(group.images, node.value)
            if reason == "image_limit" then
                -- Earlier drafts could combine several valid sets on Stop. Retain all
                -- original image bytes and place excess pictures in adjacent guidance.
                group = { role = "user", delivery = "guide", content = "", at = message.at }
                message.extra_images = message.extra_images or {}
                table.insert(message.extra_images, group)
                list, reason = images.add(nil, node.value)
            end
            group.images = assert(list, reason)
        elseif node.name ~= "Content" then
            assert(role == "tool" and (node.name == "CallId" or node.name == "Tool" or node.name == "Failed"),
                "unknown message field")
        end
    end
    return message
end

-- Read a stored conversation, separating full facts from any compressed model view.
--@param bytes string|table Complete UTF-8 XML or a streamed document root.
--@param progress function|nil Permit cancellation and UI dispatch between decoded batches.
--@return table Conversation with its stable identifier. The directory provides its workspace.
--@effect May yield while processing facts and model references.
--@error Rejects malformed data and mismatched history rather than silently discarding it.
function M.decode(bytes, progress)
    local root = type(bytes) == "table" and bytes or xml.parse(bytes)
    local session = metadata(root)
    local options = child(root, "Session").attrs
    session.effort = options.effort
    local facts, view = child(root, "Facts").children, child(root, "ModelView").children
    session.usage = { input = count(options.input), output = count(options.output) }
    if options.lastInput then session.last_input = count(options.lastInput) end
    -- Files written before the count was kept show at least the compaction that produced their summary.
    session.compactions = options.compactions and count(options.compactions) or #view > 0 and 1 or 0
    local messages, starts = {}, {}
    for index, item in ipairs(facts) do
        local message = message_from(item, index)
        starts[index] = #messages + 1
        messages[#messages + 1] = message
        if message.metrics then session.metrics = message.metrics end
        for _, extra in ipairs(message.extra_images or {}) do messages[#messages + 1] = extra end
        message.extra_images = nil
        if progress and (index % 128 == 0 or message.images) then progress() end
    end
    starts[#facts + 1] = #messages + 1
    session.messages = assert(history.restore(messages))
    if #view > 0 then
        assert(#view >= 3 and view[1].name == "Summary" and view[2].name == "Reply", "invalid model view")
        session.facts = session.messages
        local active = { { role = "user", content = view[1].value, summary = true },
            { role = "assistant", content = view[2].value } }
        local last = 0
        for i = 3, #view do
            local index = count(view[i].attrs.seq)
            assert(view[i].name == "Ref" and index > last and index <= #facts, "invalid model reference")
            for seq = starts[index], starts[index + 1] - 1 do active[#active + 1] = messages[seq] end
            last = index
            if progress and i % 512 == 0 then progress() end
        end
        assert(last == #facts and active[3].role == "user", "incomplete model view")
        session.messages = assert(history.restore(active))
    end
    return session
end

-- Read one record cut out of a file.
--@param record string Text from the opening to the closing tag of a message.
--@return table Message with all its fields.
--@return integer Its number in the file.
--@error Raises for a damaged record.
local function single(record)
    local node = xml.parse(record)
    local seq = count(node.attrs.seq)
    return message_from(node, seq), seq
end

-- Take the messages that are still complete out of a damaged conversation. Text inside a message is escaped, so the tags
-- of a message never appear in it.
--@param bytes string Contents of the file in any state.
--@return table Complete messages in their original order, each call with a result. Empty when there are none.
--@return table|nil Header of the file, nil when it is damaged as well.
function M.salvage(bytes)
    local known, header = pcall(M.header, bytes:sub(1, 65536))
    local messages, last, position = {}, 0, 1
    while true do
        local first = bytes:find('<Message seq="', position, true)
        local _, stop = bytes:find("</Message>", first or #bytes + 1, true)
        if not first or not stop then break end
        position = first + 1
        -- A record that was cut off ends at the closing tag of a later one, which the next round finds on its own.
        local cut = bytes:find('<Message seq="', position, true)
        if not cut or cut > stop then
            local sound, message, seq = pcall(single, bytes:sub(first, stop))
            if sound and seq > last then
                last, messages[#messages + 1] = seq, message
                for _, extra in ipairs(message.extra_images or {}) do messages[#messages + 1] = extra end
                message.extra_images = nil
            end
            position = stop + 1
        end
    end
    return history.mend(messages), known and header or nil
end

return M
