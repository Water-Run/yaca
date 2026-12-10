--[[
Author: WaterRun
Date: 2026-12-10
File: config.lua
Description: Locates the portable data folder next to yaca.exe and loads or saves __yaca__/config.ini as a typed settings table.
]]

local native = require("yaca.native")
local ini = require("yaca.ini")
local http = require("yaca.http")
local util = require("yaca.util")
local fsx = require("yaca.fsx")

local M = {}

M.HEADER = "yaca settings. Edit here or through the Settings dialog. Keep this file private: it holds your API key."

-- Find the data folder beside the executable.
--@param none No arguments.
--@return string Absolute path of the __yaca__ folder (not created here).
--@error Raises the native error when the executable's location cannot be determined.
function M.data_dir()
    local exe = assert(native.fs_exe_path())
    return util.join(util.dirname(exe), "__yaca__")
end

-- Read an integer setting with bounds.
--@param document table INI document.
--@param section string Section name.
--@param key string Key name.
--@param default integer Value when missing or invalid.
--@param minimum integer Lowest accepted value.
--@param maximum integer Highest accepted value.
--@return integer Setting value.
local function integer(document, section, key, default, minimum, maximum)
    local value = math.tointeger(tonumber(ini.get(document, section, key) or ""))
    if not value or value < minimum or value > maximum then return default end
    return value
end

-- Load settings, creating the data folder when needed.
--@param data_dir string Absolute data folder path.
--@return table Settings table; missing or invalid values get defaults.
--@effect Attempts to create the data and sessions folders; unreadable settings use defaults.
function M.load(data_dir)
    fsx.mkdirs(data_dir)
    fsx.mkdirs(util.join(data_dir, "sessions"))
    local path = util.join(data_dir, "config.ini")
    local text = fsx.stat(path) and fsx.read_text(path) or ""
    local document = ini.parse(text or "")
    local protocol = (ini.get(document, "Model", "Protocol") or "openai"):lower()
    if protocol ~= "anthropic" then protocol = "openai" end
    local permission = (ini.get(document, "Agent", "Permission") or "standard"):lower()
    if permission ~= "readonly" then permission = "standard" end
    local language = (ini.get(document, "Interface", "Language") or "auto"):lower()
    if language ~= "zh" and language ~= "en" then language = "auto" end
    return {
        path = path,
        data_dir = data_dir,
        document = document,
        protocol = protocol,
        endpoint = util.trim(ini.get(document, "Model", "Endpoint") or ""),
        model = util.trim(ini.get(document, "Model", "Name") or ""),
        api_key = util.trim(ini.get(document, "Model", "ApiKey") or ""),
        max_tokens = integer(document, "Model", "MaxTokens", 0, 0, 1000000),
        context_window = integer(document, "Model", "ContextWindow", 128000, 4096, 10000000),
        permission = permission,
        max_steps = integer(document, "Agent", "MaxSteps", 80, 1, 1000),
        workspace = util.trim(ini.get(document, "Agent", "Workspace") or ""),
        proxy = util.trim(ini.get(document, "Network", "ProxyUrl") or ""),
        timeout = integer(document, "Network", "TimeoutSeconds", 300, 10, 3600),
        language = language,
    }
end

-- Save settings in the existing key order, including unknown keys.
--@param settings table Settings table from load.
--@return boolean|nil True on success, nil on failure.
--@return string|nil Error message on failure.
--@effect Replaces config.ini and installs the new INI document in settings on success.
function M.save(settings)
    local document = settings.document and ini.parse(ini.serialize(settings.document)) or ini.new()
    ini.set(document, "Model", "Protocol", settings.protocol)
    ini.set(document, "Model", "Endpoint", settings.endpoint)
    ini.set(document, "Model", "Name", settings.model)
    ini.set(document, "Model", "ApiKey", settings.api_key)
    ini.set(document, "Model", "MaxTokens", settings.max_tokens)
    ini.set(document, "Model", "ContextWindow", settings.context_window)
    ini.set(document, "Agent", "Permission", settings.permission)
    ini.set(document, "Agent", "MaxSteps", settings.max_steps)
    ini.set(document, "Agent", "Workspace", settings.workspace)
    ini.set(document, "Network", "ProxyUrl", settings.proxy)
    ini.set(document, "Network", "TimeoutSeconds", settings.timeout)
    ini.set(document, "Interface", "Language", settings.language)
    local ok, err = native.fs_write(settings.path, ini.serialize(document, M.HEADER))
    if ok then settings.document = document end
    return ok, err
end

-- Tell whether the model connection is filled in.
--@param settings table Settings table.
--@return boolean True when endpoint and model name are set.
function M.is_configured(settings)
    return settings.endpoint ~= "" and settings.model ~= ""
end

-- Derive the model call settings used by yaca.model.
--@param settings table Settings table.
--@return table Model settings with protocol, endpoint, name, api_key, max_tokens, proxy and timeout_ms.
function M.model(settings)
    return {
        protocol = settings.protocol,
        endpoint = settings.endpoint,
        name = settings.model,
        api_key = settings.api_key,
        max_tokens = settings.max_tokens,
        proxy = http.parse_proxy(settings.proxy),
        timeout_ms = settings.timeout * 1000,
    }
end

return M
