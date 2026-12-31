--[[
Author: WaterRun
Date: 2027-01-01
File: terminal.lua
Description: Manual, local line terminal with one persistent process per selected Windows interpreter. No commands or output are added to a model session or saved to disk.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local sched = require("yaca.sched")
local util = require("yaca.util")
local codec = require("yaca.text")
local tools = require("yaca.agent.tools")
local ink = require("yaca.ui.ink")
local t = require("yaca.i18n").t
local M = {}

-- Normalize line endings, strip console control sequences and decode each line on its own.
--@param bytes string Bounded byte batch from the local shell.
--@return string Displayable UTF-8.
local function decode(bytes)
    return util.lf(util.valid_utf8((codec.console(bytes):gsub("\27%[[%d;?]*[a-zA-Z]", ""))))
end

-- Count RichEdit character positions in UTF-8 text whose line endings have already been normalized.
--@param text string Valid UTF-8 text with LF breaks.
--@return integer Number of UTF-16 code units.
local function units(text)
    local _, pairs = text:gsub("[\240-\244]", "")
    return utf8.len(text) + pairs
end

-- Add one colored range without changing terminal text or its protected boundary.
--@param spans table Destination array of native token positions.
--@param first integer First UTF-16 position.
--@param last integer Exclusive end position.
--@param color table Foreground pair for both themes.
--@param bold boolean|nil Emphasize prompts and command names.
--@return nil No return value.
--@effect Appends one nonempty range.
local function mark(spans, first, last, color, bold)
    if last > first then spans[#spans + 1] = { first, last, color[1], color[2], bold and 1 or 0, 0 } end
end

-- Recognize simple shell tokens without interpreting or expanding any input.
--@param spans table Colored ranges to extend.
--@param first integer UTF-16 start of the command.
--@param text string Single typed or submitted command.
--@param cmd boolean True for cmd.exe syntax.
--@return nil No return value.
--@effect Colors the executable, options, quoted strings, variables, pipes and comments.
local function command(spans, first, text, cmd)
    local pos, head, limit = 1, true, #spans + 512
    while pos <= #text and #spans < limit do
        local c, stop, color, bold = text:sub(pos, pos), nil, nil, false
        if c:match("%s") then
            stop = text:match("^%s+()", pos)
        elseif c == "#" and not cmd then
            stop, color = #text + 1, ink.muted
        elseif c == '"' or c == "'" and not cmd then
            local quote = text:find(c, pos + 1, true)
            stop, color, head = (quote or #text) + 1, ink.green, false
        elseif c:match("[|&;<>]") then
            stop, color, head = pos + 1, ink.orange, c ~= ">" and c ~= "<"
        else
            stop = text:match(cmd and '^[^%s"|&<>;]+()' or [[^[^%s"'|&<>;]+()]], pos)
            local token = text:sub(pos, stop - 1)
            if cmd and head and token:lower() == "rem" then stop, color = #text + 1, ink.muted
            elseif cmd and token:find("%%[^%%]+%%") or not cmd and c == "$" then color = ink.purple
            elseif head then color, bold = ink.sky, true
            elseif c == "-" or cmd and c == "/" then color = ink.purple
            elseif tonumber(token) then color = ink.gold end
            head = false
        end
        local last = first + units(text:sub(pos, stop - 1))
        if color then mark(spans, first, last, color, bold) end
        pos, first = stop, last
    end
end

-- Decorate diagnostic lines only, with a bounded pass for unusually large process bursts.
--@param spans table Destination for foreground ranges.
--@param first integer Starting UTF-16 offset of this output batch.
--@param text string Decoded process output.
--@return nil No return value.
--@effect Appends severity colors without interpreting terminal escape codes.
local function diagnostics(spans, first, text)
    local limit = #spans + 256
    for line in text:gmatch("[^\n]*\n?") do
        if #spans >= limit then break end
        local lead = line:sub(1, 96)
        local tag = (lead:match("^%s*%[?([%a]+)") or ""):upper()
        local color
        if tag == "ERROR" or tag == "FATAL" or tag == "FAILED" or tag == "FAIL" or lead:find("^%s*错误") then color = ink.red
        elseif tag == "WARN" or tag == "WARNING" or lead:find("^%s*警告") then color = ink.orange
        elseif tag == "OK" or tag == "SUCCESS" or tag == "PASS" or lead:find("^%s*成功") then color = ink.green end
        local last = first + units(line)
        if color then mark(spans, first, last, color) end
        first = last
    end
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
    local console = kit.create("rich", form, { terminal = true, mono = true, tip = t("terminal_input") })
    ui.console = console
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
        native.ui_enable(console, installed[name] ~= nil)
        native.ui_enable(stop, selected.id ~= nil)
    end


    local delayed
    -- Color only the modified suffix or all retained ranges when switching interpreters or themes.
    --@param first integer|nil First modified UTF-16 position. Omit for a complete refresh.
    --@param additions table|nil New output and command ranges, or nil for a full refresh.
    --@return nil No return value.
    --@effect Changes RichEdit attributes while preserving the selection and scroll anchor.
    local function paint(first, additions)
        if delayed then delayed() delayed = nil end
        if not selected then return end
        local spans = {}
        local prompt, input = native.ui_terminal(console, "bounds")
        local retained = additions or selected.spans
        table.move(retained, 1, #retained, 1, spans)
        mark(spans, prompt, input, ink.indigo, true)
        local draft = native.ui_terminal(console, "read")
        if #draft <= 16384 then command(spans, input, draft, selected.name == "cmd") end
        native.ui_tokens(console, spans, first or 0)
    end
    -- Style a burst of native input without redrawing the scrollback on every keystroke.
    --@param event table Editable line change.
    --@return nil No return value.
    --@effect Schedules one suffix update for the active interpreter.
    kit.on(console, "change", function(event)
        if delayed then return end
        -- Re-evaluate the command at the latest prompt, including output received in the interim.
        --@param none Captures the active console.
        --@return nil No return value.
        --@effect Clears the timer and applies the live command palette.
        delayed = sched.after(45, function()
            delayed = nil
            paint(native.ui_terminal(console, "bounds"), {})
        end)
    end)
    -- Recolor the current interpreter without executing its history.
    --@param event table Font or palette notification.
    --@return nil No return value.
    --@effect Reuses this interpreter's own token positions.
    kit.on(console, "restyle", function(event) paint() end)

    -- Coalesce output, retain a bounded set of color runs and keep their offsets aligned on trim.
    --@param row table Interpreter session.
    --@param text string Valid UTF-8 log fragment.
    --@param style string|table|nil Command echo, diagnostic color pair or plain process output.
    --@return nil No return value.
    --@effect Appends only to the matching shell and colors the modified suffix.
    local function append(row, text, style)
        if text == "" then return end
        local separator = row.log ~= "" and row.log:sub(-1) ~= "\n"
        local first, added = row.units, {}
        row.units = first + units(text)
        if style == "command" then
            local cursor = first + (separator and 1 or 0)
            mark(added, cursor, cursor + #row.prompt, ink.indigo, true)
            command(added, cursor + #row.prompt, text:sub(#row.prompt + (separator and 2 or 1), -2), row.name == "cmd")
        elseif style then mark(added, first, row.units, style)
        else diagnostics(added, first, text) end
        table.move(added, 1, #added, #row.spans + 1, row.spans)
        if #row.spans > 3072 then row.spans = table.move(row.spans, #row.spans - 2047, #row.spans, 1, {}) end
        row.log = row.log .. text
        local trim = #row.log > 384 * 1024
        if trim then
            local cut = utf8.offset(row.log, 0, #row.log - 256 * 1024)
            local removed, kept = units(row.log:sub(1, cut - 1)), {}
            row.log, row.units = row.log:sub(cut), row.units - removed
            for _, span in ipairs(row.spans) do
                if span[1] >= removed then
                    span[1], span[2] = span[1] - removed, span[2] - removed
                    kept[#kept + 1] = span
                end
            end
            row.spans = kept
        end
        if row ~= selected then return end
        if trim then
            local draft = native.ui_terminal(console, "read")
            native.ui_terminal(console, "reset", row.log, row.prompt)
            native.ui_terminal(console, "edit", draft)
            paint()
        else
            native.ui_terminal(console, "append", text, separator)
            paint(first, added)
        end
    end

    -- Show the bytes received so far. A character that is still being written waits for its remaining bytes.
    --@param row table Shell whose private buffer is ready.
    --@param all boolean|nil True before an exit, a notice or a new command, when nothing may be held back.
    --@return nil No return value.
    --@effect Stops its one-shot timer and appends complete received characters.
    local function flush(row, all)
        if row.timer then row.timer() row.timer = nil end
        if #row.chunks > 0 then
            local bytes = table.concat(row.chunks)
            local held = all and 0 or codec.unfinished(bytes)
            local text = decode(bytes:sub(1, #bytes - held))
            if row.marker then text = text:gsub("\n?" .. row.marker, "") end
            append(row, text)
            row.chunks = held > 0 and { bytes:sub(-held) } or {}
        end
    end

    -- Bind one process to its original interpreter. A selection change never redirects its output.
    --@param row table Terminal session to start.
    --@return boolean True when the interpreter was launched.
    --@effect Creates a local pipe pair, registers its event handler and remembers the initial directory.
    local function launch(row)
        local path = installed[row.name]
        if not path or path:find('"', 1, true) then return false end
        row.marker = row.name == "cmd" and ("_yaca_" .. util.hex(native.random_bytes(8)) .. "_") or nil
        local options = row.marker and (' /D /Q /K "prompt ' .. row.marker .. '"') or " -NoLogo -NoProfile -NoExit -Command -"
        row.cwd = app.workspace
        local id, reason, root = native.proc_start('"' .. tools.system_path(path) .. '"' .. options, row.cwd, nil, true, not row.marker)
        if not id then append(row, require("yaca.failure").explain(reason) .. "\n", ink.red) return false end
        row.id = id
        if reason then append(row, t("terminal_letter", reason, root) .. "\n") end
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
                if event.number == 0 then append(row, t("terminal_end", 1) .. "\n", ink.red) end
            elseif event.type == "limit" then flush(row, true) append(row, t("terminal_limit") .. "\n", ink.red)
            elseif event.type == "exit" then
                sched.off("proc", id)
                row.id, row.writing = nil, nil
                flush(row, true)
                if event.data == "cancelled-tree" then append(row, t("process_tree_check") .. "\n", ink.red) end
                append(row, "\n" .. t("terminal_end", event.number) .. "\n", event.number == 0 and ink.green or ink.red)
            end
            refresh()
        end)
        return true
    end

    -- Submit one line. Preserve unencodable input for correction instead of replacing characters.
    --@param event table Explicit Enter key notification from the live prompt.
    --@return nil No return value.
    --@effect Sends bytes only to the selected interpreter and retains a bounded local recall history.
    local function execute(event)
        local row, text = selected, native.ui_terminal(console, "read")
        if not row or row.writing or not installed[row.name] then return end
        if text:find("[\r\n]") or utf8.len(text) > 4096 then
            native.ui_text(state, t("terminal_single"))
            return
        end
        local bytes = row.name == "pwsh" and text or native.text_ansi(text, 1)
        if not bytes or row.name ~= "pwsh" and native.text_decode(bytes, "oem") ~= text then
            append(row, t("terminal_encoding") .. "\n", ink.red)
            return
        end
        if not row.id and not launch(row) then return end
        local ok, reason = native.proc_write(row.id, bytes .. "\r\n")
        if not ok then append(row, require("yaca.failure").explain(reason) .. "\n", ink.red) return end
        row.writing = true
        flush(row, true)
        native.ui_terminal(console, "edit", "")
        append(row, (row.log ~= "" and row.log:sub(-1) ~= "\n" and "\n" or "") .. row.prompt .. text .. "\n", "command")
        if text ~= "" and row.history[#row.history] ~= text then
            row.history[#row.history + 1] = text
            if #row.history > 60 then table.remove(row.history, 1) end
        end
        row.cursor, row.temp = nil, ""
        native.ui_focus(console)
        refresh()
    end
    kit.on(console, "submit", execute)
    -- Preserve the draft at the end of the recall buffer.
    --@param event table History direction, minus one for an older entry.
    --@return nil No return value.
    --@effect Moves the caret to the end of the recalled command.
    kit.on(console, "history", function(event)
        local row = selected
        if not row.cursor then row.temp, row.cursor = native.ui_terminal(console, "read"), #row.history + 1 end
        row.cursor = math.max(1, math.min(#row.history + 1, row.cursor + event.number))
        native.ui_terminal(console, "edit", row.history[row.cursor] or row.temp)
        paint(native.ui_terminal(console, "bounds"), {})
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
        selected.log, selected.chunks, selected.units, selected.spans = "", {}, 0, {}
        local draft = native.ui_terminal(console, "read")
        native.ui_terminal(console, "reset", "", selected.prompt)
        native.ui_terminal(console, "edit", draft)
        paint()
        native.ui_focus(console)
    end)

    -- Restore this interpreter's independent draft and output when selected.
    --@param name string Interpreter id.
    --@return nil No return value.
    --@effect Switches the display without launching a program or replaying a command.
    function ui.select(name)
        if not name or selected and selected.name == name then return end
        if selected then
            selected.draft = native.ui_terminal(console, "read")
            selected.anchor = native.ui_terminal(console, "position")
        end
        states[name] = states[name] or { name = name, prompt = name .. ">> ", units = 0, spans = {}, history = {}, log = "", draft = "", chunks = {} }
        selected = states[name]
        native.ui_terminal(console, "reset", selected.log, selected.prompt)
        native.ui_terminal(console, "edit", selected.draft)
        paint()
        if selected.anchor then native.ui_terminal(console, "restore", selected.anchor) end
        refresh()
    end

    -- Keep one continuous scrolling document between the shell toolbar and status.
    --@param w integer Page width.
    --@param h integer Available page height.
    --@param top integer First row below the toolbar and optional priority editor.
    --@return nil No return value.
    --@effect Reserves the full inner frame for scrollback and the live command.
    function ui.layout(w, h, top)
        kit.place(clear, w - 168, 8, 75, 32)
        kit.place(stop, w - 87, 8, 75, 32)
        kit.group(form, 2, "", 8, top - 9, w - 16, h - top - 28)
        kit.place(console, 16, top + 8, w - 32, h - top - 53)
        kit.place(state, 14, h - 31, w - 28, 24)
    end

    -- Cancel all shells owned by this page when it is destroyed or the application exits.
    --@param none Captures the private process map.
    --@return nil No return value.
    --@effect Detaches callbacks before terminating child jobs.
    function owner.cancel()
        if delayed then delayed() delayed = nil end
        for _, row in pairs(states) do
            if row.timer then row.timer() row.timer = nil end
            if row.id then sched.off("proc", row.id) native.proc_kill(row.id) row.id = nil end
        end
        owner.running = false
    end
    return ui
end

return M
