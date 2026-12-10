--[[
Author: WaterRun
Date: 2026-12-10
File: permission.lua
Description: Decides whether a tool call runs, asks the user or is refused, from the permission profile, the action kind, the paths involved and approvals the user granted for this session.
]]

local util = require("yaca.util")
local fsx = require("yaca.fsx")

local M = {}

-- English reasons reported to the model; the window shows translated versions.
M.REASONS = {
    read_inside = "read inside the workspace",
    read_outside = "reads outside the workspace",
    readonly = "the read-only profile does not allow this",
    outside = "changes something outside the workspace",
    linked = "uses a reparse point that may lead outside the workspace",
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
--@return string Reason key: read_inside, read_outside, readonly, outside, linked, granted, write or exec.
function M.decide(profile, kind, paths, workspace, grants)
    if profile == "readonly" and kind ~= "read" then return "deny", "readonly" end
    local root = util.normalize(workspace):lower()
    for _, path in ipairs(paths) do
        if not util.is_within(path, workspace) then
            return "ask", kind == "read" and "read_outside" or "outside"
        end
        -- The selected workspace is trusted; a link below it needs a separate approval.
        local current = path
        while util.normalize(current):lower() ~= root do
            local entry = fsx.stat(current)
            if entry and entry.reparse then return "ask", "linked" end
            local parent = util.dirname(current)
            if current == parent then return "ask", "linked" end
            current = parent
        end
    end
    if kind == "read" then
        return "allow", "read_inside"
    end
    if grants[kind] then return "allow", "granted" end
    if kind == "write" then return "ask", "write" end
    return "ask", "exec"
end

return M
