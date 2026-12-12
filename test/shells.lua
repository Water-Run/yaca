--[[
Author: WaterRun
Date: 2026-12-12
File: shells.lua
Description: Run benign version and quoting checks through the same PowerShell tools offered to the model on this computer.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local sched = require("yaca.sched")
local tools = require("yaca.agent.tools")
native.ui_init()
native.events_set_handler(sched.dispatch)

-- Ignore process cancellation changes in this bounded diagnostic.
--@param stop function|nil Stop callback while the child is active.
--@return nil No return value.
local function ignore(stop) end

-- Run an installed PowerShell provider directly with an argument containing double quotes.
--@param none Uses only the local test workspace and detected command paths.
--@return nil No return value.
--@effect Starts the available shells and exits the private event loop.
--@error Raises on command failure or a corrupted argument.
local function exercise()
    local context = { workspace = native.fs_cwd(), shells = tools.shells(true), set_canceller = ignore }
    for _, name in ipairs({ "pwsh", "powershell" }) do
        if context.shells[name] then
            local result, failed = tools[name].run(context, {
                command = 'Write-Output "YACA SHELL"; (Get-Host).Version.ToString()', timeout = 20 })
            assert(not failed and result:find("YACA SHELL", 1, true), result)
            print(name, result)
        else
            print(name, "not installed")
        end
    end
    native.ui_quit(0)
end

-- Report a process failure through the console host.
--@param reason string Scheduler traceback.
--@return nil No return value.
--@effect Reports the failure and stops the private UI loop.
local function failed(reason)
    print(reason)
    native.ui_quit(1)
end

sched.spawn(exercise, failed)
os.exit(native.ui_run())
