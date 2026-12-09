--[[
Author: WaterRun
Date: 2026-12-09
File: compact.lua
Description: Keeps long conversations inside the model's context window: estimates the size of the next request and, when it gets too large, replaces older history with a model-written summary while keeping the latest exchange.
]]

local model = require("yaca.model")
local util = require("yaca.util")

local M = {}

M.TRIGGER = 0.75
M.SUMMARY_PROMPT = [[You compress an agent conversation so work can continue in a fresh context.
Write a concise summary in the user's language with these parts:
1. Goal: what the user wants overall.
2. Done so far: important actions, findings, files changed and commands run, with their outcomes.
3. Current state: what is in progress, open problems, and the next steps.
4. Key facts: paths, names, settings, error messages and decisions that later work needs.
Do not invent anything. Output only the summary.]]

-- Estimate the token count of a conversation from its text size.
--@param messages table yaca messages.
--@return integer Rough token estimate (about 3 bytes per token, which errs high for English).
function M.estimate(messages)
    local bytes = 0
    for _, message in ipairs(messages) do
        bytes = bytes + #(message.content or "") + 16
        for _, call in ipairs(message.tool_calls or {}) do bytes = bytes + #call.arguments + #call.name + 16 end
    end
    return math.floor(bytes / 3)
end

-- Tell whether the conversation should be compacted before the next request.
--@param session table Session with messages and the last reported input token count.
--@param context_window integer Model context window in tokens.
--@param system_tokens integer Estimated size of the system prompt and tools.
--@return boolean True when the estimated request exceeds the trigger share of the window.
function M.needed(session, context_window, system_tokens)
    local estimate = M.estimate(session.messages) + system_tokens
    if session.last_input and session.last_input > estimate then estimate = session.last_input end
    return estimate > context_window * M.TRIGGER and #session.messages > 2
end

-- Render messages as a plain transcript for the summarizer.
--@param messages table yaca messages.
--@param limit integer Maximum transcript size in bytes; the middle is clipped when larger.
--@return string Transcript text.
local function transcript(messages, limit)
    local parts = {}
    for _, message in ipairs(messages) do
        if message.role == "user" then
            parts[#parts + 1] = "USER: " .. message.content
        elseif message.role == "assistant" then
            local line = "ASSISTANT: " .. (message.content or "")
            for _, call in ipairs(message.tool_calls or {}) do
                line = line .. "\n[tool " .. call.name .. " " .. util.truncate(call.arguments, 800) .. "]"
            end
            parts[#parts + 1] = line
        elseif message.role == "tool" then
            parts[#parts + 1] = "TOOL RESULT: " .. util.clip_middle(message.content or "", 2000)
        end
    end
    return util.clip_middle(table.concat(parts, "\n\n"), limit)
end

-- Find where the latest user request starts, so it is kept verbatim.
--@param messages table yaca messages.
--@return integer Index of the last plain user message, or #messages + 1 when there is none.
local function tail_start(messages)
    for index = #messages, 1, -1 do
        if messages[index].role == "user" then return index end
    end
    return #messages + 1
end

-- Summarize older history and rebuild the message list (call from a scheduled coroutine).
--@param session table Session whose messages are replaced on success.
--@param model_settings table Model call settings.
--@param context_window integer Model context window in tokens.
--@param hooks table on_start(request_id) for cancellation.
--@return boolean|nil True when the history was compacted, nil on failure.
--@return string|nil Error message on failure.
--@effect Calls the model and changes session.messages.
function M.run(session, model_settings, context_window, hooks)
    local messages = session.messages
    local start = tail_start(messages)
    local tail = {}
    for index = start, #messages do tail[#tail + 1] = messages[index] end
    if M.estimate(tail) > context_window * 0.3 then
        -- The latest exchange is itself huge: keep only its user request.
        tail = { messages[start] }
    end
    local older = {}
    for index = 1, start - 1 do older[#older + 1] = messages[index] end
    if #older == 0 then return nil, "nothing to compact" end
    local budget = math.max(16000, math.floor(context_window * 1.5))
    local request = { { role = "user", content = "Summarize this conversation:\n\n" .. transcript(older, budget) } }
    local reply, err = model.complete(model_settings, M.SUMMARY_PROMPT, request, {}, hooks)
    if not reply then return nil, err end
    local summary = util.trim(reply.text)
    if summary == "" then return nil, "the model returned an empty summary" end
    local rebuilt = { { role = "user", content = "[Summary of the earlier conversation]\n\n" .. summary } }
    rebuilt[#rebuilt + 1] = { role = "assistant", content = "Understood. I will continue from this summary." }
    for _, message in ipairs(tail) do rebuilt[#rebuilt + 1] = message end
    session.messages = rebuilt
    session.last_input = nil
    return true
end

return M
