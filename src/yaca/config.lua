--[[
Author: WaterRun
Date: 2026-12-15
File: config.lua
Description: Locates the portable data folder next to yaca.exe and loads or saves __yaca__/config.ini as a typed settings table.
]]

local native = require("yaca.native")
local catalog = require("yaca.providers.catalog")
local secret = require("yaca.secret")
local ini = require("yaca.ini")
local profiles = require("yaca.agent.permission")
local remote = require("yaca.remote")
local control = require("yaca.agent.control")
local http = require("yaca.http")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local appearance = require("yaca.ui.appearance")
local sound = require("yaca.sound")

local M = { shell_defaults = { "pwsh", "powershell", "cmd" }, styles = control.options.prompt_style }

M.REVIEW_SECONDS = 36
-- Compaction starts when a request is estimated to fill this share of the context window, in percent.
M.COMPACT_PERCENT = 75
M.LIMITS = { context_window = { 4096, 10000000 }, max_tokens = { 0, 1000000 }, timeout = { 10, 3600 },
    review_seconds = control.bounds.review_seconds, compact_percent = control.bounds.compact_percent,
    sub_limit = { 1, 5 }, sub_use = { 0, 4 }, recent_limit = { 1, 100 }, log_size = { 1, 1024 }, lua_timeout = { 1, 1800 }, lua_budget = { 1, 1000 },
    port = { 1, 65535 } }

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

-- Find the data folder beside the executable.
--@param none No arguments.
--@return string Absolute path of the __yaca__ folder (not created here).
--@error Raises the native error when the executable's location cannot be determined.
function M.data_dir()
    local current = require("yaca.datadir").current
    if current then return current.dir end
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

M.connection_fields = { protocol = "Protocol", endpoint = "Endpoint", model = "Name", api_key = "ApiKey", effort = "Effort",
    label = "Label", effort_levels = "EffortLevels", auto_endpoint = "AutoEndpoint",
    protected_key = "ProtectedKey", key_hint = "KeyHint", variant = "Variant",
    max_tokens = "MaxTokens", context_window = "ContextWindow", timeout = "TimeoutSeconds", proxy = "ProxyUrl" }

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

