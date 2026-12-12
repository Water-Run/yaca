--[[
Author: WaterRun
Date: 2026-12-12
File: catalog.lua
Description: Official model service templates, narrowly scoped base URL completion and the identity of an in-memory connection. No credentials are supplied by a template.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local M = {}

-- The order matches icon resources 201 through 212. Users may edit every example model.
M.rows = {
    { title = "DeepSeek", example = "deepseek-v4.1-flash", model = "deepseek-flash", context = 1000000, base = "https://api.deepseek.com",
        path = "/chat/completions", alternate = "/v1", simple = true },
    { title = "MiMo", model = "mimo-v2.6-pro", context = 1000000, base = "https://api.xiaomimimo.com",
        path = "/v1/chat/completions", simple = true },
    { title = "GPT", model = "gpt-6.3-astra", context = 1050000, base = "https://api.openai.com",
        path = "/v1/chat/completions", completion_limit = true },
    { title = "Claude", example = "claude-opus-5.5", model = "claude-opus-5-5", context = 1000000, base = "https://api.anthropic.com",
        path = "/v1/messages", protocol = "anthropic" },
    { title = "Gemini", model = "gemini-4-neon", context = 1000000, base = "https://generativelanguage.googleapis.com",
        path = "/v1beta/openai/chat/completions", alternate = "/v1beta", signed = true },
    { title = "Grok", model = "grok-4.7", context = 500000, base = "https://api.x.ai",
        path = "/v1/chat/completions" },
    { title = "MiniMax", model = "MiniMax-M4", context = 1000000, base = "https://api.minimax.cn",
        path = "/v1/chat/completions", simple = true },
    { title = "GLM", model = "glm-5.4", context = 200000, base = "https://open.bigmodel.cn",
        path = "/api/paas/v4/chat/completions", simple = true },
    { title = "Qwen", model = "qwen4-max", context = 1000000, base = "https://dashscope.aliyuncs.com",
        path = "/compatible-mode/v1/chat/completions" },
    { title = "Kimi", model = "kimi-k3.1-pro", context = 1000000, base = "https://api.moonshot.cn",
        path = "/v1/chat/completions" },
    { title = "Poe", model = "claude-sonnet-5.5", context = 1000000, base = "https://api.poe.com",
        path = "/v1/chat/completions" },
    { title = "Alibaba Cloud Bailian", zh = "阿里云百炼", model = "deepseek-v4.1-flash-1017",
        context = 1000000, base = "https://dashscope.aliyuncs.com", path = "/compatible-mode/v1/chat/completions",
        gateway = true, variant = "bailian" },
}
M.custom = #M.rows + 1

-- Only advertised chat models are listed. Legacy, account-specific and future model ids remain selectable.
local other_models = {
    { "deepseek-v4-pro" },
    { "mimo-v2.6-pro-ultraspeed", "mimo-v2.6-flash" },
    { "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna" },
    { "claude-fable-5-2", "claude-sonnet-5-5", "claude-haiku-5-5" },
    { "gemini-3.8-flash", "gemini-3.5-flash-lite" },
    { "grok-4.6" },
    { "MiniMax-M3.1-Flash" },
    { "glm-5.3-flash" },
    { "qwen3.7-plus", "qwen3.8-flash" },
    { "kimi-k3.1-pro-highspeed" },
    { "gemini-3.8-flash", "grok-4.7" },
    { "deepseek-v4-pro-0813", "qwen4-max", "glm-5.4", "kimi-k3.1-pro", "MiniMax/MiniMax-M4", "mimo-v2.6-pro-ultraspeed" },
}

-- Build a per-editor choice list. Never replace a previously configured id during catalog updates.
--@param index integer Provider number.
--@param current string|nil Model id already saved in this profile.
--@return table Ordered model names or an empty list for a custom server.
--@return integer Selected position, zero for a custom server.
function M.models(index, current)
    local provider = M.rows[index]
    if not provider then return {}, 0 end
    local names = { provider.model, table.unpack(other_models[index]) }
    if not current or current == "" then return names, 1 end
    for i, name in ipairs(names) do if current == name then return names, i end end
    names[#names + 1] = current
    return names, #names
end

-- Complete only recognized, exact HTTPS origins and published API prefixes for the selected protocol.
--@param url string Original endpoint, possibly an official base URL.
--@param protocol string Selected transport protocol.
--@return string Normalized endpoint, leaving unrelated URLs including custom gateways untouched.
--@return integer Preset number or the custom row index.
function M.resolve(url, protocol)
    local value = util.trim(url or "")
    local origin, path = value:match("^([Hh][Tt][Tt][Pp][Ss]://[^/?#]+)(.*)$")
    if origin and not path:find("[?#]") then
        path = path:gsub("/+$", "")
        for i, row in ipairs(M.rows) do
            if origin:lower() == row.base and (row.protocol or "openai") == protocol then
                local prefix = row.path:gsub("/chat/completions$", ""):gsub("/messages$", "")
                if path == "" or path == prefix or path == row.alternate or path == row.path then
                    return row.base .. row.path, i
                end
                if i == 1 and path == "/v1/chat/completions" then return row.base .. path, i end
            end
        end
    end
    return value, M.custom
end

-- Return the index of an official endpoint or the editable custom option.
--@param settings table Model form or portable connection.
--@return integer One-based catalog index.
function M.index(settings)
    local _, i = M.resolve(settings.endpoint, settings.protocol or "openai")
    -- The Beijing DashScope route is shared. A variant can only refine a matching route.
    if i == 9 and settings.variant == "bailian" then return 12 end
    return i
end

-- Identify a connection privately without placing its password in a label or an event.
--@param settings table Model form or saved connection.
--@param credentials boolean|nil Include the credential and proxy in a transient test identity.
--@return string Binary SHA-256 used only as an in-memory lookup key.
function M.key(settings, credentials)
    local endpoint = M.resolve(settings.endpoint, settings.protocol)
    return native.sha256(table.concat({ settings.protocol or "", endpoint, settings.model or "",
        credentials and settings.api_key or "", credentials and settings.protected_key or "",
        credentials and settings.proxy or "" }, "\0"))
end

-- Scope in-memory reasoning to the same provider endpoint, model and credential.
--@param model table A wire model from config.model, never a persisted conversation.
--@return string|nil Private fingerprint or nil for providers and modes that omit reasoning.
function M.continuation_key(model)
    local provider = M.rows[M.index(model)]
    if not provider then return nil end
    local effort = M.effort(model)
    local always = provider.title == "Kimi" or provider.title == "MiniMax"
    if not always and not ((provider.simple or provider.title == "Qwen") and effort ~= "off"
        and effort ~= "default") then return nil end
    return native.sha256(table.concat({ provider.title, model.endpoint, model.name or "", model.api_key or "" }, "\0"))
end

-- Supply editable defaults for a provider without reusing another service's key.
--@param index integer Provider index.
--@return table Fresh form values.
function M.defaults(index)
    local row = M.rows[index]
    local effort = (not row or row.gateway) and "default" or (index == 2 or index == 8) and "on" or "high"
    return { protocol = row and row.protocol or "openai", endpoint = row and row.base .. row.path or "", effort = effort,
        variant = row and row.variant or "",
        model = row and row.model or "", context_window = row and row.context or 128000, api_key = "", max_tokens = 0 }
end

-- Enumerate controls for one service. Unknown compatible servers use their selected protocol.
--@param row table A saved profile or wire model with endpoint and protocol.
--@return table Stable identifiers in menu order. Default preserves the old wire behavior.
function M.efforts(row)
    local index = M.index(row)
    if index == 1 then return { "default", "off", "low", "high", "max" } end
    if index == 4 or index == 3 then return { "default", "low", "medium", "high", "xhigh", "max" } end
    if index == 6 then return { "default", "low", "medium", "high", "xhigh" } end
    if index == 7 then return { "default", "low", "medium", "high" } end
    if index == 9 then return { "default", "low", "high", "xhigh" } end
    if index == 10 then return { "default", "low", "high", "max" } end
    if index == 11 then
        local name = row.model or row.name
        if name == "claude-sonnet-5.5" then return { "default", "low", "medium", "high", "xhigh", "max" } end
        if name == "grok-4.7" then return { "default", "low", "medium", "high", "xhigh" } end
        if name == "gemini-3.8-flash" then return { "default", "low", "medium", "high" } end
    end
    if index == 2 or index == 8 then return { "default", "off", "on" } end
    if index == 5 then return { "default", "low", "medium", "high" } end
    if index == M.custom then return { "default", "low", "medium", "high" } end
    return { "default" }
end

-- Preserve a chat's preferred intensity across providers with different grade names.
--@param row table Selected connection.
--@param choice string|nil Conversation preference. A blank chat inherits the connection default.
--@return string Supported protocol value without mutating the original preference.
function M.map_effort(row, choice)
    local levels = M.efforts(row)
    choice = choice or row.effort or "default"
    local valid = {}
    for _, level in ipairs(levels) do valid[level] = true end
    if valid[choice] then return choice end
    if choice == "xhigh" or choice == "max" then
        if valid.xhigh then return "xhigh" end
        if valid.max then return "max" end
    end
    if choice == "off" then return "default" end
    if choice == "low" or choice == "medium" or choice == "high" or choice == "on"
        or choice == "xhigh" or choice == "max" then
        return valid.high and "high" or valid.on and "on" or "default"
    end
    return "default"
end

-- Treat obsolete or malformed stored values as the protocol default.
--@param row table Current profile or outgoing model.
--@return string A choice advertised for the current service.
function M.effort(row)
    for _, key in ipairs(M.efforts(row)) do if key == row.effort then return key end end
    return "default"
end

-- Adapt differences in the Chat Completions dialect only for the known official service.
--@param body table Request object before serialization.
--@param model table Connection with endpoint, model name and optional token limit.
--@return nil No return value.
--@effect Adjusts token limit names and disables optional thinking where tool rounds would require its replay.
function M.adapt(body, model)
    local row = M.rows[M.index(model)]
    local effort = M.effort(model)
    if not row then
        if effort ~= "default" then body.reasoning_effort = effort end
        return
    end
    if row.completion_limit and body.max_tokens then
        body.max_completion_tokens, body.max_tokens = body.max_tokens, nil
    end
    if row.title == "Poe" then
        if effort == "default" then return end
        local key = model.name == "claude-sonnet-5.5" and "effort"
            or model.name == "gemini-3.8-flash" and "thinking_level" or "reasoning_effort"
        body[key] = effort
        return
    end
    if row.title == "MiniMax" and (model.name == "MiniMax-M4" or model.name == "MiniMax-M3.1-Flash") then
        if effort ~= "default" then body.thinking = { enabled = true, effort = effort } end
        return
    end
    if effort ~= "default" then
        if row.title == "Qwen" then body.enable_thinking = true end
        if row.simple then body.thinking = { type = effort == "off" and "disabled" or "enabled" } end
        if effort ~= "off" and effort ~= "on" then body.reasoning_effort = effort end
    elseif row.simple and (row.title ~= "MiniMax" or model.name == "MiniMax-M3") then
        body.thinking = { type = "disabled" }
    end
end

return M
