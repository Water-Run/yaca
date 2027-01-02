--[[
Author: WaterRun
Date: 2027-01-01
File: config.lua
Description: Locates the portable data folder next to yaca.exe and loads or saves __yaca__/config.ini as a typed settings table.
]]

local native = require("yaca.native")
local media = require("yaca.media")
local catalog = require("yaca.providers.catalog")
local secret = require("yaca.secret")
local ini = require("yaca.ini")
local profiles = require("yaca.agent.permission")
local control = require("yaca.agent.control")
local http = require("yaca.http")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local appearance = require("yaca.ui.appearance")
local sound = require("yaca.sound")

local M = { shell_defaults = { "pwsh", "powershell", "cmd" }, styles = control.options.prompt_style }

M.FORMAT = "1"
M.MAX_CONNECTIONS = 128
M.REVIEW_SECONDS = 36
-- Compaction starts when a request is estimated to fill this share of the context window, in percent.
M.COMPACT_PERCENT = 75
-- Model replies in one turn. Only a hand-written line in the file changes it.
M.MAX_STEPS = 300
M.LIMITS = { context_window = { 4096, 10000000 }, max_tokens = { 0, 1000000 }, timeout = { 10, 3600 },
    review_seconds = control.bounds.review_seconds, compact_percent = control.bounds.compact_percent,
    recent_limit = { 1, 100 }, log_size = { 1, 1024 }, lua_timeout = { 1, 1800 }, lua_budget = { 1, 1000 },
    steps = { 1, 1000 }, volume = { 0, 100 }, scale = control.bounds.text_scale,
    nav_width = control.bounds.nav_width, nav_rows = control.bounds.nav_rows, collapsed = { 0, 7 },
    date_style = control.bounds.date_style, message_date = { 1, 3 } }

-- Parse an explicit decimal value using the bounds shared by settings and the INI reader.
--@param key string Numeric model or network setting.
--@param text string User-entered field contents.
--@return integer|nil Parsed value within bounds, or nil for invalid input.
function M.number(key, text)
    local range = M.LIMITS[key]
    local value = math.tointeger(tonumber(util.trim(text):match("^%d+$") or ""))
    if range and value and value >= range[1] and value <= range[2] then return value end
    return nil
end

M.HEADER = "yaca settings. Edit here or through the Settings dialog. Keep this file private: it holds your API key."

