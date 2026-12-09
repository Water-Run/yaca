--[[
Author: WaterRun
Date: 2026-12-09
File: permission.lua
Description: Decides whether a tool call runs, asks the user or is refused, from the permission profile, the action kind, the paths involved and approvals the user granted for this session.
]]

local util = require("yaca.util")

local M = {}

-- English reasons reported to the model; the window shows translated versions.
M.REASONS = {
    read_inside = "read inside the workspace",
    read_outside = "reads outside the workspace",
    readonly = "the read-only profile does not allow this",
    outside = "changes something outside the workspace",
    granted = "allowed for this session",
    write = "changes files",
    exec = "runs code on this computer",
}

-- Decide how to handle one tool call.
--@param profile string "standard" or "readonly".
--@param kind string Tool kind: "read", "write" or "exec".
--@param paths table Canonical absolute paths the call touches (may be empty).
--@param workspace string Canonical absolute workspace folder.
--@param grants table Session approvals keyed by kind ("write", "exec") set after "allow for this session".
--@return string "allow", "ask" or "deny".
--@return string Reason key: read_inside, read_outside, readonly, outside, granted, write or exec.
function M.decide(profile, kind, paths, workspace, grants)
    local outside = false
    for _, path in ipairs(paths) do
        if not util.is_within(path, workspace) then outside = true break end
    end
    if kind == "read" then
        if outside then return "ask", "read_outside" end
        return "allow", "read_inside"
    end
    if profile == "readonly" then return "deny", "readonly" end
    if outside then return "ask", "outside" end
    if grants[kind] then return "allow", "granted" end
    if kind == "write" then return "ask", "write" end
    return "ask", "exec"
end

return M
