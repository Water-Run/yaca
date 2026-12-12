--[[
Author: WaterRun
Date: 2026-12-12
File: main.lua
Description: Entry point of yaca.exe. Starts the window application, or one of the built-in self-tests, and turns any startup failure into a message box because the program has no console.
]]

local native = require("yaca.native")

-- LuaInstaller supplies UTF-8 arguments directly for the GUI subsystem.
local argv = arg

-- Redirectable commands expose a small public summary without opening model connections.
if argv[1] == "--version" or argv[1] == "--help" or argv[1] == "--status" then
    local control = require("yaca.agent.control")
    local version = require("yaca.app").VERSION
    if argv[1] == "--help" then
        io.write("yaca.exe [WORKSPACE] | --version | --status | --page NAME\n",
            "general appearance models permissions input remote storage shells lua editor git zip help shortcuts credits about history workspaces marked updates scope\n")
    elseif argv[1] == "--version" then io.write("yaca ", version, " x86\n")
    else
        local config = require("yaca.config")
        local settings = config.load(config.data_dir())
        if not settings or control.mode(settings.control_mode) == "off" then os.exit(1) end
        io.write("yaca ", version, " x86\n", native.lua_release, "\naccess=", settings.control_mode,
            "\nstyle=", settings.prompt_style, "\nlua_tool=", tostring(settings.lua_enabled), "\n")
    end
    io.flush()
    os.exit(0)
end

-- A script worker consumes a complete bounded snapshot. Never open a model, dialog or configuration here.
if argv[1] == "--lua-stdio" then
    local source = io.stdin:read(2097153) or ""
    if #source > 2097152 or source:find("%z") then os.exit(2) end
    local budget = math.tointeger(tonumber(argv[2]) or 200)
    local ok, output, failed = pcall(require("yaca.agent.tools").lua.run,
        { workspace = native.fs_cwd(), lua_budget = budget, lua_libraries = argv[3] == "extended" }, { code = source })
    io.stdout:write(tostring(output))
    io.stdout:flush()
    os.exit(ok and not failed and 0 or 1)
end

-- Dispatch to the application or a self-test according to the command line.
--@param none Uses the enclosing argv table.
--@return integer Process exit code.
--@effect Runs the user interface or a self-test.
local function main()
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