-- Parse a permutation of all allowed choices, ignoring a malformed order as a unit.
--@param value string|nil Comma-separated keys from the INI file.
--@param defaults table|nil Required set in fallback order, defaulting to the three send actions.
--@return table Valid permutation or a fresh copy of the defaults.
function M.order(value, defaults)
    defaults = defaults or { "guide", "insert", "queue" }
    local seen, modes, allowed = {}, {}, {}
    for _, key in ipairs(defaults) do allowed[key] = true end
    for key in ((value or "") .. ","):gmatch("([^,]*),") do
        local name = util.trim(key):lower()
        if seen[name] or not allowed[name] then break end
        modes[#modes + 1], seen[name] = name, true
    end
    if #modes == #defaults and select(2, value:gsub(",", "")) == #defaults - 1 then return modes end
    return { table.unpack(defaults) }
end

-- Use the startup location when one was selected, otherwise default to the portable folder.
--@param none No arguments.
--@return string Absolute data path, without creating any file.
--@error Raises the native error when the executable's location cannot be determined.
function M.data_dir()
    if M.location then return M.location.dir end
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

-- Read the number of model replies that one turn may take.
--@param document table INI document.
--@return integer Limit chosen in the file, by default M.MAX_STEPS.
local function max_steps(document)
    local value = integer(document, "Agent", "MaxSteps", M.MAX_STEPS, 1, 1000)
    -- 80 was the default at first and was written into every file, whether or not anybody had chosen it.
    return value == 80 and M.MAX_STEPS or value
end

M.connection_fields = { protocol = "Protocol", endpoint = "Endpoint", model = "Name", api_key = "ApiKey", effort = "Effort",
    label = "Label", effort_levels = "EffortLevels", auto_endpoint = "AutoEndpoint",
    protected_key = "ProtectedKey", key_hint = "KeyHint", variant = "Variant",
    max_tokens = "MaxTokens", context_window = "ContextWindow", timeout = "TimeoutSeconds" }

-- Copy only fields belonging to one connection. No other private preference enters a model row.
--@param source table Connection or complete settings record.
--@return table Independent connection values.
function M.connection(source)
    local row = {}
    for key in pairs(M.connection_fields) do row[key] = source[key] end
    row.effort = row.effort or "default"
    row.label, row.effort_levels = row.label or "", row.effort_levels or ""
    row.auto_endpoint = row.auto_endpoint == "0" and "0" or "1"
    row.variant = row.variant or ""
    row.protected_key, row.key_hint = row.protected_key or "", row.key_hint or ""
    if row.protected_key ~= "" then row.api_key = "" end
    return row
end

local connection_order = { "label", "protocol", "endpoint", "model", "variant", "auto_endpoint", "effort",
    "effort_levels", "context_window", "max_tokens", "timeout", "protected_key", "key_hint", "api_key" }
local connection_defaults = { protocol = "openai", endpoint = "", model = "", variant = "", auto_endpoint = "1",
    effort = "default", effort_levels = "", context_window = 128000, max_tokens = 0, timeout = 300,
    protected_key = "", key_hint = "", api_key = "", label = "" }

-- Read every numbered connection through the same field map, including the first one.
--@param document table Validated application INI.
--@param index integer Position in the connection list.
--@return table Independent profile with typed limits and a normalized preset endpoint.
local function read_connection(document, index)
    local section, row = "Connection." .. index, {}
    for _, key in ipairs(connection_order) do
        local value = ini.get(document, section, M.connection_fields[key])
        local default = connection_defaults[key]
        if type(default) == "number" then value = value and M.number(key, value) end
        row[key] = value or default
    end
    if row.variant ~= "custom" then row.endpoint = catalog.resolve(row.endpoint, row.protocol) end
    return row
end

-- Publish the actual ordered profiles, without an empty slot or a second copy of the network settings.
--@param document table Editable copy of the settings document.
--@param settings table Active primary settings and ordered additional connections.
--@return nil No return value.
--@effect Drops surplus numbered sections and eliminates empty or superseded credentials.
local function write_connections(document, settings)
    local others = settings.alternatives or {}
    local size = #others + 1
    if #others == 0 then
        size = 0
        for key, default in pairs(connection_defaults) do
            if (settings[key] or default) ~= default then size = 1 break end
        end
    end
    ini.prune(document, "Connection.", size)
    for index = 1, size do
        local row = index == 1 and settings or others[index - 1]
        for _, key in ipairs(connection_order) do
            local value = row[key] or connection_defaults[key]
            if key == "api_key" and (row.protected_key or "") ~= "" then value = "" end
            ini.set(document, "Connection." .. index, M.connection_fields[key], value ~= "" and value or nil)
        end
        ini.set(document, "Connection." .. index, "ProxyUrl", nil)
    end
end

M.symbols = { "/", ".", "?", ":", "!", "#" }

-- Validate an INI command prefix, accepting only the characters listed by the preferences form.
--@param value string|nil Configured marker.
--@return string Supported single character, defaulting to a slash.
function M.prefix(value)
    for _, symbol in ipairs(M.symbols) do if value == symbol then return symbol end end
    return "/"
end

-- Expand an explicitly relative same-volume path. Absolute paths never acquire a new owner.
--@param value string Stored preference, possibly relative to the removable data volume.
--@param letter string|nil Current removable volume letter.
--@param previous string|nil Last known letter for a profile copied to fixed storage.
--@param data string|nil Profile used to check legacy same-drive mirrors.
--@return string Absolute workspace, or an empty selection for ambiguous locations.
--@effect Looks up an older mirror only for legacy absolute paths on removable profiles.
local function read_workspace(value, letter, previous, data)
    if value:sub(1, 2) == "~\\" then
        local drive = letter or previous
        if not drive or not drive:match("^[A-Z]$") then return "" end
        return util.canonical(drive .. ":" .. value:sub(2))
    end
    if letter and value:sub(1, 2):upper() == letter .. ":" then return "" end
    if letter and not previous and data and value:match("^%a:\\") then
        -- A legacy last-folder entry has no volume ownership. Never follow a recycled letter
        -- automatically if a matching drive-relative history is also present.
        local relative = require("yaca.sessions").mirror(letter .. value:sub(2))
        if relative and native.fs_stat(util.join(data, "CONTEXT\\" .. relative)) then return "" end
    end
    return value
end

-- Store only a directory on the removable data volume relative to that volume.
--@param path string Live path or empty selection.
--@param drive string|nil Removable drive letter.
--@return string Portable INI spelling or the original absolute path.
local function write_workspace(path, drive)
    if drive and path:sub(1, 3):upper() == drive .. ":\\" then return "~" .. path:sub(3) end
    return path
end

-- Read recent workspaces without probing the previous computer's drive letters.
--@param document table Parsed INI.
--@param letter string|nil Current removable data drive.
--@param data string|nil Current profile for resolving legacy entries.
--@return table Previously chosen absolute workspaces in usage order.
--@effect Checks ambiguous legacy entries against this profile's mirror only.
function M.folders(document, letter, data)
    local list = {}
    for i = 1, 12 do
        local value = ini.get(document, "Workspaces", tostring(i))
        if value then value = read_workspace(value, letter, ini.get(document, "Workspaces", "Drive"), data) end
        if value and util.is_absolute(value) then list[#list + 1] = value end
    end
    return list
end

-- Decode bookmark or archive order without retaining private titles or workspace paths.
--@param text string|nil Comma-separated stable conversation references.
--@return table One-based display ranks by uppercase reference, ignoring malformed or duplicate entries.
function M.marks(text)
    local result, next_rank = {}, 1
    for hash in (text or ""):gmatch("[^,]+") do
        local key = hash:upper()
        if #key == 16 and key:match("^%x+$") and not result[key] then
            result[key], next_rank = next_rank, next_rank + 1
        end
    end
    return result
end

-- Encode bookmarks or archived conversations in rank order.
--@param ranks table|nil Ranks by stable conversation reference.
--@return string Comma-separated references, including those whose XML is temporarily unavailable.
local function ranked(ranks)
    local list = {}
    for hash in pairs(ranks or {}) do list[#list + 1] = hash end
    -- Keep the user-visible order, with the reference as a stable tie-breaker.
    --@param a string First conversation reference.
    --@param b string Second conversation reference.
    --@return boolean True when the first precedes the second.
    table.sort(list, function(a, b)
        local x, y = tonumber(ranks[a]) or math.huge, tonumber(ranks[b]) or math.huge
        if x == y then return a < b end
        return x < y
    end)
    return table.concat(list, ",")
end

-- Project a syntactically valid portable INI into typed settings.
--@param data_dir string Absolute data folder.
--@param document table Ordered INI document.
--@param source string|nil Original bytes or nil for a new data folder.
--@return table Effective settings, keeping unknown keys and the previous on-disk revision.
local function read_settings(data_dir, document, source)
    local path = util.join(data_dir, "config.ini")
    local drive = require("yaca.sessions").portable_drive
    if drive and data_dir:sub(1, 2):upper() ~= drive .. ":" then drive = nil end
    local permission = profiles.mode(ini.get(document, "Agent", "DefaultMode"))
    local rules = {}
    local defaults = profiles.matrix("standard")
    for _, key in ipairs(profiles.axes) do
        rules[key] = (ini.get(document, "Permission.User", key) or defaults[key]):lower()
    end
    local language = (ini.get(document, "Interface", "Language") or "auto"):lower()
    local configured = (ini.get(document, "Agent", "PromptStyle") or ""):lower()
    local style = M.styles[1]
    for _, name in ipairs(M.styles) do if name:lower() == configured then style = name break end end
    if language ~= "zh" and language ~= "en" then language = "auto" end
    local theme = (ini.get(document, "Interface", "Theme") or "time"):lower()
    local rotation = ini.get(document, "Log", "Rotation")
    if rotation ~= "hourly" and rotation ~= "size" then rotation = "daily" end
    if theme ~= "light" and theme ~= "dark" then theme = "time" end
    local engine = (ini.get(document, "Web", "SearchEngine") or "auto"):lower()
    if engine ~= "anysearch" and engine ~= "tavily" then engine = "auto" end
    local remote = (ini.get(document, "Web", "FetchRemote") or "auto"):lower()
    if remote ~= "off" and remote ~= "jina" and remote ~= "anysearch" and remote ~= "tavily" then remote = "auto" end
    local light_start, light_end = appearance.schedule(ini.get(document, "Interface", "LightStart") or appearance.default_start,
        ini.get(document, "Interface", "LightEnd") or appearance.default_end)
    local settings = {
        path = path,
        source = source,
        prompt_style = style,
        control_mode = control.mode(ini.get(document, "Agent", "ApplicationAccess")),
        control_modes = ini.get(document, "Agent", "ApplicationModes") == "1",
        shell_order = M.order(ini.get(document, "Agent", "ShellOrder"), M.shell_defaults),
        lua_enabled = ini.get(document, "Lua", "OfferTool") ~= "0",
        sound_enabled = ini.get(document, "Sound", "Enabled") ~= "0",
        sound_volume = integer(document, "Sound", "Volume", 70, 0, 100),
        lua_libraries = ini.get(document, "Lua", "Libraries") ~= "0",
        lua_timeout = integer(document, "Lua", "TimeoutSeconds", 30, 1, 1800),
        lua_budget = integer(document, "Lua", "InstructionMillions", 200, 1, 1000),
        web_search = ini.get(document, "Web", "SearchTool") ~= "0",
        web_fetch = ini.get(document, "Web", "FetchTool") ~= "0",
        web_engine = engine,
        web_remote = remote,
        web_anysearch_key = util.trim(ini.get(document, "Web", "AnySearchKey") or ""),
        web_anysearch_protected = util.trim(ini.get(document, "Web", "AnySearchProtectedKey") or ""),
        web_anysearch_hint = util.trim(ini.get(document, "Web", "AnySearchKeyHint") or ""),
        web_tavily_key = util.trim(ini.get(document, "Web", "TavilyKey") or ""),
        web_tavily_protected = util.trim(ini.get(document, "Web", "TavilyProtectedKey") or ""),
        web_tavily_hint = util.trim(ini.get(document, "Web", "TavilyKeyHint") or ""),
        web_jina_key = util.trim(ini.get(document, "Web", "JinaKey") or ""),
        web_jina_protected = util.trim(ini.get(document, "Web", "JinaProtectedKey") or ""),
        web_jina_hint = util.trim(ini.get(document, "Web", "JinaKeyHint") or ""),
        automatic = ini.get(document, "Updates", "Automatic") ~= "0",
        logging = ini.get(document, "Log", "Enabled") ~= "0",
        log_mode = rotation,
        log_size = integer(document, "Log", "SizeMB", 4, 1, 1024),
        backup = ini.get(document, "Backup", "Enabled") == "1",
        backup_dir = ini.get(document, "Backup", "Directory") or "C:\\YACABAK",
        prefix = M.prefix(ini.get(document, "Input", "CommandPrefix")),
        confirm_yolo = ini.get(document, "Agent", "ConfirmYolo") ~= "0",
        tray = ini.get(document, "Interface", "SystemTray") ~= "0",
        close_to_tray = ini.get(document, "Interface", "CloseToTray") ~= "0",
        confirm_exit = ini.get(document, "Interface", "ConfirmExit") == "1",
        sidebar = ini.get(document, "Interface", "Navigation") ~= "0",
        nav_width = integer(document, "Interface", "NavWidth", 224, 174, 580),
        nav_rows = integer(document, "Interface", "RecentHeight", 0, 0, 1000),
        recent_limit = integer(document, "Interface", "RecentCount", 12, 1, 100),
        collapsed = integer(document, "Interface", "Collapsed", 0, 0, 7),
        marked = M.marks(ini.get(document, "Interface", "Marked")),
        archived = M.marks(ini.get(document, "Interface", "Archived")),
        folders = M.folders(document, drive, data_dir),
        portable_drive = drive,
        reverse = ini.get(document, "Input", "ReverseEnter") == "1",
        order = M.order(ini.get(document, "Input", "Priority")),
        latest = "",
        text_scale = integer(document, "Interface", "TextScale", 100, 80, 150),
        clock12 = ini.get(document, "Interface", "Clock") == "12",
        date_style = integer(document, "Interface", "DateStyle", 1, 1, 4),
        message_date = integer(document, "Interface", "MessageDate", 1, 1, 3),
        stamp_right = ini.get(document, "Interface", "MessageTime") == "right",
        reasoning_open = ini.get(document, "Interface", "Reasoning") == "expanded",
        high_contrast = ini.get(document, "Interface", "HighContrast") == "1",
        prefer_sans = ini.get(document, "Interface", "PreferSans") ~= "0",
        prefer_mono = ini.get(document, "Interface", "PreferMono") ~= "0",
        viewer_highlight = ini.get(document, "Interface", "ViewerHighlight") ~= "0",
        guide_auto_turn = ini.get(document, "Interface", "GuideAutoTurn") ~= "0",
        data_dir = data_dir,
        document = document,
        permission = permission,
        default_mode = permission,
        mode_order = M.order(ini.get(document, "Agent", "ModeOrder"), profiles.order),
        alternatives = {},
        user_rules = profiles.matrix("user", rules),
        user_prompt = (ini.get(document, "Permission.User", "SystemPrompt") or ""):gsub("%%0A", "\n"):gsub("%%25", "%%"),
        max_steps = max_steps(document),
        review_seconds = integer(document, "Agent", "ReviewSeconds", M.REVIEW_SECONDS, table.unpack(M.LIMITS.review_seconds)),
        compact_percent = integer(document, "Agent", "CompactPercent", M.COMPACT_PERCENT, table.unpack(M.LIMITS.compact_percent)),
        workspace = read_workspace(util.trim(ini.get(document, "Agent", "Workspace") or ""),
            drive, ini.get(document, "Workspaces", "Drive"), data_dir),
        language = language,
        theme = theme,
        light_start = light_start or appearance.default_start,
        light_end = light_end or appearance.default_end,
        animate = ini.get(document, "Interface", "Animate") ~= "0",
    }
    for key, value in pairs(read_connection(document, 1)) do settings[key] = value end
    for index = 2, ini.count(document, "Connection.", M.MAX_CONNECTIONS) or 0 do
        settings.alternatives[index - 1] = read_connection(document, index)
    end
    local proxy = ini.get(document, "Network", "ProxyUrl")
    if proxy == nil then proxy = ini.get(document, "Connection.1", "ProxyUrl") end
    settings.proxy = util.trim(proxy or "")
    settings.prompt_rules = {}
    for _, rule in ipairs(require("yaca.agent.prompt").RULES) do
        local value = ini.get(document, "Prompt", sound.key(rule[1]))
        if value == nil then settings.prompt_rules[rule[1]] = rule[2] else settings.prompt_rules[rule[1]] = value ~= "0" end
    end
    for _, event in ipairs(sound.events) do
        local value = ini.get(document, "Sound", sound.key(event))
        if value == nil then settings["sound_" .. event] = not sound.quiet[event]
        else settings["sound_" .. event] = value ~= "0" end
    end
    return settings
end

local sections = { Yaca = true, Updates = true, Agent = true, Interface = true, Input = true, Workspaces = true,
    Sound = true, Prompt = true, ["Permission.User"] = true, Lua = true, Web = true, Log = true,
    Network = true, Backup = true }
local flags = { Agent = { "ApplicationModes", "ConfirmYolo" }, Lua = { "OfferTool", "Libraries" },
    Web = { "SearchTool", "FetchTool" },
    Updates = { "Automatic" }, Backup = { "Enabled" }, Log = { "Enabled" }, Input = { "ReverseEnter" },
    Interface = { "SystemTray", "CloseToTray", "ConfirmExit", "Navigation", "Animate",
        "HighContrast", "PreferSans", "PreferMono", "ViewerHighlight", "GuideAutoTurn" } }

-- Identify unsupported configuration layouts without exposing any key values.
--@param bytes string Raw file contents.
--@return table|nil Validated document or nil for foreign, ambiguous or incompatible input.
--@return string|nil Diagnostic containing no configuration values.
local function validate(bytes)
    if #bytes > 1048576 then return nil, "configuration exceeds 1 MiB" end
    if not utf8.len(bytes) or bytes:find("[%z\1-\8\11\12\14-\31]") then return nil, "invalid UTF-8" end
    local document = ini.parse(bytes)
    if document.invalid then return nil, "line " .. document.invalid end
    if ini.get(document, "Yaca", "Format") ~= M.FORMAT then return nil, "unsupported format" end
    for _, name in ipairs(document.order) do
        if name ~= "" and not sections[name] and not name:match("^Connection%.") then
            return nil, "unknown section"
        end
    end
    for section, keys in pairs(flags) do
        for _, key in ipairs(keys) do
            local value = ini.get(document, section, key)
            if value and value ~= "1" and value ~= "0" then return nil, "invalid switch" end
        end
    end
    for _, name in ipairs({ "AnySearch", "Tavily", "Jina" }) do
        local plain = ini.get(document, "Web", name .. "Key") or ""
        local protected = ini.get(document, "Web", name .. "ProtectedKey") or ""
        if plain ~= "" and protected ~= "" then return nil, "ambiguous credentials" end
        if protected ~= "" and (secret.mode({ protected_key = protected }) ~= "windows"
            and secret.mode({ protected_key = protected }) ~= "password") then return nil, "invalid web key" end
    end
    local size = ini.count(document, "Connection.", M.MAX_CONNECTIONS)
    if not size then return nil, "invalid profile numbering" end
    for index = 1, size do
        local group = "Connection." .. index
        local protocol = ini.get(document, group, "Protocol") or "openai"
        if protocol ~= "openai" and protocol ~= "anthropic" then return nil, "invalid protocol" end
        local auto = ini.get(document, group, "AutoEndpoint")
        if auto and auto ~= "0" and auto ~= "1" then return nil, "invalid endpoint switch" end
        if (ini.get(document, group, "ProtectedKey") or "") ~= "" and (ini.get(document, group, "ApiKey") or "") ~= "" then
            return nil, "ambiguous credentials"
        end
        for _, key in ipairs({ "context_window", "max_tokens", "timeout" }) do
            local value = ini.get(document, group, M.connection_fields[key])
            if value and not M.number(key, value) then return nil, "invalid connection limit" end
        end
    end
    for _, field in ipairs({ { "Interface", "RecentCount", "recent_limit" }, { "Log", "SizeMB", "log_size" },
        { "Interface", "TextScale", "scale" }, { "Interface", "DateStyle", "date_style" },
        { "Interface", "MessageDate", "message_date" }, { "Interface", "NavWidth", "nav_width" },
        { "Interface", "RecentHeight", "nav_rows" }, { "Interface", "Collapsed", "collapsed" },
        { "Agent", "MaxSteps", "steps" }, { "Sound", "Volume", "volume" },
        { "Lua", "TimeoutSeconds", "lua_timeout" }, { "Lua", "InstructionMillions", "lua_budget" },
        { "Agent", "CompactPercent", "compact_percent" }, { "Agent", "ReviewSeconds", "review_seconds" } }) do
        local value = ini.get(document, field[1], field[2])
        if value and not M.number(field[3], value) then return nil, "invalid numeric setting" end
    end
    return document
end

-- Expand the same-volume preferences when the data moves but the project stays on its original drive.
--@param bytes string Original profile, including any comments and unrelated settings.
--@param letter string Original removable drive letter used to expand the Context mirror.
--@return string|nil Valid transferred configuration or nil if either version is invalid.
function M.expand_workspaces(bytes, letter)
    local doc = validate(bytes)
    if not doc then return nil end
    for i = 0, 12 do
        local group, key = i == 0 and "Agent" or "Workspaces", i == 0 and "Workspace" or tostring(i)
        local path = ini.get(doc, group, key)
        if path and path:sub(1, 2) == "~\\" then
            ini.set(doc, group, key, read_workspace(path, letter))
        end
    end
    if ini.get(doc, "Workspaces", "Drive") then ini.set(doc, "Workspaces", "Drive", nil) end
    local result = ini.merge(bytes, doc, false)
    if validate(result) then return result end
end

-- Settings as they were last read or saved, for a start after config.ini was damaged.
local COPY = "config.last.ini"

-- Keep the copy equal to config.ini, so that it never holds a key that the user has removed.
--@param settings table Live settings with their current source.
--@return nil No return value.
--@effect Replaces the copy when it differs. A failure is left for the next save, because config.ini itself is in order.
local function mirror(settings)
    local path = util.join(settings.data_dir, COPY)
    if native.fs_read(path, 1048577) ~= settings.source then native.fs_write(path, settings.source) end
end


-- Name the file in an error of Windows. Whoever changed an option does not know which file is meant.
--@param err any Error of a write.
--@param path string Settings file.
--@return any The error, with the path on a line of its own when Windows reported it.
local function named(err, path)
    return tostring(err):find("Windows error", 1, true) and err .. "\n" .. path or err
end

-- Save settings in the existing key order, including unknown keys.
--@param settings table Settings table from load.
--@param fill boolean|nil Only supplement missing defaults during startup.
--@param preferences_only boolean|nil Restrict background writes to the update keys.
--@return boolean|nil True on success, nil on failure.
--@return string|nil Error message on failure.
--@effect Replaces config.ini and installs the new INI document in settings on success.
function M.save(settings, fill, preferences_only)
    -- After a factory reset or a move of the data folder nothing may be written until the restart.
    if settings.frozen then return true end
    if not media.attached(settings.data_dir, settings.data_identity) then return nil, media.error() end
    if #(settings.alternatives or {}) >= M.MAX_CONNECTIONS then
        return nil, "Too many profiles."
    end
    local document = settings.source and ini.parse(settings.source) or ini.new()
    ini.set(document, "Yaca", "Format", M.FORMAT)
    ini.set(document, "Updates", "Automatic", settings.automatic == false and "0" or "1")
    if not preferences_only then
        ini.set(document, "Log", "Enabled", settings.logging == false and "0" or "1")
        ini.set(document, "Log", "Rotation", settings.log_mode or "daily")
        ini.set(document, "Log", "SizeMB", settings.log_size or 4)
        ini.set(document, "Backup", "Enabled", settings.backup and "1" or "0")
        ini.set(document, "Backup", "Directory", settings.backup_dir or "C:\\YACABAK")
        ini.set(document, "Agent", "PromptStyle", settings.prompt_style or "Codewhale")
        ini.set(document, "Agent", "ApplicationAccess", control.mode(settings.control_mode))
        ini.set(document, "Agent", "ApplicationModes", settings.control_modes and "1" or "0")
        ini.set(document, "Agent", "ShellOrder", table.concat(settings.shell_order or M.shell_defaults, ","))
        ini.set(document, "Lua", "OfferTool", settings.lua_enabled == false and "0" or "1")
        ini.set(document, "Sound", "Enabled", settings.sound_enabled == false and "0" or "1")
        ini.set(document, "Sound", "Volume", settings.sound_volume or 70)
        for _, event in ipairs(sound.events) do
            ini.set(document, "Sound", sound.key(event), settings["sound_" .. event] == false and "0" or "1")
        end
        for _, rule in ipairs(require("yaca.agent.prompt").RULES) do
            local chosen = settings.prompt_rules and settings.prompt_rules[rule[1]]
            if chosen == nil then chosen = rule[2] end
            ini.set(document, "Prompt", sound.key(rule[1]), chosen and "1" or "0")
        end
        ini.set(document, "Lua", "Libraries", settings.lua_libraries == false and "0" or "1")
        ini.set(document, "Lua", "TimeoutSeconds", settings.lua_timeout or 30)
        ini.set(document, "Lua", "InstructionMillions", settings.lua_budget or 200)
        ini.set(document, "Web", "SearchTool", settings.web_search == false and "0" or "1")
        ini.set(document, "Web", "FetchTool", settings.web_fetch == false and "0" or "1")
        ini.set(document, "Web", "SearchEngine", settings.web_engine or "auto")
        ini.set(document, "Web", "FetchRemote", settings.web_remote or "auto")
        ini.set(document, "Web", "AnySearchKey", settings.web_anysearch_key or "")
        ini.set(document, "Web", "AnySearchProtectedKey", settings.web_anysearch_protected or "")
        ini.set(document, "Web", "AnySearchKeyHint", settings.web_anysearch_hint or "")
        ini.set(document, "Web", "TavilyKey", settings.web_tavily_key or "")
        ini.set(document, "Web", "TavilyProtectedKey", settings.web_tavily_protected or "")
        ini.set(document, "Web", "TavilyKeyHint", settings.web_tavily_hint or "")
        ini.set(document, "Web", "JinaKey", settings.web_jina_key or "")
        ini.set(document, "Web", "JinaProtectedKey", settings.web_jina_protected or "")
        ini.set(document, "Web", "JinaKeyHint", settings.web_jina_hint or "")
        ini.set(document, "Network", "ProxyUrl", (settings.proxy and settings.proxy ~= "") and settings.proxy or nil)
        write_connections(document, settings)
        ini.set(document, "Agent", "ModeOrder", table.concat(settings.mode_order or profiles.order, ","))
        local mode = settings.default_mode or "standard"
        ini.set(document, "Agent", "DefaultMode", mode == "standard" and "Std" or mode:sub(1, 1):upper() .. mode:sub(2))
        ini.set(document, "Input", "CommandPrefix", M.prefix(settings.prefix))
        ini.set(document, "Agent", "ConfirmYolo", settings.confirm_yolo == false and "0" or "1")
        ini.set(document, "Interface", "SystemTray", settings.tray and "1" or "0")
        ini.set(document, "Interface", "CloseToTray", settings.close_to_tray and "1" or "0")
        ini.set(document, "Interface", "ConfirmExit", settings.confirm_exit and "1" or "0")
        ini.set(document, "Interface", "Navigation", settings.sidebar == false and "0" or "1")
        ini.set(document, "Interface", "NavWidth", settings.nav_width or 224)
        ini.set(document, "Interface", "RecentHeight", settings.nav_rows or 0)
        ini.set(document, "Interface", "RecentCount", settings.recent_limit or 12)
        ini.set(document, "Interface", "Collapsed", settings.collapsed or 0)
        ini.set(document, "Interface", "Marked", ranked(settings.marked))
        if next(settings.archived or {}) or ini.get(document, "Interface", "Archived") then
            ini.set(document, "Interface", "Archived", ranked(settings.archived))
        end
        local folders = settings.folders or {}
        if settings.portable_drive and not fill then ini.set(document, "Workspaces", "Drive", settings.portable_drive) end
        for i = 1, 12 do
            if folders[i] or ini.get(document, "Workspaces", tostring(i)) then
                ini.set(document, "Workspaces", tostring(i), write_workspace(folders[i] or "", settings.portable_drive))
            end
        end
        ini.set(document, "Input", "ReverseEnter", settings.reverse and "1" or "0")
        ini.set(document, "Input", "Priority", table.concat(settings.order, ","))
        for _, key in ipairs(profiles.axes) do ini.set(document, "Permission.User", key, settings.user_rules[key]) end
        ini.set(document, "Permission.User", "SystemPrompt", (util.lf(settings.user_prompt):gsub("%%", "%%25"):gsub("\n", "%%0A")))
        if settings.max_steps ~= M.MAX_STEPS or ini.get(document, "Agent", "MaxSteps") then
            ini.set(document, "Agent", "MaxSteps", settings.max_steps)
        end
        ini.set(document, "Agent", "ReviewSeconds", settings.review_seconds or M.REVIEW_SECONDS)
        if (settings.compact_percent or M.COMPACT_PERCENT) ~= M.COMPACT_PERCENT or ini.get(document, "Agent", "CompactPercent") then
            ini.set(document, "Agent", "CompactPercent", settings.compact_percent or M.COMPACT_PERCENT)
        end
        ini.set(document, "Agent", "Workspace", write_workspace(settings.workspace, settings.portable_drive))
        ini.set(document, "Interface", "Language", settings.language)
        ini.set(document, "Interface", "Theme", settings.theme or "time")
        ini.set(document, "Interface", "LightStart", settings.light_start or appearance.default_start)
        ini.set(document, "Interface", "LightEnd", settings.light_end or appearance.default_end)
        ini.set(document, "Interface", "Animate", settings.animate == false and "0" or "1")
        ini.set(document, "Interface", "TextScale", settings.text_scale or 100)
        ini.set(document, "Interface", "Clock", settings.clock12 and 12 or 24)
        ini.set(document, "Interface", "DateStyle", settings.date_style or 1)
        ini.set(document, "Interface", "MessageDate", settings.message_date or 1)
        ini.set(document, "Interface", "MessageTime", settings.stamp_right and "right" or "beside")
        ini.set(document, "Interface", "Reasoning", settings.reasoning_open and "expanded" or "collapsed")
        ini.set(document, "Interface", "HighContrast", settings.high_contrast and "1" or "0")
        ini.set(document, "Interface", "PreferSans", settings.prefer_sans == false and "0" or "1")
        ini.set(document, "Interface", "PreferMono", settings.prefer_mono == false and "0" or "1")
        ini.set(document, "Interface", "ViewerHighlight", settings.viewer_highlight == false and "0" or "1")
        ini.set(document, "Interface", "GuideAutoTurn", settings.guide_auto_turn == false and "0" or "1")
    end
    local source = settings.source
    local bytes = source and source ~= "" and ini.merge(source, document, fill) or ini.serialize(document, M.HEADER)
    if bytes == source then return true end
    local verified, cause = validate(bytes)
    if not verified then return nil, cause end
    -- Compare with the snapshot opened by this window before updating any preference.
    --@param none Uses the previous revision and newly rendered bytes.
    --@return boolean|nil True on publication.
    --@return string|nil Diagnostic on failure.
    --@effect Atomically writes the INI only when the previous revision is unchanged.
    local function publish()
        if not media.attached(settings.data_dir, settings.data_identity) then return nil, media.error() end
        if source then
            local stat = native.fs_stat(settings.path)
            if not stat or stat.dir or stat.reparse or native.fs_read(settings.path, #source + 1) ~= source then
                return nil, fsx.differs(settings.path, "config.ini changed. Reopen yaca before saving settings.")
            end
        end
        return native.fs_write(settings.path, bytes, not source, source and native.sha256(source))
    end
    local ok, err = native.fs_locked(settings.path .. ".lock", publish)
    if ok then
        settings.document, settings.source = verified, bytes
        mirror(settings)
    end
    return ok, not ok and named(err, settings.path) or nil
end

-- Publish one validated set of preferences, keeping the previous values on any write failure.
--@param settings table Current live preferences and portable revision.
--@param changes table Replacement values for this operation only.
--@return boolean|nil True on success.
--@return string|nil Write or revision error.
--@effect Atomically replaces the INI before updating the shared in-memory table.
function M.change(settings, changes)
    local candidate = {}
    for key, value in pairs(settings) do candidate[key] = value end
    for key, value in pairs(changes) do candidate[key] = value end
    local ok, err = M.save(candidate)
    if not ok then return nil, err end
    for key, value in pairs(candidate) do settings[key] = value end
    return true
end

-- Create one stable object per connection for tab and combo selection, even for identical model names.
--@param settings table Loaded preferences.
--@param previous table|nil Existing live rows when adopting an external edit.
--@return table Ordered connection objects, preserving uniquely matched delivery targets.
--@effect Refreshes non-routing fields of retained objects only.
function M.profiles(settings, previous)
    local rows = {}
    if M.is_configured(settings) then rows[1] = M.connection(settings) end
    for _, row in ipairs(settings.alternatives) do rows[#rows + 1] = M.connection(row) end
    if not previous then return rows end

    -- Reconcile both sides one-to-one. Credentials, proxy and the resolved endpoint
    -- belong to a route. Labels distinguish two aliases of the same service.
    --@param values table Connection list in display order.
    --@return table Private lookup of route and alias to a unique row or false.
    local function unique(values)
        local result = {}
        for _, row in ipairs(values) do
            local key = catalog.key(row, true) .. (row.label or "")
            if result[key] == nil then result[key] = row else result[key] = false end
        end
        return result
    end
    local prior, current = unique(previous), unique(rows)
    for index, row in ipairs(rows) do
        local key = catalog.key(row, true) .. row.label
        local old = prior[key]
        if old and current[key] == row then
            for field in pairs(M.connection_fields) do old[field] = row[field] end
            rows[index] = old
        end
    end
    return rows
end

-- Apply a new ordering or a single connection edit without changing other tabs' row identities.
--@param settings table Current preferences.
--@param rows table Proposed order of live row objects.
--@param edited table|nil Original row being edited.
--@param replacement table|nil Validated fields to apply to that row.
--@return boolean|nil True when published.
--@return string|nil Write or revision error.
--@effect Rewrites one ordered connection list and retires deleted entries after a successful save.
function M.publish(settings, rows, edited, replacement)
    local values, found = {}, false
    for i, row in ipairs(rows) do
        if row == edited then found = true end
        values[i] = M.connection(row == edited and replacement or row)
    end
    if edited and not found then return nil, "Connection changed. Reopen the editor." end
    local patch = values[1] or M.connection(connection_defaults)
    patch.alternatives = {}
    for i = 2, #values do patch.alternatives[i - 1] = values[i] end
    local ok, err = M.change(settings, patch)
    if not ok then return nil, err end
    if edited then
        if edited.protected_key ~= replacement.protected_key then secret.forget(edited) end
        for field in pairs(M.connection_fields) do edited[field] = replacement[field] end
    end
    return true
end

-- Validate the complete INI text before preparing a replacement for the live settings.
--@param settings table Current settings.
--@param bytes string Candidate config.ini bytes.
--@return table|nil Fresh settings.
--@return string|nil "invalid_ini" when the text is not a valid configuration.
local function candidate(settings, bytes)
    local doc = validate(bytes)
    if not doc then return nil, "invalid_ini" end
    local fresh = read_settings(settings.data_dir, doc, bytes)
    fresh.data_identity = settings.data_identity
    return fresh
end

-- Take over config.ini after it was changed outside yaca, for example in Notepad.
--@param settings table Live settings, updated in place.
--@return boolean|nil True when new settings were applied, false when the file is unchanged.
--@return string|nil "invalid_ini" or a read error when the file cannot be used; the old settings stay.
function M.adopt(settings)
    if not media.attached(settings.data_dir, settings.data_identity) then return nil, media.error() end
    local bytes, err = native.fs_read(settings.path, 1048577)
    if not bytes then return nil, err end
    if bytes == settings.source then return false end
    local fresh, problem = candidate(settings, bytes)
    if not fresh then return nil, problem end
    for key, value in pairs(fresh) do settings[key] = value end
    mirror(settings)
    return true
end

-- Replace config.ini with edited text, refusing when it changed on disk since it was read.
--@param settings table Live settings, updated in place on success.
--@param original string Bytes the edit started from.
--@param bytes string New file bytes.
--@return boolean|nil True after the file was written and loaded.
--@return string|nil User-facing error key or native diagnostic.
function M.replace(settings, original, bytes)
    if not media.attached(settings.data_dir, settings.data_identity) then return nil, media.error() end
    if settings.source ~= original then return nil, "code_conflict" end
    local fresh, problem = candidate(settings, bytes)
    if not fresh then return nil, problem end
    -- Recheck the exact file under the exclusive lock to protect concurrent portable instances.
    --@param none Captures the fixed path and the two checked generations.
    --@return boolean|nil True if the file was replaced.
    --@return string|nil User-facing error key or native diagnostic.
    --@effect Rejects replaced links and never writes an unrelated file.
    local function write()
        local stat = native.fs_stat(settings.path)
        if not stat or stat.dir or stat.reparse or native.fs_read(settings.path, #original + 1) ~= original then
            return nil, fsx.differs(settings.path, "code_conflict")
        end
        return native.fs_write(settings.path, bytes, false, native.sha256(original))
    end
    local ok, err = native.fs_locked(settings.path .. ".lock", write)
    if not ok then return nil, err end
    for key, value in pairs(fresh) do settings[key] = value end
    mirror(settings)
    return true
end

-- Identify the actual incompatible entry, including the bytes of an ordinary file.
--@param path string Direct child of the profile or the newly created archive.
--@return string|nil Kind and revision, nil for a link, missing or unreadable object.
--@effect Reads file contents in bounded blocks, or directory metadata only.
local function archive_revision(path)
    local entry = native.fs_stat(path)
    if not entry or entry.reparse then return nil end
    if entry.dir then
        local identity = native.fs_identity(path)
        return identity and "D" .. identity .. entry.stamp
    end
    local digest, selection = native.fs_snapshot(path)
    return digest and "F" .. selection .. digest
end

-- Examine a portable directory before creating any configuration or Context files.
--@param data_dir string Absolute application data directory.
--@param probe boolean|nil Read an existing configuration without initializing or saving any files.
--@return table|nil Initialized settings on success.
--@return string|nil Failure description or list of conflicting entries.
--@return table|nil Ordered conflicts with the root identity and each entry's confirmed revision.
--@effect Unless probing, creates missing directories and fills absent INI keys in recognized profiles.
function M.load(data_dir, probe)
    local root = native.fs_stat(data_dir)
    if root and (root.reparse or not root.dir) then return nil, "Not a regular directory: " .. data_dir end
    if not root then
        if probe then return nil, "No data directory" end
        local made, reason = fsx.mkdirs(data_dir)
        if not made then return nil, reason end
    end
    local identity, failure = native.fs_identity(data_dir)
    if not identity then return nil, failure end
    if not media.attached(data_dir, identity) then return nil, media.error() end
    local entries, err = native.fs_list(data_dir)
    if not entries then return nil, err end
    local conflicts, extra, known, source, doc, why = {}, {}, false
    for _, item in ipairs(entries) do
        local name = item.name:lower()
        if name == "config.ini" or name == "context" or name == "archive" or name == "sessions" or name == "log" then
            if item.reparse then return nil, "Unexpected link: " .. item.name end
            if name == "log" then
                if not item.dir then return nil, "LOG must be a directory" end
                known = true
            elseif name == "config.ini" then
                known = true
                if not item.dir then
                    local truncated
                    source, truncated = native.fs_read(util.join(data_dir, item.name), 1024 * 1024)
                    if not source then return nil, truncated end
                    if truncated then why = "over 1 MiB" else doc, why = validate(source) end
                end
                if not doc then conflicts[#conflicts + 1] = item.name end
            elseif name == "sessions" then
                known = true
                local files, failure
                if item.dir then
                    files, failure = native.fs_list(util.join(data_dir, item.name))
                    if not files then return nil, failure end
                end
                if not files or #files > 0 then conflicts[#conflicts + 1] = item.name end
            elseif name == "archive" then
                if not item.dir then return nil, "Archive must be a directory" end
            else
                known = true
                if not item.dir then
                    conflicts[#conflicts + 1] = item.name
                else
                    local folders, failure = native.fs_list(util.join(data_dir, item.name))
                    if not folders then return nil, failure end
                    local recognized, non_lock = false, 0
                    for _, volume in ipairs(folders) do
                        -- Ignore an empty .workspace-lock file left behind in an otherwise empty CONTEXT directory.
                        if not volume.dir and not volume.reparse and volume.name:lower() == ".workspace-lock" and volume.size == 0 then
                            -- Ignored internal lock placeholder.
                        else
                            non_lock = non_lock + 1
                            -- Same-drive history is stored under "~" even before a new letter is known.
                            if volume.dir and (volume.name:match("^[A-Z]$") or volume.name == "UNC" or volume.name == "~") then
                                if volume.reparse then return nil, "Unexpected link: CONTEXT\\" .. volume.name end
                                recognized = true
                            end
                        end
                    end
                    if non_lock == 0 then recognized = true end
                    if not recognized then conflicts[#conflicts + 1] = item.name end
                end
            end
        elseif name ~= "agents.md" and name ~= "config.ini.lock" and name ~= COPY then
            extra[#extra + 1] = item.name
        end
    end
    if not known then conflicts = extra end
    if #conflicts > 0 then
        table.sort(conflicts)
        conflicts.root, conflicts.revisions = identity, {}
        for _, name in ipairs(conflicts) do
            local revision = archive_revision(util.join(data_dir, name))
            if not revision then return nil, "Cannot verify " .. name end
            conflicts.revisions[name] = revision
            if name:lower() == "config.ini" then
                local bytes, more = native.fs_read(util.join(data_dir, COPY), 1024 * 1024)
                conflicts.copy = bytes and not more and validate(bytes) and bytes or nil
            end
        end
        return nil, table.concat(conflicts, "\n") .. (why and (" (" .. why .. ")") or ""), conflicts
    end
    if probe and not doc then return nil, "No configuration" end
    local settings = read_settings(data_dir, doc or ini.new(), source)
    settings.data_identity = identity
    if not media.attached(data_dir, identity) then return nil, media.error() end
    if probe then return settings end
    local ok, failure = native.fs_mkdir(util.join(data_dir, "CONTEXT"))
    if not ok then return nil, failure end
    ok, failure = M.save(settings, true)
    if not ok then return nil, failure end
    -- Keep the fallback for a later copy to fixed storage current after a drive-letter change.
    local drive = ini.get(settings.document, "Workspaces", "Drive")
    if drive and settings.portable_drive and drive ~= settings.portable_drive then
        local changed = ini.parse(settings.source)
        ini.set(changed, "Workspaces", "Drive", settings.portable_drive)
        ok, failure = M.replace(settings, settings.source, ini.merge(settings.source, changed, false))
        if not ok then return nil, failure end
    end
    mirror(settings)
    return settings
end

-- Put the last good settings in the place of a damaged file that has been archived.
--@param data_dir string Portable folder checked by load.
--@param bytes string Validated copy from the startup check.
--@return boolean|nil True on success.
--@return string|nil Diagnostic on failure.
--@effect Creates config.ini and never replaces an existing one.
function M.restore(data_dir, bytes) return native.fs_write(util.join(data_dir, "config.ini"), bytes, true) end

-- Move only the incompatible entries explicitly approved in the recovery prompt.
--@param data_dir string Portable folder checked by load.
--@param conflicts table Child names, revisions and root identity from the startup prompt.
--@return string|nil Full path of the new archive or nil on failure.
--@return string|nil Diagnostic including the recovery path after a partial move.
--@effect Creates a unique archive and moves entries without replacement. Never deletes any contents.
function M.archive(data_dir, conflicts)
    if not conflicts.root or native.fs_identity(data_dir) ~= conflicts.root then return nil, media.error() end
    -- A valid restored profile must not be moved on the authority of the old prompt.
    local _, _, current = M.load(data_dir, true)
    if not current or current.root ~= conflicts.root or #current ~= #conflicts then return nil, "archive_changed" end
    for i, name in ipairs(current) do
        if conflicts[i] ~= name or conflicts.revisions[name] ~= current.revisions[name] then
            return nil, "archive_changed"
        end
    end
    local root = util.join(data_dir, "Archive")
    local ok, reason = native.fs_mkdir(root)
    if not ok then return nil, reason end
    local info = native.fs_stat(root)
    if not info or info.reparse or not info.dir then return nil, "Invalid Archive directory" end
    local path = util.join(root, os.date("%Y%m%d-%H%M%S-") .. util.hex(native.random_bytes(4)))
    if native.fs_stat(path) then return nil, "Archive already exists" end
    ok, reason = native.fs_mkdir(path, true)
    if not ok then return nil, reason end
    local moved = {}
    -- Restore only entries that have not changed since the archive operation moved them.
    --@param failure string Diagnostic for the first failed move or verification.
    --@return nil Always indicates failure.
    --@return string Diagnostic and location of any retained archive.
    --@effect Reverses moves without overwriting newly created profile contents.
    local function undo(failure)
        for i = #moved, 1, -1 do
            local name = moved[i]
            local saved = util.join(path, name)
            if native.fs_identity(data_dir) ~= conflicts.root or archive_revision(saved) ~= conflicts.revisions[name]
                or not native.fs_rename(saved, util.join(data_dir, name)) then
                return nil, failure .. "\n" .. path
            end
        end
        return nil, failure
    end
    for _, name in ipairs(conflicts) do
        local from = util.join(data_dir, name)
        if name:find("[\\/:]") or name == "." or name == ".." or name:lower() == "archive"
            or native.fs_identity(data_dir) ~= conflicts.root then return undo("Cannot archive " .. name) end
        if archive_revision(from) ~= conflicts.revisions[name] then return undo("archive_changed") end
        local saved = util.join(path, name)
        ok, reason = native.fs_rename(from, saved)
        if not ok then return undo(reason) end
        moved[#moved + 1] = name
        if archive_revision(saved) ~= conflicts.revisions[name] then return undo("archive_changed") end
    end
    return path
end

-- Describe incomplete model configuration without treating a local keyless server as an error.
--@param settings table Editable or active connection.
--@return string|nil Translation key for the missing detail, nil for a usable connection.
function M.missing(settings)
    if not M.is_configured(settings) then return "missing_model" end
    if not http.parse_url(settings.endpoint) then return "bad_address" end
    if http.parse_proxy(settings.proxy) == false then return "invalid_proxy" end
    if secret.mode(settings) == "invalid" then return "key_invalid" end
    if catalog.index(settings) ~= catalog.custom and (settings.api_key or "") == "" and
        (settings.protected_key or "") == "" then return "missing_key" end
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
--@error Rejects malformed proxies and unopened protected records, including unknown formats.
function M.model(settings)
    local proxy = http.parse_proxy(settings.proxy)
    assert(proxy ~= false, "Invalid HTTP proxy.")
    return {
        protocol = settings.protocol,
        variant = settings.variant,
        endpoint = catalog.endpoint(settings),
        effort_levels = settings.effort_levels, auto_endpoint = settings.auto_endpoint,
        name = settings.model,
        api_key = assert(secret.peek(settings), "API key is locked"),
        max_tokens = settings.max_tokens,
        effort = catalog.effort(settings),
        proxy = proxy,
        timeout_ms = settings.timeout * 1000,
    }
end

return M
