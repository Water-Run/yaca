--[[
Author: WaterRun
Date: 2026-12-12
File: app.lua
Description: Application controller: loads settings, chooses the workspace, owns the current conversation and agent, and connects agent callbacks, menus and dialogs to the main window.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local kit = require("yaca.ui.kit")
local i18n = require("yaca.i18n")
local sched = require("yaca.sched")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local loop = require("yaca.agent.loop")
local compact = require("yaca.agent.compact")
local window = require("yaca.ui.window")
local dialogs = require("yaca.ui.dialogs")

local t = i18n.t
local M = {}

M.VERSION = "1.0.0"

-- Format a token count compactly.
--@param value integer|nil Token count.
--@return string Text such as "12.3k".
local function tokens(value)
    value = value or 0
    if value >= 1000 then return string.format("%.1fk", value / 1000) end
    return tostring(value)
end

-- Pick the starting workspace: a folder argument, the last workspace, or the user profile.
--@param argv table Command line arguments.
--@param settings table Loaded settings.
--@return string Canonical absolute workspace folder.
local function initial_workspace(argv, settings)
    for _, value in ipairs(argv) do
        if value:sub(1, 2) ~= "--" then
            local path = native.fs_full_path(value)
            local stat = path and native.fs_stat(path)
            if stat and stat.dir then return util.canonical(path) end
        end
    end
    if settings.workspace ~= "" then
        local stat = native.fs_stat(settings.workspace)
        if stat and stat.dir then return util.canonical(settings.workspace) end
    end
    return util.canonical(native.env_get("USERPROFILE") or native.fs_cwd())
end

-- Describe the model and permission profile for the status bar.
--@param app table Application state.
--@return string Status detail.
local function status_detail(app)
    local settings = app.settings
    local name = config.is_configured(settings) and settings.model or "-"
    return name .. "  |  " .. (settings.permission == "readonly" and t("menu_readonly"):gsub("%(&.%)", ""):gsub("&", "")
        or t("menu_standard"):gsub("%(&.%)", ""):gsub("&", ""))
end

-- Refresh status bar, title and menu check marks.
--@param app table Application state.
--@param state string|nil Left status text; keeps "ready" when nil.
--@return nil No return value.
--@effect Updates the window.
local function refresh(app, state)
    local session = app.session
    window.set_context(app.window, session.workspace, session.title)
    window.set_status(app.window, state or t("ready"), status_detail(app),
        t("tokens", tokens(session.usage.input), tokens(session.usage.output)))
    native.ui_menu_check(app.window.window, window.MENU.standard, app.settings.permission ~= "readonly")
    native.ui_menu_check(app.window.window, window.MENU.readonly, app.settings.permission == "readonly")
    native.ui_menu_enable(app.window.window, window.MENU.resume, loop.can_resume(app.agent))
    native.ui_menu_enable(app.window.window, window.MENU.compact,
        not app.agent.running and compact.can_compact(session.messages))
end

-- Build the agent callbacks that drive the window.
--@param app table Application state.
--@return table Callback table for yaca.agent.loop.
local function agent_ui(app)
    local view = app.window
    return {
        -- Show streamed reply text.
        --@param text string Delta.
        --@return nil No return value.
        on_text = function(text)
            window.stream_delta(view, "text", text)
        end,
        -- Show streamed reasoning text.
        --@param text string Delta.
        --@return nil No return value.
        on_reasoning = function(text)
            window.stream_delta(view, "reasoning", text)
        end,
        -- Render the completed reply.
        --@param reply table Final reply.
        --@return nil No return value.
        on_assistant_end = function(reply)
            window.end_reply(view, reply.text)
        end,
        -- Show a tool call and update the status bar.
        --@param call table Tool call.
        --@param description string Human description.
        --@param state string "running" or "denied".
        --@return nil No return value.
        on_tool = function(call, description, state)
            window.tool_line(view, call.name, description, state)
            if state == "running" then refresh(app, t("running_tool", call.name)) end
        end,
        -- Show the head of a tool result.
        --@param call table Tool call.
        --@param text string Result text.
        --@param failed boolean True when the call failed.
        --@return nil No return value.
        on_tool_result = function(call, text, failed)
            window.tool_result(view, text, failed)
            refresh(app, t("thinking"))
        end,
        -- Show a notice; known keys are translated.
        --@param text string Notice key or text.
        --@param ... any Values to interpolate in the localized notice.
        --@return nil No return value.
        --@effect Appends a notice to the active transcript.
        on_notice = function(text, ...)
            window.notice(view, t(text, ...))
        end,
        -- Show an error.
        --@param text string Error message.
        --@return nil No return value.
        on_error = function(text)
            window.notice(view, t("error", tostring(text)), true)
        end,
        -- Switch between busy and idle.
        --@param busy boolean True while a turn runs.
        --@return nil No return value.
        on_busy = function(busy)
            window.set_busy(view, busy, loop.can_steer(app.agent))
            refresh(app, busy and t("thinking") or t("ready"))
            if not busy then native.ui_focus(view.input) end
        end,
        -- Update token usage in the status bar.
        --@param session table Session with usage.
        --@return nil No return value.
        on_usage = function(session)
            refresh(app, t("thinking"))
        end,
        -- Ask the user to approve a tool call.
        --@param request table Approval request with key.
        --@return nil No return value.
        ask = function(request)
            refresh(app, t("waiting_approval"))
            -- Pass the answer back to the waiting turn.
            --@param answer string "allow", "always" or "deny".
            --@return nil No return value.
            local function on_answer(answer)
                app.pending_approval = nil
                refresh(app, t("thinking"))
                loop.answer(app.agent, request.key, answer)
            end
            local _, finish = dialogs.approval(view.window, request, on_answer)
            app.pending_approval = finish
        end,
    }
end

-- Make a session current and attach a fresh agent to it.
--@param app table Application state.
--@param session table Session record.
--@return nil No return value.
--@effect Replaces the agent and redraws the transcript.
local function use_session(app, session)
    app.session = session
    app.agent = loop.new(app.settings, session, agent_ui(app))
    if #session.messages == 0 then
        window.welcome(app.window, not config.is_configured(app.settings))
    else
        window.render_conversation(app.window, session.messages)
    end
    refresh(app)
end

-- Remember the workspace in settings.
--@param app table Application state.
--@param workspace string Canonical workspace folder.
--@return nil No return value.
--@effect Saves config.ini.
local function remember_workspace(app, workspace)
    if app.settings.workspace ~= workspace then
        app.settings.workspace = workspace
        config.save(app.settings)
    end
end

-- Handle a menu command.
--@param app table Application state.
--@param id integer Menu item id.
--@return nil No return value.
--@effect Runs the chosen command.
local function on_menu(app, id)
    local menu = window.MENU
    local owner = app.window.window
    if id == menu.exit then
        M.quit(app)
    elseif id == menu.stop then
        loop.cancel(app.agent)
    elseif app.agent.running then
        native.ui_message(owner, t("app_title"), t("busy"), "info")
    elseif id == menu.resume then
        if config.is_configured(app.settings) then
            remember_workspace(app, app.session.workspace)
            loop.resume(app.agent)
        else
            on_menu(app, menu.model)
        end
    elseif id == menu.new then
        use_session(app, sessions.new(app.session.workspace))
    elseif id == menu.open then
        -- Load the chosen conversation, keeping the current one when loading fails.
        --@param session_id string Session id.
        --@return nil No return value.
        dialogs.open_session(owner, app.settings.data_dir, function(session_id)
            local session, err = sessions.load(app.settings.data_dir, session_id)
            if not session then
                native.ui_message(owner, t("app_title"), tostring(err), "error")
                return
            end
            local stat = native.fs_stat(session.workspace or "")
            if not stat or not stat.dir then session.workspace = app.session.workspace end
            use_session(app, session)
        end)
    elseif id == menu.workspace then
        M.change_workspace(app)
    elseif id == menu.data then
        native.proc_start('explorer.exe "' .. app.settings.data_dir .. '"', app.settings.data_dir)
    elseif id == menu.compact then
        loop.compact_now(app.agent)
    elseif id == menu.model then
        -- Redraw the welcome text and status after the settings change.
        --@param none No arguments.
        --@return nil No return value.
        dialogs.settings(owner, app.settings, function()
            if #app.session.messages == 0 then window.welcome(app.window, not config.is_configured(app.settings)) end
            refresh(app)
        end)
    elseif id == menu.standard or id == menu.readonly then
        app.settings.permission = id == menu.readonly and "readonly" or "standard"
        config.save(app.settings)
        refresh(app)
    elseif id == menu.about then
        native.ui_message(owner, t("menu_about"):gsub("%(&.%)", ""):gsub("&", ""), t("about", M.VERSION, app.settings.data_dir), "info")
    end
end

-- Let the user pick another workspace; a non-empty conversation continues in a new session.
--@param app table Application state.
--@return nil No return value.
--@effect Shows a folder picker and may switch sessions.
function M.change_workspace(app)
    if app.agent.running then
        native.ui_message(app.window.window, t("app_title"), t("busy"), "info")
        return
    end
    local chosen = native.ui_browse_folder(app.window.window, t("pick_workspace"), app.session.workspace)
    if not chosen then return end
    local workspace = util.canonical(chosen)
    remember_workspace(app, workspace)
    if #app.session.messages == 0 then
        app.session.workspace = workspace
        app.agent = loop.new(app.settings, app.session, agent_ui(app))
        refresh(app)
    else
        use_session(app, sessions.new(workspace))
    end
end

-- Send a user message to the agent.
--@param app table Application state.
--@param text string Message text.
--@return boolean True when the message was accepted.
--@effect Starts or redirects a turn, or opens settings when no model is configured.
local function on_submit(app, text)
    if not config.is_configured(app.settings) then
        on_menu(app, window.MENU.model)
        return false
    end
    if app.agent.running then
        if not loop.can_steer(app.agent) then return false end
        if app.window.stream then window.notice(app.window, t("redirected")) end
        window.user_message(app.window, text)
        return loop.steer(app.agent, text)
    end
    if #app.session.messages == 0 then window.truncate(app.window, 0) end
    window.user_message(app.window, text)
    remember_workspace(app, app.session.workspace)
    return loop.submit(app.agent, text)
end

-- Quit the application, stopping any running turn first.
--@param app table Application state.
--@return nil No return value.
--@effect Cancels work, saves the session and ends the message loop.
function M.quit(app)
    if app.agent and app.agent.running then loop.cancel(app.agent) end
    if app.session and #app.session.messages > 0 then sessions.save(app.settings.data_dir, app.session) end
    native.ui_quit(0)
end

-- Route every native event to the scheduler or the window handlers.
--@param event table Native event.
--@return nil No return value.
--@effect Runs handlers and coroutines.
local function on_event(event)
    if event.source == "ui" then
        kit.dispatch(event)
    else
        sched.dispatch(event)
    end
end

-- Create the application and its main window.
--@param argv table Command line arguments.
--@return table Application state.
--@effect Loads settings, creates windows and registers the event handler.
function M.start(argv)
    local data_dir = config.data_dir()
    local settings = config.load(data_dir)
    i18n.choose(settings.language, native.sys_info().ui_language)
    native.ui_init()
    native.events_set_handler(on_event)
    local app = { settings = settings }
    app.window = window.create({
        -- Forward the chat input.
        --@param text string Message text.
        --@return boolean True when accepted.
        submit = function(text)
            return on_submit(app, text)
        end,
        -- Stop the running turn.
        --@param none No arguments.
        --@return nil No return value.
        stop = function()
            loop.cancel(app.agent)
        end,
        -- Run a menu command.
        --@param id integer Menu item id.
        --@return nil No return value.
        menu = function(id)
            on_menu(app, id)
        end,
        -- Choose another workspace.
        --@param none No arguments.
        --@return nil No return value.
        change_workspace = function()
            M.change_workspace(app)
        end,
        -- Close the main window.
        --@param none No arguments.
        --@return nil No return value.
        close = function()
            M.quit(app)
        end,
    })
    window.set_busy(app.window, false)
    use_session(app, sessions.new(initial_workspace(argv, settings)))
    window.show(app.window)
    refresh(app)
    if not config.is_configured(settings) and argv[1] ~= "--selftest" then on_menu(app, window.MENU.model) end
    return app
end

-- Run the application until the main window closes.
--@param argv table Command line arguments.
--@return integer Process exit code.
--@effect Shows the user interface and runs the message loop.
function M.run(argv)
    M.start(argv)
    return native.ui_run()
end

return M
