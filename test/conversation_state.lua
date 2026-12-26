--[[
Author: WaterRun
Date: 2026-12-26
File: conversation_state.lua
Description: Verify model selection, shared bookmarks and pending images during real controller state changes.
]]

package.path = "src/?.lua;" .. package.path
local n = require("yaca.native")
local util = require("yaca.util")
local sessions = require("yaca.sessions")
local f = require("test.fixture")
local scenario = assert(arg[2])

-- Start an isolated controller with only mock model replies and a simulated local editor.
--@param dir string Private workspace.
--@param data string Test profile.
--@return nil No result.
--@effect Runs an application window with real background commits.
--@error Rejects failed controller checks and unexpected event-loop exits.
local function exercise(dir, data)
    local api = require("yaca.app")
    local loop = require("yaca.agent.loop")
    local model = require("yaca.model")
    local sched = require("yaca.sched")
    local attachments = require("yaca.ui.attachments")
    f.configure(data, 1, "openai", "en", "[Sound]\r\nEnabled=0\r\n[Connection.2]\r\nProtocol=openai\r\n"
        .. "Name=alternate\r\nEndpoint=http://127.0.0.1:2/v1/chat/completions\r\n")
    require("yaca.datadir").locate({"--data", data})
    if scenario == "spelling" then f.session(data, dir:upper(), "seed") end
    if scenario == "plain" then
        assert(n.ui_init("plain").rich_class == "EDIT", "plain text fallback unavailable")
    end
    local app = assert(api.start({"--selftest", dir}))
    local chat = app.tabs.active.chat
    local session, agent, view = chat.session, chat.agent, chat.window
    local requests, audit = 0, {}

    -- Return a completed model reply locally without opening any network connection.
    --@param settings table Synthetic profile.
    --@param system string System prompt.
    --@param messages table Current view.
    --@param definitions table Advertised tools.
    --@param hooks table Agent callbacks.
    --@return table Finished answer.
    --@effect Counts locally simulated requests.
    model.complete = function(settings, system, messages, definitions, hooks)
        requests = requests + 1
        audit[requests] = settings.name
        print("request", requests, settings.name, settings.endpoint, #messages, messages[#messages].content)
        return {text = "OK", tool_calls = {}, stop_reason = "end"}
    end

    -- Look again a little later without keeping the processor busy.
    --@param none Called from a scheduled coroutine.
    --@return nil No return value.
    --@effect Suspends the caller for one timer period.
    local function pause()
        -- Continue the waiting check.
        --@param none No arguments.
        --@return nil No return value.
        --@effect Resumes the caller.
        sched.after(15, function() sched.wake("pause") end)
        sched.wait("pause")
    end

    -- Wait for the real background commit and all callbacks for the current turn.
    --@param none Uses the active chat.
    --@return nil Returns when the chat becomes idle.
    --@effect Yields to the native event loop.
    --@error Raises if the task hangs.
    local function idle()
        local start = n.now_ms()
        while agent.running do
            assert(util.elapsed_ms(start, n.now_ms())<15000, "timeout")
            pause()
        end
    end

    -- Report a failed invariant and close the isolated host.
    --@param msg string Detailed Lua error.
    --@return nil No result.
    --@effect Requests process exit with a failing code.
    local function fail(msg)
        io.stderr:write(msg, "\n")
        n.ui_quit(1)
    end

    -- Use the actual polling path, simulating a write by the external editor.
    --@param owner integer Owner of the edit command.
    --@param path string Temporary configuration file.
    --@param action string Requested edit verb.
    --@return boolean True when the comment is persisted.
    --@effect Appends a comment or replaces the temporary chat endpoint in the isolated profile.
    --@error Rejects an unexpected operation or failure to read the profile.
    n.ui_file = function(owner, path, action)
        assert(path == app.settings.path and action == "edit")
        if scenario == "trial" then
            return (n.fs_write(path, (n.fs_read(path):gsub(":2/v1/", ":3/v1/"))))
        end
        return (n.fs_write(path, assert(n.fs_read(path)) .. "; local note\r\n"))
    end

    -- Select the second model, exercise the INI watcher and continue the same conversation.
    --@param none Captures the two local profiles.
    --@return nil No result.
    --@effect Sends two simulated requests.
    --@error Fails on a model change or timer timeout.
    local function watch()
        assert(app.submit(chat, "/model 2", 1) and chat.choice_index == 2)
        assert(app.submit(chat, "private task", 1))
        idle()
        app.menu(require("yaca.ui.window").MENU.config)
        local tick = n.now_ms()
        while not app.settings.source:find("; local note", 1, true) do
            assert(util.elapsed_ms(tick, n.now_ms())<7000)
            pause()
        end
        print("selection after comment", chat.choice_index)
        assert(app.submit(chat, "continue", 1))
        idle()
        assert(audit[1] == "alternate" and audit[2] == "alternate", "unrelated edit switched profile")
    end

    -- Follow the UI attachment path through stop, draft restoration and the next submit.
    --@param none Uses the isolated session and packaged example picture.
    --@return nil No result.
    --@effect Writes and loads only disposable session XML, without contacting a provider.
    --@error Rejects a published conversation which fails to reopen.
    local function inserts()
        assert(loop.submit(agent, "initial"))
        idle()
        assert(sessions.load(data, session.id))
        local pic = assert(n.fs_read("docs/images/en/question.png"))
        local images = require("yaca.images")
        local max = assert(images.parse(pic .. ("x"):rep(images.bytes - #pic)))
        assert(images.check({max, max}) and not images.check({max, max, max}))
        assert(loop.submit(agent, {content = "next", images = {max, max}}) and agent.saving)
        local over, reason = attachments.prepare(view, pic)
        assert(not over and reason == "image_limit", "pending initial message lost its byte reservation")
        idle()
        assert(loop.submit(agent, "next") and agent.saving)
        for i = 1, 4 do assert(attachments.add(view, pic)) end
        assert(app.submit(chat, "urgent", 2))
        print("saving", agent.saving, "inserts", #agent.inserts, "guides", #agent.guides, "queue", #agent.queue)
        assert(#agent.inserts == 1 and not view.images)
        local extra, why = attachments.prepare(view, pic)
        print("additional image", not not extra, why)
        assert(not extra and why == "image_limit", "fifth image accepted during insertion")
        loop.cancel(agent)
        idle()
        assert(#view.images == 4 and n.ui_text(view.input) == "urgent")
        assert(app.submit(chat, n.ui_text(view.input), 1))
        idle()
        local reopened, err = sessions.load(data, session.id)
        print("requests", requests, "generation", session.generation, "pending error", session.unsaved, "loaded", not not reopened, err)
        assert(reopened, err)
        assert(#reopened.messages[#reopened.messages - 1].images == 4)
    end

    -- Recognize the draft guard and confirm only a deletion issued within the test fixture.
    --@param owner integer Test owner.
    --@param title string Dialog title.
    --@param prompt string Confirmation text.
    --@param kind string Dialog type.
    --@return string Simulated response.
    --@error Rejects any dialog not naming the synthetic restored conversation.
    n.ui_message = function(owner, title, prompt, kind)
        if scenario == "spelling" and kind == "info" then return "ok" end
        if scenario == "spelling" and kind == "yesno" then return "yes" end
        assert(scenario == "marks" and kind == "yesno" and prompt:find("Earlier", 1, true), prompt)
        return "yes"
    end

    -- Mark the newest generation before restoration, then check both navigation operations.
    --@param none Uses the private app.
    --@return nil No result.
    --@effect Restores and removes a test-owned XML, then inspects the surviving mark.
    --@error Rejects loss of the still-existing mark or inability to reorder an unrelated conversation.
    local function marks()
        local nav = require("yaca.ui.navigation")
        local a, b = sessions.new(dir), sessions.new(dir)
        a.title, b.title = "Earlier", "Independent"
        a.messages, b.messages = {{role = "user", content = "one"}}, {{role = "user", content = "another"}}
        assert(sessions.save(data, a))
        local path = assert(sessions.path(data, a.id))
        local original = assert(n.fs_read(path))
        assert(sessions.save(data, a, "Later"))
        assert(sessions.save(data, b))
        nav.refresh(app)
        for _, item in ipairs(app.catalog) do nav.mark(app, item) end
        assert(#app.marked == 2)
        assert(n.fs_write(path, original, true))
        nav.refresh(app)
        local first, from
        for i, item in ipairs(app.marked) do
            if item.id == b.id then from = i end
            if item.title == "Earlier" then first = item end
        end
        print("marked after restoration", #app.marked)
        assert(first and #app.marked == 3)
        local moved = nav.move_mark(app, app.marked, from, from == 1 and #app.marked or 1)
        print("independent movable", moved)
        assert(moved and app.marked[from].hash ~= b.hash, "shared bookmark blocked drag")
        app.remove(first)
        print("remaining title", assert(sessions.load(data, a.id)).title, "still marked", not not app.settings.marked[a.hash])
        assert(moved and app.settings.marked[a.hash], "restored generation broke bookmark ordering and retention")
    end

    -- Remove a selected service while a task is waiting and verify that no fallback receives its draft.
    --@param none Uses two private connections and a real asynchronous save.
    --@return nil No result.
    --@effect Replaces the fixture profile list during a queued submission.
    --@error Rejects silent rerouting, loss of draft text or an invalid stale choice.
    local function removed()
        assert(app.submit(chat, "/model 2", 1))
        assert(app.submit(chat, "first", 1) and agent.running)
        assert(app.submit(chat, "held message", 3))
        app.profiles = {app.profiles[1]}
        idle()
        assert(requests == 1 and audit[1] == "alternate")
        assert(n.ui_text(view.input) == "held message")
        assert(chat.choice_index == 0 and chat.settings.endpoint == "")
        assert(app.submit(chat, "/model 1", 1) and chat.settings.model == "local-chat")
    end

    -- Exercise stock EDIT controls on a system where neither RichEdit library can be loaded.
    --@param none Uses the actual controller, private profile and synthetic model.
    --@return nil No result.
    --@effect Renders two replies, truncates the last block and reads the saved XML.
    --@error Rejects missing text, broken Unicode or incorrect selection offsets.
    local function plain()
        assert(app.submit(chat, "First 中文", 1))
        idle()
        local one = n.ui_text(view.transcript)
        assert(one:find("First 中文", 1, true) and one:find("OK", 1, true), one)
        local mark = n.ui_rich_length(view.transcript)
        assert(app.submit(chat, "Second", 1))
        idle()
        assert(n.ui_text(view.transcript):find("Second", 1, true))
        n.ui_rich_truncate(view.transcript, mark)
        assert(n.ui_text(view.transcript) == one)
        assert(#assert(sessions.load(data, session.id)).messages == 4)
    end

    -- Verify that an active editor survives an address with different component capitalization.
    --@param none Uses two records in the same physical mirror.
    --@return nil No value.
    --@effect Attempts deletion in the isolated catalog while a draft is visible.
    --@error Rejects lost XML, a duplicate tab, an incorrect row count or lost text.
    local function spelling()
        assert(app.submit(chat, "foreground", 1))
        idle()
        n.ui_text(view.input, "unsent")
        local nav = require("yaca.ui.navigation")
        nav.refresh(app)
        local row
        for _, item in ipairs(app.catalog) do if item.hash == session.hash then row = item end end
        assert(row and #app.catalog == 2)
        app.remove(row)
        assert(not chat.closed and n.ui_text(view.input) == "unsent" and sessions.load(data, row.id))
        app.open(row.id)
        assert(not app.check_folder and app.tabs.active.chat == chat)
        nav.committed(app, session)
        assert(#app.catalog == 2)
    end

    -- Keep the visible draft while invalidating an externally replaced temporary connection.
    --@param none Uses the production INI watcher and the mock completion counter.
    --@return nil No value.
    --@effect Opens an isolated companion, submits once after the edit and closes the companion.
    --@error Rejects late traffic, a lost draft or a missing reload.
    local function trial()
        local row = app.profiles[2]
        require("yaca.ui.trial").open(app, row)
        local companion = assert(app.trials[row])
        n.ui_text(companion.input, "do not forward")
        app.menu(require("yaca.ui.window").MENU.config)
        local start = n.now_ms()
        while not app.profiles[2].endpoint:find(":3/v1/", 1, true) do
            assert(util.elapsed_ms(start, n.now_ms()) < 7000)
            pause()
        end
        require("yaca.ui.kit").dispatch({ id = companion.input, type = "submit" })
        assert(requests == 0 and companion.shown and n.ui_text(companion.input) == "do not forward")
        companion.close()
    end

    -- Run one controller regression and leave the private message loop on success.
    --@param none Uses the current scenario.
    --@return nil No result.
    --@effect Requests a clean host exit.
    --@error Rejects unknown scenarios or failed invariants.
    local function run()
        assert(({ watch = watch, inserts = inserts, marks = marks, plain = plain, removed = removed,
            spelling = spelling, trial = trial })[scenario])()
        n.ui_quit(0)
    end
    sched.spawn(run, fail)
    assert(n.ui_run() == 0, "controller failure")
end

f.case("Controller " .. scenario, exercise)
