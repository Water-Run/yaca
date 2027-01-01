--[[
Author: WaterRun
Date: 2026-12-21
File: studio.lua
Description: Desktop runtime regressions with a private workspace, local script source, no model configuration and local output checks.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local config = require("yaca.config")
local op = f.op

-- Find either native generation of RichEdit in the active page. The source stops painting for a moment while it is
-- coloured and does not count as visible then, so both fields have to be there before one of them is taken.
--@param form integer Visible page.
--@param index integer One-based index of the source or output control.
--@return integer Test control handle.
--@error Fails on a missing control.
local function rich(form, index)
    -- Either version may appear first during form creation.
    --@param which integer Desired editor index.
    --@return integer|nil The requested child if it is visible.
    local function lookup(which)
        return f.find(form, "RICHEDIT50W", nil, which) or f.find(form, "RichEdit20W", nil, which)
    end
    -- Take both fields together.
    --@param none Captures the page and the desired index.
    --@return integer|nil The requested field once two different ones are visible.
    return f.until_ready(function()
        local source, output = lookup(1), lookup(2)
        if source and output and source ~= output then return index == 1 and source or output end
    end, "editor " .. index)
end

-- Run the exact visible script and accept just this test-owned confirmation.
--@param form integer Lua settings page.
--@param code string Synthetic Lua input.
--@return nil No return value.
--@effect Starts the disposable worker without shell or model input.
--@error Fails if an unexpected prompt was shown.
local function run(form, code)
    op(rich(form, 1), "text", code)
    f.click(form, "Run")
    local dialog = f.control(nil, "#32770", "Lua")
    op(dialog, "menu", 6)
end

-- Verify the visible result of a completed worker or a syntax check.
--@param output integer Read-only text control.
--@param value string Literal expected output.
--@return nil No return value.
--@error Raises if the result does not reach the intended property page.
local function expect(output, value)
    -- Observe this fixture's output and nothing else on the desktop.
    --@param none Captures the output handle and requested fragment.
    --@return boolean True once the expected fragment is visible.
    local ok, problem = pcall(f.until_ready, function() return op(output, "text"):find(value, 1, true) ~= nil end, "Lua output " .. value)
    assert(ok, tostring(problem) .. "\noutput: " .. op(output, "text"):sub(1, 400))
end

-- The manual interpreter is independent of model availability and can be interrupted.
--@param root string Isolated workspace.
--@param data string Private INI and Context root.
--@return nil No return value.
--@effect Checks both transport sizes, the manual stop path and per-machine shell priority persistence.
--@error Rejects script replay, leaked temporary input, a lost setting or a missing output.
f.case("Integrated Lua, editor and shell preferences", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local shells = f.menu(main, 1211, "Command shells")
    f.click(shells, "Preference order")
    local priority = f.control(shells, "ListBox")
    assert(op(priority, "count") == 3)
    op(priority, "row", 1)
    f.wait(130)
    f.click(shells, "Move down")
    -- Wait for both persistence and the rebuilt list before moving the selected interpreter again.
    --@param none Uses the isolated shell preferences.
    --@return boolean True when PowerShell leads and the moved row is selected.
    f.until_ready(function()
        return op(priority, "selection") == 2 and config.load(data, true).shell_order[1] == "powershell"
    end, "saved shell order")
    local down = f.control(shells, "Button", "Move down")
    assert(op(down, "point", 1) == 1)
    -- Saving on a slow volume can outlast the button click.
    --@param none Captures the list and the action that becomes disabled at the last row.
    --@return boolean True once the final selection owns focus and cannot move farther.
    f.until_ready(function()
        return op(priority, "selection") == 3 and op(down, "enabled") == 0 and op(priority, "focus") == 1
    end, "bottom shell lost keyboard focus", 4000)
    local form = f.menu(main, 1212, "Lua")
    f.click(form, "Offer the built-in Lua tool to the model")
    -- Await the desktop's atomic configuration write before testing the independent editor.
    --@param none Uses only the temporary profile.
    --@return boolean True when model access to the interpreter is disabled.
    f.until_ready(function() return not config.load(data).lua_enabled end, "disable Lua tool")
    local editor, output = rich(form, 1), rich(form, 2)
    op(editor, "text", "local a = 1")
    f.click(form, "Check syntax")
    expect(output, "Syntax check passed.")
    run(form, "print('本机 Lua', 37 + 5)")
    expect(output, "本机 Lua\t42")
    run(form, "print(require('hash').crc32('123456789'))")
    expect(output, "3421780262")
    f.click(form, "Enable extension libraries")
    run(form, "print(type(require), type(fs))")
    expect(output, "nil\ttable")
    run(form, "--" .. string.rep(" ", 69000) .. "\nprint('large script', _VERSION)")
    expect(output, "large script\tLua 5.5")
    run(form, "while true do end")
    local stop = f.control(form, "Button", "Stop")
    -- Verify the worker actually started before its cancellation.
    --@param none Captures this page's Stop button.
    --@return boolean True once execution owns a cancellation hook.
    f.until_ready(function() return op(stop, "enabled") == 1 end, "manual worker")
    op(stop, "click")
    expect(output, "cancelled")
    for _, entry in ipairs(native.fs_list(data)) do assert(not entry.name:match("lua%-.*%.tmp$")) end
    op(editor, "text", "")
    f.wait(410)
    local page = f.menu(main, 1022, "View code/text")
    f.control(page, "Static", "Click Open... to choose a file. Files are read only and never changed.")
    f.menu(main, 1023, "Git repository")
    op(main, "close")
    f.exit(0)
end)
