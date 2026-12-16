--[[
Author: WaterRun
Date: 2026-12-16
File: regression_result.lua
Description: Classify isolated desktop checks without mistaking a skipped paint, a missing success checkpoint or a timed-out process for a pass.
]]

local M = {}

-- Return a short diagnostic for the console. The report always links the full child log.
--@param log string Combined child stdout and stderr.
--@return string First failure with a location, or the last useful line.
local function diagnostic(log)
    local last = ""
    for line in log:gmatch("[^\r\n]+") do
        if line:find("  FAIL ", 1, true) or (line:find("%.lua:%d+: ")
            and not line:find("fixture still busy:", 1, true)) then return line end
        last = line
    end
    return last
end

-- Evaluate observable evidence, including a distinct terminal checkpoint for every test script.
--@param code integer Process exit status.
--@param expired boolean True if the watchdog fired before the exit event.
--@param log string Combined child output.
--@param checkpoint string Required literal marker from the last successful check.
--@return string PASS, FAIL, BLOCKED or TIMEOUT.
--@return string Human-readable failure cause or an empty string.
function M.classify(code, expired, log, checkpoint)
    if expired then return "TIMEOUT", "Test exceeded its time limit" end
    local blocked = log:match("BLOCKED: ([^\r\n]+)")
    if blocked then return "BLOCKED", blocked end
    if code ~= 0 then return "FAIL", "exit " .. code .. "  " .. diagnostic(log) end
    local skip = log:match("SKIP[^\r\n]*")
    if skip then return "BLOCKED", skip end
    if log:find("  FAIL ", 1, true) then return "FAIL", diagnostic(log) end
    if not log:find(checkpoint, 1, true) then return "FAIL", "Missing checkpoint: " .. checkpoint end
    return "PASS", ""
end

return M
