--[[
Author: WaterRun
Date: 2026-12-26
File: permission.lua
Description: Apply the original five-capability matrix to direct file operations and full Windows command execution. A confirmation authorizes one action.
]]

local util = require("yaca.util")
local fsx = require("yaca.fsx")

local M = {}
M.order = { "standard", "readonly", "yolo", "user" }
M.labels = { "Std", "Readonly", "Yolo", "User" }
M.axes = { "Read", "Write", "Delete", "Shell", "OutsideWorkspace" }
M.choices = { "allow", "review", "confirm", "deny" }
local rank = { allow = 1, review = 2, confirm = 3, deny = 4 }
local profiles = {
    standard = { Read = "allow", Write = "review", Delete = "confirm", Shell = "review", OutsideWorkspace = "review" },
    readonly = { Read = "allow", Write = "deny", Delete = "deny", Shell = "deny", OutsideWorkspace = "deny" },
    yolo = { Read = "allow", Write = "allow", Delete = "allow", Shell = "allow", OutsideWorkspace = "allow" },
}
local prompts = {
    standard = "Std: reading is free. The program has every write, command, Lua script and access outside the workspace checked by a separate reviewer and asks the user about deletions. Issue the call when the task needs it; do not ask for permission in text.",
    readonly = "Readonly: only inspect files within the workspace. Report findings without changing the machine.",
    yolo = "Yolo: carry out the requested task autonomously within its scope and verify the result.",
    user = "User: follow the configured permission matrix and the user's additional instructions.",
}
M.REASONS = { unknown = "unknown capability", readonly = "read-only mode", denied = "blocked by the permission profile",
    read_outside = "read outside the workspace", outside = "outside the workspace", linked = "linked path",
    read = "read files", write = "change files", exec = "run a command", lua = "run a Lua script" }

-- What the model is told when the independent review refuses a step. The user has not been asked, so the answer must
-- tell them; the next review sees what they reply.
M.REVIEW_DENIED = "Independent review denied this operation. Do not retry or route around the refusal. Finish what does not "
    .. "depend on it. Then name the refused step in the answer, say what it is for, and tell the user that they can ask for it "
    .. "in so many words if they want it."

-- Map preset names and the previous GUI spelling to the internal mode key.
--@param name string|nil Configured mode name.
--@return string Known mode, defaulting to Std for a missing value.
function M.mode(name)
    local key = (name or "Std"):lower()
    if key == "std" then return "standard" end
    if key == "user" or profiles[key] then return key end
    return "readonly"
end

-- Resolve a profile to the actual five capability settings.
--@param mode string Current profile key.
--@param user table|nil User-defined capability settings.
--@return table Read-only view of the matrix, with invalid values denied.
function M.matrix(mode, user)
    if mode ~= "user" then return profiles[mode] or profiles.readonly end
    local result = {}
    for _, axis in ipairs(M.axes) do
        local value = user and user[axis]
        result[axis] = rank[value] and value or "deny"
    end
    return result
end

-- Describe the exact active capability matrix to the model. Prompt text cannot grant tools.
--@param settings table Current mode, custom axes and optional User prompt.
--@return string Mode-specific system instructions.
function M.prompt(settings)
    local mode = settings.permission
    local matrix = M.matrix(mode, settings.user_rules)
    local parts = { prompts[mode] or prompts.readonly }
    for _, axis in ipairs(M.axes) do parts[#parts + 1] = axis .. "=" .. matrix[axis] end
    if mode == "user" and settings.user_prompt ~= "" then parts[#parts + 1] = settings.user_prompt end
    return table.concat(parts, "\n")
end

-- Determine the strictest direct capability before resolving paths.
--@param matrix table Effective profile.
--@param kind string Tool category.
--@param name string|nil Registry name, distinguishing deletion and both sides of a rename.
--@return string Required rule or deny for an unknown tool category.
function M.rule(matrix, kind, name)
    if kind == "read" then return matrix.Read end
    if kind == "lua" or kind == "exec" then return matrix.Shell end
    if kind ~= "write" then return "deny" end
    if name == "delete" then return matrix.Delete end
    if name == "rename" and rank[matrix.Delete] > rank[matrix.Write] then return matrix.Delete end
    return matrix.Write
end

-- Check direct targets against the selected workspace and its reparse points.
--@param paths table Canonical direct file targets.
--@param workspace string Selected absolute workspace.
--@return string|nil Outside or linked reason, nil for ordinary in-workspace paths.
--@effect Examines filesystem metadata only.
local function boundary(paths, workspace)
    local root = util.normalize(workspace):lower()
    for _, path in ipairs(paths) do
        if not util.is_within(path, workspace) then return "outside" end
        local current = path
        while util.normalize(current):lower() ~= root do
            local entry = fsx.stat(current)
            if entry and entry.reparse then return "linked" end
            local parent = util.dirname(current)
            if current == parent then return "linked" end
            current = parent
        end
    end
end

-- Enforce the same policy used for tool advertisement, including unadvertised calls.
--@param mode string Selected profile.
--@param kind string Tool category.
--@param paths table Resolved paths of the proposed operation.
--@param workspace string Canonical work folder.
--@param user table|nil User capability values.
--@param name string|nil Tool name.
--@return string allow, review, ask or deny. A review is always resolved before dispatch.
--@return string Reason code for a localized single-action approval.
--@effect Checks the boundary for direct file tools. Shell includes Lua and is not a path sandbox.
function M.decide(mode, kind, paths, workspace, user, name)
    local matrix = M.matrix(mode, user)
    local rule, reason = M.rule(matrix, kind, name), kind
    if rule == "deny" then return "deny", mode == "readonly" and "readonly" or "denied" end
    if kind == "read" or kind == "write" then
        local limit = boundary(paths, workspace)
        if limit and rank[matrix.OutsideWorkspace] >= rank[rule] then
            rule = matrix.OutsideWorkspace
            reason = limit == "outside" and kind == "read" and "read_outside" or limit
        end
    end
    if rule == "deny" then return "deny", "denied" end
    return rule == "confirm" and "ask" or rule, reason
end

return M
