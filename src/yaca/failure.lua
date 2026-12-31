--[[
Author: WaterRun
Date: 2027-01-01
File: failure.lua
Description: Plain explanations of technical failures. Every page and dialog says first what happened and what helps, then gives the original message.
]]

local t = require("yaca.i18n").t
local M = {}

-- What a failed request or file operation means for the user. The first match counts, so particular causes come first.
-- Patterns are compared with the lower-case message.
local CAUSES = {
    { "fail_memory", "memory guard", "out of memory", "insufficient memory", "not enough memory", "more system memory",
        "memory pressure" },
    { "fail_gpu", "command buffer", "kiogpu", "gpu error", "gpu hang", "cuda", "device ?lost" },
    { "check_auth", "^http 401", "^http 403" }, { "fail_balance", "^http 402", "insufficient balance", "insufficient_quota" },
    { "check_address", "^http 404" }, { "fail_size", "^http 413" }, { "check_limit", "^http 429" },
    { "fail_service", "^http 408", "^http 5%d%d" }, { "fail_refused", "^http 400", "^http 422" },
    { "check_tokens", "output limit" },
    { "check_stream", "model stream", "empty reply", "incomplete messages", "invalid model event" },
    { "fail_proxy", "proxy" }, { "fail_certificate", "certificate", "x509" }, { "fail_tls", "tls handshake" },
    { "fail_name", "socket error 1100%d", "cannot resolve", "host lookup" }, { "fail_refusal", "socket error 10061" },
    { "fail_timeout", "timed out", "socket error 10060" },
    { "fail_network", "cannot connect", "socket error 100[56]%d" },
    { "fail_broken", "closed the connection", "connection closed", "^receive", "^send" },
    { "fail_readonly", "marked read%-only" }, { "fail_access", "windows error 5%)" }, { "fail_locked", "windows error 3[23]%)" },
    { "fail_full", "windows error 112%)", "windows error 39%)" }, { "fail_protected", "windows error 19%)" },
    { "fail_gone", "windows error 21%)", "windows error 5[359]%)", "windows error 64%)", "windows error 1167%)" },
    { "fail_missing", "windows error [23]%)" },
    { "fail_changed", "^config%.ini changed" }, { "fail_stale", "^connection changed" }, { "fail_edited", "^context changed" }, { "fail_profiles", "^too many profiles" },
}

-- Say what a technical message means and what can be done about it.
--@param message any Failure of a model request, the network or Windows.
--@return string|nil Localized explanation, or nil when the message is not a known one.
function M.cause(message)
    local text = tostring(message):lower()
    for _, row in ipairs(CAUSES) do
        for index = 2, #row do
            if text:find(row[index]) then return t(row[1]) end
        end
    end
end

-- Explain a failure in the language of the user, followed by the original message for a search or a report.
--@param message any Failure returned to the chat, a dialog, the connection probe or a side question.
--@param separator string|nil Text between both parts, two spaces when omitted.
--@return string The explanation with the technical detail, or the message alone when it is not a known one.
function M.explain(message, separator)
    local text = tostring(message)
    local cause = M.cause(text)
    return cause and cause .. (separator or "  ") .. t("fail_detail", text) or text
end

return M
