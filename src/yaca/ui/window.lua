--[[
Author: WaterRun
Date: 2026-12-12
File: window.lua
Description: Main conversation view with recent sessions, workspace and model actions, a RichEdit transcript and an adaptive task editor.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local motion = require("yaca.ui.motion")
local layout = require("yaca.ui.layout")
local markdown = require("yaca.ui.markdown")
local ink = require("yaca.ui.ink")
local permission = require("yaca.agent.permission")
local i18n = require("yaca.i18n")
local util = require("yaca.util")

local t, place = i18n.t, kit.place
local M = {}

M.MENU = {
    new = 1001, open = 1002, workspace = 1003, data = 1004, exit = 1005, panel = 1006, document = 1007,
    stop = 1101, compact = 1102, resume = 1103, copy = 1104, btw = 1105, preview = 1106,
    model = 1201, standard = 1202, readonly = 1203, permissions = 1204, appearance = 1205, options = 1206, yolo = 1207, user = 1208, connections = 1209, ssh = 1210,
    about = 1301, help = 1302, updates = 1303,
}

M.COLORS = {
    user = ink.sky, assistant = ink.indigo, tool = ink.purple,
    failed = ink.red, notice = ink.gold, reasoning = ink.muted,
}

-- Connect a native push button to the same command used by the menu and keyboard.
--@param self table Main view and controller callbacks.
--@param command integer Menu command id.
--@param options table Native button properties.
--@return integer Button id.
--@effect Creates a child button and registers its click handler.
local function action(self, command, options)
    local id = kit.create("button", self.window, options)
    -- Route the click through the controller's busy and permission checks.
    --@param event table Native click notification.
    --@return nil No return value.
    --@effect Runs the selected command.
    kit.on(id, "click", function(event) self.handlers.menu(command) end)
    return id
end

-- Build the permanent navigation and new-conversation controls.
--@param self table Main view.
--@return nil No return value.
--@effect Creates children and registers history and starter actions.
local function navigation(self)
    local root = self.window
    self.new = action(self, M.MENU.new, { text = t("new"), primary = true, rail = true, symbol = "plus" })
    self.open = action(self, M.MENU.open, { text = t("history"), flat = true, rail = true, left = true, symbol = "search" })
    self.recent_label = kit.create("label", root, { text = t("recent"), muted = true, rail = true, small = true })
    self.recent = kit.create("list", root, { rail = true })
    self.empty = kit.create("label", root, { text = t("no_sessions"), muted = true, rail = true })
    self.options = action(self, M.MENU.options, { text = t("options"), flat = true, rail = true, left = true, symbol = "settings" })
    self.about = action(self, M.MENU.about, { text = t("about_short"), flat = true, rail = true, left = true, symbol = "info" })
    self.rail = { self.new, self.open, self.recent_label, self.about, self.options }
    -- Load the selected recent session by its stable file id.
    --@param event table Selection notification.
    --@return nil No return value.
    --@effect Asks the controller to switch the conversation.
    kit.on(self.recent, "select", function(event)
        local item = self.history[native.ui_index(self.recent)]
        if item then self.handlers.open(item.id) end
    end)
    self.hero = kit.create("logo", root)
    self.example_label = kit.create("label", root, { text = t("examples"), small = true, muted = true })
    self.greeting = kit.create("label", root, { title = true })
    self.intro = kit.create("label", root, { muted = true })
    self.setup = action(self, M.MENU.model, { text = t("connect"), primary = true, symbol = "arrow" })
    self.starters = {}
    for index, symbol in ipairs({ "folder", "disk", "monitor" }) do
        local id = kit.create("button", root, { text = t("starter_" .. index), tile = true, symbol = symbol })
        self.starters[index] = id
        -- Insert an editable example without submitting it or losing a draft.
        --@param event table Click notification.
        --@return nil No return value.
        --@effect Appends the example to the input and moves focus to it.
        kit.on(id, "click", function(event)
            local draft = native.ui_text(self.input)
            native.ui_text(self.input, (draft ~= "" and draft .. "\r\n" or "") .. t("example_" .. index))
            native.ui_focus(self.input)
        end)
    end
end

-- Create the main window and its controls without showing the window.
--@param handlers table Callbacks submit(text, priority), menu(id), open(session_id), close().
--@return table Window handles and rendering state.
--@effect Creates native windows and installs the application menu and handlers.
function M.create(handlers)
    local self = { handlers = handlers, history = {}, welcome = true }
    local root = kit.create("window", nil, {
        text = t("app_title"), width = 1088, height = 736, min_width = 520, min_height = 410,
    })
    self.window = root
    navigation(self)
    self.title = kit.create("label", root, { heading = true, end_ellipsis = true })
    self.workspace_path = kit.create("label", root, { ellipsis = true, muted = true })
    local admin = native.sys_admin()
    self.identity = action(self, M.MENU.permissions, { symbol = "uac", flat = true, left = true,
        text = t(admin == nil and "badge_unknown" or admin and "badge_admin" or "badge_user") })
    self.change = action(self, M.MENU.workspace, { text = t("change"), symbol = "folder", flat = true, left = true })
    self.resume = action(self, M.MENU.resume, { text = t("resume"), primary = true })
    self.transcript = kit.create("rich", root)
    self.input = kit.create("input", root)
    self.model = action(self, M.MENU.model, { flat = true, left = true, symbol = "model" })
    self.modes, self.mode_order = {}, permission.order
    for i, key in ipairs(permission.order) do
        self.modes[key] = action(self, M.MENU[key], { text = i == 1 and "STD" or permission.labels[i],
            flat = true, segment = true })
    end
    self.btw = action(self, M.MENU.btw, { text = t("btw"), symbol = "chat", left = true, flat = true })
    self.stop = action(self, M.MENU.stop, { text = t("stop"), danger = true, symbol = "stop" })
    self.send = kit.create("button", root, { text = t("send"), primary = true, symbol = "send" })
    self.status = kit.create("label", root, { muted = true, small = true, end_ellipsis = true })
    self.usage = kit.create("label", root, { muted = true, small = true, right = true })
    native.ui_menu(root, {
        { text = t("menu_file"), items = {
            { id = M.MENU.new, text = t("menu_new") .. "\tCtrl+N" },
            { id = M.MENU.open, text = t("menu_open") .. "\tCtrl+O" },
            { separator = true },
            { id = M.MENU.document, text = t("menu_document") .. "\tCtrl+M" },
            { id = M.MENU.workspace, text = t("menu_workspace") .. "\tCtrl+Shift+O" },
            { id = M.MENU.data, text = t("menu_data") },
            { separator = true },
            { id = M.MENU.exit, text = t("menu_exit") },
        } },
        { text = t("menu_chat"), items = {
            { id = M.MENU.btw, text = t("menu_btw") .. "\tCtrl+J" },
            { id = M.MENU.stop, text = t("menu_stop") .. "\tEsc" },
            { id = M.MENU.resume, text = t("menu_resume") },
            { id = M.MENU.compact, text = t("menu_compact") },
            { separator = true },
            { id = M.MENU.preview, text = t("menu_preview") },
            { id = M.MENU.copy, text = t("menu_copy") .. "\tCtrl+Shift+C" },
            { id = M.MENU.panel, text = t("menu_panel") .. "\tCtrl+B" },
        } },
        { text = t("menu_settings"), items = {
            { id = M.MENU.options, text = t("options") .. "..." },
            { id = M.MENU.connections, text = t("connections") .. "..." },
            { id = M.MENU.ssh, text = "SSH..." },
            { id = M.MENU.model, text = t("menu_model") .. "\tCtrl+," },
            { id = M.MENU.appearance, text = t("menu_appearance") },
            { separator = true },
            { id = M.MENU.permissions, text = t("menu_permissions") },
            { separator = true },
            { id = M.MENU.standard, text = "Std" },
            { id = M.MENU.readonly, text = "Readonly" },
            { id = M.MENU.yolo, text = "Yolo" },
            { id = M.MENU.user, text = "User" },
        } },
        { text = t("menu_help"), items = {
            { id = M.MENU.help, text = t("menu_guide") .. "\tF1" },
            { id = M.MENU.updates, text = t("menu_updates") },
            { id = M.MENU.about, text = t("menu_about") },
        } },
    })
    -- Resize the controls to the current client area.
    --@param event table Resize event.
    --@return nil No return value.
    --@effect Applies the new responsive layout.
    kit.on(root, "resize", function(event) M.layout(self) end)
    -- Close the conversation window.
    --@param event table Close notification.
    --@return nil No return value.
    --@effect Runs the controller's shutdown path.
    kit.on(root, "close", function(event) handlers.close() end)
    -- Route a native menu command.
    --@param event table Menu event with the command id in number.
    --@return nil No return value.
    --@effect Invokes the matching controller action.
    kit.on(root, "menu", function(event) handlers.menu(event.number) end)
    -- Translate native virtual keys; Shift adds 256 for Ctrl shortcuts.
    --@param event table Shortcut event with its virtual key in number.
    --@return nil No return value.
    --@effect Focuses the editor or dispatches a menu command.
    kit.on(root, "shortcut", function(event)
        local commands = { [27] = M.MENU.stop, [112] = M.MENU.help, [188] = M.MENU.model,
            [66] = M.MENU.panel, [74] = M.MENU.btw, [77] = M.MENU.document, [78] = M.MENU.new, [79] = M.MENU.open, [335] = M.MENU.workspace, [323] = M.MENU.copy }
        if event.number == 76 then native.ui_focus(self.input)
        elseif commands[event.number] then handlers.menu(commands[event.number]) end
    end)
    -- Keep unsent text while configuring a model or waiting for a turn to finish.
    --@param event table Submit or button event.
    --@return nil No return value.
    --@effect Starts or redirects a turn and clears accepted input.
    local function submit(event)
        local text = util.trim(util.lf(native.ui_text(self.input)))
        if text ~= "" and handlers.submit(text, event.type == "submit" and event.number or 1) then native.ui_text(self.input, "") end
        if text == "" then native.ui_focus(self.input) end
    end
    kit.on(self.input, "submit", submit)
    kit.on(self.send, "click", submit)
    return self
end

-- Size the controls for the current client area and session state.
--@param self table Main view.
--@return nil No return value.
--@effect Positions controls and hides secondary actions that do not fit.
function M.layout(self)
    local width, height = native.ui_size(self.window)
    local dpi = kit.px(96)
    width, height = (width * 96) // dpi, (height * 96) // dpi
    local g = layout.measure(width, height, self.collapsed, self.needs_setup)
    self.wide = g.wide
    native.ui_menu_check(self.window, M.MENU.panel, g.rail > 0)
    native.ui_menu_enable(self.window, M.MENU.panel, g.wide)
    local rail, left, right = g.rail, g.left, g.right
    local px = kit.px
    native.ui_frame(self.window, px(rail), px(g.header), px(left), px(g.top), px(right), px(g.bottom))
    for _, id in ipairs(self.rail) do native.ui_show(id, rail > 0) end
    native.ui_show(self.recent, rail > 0 and #self.history > 0)
    native.ui_show(self.empty, rail > 0 and #self.history == 0)
    if rail > 0 then
        place(self.new, 12, 12, rail - 24, 36)
        place(self.open, 0, 54, rail - 1, 36)
        place(self.recent_label, 12, 104, rail - 24, 20)
        place(self.empty, 12, 132, rail - 24, 48)
        place(self.recent, 0, 128, rail - 1, height - 236)
        place(self.options, 0, height - 96, rail - 1, 40)
        place(self.about, 0, height - 56, rail - 1, 40)
    end
    local head_y = (g.header - 56) // 2
    -- Place the two persistent actions in one column, aligned with the title and path.
    local action_left = right - 116
    local text_width = action_left - left - (self.resumable and 140 or 12)
    local inset = self.welcome and 0 or g.header - 16
    place(self.title, left + inset, head_y, text_width - inset, 31)
    place(self.workspace_path, left + inset, head_y + 30, text_width - inset, 22)
    place(self.identity, action_left, head_y - 2, 116, 30)
    place(self.change, action_left, head_y + 28, 116, 30)
    place(self.resume, action_left - 128, head_y + 10, 120, 36)
    native.ui_show(self.resume, self.resumable == true)
    local show = self.welcome
    native.ui_show(self.transcript, not show)
    for _, id in ipairs({ self.greeting, self.intro }) do native.ui_show(id, show) end
    native.ui_show(self.setup, show and self.needs_setup)
    place(self.transcript, left, g.header + 10, g.width, g.top - g.header - 20)
    local x, y, w = g.block_x, g.block_y, g.block_width
    local text_x = x + g.hero + 16
    if show then
        place(self.hero, x, y, g.hero, g.hero)
    else
        local size = g.header - 20
        place(self.hero, left - 4, 10, size, size)
    end
    place(self.greeting, text_x, y, x + w - text_x, 43)
    place(self.intro, text_x, y + 44, x + w - text_x, 35)
    place(self.setup, text_x, y + (g.full and 88 or 73), 184, g.full and 40 or 32)
    native.ui_show(self.example_label, show and g.full)
    place(self.example_label, x, g.tile_y - 28, w, 20)
    for index, id in ipairs(self.starters) do
        local rect = g.tiles[index]
        native.ui_show(id, show and rect ~= nil)
        if rect then place(id, table.unpack(rect)) end
    end
    place(self.input, left + 16, g.top + 12, g.width - 32, g.actions - g.top - 16)
    local compact = g.width < 572
    local unit, active = compact and 27 or 34, compact and 80 or 92
    local available = g.width - (self.busy and 302 or 210) - unit * 3 - active - 24
    local model_width = available >= 82 and math.min(226, available) or 0
    native.ui_show(self.model, model_width > 0)
    if model_width > 0 then place(self.model, left + 4, g.actions, model_width, 40) end
    local start = left + model_width + 8
    for _, key in ipairs(self.mode_order) do
        local width = self.current_mode == key and active or unit
        place(self.modes[key], start, g.actions + 4, width, 32)
        start = start + width + 2
    end
    place(self.btw, right - (self.busy and 302 or 210), g.actions, 88, 40)
    native.ui_show(self.stop, self.busy == true)
    place(self.stop, right - 210, g.actions, 88, 40)
    place(self.send, right - 118, g.actions, 114, 40)
    local stats = math.min(320, g.width // 2)
    place(self.status, left, g.footer, g.width - stats - 8, 20)
    place(self.usage, right - stats, g.footer, stats, 20)
end

-- Toggle the navigation panel when the client is wide enough to display it.
--@param self table Main view.
--@return nil No return value.
--@effect Reflows the window and focuses the task editor.
function M.toggle_panel(self)
    if not self.wide then return end
    self.collapsed = not self.collapsed
    M.layout(self)
    native.ui_focus(self.input)
end

-- Show the window for the first time.
--@param self table Window object.
--@return nil No return value.
--@effect Shows and activates the window, focusing the input.
function M.show(self)
    M.layout(self)
    native.ui_show(self.window, true)
    native.ui_focus(self.input)
    self.shown = true
    motion.set(self, self.welcome and "welcome" or "idle")
end

-- Replace the sidebar summaries and select the active conversation, if saved.
--@param self table Main view.
--@param list table Ordered session summaries.
--@param current string Current session id.
--@return nil No return value.
--@effect Populates the list and refreshes its empty state.
function M.set_history(self, list, current)
    self.history = list
    local rows, selected = {}, 0
    for index, item in ipairs(list) do
        rows[index] = kit.session_row(item, true)
        if item.id == current then selected = index end
    end
    native.ui_items(self.recent, rows, selected)
    M.layout(self)
end

-- Update window titles, workspace and available actions.
--@param self table Window handles and layout state.
--@param session table Active conversation.
--@param resumable boolean Whether the last submitted task can continue.
--@param copyable boolean Whether a completed text reply can be copied.
--@return nil No return value.
--@effect Updates the header and relays changes to its button layout.
function M.set_context(self, session, resumable, copyable)
    local title = session.title ~= "" and session.title or t("new")
    native.ui_text(self.title, title)
    native.ui_text(self.workspace_path, session.workspace)
    native.ui_text(self.window, title .. "  -  yaca")
    native.ui_menu_enable(self.window, M.MENU.copy, copyable)
    native.ui_menu_enable(self.window, M.MENU.preview, copyable and not self.busy)
    if self.resumable ~= resumable then
        self.resumable = resumable
        M.layout(self)
    end
end

-- Update the model shortcut, permission switch and status line.
--@param self table Main view.
--@param state string Current task status.
--@param model string Displayed model name or setup action.
--@param usage string Usage summary or input shortcut hint.
--@param mode string|nil Current conversation mode.
--@return nil No return value.
--@effect Updates the editor controls and status text.
function M.set_status(self, state, model, usage, mode)
    native.ui_text(self.status, state)
    native.ui_text(self.model, model)
    native.ui_text(self.usage, usage)
    if mode and mode ~= self.current_mode then
        self.current_mode = mode
        for key, button in pairs(self.modes) do native.ui_segment(button, key == mode) end
        M.layout(self)
    end
end

-- Keep only actions safe for the current operation enabled.
--@param self table Main view.
--@param busy boolean True during a turn or manual compaction.
--@param steer boolean|nil Allow new instructions during a normal turn.
--@return nil No return value.
--@effect Changes captions and disables session and configuration changes while busy.
function M.set_busy(self, busy, steer)
    self.busy = busy
    if busy then motion.set(self, "waiting")
    elseif self.motion ~= "speaking" then motion.set(self, self.welcome and "welcome" or "idle") end
    native.ui_enable(self.send, not busy or steer == true)
    native.ui_text(self.send, t(steer and "steer" or "send"))
    native.ui_enable(self.stop, busy)
    native.ui_menu_enable(self.window, M.MENU.stop, busy)
    for _, id in ipairs({ self.new, self.open, self.recent, self.options, self.model, self.identity, self.change }) do
        native.ui_enable(id, not busy)
    end
    for _, id in ipairs({ M.MENU.new, M.MENU.open, M.MENU.document, M.MENU.workspace, M.MENU.compact, M.MENU.model, M.MENU.permissions,
        M.MENU.options, M.MENU.appearance, M.MENU.connections, M.MENU.ssh, M.MENU.updates }) do
        native.ui_menu_enable(self.window, id, not busy)
    end
    M.layout(self)
end

-- Append styled text to the transcript.
--@param self table Window object.
--@param text string UTF-8 text with LF line ends.
--@param style table|nil Style table for ui_rich_append.
--@return nil No return value.
--@effect Changes the transcript.
function M.append(self, text, style)
    if text == "" then return end
    -- Older RichEdit builds (seen on Windows Server 2008) drop an insertion that is only
    -- paragraph marks, so lone newlines are held and prepended to the next append.
    if text:match("^\n+$") then
        self.pending_newlines = (self.pending_newlines or "") .. text
        return
    end
    text = (self.pending_newlines or "") .. text
    self.pending_newlines = nil
    native.ui_rich_append(self.transcript, text, style or {})
end

-- Delete the transcript from a character position to the end.
--@param self table Window object.
--@param position integer 0-based RichEdit character position.
--@return nil No return value.
--@effect Changes the transcript and drops held newlines.
function M.truncate(self, position)
    self.pending_newlines = nil
    if self.welcome then
        self.welcome = false
        motion.set(self, "idle")
        M.layout(self)
    end
    native.ui_rich_truncate(self.transcript, position)
end

-- Append rendered Markdown.
--@param self table Window object.
--@param text string Markdown text.
--@return nil No return value.
--@effect Changes the transcript.
function M.append_markdown(self, text)
    for _, segment in ipairs(markdown.render(util.lf(text))) do M.append(self, segment.text, segment.style) end
end

-- Start a new message block with a speaker label.
--@param self table Window object.
--@param who string "user" or "assistant".
--@param delivery string|nil User delivery choice for a message submitted during another task.
--@return nil No return value.
--@effect Changes the transcript.
function M.speaker(self, who, delivery)
    if native.ui_rich_length(self.transcript) > 0 then M.append(self, "\n") end
    local name = t(who == "user" and "you" or "assistant")
    M.append(self, name .. (delivery and "" or "\n"), { bold = true, color = M.COLORS[who] })
    if delivery then
        local colors = { guide = ink.sky, insert = ink.orange, queue = ink.purple }
        M.append(self, "   ·   " .. t("input_" .. delivery) .. "\n", { bold = true, scale = 90, color = colors[delivery] })
    end
end

-- Show a user message.
--@param self table Window object.
--@param text string Message text.
--@param delivery string|nil Delivery label for an in-flight instruction.
--@return nil No return value.
--@effect Changes the transcript.
function M.user_message(self, text, delivery)
    M.speaker(self, "user", delivery)
    M.append(self, text .. "\n")
end

-- Begin streaming an assistant reply.
--@param self table Window object.
--@return nil No return value.
--@effect Adds the speaker label and remembers where the reply starts.
function M.begin_reply(self)
    if self.stream then return end
    M.speaker(self, "assistant")
    self.stream = { start = native.ui_rich_length(self.transcript), text = {}, mode = nil }
end

-- Append one streamed delta.
--@param self table Window object.
--@param kind string "text" or "reasoning".
--@param text string Delta text.
--@return nil No return value.
--@effect Changes the transcript.
function M.stream_delta(self, kind, text)
    if kind == "text" then motion.set(self, "speaking") end
    M.begin_reply(self)
    local stream = self.stream
    if stream.mode == "reasoning" and kind == "text" then M.append(self, "\n") end
    stream.mode = kind
    if kind == "text" then stream.text[#stream.text + 1] = text end
    M.append(self, util.lf(text), kind == "reasoning" and { italic = true, color = M.COLORS.reasoning } or {})
end

-- Replace the streamed raw text with the rendered final reply.
--@param self table Window object.
--@param text string Final reply text.
--@return nil No return value.
--@effect Rewrites the end of the transcript.
function M.end_reply(self, text)
    if not self.stream then
        if text == "" then return end
        M.begin_reply(self)
    end
    M.truncate(self, self.stream.start)
    if text ~= "" then M.append_markdown(self, text) end
    self.stream = nil
end

-- Show a tool call line.
--@param self table Window object.
--@param name string Tool name.
--@param description string Human description; only its first line is shown.
--@param state string "running" or "denied".
--@return nil No return value.
--@effect Changes the transcript.
function M.tool_line(self, name, description, state)
    if self.stream then M.end_reply(self, table.concat(self.stream.text)) end
    local first = util.lf((util.truncate(description, 200))):match("^[^\n]*") or ""
    if first:sub(1, #name + 1) == name .. " " then first = first:sub(#name + 2) end
    local suffix = state == "denied" and ("  [" .. t("denied") .. "]") or ""
    M.append(self, "\194\187 " .. name .. "  ", { bold = true, color = M.COLORS.tool })
    M.append(self, first .. suffix .. "\n", { mono = true, color = state == "denied" and ink.orange or ink.sky, scale = 94 })
end

-- Show the head of a tool result.
--@param self table Window object.
--@param text string Result text.
--@param failed boolean True when the call failed.
--@return nil No return value.
--@effect Changes the transcript.
function M.tool_result(self, text, failed)
    if failed and text == "The user denied this action. Do not retry it; ask or choose another way." then
        text = t("tool_declined")
    end
    local lines = util.lines(util.lf(text))
    local shown = {}
    for index = 1, math.min(#lines, 6) do shown[#shown + 1] = util.truncate(lines[index], 160) end
    if #lines > 6 then shown[#shown + 1] = t("more_lines", #lines - 6) end
    for _, line in ipairs(shown) do
        for _, part in ipairs(ink.line(line, failed)) do M.append(self, part.text, part.style) end
    end
end

-- Show a short system notice.
--@param self table Window object.
--@param text string Notice text.
--@param failed boolean|nil True to show it as an error.
--@return nil No return value.
--@effect Changes the transcript.
function M.notice(self, text, failed)
    if self.stream then M.end_reply(self, table.concat(self.stream.text)) end
    M.append(self, text .. "\n", { italic = not failed, bold = failed, color = failed and M.COLORS.failed or M.COLORS.notice })
end

-- Clear the transcript and show the welcome text.
--@param self table Window object.
--@param setup_needed boolean True when no model is configured yet.
--@return nil No return value.
--@effect Replaces the transcript.
function M.welcome(self, setup_needed)
    M.truncate(self, 0)
    self.stream = nil
    self.welcome, self.needs_setup = true, setup_needed
    native.ui_text(self.greeting, t(setup_needed and "welcome_setup" or "welcome_title"))
    native.ui_text(self.intro, t(setup_needed and "need_setup" or "welcome_body"))
    M.layout(self)
    if self.shown then motion.set(self, "welcome") end
end

-- Render a whole saved conversation.
--@param self table Window object.
--@param messages table yaca messages.
--@return nil No return value.
--@effect Replaces the transcript.
function M.render_conversation(self, messages)
    M.truncate(self, 0)
    self.stream = nil
    for _, message in ipairs(messages) do
        if message.role == "user" then
            M.user_message(self, message.content, message.delivery)
        elseif message.role == "assistant" then
            if message.content ~= "" then
                M.speaker(self, "assistant")
                M.append_markdown(self, message.content)
            end
            for _, call in ipairs(message.tool_calls or {}) do
                M.tool_line(self, call.name, util.truncate(call.arguments, 200), "running")
            end
        elseif message.role == "tool" then
            M.tool_result(self, message.content, message.is_error)
        end
    end
end

return M
