--[[
Author: WaterRun
Date: 2026-12-25
File: window.lua
Description: Outer window commands and independent chat pages with a welcome view, RichEdit transcript, workspace, mode buttons and a task editor.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")
local kit = require("yaca.ui.kit")
local motion = require("yaca.ui.motion")
local layout = require("yaca.ui.layout")
local markdown = require("yaca.ui.markdown")
local ink = require("yaca.ui.ink")
local permission = require("yaca.agent.permission")
local i18n = require("yaca.i18n")
local util = require("yaca.util")
local json = require("yaca.json")

local t, place = i18n.t, kit.place
local commands = require("yaca.commands")
local attachments = require("yaca.ui.attachments")
local timeline = require("yaca.ui.timeline")
local scrollback = require("yaca.ui.scrollback")
local M = {}

M.MENU = {
    new = 1001, open = 1002, workspace = 1003, data = 1004, exit = 1005, close_tab = 1006, document = 1007,
    previous = 1008, next = 1009, focus = 1010, modes = 1011, priorities = 1012,
    stop = 1101, compact = 1102, resume = 1103, copy = 1104, btw = 1105, preview = 1106,
    standard = 1202, readonly = 1203, permissions = 1204, appearance = 1205, options = 1206, yolo = 1207, user = 1208, connections = 1209,
    about = 1301, help = 1302, updates = 1303, shortcuts = 1304, credits = 1305,
    project = 1306, issues = 1307,
    toggle = 1013, more = 1014, check = 1015, admin = 1016,
    marked = 1017, mark = 1018, storage = 1019,
    add_workspace = 1021, shells = 1211, lua = 1212, sounds = 1213, prompts = 1214, editor = 1022, git = 1023,
    config = 1024, move_left = 1025, move_right = 1026,
    zip = 1027, save_form = 1028, restart = 1029, rename = 1030, commands = 1031, notices = 1032,
    restart_now = 1033, settings_toggle = 1035, view_file = 1036,
}

M.COLORS = {
    user = ink.body, assistant = ink.indigo, tool = ink.purple,
    failed = ink.red, notice = ink.gold, reasoning = ink.muted,
}

-- Connect a native push button to the same command used by the menu and keyboard.
--@param self table Main view and controller callbacks.
--@param command integer Menu command id.
--@param options table Native button properties.
--@return integer Button id.
--@effect Creates a child button and registers its click handler.
local function action(self, command, options)
    local id = kit.create("button", self.page, options)
    -- Route the click through the controller's busy and permission checks.
    --@param event table Native click notification.
    --@return nil No return value.
    --@effect Runs the selected command.
    kit.on(id, "click", function(event) self.handlers.menu(command) end)
    return id
end

-- Apply one compound transcript edit with painting suspended, resuming it even when the edit fails.
-- An unmatched suspension would leave the transcript unpainted, showing whatever page was there before.
--@param self table Chat view owning the transcript.
--@param body function Edit to run; it receives no arguments.
--@return nil No return value.
--@effect Suspends and resumes transcript painting around the edit.
--@error Re-raises the edit's error, with its traceback, after painting has resumed.
local function batch(self, body)
    native.ui_chat(self.transcript, "begin")
    local ok, err = xpcall(body, debug.traceback)
    native.ui_chat(self.transcript, "end")
    if not ok then error(err, 0) end
end

-- Build the welcome area of a fresh tab.
--@param self table Per-conversation view.
--@return nil No return value.
--@effect Registers example buttons that edit only this tab's draft.
local function navigation(self)
    local root = self.page
    self.hero = kit.create("logo", root)
    self.greeting = kit.create("label", root, { title = true, center = true })
    self.intro = kit.create("label", root, { muted = true, center = true })
    self.setup = action(self, M.MENU.connections, { text = t("connect"), primary = true, symbol = "arrow" })
    self.recent_open = action(self, M.MENU.open, { text = t("recent_chats"), symbol = "running", section = true })
    self.folder_open = action(self, M.MENU.workspace, { text = t("folders"), symbol = "folder", section = true })
    self.recent_list = kit.create("list", root, { history = true, pinned = true, tip = t("tip_combined") })
    self.folder_list = kit.create("list", root)
    self.recent_none = kit.create("label", root, { text = t("no_sessions"), muted = true })
    self.folder_none = kit.create("label", root, { text = t("no_folders"), muted = true })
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
            self.suggest(true)
            native.ui_focus(self.input)
        end)
    end
end

-- Create the sole outer frame and its application-wide keyboard and menu commands.
--@param handlers table Controller callbacks menu(id), select(index) and close().
--@return integer Top-level window handle.
--@effect Creates the frame and binds commands independently of the selected document.
function M.shell(handlers)
    local root = kit.create("window", nil, {
        text = t("app_title"), width = 1088, height = 736, min_width = 520, min_height = 410,
    })
    native.ui_menu(root, {
        { text = t("menu_file"), items = {
            { id = M.MENU.new, text = t("menu_new") .. "\tCtrl+N" },
            { id = M.MENU.open, text = t("menu_open") .. "\tCtrl+O" },
            { id = M.MENU.marked, text = t("marked") },
            { separator = true },
            { id = M.MENU.workspace, text = t("menu_workspace") .. "\tCtrl+Shift+O" },
            { id = M.MENU.add_workspace, text = t("workspace_new") .. "..." },
            { id = M.MENU.data, text = t("menu_data") },
            { separator = true },
            { id = M.MENU.close_tab, text = t("close_tab") .. "\tCtrl+W" },
            { id = M.MENU.restart, text = t("restart") .. "..." },
            { id = M.MENU.exit, text = t("menu_exit") },
        } },
        { text = t("menu_edit"), items = {
            { id = 1401, text = t("edit_undo") .. "\tCtrl+Z" },
            { separator = true },
            { id = 1402, text = t("edit_cut") .. "\tCtrl+X" },
            { id = 1403, text = t("edit_copy") .. "\tCtrl+C" },
            { id = 1404, text = t("edit_paste") .. "\tCtrl+V" },
            { id = 1405, text = t("edit_delete") .. "\tDel" },
            { separator = true },
            { id = 1406, text = t("edit_all") .. "\tCtrl+A" },
            { id = 1407, text = t("edit_find") .. "\tCtrl+F" },
            { id = 1408, text = t("edit_next") .. "\tF3" },
        } },
        { text = t("menu_view"), items = {
            { id = M.MENU.toggle, text = t("navigation") .. "\tCtrl+B" },
            { separator = true },
            { id = M.MENU.focus, text = t("key_editor") .. "\tCtrl+L" },
            { id = M.MENU.previous, text = t("previous_tab") .. "\tCtrl+Shift+Tab" },
            { id = M.MENU.next, text = t("next_tab") .. "\tCtrl+Tab" },
            { id = M.MENU.move_left, text = t("tab_left") .. "\tCtrl+Shift+PgUp" },
            { id = M.MENU.move_right, text = t("tab_right") .. "\tCtrl+Shift+PgDn" },
        } },
        { text = t("menu_chat"), items = {
            { id = M.MENU.btw, text = t("menu_btw") .. "\tCtrl+J" },
            { id = M.MENU.mark, text = t("mark") .. "\tCtrl+D" },
            { id = M.MENU.rename, text = t("rename_chat") .. "...\tF2" },
            { id = M.MENU.stop, text = t("menu_stop") .. "\tEsc" },
            { id = M.MENU.resume, text = t("menu_resume") },
            { id = M.MENU.compact, text = t("menu_compact") },
            { separator = true },
            { id = M.MENU.preview, text = t("menu_preview") },
            { id = M.MENU.copy, text = t("menu_copy") .. "\tCtrl+Shift+C" },
            { separator = true },
            { id = M.MENU.standard, text = "Std" },
            { id = M.MENU.readonly, text = "Readonly" },
            { id = M.MENU.yolo, text = "Yolo" },
            { id = M.MENU.user, text = "User" },
            { separator = true },
            { id = M.MENU.permissions, text = t("menu_permissions") },
        } },
        { text = t("menu_tools"), items = {
            { id = M.MENU.document, text = t("reader") .. "\tCtrl+M" },
            { id = M.MENU.view_file, text = t("viewer_title") .. "..." },
            { id = M.MENU.shells, text = t("shells_title") .. "..." },
            { id = M.MENU.lua, text = t("lua_title") .. "..." },
            { separator = true },
            { id = M.MENU.zip, text = t("menu_zip") },
            { id = M.MENU.git, text = t("menu_git") },
        } },
        { text = t("menu_settings"), items = {
            { id = M.MENU.options, text = t("general") },
            { id = M.MENU.connections, text = t("menu_model") .. "\tCtrl+," },
            { id = M.MENU.modes, text = t("permission_modes") },
            { id = M.MENU.prompts, text = t("prompts_title") },
            { id = M.MENU.appearance, text = t("menu_appearance") },
            { id = M.MENU.sounds, text = t("sounds_title") },
            { id = M.MENU.priorities, text = t("send_options") },
            { id = M.MENU.shells, text = t("shells_title") },
            { id = M.MENU.lua, text = t("lua_title") },
            { id = M.MENU.storage, text = t("storage") },
            { separator = true },
            { id = M.MENU.config, text = t("open_config") },
            { id = M.MENU.admin, text = t("admin_request") .. "..." },
        } },
        { text = t("menu_help"), items = {
            { id = M.MENU.help, text = t("menu_guide") .. "\tF1" },
            { id = M.MENU.commands, text = t("cmd_reference") },
            { id = M.MENU.shortcuts, text = t("shortcuts") .. "\tCtrl+F1" },
            { separator = true },
            { id = M.MENU.issues, text = t("issues_link") },
            { id = M.MENU.project, text = t("github_link") },
            { id = M.MENU.updates, text = t("menu_updates") },
            { separator = true },
            { id = M.MENU.credits, text = t("credits") },
            { id = M.MENU.about, text = t("menu_about") },
        } },
    })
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
        local commands = { [27] = M.MENU.stop, [112] = M.MENU.help, [624] = M.MENU.shortcuts, [66] = M.MENU.toggle,
            [68] = M.MENU.mark, [188] = M.MENU.connections, [83] = M.MENU.save_form,
            [289] = M.MENU.move_left, [290] = M.MENU.move_right,
            [113] = M.MENU.rename,
            [84] = M.MENU.new, [87] = M.MENU.close_tab, [76] = M.MENU.focus,
            [9] = M.MENU.next, [265] = M.MENU.previous, [74] = M.MENU.btw, [77] = M.MENU.document, [78] = M.MENU.new, [79] = M.MENU.open, [335] = M.MENU.workspace, [323] = M.MENU.copy }
        if event.number >= 49 and event.number <= 57 then handlers.select(event.number - 48)
        elseif commands[event.number] then handlers.menu(commands[event.number]) end
    end)
    return root
