--[[
Author: WaterRun
Date: 2027-01-03
File: catalog.lua
Description: Official model service templates, narrowly scoped base URL completion and the identity of an in-memory connection. No credentials are supplied by a template.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local M = {}

-- The order matches icon resources 201 through 212. Users may edit every example model.
M.rows = {
    { title = "DeepSeek", model = "deepseek-flash", context = 1000000, base = "https://api.deepseek.com",
        path = "/chat/completions", alternate = "/v1", simple = true },
    { title = "MiMo", model = "mimo-v2.6-pro", context = 1000000, base = "https://api.xiaomimimo.com",
        path = "/v1/chat/completions", simple = true },
    { title = "GPT", model = "gpt-6.3-astra", context = 1050000, base = "https://api.openai.com",
        path = "/v1/chat/completions", completion_limit = true, off = "none" },
    { title = "Claude", model = "claude-opus-5-6", context = 1000000, base = "https://api.anthropic.com",
        path = "/v1/messages", protocol = "anthropic" },
    { title = "Gemini", model = "gemini-4-neon", context = 1048576, base = "https://generativelanguage.googleapis.com",
        path = "/v1beta/openai/chat/completions", alternate = "/v1beta", signed = true },
    { title = "Grok", model = "grok-4.7", context = 500000, base = "https://api.grok.com",
        path = "/v1/chat/completions", off = "none" },
    { title = "MiniMax", model = "MiniMax-M4", context = 1000000, base = "https://api.minimax.cn",
        path = "/v1/chat/completions", simple = true },
    { title = "GLM", model = "glm-5.4", context = 1000000, base = "https://open.bigmodel.cn",
        path = "/api/paas/v4/chat/completions", simple = true },
    { title = "Qwen", model = "qwen4-max", context = 1000000, base = "https://dashscope.aliyuncs.com",
        path = "/compatible-mode/v1/chat/completions" },
    { title = "Kimi", model = "kimi-k3.2-flash", context = 1048576, base = "https://api.moonshot.cn",
        path = "/v1/chat/completions" },
    { title = "Poe", model = "claude-sonnet-5.5", context = 1000000, base = "https://api.poe.com",
        path = "/v1/chat/completions" },
    { title = "Alibaba Cloud Bailian", zh = "阿里云百炼", model = "deepseek-v4.1-flash-1214",
        context = 1000000, base = "https://dashscope.aliyuncs.com", path = "/compatible-mode/v1/chat/completions",
        gateway = true, variant = "bailian" },
}
M.custom = #M.rows + 1
M.coding_url = "https://api.kimi.com/coding/v1/chat/completions"
local overseas = { [7] = "api.minimax.io", [8] = "api.z.ai", [10] = "api.moonshot.ai" }
local datacenters = { "cn-beijing", "ap-southeast-1", "us-east-1", "cn-hongkong", "ap-northeast-1", "eu-central-1" }

-- Models of the Kimi Code membership. They use their own key and endpoint, never the open platform's.
local coding = {
    ["k3.2-flash"] = "Kimi Code K3.2 Flash", ["k3.1-pro"] = "Kimi Code K3.1 Pro",
    ["k3.1-pro-highspeed"] = "Kimi Code K3.1 Pro Highspeed", k3 = "Kimi Code K3", ["k3-256k"] = "Kimi Code K3 256K",
    ["kimi-for-coding"] = "Kimi K2.8 Preview", ["kimi-for-coding-highspeed"] = "Kimi K2.7 Code Highspeed",
}

-- Tell a Kimi Code model from one on the open platform.
--@param index integer Provider template.
--@param id string|nil Exact model identifier used on the wire.
--@return boolean True when the model needs the Kimi Code key and endpoint.
function M.coding(index, id)
    return index == 10 and coding[id or ""] ~= nil
end

-- Recognize models whose service rejects a request to stop thinking.
--@param index integer Provider template.
--@param id string|nil Exact model identifier.
--@return boolean True for GLM 5.3 and later and for MiniMax M3.1 and M4.
local function always_thinks(index, id)
    id = (id or ""):lower()
    if index == 7 then return id:find("^minimax%-m3%.1") ~= nil or id:find("^minimax%-m4") ~= nil end
    return index == 8 and (id:find("^glm%-5%.[3-9]") ~= nil or id:find("^glm%-[6-9]") ~= nil)
end

-- Construct a known regional endpoint. A workspace is one DNS label, never a URL.
--@param index integer Provider template.
--@param model string|nil Wire identifier. Kimi Code has its own key service.
--@param region integer One-based selector position, with the original host first.
--@param space string|nil Alibaba Cloud workspace id from the console.
--@return string|nil Exact completion URL, or nil for an invalid workspace or region.
function M.destination(index, model, region, space)
    local row = M.rows[index]
    if not row then return nil end
    if M.coding(index, model) then
        if region == 1 then return M.coding_url end
        if region == 2 then return "https://api.kimi.ai/coding/v1/chat/completions" end
        return nil
    end
    if region == 1 then return row.base .. row.path end
    if region == 2 and overseas[index] then return "https://" .. overseas[index] .. row.path end
    if (index == 9 or index == 12) and datacenters[region - 1] then
        local id = util.trim(space or ""):lower()
        if #id < 1 or #id > 63 or id:find("[^a-z0-9%-]") or id:find("^%-") or id:find("%-$") then return nil end
        return "https://" .. id .. "." .. datacenters[region - 1] .. ".maas.aliyuncs.com" .. row.path
    end
end

-- Restore both region and workspace from the saved URL without inferring location from Windows.
--@param index integer Active provider template.
--@param model string|nil Model id selected in the editor.
--@param endpoint string Saved URL or a newly selected template's default.
--@return table Ordered region caption identifiers, empty for single-host providers.
--@return integer Matching selector index.
--@return string Saved workspace id or an empty edit.
function M.regions(index, model, endpoint)
    local names, selected, space = {}, 1, ""
    if overseas[index] then names = { "mainland", "international" }
    elseif index == 9 or index == 12 then
        names = { "legacy_beijing", table.unpack(datacenters) }
        space = endpoint:match("^https://([%w%-]+)%.[%w%-]+%.maas%.aliyuncs%.com/") or ""
    end
    for i = 2, #names do
        if endpoint == M.destination(index, model, i, space) then selected = i break end
    end
    return names, selected, space
end

-- Keep the Kimi Code service name visible without sending it as the model id.
--@param index integer Service template number.
--@param id string Exact model identifier used on the wire.
--@return string Label for the picker or saved connection.
function M.label(index, id)
    if M.coding(index, id) then return coding[id] .. "  ·  " .. id end
    return id
end

-- Only advertised chat models are listed. Legacy, account-specific and future model ids remain selectable.
local other_models = {
    { "deepseek-v4-pro" },
    { "mimo-v2.6-pro-ultraspeed", "mimo-v2.6-flash" },
    { "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna", "gpt-6.2-astra", "gpt-6.1-sol", "gpt-6-astra", "gpt-6-sol" },
    { "claude-fable-5-2", "claude-sonnet-5-6", "claude-haiku-5-5", "claude-opus-5-5", "claude-sonnet-5-5" },
    { "gemini-helium", "gemini-4-carbon", "gemini-4-hydrogen", "gemini-3.8-flash" },
    { "grok-4.6", "grok-4.5", "grok-4.3" },
    { "MiniMax-M4-Highspeed", "MiniMax-M3.1-Flash", "MiniMax-M3" },
    { "glm-5.3", "glm-5.3-flash", "glm-5.3-flashx", "glm-5.2" },
    { "qwen4-35b-a3b", "qwen3.8-max", "qwen3.8-flash", "qwen3.8-2.4t-a95b", "qwen3.8-27b", "qwen3.7-plus" },
    { "kimi-k3.1-pro", "kimi-k3.1-pro-highspeed", "kimi-k3", "k3.2-flash", "k3.1-pro", "k3.1-pro-highspeed", "k3-256k", "kimi-for-coding" },
    {},
    { "deepseek-v4.1-flash-1017", "deepseek-v4-pro-0813", "deepseek-v4-flash-0731", "qwen4-max", "qwen4-35b-a3b",
      "qwen3.8-max", "qwen3.8-flash", "qwen3.8-2.4t-a95b", "qwen3.8-27b", "qwen3.7-plus", "glm-5.4", "glm-5.3",
      "kimi-k3.1-pro", "kimi-k3", "MiniMax/MiniMax-M4", "MiniMax/MiniMax-M3.1-Flash", "xiaomi/mimo-v2.6-pro-ultraspeed" },
}

local poe, families = {}, {
    deepseek = 1, mimo = 2, xiaomi = 2, gpt = 3, claude = 4, gemini = 5, grok = 6, minimax = 7, glm = 8,
    qwen = 9, kimi = 10, ds = 1, gemma = 5,
}
local publishers = { OpenAI = 3, Anthropic = 4, Google = 5, DeepSeek = 1, XAI = 6,
    ["Moonshot AI"] = 10, Xiaomi = 2, Alibaba = 9, MiniMax = 7, ["Z.ai"] = 8 }
local featured = { "gemini-3.8-flash", "grok-4.7", "gpt-5.4", "claude-haiku-5.5",
    "gemini-4-hydrogen", "deepseek-v4.1-flash-1017", "qwen4-max", "kimi-k3.1-pro",
    "glm-5.3", "mimo-v2.6-flash", "claude-opus-5.6", "claude-sonnet-5.6" }
local priority = {}
for i, name in ipairs(featured) do priority[name] = i end
for _, item in ipairs(require("yaca.providers.poe")) do
    local id, owner, context, confirmed, parameter, choices = table.unpack(item)
    local levels = { "default" }
    for option in choices:gmatch("%S+") do levels[#levels + 1] = option end
    local major, minor = id:match("(%d+)%.?(%d*)")
    local family = id:match("^gpt%-oss") or id:match("^%a+") or id
    poe[id] = { owner = owner, context = context > 0 and context or nil, confirmed = confirmed,
        family = family, major = tonumber(major) or 0, minor = tonumber(minor) or 0,
        rank = priority[id] or math.huge, parameter = parameter, levels = levels }
    if id ~= M.rows[11].model then other_models[11][#other_models[11] + 1] = id end
end

-- Keep representative families reachable from the first screen, then sort numbered releases newest first.
--@param left string First id present in the public inventory.
--@param right string Second id from the same inventory.
--@return boolean True when the first model should appear above the second.
table.sort(other_models[11], function(left, right)
    local a, b = poe[left], poe[right]
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.family ~= b.family then return a.family < b.family end
    if a.major ~= b.major then return a.major > b.major end
    if a.minor ~= b.minor then return a.minor > b.minor end
    if a.confirmed ~= b.confirmed then return a.confirmed end
    return left < right
end)

-- Resolve an upstream icon and searchable publisher without rewriting a gateway's wire identifier.
--@param index integer Service number selected by the user.
--@param id string Exact API model name.
--@return integer Resource identifier for the model family, falling back to the selected service.
--@return string Public publisher and family names for local filtering.
--@return boolean True when a Poe model has no declared Chat Completions endpoint.
function M.describe(index, id)
    local metadata = index == 11 and poe[id]
    local family = (index == 11 or index == 12) and families[id:lower():match("^([a-z]+)")]
    local brand = family or metadata and publishers[metadata.owner] or index
    local title = M.rows[brand] and M.rows[brand].title or ""
    return brand + 200, metadata and metadata.owner .. " " .. title or title, metadata and not metadata.confirmed or false
end

-- Choose a model-specific context default without using a gateway's representative model for every account.
--@param index integer Provider number.
--@param id string|nil Current model, absent during manual entry.
--@return integer Advertised size when available, otherwise the editable service or custom default.
function M.context_size(index, id)
    if index == 11 then return poe[id] and poe[id].context or 128000 end
    local name = (id or ""):lower()
    if index == 12 and (name:find("kimi%-k3") or name:find("glm%-5%.[3-9]") or name:find("minimax%-m4") or name:find("mimo%-v2%.6")) then
        return 1048576
    end
    if index == 8 and name ~= "" and not name:match("^glm%-5%.[2-9]") and not name:match("^glm%-[6-9]") then return 200000 end
    if index == 6 and name == "grok-4.3" then return 1000000 end
    if index == 10 and (name == "k3-256k" or name == "kimi-for-coding-highspeed") then return 262144 end
    return M.rows[index] and M.rows[index].context or 128000
end

-- Filter a provider list by literal model tokens or publisher, in the same order as the unfiltered menu.
--@param index integer Preset index.
--@param names table All known model ids, including a previously saved custom id.
--@param query string User text from this connection editor only.
--@return table Matching ids without action labels.
function M.filter(index, names, query)
    local result, terms = {}, {}
    for token in query:lower():gmatch("%S+") do terms[#terms + 1] = token end
    for _, id in ipairs(names) do
        local _, publisher = M.describe(index, id)
        local text = (M.label(index, id) .. " " .. publisher):lower()
        local match = true
        for _, term in ipairs(terms) do
            if not text:find(term, 1, true) then match = false break end
        end
        if match then result[#result + 1] = id end
    end
    return result
end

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
        if protocol == "openai" then
            local host = origin:lower()
            if (host == "https://api.kimi.com" or host == "https://api.kimi.ai")
                and (path == "/coding/v1" or path == "/coding/v1/chat/completions") then
                return host .. "/coding/v1/chat/completions", 10
            end
            for i, domain in pairs(overseas) do
                local suffix = M.rows[i].path
                if host == "https://" .. domain and (path == "" or path == suffix or path == suffix:gsub("/chat/completions$", "")) then
                    return host .. suffix, i
                end
            end
            local grok_suffix = M.rows[6].path
            if host == "https://api.x.ai"
                and (path == "" or path == grok_suffix or path == grok_suffix:gsub("/chat/completions$", "")) then
                return host .. grok_suffix, 6
            end
            local space = host:match("^https://([%w%-]+)%.[%w%-]+%.maas%.aliyuncs%.com$")
            if space and (path == "/compatible-mode/v1" or path == M.rows[9].path) then
                local url = host .. M.rows[9].path
                for i = 2, #datacenters + 1 do
                    if url == M.destination(9, nil, i, space) then return url, 9 end
                end
            end
        end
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
    if settings.variant == "custom" then return M.custom end
    local _, i = M.resolve(settings.endpoint, settings.protocol or "openai")
    -- The Beijing DashScope route is shared. A variant can only refine a matching route.
    if i == 9 and settings.variant == "bailian" then return 12 end
    return i
end

-- Complete an unambiguous custom base URL without changing its host, query or a full endpoint.
--@param row table Connection or draft with protocol and the per-profile auto_endpoint switch.
--@return string Final request URL, without performing any network probing.
function M.endpoint(row)
    local url = util.trim(row.endpoint or "")
    if row.variant ~= "custom" and M.index(row) ~= M.custom then
        return (M.resolve(url, row.protocol))
    end
    if row.auto_endpoint == "0" or row.auto_endpoint == false then return url end
    local base, query = url:match("^([^?#]+)(.*)$")
    if not base then return url end
    local host, path = base:match("^([Hh][Tt][Tt][Pp][Ss]?://[^/]+)(.*)$")
    if not host then return url end
    path = path:gsub("/+$", "")
    if path == "" then path = "/v1"
    elseif not path:match("/v%d+$") then return url end
    return host .. path .. (row.protocol == "anthropic" and "/messages" or "/chat/completions") .. query
end

-- Parse compatible service effort identifiers while reserving default for omission on the wire.
--@param source string|nil Comma or space separated wire values.
--@return table|nil Ordered unique levels or nil for an unsafe or excessive list.
function M.custom_levels(source)
    if util.trim(source or "") == "" then return { "default", "low", "medium", "high" } end
    local items, seen = { "default" }, { default = true }
    local list = source:gsub("，", ",")
    for word in list:gmatch("[^,%s]+") do
        if not word:match("^[%w_%.%-]+$") or #word > 32 then return nil end
        if not seen[word] then
            if #items >= 17 then return nil end
            items[#items + 1], seen[word] = word, true
        end
    end
    return items
end

-- Localize known choices and display unfamiliar identifiers exactly as configured.
--@param level string Protocol effort name.
--@return string User-facing selection label.
function M.effort_label(level)
    local key = "effort_" .. level
    local name = require("yaca.i18n").t(key)
    return name == key and level or name
end

-- Identify a connection privately without placing its password in a label or an event.
--@param settings table Model form or saved connection.
--@param credentials boolean|nil Include the credential and proxy in a transient test identity.
--@return string Binary SHA-256 used only as an in-memory lookup key.
function M.key(settings, credentials)
    local endpoint = M.endpoint(settings)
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
        or always_thinks(M.index(model), model.name or model.model)
    if not always and not ((provider.simple or provider.title == "Qwen") and effort ~= "off"
        and effort ~= "default") then return nil end
    return native.sha256(table.concat({ provider.title, model.endpoint, model.name or "", model.api_key or "" }, "\0"))
end

-- Connections that refused the reasoning of their own replies since the program started, by turn key.
local refused = {}

-- Scope the reasoning that a compatible service streams to the request of the user the model is working on. Templates of
-- open models expect it between the calls of one turn and drop it with the next message. Without it such a model thinks
-- the same thing again at every step.
--@param model table A wire model from config.model.
--@return string|nil Private fingerprint starting with "turn:", or nil for services with rules of their own and those
-- that have refused the field.
function M.turn_key(model)
    local row = M.rows[M.index(model)]
    if (model.protocol or "openai") ~= "openai" or row and row.title ~= "Qwen" and row.title ~= "Alibaba Cloud Bailian" then return nil end
    local key = "turn:" .. native.sha256(table.concat({ model.endpoint or "", model.name or "", model.api_key or "" }, "\0"))
    return not refused[key] and key or nil
end

-- Remember whether a connection takes the reasoning of a turn back.
--@param key string Result of turn_key.
--@param value boolean True after a refusal, false when something else was wrong with the request.
--@return nil No return value.
--@effect Changes what turn_key returns for this connection until the program ends.
function M.refuse(key, value)
    refused[key] = value or nil
end

-- Optional parts of a request with the words that name each in a complaint, the most specific first. A service may stop
-- accepting any of them, or may never have known it, and still answer without it.
local OPTIONAL = { { "stream_options", "stream_options" }, { "max_completion_tokens", "max_completion_tokens" }, { "max_tokens", "max_tokens" },
    { "cache_control", "cache_control" }, { "enable_thinking", "enable_thinking" }, { "reasoning_effort", "effort" },
    { "output_config", "output_config", "effort" }, { "thinking", "thinking" } }

-- What each connection has refused since the program started, by endpoint and model name.
local dropped = {}

-- Name a connection for the record of refused parts.
--@param model table A wire model from config.model.
--@return string Key, which holds no secret.
local function connection(model)
    return (model.protocol or "openai") .. "\0" .. (model.endpoint or "") .. "\0" .. (model.name or "")
end

-- Leave out of a request what its service has refused before.
--@param body table Finished request object.
--@param model table A wire model from config.model.
--@return table Set of the optional parts that are still in the request, for complaint.
--@effect Removes fields, gives a token limit its other name, or lowers a level to the highest common one.
function M.trim(body, model)
    local refused, present = dropped[connection(model)] or {}, {}
    if (model.protocol or "openai") == "openai" then
        for _, names in ipairs({ { "max_tokens", "max_completion_tokens" }, { "max_completion_tokens", "max_tokens" } }) do
            if refused[names[1]] and body[names[1]] then
                body[names[2]], body[names[1]] = not refused[names[2]] and body[names[1]] or nil, nil
            end
        end
    elseif refused.limit and not (model.max_tokens and model.max_tokens > 0) then
        body.max_tokens = math.min(body.max_tokens, refused.limit)
    end
    for _, item in ipairs(OPTIONAL) do
        local name = item[1]
        local holder = name == "output_config" and body[name] or body
        local key = name == "output_config" and "effort" or name
        if (name == "reasoning_effort" or name == "output_config") and body[name] and (holder[key] == "xhigh" or holder[key] == "max") then
            if refused.levels then holder[key] = "high" else present.levels = true end
        end
        if refused[name] and name ~= "max_tokens" then body[name] = nil end
        -- The Messages protocol cannot do without a limit.
        if body[name] ~= nil and not (name == "max_tokens" and model.protocol == "anthropic") then present[name] = true end
    end
    return present
end

-- Tell whether a service has refused a part of its requests.
--@param model table A wire model from config.model.
--@param name string Part such as cache_control.
--@return boolean True after a refusal.
function M.lacks(model, name)
    local refused = dropped[connection(model)]
    return refused ~= nil and refused[name] == true
end

-- Find the optional part that a service complains about.
--@param model table A wire model from config.model.
--@param present table Result of trim for the refused request.
--@param text string Error of the service.
--@return string|nil Part to drop, levels for a level that is too high, limit for a token limit chosen by the program, or
-- nil when the complaint is about something else.
--@return integer|boolean|nil Value to remember for it.
function M.complaint(model, present, text)
    local lower = tostring(text or ""):lower()
    if model.protocol == "anthropic" and not (model.max_tokens and model.max_tokens > 0) then
        local limit = math.tointeger(tonumber(lower:match("max_tokens: %d+ > (%d+)")))
        if limit and limit >= 256 then return "limit", limit end
    end
    for _, item in ipairs(OPTIONAL) do
        for i = 2, present[item[1]] and #item or 0 do
            if lower:find(item[i], 1, true) then
                local graded = item[1] == "reasoning_effort" or item[1] == "output_config"
                return graded and present.levels and "levels" or item[1], true
            end
        end
    end
end

-- Remember or forget that a connection refuses a part of its requests.
--@param model table A wire model from config.model.
--@param name string First result of complaint.
--@param value integer|boolean|nil Second result of complaint, nil when leaving the part out did not help.
--@return nil No return value.
--@effect Changes what trim does for this connection until the program ends.
function M.drop(model, name, value)
    local key = connection(model)
    dropped[key] = dropped[key] or {}
    dropped[key][name] = value
end

-- Choose the scope of the reasoning that goes along with the next request.
--@param model table A wire model from config.model.
--@return string|nil Key of continuation_key where the service has a rule, otherwise that of turn_key.
function M.reasoning_key(model)
    return M.continuation_key(model) or M.turn_key(model)
end

-- Supply editable defaults for a provider without reusing another service's key.
--@param index integer Provider index.
--@return table Fresh form values.
function M.defaults(index)
    local row = M.rows[index]
    local effort = (not row or row.gateway) and "default" or index == 2 and "on" or "high"
    return { protocol = row and row.protocol or "openai", endpoint = row and row.base .. row.path or "", effort = effort,
        variant = row and row.variant or "",
        model = row and row.model or "", context_window = row and row.context or 128000, api_key = "", max_tokens = 0 }
end

-- Thinking levels of one model served through Alibaba Cloud's OpenAI-compatible endpoint, which mixes families.
--@param name string Lower-case model identifier on the gateway.
--@return table Ordered protocol effort choices.
local function gateway_levels(name)
    if name:find("^qwen4") then return { "default", "off", "low", "high", "xhigh" } end
    if name == "qwen3.8-2.4t-a95b" then return { "default", "low", "medium", "high", "xhigh" } end
    if name:find("^qwen3%.8") or name:find("^qwen3%.6") then
        return { "default", "off", "low", "medium", "high", "xhigh" }
    end
    if name:find("^qwen") then return { "default" } end
    if name:find("^kimi/") then return { "default", "max" } end
    if name == "kimi-k3.1-pro" then return { "default", "low", "medium", "high", "max" } end
    if name:find("^kimi%-k3") then return { "default", "low", "high", "max" } end
    if name:find("glm%-5%.") then return { "default", "low", "high", "max" } end
    if name:find("minimax%-m4") or name:find("minimax%-m3%.1") then
        return { "default", "low", "medium", "high", "xhigh", "max" }
    end
    if name:find("^deepseek%-v4%.1%-flash") or name:find("^deepseek%-v4%-pro") then
        return { "default", "off", "low", "high", "max" }
    end
    if name:find("^deepseek%-v4%-flash") then return { "default", "low", "high", "max" } end
    return { "default" }
end

-- Enumerate controls for one service and model. Unknown compatible servers use their selected protocol.
--@param row table A saved profile or wire model with endpoint, model and protocol.
--@return table Stable identifiers in menu order. Default preserves the old wire behavior.
function M.efforts(row)
    local index, id = M.index(row), row.model or row.name
    local name = (id or ""):lower()
    if index == 1 then return { "default", "off", "low", "high", "max" } end
    if index == 2 then return { "default", "off", "on" } end
    if index == 3 then
        if name == "gpt-6-sol" or name == "gpt-6.1-terra" or name == "gpt-6-luna" then
            return { "default", "off", "low", "medium", "high", "xhigh", "max" }
        end
        return { "default", "low", "medium", "high", "xhigh", "max" }
    end
    if index == 4 then return { "default", "low", "medium", "high", "xhigh", "max" } end
    if index == 5 then
        if name == "gemini-helium" then return { "default", "minimal", "low", "medium", "high", "xhigh" } end
        if name == "gemini-4-neon" or name == "gemini-4-hydrogen" then return { "default", "low", "medium", "high", "xhigh" } end
        return { "default", "low", "medium", "high" }
    end
    if index == 6 then
        if name == "grok-4.3" then return { "default", "off", "low", "medium" } end
        if name == "grok-4.5" then return { "default", "low", "medium", "high" } end
        return { "default", "low", "medium", "high", "xhigh" }
    end
    if index == 7 then
        if always_thinks(index, id) then return { "default", "low", "medium", "high", "xhigh", "max" } end
        return { "default", "off", "on" }
    end
    if index == 8 then
        if always_thinks(index, id) then return { "default", "low", "high", "max" } end
        if name == "glm-5.2" then return { "default", "off", "high", "max" } end
        return { "default", "off", "on" }
    end
    if index == 9 then
        if name:find("^qwen4") then return { "default", "off", "low", "high", "xhigh" } end
        if name == "qwen3.8-2.4t-a95b" then return { "default", "low", "medium", "high", "xhigh" } end
        if name:find("^qwen3%.8") or name:find("^qwen3%.6") then
            return { "default", "off", "low", "medium", "high", "xhigh" }
        end
        if name:find("^qwen3%.7") then return { "default" } end
        return { "default", "low", "high", "xhigh" }
    end
    if index == 10 then
        if name == "kimi-for-coding-highspeed" then return { "default" } end
        if name == "kimi-k3.2-flash" then return { "default", "low", "medium", "high", "xhigh", "max" } end
        return { "default", "low", "high", "max" }
    end
    if index == 11 then
        return poe[id] and poe[id].levels or { "default" }
    end
    if index == 12 then return gateway_levels(name) end
    if index == M.custom then return M.custom_levels(row.effort_levels) or { "default" } end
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
    if choice == "off" or choice == "instant" then return valid.off and "off" or "default" end
    if choice == "minimal" then return valid.low and "low" or "default" end
    if choice == "low" or choice == "medium" or choice == "high" or choice == "on"
        or choice == "xhigh" or choice == "max" then
        return valid.high and "high" or valid.on and "on" or "default"
    end
    return "default"
end

-- Find the lightest reasoning for a short private request such as a permission review.
--@param row table Selected connection. A custom service keeps its default unless the user enabled a level.
--@return string Supported protocol value: off where thinking can stop, low where it cannot, otherwise default.
function M.light_effort(row)
    local index = M.index(row)
    if index == M.custom and M.effort(row) == "default" then return "default" end
    local name = (row.model or row.name or ""):lower()
    local preset = M.rows[index]
    local qwen = preset and (preset.title == "Qwen" or (preset.gateway and name:find("^qwen") ~= nil))
    -- Any level turns thinking on for Qwen, whose default leaves the choice to the model.
    if qwen then return "default" end
    local valid = {}
    for _, level in ipairs(M.efforts(row)) do valid[level] = true end
    return valid.off and "off" or valid.low and "low" or "default"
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
--@effect Adjusts token limit names and writes thinking levels or switches in each service's own fields.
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
        local record = poe[model.name or model.model]
        if not record or record.parameter == "" then return end
        if record.parameter == "enable_thinking" then body.enable_thinking = effort == "on"
        else body[record.parameter] = effort == "off" and "none" or effort end
        return
    end
    if row.gateway then
        if effort == "off" then body.enable_thinking = false
        elseif effort ~= "default" then
            if (model.name or model.model or ""):lower():find("^qwen") then body.enable_thinking = true end
            body.reasoning_effort = effort
        end
        return
    end
    if always_thinks(M.index(model), model.name or model.model) then
        -- These services reject a disabled thinking field, so the default sends nothing at all.
        if effort ~= "default" then
            if row.title == "GLM" then body.thinking = { type = "enabled" } end
            body.reasoning_effort = effort
        end
        return
    end
    if effort ~= "default" then
        if row.title == "Qwen" then body.enable_thinking = effort ~= "off" end
        if row.simple then body.thinking = { type = effort == "off" and "disabled" or "enabled" } end
        if effort == "off" then
            if row.off then body.reasoning_effort = row.off end
        elseif effort ~= "on" then body.reasoning_effort = effort end
    elseif row.simple and (row.title ~= "MiniMax" or model.name == "MiniMax-M3") then
        body.thinking = { type = "disabled" }
    end
end

return M
