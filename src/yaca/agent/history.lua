--[[
Author: WaterRun
Date: 2026-12-26
File: history.lua
Description: Keeps each assistant tool batch paired with its results, including on disk during execution and after reopening an interrupted conversation.
]]

local M = {}

--@metatable pages Small model views indexed by the original read result.
--@field __mode string Weak keys release the cached text when its conversation is discarded.
local pages = setmetatable({}, { __mode = "k" })

-- Fold adjacent, byte-identical complete lines in a numbered read page. Keep both the path and footer.
--@param text string Original successful read result.
--@return string Shorter page with inclusive line ranges, or the unchanged text for any unfamiliar format.
local function fold_page(text)
    local header, body, footer = text:match("^(File: [^\n]+\n)(.+)(\n%[[^\n]+%])$")
    if not body or body:find("\n\n", 1, true) or body:find("\r", 1, true)
        or body:sub(1, 1) == "\n" or body:sub(-1) == "\n" then return text end
    local lines, first, last, previous = {}, nil, nil, nil
    -- Emit a finished run only once. Very short runs retain their original numbering.
    --@param none Uses the current range of complete rows.
    --@return nil No return value.
    --@effect Appends numbered rows or one equivalent range to the model view.
    local function flush()
        if not first then return end
        local count = last - first + 1
        if count >= 4 then
            lines[#lines + 1] = ("[lines %d-%d, %d identical]  %s"):format(first, last, count, previous)
        else
            for i = first, last do lines[#lines + 1] = ("%6d  %s"):format(i, previous) end
        end
    end
    for row in body:gmatch("[^\n]+") do
        local n, value = row:match("^ *(%d+)  (.*)$")
        local number = tonumber(n)
        if not number or number < 1 or number > 2147483647 or (last and number ~= last + 1)
            or row ~= ("%6d  %s"):format(number, value) then return text end
        if previous ~= value or value:sub(-6) == " [...]" then
            flush()
            first, previous = number, value
        end
        last = number
    end
    flush()
    local view = header .. table.concat(lines, "\n") .. footer
    return #view < #text and view or text
end

-- List the fields of tool calls for a later comparison.
--@param calls table|nil Tool calls of a message.
--@return table|nil Flat list of id, name, arguments and signature of each call, nil without calls.
function M.flat_calls(calls)
    if not calls or #calls == 0 then return nil end
    local flat = {}
    for _, call in ipairs(calls) do
        table.move({ call.id, call.name, call.arguments, call.signature or false }, 1, 4, #flat + 1, flat)
    end
    return flat
end

-- Compare the tool calls of a message with those listed earlier.
--@param calls table|nil Tool calls of the message.
--@param flat table|nil Result of flat_calls for the earlier state.
--@return boolean True when nothing about the calls has changed.
function M.same_calls(calls, flat)
    if not flat then return not calls or #calls == 0 end
    if not calls or #calls * 4 ~= #flat then return false end
    for index, call in ipairs(calls) do
        local at = index * 4
        if call.id ~= flat[at - 3] or call.name ~= flat[at - 2] or call.arguments ~= flat[at - 1]
            or (call.signature or false) ~= flat[at] then return false end
    end
    return true
end

-- Use one representation for model inputs, their token estimate and the summary transcript.
--@param message table A historical fact or an active model message.
--@return string Model-visible content. Stored facts and the local transcript keep every original row.
--@effect Memoizes large read pages without pinning an old chat or changing the saved message.
function M.model_text(message)
    local text = message.content or ""
    if message.role ~= "tool" or message.name ~= "read" or message.is_error or #text < 512 then return text end
    local page = pages[message]
    if not page or page.source ~= text then
        page = { source = text, view = fold_page(text) }
        pages[message] = page
    end
    return page.view
end

-- What the model is told after a reply that does not end its turn. Sent with the request, never saved.
M.CONTINUE = "[yaca] Your last reply reached the output limit and was cut off. Continue exactly where it stopped, "
    .. "without repeating what is already there. A tool call that was being written did not run: issue it again with less "
    .. "content, for example write the first part of a long file and add the rest with append=true."
M.UNFINISHED = "[yaca] Your turn ended without a tool call, but the task looks unfinished: your text announces a step that was "
    .. "not carried out, or the last program run failed and nothing has checked the change made since then. Go on now with "
    .. "real tool calls. If the task is finished, give the user the final answer. If you need something from the user, ask "
    .. "for it."

-- Find what the model is told between two of its replies, where no message from the user separates them.
--@param messages table Ordered model messages.
--@param index integer Position of the message to examine.
--@return string|nil Text that the wire form needs after this message, nil when the conversation goes on by itself.
function M.follow_up(messages, index)
    local message, following = messages[index], messages[index + 1]
    if message.role ~= "assistant" or #(message.tool_calls or {}) > 0 or following and following.role == "user" then return nil end
    return message.truncated and M.CONTINUE or M.UNFINISHED
end

local runs, changes = { exec = true, lua = true, powershell = true, pwsh = true }, { edit = true, write = true }

-- Recognize a reply that ends a task in the middle. Some models stop after a remark instead of making the next call, and
-- some services pass on a call that they could not read as plain text.
--@param messages table Model messages ending with a reply without tool calls.
--@return boolean True when the reply announces a step or ends with a call in words, or when a change after a failed run was
-- not checked by any call.
function M.unfinished(messages)
    local text = messages[#messages].content:gsub("[%s*_]+$", "")
    if text:sub(-1) == ":" or text:sub(-3) == "：" or text:sub(-12) == "</tool_call>" then return true end
    local changed = false
    for index = #messages - 1, 1, -1 do
        local message = messages[index]
        if message.role == "user" then return false end
        if message.role == "tool" then
            if changed and runs[message.name] then
                return message.is_error == true and message.decision ~= "deny" and message.decision ~= "review_deny"
            elseif changes[message.name] and not message.is_error then changed = true
            elseif not changed and message.name ~= "delete" then return false end
        end
    end
    return false
end

-- Validate the identity of every call before any part of this batch can run.
--@param calls table Ordered tool calls from a model reply or a saved assistant message.
--@return boolean|nil True for distinct nonempty ids and usable names and argument strings.
--@return string|nil Explanation of an ambiguous or malformed call.
local function validate(calls)
    -- Every save checks the whole history, where most replies hold a single call.
    local seen = #calls > 1 and {}
    for index, call in ipairs(calls) do
        if type(call) ~= "table" or type(call.id) ~= "string" or not call.id:find("%S")
            or type(call.name) ~= "string" or not call.name:find("%S") or type(call.arguments) ~= "string" then
            return nil, "invalid tool call " .. index
        end
        if seen then
            if seen[call.id] then return nil, "duplicate tool call id: " .. call.id end
            seen[call.id] = true
        end
    end
    return true
end

-- Give every call of a new reply its own id. Some compatible services number each call alike, others deliver one
-- call twice.
--@param reply table Completed model reply with an ordered tool_calls list.
--@return nil No return value.
--@effect Drops exact repetitions and renames other calls that share an id. Replies returned to their service from
-- original blocks stay unchanged, because the results must name the ids in those blocks.
function M.settle(reply)
    if type(reply.continuation) == "table" then return end
    local seen, kept = {}, {}
    for _, call in ipairs(reply.tool_calls) do
        local earlier = seen[call.id]
        if not earlier or earlier.name ~= call.name or earlier.arguments ~= call.arguments then
            local id, number = call.id, 2
            while seen[id] do id, number = call.id .. "_" .. number, number + 1 end
            call.id = id
            seen[id], kept[#kept + 1] = call, call
        end
    end
    reply.tool_calls = kept
end

-- Text of a reserved result, which also marks a call that is still running.
M.INTERRUPTED = "Interrupted before a result was saved. The action may have run. Check its effects before continuing."

-- Reserve a result for an action whose outcome was not recorded. Never assume it is safe to retry.
--@param call table Tool call with id and name.
--@return table Error result suitable for either model protocol.
local function interrupted(call)
    return {
        role = "tool", tool_call_id = call.id, name = call.name, is_error = true,
        content = M.INTERRUPTED,
    }
end

-- Append one assistant reply and reserve its result slots before dispatching any tools.
--@param messages table Session history to extend.
--@param reply table Completed model reply with text and an ordered tool_calls list.
--@return table|nil Result records in call order, or nil for an invalid batch.
--@return string|nil Error explaining why the whole batch was rejected.
--@effect On success extends messages; the caller replaces the reserved outcomes in place.
function M.append(messages, reply)
    local ok, err = validate(reply.tool_calls)
    if not ok then return nil, err end
    messages[#messages + 1] = { role = "assistant", content = reply.text, tool_calls = reply.tool_calls,
        at = reply.at, metrics = reply.metrics, model = reply.model,
        truncated = reply.stop_reason == "max_tokens" or nil,
        continuation = reply.continuation, continuation_key = reply.continuation_key }
    local results = {}
    for index, call in ipairs(reply.tool_calls) do
        results[index] = interrupted(call)
        messages[#messages + 1] = results[index]
    end
    return results
end

-- Validate the result slots written with each batch, including explicit interruption placeholders.
--@param messages table Decoded messages after field and role checks.
--@return table|nil The input history in its original order or nil on any inconsistent pair.
--@return string|nil Error for an orphan, duplicate or invalid call or result.
function M.restore(messages)
    local index = 1
    while index <= #messages do
        local message = messages[index]
        if message.role == "tool" then return nil, "orphan tool result at message " .. index end
        index = index + 1
        local calls = message.tool_calls
        if calls and #calls > 0 then
            if message.role ~= "assistant" then return nil, "tool calls outside an assistant reply" end
            local ok, err = validate(calls)
            if not ok then return nil, err end
            for _, call in ipairs(calls) do
                local result = messages[index]
                if not result or result.role ~= "tool" or result.tool_call_id ~= call.id or result.name ~= call.name then
                    return nil, "missing or mismatched tool result at message " .. index
                end
                index = index + 1
            end
        end
    end
    return messages
end

return M