end

-- Mount the shared message surface for a chat tab or a standalone temporary conversation.
--@param self table View owning a page, root window, input and status line.
--@return nil No return value.
--@effect Creates the transcript, code copy and follow controls and binds their local actions.
function M.mount_transcript(self)
    local root = self.page
    self.transcript = kit.create("rich", root, { chat = true })
    self.latest = kit.create("button", root, { text = t("follow_latest"), symbol = "down", tab = 3 })
    native.ui_show(self.latest, false)
    native.ui_flag(self.latest, 1)
    native.ui_tip(self.latest, t("follow_latest"))
    -- A quiet copy action appears on the code block under the pointer.
    self.codes = {}
    self.copy_code = kit.create("button", root, { text = t("copy_code"), symbol = "copy", tab = 4, rail = true })
    native.ui_tip(self.copy_code, t("copy_code_tip"))
    native.ui_code_button(self.transcript, self.copy_code)
    -- Copy the original source of the code block the button is shown on.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Writes the block's text to the clipboard and reports the result in the status line.
    kit.on(self.copy_code, "click", function(event)
        local block = self.codes[native.ui_code_hot(self.transcript)]
        if not block then return end
        local ok = native.ui_copy(self.window, (util.lf(block.text):gsub("\n", "\r\n")))
        native.ui_text(self.status, t(ok and "code_copied" or "copy_failed"))
        if ok then require("yaca.sound").play("copied") end
    end)
    -- The transcript alone decides whether the reader has scrolled to an earlier message.
    --@param event table One when detached from the bottom, zero on return.
    --@return nil No return value.
    --@effect Shows a compact action without moving the surrounding text.
    kit.on(self.transcript, "scroll", function(event)
        self.detached = event.number == 1
        if not self.detached and self.stream then M.flush_stream(self) end
        native.ui_show(self.latest, self.detached and not self.welcome and not self.suppress_latest)
    end)
-- Jump back to the newest scrollback page when needed and resume automatic scrolling.
--@param self table Conversation view.
--@return nil No return value.
--@effect Renders the tail page if viewing an earlier page, scrolls to the bottom and hides the floating arrow.
function M.follow(self)
    if self.pager and #self.pager.forward > 0 and not self.busy and not self.stream then
        native.ui_rich_top(self.transcript)
        M.render_conversation(self, self.pager.messages)
    end
    self.detached = false
    native.ui_chat(self.transcript, "follow")
    if self.stream then M.flush_stream(self) end
    native.ui_show(self.latest, false)
end

    -- Resume automatic scrolling at the last visible paragraph.
    --@param event table Activation of the arrow by keyboard or pointer.
    --@return nil No return value.
    --@effect Restores the draft editor and dismisses the arrow.
    kit.on(self.latest, "click", function(event)
        M.follow(self)
        native.ui_focus(self.input)
    end)
end