-- Read ordered alternatives, retaining the first model in the original Model and Network sections.
--@param document table Portable INI document.
--@return table Valid additional connection records.
local function alternatives(document)
    local list = {}
    for index = 2, integer(document, "Model", "Count", 1, 1, 128) do
        local name = "Connection." .. index
        local row = {}
        for key, field in pairs(M.connection_fields) do row[key] = ini.get(document, name, field) or "" end
        row.context_window = M.number("context_window", row.context_window) or 128000
        row.max_tokens = M.number("max_tokens", row.max_tokens) or 0
        row.timeout = M.number("timeout", row.timeout) or 300
        if row.protocol ~= "anthropic" then row.protocol = "openai" end
        if row.protected_key ~= "" then row.api_key = "" end
        list[#list + 1] = row
    end
    return list
end

M.symbols = { "/", ".", "?", ":", "!", "#" }

-- Validate an INI command prefix, accepting only the characters listed by the preferences form.
--@param value string|nil Configured marker.
--@return string Supported single character, defaulting to a slash.
function M.prefix(value)
    for _, symbol in ipairs(M.symbols) do if value == symbol then return symbol end end
    return "/"
end

-- Read the portable directory MRU without touching the paths on disk.
--@param document table Parsed INI.
--@return table Previously chosen absolute workspaces in usage order.
function M.folders(document)
    local list = {}
    for i = 1, 12 do
        local value = ini.get(document, "Workspaces", tostring(i))
        if value and util.is_absolute(value) then list[#list + 1] = value end
    end
    return list
end

-- Decode bookmark order without retaining private titles or workspace paths.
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

-- Project a syntactically valid portable INI into typed settings.
--@param data_dir string Absolute data folder.
--@param document table Ordered INI document.
--@param source string|nil Original bytes or nil for a new data folder.
--@return table Effective settings, keeping unknown keys and the previous on-disk revision.
local function read_settings(data_dir, document, source)
    local path = util.join(data_dir, "config.ini")
    local protocol = (ini.get(document, "Model", "Protocol") or "openai"):lower()
    if protocol ~= "anthropic" then protocol = "openai" end
    local permission = profiles.mode(ini.get(document, "Agent", "DefaultMode"))
    local rules = {}
    local defaults = profiles.matrix("standard")
    for _, key in ipairs(profiles.axes) do
        rules[key] = (ini.get(document, "Permission.User", key) or defaults[key]):lower()
    end
    local language = (ini.get(document, "Interface", "Language") or "auto"):lower()
    local remotes = remote.read(document)
    local configured = (ini.get(document, "Agent", "PromptStyle") or ""):lower()
    local style = M.styles[1]
    for _, name in ipairs(M.styles) do if name:lower() == configured then style = name break end end
    if language ~= "zh" and language ~= "en" then language = "auto" end
    local theme = (ini.get(document, "Interface", "Theme") or "time"):lower()
    local rotation = ini.get(document, "Log", "Rotation")
    if rotation ~= "hourly" and rotation ~= "size" then rotation = "daily" end
    if theme ~= "light" and theme ~= "dark" then theme = "time" end
    local tray = ini.get(document, "Interface", "SystemTray")
    local close = ini.get(document, "Interface", "CloseToTray")
    local hide = close == "1" or (close == nil and tray == nil and source == nil)
    local light_start, light_end = appearance.schedule(ini.get(document, "Interface", "LightStart") or appearance.default_start,
        ini.get(document, "Interface", "LightEnd") or appearance.default_end)
    local settings = {
        path = path,
        source = source,
        remotes = remotes,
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
        subagents = ini.get(document, "Subagents", "Enabled") ~= "0",
        sub_limit = integer(document, "Subagents", "Limit", 3, 1, 5),
        sub_use = integer(document, "Subagents", "Initiative", 2, 0, 4),
        sub_policy = ({ auto = "auto", inherit = "inherit", fixed = "fixed" })[ini.get(document, "Subagents", "Policy")] or "auto",
        sub_mode = profiles.mode(ini.get(document, "Subagents", "Mode") or "Readonly"),
        automatic = ini.get(document, "Updates", "Automatic") ~= "0",
        logging = ini.get(document, "Log", "Enabled") ~= "0",
        log_mode = rotation,
        log_size = integer(document, "Log", "SizeMB", 4, 1, 1024),
        backup = ini.get(document, "Backup", "Enabled") == "1",
        backup_dir = ini.get(document, "Backup", "Directory") or "C:\\YACABAK",
        prefix = M.prefix(ini.get(document, "Input", "CommandPrefix")),
        confirm_yolo = ini.get(document, "Agent", "ConfirmYolo") ~= "0",
        tray = tray == "1" or (tray == nil and hide),
        close_to_tray = hide,
        confirm_exit = ini.get(document, "Interface", "ConfirmExit") == "1",
        sidebar = ini.get(document, "Interface", "Navigation") ~= "0",
        nav_width = integer(document, "Interface", "NavWidth", 224, 174, 580),
        nav_rows = integer(document, "Interface", "RecentHeight", 0, 0, 1000),
        recent_limit = integer(document, "Interface", "RecentCount", 12, 1, 100),
        collapsed = integer(document, "Interface", "Collapsed", 0, 0, 7),
        marked = M.marks(ini.get(document, "Interface", "Marked")),
        folders = M.folders(document),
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
        data_dir = data_dir,
        document = document,
        protocol = protocol,
        variant = ini.get(document, "Model", "Variant") or "",
        effort = ini.get(document, "Model", "Effort") or "default",
        label = ini.get(document, "Model", "Label") or "", effort_levels = ini.get(document, "Model", "EffortLevels") or "",
        auto_endpoint = ini.get(document, "Model", "AutoEndpoint") == "0" and "0" or "1",
        endpoint = util.trim(ini.get(document, "Model", "Endpoint") or ""),
        model = util.trim(ini.get(document, "Model", "Name") or ""),
        api_key = (ini.get(document, "Model", "ProtectedKey") or "") == "" and util.trim(ini.get(document, "Model", "ApiKey") or "") or "",
        protected_key = ini.get(document, "Model", "ProtectedKey") or "",
        key_hint = ini.get(document, "Model", "KeyHint") or "",
        max_tokens = integer(document, "Model", "MaxTokens", 0, table.unpack(M.LIMITS.max_tokens)),
        context_window = integer(document, "Model", "ContextWindow", 128000, table.unpack(M.LIMITS.context_window)),
        permission = permission,
        default_mode = permission,
        mode_order = M.order(ini.get(document, "Agent", "ModeOrder"), profiles.order),
        alternatives = alternatives(document),
        user_rules = profiles.matrix("user", rules),
        user_prompt = (ini.get(document, "Permission.User", "SystemPrompt") or ""):gsub("%%0A", "\n"):gsub("%%25", "%%"),
        max_steps = integer(document, "Agent", "MaxSteps", 80, 1, 1000),
        review_seconds = integer(document, "Agent", "ReviewSeconds", M.REVIEW_SECONDS, table.unpack(M.LIMITS.review_seconds)),
        compact_percent = integer(document, "Agent", "CompactPercent", M.COMPACT_PERCENT, table.unpack(M.LIMITS.compact_percent)),
        workspace = util.trim(ini.get(document, "Agent", "Workspace") or ""),
        proxy = util.trim(ini.get(document, "Network", "ProxyUrl") or ""),
        timeout = integer(document, "Network", "TimeoutSeconds", 300, table.unpack(M.LIMITS.timeout)),
        language = language,
        theme = theme,
        light_start = light_start or appearance.default_start,
        light_end = light_end or appearance.default_end,
        animate = ini.get(document, "Interface", "Animate") ~= "0",
        sshd_port = integer(document, "SSHServer", "Port", 2222, table.unpack(M.LIMITS.port)),
        sshd_user = util.trim(ini.get(document, "SSHServer", "User") or ""),
        sshd_model = ini.get(document, "SSHServer", "ModelControl") ~= "0",
    }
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
    local document = settings.document and ini.parse(ini.serialize(settings.document)) or ini.new()
    ini.set(document, "Updates", "Automatic", settings.automatic == false and "0" or "1")
    if not preferences_only then
        ini.set(document, "Subagents", "Enabled", settings.subagents == false and "0" or "1")
        ini.set(document, "Subagents", "Limit", settings.sub_limit or 3)
        ini.set(document, "Subagents", "Initiative", settings.sub_use or 2)
        ini.set(document, "Subagents", "Policy", settings.sub_policy or "auto")
        ini.set(document, "Subagents", "Mode", settings.sub_mode == "standard" and "Std" or settings.sub_mode or "readonly")
        ini.set(document, "Yaca", "Format", "2")
        ini.set(document, "Log", "Enabled", settings.logging == false and "0" or "1")
        ini.set(document, "Log", "Rotation", settings.log_mode or "daily")
        ini.set(document, "Log", "SizeMB", settings.log_size or 4)
        ini.set(document, "Backup", "Enabled", settings.backup and "1" or "0")
        ini.set(document, "Backup", "Directory", settings.backup_dir or "C:\\YACABAK")
        remote.write(document, settings.remotes or {})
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
        ini.set(document, "Model", "Protocol", settings.protocol)
        if (settings.variant or "") ~= "" or ini.get(document, "Model", "Variant") then
            ini.set(document, "Model", "Variant", settings.variant or "")
        end
        if settings.effort ~= "default" or ini.get(document, "Model", "Effort") then
            ini.set(document, "Model", "Effort", settings.effort or "default")
        end
        ini.set(document, "Model", "Label", settings.label or "")
        ini.set(document, "Model", "EffortLevels", settings.effort_levels or "")
        ini.set(document, "Model", "AutoEndpoint", settings.auto_endpoint == "0" and 0 or 1)
        ini.set(document, "Model", "Endpoint", settings.endpoint)
        ini.set(document, "Model", "Name", settings.model)
        local protected = settings.protected_key or ""
        ini.set(document, "Model", "ApiKey", protected ~= "" and "" or settings.api_key)
        if protected ~= "" or ini.get(document, "Model", "ProtectedKey") then
            ini.set(document, "Model", "ProtectedKey", protected)
        end
        if (settings.key_hint or "") ~= "" or ini.get(document, "Model", "KeyHint") then
            ini.set(document, "Model", "KeyHint", settings.key_hint or "")
        end
        ini.set(document, "Model", "MaxTokens", settings.max_tokens)
        ini.set(document, "Model", "ContextWindow", settings.context_window)
        local others = settings.alternatives or {}
        local previous_count = integer(document, "Model", "Count", 1, 1, 128)
        ini.set(document, "Model", "Count", 1 + #others)
        for index = 2, math.max(1 + #others, previous_count) do
            local row = others[index - 1] or {}
            for key, field in pairs(M.connection_fields) do
                local section, value = "Connection." .. index, row[key] or ""
                if key == "api_key" and (row.protected_key or "") ~= "" then value = "" end
                if value ~= "" or (key ~= "protected_key" and key ~= "key_hint" and key ~= "variant") or ini.get(document, section, field) then
                    ini.set(document, section, field, value)
                end
            end
        end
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
        local marks = {}
        for hash in pairs(settings.marked or {}) do marks[#marks + 1] = hash end
        -- Write the user-visible order, retaining references whose XML is temporarily unavailable.
        --@param a string First conversation reference.
        --@param b string Second conversation reference.
        --@return boolean True when the first precedes the second.
        table.sort(marks, function(a, b)
            local x, y = tonumber(settings.marked[a]) or math.huge, tonumber(settings.marked[b]) or math.huge
            if x == y then return a < b end
            return x < y
        end)
        ini.set(document, "Interface", "Marked", table.concat(marks, ","))
        local folders = settings.folders or {}
        for i = 1, 12 do
            if folders[i] or ini.get(document, "Workspaces", tostring(i)) then
                ini.set(document, "Workspaces", tostring(i), folders[i] or "")
            end
        end
        ini.set(document, "Input", "ReverseEnter", settings.reverse and "1" or "0")
        ini.set(document, "Input", "Priority", table.concat(settings.order, ","))
        for _, key in ipairs(profiles.axes) do ini.set(document, "Permission.User", key, settings.user_rules[key]) end
        ini.set(document, "Permission.User", "SystemPrompt", (util.lf(settings.user_prompt):gsub("%%", "%%25"):gsub("\n", "%%0A")))
        ini.set(document, "Agent", "MaxSteps", settings.max_steps)
        ini.set(document, "Agent", "ReviewSeconds", settings.review_seconds or M.REVIEW_SECONDS)
        if (settings.compact_percent or M.COMPACT_PERCENT) ~= M.COMPACT_PERCENT or ini.get(document, "Agent", "CompactPercent") then
            ini.set(document, "Agent", "CompactPercent", settings.compact_percent or M.COMPACT_PERCENT)
        end
        ini.set(document, "Agent", "Workspace", settings.workspace)
        ini.set(document, "Network", "ProxyUrl", settings.proxy)
        ini.set(document, "Network", "TimeoutSeconds", settings.timeout)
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
        -- The temporary SSH server section appears once it has been used. Its password is never saved.
        if (settings.sshd_user or "") ~= "" or ini.get(document, "SSHServer", "Port") or settings.sshd_model == false
            or ini.get(document, "SSHServer", "ModelControl") then
            ini.set(document, "SSHServer", "Port", settings.sshd_port or 2222)
            ini.set(document, "SSHServer", "User", settings.sshd_user or "")
            ini.set(document, "SSHServer", "ModelControl", settings.sshd_model == false and "0" or "1")
        end
    end
    local source = settings.source
    local bytes = source and source ~= "" and ini.merge(source, document, fill) or ini.serialize(document, M.HEADER)
    if bytes == source then return true end
    -- Compare with the snapshot opened by this window before updating any preference.
    --@param none Uses the previous revision and newly rendered bytes.
    --@return boolean|nil True on publication.
    --@return string|nil Diagnostic on failure.
    --@effect Atomically writes the INI only when the previous revision is unchanged.
    local function publish()
        if source then
            local stat = native.fs_stat(settings.path)
            if not stat or stat.dir or stat.reparse or native.fs_read(settings.path, #source + 1) ~= source then
                return nil, "config.ini changed. Reopen yaca before saving settings."
            end
        end
        return native.fs_write(settings.path, bytes, not source)
    end
    local ok, err = native.fs_locked(settings.path .. ".lock", publish)
    if ok then settings.document, settings.source = ini.parse(bytes), bytes end
    return ok, err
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
--@return table Ordered private copies for the lifetime of the application window.
function M.profiles(settings)
    local rows = {}
    if M.is_configured(settings) then rows[1] = M.connection(settings) end
    for _, row in ipairs(settings.alternatives) do rows[#rows + 1] = M.connection(row) end
    return rows
end

-- Apply a new ordering or a single connection edit without changing other tabs' row identities.
--@param settings table Current preferences.
--@param rows table Proposed order of live row objects.
--@param edited table|nil Original row being edited.
--@param replacement table|nil Validated fields to apply to that row.
--@return boolean|nil True when published.
--@return string|nil Write or revision error.
--@effect Writes the first connection into Model and Network and clears removed alternatives.
function M.publish(settings, rows, edited, replacement)
    local values = {}
    for i, row in ipairs(rows) do values[i] = M.connection(row == edited and replacement or row) end
    local patch = values[1] or { protocol = "openai", endpoint = "", model = "", api_key = "", effort = "default", variant = "",
        timeout = 300, max_tokens = 0, context_window = 128000, proxy = "", protected_key = "", key_hint = "" }
    patch.label, patch.effort_levels, patch.auto_endpoint = patch.label or "", patch.effort_levels or "", patch.auto_endpoint or "1"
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

-- Identify unsupported configuration layouts without exposing any key values.
--@param bytes string Raw file contents.
--@return table|nil Validated document or nil for foreign, ambiguous or incompatible input.
--@return string|nil Diagnostic containing no configuration values.
local function validate(bytes)
    if not utf8.len(bytes) or bytes:find("[%z\1-\8\11\12\14-\31]") then return nil, "invalid UTF-8" end
    local document = ini.parse(bytes)
    if document.invalid then return nil, "line " .. document.invalid end
    local format = ini.get(document, "Yaca", "Format")
    if format and format ~= "2" then return nil, "unsupported format" end
    local known = { Model = true, Agent = true, Interface = true, Input = true, Updates = true,
        Network = true, Backup = true, Log = true, Remote = true, Lua = true, Sound = true, Prompt = true, SSHServer = true }
    local recognized = format or #document.order == 1
    for _, name in ipairs(document.order) do
        if name == "SSH" or name:match("^Model%.") or (name:match("^Permission%.") and name ~= "Permission.User") then return nil, "legacy profiles" end
        if known[name] or name == "Permission.User" then recognized = true end
    end
    if not recognized then return nil, "unrecognized sections" end
    return document
end

-- Check a complete INI text and build the settings it describes, keeping session passwords of unchanged remotes.
--@param settings table Current settings.
--@param bytes string Candidate config.ini bytes.
--@return table|nil Fresh settings.
--@return string|nil "invalid_ini" when the text is not a valid configuration.
local function candidate(settings, bytes)
    local doc = #bytes <= 1048576 and validate(bytes)
    if not doc or ini.get(doc, "Yaca", "Format") ~= "2" then return nil, "invalid_ini" end
    for _, field in ipairs({ { "Interface", "RecentCount", "recent_limit" }, { "Log", "SizeMB", "log_size" },
        { "Lua", "TimeoutSeconds", "lua_timeout" }, { "Lua", "InstructionMillions", "lua_budget" },
        { "Network", "TimeoutSeconds", "timeout" }, { "SSHServer", "Port", "port" } }) do
        local value = ini.get(doc, field[1], field[2])
        if value and not M.number(field[3], value) then return nil, "invalid_ini" end
    end
    for _, group in ipairs(doc.order) do
        if group == "Model" or group:match("^Connection%.%d+$") then
            for _, key in ipairs({ "context_window", "max_tokens", "timeout" }) do
                local value = ini.get(doc, group, M.connection_fields[key])
                if value and value ~= "" and not M.number(key, value) then return nil, "invalid_ini" end
            end
        end
    end
    for _, key in ipairs({ "Limit", "Initiative" }) do
        local value = ini.get(doc, "Subagents", key)
        if value and not M.number(key == "Limit" and "sub_limit" or "sub_use", value) then return nil, "invalid_ini" end
    end
    local fresh = read_settings(settings.data_dir, doc, bytes)
    for i, target in ipairs(fresh.remotes) do
        local old = settings.remotes[i]
        if old and old.kind == target.kind and old.host == target.host and old.port == target.port and
            old.alias == target.alias and old.user == target.user and old.fingerprint == target.fingerprint and
            old.key == target.key then target.secret = old.secret end
    end
    return fresh
end

-- Take over config.ini after it was changed outside yaca, for example in Notepad.
--@param settings table Live settings, updated in place.
--@return boolean|nil True when new settings were applied, false when the file is unchanged.
--@return string|nil "invalid_ini" or a read error when the file cannot be used; the old settings stay.
function M.adopt(settings)
    local bytes, err = native.fs_read(settings.path, 1048577)
    if not bytes then return nil, err end
    if bytes == settings.source then return false end
    local fresh, problem = candidate(settings, bytes)
    if not fresh then return nil, problem end
    for key, value in pairs(fresh) do settings[key] = value end
    return true
end

-- Replace config.ini with edited text, refusing when it changed on disk since it was read.
--@param settings table Live settings, updated in place on success.
--@param original string Bytes the edit started from.
--@param bytes string New file bytes.
--@return boolean|nil True after the file was written and loaded.
--@return string|nil User-facing error key or native diagnostic.
function M.replace(settings, original, bytes)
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
            return nil, "code_conflict"
        end
        return native.fs_write(settings.path, bytes, false)
    end
    local ok, err = native.fs_locked(settings.path .. ".lock", write)
    if not ok then return nil, err end
    for key, value in pairs(fresh) do settings[key] = value end
    return true
end

-- Examine a portable directory before creating any configuration or Context files.
--@param data_dir string Absolute application data directory.
--@param probe boolean|nil Read an existing configuration without initializing or saving any files.
--@return table|nil Initialized settings on success.
--@return string|nil Failure description or list of conflicting entries.
--@return table|nil Exact names eligible for a user-confirmed archive, never valid sibling data.
--@effect Unless probing, creates missing directories and fills absent INI keys in recognized profiles.
function M.load(data_dir, probe)
    local root = native.fs_stat(data_dir)
    if root and (root.reparse or not root.dir) then return nil, "Not a regular directory: " .. data_dir end
    if not root then
        if probe then return nil, "No data directory" end
        local made, reason = fsx.mkdirs(data_dir)
        if not made then return nil, reason end
    end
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
                    local recognized = #folders == 0
                    for _, volume in ipairs(folders) do
                        if volume.dir and (volume.name:match("^[A-Z]$") or volume.name == "UNC") then
                            if volume.reparse then return nil, "Unexpected link: CONTEXT\\" .. volume.name end
                            recognized = true
                        end
                    end
                    if not recognized then conflicts[#conflicts + 1] = item.name end
                end
            end
        elseif name ~= "agents.md" and name ~= "config.ini.lock" and name ~= "sshd_host_key" then
            extra[#extra + 1] = item.name
        end
    end
    if not known then conflicts = extra end
    if #conflicts > 0 then
        table.sort(conflicts)
        return nil, table.concat(conflicts, "\n") .. (why and (" (" .. why .. ")") or ""), conflicts
    end
    if probe and not doc then return nil, "No configuration" end
    local settings = read_settings(data_dir, doc or ini.new(), source)
    if settings.variant ~= "custom" then settings.endpoint = catalog.resolve(settings.endpoint, settings.protocol) end
    for _, row in ipairs(settings.alternatives) do
        if row.variant ~= "custom" then row.endpoint = catalog.resolve(row.endpoint, row.protocol) end
    end
    if probe then return settings end
    local ok, failure = native.fs_mkdir(util.join(data_dir, "CONTEXT"))
    if not ok then return nil, failure end
    ok, failure = M.save(settings, true)
    if not ok then return nil, failure end
    return settings
end

-- Move only the incompatible entries explicitly approved in the recovery prompt.
--@param data_dir string Portable folder checked by load.
--@param conflicts table Child names shown in the prompt.
--@return string|nil Full path of the new archive or nil on failure.
--@return string|nil Diagnostic including the recovery path after a partial move.
--@effect Creates a unique archive and moves entries without replacement. Never deletes any contents.
function M.archive(data_dir, conflicts)
    local root = util.join(data_dir, "Archive")
    local ok, reason = native.fs_mkdir(root)
    if not ok then return nil, reason end
    local info = native.fs_stat(root)
    if not info or info.reparse or not info.dir then return nil, "Invalid Archive directory" end
    local path = util.join(root, os.date("%Y%m%d-%H%M%S-") .. util.hex(native.random_bytes(4)))
    if native.fs_stat(path) then return nil, "Archive already exists" end
    ok, reason = native.fs_mkdir(path)
    if not ok then return nil, reason end
    for _, name in ipairs(conflicts) do
        local from = util.join(data_dir, name)
        info = native.fs_stat(from)
        if name:find("[\\/:]") or name == "." or name == ".." or name:lower() == "archive"
            or not info or info.reparse then return nil, "Cannot archive " .. name .. "\n" .. path end
        ok, reason = native.fs_rename(from, util.join(path, name))
        if not ok then return nil, reason .. "\n" .. path end
    end
    return path
end

-- Describe incomplete model configuration without treating a local keyless server as an error.
--@param settings table Editable or active connection.
--@return string|nil Translation key for the missing detail, nil for a usable connection.
function M.missing(settings)
    if not M.is_configured(settings) then return "missing_model" end
    if not http.parse_url(settings.endpoint) then return "bad_address" end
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
--@error Rejects use of an unopened protected record, including unknown formats.
function M.model(settings)
    return {
        protocol = settings.protocol,
        variant = settings.variant,
        endpoint = catalog.endpoint(settings),
        effort_levels = settings.effort_levels, auto_endpoint = settings.auto_endpoint,
        name = settings.model,
        api_key = assert(secret.peek(settings), "API key is locked"),
        max_tokens = settings.max_tokens,
        effort = catalog.effort(settings),
        proxy = http.parse_proxy(settings.proxy),
        timeout_ms = settings.timeout * 1000,
    }
end

return M
