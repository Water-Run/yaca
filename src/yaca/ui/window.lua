--[[
Author: WaterRun
Date: 2026-12-12
File: window.lua
Description: The main window: workspace bar, RichEdit transcript, chat input with Send and Stop, status bar and menu. Renders conversation messages, streamed replies and tool activity into the transcript.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local markdown = require("yaca.ui.markdown")
local i18n = require("yaca.i18n")
local util = require("yaca.util")

local t = i18n.t
local M = {}

M.MENU = {
    new = 1001, open = 1002, workspace = 1003, data = 1004, exit = 1005,
    stop = 1101, compact = 1102, resume = 1103,
    model = 1201, standard = 1202, readonly = 1203,
    about = 1301,
}

M.COLORS = {
    user = 0x0969DA,
    assistant = 0x1A7F37,
    tool = 0x57606A,
    failed = 0xCF222E,
    notice = 0x8250DF,
    reasoning = 0x8C959F,
}

-- Create the main window and its controls (hidden until shown).
--@param handlers table Callbacks: submit(text), stop(), menu(id), change_workspace(), close().
--@return table Window object with handles and rendering state.
--@effect Creates native windows.
function M.create(handlers)
    local self = { handlers = handlers, stream = nil }
    self.window = kit.create("window", nil, { text = t("app_title"), width = 900, height = 640, min_width = 520, min_height = 380 })
    self.workspace_label = kit.create("label", self.window, { text = t("workspace") })
    self.workspace_path = kit.create("label", self.window, { text = "", ellipsis = true })
    self.change = kit.create("button", self.window, { text = t("change") })
    self.transcript = kit.create("rich", self.window)
    self.input = kit.create("input", self.window)
    self.send = kit.create("button", self.window, { text = t("send") })
    self.stop = kit.create("button", self.window, { text = t("stop") })
    self.status = kit.create("status", self.window)
    native.ui_enable(self.stop, false)
    native.ui_menu(self.window, {
        { text = t("menu_file"), items = {
            { id = M.MENU.new, text = t("menu_new") },
            { id = M.MENU.open, text = t("menu_open") },
            { separator = true },
            { id = M.MENU.workspace, text = t("menu_workspace") },
            { id = M.MENU.data, text = t("menu_data") },
            { separator = true },
            { id = M.MENU.exit, text = t("menu_exit") },
        } },
        { text = t("menu_chat"), items = {
            { id = M.MENU.stop, text = t("menu_stop") },
            { id = M.MENU.resume, text = t("menu_resume") },
            { id = M.MENU.compact, text = t("menu_compact") },
        } },
        { text = t("menu_settings"), items = {
            { id = M.MENU.model, text = t("menu_model") },
            { separator = true },
            { id = M.MENU.standard, text = t("menu_standard") },
            { id = M.MENU.readonly, text = t("menu_readonly") },
        } },
        { text = t("menu_help"), items = {
            { id = M.MENU.about, text = t("menu_about") },
        } },
    })

    -- Re-lay out controls when the window size changes.
    --@param event table Resize event (size packed in number).
    --@return nil No return value.
    kit.on(self.window, "resize", function(event)
        M.layout(self)
    end)
    -- Forward a window close request to the application.
    --@param event table Close event (unused).
    --@return nil No return value.
    kit.on(self.window, "close", function(event)
        handlers.close()
    end)
    -- Forward a menu command to the application.
    --@param event table Menu event; number is the item id.
    --@return nil No return value.
    kit.on(self.window, "menu", function(event)
        handlers.menu(event.number)
    end)
    -- Send the input text.
    --@param event table Submit or click event (unused).
    --@return nil No return value.
    local function submit(event)
        local text = util.trim(util.lf(native.ui_text(self.input)))
        if text ~= "" and handlers.submit(text) then native.ui_text(self.input, "") end
    end
    kit.on(self.input, "submit", submit)
    kit.on(self.send, "click", submit)
    -- Stop the running turn from the button.
    --@param event table Click event (unused).
    --@return nil No return value.
    kit.on(self.stop, "click", function(event)
        handlers.stop()
    end)
    -- Stop the running turn with Esc in the input box.
    --@param event table Escape event (unused).
    --@return nil No return value.
    kit.on(self.input, "escape", function(event)
        handlers.stop()
    end)
    -- Ask the application to choose another workspace.
    --@param event table Click event (unused).
    --@return nil No return value.
    kit.on(self.change, "click", function(event)
        handlers.change_workspace()
    end)
    return self
end

-- Position every control for the current client size.
--@param self table Window object.
--@return nil No return value.
--@effect Moves native controls.
function M.layout(self)
    local width, height = native.ui_size(self.window)
    native.ui_move(self.status, 0, 0, 0, 0)
    local _, status_height = native.ui_size(self.status)
    local px = kit.px
    local margin, button_width, input_height, bar_height = px(8), px(84), px(78), px(24)
    native.ui_move(self.workspace_label, margin, margin + px(4), px(70), px(18))
    native.ui_move(self.workspace_path, margin + px(74), margin + px(4), width - margin * 3 - px(74) - button_width, px(18))
    native.ui_move(self.change, width - margin - button_width, margin, button_width, bar_height)
    local top = margin + bar_height + margin
    local input_top = height - status_height - margin - input_height
    native.ui_move(self.transcript, margin, top, width - margin * 2, math.max(px(60), input_top - margin - top))
    native.ui_move(self.input, margin, input_top, width - margin * 3 - button_width, input_height)
    native.ui_move(self.send, width - margin - button_width, input_top, button_width, px(34))
    native.ui_move(self.stop, width - margin - button_width, input_top + input_height - px(34), button_width, px(34))
end

-- Show the window for the first time.
--@param self table Window object.
--@return nil No return value.
--@effect Shows and activates the window, focusing the input.
function M.show(self)
    M.layout(self)
    native.ui_show(self.window, true)
    native.ui_focus(self.input)
end

-- Update the title bar and workspace bar.
--@param self table Window object.
--@param workspace string Absolute workspace folder.
--@param title string|nil Conversation title.
--@return nil No return value.
--@effect Changes window texts.
function M.set_context(self, workspace, title)
    native.ui_text(self.workspace_path, workspace)
    local caption = t("app_title") .. " - " .. util.basename(workspace)
    if title and title ~= "" then caption = title .. " - " .. caption end
    native.ui_text(self.window, caption)
end

-- Update the status bar.
--@param self table Window object.
--@param state string Left part: what yaca is doing.
--@param detail string|nil Middle part: model and permission profile.
--@param usage string|nil Right part: token usage.
--@return nil No return value.
--@effect Repaints the status bar.
function M.set_status(self, state, detail, usage)
    self.status_text = { state or "", detail or self.status_text and self.status_text[2] or "", usage or self.status_text and self.status_text[3] or "" }
    local width = native.ui_size(self.window)
    native.ui_status(self.status, { math.floor(width * 0.42), math.floor(width * 0.78), -1 }, self.status_text)
end

-- Switch the input controls between idle and busy.
--@param self table Window object.
--@param busy boolean True while a turn runs.
--@param steer boolean|nil Allow additional messages during a normal turn.
--@return nil No return value.
--@effect Sets the send button caption and enables or disables buttons and menu items.
function M.set_busy(self, busy, steer)
    native.ui_enable(self.send, not busy or steer == true)
    native.ui_text(self.send, t(steer and "steer" or "send"))
    native.ui_enable(self.stop, busy)
    native.ui_enable(self.change, not busy)
    native.ui_menu_enable(self.window, M.MENU.stop, busy)
    for _, id in ipairs({ M.MENU.new, M.MENU.open, M.MENU.workspace, M.MENU.compact, M.MENU.model,
        M.MENU.standard, M.MENU.readonly }) do
        native.ui_menu_enable(self.window, id, not busy)
    end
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
--@return nil No return value.
--@effect Changes the transcript.
function M.speaker(self, who)
    if native.ui_rich_length(self.transcript) > 0 then M.append(self, "\n") end
    M.append(self, t(who == "user" and "you" or "assistant") .. "\n", { bold = true, color = M.COLORS[who] })
end

-- Show a user message.
--@param self table Window object.
--@param text string Message text.
--@return nil No return value.
--@effect Changes the transcript.
function M.user_message(self, text)
    M.speaker(self, "user")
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
    local first = util.truncate(util.lf(description):match("^[^\n]*") or "", 200)
    local suffix = state == "denied" and ("  [" .. t("denied") .. "]") or ""
    M.append(self, "\194\187 " .. name .. "  ", { bold = true, color = M.COLORS.tool })
    M.append(self, first .. suffix .. "\n", { mono = true, color = state == "denied" and M.COLORS.failed or M.COLORS.tool, scale = 92 })
end

-- Show the head of a tool result.
--@param self table Window object.
--@param text string Result text.
--@param failed boolean True when the call failed.
--@return nil No return value.
--@effect Changes the transcript.
function M.tool_result(self, text, failed)
    local lines = util.lines(util.lf(text))
    local shown = {}
    for index = 1, math.min(#lines, 6) do shown[#shown + 1] = util.truncate(lines[index], 160) end
    if #lines > 6 then shown[#shown + 1] = string.format("... (%d more lines)", #lines - 6) end
    M.append(self, table.concat(shown, "\n") .. "\n", {
        mono = true, scale = 88, indent = 14, color = failed and M.COLORS.failed or M.COLORS.reasoning,
    })
end

-- Show a short system notice.
--@param self table Window object.
--@param text string Notice text.
--@param failed boolean|nil True to show it as an error.
--@return nil No return value.
--@effect Changes the transcript.
function M.notice(self, text, failed)
    if self.stream then M.end_reply(self, table.concat(self.stream.text)) end
    M.append(self, text .. "\n", { italic = not failed, color = failed and M.COLORS.failed or M.COLORS.notice })
end

-- Clear the transcript and show the welcome text.
--@param self table Window object.
--@param setup_needed boolean True when no model is configured yet.
--@return nil No return value.
--@effect Replaces the transcript.
function M.welcome(self, setup_needed)
    M.truncate(self, 0)
    self.stream = nil
    M.append(self, t("welcome_title") .. "\n", { bold = true, scale = 120 })
    M.append(self, t("welcome_body") .. "\n", { color = M.COLORS.tool })
    if setup_needed then M.append(self, "\n" .. t("need_setup") .. "\n", { bold = true, color = M.COLORS.failed }) end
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
            M.user_message(self, message.content)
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
