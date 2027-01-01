--[[
Author: WaterRun
Date: 2027-01-01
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

-- Find the message of the user that the model is working on.
--@param messages table Ordered model messages.
--@return integer Position of the last message of the user, 0 without one.
function M.turn(messages)
    for index = #messages, 1, -1 do if messages[index].role == "user" then return index end end
    return 0
end

-- Bound the reasoning that goes along with a running turn. It is worth most for the next steps, and a long task would
-- otherwise fill its window with it. Half of it goes at once, so that a service seldom has to read the rest again.
--@param messages table Ordered model messages.
--@param limit integer Bytes that may go along.
--@return integer Bytes given up, 0 when nothing had to go.
--@effect Forgets the oldest reasoning of the turn and all of earlier turns. The newest always stays. Reasoning under the
-- rules of a service is left alone.
function M.hold(messages, limit)
    local turn, total, freed, newest = M.turn(messages), 0, 0, true
    -- Tell whether a message has reasoning of the kind that belongs to one turn.
    --@param message table Model message.
    --@return integer|nil Bytes of the reasoning.
    local function size(message)
        local key = message.continuation_key
        return type(message.continuation) == "string" and key and key:sub(1, 5) == "turn:" and #message.continuation or nil
    end
    for index = turn + 1, #messages do total = total + (size(messages[index]) or 0) end
    local room = total > limit and limit // 2 or math.maxinteger
    for index = #messages, 1, -1 do
        local message = messages[index]
        local bytes = size(message)
        if bytes then
            room = room - bytes
            if index < turn or room < 0 and not newest then
                message.continuation, message.continuation_key, freed = nil, nil, freed + bytes
            end
            newest = false
        end
    end
    return freed
end

-- Calls of one turn after which the model is asked to look back, again and again after the same number.
M.PACE = 25

-- Ask a model that has worked for long to look back at the request. Some keep examining details for hours before the
-- first version of what they were asked for exists.
--@param steps integer Replies with calls since the message of the user.
--@param began integer|nil Time of that message in epoch seconds.
--@param now integer|nil Time of the last result.
--@return string Text for the end of that result.
local function pace(steps, began, now)
    local minutes = began and now and (now - began) // 60 or 0
    return string.format("\n\n[yaca: %d steps%s since the user's message. Compare what was asked with what exists by now. "
        .. "If something was to be made and there is no version of it that runs yet, make a simple complete one next from what is known and "
        .. "refine it afterwards. If the question can be answered, answer it. If one obstacle has taken many of these steps, leave it out or go around it "
        .. "and name it in the answer. Otherwise go on. Keep writing in {language}.]", steps, minutes > 0 and " and " .. minutes .. " minutes" or "")
end

-- Name the language in which the user writes. The reminders are English, and a small model that only reads "in the
-- language of the user" at times goes on in English after them.
--@param text any Content of a message of the user.
--@param summary boolean|nil True for a summary, which is full of names, commands and code in Latin letters.
--@return string Language, or a general phrase where the letters do not show it or another one is asked for.
local function spoken(text, summary)
    text = type(text) == "string" and text or ""
    -- The question stands at the beginning or at the end of what was pasted.
    if #text > 4000 then text = text:sub(1, 2000) .. " " .. text:sub(-2000) end
    local general = "the language of the user"
    if not summary and (text:lower():find("english", 1, true) or text:find("英文", 1, true) or text:find("英语", 1, true)) then return general end
    local _, han = text:gsub("[\228-\233][\128-\191][\128-\191]", "")
    local _, kana = text:gsub("\227[\129-\131][\128-\191]", "")
    local _, hangul = text:gsub("[\235\236][\128-\191][\128-\191]", "")
    -- A path in Chinese does not make an English request a Chinese one. Neither do paths and file names count as English.
    local _, words = text:gsub("[%w_%-]*[\\/.:][\\/%w_][%w_%-.:\\/()]*", " "):gsub("%a%a+", "")
    if math.max(han, kana, hangul) < math.max(2, summary and words // 4 or words) then return general end
    return hangul > han and hangul > kana and "Korean" or kana * 4 > han and "Japanese" or "Chinese"
end

-- Tell whether a remark is plain English although the user writes in other letters. A small model that has slipped once
-- mostly stays there until the end of the turn.
--@param text any Text beside the calls of the model.
--@param language string Language of the user as spoken names it.
--@return boolean True for a sentence without a single letter of that language. Names, paths and code do not count.
local function strayed(text, language)
    if type(text) ~= "string" or #text > 4000 or not ("Chinese Japanese Korean"):find(language, 1, true) then return false end
    text = text:gsub("```.-```", " "):gsub("`[^`]*`", " "):gsub("[%w_%-]*[\\/.:][\\/%w_][%w_%-.:\\/()]*", " ")
    local _, words = text:gsub("%a%a+", "")
    return words >= 5 and not text:find("[\227-\236][\128-\191][\128-\191]")
end

-- Add the reminders of a working style and of the steps already taken to a request. They depend on nothing but the messages before them, so earlier
-- turns keep the text that the service has already cached.
--@param messages table Ordered model messages, which stay as they are.
--@param remark string Text for the end of each message of the user, summaries left out. In all these texts {language}
-- stands for the language of that message.
--@param missing string|nil Text for the last result of calls that came without the text the style asks for.
--@param wanted string|nil Lua pattern of that text, by default any word.
--@param first boolean|nil True when only the first calls of a turn need it.
--@param lull table|nil Number of replies in a row without text, and the text that then follows every result until a reply
-- has text again, with {steps} for their number.
--@return table Wire view that shares all other messages with the input.
--@return integer Bytes added.
function M.remark(messages, remark, missing, wanted, first, lull)
    local view, added, language = {}, 0, spoken()
    -- Replace one message by a copy with more text.
    --@param index integer Position of the message.
    --@param text string Text for its end.
    --@return nil No return value.
    --@effect Changes the view and counts the bytes.
    local function extend(index, text)
        text = text:gsub("{language}", language)
        local copy = {}
        for key, value in pairs(messages[index]) do copy[key] = value end
        copy.content, added = M.model_text(messages[index]) .. text, added + #text
        view[index] = copy
    end
    local silent, fresh, steps, began, slipped, astray, quiet = false, false, 0, nil, false, false, 0
    local firm = "\n\n[yaca: the user reads {language}. Write the next remarks and the answer in it.]"
    for index, message in ipairs(messages) do
        view[index] = message
        if message.role == "user" then
            fresh, steps, astray, quiet = true, 0, false, 0
            began = message.at
            -- A summary of earlier turns is not something the user said, but it is written in the user's language. After it
            -- the request itself may be gone.
            language = spoken(message.content, message.summary)
            if not message.summary then extend(index, remark) end
        elseif message.role == "assistant" then
            silent = missing and (fresh or not first) and #(message.tool_calls or {}) > 0 and not (message.content or ""):find(wanted or "%S")
            fresh, slipped = false, strayed(message.content, language)
            -- Calls without a remark do not show that the model is back in the language of the user.
            if (message.content or ""):find("%S") then astray, quiet = slipped, 0 else quiet = quiet + 1 end
            if #(message.tool_calls or {}) > 0 then steps = steps + 1 end
        elseif not messages[index + 1] or messages[index + 1].role ~= "tool" then
            -- A long row of calls without a word is where small models go over to English, so a few words come in advance.
            local due = steps > 0 and steps % 6 == 0 and steps % M.PACE ~= 0 and language:find("^%u")
            local still = lull and quiet >= lull[1] and lull[2]:gsub("{steps}", quiet)
            -- Only the newest result asks for something about the next reply. A row of such requests that were not followed
            -- would show the model that they can be ignored.
            local text = (messages[index + 1] and "" or silent and missing or slipped and firm or still or due and astray and firm
                or due and "\n\n[yaca: remarks to the user in {language}.]" or "") .. (steps > 0 and steps % M.PACE == 0 and pace(steps, began, message.at) or "")
            silent, slipped = false, false
            if text ~= "" then extend(index, text) end
        end
    end
    return view, added
end

-- Tell the model that its turn is about to end, so that nothing is left half done.
--@param messages table Wire view of a request.
--@param index integer Position of the result that was the last one when the end came near.
--@param left integer Replies that were left at that point.
--@return table The view, with a longer copy of that result when it is still there.
--@return integer Bytes added.
function M.ending(messages, index, left)
    local message = messages[index]
    if not message or message.role ~= "tool" then return messages, 0 end
    local text = "\n\n[yaca: " .. left .. " more replies fit into this turn. Use them to bring the work into a state that is complete in itself and "
        .. "checked, then report what is done and what is still open. The user can let you go on afterwards.]"
    local view, copy = table.move(messages, 1, #messages, 1, {}), {}
    for key, value in pairs(message) do copy[key] = value end
    copy.content = M.model_text(message) .. text
    view[index] = copy
    return view, #text
end

-- Replies in a row that must have been slow without any reuse, the input from which that matters and the wait that is
-- worth a word.
local REREAD, REREAD_INPUT, REREAD_MS = 3, 16384, 8000

-- Find out whether a service reads the whole conversation again for every step, which makes a long task slower and slower.
-- Servers on the user's own computer often do, and can usually be told to keep what they have read.
--@param messages table Ordered model messages with the metrics of their replies.
--@param model string Model that is in use.
--@return integer|nil Tokens of the last request when its last replies all came late and the service reported that it had
-- reused nothing, otherwise nil.
--@return integer|nil Milliseconds until the first output of the quickest of them.
function M.reread(messages, model)
    local count, input, wait = 0, nil, nil
    for index = #messages, 1, -1 do
        local message = messages[index]
        if message.role == "assistant" then
            local metrics = message.metrics
            if message.model ~= model or not metrics or metrics.cached ~= 0 or (metrics.input or 0) < REREAD_INPUT
                or (metrics.ttft or 0) < REREAD_MS then return nil end
            count, input, wait = count + 1, input or metrics.input, math.min(wait or metrics.ttft, metrics.ttft)
            if count == REREAD then return input, wait end
        end
    end
end

-- What the model is told after a reply that does not end its turn. Sent with the request, never saved.
M.CONTINUE = "[yaca] Your last reply reached the output limit and was cut off. Continue exactly where it stopped, "
    .. "without repeating what is already there. A tool call that was being written did not run: issue it again with less "
    .. "content, for example write the first part of a long file and add the rest with append=true."
M.UNFINISHED = "[yaca] Your turn ended without a tool call, but the task looks unfinished: your text announces a step that was "
    .. "not carried out, or the last program run failed and nothing has checked the change made since then. Go on now with "
    .. "real tool calls. If the task is finished, give the user the final answer. If you need something from the user, ask "
    .. "for it."
M.EMPTY = "[yaca] Your last reply had neither text nor a tool call, so nothing was done and the user has seen nothing. A call that "
    .. "was written while thinking did not run: issue it now as a real tool call. If the task is finished, give the user the final answer."

-- Tell whether a reply left nothing behind, neither text nor a call.
--@param message table Model message.
--@return boolean True for such a reply of the model.
function M.blank(message)
    return message.role == "assistant" and #(message.tool_calls or {}) == 0 and not (message.content or ""):find("%S")
end

-- Find what the model is told between two of its replies, where no message from the user separates them.
--@param messages table Ordered model messages.
--@param index integer Position of the message to examine.
--@return string|nil Text that the wire form needs after this message, nil when the conversation goes on by itself.
function M.follow_up(messages, index)
    local message, following = messages[index], messages[index + 1]
    if message.role ~= "assistant" or #(message.tool_calls or {}) > 0 or following and following.role == "user" then return nil end
    return message.truncated and M.CONTINUE or M.blank(message) and M.EMPTY or M.UNFINISHED
end

local runs, changes = { exec = true, lua = true, powershell = true, pwsh = true }, { edit = true, write = true }

-- Recognize a reply that ends a task in the middle. Some models stop after a remark instead of making the next call, and
-- some services pass on a call that they could not read as plain text.
--@param messages table Model messages ending with a reply without tool calls.
--@return boolean True when the reply announces a step or ends with a call in words, or when a change after a failed run was
-- not checked by any call, or when the reply is empty.
function M.unfinished(messages)
    if M.blank(messages[#messages]) then return true end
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

-- Bring the readable messages of a damaged conversation into an order every service accepts.
--@param messages table Checked messages in their original order, possibly with gaps.
--@return table Messages in which each call has its result. Results without their call are left out, calls without a
-- saved result are marked as interrupted.
function M.mend(messages)
    local mended, index = {}, 1
    while index <= #messages do
        local message, results = messages[index], {}
        index = index + 1
        while message.role == "assistant" and messages[index] and messages[index].role == "tool" do
            results[messages[index].tool_call_id] = messages[index]
            index = index + 1
        end
        local calls = message.tool_calls or {}
        if message.role ~= "tool" and validate(calls) then
            mended[#mended + 1] = message
            for _, call in ipairs(calls) do
                local result = results[call.id]
                mended[#mended + 1] = result and result.name == call.name and result or interrupted(call)
            end
        end
    end
    return mended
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
