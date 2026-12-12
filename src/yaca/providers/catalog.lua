--[[
Author: WaterRun
Date: 2026-12-12
File: catalog.lua
Description: Official model service templates, narrowly scoped base URL completion and the identity of an in-memory connection. No credentials are supplied by a template.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local M = {}

-- The order matches icon resources 201 through 210. Users may edit every example model.
M.rows = {
    { title = "DeepSeek", model = "deepseek-flash", context = 1000000, base = "https://api.deepseek.com",
        path = "/chat/completions", alternate = "/v1", simple = true },
    { title = "MiMo", model = "mimo-v2.5-pro", context = 1000000, base = "https://api.xiaomimimo.com",
        path = "/v1/chat/completions", simple = true },
    { title = "GPT", model = "gpt-5.4-mini", context = 400000, base = "https://api.openai.com",
        path = "/v1/chat/completions", completion_limit = true },
    { title = "Claude", model = "claude-sonnet-5-5", context = 1000000, base = "https://api.anthropic.com",
        path = "/v1/messages", protocol = "anthropic" },
    { title = "Gemini", model = "gemini-3.6-flash", context = 1000000, base = "https://generativelanguage.googleapis.com",
        path = "/v1beta/openai/chat/completions", alternate = "/v1beta", signed = true },
    { title = "Grok", model = "grok-4.3", context = 1000000, base = "https://api.x.ai",
        path = "/v1/chat/completions" },
    { title = "MiniMax", model = "MiniMax-M3", context = 1000000, base = "https://api.minimax.cn",
        path = "/v1/chat/completions", simple = true },
    { title = "GLM", model = "glm-5", context = 200000, base = "https://open.bigmodel.cn",
        path = "/api/paas/v4/chat/completions", simple = true },
    { title = "Qwen", model = "qwen-plus", context = 128000, base = "https://dashscope.aliyuncs.com",
        path = "/compatible-mode/v1/chat/completions" },
    { title = "Kimi", model = "kimi-k3.1-pro", context = 1000000, base = "https://api.moonshot.cn",
        path = "/v1/chat/completions" },
}
M.custom = #M.rows + 1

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
    return i
end

-- Identify a connection privately without placing its password in a label or an event.
--@param settings table Model form or saved connection.
--@param credentials boolean|nil Include the credential and proxy in a transient test identity.
--@return string Binary SHA-256 used only as an in-memory lookup key.
function M.key(settings, credentials)
    local endpoint = M.resolve(settings.endpoint, settings.protocol)
    return native.sha256(table.concat({ settings.protocol or "", endpoint, settings.model or "",
        credentials and settings.api_key or "", credentials and settings.proxy or "" }, "\0"))
end

-- Supply editable defaults for a provider without reusing another service's key.
--@param index integer Provider index.
--@return table Fresh form values.
function M.defaults(index)
    local row = M.rows[index]
    return { protocol = row and row.protocol or "openai", endpoint = row and row.base .. row.path or "",
        model = row and row.model or "", context_window = row and row.context or 128000, api_key = "", max_tokens = 0 }
end

-- Adapt differences in the Chat Completions dialect only for the known official service.
--@param body table Request object before serialization.
--@param model table Connection with endpoint, model name and optional token limit.
--@return nil No return value.
--@effect Adjusts token limit names and disables optional thinking where tool rounds would require its replay.
function M.adapt(body, model)
    local row = M.rows[M.index(model)]
    if not row then return end
    if row.completion_limit and body.max_tokens then
        body.max_completion_tokens, body.max_tokens = body.max_tokens, nil
    end
    if row.simple and (row.title ~= "MiniMax" or model.name == "MiniMax-M3") then
        body.thinking = { type = "disabled" }
    end
end

return M