-- Build one conversation, including its own editor, transcript and welcome controls.
--@param tab table Native document descriptor.
--@param handlers table Submission, menu, model, effort, recent item and optional draft activity callbacks.
--@return table Persistent per-document view.
--@effect Creates page children and routes user messages only to this document.
function M.create(tab, handlers)
    local root = tab.page
    local self = { window = tab.root, page = root, handlers = handlers, welcome = true, has_draft = false }
    navigation(self)
    self.title = kit.create("label", root, { heading = true, end_ellipsis = true })
    self.workspace_path = kit.create("label", root, { ellipsis = true, muted = true })
    -- Reserve two rows for each of four optional columns, in order of reading priority.
    self.facts = {}
    for i = 1, 8 do
        self.facts[i] = { key = kit.create("label", root, { small = true, muted = true }),
            value = kit.create("label", root, { small = true, end_ellipsis = true }) }
    end
    self.resume = action(self, M.MENU.resume, { text = t("resume"), primary = true })
    M.mount_transcript(self)
    self.input = kit.create("input", root, { images = true })
    -- Expand a wrapped draft above the stationary command row.
    --@param event table Requested text height in logical pixels, capped at six lines.
    --@return nil No return value.
    --@effect Reflows this page only when the measured height changes.
    kit.on(self.input, "draft_height", function(event)
        self.draft_height = event.number
        M.layout(self)
    end)
    self.model = kit.create("combo", root)
    self.effort = kit.create("combo", root)
    native.ui_tip(self.effort, t("effort"))
    self.check = action(self, M.MENU.check, { text = t("test"), symbol = "light", flat = true, rail = true })
    self.modes, self.mode_order, self.weights = {}, permission.order, {}
    for i, key in ipairs(permission.order) do
        self.modes[key] = action(self, M.MENU[key], { text = permission.labels[i],
            flat = true, segment = true })
        native.ui_flag(self.modes[key], i)
        native.ui_tip(self.modes[key], permission.labels[i] .. "  ·  " .. t("tip_" .. key))
    end
    self.stop = action(self, M.MENU.stop, { text = t("stop"), danger = true })
    self.send = kit.create("button", root, { text = t("send"), primary = true })
    native.ui_tip(self.model, t("tip_model"))
    native.ui_tip(self.stop, t("stop") .. "  Esc")
    native.ui_tip(self.send, t("tip_send"))
    native.ui_tip(self.input, t("tip_input"))
    self.status = kit.create("label", root, { muted = true, small = true, end_ellipsis = true })
    self.usage = kit.create("label", root, { muted = true, small = true, right = true })
    self.completion = kit.create("list", root, { row_height = 32 })
    native.ui_flag(self.completion, 1)
    self.matches, self.prefix = {}, "/"
    native.ui_show(self.completion, false)
    -- Present local names and argument choices, leaving free text and paths untouched.
    --@param hide boolean|nil Explicitly dismiss the list.
    --@return nil No return value.
    --@effect Refreshes suggestions without moving the editor caret.
    function self.suggest(hide)
        local draft = native.ui_text(self.input)
        local present = draft ~= "" or self.images ~= nil
        if self.has_draft ~= present then
            self.has_draft = present
            if handlers.draft then handlers.draft() end
        end
        self.matches = (hide or self.approval) and {} or commands.suggest(draft, self.prefix, tab.chat)
        self.picked, self.match_draft = false, #self.matches > 0 and draft or nil
        local matched = commands.parse(draft, self.prefix) or #self.matches > 0
        local token = matched and draft:match("^%S+") or ""
        if self.approval then native.ui_enable(self.send, not not matched) end
        native.ui_flag(self.input, #self.matches, matched and #token or 0)
        if #self.matches > 0 then
            local labels = {}
            for i, row in ipairs(self.matches) do
                labels[i] = row.value .. "\t" .. util.truncate(row.label, 420)
            end
            M.layout(self)
            kit.items(self.completion, labels, 1)
            native.ui_index(self.completion, 1)
            native.ui_flag(self.completion, 1)
        end
        native.ui_show(self.completion, #self.matches > 0)
    end
    -- Commit a completion only to the editor. Submission still requires an explicit user action.
    --@param event table Key or list event.
    --@return nil No return value.
    --@effect Navigates, dismisses or replaces the current token.
    local function complete(event)
        local count = #self.matches
        if count == 0 then return end
        local selected = math.max(1, native.ui_index(self.completion))
        if event.number == 27 then self.suggest(true) return end
        if event.number == 38 or event.number == 40 then
            self.picked = true
            native.ui_index(self.completion, (selected - 1 + (event.number == 38 and -1 or 1)) % count + 1)
            return
        end
        if self.match_draft ~= native.ui_text(self.input) or not self.matches[selected] then return end
        local value = self.matches[selected].value
        native.ui_text(self.input, value .. " ")
        self.suggest(value:find(" ", 1, true) ~= nil)
        native.ui_focus(self.input)
    end
    kit.on(self.completion, "activate", complete)
    kit.on(self.input, "complete", complete)
    -- Update completion and expression as the user types.
    --@param event table Native text change.
    --@return nil No return value.
    --@effect Refreshes the popup, and turns the mascot toward the input.
    kit.on(self.input, "change", function(event)
        self.suggest()
        motion.react(self, 1.15)
    end)
    -- Open a recent XML or directory when the user double-clicks a start page entry.
    --@param event table List activation.
    --@return nil No return value.
    --@effect Delegates to the controller's checked document actions.
    local function activate(event)
        handlers.recent(event.id == self.folder_list, native.ui_index(event.id))
    end
    kit.on(self.recent_list, "activate", activate)
    kit.on(self.folder_list, "activate", activate)
    -- Apply a model choice to the originating chat only.
    --@param event table Model combo notification.
    --@return nil No return value.
    --@effect Requests the corresponding local connection selection.
    kit.on(self.model, "select", function(event) handlers.model(native.ui_index(self.model)) end)
    -- Change only the active chat's reasoning level.
    --@param event table Native level selection.
    --@return nil No return value.
    --@effect Reports the current menu index to this chat's controller.
    kit.on(self.effort, "select", function(event) handlers.effort(native.ui_index(self.effort)) end)
    -- Allow a cached start page to refresh its two lists.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Refreshes the document layout.
    self.reflow = function() M.layout(self) end
    -- Reflow only this page after a size change.
    --@param event table Page resize notification.
    --@return nil No return value.
    --@effect Repositions this chat's children.
    kit.on(root, "resize", function(event) M.layout(self) end)
    -- Sample only the strip when a mode is expanding, even on very long transcripts.
    --@param event table Current eased progress between zero and 256.
    --@return nil No return value.
    --@effect Moves the four native controls in one batch without changing the active policy.
    kit.on(root, "mode_frame", function(event)
        if not self.mode_from or not self.mode_x then return end
        self.mode_phase = event.number
        native.ui_layout(self.page, M.place_modes, self)
        if event.number >= 256 then self.mode_from = nil end
    end)
    -- Keep unsent text while configuring a model or waiting for a turn to finish.
    --@param event table Submit or button event.
    --@return nil No return value.
    --@effect Starts or redirects a turn and clears accepted input.
    local function submit(event)
        local draft = native.ui_text(self.input)
        local text = util.trim(util.lf(draft))
        if #self.matches > 0 and self.match_draft == draft then
            local name, argument = commands.parse(text, self.prefix)
            local row = self.matches[math.max(1, native.ui_index(self.completion))]
            if not name or row and row.value ~= text:lower() and (self.picked or argument ~= "") then
                complete({ number = 9 })
                return
            end
        end
        if (text ~= "" or self.images) and handlers.submit(text, event.type == "submit" and event.number or 1) then
            native.ui_text(self.input, "")
            self.suggest(true)
        end
        if text == "" then native.ui_focus(self.input) end
    end
    kit.on(self.input, "submit", submit)
    kit.on(self.send, "click", submit)
    attachments.mount(self, tab, M.layout)
    timeline.mount(self)
    self.date_key = table.concat({ timeline.prefs.date_style or 1, timeline.prefs.message_date or 1, tostring(timeline.prefs.clock12) }, "/")
    self.stamp_right, self.reasoning_open = timeline.prefs.stamp_right == true, timeline.prefs.reasoning_open == true
    -- Toggle only reasoning that the provider explicitly streamed into this open chat.
    --@param event table Negative document marker resolved to a positive local disclosure number.
    --@return nil No return value.
    --@effect Reflows the retained suffix in place without sending another model request.
    kit.on(self.transcript, "disclose", function(event)
        local item = self.thoughts[event.number]
        if not item or not self.blocks then return end
        item.expanded = not item.expanded
        M.refresh_blocks(self, item)
    end)
    return self
end

-- Divide the fixed expansion allowance among four native buttons using cumulative rounding.
--@param self table Current strip geometry, mode order and prior width distribution.
--@return nil No return value.
--@effect Moves only changed controls and keeps the right edge stationary during rapid reversals.
function M.place_modes(self)
    local phase = self.mode_from and self.mode_phase or 256
    local total, x = 0, self.mode_x
    for i, key in ipairs(self.mode_order) do
        local prior = self.mode_from and self.mode_from[key] or 0
        local weight = (prior * (256 - phase) / 256) + (self.current_mode == key and phase or 0)
        self.weights[key] = weight
        total = total + weight
        local right = self.mode_x + i * (self.mode_unit + 1) + math.floor(self.mode_extra * total / 256 + 0.5)
        place(self.modes[key], x, self.mode_y, right - x - 1, 32)
        x = right
    end
end

-- Size the controls for the current client area and session state.
--@param self table Main view.
--@return nil No return value.
--@effect Positions controls and hides secondary actions that do not fit.
local function arrange(self)
    local width, height = native.ui_size(self.page)
    if width < 50 or height < 50 then return end
    local dpi = kit.px(96)
    width, height = (width * 96) // dpi, (height * 96) // dpi
    local g = layout.measure(width, height, self.needs_setup, height < 550 or width < 630)
    local strip = self.images and 54 or 0
    g.top = g.top - strip
    local spare = math.max(0, g.top - g.header - (self.approval and 218 or 124))
    local extra = (self.draft_height or 0) - (g.actions - g.top - strip - 13)
    g.top = g.top - math.min(spare, math.max(0, extra))
    local left, right = g.left, g.right
    local px = kit.px
    native.ui_frame(self.page, 0, px(g.header), px(left), px(g.top), px(right), px(g.bottom))
    local head_y = (g.header - 48) // 2
    local header_stop = self.busy and g.width < 560
    local room = g.top - g.header
    local header_setup = self.needs_setup and self.welcome and room < 48
    local inset = self.welcome and 0 or g.header - 10
    self.short_header = g.width < 700
    local action_left = right - (header_stop and 84 or self.resumable and 126 or 0)
    local key_width = i18n.language == "zh" and 54 or 65
    local value_width = { 88, 88, 52, 72 }
    local columns, stamp_width = 0, 0
    local available = action_left - left - inset - 145
    if not self.welcome then
        for i, space in ipairs(value_width) do
            local total = stamp_width + key_width + 5 + space + (i > 1 and 10 or 0)
            if total > available then break end
            stamp_width, columns = total, i
        end
    end
    local text_width = action_left - left - stamp_width - (header_setup and 178 or 12)
    local fact_x = action_left - stamp_width - 5
    for i, fact in ipairs(self.facts) do
        local column, row = (i + 1) // 2, (i - 1) % 2
        local shown = column <= columns
        native.ui_show(fact.key, shown)
        native.ui_show(fact.value, shown)
        if shown then
            local x = fact_x
            for before = 1, column - 1 do x = x + key_width + 5 + value_width[before] + 10 end
            place(fact.key, x, head_y + 2 + row * 23, key_width, 22)
            place(fact.value, x + key_width + 6, head_y + 2 + row * 23, value_width[column], 22)
        end
    end
    place(self.title, left + inset, head_y, text_width - inset, 25)
    place(self.workspace_path, left + inset, head_y + 26, text_width - inset, 20)
    place(self.resume, right - 120, head_y + 6, 120, 34)
    native.ui_show(self.resume, self.resumable == true)
    local show = self.welcome and not self.approval
    local show_title = room >= (self.needs_setup and 86 or 38)
    local show_logo = not show or room >= (self.needs_setup and 125 or 84)
    native.ui_show(self.hero, show_logo)
    native.ui_show(self.transcript, not show)
    native.ui_show(self.greeting, show and show_title)
    if not show then native.ui_show(self.intro, false) end
    native.ui_show(self.setup, show and self.needs_setup)
    local edge = g.top
    if self.approval then
        local strip = math.min(134, math.max(100, g.top - g.header - 70))
        edge = g.top - strip - 7
        self.approval.layout(g.width, strip)
        place(self.approval.id, left, edge, g.width, strip)
    end
    local visible = edge - g.header - 16
    local pager = scrollback.layout(self, left, g.header + 5, g.width, not show and visible >= 105)
    visible = visible - pager
    -- The transcript's left margin holds the message rules, so its text still lines up with the title.
    place(self.transcript, left - 13, g.header + 8 + pager, g.width + 13, math.max(1, visible))
    place(self.latest, (width - 34) // 2, edge - 65, 34, 31)
    self.suppress_latest = visible < 65
    native.ui_show(self.latest, self.detached == true and not show and not self.suppress_latest)
    local w = math.min(890, g.width)
    local x = (left + right - w) // 2
    if not show then
        local size = g.header - 16
        place(self.hero, left - 4, 8, size, size)
    end
    if show then
        local welcome = layout.welcome(w, g.top - g.header, self.needs_setup, self.recent_count or 0)
        local y, hero = g.header, welcome.hero
        place(self.hero, (width - hero) // 2, y + welcome.top, hero, hero)
        local title_top = show_logo and welcome.title or math.max(0, (room - (self.needs_setup and 78 or 34)) // 2)
        place(self.greeting, x, y + title_top, w, 34)
        native.ui_show(self.intro, show and welcome.show_intro)
        place(self.intro, x, y + welcome.intro, w, 23)
        local setup_width = math.min(w, 184)
        local setup_top = show_logo and welcome.setup or math.max(0, (room - 34 + (show_title and 38 or 0)) // 2)
        if header_setup then place(self.setup, action_left - 174, head_y + 5, 168, 36)
        else place(self.setup, (width - setup_width) // 2, y + setup_top, setup_width, 34) end
        for i, id in ipairs(self.starters) do
            local a = (i - 1) * (w + 6) // 3
            local b = i * (w + 6) // 3
            native.ui_show(id, show and welcome.show_tiles)
            place(id, x + a, y + welcome.tiles, b - a - 6, 38)
        end
        local list_y = y + welcome.lists
        local col = (w - 12) // 2
        local list_h = welcome.list_height
        for i, section in ipairs({ { self.recent_open, self.recent_list, self.recent_none, self.has_chats },
            { self.folder_open, self.folder_list, self.folder_none, self.has_folders } }) do
            local start = x + (i - 1) * (col + 12)
            local headers = show and welcome.show_headers
            native.ui_show(section[1], headers)
            native.ui_show(section[2], headers and list_h >= (i == 1 and 62 or 42) and section[4] == true)
            native.ui_show(section[3], headers and list_h >= 28 and not section[4])
            place(section[1], start, list_y, col, 30)
            local row = i == 1 and 64 or 46
            place(section[2], start, list_y + 32, col, math.max(1, list_h // row * row))
            place(section[3], start + 12, list_y + 40, col - 22, 22)
        end
    elseif self.was_welcome ~= false then
        for _, id in ipairs(self.starters) do native.ui_show(id, false) end
        for _, id in ipairs({ self.recent_open, self.recent_list, self.recent_none, self.folder_open,
            self.folder_list, self.folder_none }) do native.ui_show(id, false) end
    end
    self.was_welcome = show == true
    local edit_top = g.top + strip
    place(self.input, left + 12, edit_top + 9, g.width - 24, g.actions - edit_top - 13)
    local next_x = left + 8
    for i = 1, self.images and #self.images or 0 do
        local item = self.slots[i]
        local unit = math.min(98, (g.width - 16) // #self.images)
        place(item.thumb, next_x, g.top + 6, unit - 32, 46)
        place(item.remove, next_x + unit - 31, g.top + 6, 26, 26)
        next_x = next_x + unit
    end
    local notice = strip > 0 and right - next_x >= 236
    native.ui_show(self.image_note, notice)
    if notice then place(self.image_note, next_x + 4, g.top + 10, right - next_x - 14, 39) end
    local compact = g.width < 630
    local unit, active = compact and 26 or 33, compact and 77 or 88
    local button_width = compact and 30 or 34
    place(self.attach, left + 5, g.actions + 3, button_width, 34)
    self.mode_x, self.mode_y = left + button_width + 10, g.actions + 4
    self.mode_unit, self.mode_extra = unit, active - unit
    M.place_modes(self)
    local start = self.mode_x + 4 * (unit + 1) + self.mode_extra
    local send_width = compact and 74 or 100
    local send_x = right - send_width - 5
    place(self.send, send_x, g.actions + 3, send_width, 34)
    local gap = self.busy and not header_stop and (compact and 60 or 82) or 0
    native.ui_show(self.stop, self.busy == true)
    if header_stop then place(self.stop, action_left + 4, head_y + 5, 80, 36)
    else place(self.stop, start + 4, g.actions + 3, compact and 56 or 78, 34) end
    start = start + gap + 7
    local setup_only = compact and self.welcome and self.needs_setup
    local effort_w = setup_only and 0 or i18n.language == "en" and 100 or compact and 79 or 92
    native.ui_show(self.effort, not setup_only)
    if setup_only or g.width < 552 and self.busy then
        native.ui_show(self.check, false)
        start = start - 31
    else native.ui_show(self.check, true) end
    local model_right = send_x - effort_w - (setup_only and 6 or 12)
    local combo_w = math.max(48, math.min(220, model_right - start - 32))
    if not setup_only then place(self.effort, send_x - effort_w - 6, g.actions + 4, effort_w, 196) end
    place(self.model, model_right - combo_w, g.actions + 4, combo_w, 194)
    place(self.check, model_right - combo_w - 32, g.actions + 5, 30, 30)
    local popup_rows = math.max(1, (room - 12) // 32)
    local popup_h = math.min(6, popup_rows, #(self.matches or {})) * 32
    local popup_w = g.width < 720 and g.width or math.min(486, g.width)
    if show and g.width >= 720 then popup_w = math.min(540, x - left + (w - 12) // 2) end
    place(self.completion, left, g.top - popup_h - 3, popup_w, math.max(1, popup_h))
    self.short_footer = g.width < 710
    local stats = math.min(510, g.width * 2 // 3)
    place(self.status, left, g.footer, g.width - stats - 8, 20)
    place(self.usage, right - stats, g.footer, stats, 20)
    timeline.refresh(self)
end

-- Position all chat children in a single native sibling transaction.
--@param self table Chat page to lay out.
--@return nil No return value.
--@effect Commits changed controls at the end of the synchronous calculation.
function M.layout(self)
    native.ui_layout(self.page, arrange, self)
end

-- Update this document's heading and resume action.
--@param self table Window handles and layout state.
--@param session table Active conversation.
--@param resumable boolean Whether the last submitted task can continue.
--@param copyable boolean Whether a completed text reply can be copied.
--@return nil No return value.
--@effect Updates the header and relays changes to its button layout.
function M.set_context(self, session, resumable, copyable)
    self.session = session
    local title = session.title ~= "" and session.title or t("new")
    native.ui_text(self.title, title)
    native.ui_text(self.workspace_path, session.workspace)
    native.ui_tip(self.workspace_path, session.workspace)
    self.copyable = copyable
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
    self.state_text, self.totals = state, usage
    self.current_model = model
    timeline.refresh(self)
    if mode and mode ~= self.current_mode then
        if self.current_mode and self.shown and not self.reduced and native.ui_fold(self.page, true) then
            self.mode_from, self.weights, self.mode_phase = self.weights, {}, 0
        else self.mode_from = nil end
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
    if self.cancel_clock then self.cancel_clock() self.cancel_clock = nil end
    local starting = busy and not self.busy
    if starting then self.started, self.first_event, self.sample = native.now_ms(), nil, nil end
    self.busy = busy
    scrollback.sync(self, M.render_conversation, starting)
    if busy then
        -- Refresh just the elapsed time and activity indicator, skipping inactive pages.
        --@param none Captures this chat and the current task start time.
        --@return nil No return value.
        --@effect Keeps one cancellable clock per running task.
        local function tick()
            if not self.busy then return end
            local live = self.shown and not self.minimized
            if live then timeline.refresh(self) end
            if self.on_clock then self.on_clock() end
            self.cancel_clock = sched.after(1000, tick)
        end
        tick()
    end
    if busy then motion.set(self, "waiting")
    elseif self.motion ~= "speaking" then motion.set(self, self.welcome and "welcome" or "idle") end
    native.ui_enable(self.send, not busy or steer == true)
    native.ui_text(self.send, t(steer and "steer" or "send"))
    native.ui_enable(self.stop, busy)
    native.ui_enable(self.effort, not busy and self.levels and #self.levels > 1 and not self.needs_setup or false)
    if self.layout_busy ~= busy then self.layout_busy = busy M.layout(self) end
end

-- Append styled text to the transcript.
--@param self table Window object.
--@param text string UTF-8 text with LF line ends.
--@param style table|nil Style table for ui_rich_append.
--@return nil No return value.
--@effect Changes the transcript.
function M.append(self, text, style)
    if text == "" then return end
    if self.replaying then
        self.replaying[#self.replaying + 1] = { text = text, style = style }
        return
    end
    -- Older RichEdit builds (seen on Windows Server 2008) drop an insertion that is only
    -- paragraph marks, so lone newlines are held and prepended to the next append.
    if text:match("^\n+$") then
        self.pending_newlines = (self.pending_newlines or "") .. text
        return
    end
    text = (self.pending_newlines or "") .. text
    self.pending_newlines = nil
    if self.blocks and not self.reformatting then
        self.blocks[#self.blocks + 1] = { at = native.ui_rich_length(self.transcript), text = text, style = style }
    end
    native.ui_rich_append(self.transcript, text, style or {})
end

-- Delete the transcript from a character position to the end.
--@param self table Window object.
--@param position integer 0-based RichEdit character position.
--@return nil No return value.
--@effect Changes the transcript and drops held newlines.
function M.truncate(self, position)
    self.pending_newlines = nil
    if position == 0 then
        self.speakers, self.thoughts, self.last_role, self.step, self.after_step, self.waiting_reply = {}, {}, nil, nil, nil, nil
    end
    local blocks = self.blocks
    if blocks then
        while #blocks > 0 and blocks[#blocks].at >= position do blocks[#blocks] = nil end
        if #blocks == 0 then self.blocks = nil end
    end
    for offset in pairs(self.pictures or {}) do if offset >= position then self.pictures[offset] = nil end end
    local codes = self.codes
    if codes then
        while #codes > 0 and codes[#codes].first >= position do codes[#codes] = nil end
    end
    if self.welcome then
        self.welcome = false
        motion.set(self, "idle")
        M.layout(self)
    end
    native.ui_rich_truncate(self.transcript, position)
end

-- Rebuild only the suffix containing native cells. Their background is not a RichEdit character property.
--@param view table Existing document with retained presentation runs.
--@param changed table|nil A toggled thought, or nil when all styled runs need to be repainted.
--@return nil No return value.
--@effect Replays only the affected suffix, retaining the viewport and pending stream even after errors.
--@error Propagates rendering errors after resuming native painting.
function M.refresh_blocks(view, changed)
    local blocks = view.blocks
    if not blocks or not blocks[1] then return end
    local pending = view.pending_newlines
    local old_length = native.ui_rich_length(view.transcript)
    local begin = 1
    if changed then
        for i = #blocks, 1, -1 do
            local entry = blocks[i]
            if entry.runs then
                for j = entry.first, entry.last do
                    if entry.runs[j].thought == changed then begin = i break end
                end
            end
            if begin ~= 1 then break end
        end
    end
    local origin = blocks[begin].at
    -- Native truncation drops the suffix's code and picture ranges. Rebuild them cleanly.
    if view.codes then
        while #view.codes > 0 and view.codes[#view.codes].first >= origin do table.remove(view.codes) end
    end
    for offset in pairs(view.pictures or {}) do
        if offset >= origin then view.pictures[offset] = nil end
    end
    view.reformatting = true
    native.ui_reading(view.transcript, true)
    -- Keep the untouched prefix and replace the remainder during one native redraw hold.
    --@param none Uses the retained run ranges of the current transcript.
    --@return nil No return value.
    --@effect Rebuilds offsets of the changed suffix.
    local ok, err = pcall(function()
        native.ui_rich_truncate(view.transcript, origin)
        for i = begin, #blocks do
            local entry = blocks[i]
            entry.at = native.ui_rich_length(view.transcript)
            view.pending_newlines = entry.pending
            if entry.runs then M.append_runs(view, entry.runs, entry.first, entry.last)
            else native.ui_rich_append(view.transcript, entry.text, entry.style or {}) end
        end
    end)
    view.reformatting, view.pending_newlines = nil, pending
    native.ui_reading(view.transcript, false)
    if not ok then error(err, 0) end
    local shift = native.ui_rich_length(view.transcript) - old_length
    if view.stream and view.stream.start > origin then
        view.stream.start = view.stream.start + shift
    end
    if view.step and view.step.start >= origin then
        view.step.start = view.step.start + shift
        if view.step.after then view.step.after = view.step.after + shift end
    end
end

-- Insert consecutive internal spans as escaped text, preserving standalone line breaks between batches.
--@param self table Document view inside a reading or chat update.
--@param runs table Rendered text and style pairs with no embedded pictures.
--@param first integer|nil One-based first span to include.
--@param last integer|nil Inclusive upper bound for this group.
--@return nil No return value.
--@effect Appends bounded fragments. Legacy controls that reject a fragment use individual Unicode inserts.
function M.append_runs(self, runs, first, last)
    local i, limit = first or 1, last or #runs
    if i <= limit and not self.reformatting and not self.illustrated_guide then
        if not self.blocks then
            for index = i, limit do
                if runs[index].grid or runs[index].fence or runs[index].thought then
                    self.blocks = {}
                    -- Reapply only presentation data when the native view switches palette or font metrics.
                    --@param event table Notification queued after the native color pass.
                    --@return nil No return value.
                    --@effect Updates cell colors without executing history or restarting a request.
                    kit.on(self.transcript, "format_blocks", function(event) M.refresh_blocks(self) end)
                    break
                end
            end
        end
        if self.blocks then
            self.blocks[#self.blocks + 1] = { at = native.ui_rich_length(self.transcript),
                runs = runs, first = i, last = limit, pending = self.pending_newlines }
        end
    end
    while i <= limit do
        local parts, bytes = {}, 0
        if runs[i].thought then
            local item = runs[i].thought
            -- Both triangles are in the WGL4 set, so Windows 2000 fonts draw them without substitution.
            native.ui_rich_append(self.transcript, (self.pending_newlines or "") .. (item.expanded and "▼" or "►"),
                { color = ink.muted, action = -item.index, scale = 80 })
            native.ui_rich_append(self.transcript, "  " .. t(item.expanded and "thought_hide" or "thought_show"),
                { color = ink.sky, scale = 92 })
            native.ui_rich_append(self.transcript, "   " .. (timeline.span(item.elapsed) or "") .. "\n",
                { color = ink.muted, scale = 86 })
            self.pending_newlines = nil
            if item.expanded then
                native.ui_rich_append(self.transcript, item.text .. "\n",
                    { color = ink.muted, indent = 14, scale = 92, bar = ink.rule })
            end
            i = i + 1
        elseif runs[i].image then
            -- A trusted embedded mark, such as a credited project's logo, sits inline in its paragraph.
            if self.pending_newlines then
                native.ui_rich_append(self.transcript, self.pending_newlines, {})
                self.pending_newlines = nil
            end
            native.ui_inline(self.transcript, runs[i].image, kit.px(runs[i].width or 40))
            i = i + 1
        elseif runs[i].photo then
            local picture = runs[i].photo
            local caption = t("image_caption", picture.width, picture.height, util.format_size(#picture.bytes))
            native.ui_rich_append(self.transcript, (self.pending_newlines or "") .. caption .. "\n",
                { color = ink.muted, scale = 90, rail = runs[i].rail })
            self.pending_newlines = nil
            if attachments.inline(self, picture) then self.pending_newlines = "\n" end
            i = i + 1
        elseif runs[i].fence then
            local block = runs[i]
            local first = native.ui_rich_length(self.transcript)
            if native.ui_rich_runs(self.transcript, block.fence, "code") then
                self.pending_newlines = nil
            else
                local prior = self.reformatting
                self.reformatting = true
                M.append_runs(self, block.fence)
                self.reformatting = prior
                self.pending_newlines = "\n"
            end
            local last = native.ui_rich_length(self.transcript)
            if self.codes and last > first then
                self.codes[#self.codes + 1] = { first = first, text = block.text }
                native.ui_code_block(self.transcript, first, last)
            end
            i = i + 1
        elseif runs[i].grid then
            local block = runs[i]
            if native.ui_rich_runs(self.transcript, block.grid, block.columns) then
                self.pending_newlines = nil
            else
                native.ui_rich_append(self.transcript, (self.pending_newlines or "") .. block.text, block.style)
                self.pending_newlines = nil
            end
            i = i + 1
        else
            repeat
                local run = runs[i]
                local text = run.text
                if text ~= "" then
                    if text:match("^\n+$") then self.pending_newlines = (self.pending_newlines or "") .. text
                    else
                        if self.pending_newlines then
                            text, self.pending_newlines = self.pending_newlines .. text, nil
                            run = { text = text, style = run.style }
                        end
                        parts[#parts + 1], bytes = run, bytes + #text
                    end
                end
                i = i + 1
            until i > limit or runs[i].grid or runs[i].photo or runs[i].fence or runs[i].thought or runs[i].image
                or #parts >= 2048 or bytes >= 160 * 1024
            if #parts < 4 or not native.ui_rich_runs(self.transcript, parts) then
                for _, run in ipairs(parts) do native.ui_rich_append(self.transcript, run.text, run.style or {}) end
            end
        end
    end
end

-- Append rendered Markdown.
--@param self table Window object.
--@param text string Markdown text.
--@return nil No return value.
--@effect Changes the transcript.
function M.append_markdown(self, text)
    local runs = markdown.render(util.lf(text))
    if self.replaying then
        table.move(runs, 1, #runs, #self.replaying + 1, self.replaying)
        return
    end
    -- Append the rendered Markdown runs.
    --@param none Captures the surrounding view and values.
    --@return nil No return value.
    --@effect Extends the transcript.
    batch(self, function() M.append_runs(self, runs) end)
end

-- Start a new message block with a speaker label.
--@param self table Window object.
--@param who string "user" or "assistant".
--@param delivery string|nil User delivery choice for a message submitted during another task.
--@param item table Message record or temporary entry for a live response.
--@return nil No return value.
--@effect Changes the transcript.
function M.speaker(self, who, delivery, item)
    if self.replaying and #self.replaying > 0 or native.ui_rich_length(self.transcript) > 0 then M.append(self, "\n") end
    local name = t(who == "user" and "you" or "assistant")
    local rail = who == "user" and ink.rail or nil
    self.speakers = self.speakers or {}
    self.speakers[#self.speakers + 1] = item
    self.last_role = who
    if who == "user" then self.waiting_reply = nil end
    local when = timeline.when(item.at)
    -- With the right-aligned preference the time is painted at the end of the line, not inserted as text.
    local right = timeline.prefs.stamp_right == true
    local parts = { { name, { bold = true, color = M.COLORS[who], action = #self.speakers, rail = rail,
        stamp = right and when or nil } } }
    if when and not right then parts[#parts + 1] = { "   " .. when, { color = ink.muted, scale = 86, rail = rail } } end
    if delivery then
        local colors = { guide = ink.sky, insert = ink.orange, queue = ink.purple }
        parts[#parts + 1] = { "   " .. t("input_" .. delivery), { bold = true, scale = 86, color = colors[delivery], rail = rail } }
    end
    -- The line break travels with visible text. A lone break would be held back and lost when a reply is rewritten.
    parts[#parts][1] = parts[#parts][1] .. "\n"
    for _, part in ipairs(parts) do M.append(self, part[1], part[2]) end
end

-- Return the model's block at the end of the transcript, opening one unless the previous block is already its own.
-- Consecutive replies of one turn share a label, so text, steps and the final answer read as one response.
--@param self table Chat view.
--@param at integer|nil Time of the first reply in a new block.
--@return table View-only block record holding the joined text, latest metrics and model.
--@effect May add a speaker label.
local function reply_block(self, at)
    if self.last_role ~= "assistant" then
        -- A reply made only of tool calls lends its time and metrics to the label its first step opens.
        local waiting = self.waiting_reply or {}
        local stamp = at or waiting.at
        if not stamp and not self.replaying then stamp = os.time() end
        M.speaker(self, "assistant", nil, { role = "assistant", content = "", at = stamp,
            metrics = waiting.metrics, model = waiting.model })
    end
    self.waiting_reply = nil
    return self.speakers[#self.speakers]
end

-- Fold one model message into its block without changing the saved session record.
--@param block table View-only block record.
--@param text string Reply text, possibly empty for a reply made only of tool calls.
--@param metrics table|nil Request timing and usage.
--@param model string|nil Model that produced the reply.
--@return nil No return value.
--@effect Updates the block's copy text and details.
local function absorb(block, text, metrics, model)
    if text ~= "" then block.content = block.content ~= "" and block.content .. "\n\n" .. text or text end
    if metrics then block.metrics = metrics end
    if model then block.model = model end
end

-- Show a user message.
--@param self table Window object.
--@param text string Message text.
--@param delivery string|nil Delivery label for an in-flight instruction.
--@param pictures table|nil Picture bytes attached to this specific user message.
--@param item table|nil Saved record or nil for an application example.
--@return nil No return value.
--@effect Changes the transcript.
function M.user_message(self, text, delivery, pictures, item)
    M.speaker(self, "user", delivery, item or { role = "user", content = text, at = os.time() })
    for _, image in ipairs(pictures or {}) do
        local part = { photo = image, rail = ink.rail }
        if self.replaying then self.replaying[#self.replaying + 1] = part
        else
            -- Append one part of the user's message.
            --@param none Captures the surrounding view and values.
            --@return nil No return value.
            --@effect Extends the transcript.
            batch(self, function() M.append_runs(self, { part }) end)
        end
    end
    M.append(self, text .. "\n", { rail = ink.rail })
    if not self.replaying then timeline.sync(self) end
end

-- Begin streaming an assistant reply.
--@param self table Window object.
--@return nil No return value.
--@effect Adds the speaker label and remembers where the reply starts.
function M.begin_reply(self)
    if self.stream then return end
    -- Text that follows steps in the same block starts after a short gap, like a new paragraph.
    if self.last_role == "assistant" and self.after_step then M.append(self, " \n", { scale = 45 }) end
    self.after_step = nil
    local block = reply_block(self)
    block.model = block.model or self.current_model
    self.stream = { start = native.ui_rich_length(self.transcript), text = {}, pending = {}, reasoning = {},
        speaker = block, base = block.content, lead = self.pending_newlines, tick = native.now_ms() }
end

-- Keep a single local disclosure for this response, never serializing provider reasoning to XML.
--@param view table Current chat window.
--@return nil No return value.
--@effect Binds the elapsed interval and visible received text to this tab's local display map.
local function seal_reasoning(view)
    local stream = view.stream
    if #stream.reasoning == 0 then return end
    local item = stream.thought or { index = #view.thoughts + 1, expanded = timeline.prefs.reasoning_open == true }
    item.text = (item.text or "") .. util.lf(table.concat(stream.reasoning))
    item.elapsed = (native.now_ms() - stream.tick) & 0xffffffff
    stream.thought, stream.reasoning = item, {}
    view.thoughts[item.index] = item
end

-- Group small deltas of like style into one native insertion.
--@param self table Chat window whose transcript receives the batch.
--@return nil No return value.
--@effect Clears the pending timer and transfers buffered text in order.
function M.flush_stream(self)
    local stream = self.stream
    if not stream then return end
    if stream.cancel then stream.cancel() stream.cancel = nil end
    if #stream.pending > 0 then
        M.append(self, util.lf(table.concat(stream.pending)), stream.mode == "reasoning"
            and { color = M.COLORS.reasoning, indent = 14, scale = 92, bar = ink.rule } or {})
        stream.pending = {}
    end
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
    if stream.mode ~= kind then M.flush_stream(self) end
    if stream.mode == "reasoning" and kind == "text" then
        seal_reasoning(self)
        -- Replace the folded reasoning with the answer that follows it.
        --@param none Captures the surrounding view and values.
        --@return nil No return value.
        --@effect Rewrites the end of the transcript.
        batch(self, function()
            M.truncate(self, stream.start)
            self.pending_newlines = stream.lead
            if stream.thought then M.append_runs(self, { { thought = stream.thought } }) end
            if #stream.text > 0 then M.append(self, util.lf(table.concat(stream.text))) end
        end)
    end
    if kind == "reasoning" then stream.reasoning[#stream.reasoning + 1] = text end
    stream.mode = kind
    if kind == "text" then stream.text[#stream.text + 1] = text end
    stream.pending[#stream.pending + 1] = text
    if not stream.cancel then
        -- Let a reader scroll through the accumulated reply without repainting for every token.
        local paused = self.detached
        -- Flush the active generation only, ignoring a stopped or replaced stream.
        --@param none Captures the visible reply.
        --@return nil No return value.
        --@effect Appends one burst without adding a timer for every token.
        stream.cancel = sched.after(paused and 850 or self.shown and not self.minimized and 24 or 110, function()
            stream.cancel = nil
            if self.stream ~= stream then return end
            if self.detached and not paused then
                -- The user scrolled up after a foreground flush had already been scheduled.
                --@param none Captures this generation's pending text.
                --@return nil No return value.
                --@effect Appends one coalesced batch if this stream is still active.
                stream.cancel = sched.after(850, function()
                    if self.stream == stream then M.flush_stream(self) end
                end)
            else M.flush_stream(self) end
        end)
    end
end

-- Replace the streamed raw text with the rendered final reply.
--@param self table Window object.
--@param text string Final reply text.
--@param reply table|nil Successful provider reply including request timing.
--@return nil No return value.
--@effect Rewrites the end of the transcript.
function M.end_reply(self, text, reply)
    if not self.stream then
        if text == "" then
            -- A reply made only of tool calls opens its block with the first step, never as an empty label.
            if reply and reply.tool_calls and #reply.tool_calls > 0 then
                if self.last_role == "assistant" then absorb(self.speakers[#self.speakers], "", reply.metrics, reply.model)
                else self.waiting_reply = { at = reply.at, metrics = reply.metrics, model = reply.model } end
            end
            return
        end
        M.begin_reply(self)
    end
    if self.stream.cancel then self.stream.cancel() end
    seal_reasoning(self)
    self.stream.speaker.content = self.stream.base
    absorb(self.stream.speaker, text, reply and reply.metrics, reply and reply.model)
    self.first_event = nil
    local runs = text ~= "" and markdown.render(util.lf(text)) or {}
    if self.stream.thought then table.insert(runs, 1, { thought = self.stream.thought }) end
    local stream = self.stream
    -- Replace the raw streamed text with the rendered reply.
    --@param none Captures the finished stream and its rendered runs.
    --@return nil No return value.
    --@effect Rewrites the end of the transcript.
    local ok, err = pcall(batch, self, function()
        M.truncate(self, stream.start)
        self.pending_newlines = stream.lead
        M.append_runs(self, runs)
    end)
    self.stream = nil
    if not ok then error(err, 0) end
    timeline.sync(self)
end

-- Name a tool in the reader's language, falling back to its protocol name.
--@param name string Tool name sent by the model.
--@return string Short localized label.
function M.step_label(name)
    local key = "step_" .. tostring(name)
    local label = t(key)
    return label ~= key and label or tostring(name)
end

-- Reduce a code or command argument to its first non-blank line, marking omitted lines.
--@param value any Argument value.
--@return string Single line, empty for missing or non-text values.
local function first_line(value)
    if type(value) ~= "string" then return "" end
    local text = util.lf(value)
    local first, last = text:find("[^\n]*%S")
    if not first then return "" end
    local line = text:sub(first, last):match("^%s*(.-)$")
    return text:find("%S", last + 1) and line .. "  …" or line
end

-- Describe what a call acts on, from the arguments the model actually sent. Live and reopened
-- conversations use the same text.
--@param name string Tool name.
--@param arguments string|table Protocol JSON arguments or an already decoded table.
--@return string One line naming the target, command or query.
local function step_detail(name, arguments)
    local args = arguments
    if type(args) ~= "table" then args = json.decode(tostring(args or "")) end
    if type(args) ~= "table" then args = {} end
    -- Read a non-empty string argument.
    --@param key string Argument name.
    --@return string|nil Value, or nil when absent or not text.
    local function text(key)
        local value = args[key]
        return type(value) == "string" and value ~= "" and value or nil
    end
    local path = text("path")
    local detail
    if name == "list" then detail = (path and path ~= ".") and path or t("step_workspace")
    elseif name == "read" or name == "delete" then detail = path or ""
    elseif name == "search" then
        detail = '"' .. (text("query") or "") .. '"  ·  ' .. ((path and path ~= ".") and path or t("step_workspace"))
    elseif name == "write" then
        detail = (path or "") .. "  ·  " .. util.format_size(#(text("content") or ""))
    elseif name == "edit" then detail = (path or "") .. (args.all == true and "  ·  " .. t("step_all") or "")
    elseif name == "rename" then detail = (text("from") or "") .. "  →  " .. (text("to") or "")
    elseif name == "exec" or name == "pwsh" or name == "powershell" then detail = first_line(args.command)
    elseif name == "lua" then detail = first_line(args.code)
    elseif name == "yaca" then detail = (text("action") or "") .. " " .. (text("value") or "")
    else detail = json.encode(args) or "" end
    detail = util.lf(detail):gsub("%s*\n%s*", "  ")
    local clipped, cut = util.truncate(detail, 160)
    return cut and clipped .. "…" or clipped
end

-- Decide the final appearance of a step from its recorded outcome.
--@param failed boolean|nil True when the call failed.
--@param decision string|nil User or reviewer verdict.
--@param state string|nil Live state reported before the result, "running" or "denied".
--@return string One of "done", "failed" or "denied".
local function outcome(failed, decision, state)
    if decision == "deny" or decision == "review_deny" or state == "denied" then return "denied" end
    return failed and "failed" or "done"
end

local DECLINED = {
    ["The user denied this action. Do not retry it; ask or choose another way."] = true,
    ["Independent review denied this operation. Do not retry or route around the refusal."] = true,
}

-- Append one step line: a colored state dot, the localized action, its target and the outcome.
--@param self table Chat view, possibly replaying a saved conversation.
--@param call table Tool call with name and arguments.
--@param state string "running", "done", "failed" or "denied".
--@param decision string|nil User or reviewer verdict for this operation.
--@param elapsed integer|nil Measured execution time in milliseconds.
--@return nil No return value.
--@effect Changes the transcript.
local function step_line(self, call, state, decision, elapsed)
    local dots = { running = ink.sky, done = ink.green, failed = ink.red, denied = ink.orange }
    M.append(self, "●", { color = dots[state], scale = 76 })
    M.append(self, "  " .. M.step_label(call.name), { bold = true, color = ink.body, scale = 94 })
    local detail = step_detail(call.name, call.arguments)
    if detail ~= "" then M.append(self, "   " .. detail, { mono = true, color = ink.body, scale = 90 }) end
    local notes = {}
    if state == "denied" then
        notes[#notes + 1] = t(decision == "review_deny" and "review_deny" or "denied")
    elseif state == "failed" then notes[#notes + 1] = t("step_failed")
    elseif state == "running" then notes[#notes + 1] = t("step_running")
    elseif decision == "allow" then notes[#notes + 1] = t("permitted")
    elseif decision == "review_allow" then notes[#notes + 1] = t("review_allow") end
    if state ~= "running" and state ~= "denied" then notes[#notes + 1] = timeline.span(elapsed) end
    local tone = state == "denied" and ink.orange or state == "failed" and ink.red or ink.muted
    M.append(self, (#notes > 0 and "    " .. table.concat(notes, "  ·  ") or "") .. "\n", { color = tone, scale = 86 })
    self.after_step = true
end

-- Append the first lines of a result beneath its step, quieter than the reply text.
--@param self table Chat view.
--@param text string Result text.
--@param state string Final step state.
--@return nil No return value.
--@effect Changes the transcript.
local function step_preview(self, text, state)
    if DECLINED[text] then return end
    local lines = util.lines(util.lf(text))
    while #lines > 0 and lines[#lines]:match("^%s*$") do lines[#lines] = nil end
    local limit = #lines > 6 and 5 or 6
    for index = 1, math.min(#lines, limit) do
        local line = util.truncate(lines[index], 160)
        for _, part in ipairs(ink.line(line, state == "failed")) do
            local style = {}
            for key, value in pairs(part.style) do style[key] = value end
            style.indent, style.scale = 22, 86
            if style.color == ink.body then style.color = ink.muted end
            M.append(self, part.text, style)
        end
    end
    if #lines > limit then
        M.append(self, t("more_lines", #lines - limit) .. "\n", { color = ink.muted, indent = 22, scale = 84 })
    end
end

-- Show a step as soon as it starts, or as refused when it will not run.
--@param self table Window object.
--@param call table Tool call with name and arguments.
--@param state string "running" or "denied".
--@param decision string|nil One-time human or model verdict.
--@return nil No return value.
--@effect Changes the transcript and remembers where the pending line starts.
function M.tool_line(self, call, state, decision)
    if self.stream then M.end_reply(self, table.concat(self.stream.text)) end
    local pending, start
    -- Write the running step line and remember where it starts.
    --@param none Captures the surrounding view and values.
    --@return nil No return value.
    --@effect Extends the transcript and sets the step anchors.
    batch(self, function()
        reply_block(self)
        pending = self.pending_newlines
        start = native.ui_rich_length(self.transcript)
        step_line(self, call, state == "denied" and "denied" or "running", decision)
    end)
    self.step = { call = call, state = state, decision = decision, start = start, pending = pending,
        after = native.ui_rich_length(self.transcript), tick = native.now_ms() }
    timeline.sync(self)
end

-- Replace the pending step with its outcome and show the head of the result.
--@param self table Window object.
--@param call table Tool call that produced the result.
--@param text string Result text.
--@param failed boolean True when the call failed.
--@param decision string|nil Verdict already shown for this operation.
--@param record table|nil Result record with its measured elapsed time.
--@return nil No return value.
--@effect Rewrites only the step's own line when nothing has been appended after it.
function M.tool_result(self, call, text, failed, decision, record)
    local step = self.step
    self.step = nil
    local own = step and step.call == call
    decision = decision or own and step.decision or nil
    local state = outcome(failed, decision, own and step.state or nil)
    local elapsed = record and record.elapsed or own and ((native.now_ms() - step.tick) & 0xffffffff) or nil
    -- Rewrite the step with its outcome and a short preview.
    --@param none Captures the surrounding view and values.
    --@return nil No return value.
    --@effect Rewrites or extends the transcript.
    batch(self, function()
        if own and native.ui_rich_length(self.transcript) == step.after then
            M.truncate(self, step.start)
            self.pending_newlines = step.pending
            step_line(self, call, state, decision, elapsed)
        else
            -- Something else was written below the running line, so the outcome gets a line of its own.
            reply_block(self)
            step_line(self, call, state, decision, elapsed)
        end
        step_preview(self, text, state)
    end)
    timeline.sync(self)
    local messages = self.session and (self.session.facts or self.session.messages)
    if record and messages and record == messages[#messages] then scrollback.sync(self, M.render_conversation, true) end
end

-- Show a short system notice.
--@param self table Window object.
--@param text string Notice text.
--@param failed boolean|nil True to show it as an error.
--@return nil No return value.
--@effect Changes the transcript.
function M.notice(self, text, failed)
    if self.stream then M.end_reply(self, table.concat(self.stream.text)) end
    M.append(self, text .. "\n", { bold = failed, color = failed and M.COLORS.failed or M.COLORS.notice, scale = 94 })
end

-- Clear the transcript and show the welcome text.
--@param self table Window object.
--@param setup_needed boolean True when no model is configured yet.
--@return nil No return value.
--@effect Replaces the transcript.
function M.welcome(self, setup_needed)
    if self.welcome and self.needs_setup == setup_needed then return end
    M.truncate(self, 0)
    self.stream = nil
    self.welcome, self.needs_setup = true, setup_needed
    if not self.indexing then native.ui_text(self.greeting, t(setup_needed and "welcome_setup" or "welcome_title")) end
    native.ui_text(self.intro, t(setup_needed and "need_setup" or "welcome_body"))
    M.layout(self)
    if self.shown then motion.set(self, "welcome") end
end

-- Follow a changed conversation display preference in an idle chat.
--@param self table Chat view.
--@param session table|nil Conversation shown in the view.
--@return nil No return value.
--@effect Flips existing reasoning disclosures in place. A changed time position re-renders the saved
--messages, so reasoning shown earlier in this tab is not kept, as when the chat is reopened.
function M.restyle(self, session)
    local prefs = timeline.prefs
    local open, right = prefs.reasoning_open == true, prefs.stamp_right == true
    if self.reasoning_open ~= open then
        self.reasoning_open = open
        local shown = false
        for _, item in pairs(self.thoughts or {}) do item.expanded, shown = open, true end
        if shown and self.blocks and not self.stream then M.refresh_blocks(self) end
    end
    local format = table.concat({ prefs.date_style or 1, prefs.message_date or 1, tostring(prefs.clock12) }, "/")
    if self.stamp_right ~= right or self.date_key ~= format then
        self.stamp_right, self.date_key = right, format
        local messages = session and (session.facts or session.messages)
        if not self.welcome and not self.stream and messages and #messages > 0 then
            M.render_conversation(self, messages, self.pager and #self.pager.forward > 0 and self.pager.last or nil)
        end
    end
end

-- Replay the requested page of complete saved messages, defaulting to the latest page.
--@param self table Window object.
--@param messages table yaca messages.
--@param last integer|nil Last message in an earlier page or nil to follow the latest.
--@param start integer|nil First message of a previously visited page when moving forward.
--@return nil No return value.
--@effect Replaces visible text, resets local actions and updates navigation without altering history.
--@error Propagates rendering errors after restoring native painting and leaving replay mode.
function M.render_conversation(self, messages, last, start)
    local first, stop = scrollback.range(self, messages, last, M.render_conversation, start)
    -- A failed replay must never leave the transcript frozen or later messages captured.
    -- Replay the visible messages into an empty transcript.
    --@param none Captures the surrounding view and values.
    --@return nil No return value.
    --@effect Replaces the transcript.
    local ok, err = pcall(batch, self, function()
        self.replaying = {}
        M.truncate(self, 0)
        self.stream = nil
        local proposed = {}
        for i = first, stop do
            local message = messages[i]
            if message.role == "user" then
                M.user_message(self, message.content, message.delivery, message.images, message)
            elseif message.role == "assistant" then
                if message.content ~= "" or message.tool_calls and #message.tool_calls > 0 then
                    if message.content ~= "" and self.last_role == "assistant" and self.after_step then
                        M.append(self, " \n", { scale = 45 })
                    end
                    absorb(reply_block(self, message.at), message.content, message.metrics, message.model)
                end
                if message.content ~= "" then
                    self.after_step = nil
                    M.append_markdown(self, message.content)
                end
                if message.truncated then M.notice(self, t("max_tokens")) end
                proposed = {}
                for _, call in ipairs(message.tool_calls or {}) do proposed[call.id] = call end
            elseif message.role == "tool" then
                local call = proposed[message.tool_call_id] or { name = message.name or "", arguments = "" }
                local state = outcome(message.is_error, message.decision)
                step_line(self, call, state, message.decision, message.elapsed)
                step_preview(self, message.content, state)
            end
            if #self.replaying >= 1024 then
                M.append_runs(self, self.replaying)
                self.replaying = {}
            end
        end
        M.append_runs(self, self.replaying)
    end)
    self.replaying = nil
    timeline.sync(self)
    if not ok then error(err, 0) end
end

return M
