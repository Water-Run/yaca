--[[
Author: WaterRun
Date: 2026-12-09
File: main.lua
Description: Entry point of yaca.exe. Starts the window application, or one of the built-in self-tests, and turns any startup failure into a message box because the program has no console.
]]

local native = require("yaca.native")

-- Arguments come from the wide command line: the launcher's ANSI argv loses non-ANSI characters.
local argv = native.sys_args()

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
