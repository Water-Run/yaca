--[[
Author: WaterRun
Date: 2026-12-30
File: main.lua
Description: Entry point of yaca.exe. Starts the window application, or one of the built-in self-tests, and turns any startup failure into a message box because the program has no console.
]]

local native = require("yaca.native")

-- LuaInstaller supplies UTF-8 arguments directly for the GUI subsystem.
local argv = arg

-- A script of the lua tool may wait for a slow server as long as it takes. Everything else must not.
native.fs_guard_network(argv[1] ~= "--lua-stdio")

-- Redirectable commands expose a small public summary without opening model connections.
local query = argv[1] == "--data" and argv[3] or argv[1]
if query == "--version" or query == "--help" or query == "--status" or query == "--commands" then
    local control = require("yaca.agent.control")
    local version = require("yaca.app").VERSION
    if query == "--help" then
        io.write("yaca.exe [--data FOLDER] [WORKSPACE] | --version | --status [--json] | --commands [FILTER] | --page NAME\n",
            table.concat(control.page_names(), " "), "\n")
    elseif query == "--version" then io.write("yaca ", version, " x86\n")
    else
        -- Find the data folder the way a normal start does, honoring --data, but never create one.
        local place = require("yaca.datadir").locate(argv, true)
        if not place then os.exit(1) end
        if #argv > 2 or argv[1] ~= query or argv[2] == "--data" then os.exit(2) end
        local config = require("yaca.config")
        local settings = config.load(place.dir, true)
        if not settings or control.mode(settings.control_mode) == "off" then os.exit(1) end
        if argv[1] == "--commands" then
            require("yaca.i18n").choose(settings.language, native.sys_info().ui_language)
            io.write(require("yaca.commands").reference(settings.prefix, argv[2]), "\n")
        elseif argv[2] == "--json" then
            local json = require("yaca.json")
            io.write(json.encode({ version = version, platform = "x86", lua = native.lua_release,
                access = settings.control_mode, style = settings.prompt_style, prefix = settings.prefix,
                lua_tool = settings.lua_enabled, default_mode = settings.default_mode,
                review_seconds = settings.review_seconds, connections = #config.profiles(settings),
                actions = json.array(control.actions(settings)), pages = json.array(settings.control_mode == "control"
                    and control.page_names() or {}) }), "\n")
        elseif argv[2] then os.exit(2)
        else
            io.write("yaca ", version, " x86\n", native.lua_release, "\naccess=", settings.control_mode,
                "\nstyle=", settings.prompt_style, "\nlua_tool=", tostring(settings.lua_enabled), "\n")
        end
    end
    io.flush()
    os.exit(0)
end

-- A script worker consumes a complete bounded snapshot. Never open a model, dialog or configuration here.
if argv[1] == "--lua-stdio" then
    local source = io.stdin:read(2097153) or ""
    if #source > 2097152 or source:find("%z") then os.exit(2) end
    local budget = math.tointeger(tonumber(argv[2]) or 200)
    local proxy
    if argv[5] == "--proxy-header" then
        local header, body = source:match("^([^\r\n]*)\r?\n(.*)$")
        local encoded = header and header:match("^%-%-yaca%-proxy:([%x]*)$")
        if not encoded or #encoded % 2 ~= 0 then os.exit(2) end
        source = body
        local bytes = {}
        for pair in encoded:gmatch("..") do bytes[#bytes + 1] = string.char(tonumber(pair, 16)) end
        proxy = table.concat(bytes)
    end
    local flushed = native.now_ms()
    -- Pass printed lines on while the script runs.
    --@param line string Text without a line end.
    --@return nil No return value.
    --@effect Writes to standard output and empties its buffer about ten times a second.
    local function on_print(line)
        io.stdout:write(line, "\n")
        if ((native.now_ms() - flushed) & 0xffffffff) >= 100 then
            io.stdout:flush()
            flushed = native.now_ms()
        end
    end
    local ok, output, failed = pcall(require("yaca.agent.tools").lua.run,
        { workspace = native.fs_cwd(), lua_budget = budget, lua_libraries = argv[3] == "extended",
            lua_seconds = math.tointeger(tonumber(argv[4])), proxy = proxy, on_print = on_print },
        { code = source })
    io.stdout:write(tostring(output))
    io.stdout:flush()
    os.exit(ok and not failed and 0 or 1)
end

-- Dispatch to the application or a self-test according to the command line.
--@param none Uses the enclosing argv table.
--@return integer Process exit code.
--@effect Runs the user interface or a self-test.
local function main()
    -- A test must never initialize, display or rewrite the user's portable settings.
    if argv[1] == "--selftest-ui" then
        local util = require("yaca.util")
        local path = util.join(argv[2] or "selftest", "profile-" .. util.hex(native.random_bytes(8)))
        require("yaca.datadir").locate({ "--data", path })
    elseif not (argv[1] or ""):match("^%-%-selftest%-") then
        -- The data, the workspace or the program itself can be on a network drive, which administrators do not see.
        native.proc_network_drives()
        require("yaca.datadir").locate(argv)
    end
    local app = require("yaca.app")
    local command = argv[1]
    if command == "--selftest-ui" then
        return require("yaca.selftest").ui(app, argv[2] or "selftest")
    elseif command == "--selftest-net" then
        return require("yaca.selftest").net(argv[2] or "https://www.lua.org/", argv[3] or "net-report.txt", argv[4])
    elseif command == "--selftest-agent" then
        return require("yaca.selftest").agent(argv[2], argv[3] or "openai", argv[4] or "selftest-agent", argv[5] or "agent-report.txt")
    elseif command == "--selftest-core" then
        return require("yaca.selftest").core(argv[2] or "selftest-core", argv[3] or "core-report.txt")
    end
    -- Files and folders named on the command line belong to the folder that the program was started in.
    if (argv[1] or ""):sub(1, 2) ~= "--" then
        for index, value in ipairs(argv) do argv[index] = native.fs_full_path(value) or value end
    end
    native.fs_leave_cwd()
    return app.run(argv)
end

-- Add a traceback to a startup error.
--@param message any Error value.
--@return string Message with traceback.
local function traceback(message)
    return debug.traceback(tostring(message), 2)
end

local ok, result = xpcall(main, traceback)
if not ok then
    pcall(native.ui_message, 0, "yaca", "yaca could not start:\n\n" .. tostring(result), "error")
    os.exit(1)
end
os.exit(math.tointeger(result) or 0)
