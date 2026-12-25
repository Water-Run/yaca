--[[
Author: WaterRun
Date: 2026-12-25
File: runtime.lua
Description: Interpreter preferences and a manual Lua console. A task in the editor runs from the displayed snapshot and holds no connection to the model or an agent session.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local tools = require("yaca.agent.tools")
local kit = require("yaca.ui.kit")
local source = require("yaca.ui.source")
local util = require("yaca.util")
local sched = require("yaca.sched")
local t = require("yaca.i18n").t
local M = {}

-- Show available shell providers and their order, including missing entries for portable use.
--@param owner table Shell settings page.
--@param app table Application with the current workspace and portable preferences.
--@param saved function Controller notification for committed changes.
--@return nil No return value.
--@effect Resolves interpreter paths once per visit and stores order only, never machine-specific paths.
function M.shells(owner, app, saved)
    local settings = app.settings
    local form = kit.form(owner, { text = t("shells_title"), resize = true, min_width = 438, min_height = 270 })
    local picker = kit.create("combo", form, { tip = t("shells_title") })
    local order = kit.create("button", form, { text = t("shell_priority") })
    local expanded = false
    local hint = kit.create("label", form, { text = t("shell_hint"), muted = true })
    local list = kit.create("list", form, { reorder = true, row_height = 36 })
    local up = kit.create("button", form, { text = t("move_up") })
    local down = kit.create("button", form, { text = t("move_down") })
    local path = kit.create("label", form, { muted = true, ellipsis = true })
    local names = { pwsh = "pwsh", powershell = "Windows PowerShell", cmd = "CMD" }
    local installed = tools.shells(true)
    installed.cmd = native.env_get("ComSpec") or "cmd.exe"
    local terminal = require("yaca.ui.terminal").create(owner, form, app, names, installed)
    -- Display the selected installation without changing the order.
    --@param event table|nil List selection event.
    --@return nil No return value.
    --@effect Changes path and action availability only.
    local function selected(event)
        local index = native.ui_index(list)
        if event and event.id == picker then
            index = native.ui_index(picker)
            native.ui_index(list, index)
        else native.ui_index(picker, index) end
        local name = settings.shell_order[index]
        terminal.select(name)
        native.ui_text(path, installed[name] or t("shell_no"))
        kit.enable(up, index > 1, list)
        kit.enable(down, index > 0 and index < 3, list)
        if event and event.id == picker and installed[name] then native.ui_focus(terminal.console) end
    end
    -- Rebuild the three rows using the last committed priority order.
    --@param index integer Selection to retain.
    --@return nil No return value.
    --@effect Updates availability without starting a shell.
    local function draw(index)
        local rows, options = {}, {}
        for i, key in ipairs(settings.shell_order) do
            local status = installed[key] and "shell_installed" or "shell_no"
            options[i] = names[key] .. (installed[key] and "" or "   ·   " .. t(status))
            rows[i] = i .. "    " .. names[key] .. "\t" .. t(status)
        end
        kit.items(picker, options, index)
        kit.items(list, rows, index)
        selected()
    end
    -- Apply a drag or keyboard reorder.
    --@param event table Activation or reorder data.
    --@return nil No return value.
    --@effect Publishes a complete permutation to the agent after successful persistence.
    local function apply(event)
        local order = { table.unpack(settings.shell_order) }
        local first = native.ui_index(list)
        local last = first + (event.id == up and -1 or event.id == down and 1 or 0)
        if event.type == "reorder" then first, last = event.number // 65536, event.number % 65536 end
        if not order[first] or not order[last] then return end
        table.insert(order, last, table.remove(order, first))
        local ok, err = config.change(settings, { shell_order = order })
        if ok then saved() else native.ui_message(form, t("shells_title"), tostring(err), "error") end
        draw(ok and last or first)
    end
    -- Keep the terminal full size except while reordering the interpreters.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Keeps the list and its buttons aligned on small screens.
    local function arrange(w, h)
        local top = expanded and 235 or 49
        local minimum = top + 194
        native.ui_extent(form, minimum)
        local picker_w = math.min(266, w - 323)
        kit.place(picker, 10, 8, picker_w, 200)
        kit.place(order, 16 + picker_w, 8, 131, 32)
        native.ui_text(order, t(expanded and "shell_collapse" or "shell_priority"))
        for _, id in ipairs({ hint, list, up, down, path }) do native.ui_show(id, expanded) end
        if expanded then
            local span = w - 28
            kit.place(hint, 14, 50, span, 33)
            kit.place(list, 14, 85, span - 111, 108)
            kit.place(up, w - 116, 85, 102, 30)
            kit.place(down, w - 116, 123, 102, 30)
            kit.place(path, 14, 199, span, 24)
        end
        terminal.layout(w, math.max(h, minimum), top)
    end
    kit.reflow(form, arrange)
    -- Toggle sorting without replacing the current console or discarding its unsubmitted line.
    --@param event table Priority command button.
    --@return nil No return value.
    --@effect Reflows the panel and gives focus to the active editor or the selected priority row.
    kit.on(order, "click", function(event)
        expanded = not expanded
        local w, h = native.ui_size(form)
        local dpi = kit.px(96)
        native.ui_layout(form, arrange, w * 96 // dpi, h * 96 // dpi)
        native.ui_focus(expanded and list or terminal.console)
    end)
    kit.on(picker, "select", selected)
    kit.on(list, "select", selected)
    kit.on(list, "reorder", apply)
    for _, button in ipairs({ up, down }) do kit.on(button, "click", apply) end
    -- Close all manual terminals only after the standard pending-work check.
    --@param event table Confirmed settings close.
    --@return nil No return value.
    --@effect Cancels terminal listeners and closes this section.
    kit.on(form, "close", function(event) owner.cancel() kit.close_modal(form) end)
    local first = 1
    for i, name in ipairs(settings.shell_order) do if installed[name] then first = i break end end
    draw(first)
    kit.show_modal(form, owner)
    native.ui_focus(terminal.console)
end

-- Provide a manual Lua script editor independent of chat permissions and network connections.
--@param owner table Lua page descriptor.
--@param app table Application whose active workspace is the initial script folder.
--@param saved function Controller notification for interpreter setting changes.
--@return nil No return value.
--@effect Checks syntax locally, runs only after confirmation and cancels the process when the page is retired.
function M.lua(owner, app, saved)
    local settings = app.settings
    local form = kit.form(owner, { text = t("lua_title"), resize = true, min_width = 510, min_height = 353 })
    local enabled = kit.create("check", form, { text = t("lua_enable"), tip = t("lua_enable_hint") })
    native.ui_checked(enabled, settings.lua_enabled)
    local names = require("yaca.agent.scriptlib").names()
    local lines = { t("lua_libraries_hint", #names) }
    for i = 1, #names, 5 do lines[#lines + 1] = table.concat(names, ", ", i, math.min(i + 4, #names)) end
    local libraries = kit.create("check", form, { text = t("lua_libraries"), tip = table.concat(lines, "\r\n") })
    native.ui_checked(libraries, settings.lua_libraries)
    local budget_label = kit.create("label", form, { text = t("lua_limit") })
    local budget = kit.create("edit", form, { text = tostring(settings.lua_budget) })
    local timeout_label = kit.create("label", form, { text = t("timeout") })
    local timeout = kit.create("edit", form, { text = tostring(settings.lua_timeout) })
    kit.number(form, budget, "lua_budget", t("lua_limit"), 200)
    kit.number(form, timeout, "lua_timeout", t("timeout"), 30)
    local directory_label = kit.create("label", form, { text = t("lua_cwd") })
    local directory = kit.create("edit", form, { text = app.workspace, tip = t("lua_cwd_hint") })
    local hint = kit.create("label", form, { text = t("lua_hint"), small = true, muted = true })
    local open = kit.create("button", form, { text = t("lua_open") })
    local save = kit.create("button", form, { text = t("lua_save") })
    local syntax = kit.create("button", form, { text = t("lua_check"), tip = t("lua_check_hint") })
    local run = kit.create("button", form, { text = t("lua_run"), primary = true, tip = t("lua_run_hint") })
    local stop = kit.create("button", form, { text = t("stop"), danger = true })
    local buffer = source.buffer(owner, form, "lua")
    local output = kit.create("rich", form)
    local closed = false
    -- Replace only the result pane without inserting output in a chat, log or prompt.
    --@param text string Syntax, error, output or cancellation message.
    --@return nil No return value.
    --@effect Displays plain output with no Markdown interpretation.
    local function show(text)
        if closed then return end
        native.ui_reading(output, true)
        native.ui_rich_truncate(output, 0)
        native.ui_rich_append(output, util.lf(text):gsub("%z", "?"), { mono = true })
        native.ui_reading(output, false, 0)
    end
    -- Apply valid limits without changing a running worker's settings.
    --@param event table|nil Change notification.
    --@return nil No return value.
    --@effect Persists the selected limits and refreshes the available tools.
    local function commit(event)
        local n = config.number("lua_budget", native.ui_text(budget))
        local seconds = config.number("lua_timeout", native.ui_text(timeout))
        owner.invalid = not n or not seconds
        if owner.invalid then native.ui_text(hint, t("lua_bad")) return end
        local ok, err = config.change(settings, { lua_enabled = native.ui_checked(enabled),
            lua_libraries = native.ui_checked(libraries), lua_timeout = seconds, lua_budget = n })
        owner.invalid = not ok
        native.ui_text(hint, ok and t("lua_hint") or tostring(err))
        if ok then saved() end
    end
    -- Coalesce numeric input before writing the INI.
    --@param event table Native text edit.
    --@return nil No return value.
    --@effect Replaces the previous delayed commit.
    local function edit(event) kit.edited(owner, commit) end
    -- Bind process cancellation only to this page.
    --@param cancel function|nil Current worker's cancel function.
    --@return nil No return value.
    --@effect Installs or clears the stop action.
    local function cancellation(cancel) owner.cancel = cancel end
    -- Keep editor and controls consistent throughout a worker's lifetime.
    --@param value boolean True while running.
    --@return nil No return value.
    --@effect Changes availability and marks the activity for exit confirmation.
    local function busy(value)
        owner.running = value
        kit.work()
        if closed then return end
        for _, id in ipairs({ open, syntax, run, directory, buffer.edit }) do native.ui_enable(id, not value) end
        native.ui_enable(stop, value)
    end
    -- Validate the exact editor snapshot before offering to run it.
    --@param event table Check or run button click.
    --@return nil No return value.
    --@effect Runs a confirmed snapshot as a separate worker, without invoking any Windows shell.
    local function execute(event)
        if owner.running then return end
        kit.flush(owner)
        local text = buffer.text()
        if not text:find("%S") then show(t("lua_empty")) return end
        local chunk, diagnostic = load(text, "=Lua", "t", {})
        if not chunk then show(tostring(diagnostic)) return end
        if event.id == syntax then show(t("lua_ok")) return end
        if owner.invalid then show(t("lua_bad")) return end
        local path = util.trim(native.ui_text(directory))
        if not util.is_absolute(path) then show(t("absolute_path")) return end
        if native.ui_message(app.root, t("lua_title"), t("lua_trust", path), "yesno") ~= "yes" then return end
        local context = { workspace = path, lua_budget = settings.lua_budget, lua_timeout = settings.lua_timeout,
            lua_libraries = settings.lua_libraries,
            set_canceller = cancellation }
        busy(true)
        show(t("lua_running"))
        -- Await the private process and handle errors without leaving disabled fields.
        --@param none Captures source and working directory by value.
        --@return nil No return value.
        --@effect Publishes the final result only if this page is still alive.
        sched.spawn(function()
            local ok, result = pcall(tools.script, context, text)
            busy(false)
            show(ok and result ~= "" and result or not ok and tostring(result) or t("lua_done"))
        end)
    end
    kit.on(budget, "change", edit)
    kit.on(timeout, "change", edit)
    kit.on(enabled, "click", commit)
    kit.on(libraries, "click", commit)
    kit.on(run, "click", execute)
    kit.on(syntax, "click", execute)
    -- Open a source file for inspection only.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Replaces the editor after any required discard prompt.
    kit.on(open, "click", function(event) buffer.open(false) end)
    -- Save the current script separately from application settings.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Opens the native save dialog.
    kit.on(save, "click", function(event) buffer.save(true) end)
    -- Cancel only the active manual script.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Requests termination of the worker.
    kit.on(stop, "click", function(event) if owner.cancel then owner.cancel() end end)
    -- Release callbacks before retiring the interpreter page.
    --@param event table Confirmed close.
    --@return nil No return value.
    --@effect Stops pending analysis and cancels a worker if present.
    kit.on(form, "close", function(event)
        closed = true
        buffer.close()
        if owner.cancel then owner.cancel() end
        kit.close_modal(form)
        kit.work()
    end)
    -- Keep both editor and result visible, allocating extra height to the script.
    --@param w integer Logical page width.
    --@param h integer Logical page height.
    --@return nil No return value.
    --@effect Positions settings, script controls and output without a fixed-height editor.
    kit.reflow(form, function(w, h)
        local compact = w < 623
        local side = w >= 776
        local stack = w < 548 and 27 or 0
        local top = (compact and 169 or 139) + stack
        local minimum = top + (side and 213 or 306)
        native.ui_extent(form, minimum)
        h = math.max(h, minimum)
        local x, y, span = kit.group(form, 1, t("lua_environment") .. "    " .. native.lua_release, 12, 6, w - 24, top - 15)
        local split = math.max(289, math.min(375, span // 2))
        kit.place(enabled, x, y, split - 5, 24)
        kit.place(libraries, stack > 0 and x or x + split, y + stack, stack > 0 and span or span - split, 24)
        y = y + stack
        local ty = y + (compact and 64 or 30)
        local tx = x + (compact and 0 or split)
        kit.place(budget_label, x, y + 36, 152, 22)
        kit.place(budget, x + 156, y + 30, 127, 29)
        local label_w = compact and 156 or 132
        kit.place(timeout_label, tx, ty + 6, label_w - 4, 22)
        kit.place(timeout, tx + label_w, ty, 127, 29)
        kit.place(hint, x, ty + 36, span, 31)
        local output_h = side and h - top - 9 or math.max(94, (h - top - 70) // 3)
        local output_y = h - output_h - 9
        local output_w = side and math.min(w - 536, w * 38 // 100) or w - 24
        local bottom = side and h - 9 or output_y - 8
        x, y, span = kit.group(form, 2, t("lua_code"), 12, top, side and w - output_w - 36 or w - 24, bottom - top)
        kit.place(directory_label, x, y + 5, 127, 24)
        kit.place(directory, x + 131, y, span - 131, 29)
        local step = math.min(126, (span + 5) // 5)
        local left = x
        local extra = math.max(0, 108 - step)
        for i, id in ipairs({ open, save, syntax, run, stop }) do
            local width = step + ((i == 1 or i == 3) and extra or i > 3 and -extra or 0)
            kit.place(id, left, y + 35, width - 5, 29)
            left = left + width
        end
        buffer.place(x, y + 70, span, bottom - y - 98)
        kit.place(buffer.status, x, bottom - 25, span, 21)
        x, y, span = kit.group(form, 3, t("lua_output"), w - output_w - 12, output_y, output_w, output_h)
        kit.place(output, x, y, span, output_h - 31)
    end)
    busy(false)
    kit.show_modal(form, owner)
    native.ui_focus(buffer.edit)
end

return M
