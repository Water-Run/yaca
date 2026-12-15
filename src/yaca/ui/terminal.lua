--[[
Author: WaterRun
Date: 2026-12-15
File: terminal.lua
Description: Manual, local line terminal with one persistent process per selected Windows interpreter. No commands or output are added to a model session or saved to disk.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local sched = require("yaca.sched")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = {}

-- Normalize line endings, strip console control sequences and handle legacy OEM output.
--@param text string Bounded byte batch from the local shell.
--@return string Displayable UTF-8.
local function decode(text)
    local value = utf8.len(text) and text or native.text_decode(text, "oem")
    return util.lf(util.valid_utf8(value:gsub("\27%[[%d;?]*[a-zA-Z]", ""):gsub("%z", "")))
end

-- Install a line-oriented terminal on the interpreter page, without starting a process on selection.
--@param owner table Settings section responsible for closing the processes.
--@param form integer Parent of the controls.
--@param app table Application whose active workspace is used on process creation.
--@param names table Localized names keyed by interpreter.
--@param installed table Resolved command paths, absent for unavailable shells.
--@return table Terminal selector, layout and cleanup operations.
--@effect A command entered by the user starts a hidden, persistent local process on demand.
function M.create(owner, form, app, names, installed)
    local ui, states, selected = {}, {}, nil
    local state = kit.create("label", form, { muted = true, small = true, end_ellipsis = true })
    local output = kit.create("rich", form)
    local input = kit.create("edit", form, { terminal = true, tip = t("terminal_input") })
    local run = kit.create("button", form, { text = t("terminal_send"), primary = true })
    local stop = kit.create("button", form, { text = t("stop"), danger = true })
    local clear = kit.create("button", form, { text = t("terminal_clear") })

    -- Reflect the selected shell while tracking all live sessions for close and restart checks.
    --@param none Captures the local session table.
    --@return nil No return value.
    --@effect Updates buttons and the process indicator, even after asynchronous exit.
    local function refresh()
        owner.running = false
        for _, row in pairs(states) do if row.id then owner.running = true end end
        local name = selected.name
        local status = not installed[name] and t("shell_no") or
            selected.id and t("status_running") or t("terminal_idle")
        native.ui_text(state, names[name] .. "   ·   " .. status)
        native.ui_tip(state, names[name] .. "\n" .. (selected.cwd or app.workspace) .. "\n" .. status)
        native.ui_enable(input, installed[name] ~= nil)
        native.ui_enable(run, installed[name] ~= nil and not selected.writing)
        native.ui_enable(stop, selected.id ~= nil)
    end

    -- Coalesce pipe bursts and cap retained display text independently of the process output limit.
    --@param row table Interpreter session.
    --@param text string UTF-8 text to display.
    --@return nil No return value.
    --@effect Appends only to the matching shell, clipping old output at a UTF-8 boundary.
    local function append(row, text)
        if text == "" then return end
        row.log = row.log .. text
        local trim = #row.log > 384 * 1024
        if trim then row.log = row.log:sub(utf8.offset(row.log, 0, #row.log - 256 * 1024)) end
        if row ~= selected then return end
        if trim then native.ui_rich_truncate(output, 0) end
        native.ui_rich_append(output, trim and row.log or text, { mono = true, scale = 94 })
    end

    -- Flush pending bytes at an idle boundary or before a session exit.
    --@param row table Shell whose private buffer is ready.
    --@return nil No return value.
    --@effect Stops its one-shot timer and appends complete received chunks.
    local function flush(row)
        if row.timer then row.timer() row.timer = nil end
        if #row.chunks > 0 then
            append(row, decode(table.concat(row.chunks)))
            row.chunks = {}
        end
    end

    -- Bind one process to its original interpreter. A selection change never redirects its output.
    --@param row table Terminal session to start.
    --@return boolean True when the interpreter was launched.
    --@effect Creates a local pipe pair, registers its event handler and remembers the initial directory.
    local function launch(row)
        local path = installed[row.name]
        if not path or path:find('"', 1, true) then return false end
        local options = row.name == "cmd" and ' /D /Q /K "prompt $P$G$S"' or " -NoLogo -NoProfile -NoExit -Command -"
        row.cwd = app.workspace
        local id, reason = native.proc_start('"' .. path .. '"' .. options, row.cwd, nil, true)
        if not id then append(row, tostring(reason) .. "\n") return false end
        row.id = id
        append(row, row.cwd .. "\n")
        -- Deliver process notifications only while this session owns the same numeric id.
        --@param event table Native output, completed write, limit or process exit.
        --@return nil No return value.
        --@effect Buffers output, restores command handling or retires the stopped process.
        sched.on("proc", id, function(event)
            if row.id ~= id then return end
            if event.type == "data" then
                row.chunks[#row.chunks + 1] = event.data
                if not row.timer then
                    -- Drain this process's accumulated bytes in one RichEdit update.
                    --@param none Captures one session with pending output.
                    --@return nil No return value.
                    --@effect Flushes only the active generation of the shell.
                    row.timer = sched.after(36, function() flush(row) end)
                end
                return
            elseif event.type == "sent" then
                row.writing = nil
                if event.number == 0 then append(row, t("terminal_end", 1) .. "\n") end
            elseif event.type == "limit" then flush(row) append(row, t("terminal_limit") .. "\n")
            elseif event.type == "exit" then
                sched.off("proc", id)
                row.id, row.writing = nil, nil
                flush(row)
                append(row, "\n" .. t("terminal_end", event.number) .. "\n")
            end
            refresh()
        end)
        return true
    end

    -- Submit one line. Preserve unencodable input for correction instead of replacing characters.
    --@param event table Run button or Enter key notification.
    --@return nil No return value.
    --@effect Sends bytes only to the selected interpreter and retains a bounded local recall history.
    local function execute(event)
        local row, text = selected, native.ui_text(input)
        if not row or row.writing or not installed[row.name] then return end
        if event.id == form and native.ui_focus_id() ~= input then return end
        local bytes = row.name == "pwsh" and text or native.text_ansi(text, 1)
        if not bytes or row.name ~= "pwsh" and native.text_decode(bytes, "oem") ~= text then
            append(row, t("terminal_encoding") .. "\n")
            return
        end
        if not row.id and not launch(row) then return end
        local ok, reason = native.proc_write(row.id, bytes .. "\r\n")
        if not ok then append(row, tostring(reason) .. "\n") return end
        row.writing = true
        flush(row)
        local prompt = row.name == "cmd" and row.log:match("> $") and "" or "> "
        append(row, prompt .. text .. "\n")
        if text ~= "" and row.history[#row.history] ~= text then
            row.history[#row.history + 1] = text
            if #row.history > 60 then table.remove(row.history, 1) end
        end
        row.cursor, row.temp = nil, ""
        native.ui_text(input, "")
        native.ui_focus(input)
        refresh()
    end
    kit.on(run, "click", execute)
    kit.on(form, "ok", execute)
    -- Preserve the draft at the end of the recall buffer.
    --@param event table History direction, minus one for an older entry.
    --@return nil No return value.
    --@effect Moves the caret to the end of the recalled command.
    kit.on(input, "history", function(event)
        local row = selected
        if not row.cursor then row.temp, row.cursor = native.ui_text(input), #row.history + 1 end
        row.cursor = math.max(1, math.min(#row.history + 1, row.cursor + event.number))
        native.ui_text(input, row.history[row.cursor] or row.temp)
        native.ui_focus(input, true)
    end)
    -- Stop only the selected process and any children in its job.
    --@param event table Stop button activation.
    --@return nil No return value.
    --@effect Requests termination, keeping previous output readable.
    kit.on(stop, "click", function(event) if selected.id then native.proc_kill(selected.id) end end)
    -- Clear the selected display without resetting its process or directory.
    --@param event table Clear button activation.
    --@return nil No return value.
    --@effect Removes buffered output and restores focus to the command line.
    kit.on(clear, "click", function(event)
        selected.log, selected.chunks = "", {}
        native.ui_rich_truncate(output, 0)
        native.ui_focus(input)
    end)

    -- Restore this interpreter's independent draft and output when selected.
    --@param name string Interpreter id.
    --@return nil No return value.
    --@effect Switches the display without launching a program or replaying a command.
    function ui.select(name)
        if not name then return end
        if selected then selected.draft = native.ui_text(input) end
        states[name] = states[name] or { name = name, history = {}, log = "", draft = "", chunks = {} }
        selected = states[name]
        native.ui_text(input, selected.draft)
        native.ui_reading(output, true)
        native.ui_rich_truncate(output, 0)
        if selected.log ~= "" then native.ui_rich_append(output, selected.log, { mono = true, scale = 94 }) end
        native.ui_reading(output, false, 0)
        native.ui_chat(output, "tail")
        refresh()
    end

    -- Fit the scrollable console under the interpreter order list.
    --@param w integer Page width.
    --@param h integer Scrollable page height.
    --@param top integer End of the priority group including the gap below it.
    --@return nil No return value.
    --@effect Reserves a stable input row and independently accessible buttons.
    function ui.layout(w, h, top)
        local x, y, span = kit.group(form, 2, t("terminal"), 12, top, w - 24, h - top - 9)
        kit.place(state, x, y + 4, span - 176, 25)
        kit.place(clear, x + span - 168, y, 81, 28)
        kit.place(stop, x + span - 81, y, 81, 28)
        kit.place(output, x, y + 34, span, h - y - 87)
        kit.place(input, x, h - 46, span - 94, 31)
        kit.place(run, x + span - 88, h - 46, 88, 31)
    end

    -- Cancel all shells owned by this page when it is destroyed or the application exits.
    --@param none Captures the private process map.
    --@return nil No return value.
    --@effect Detaches callbacks before terminating child jobs.
    function owner.cancel()
        for _, row in pairs(states) do
            if row.timer then row.timer() row.timer = nil end
            if row.id then sched.off("proc", row.id) native.proc_kill(row.id) row.id = nil end
        end
        owner.running = false
    end
    return ui
end

return M
