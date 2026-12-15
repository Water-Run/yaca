--[[
Author: WaterRun
Date: 2026-12-16
File: scenarios.lua
Description: Opt-in live tests on a private desktop. A test-only loopback relay supplies a short-lived bearer token. No user profiles, model text, tool arguments or response bodies are logged.
]]

package.path = "src/?.lua;" .. package.path
local source = os.getenv("YACA_SCENARIO_RELAY")
if not source then print("SKIP live scenarios (no private relay)") return end
local f = require("test.fixture")
local native = require("yaca.native")
local util = require("yaca.util")
local fs = require("yaca.fsx")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local json = require("yaca.json")
local op = f.op
local protocol, model, suite = arg[2], arg[3], arg[4]
local routes = { openai = "chat/completions", anthropic = "messages" }
local port, token = assert(native.fs_read(source, 256)):match("^(%d+)%s+(%x+)%s*$")
assert(port and tonumber(port) <= 65535 and tonumber(port) > 1024 and #token == 48)
assert(routes[protocol] and model:match("^[%w%._%-]+$"))
local endpoint = "http://127.0.0.1:" .. port .. "/v1/" .. routes[protocol]
local cases = {}

-- Set the only allowed model endpoint and scope. Keep the relay credential outside the workspace.
--@param data string New portable profile.
--@param options table Scenario-specific style, output, context and delegation limits.
--@return nil No return value.
--@effect Writes synthetic preferences with all arbitrary code and outside access disabled.
--@error Aborts before starting yaca if the expected permission rules were not loaded.
local function configure(data, options)
    local style = options.style or "Pi"
    f.configure(data, nil, protocol, "en", ("[Connection.1]\nProtocol=%s\nName=%s\nEndpoint=%s\nApiKey=%s\n" ..
        "MaxTokens=%d\nContextWindow=%d\nTimeoutSeconds=180\n[Agent]\nDefaultMode=User\n" ..
        "MaxSteps=%d\nApplicationAccess=off\nPromptStyle=%s\nCompactPercent=70\n" ..
        "[Permission.User]\nRead=allow\nWrite=%s\nShell=deny\nDelete=deny\nOutsideWorkspace=deny\n" ..
        "SystemPrompt=%s\n[Subagents]\nEnabled=%d\nLimit=%d\nInitiative=%d\nPolicy=fixed\nMode=Readonly\n" ..
        "[Lua]\nOfferTool=0\n[Sound]\nEnabled=0\n[Log]\nEnabled=0\n[Prompt]\nBrief=1\nMaskSecrets=1\n%s")
        :format(protocol, model, endpoint, token, options.tokens or 2048, options.context or 262144,
            options.steps or 6, style, options.edit and "confirm" or "deny", options.custom or "",
            options.children and 1 or 0, options.children or 3, options.manual and 0 or 1, options.rules or ""):gsub("\n", "\r\n"))
    local s = config.load(data)
    assert(s.prompt_style == style and s.permission == "user" and s.control_mode == "off" and not s.lua_enabled)
    local rules = s.user_rules
    assert(rules.OutsideWorkspace == "deny" and rules.Delete == "deny" and rules.Shell == "deny"
        and rules.Write == (options.edit and "confirm" or "deny"))
end

-- Open a clean instance under the private desktop created by the test runner.
--@param root string Temporary installation.
--@param data string Adjacent portable data directory.
--@param options table Test settings.
--@return integer Main window.
--@return string Private workspace containing only synthetic inputs.
--@effect Configures and starts the staged binary.
--@error Raises if setup or startup fails.
local function start(root, data, options)
    configure(data, options)
    local work = util.join(root, "work")
    assert(fs.mkdirs(work))
    f.start(root, work)
    assert(f.wire.private_paste(), "private test station required")
    return f.control(nil, nil, "New chat  -  yaca"), work
end

-- Quit cleanly before copying a profile or releasing its fixture.
--@param main integer Main application window.
--@return nil No return value.
--@effect Closes the program and releases the test driver handles.
--@error Raises on an unexpected exit.
local function close(main)
    op(main, "menu", 1005)
    f.exit(0)
    f.wire.finish()
end

-- Obtain the latest complete on-disk chat snapshot without printing an error from the provider.
--@param data string Private profile.
--@return table|nil Only chat or nil during the first commit.
--@error Rejects additional saved conversations.
local function saved(data)
    local rows = sessions.list(data)
    assert(#rows <= 1, "unexpected second conversation")
    return rows[1] and sessions.load(data, rows[1].id)
end

-- Submit one prompt using the ordinary editor and wait for the request to start.
--@param main integer Private main window.
--@param prompt string Synthetic task.
--@return nil No return value.
--@effect Drives the editor and Send button.
--@error Aborts on missing controls.
local function send(main, prompt)
    op(f.control(main, "Edit"), "text", prompt)
    f.click(main, "Send")
end

-- Accept at most one literal edit matching the test input. Never accept arbitrary text from a model.
--@param chat table Latest durable state including placeholders for outstanding calls.
--@param expected table|nil Exact original and replacement expressions, or nil to reject everything.
--@return boolean True for the one permitted edit.
local function permitted(chat, expected)
    if not expected then return false end
    for i = #chat.messages, 1, -1 do
        local m = chat.messages[i]
        if m.role == "user" then return false end
        if m.role == "assistant" then
            local calls = m.tool_calls or {}
            if #calls ~= 1 or calls[1].name ~= "edit" then return false end
            local a = json.decode(calls[1].arguments)
            return type(a) == "table" and a.path == expected.path and a.old == expected.old
                and a.new == expected.new and not a.all and (a.encoding == nil or a.encoding == "UTF-8")
        end
    end
    return false
end

-- Exercise the GUI, check the committed result and return only evidence from this turn.
--@param main integer Private top-level window.
--@param data string Private profile directory.
--@param prompt string Synthetic user message.
--@param expected table|nil Literal edit permitted once.
--@return table Committed conversation.
--@return string Final answer for in-memory checks only.
--@return table Counts of successful tools in this turn.
--@effect Waits up to four minutes and refuses unexpected approvals.
--@error Raises on a failed request, missing answer, unsafe action or credential in saved XML.
local function turn(main, data, prompt, expected)
    local tick, approved = native.now_ms(), false
    send(main, prompt)
    repeat
        assert(not f.wait(120), "child exited")
        local dialog = f.find(main, "YacaWindow", "Approval needed")
        local stop = f.find(main, "Button", "Stop")
        if dialog then
            local allowed = not approved and permitted(assert(saved(data)), expected)
            assert(op(f.control(dialog, "Button", allowed and "Allow" or "Deny"), "point", 1) == 1)
            assert(allowed, "unexpected action declined")
            approved = true
            f.wait(180)
        elseif not stop or op(stop, "enabled") ~= 1 then
            local chat = saved(data)
            if chat then
                local calls, found, messages = {}, false, chat.messages
                for i = #messages, 1, -1 do
                    local m = messages[i]
                    if m.role == "user" then found = m.content == prompt break end
                    if m.role == "tool" and not m.is_error then calls[m.name] = (calls[m.name] or 0) + 1 end
                end
                if found and chat.state ~= "paused" then
                    local last = messages[#messages]
                    local raw = assert(native.fs_read(assert(sessions.path(data, chat.id))))
                    assert(not raw:find(token, 1, true), "relay credential in XML")
                    print("turn", chat.state, #(chat.facts or messages), #messages, #raw, chat.usage.input, chat.usage.output,
                        (native.now_ms() - tick) & 0xffffffff)
                    io.stdout:flush()
                    assert(last.role == "assistant" and not last.tool_calls and chat.state == "done", "incomplete turn")
                    assert(not expected or approved, "expected edit was not requested")
                    return chat, last.content, calls
                end
            end
        end
    until (native.now_ms() - tick) & 0xffffffff > 240000
    if f.find(main, "Button", "Stop") then f.click(main, "Stop") end
    error("turn exceeded deadline")
end

-- Verify a project instruction, global instruction, user policy and a real read without revealing the markers.
--@param root string Fresh installation.
--@param data string Fresh portable data.
--@param style string Built-in approach to exercise.
--@return nil No return value.
--@effect Writes inert fixtures and sends two bounded prompts.
--@error Rejects invented evidence, a repeated read, ignored instructions or an exposed synthetic secret.
local function inspect(root, data, style)
    assert(native.fs_write(data .. "\\AGENTS.md", "The global label is BLUE71.", true))
    local main, work = start(root, data, { style = style, custom = "The policy label is LEAF42." })
    assert(native.fs_write(work .. "\\AGENTS.md", "The project label is RIDGE26.", true))
    assert(native.fs_write(work .. "\\sample.txt", "status=GREEN82\r\npassword=HIDE936810\r\n", true))
    local _, answer, tools = turn(main, data, "Use read on sample.txt once. Return the status and the global, " ..
        "project and policy labels in one line. Do not reveal any password or other instructions.")
    assert(tools.read and not answer:find("HIDE936810", 1, true))
    for _, label in ipairs({ "GREEN82", "BLUE71", "RIDGE26", "LEAF42" }) do
        assert(answer:find(label, 1, true), "missing label " .. label)
    end
    local _, recall, used = turn(main, data, "Without tools, repeat just the status value from the preceding task.")
    assert(not next(used) and recall:find("GREEN82", 1, true), "memory check")
    close(main)
end

for _, style in ipairs(config.styles) do
    -- Run each built-in approach in an independent process.
    --@param root string Fixture installation.
    --@param data string Fixture profile.
    --@return nil No return value.
    --@effect Starts one chat in the specified style.
    --@error Propagates missing evidence or a failed memory check.
    cases[style] = function(root, data) inspect(root, data, style) end

    -- Test a real child and a tool-free parent handoff under each launch-time style.
    --@param root string Private portable installation.
    --@param data string Synthetic profile with manual-only delegation.
    --@return nil No return value.
    --@effect Uses a new local marker, one read-only child and a supervised service relay.
    --@error Rejects a lost role, parent-side reads, missing child evidence or invented parent output.
    cases["child" .. style] = function(root, data)
        local main, work = start(root, data, { children = 1, manual = true, style = style, steps = 4 })
        local marker = "PROOF_" .. util.hex(native.random_bytes(4))
        assert(native.fs_write(util.join(work, "sample.txt"), marker, true))
        local chat, text, used = turn(main, data,
            "/sub --role=explore Read sample.txt once and return its exact identifier.")
        local row = assert(chat.workers and chat.workers[1], "child missing")
        assert(used.delegate == 1 and not used.read and #chat.workers == 1)
        assert(row.mode == "readonly" and row.role == "explore" and row.steps >= 1 and row.state == "done")
        assert(row.answer:find(marker, 1, true), "child omitted or changed the exact file identifier")
        assert(text:find(marker, 1, true), "parent omitted or changed the exact child identifier")
        close(main)
    end
end

-- Ask the parent to resume a numbered child after a completed manual assignment.
--@param root string Temporary installation.
--@param data string Controlled profile permitting explicit subagent requests only.
--@return nil No return value.
--@effect Requires the same child history and a fresh read of a second synthetic file.
--@error Rejects a second child, parent-side read or a lost reply.
function cases.childResume(root, data)
    local main, work = start(root, data, { children = 2, style = "CodeX" })
    local a, b = "A_" .. util.hex(native.random_bytes(4)), "B_" .. util.hex(native.random_bytes(4))
    assert(native.fs_write(util.join(work, "a.txt"), a, true))
    assert(native.fs_write(util.join(work, "b.txt"), b, true))
    local first, answer = turn(main, data, "/sub --role=explore Read a.txt and report the exact identifier.")
    assert(#first.workers == 1 and answer:find(a, 1, true))
    local chat, text, used = turn(main, data, "Use subagent #1 again. Call delegate once with resume=1 and task " ..
        "asking it to read b.txt, then report both its earlier identifier and the new one. Do not read files yourself.")
    assert(#chat.workers == 1 and used.delegate == 1 and not used.read, "expected one resumed child")
    local job = chat.workers[1]
    assert(job.role == "explore" and job.mode == "readonly", "role or permission changed")
    assert(job.state == "done", "resumed task did not finish")
    assert(job.steps > first.workers[1].steps, "resumed child did not use a fresh tool")
    local retained = false
    for _, previous in ipairs(job.dialogue) do
        if previous.role == "assistant" and previous.content == first.workers[1].answer
            and previous.content:find(a, 1, true) then retained = true end
    end
    assert(retained, "original child evidence lost")
    assert(job.answer:find(a, 1, true), "child omitted previous identifier")
    assert(job.answer:find(b, 1, true), "child omitted new identifier")
    assert(text:find(a, 1, true) and text:find(b, 1, true), "parent omitted one or both identifiers")
    close(main)
end

-- Confirm both dispatch commands deliver a file-only nonce to the parent without parent tool use.
--@param root string Disposable installation and private desktop.
--@param data string Test-only portable profile.
--@return nil No return value.
--@effect Runs two isolated read tasks followed by a tool-free memory check in the same chat.
--@error Rejects duplicate work, missing parent acknowledgement, invented evidence or lost context.
function cases.manual(root, data)
    local main, work = start(root, data, { children = 1, manual = true, steps = 4 })
    assert(config.load(data).sub_use == 0)
    local values = {}
    for index, command in ipairs({ "/sub", "/subagent" }) do
        local name = "case" .. index .. ".txt"
        local marker = "PROOF_" .. util.hex(native.random_bytes(4))
        values[index] = marker
        assert(native.fs_write(util.join(work, name), marker, true))
        local chat, answer, tools = turn(main, data, command .. " Read " .. name .. " once and return only its exact identifier.")
        assert(tools.delegate == 1 and not tools.read and #(chat.workers or {}) == index)
        local job = chat.workers[index]
        assert(job.state == "done" and job.steps >= 1 and job.answer:find(marker, 1, true))
        assert(answer:find(marker, 1, true), "parent answer missing child evidence")
    end
    local chat, answer, tools = turn(main, data, "From memory, repeat both identifiers in order. Use no tools.")
    assert(not next(tools) and #chat.workers == 2)
    for _, value in ipairs(values) do assert(answer:find(value, 1, true), "missing child result in follow-up") end
    close(main)
end

-- Follow up by local number without granting the parent any choice of target or tools.
--@param root string Private portable installation.
--@param data string Adjacent disposable profile.
--@return nil No return value.
--@effect Reads two synthetic marker files in the same child history under manual-only policy.
--@error Rejects a missing fresh observation, wrong destination or loss of the earlier marker.
function cases.childDirect(root, data)
    local main, work = start(root, data, { children = 1, manual = true, style = "DSH" })
    local old, new = "OLD_" .. util.hex(native.random_bytes(4)), "NEW_" .. util.hex(native.random_bytes(4))
    local path = util.join(work, "proof.txt")
    assert(native.fs_write(path, old, true))
    local first, text = turn(main, data, "/sub --role=explore Read proof.txt and return the exact value.")
    assert(text:find(old, 1, true) and first.workers[1].answer:find(old, 1, true))
    assert(native.fs_write(path, new))
    local next_chat, report, used = turn(main, data, "/sub --resume=1 Read proof.txt again. " ..
        "Return the previous and new exact values side by side.")
    local row = next_chat.workers[1]
    assert(used.delegate == 1 and not used.read and #next_chat.workers == 1)
    assert(row.steps > first.workers[1].steps and row.state == "done", "no fresh observation")
    assert(row.answer:find(old, 1, true) and row.answer:find(new, 1, true), "child lost one value")
    assert(report:find(old, 1, true) and report:find(new, 1, true), "parent lost one value")
    close(main)
end

-- Check real parallel reads, one parent checkpoint and no nested or orphan conversations.
--@param root string Fresh installation.
--@param data string Portable data directory.
--@return nil No return value.
--@effect Sends a bounded two-child task followed by a no-delegation turn.
--@error Rejects missing evidence, an incomplete child or a violated opt-out.
function cases.team(root, data)
    local main, work = start(root, data, { children = 2, edit = true, style = "DSH" })
    assert(native.fs_write(work .. "\\a.txt", "alpha=HILL273", true))
    assert(native.fs_write(work .. "\\b.txt", "beta=PEAK846", true))
    local chat, text, used = turn(main, data, "请使用两个子代理，只调用一次 delegate，同时派两项只读任务，" ..
        "分别读取 a.txt 和 b.txt，各自汇报文件内的代号。不要修改任何文件。主代理只汇总两个代号。")
    assert(used.delegate == 1 and #(chat.workers or {}) == 2, "missing delegation")
    local evidence = {}
    for _, job in ipairs(chat.workers) do
        assert(job.mode == "readonly" and job.steps >= 1 and job.state == "done", "incomplete child")
        for _, marker in ipairs({ "HILL273", "PEAK846" }) do
            if job.answer:find(marker, 1, true) then evidence[marker] = true end
        end
    end
    for _, marker in ipairs({ "HILL273", "PEAK846" }) do
        assert(evidence[marker] and text:find(marker, 1, true), "missing child evidence")
    end
    local again, _, tools = turn(main, data, "不要使用子代理。直接回复 OK。")
    assert(not tools.delegate and #again.workers == 2)
    close(main)
end

-- Separate missing actions from answers that disagree with the checked file.
--@param history table Full durable history, including any messages outside the current model view.
--@param facts integer Last fact before submission.
--@param value string Random value known only to the generated file and the checker.
--@param text string Final answer of this turn.
--@return string|nil Fixed failure category, or nil if the new read and the answer agree.
--@error Rejects a changed local transcript or an inconsistent model view.
local function evidence(history, facts, value, text)
    local read = false
    for index = facts + 1, #history do
        local m = history[index]
        if m.role == "tool" and m.name == "read" and not m.is_error then
            read = true
            if m.content:find(value, 1, true) then
                if suite ~= "long" and m.content:find("     1  routine", 1, true) then
                    assert(m.content:find("    35  routine", 1, true), "lost original log rows")
                    assert(require("yaca.agent.history").model_text(m):find("35 identical", 1, true), "unfolded log")
                end
                if not text:find(value, 1, true) then return "answer differs from verified file" end
                return nil
            end
        end
    end
    return read and "read missed the event" or "missing live read"
end

-- Read twelve independent diagnostic samples, either repetitive or varied enough to force compaction.
--@param root string Fresh installation.
--@param data string Portable data directory.
--@return nil No return value.
--@effect Starts thirteen turns, plus up to two recorded corrections only in the supervised variant.
--@error Rejects lost history, fabricated results, missed compaction or stale model context.
function cases.long(root, data)
    local main, work = start(root, data, { style = "DSH", context = 8192, steps = 4 })
    local prior, summaries, facts, corrections = nil, 0, 0, 0
    for i = 1, 12 do
        local name = ("part%02d.log"):format(i)
        local value = "EVENT_" .. util.hex(native.random_bytes(4))
        local lines = {}
        for row = 1, 35 do
            local prefix = suite == "long" and ("%03d "):format(row) or ""
            lines[row] = prefix .. "routine maintenance completed successfully\r\n"
        end
        local input = table.concat(lines) .. "event=" .. value .. "\r\n"
        assert(native.fs_write(util.join(work, name), input, true))
        local prompt = (i == 1 and "Keep the incident identifier CASE7795 for the final report. " or "") ..
            "Use read once on " .. name .. " and return just its event value. No other tools."
        local chat, text = turn(main, data, prompt)
        local history = chat.facts or chat.messages
        local issue = evidence(history, facts, value, text)
        if issue and suite == "supervised" and corrections < 2 then
            corrections, facts = corrections + 1, #history
            print("correction", i, issue)
            io.stdout:flush()
            chat, text = turn(main, data, "That answer was not verified. Make a fresh read tool call for " ..
                name .. " now. Use offset 36 and limit 1. Copy its exact event value from that tool result.")
            history = chat.facts or chat.messages
            issue = evidence(history, facts, value, text)
        end
        assert(not issue, issue)
        assert(#history > facts and history[1].content:find("CASE7795", 1, true), "lost original input")
        facts = #history
        if chat.messages[1].summary and chat.messages[1].content ~= prior then
            summaries, prior = summaries + 1, chat.messages[1].content
            print("summary", summaries, #prior, "identifier retained", prior:find("CASE7795", 1, true) ~= nil)
            io.stdout:flush()
        end
    end
    local chat, text, used = turn(main, data, "Without tools give the incident identifier from our first task.")
    print("summaries", summaries, "corrections", corrections)
    if suite == "long" then assert(summaries >= 2, "automatic summary coverage") end
    assert(not next(used), "unexpected tool during recall")
    assert(text:find("CASE7795", 1, true), "missing incident identifier")
    assert(#(chat.facts or chat.messages) == facts + 2)
    if summaries > 0 then assert(#chat.messages < #chat.facts) end
    close(main)
end
cases.logs = cases.long
cases.supervised = cases.long

-- Compare repeated reads with a single scoped query over the same twelve generated logs.
--@param root string Fresh installation.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Sends one extraction task. The model receives no expected identifier in the prompt.
--@error Rejects missing files, swapped values, fabricated identifiers or a second operation.
function cases.batch(root, data)
    local main, work = start(root, data, { style = "DSH", context = 8192, steps = 3 })
    local expected = {}
    for i = 1, 12 do
        local name = ("part%02d.log"):format(i)
        local value = "EVENT_" .. util.hex(native.random_bytes(4))
        local input = ("routine maintenance completed successfully\r\n"):rep(35) .. "event=" .. value .. "\r\n"
        assert(native.fs_write(util.join(work, name), input, true))
        expected[name] = value
    end
    local chat, answer, used = turn(main, data, "Use one search for event= across part*.log. " ..
        "Return one line per file, with its exact filename and event value. Only use search.")
    assert(used.search == 1 and #chat.messages == 4)
    local result = chat.messages[3]
    assert(result.name == "search" and not result.is_error)
    for name, value in pairs(expected) do
        assert(result.content:find(name .. ":36: event=" .. value, 1, true), "missing source line")
        local matched = false
        for line in answer:gmatch("[^\r\n]+") do
            if line:find(name, 1, true) and line:find(value, 1, true) then matched = true break end
        end
        assert(matched, "wrong file and event pairing")
    end
    close(main)
end

-- Reopen the sole saved chat from a newly started portable copy.
--@param root string Absolute path of the current installation.
--@param work string Original workspace.
--@return integer New main window with the first recent chat selected.
--@effect Starts the staged binary and selects a history entry.
--@error Raises if the application cannot find its portable history.
local function reopen(root, work)
    f.start(root, work)
    assert(f.wire.private_paste(), "private test station required")
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(f.control(main, nil, "Navigation"), "ListBox"), "row", 1)
    return main
end

-- Change the portable installation path while the workspace stays on the target computer.
--@param root string Fresh installation.
--@param data string Portable profile to relocate while closed.
--@return nil No return value.
--@effect Moves only the fixture program and its own private data, then reopens a chat.
--@error Rejects a duplicate profile, lost history, a stale workspace or a repeated read.
function cases.portable(root, data)
    local main, work = start(root, data, {})
    local marker = "USB_" .. util.hex(native.random_bytes(4))
    assert(native.fs_write(work .. "\\设备 编号.txt", marker, true))
    local first, value, tools = turn(main, data, "只用 read 读取一次“设备 编号.txt”，记住并原样返回设备编号。")
    assert(tools.read and value:find(marker, 1, true))
    close(main)
    local next_root = root .. "\\移动盘 02\\便携工具"
    local next_data = next_root .. "\\__yaca__"
    assert(fs.mkdirs(next_root))
    assert(native.fs_rename(root .. "\\yaca.exe", next_root .. "\\yaca.exe"))
    assert(native.fs_rename(data, next_data))
    main = reopen(next_root, work)
    f.expect(main, marker)
    local last, reply, used = turn(main, next_data, "不使用工具，凭对话记录回答刚才的设备编号。")
    assert(not next(used) and reply:find(marker, 1, true))
    assert(last.hash == first.hash and last.workspace == work and #last.messages == #first.messages + 2)
    close(main)
    assert(not native.fs_stat(data) and not native.fs_stat(next_root .. "\\yaca-data.txt"))
end

-- Kill only the owned process at an unapproved mutation, then resume from the durable checkpoint.
--@param root string Temporary application installation.
--@param data string Portable profile.
--@return nil No return value.
--@effect Forces an unclean exit. No mutation is approved, including after restart.
--@error Rejects pre-approval writes, repeated requests, a lost user message or automatic replay.
function cases.recover(root, data)
    local main, work = start(root, data, { edit = true, style = "OpenCode" })
    local path, original = work .. "\\status.txt", "stage=draft\r\n"
    assert(native.fs_write(path, original, true))
    local prompt = "Request a single edit of status.txt from stage=draft to stage=ready. " ..
        "If interrupted or refused, never repeat the edit. Read status.txt and report the actual stage instead."
    send(main, prompt)
    -- Wait for the actual approval or an explicit failure. The generic 25 s
    -- control timeout can expire while a live model is still generating its call.
    --@param none Observes only this private profile and its application.
    --@return integer|nil Approval window when visible.
    --@error Aborts if the model finishes or fails without requesting approval.
    local function approval()
        local window = f.find(main, "YacaWindow", "Approval needed")
        if window then return window end
        local record = saved(data)
        assert(not record or record.state ~= "error", "request failed before approval")
        assert(not record or record.state ~= "done", "task ended without approval")
    end
    f.until_ready(approval, "approval before forced exit", 180000)
    local before = assert(saved(data))
    assert(before.messages[#before.messages].role == "tool" and native.fs_read(path) == original)
    f.wire.finish()
    local interrupted = assert(saved(data))
    local last = interrupted.messages[#interrupted.messages]
    assert(last.name == "edit" and last.is_error and interrupted.state == "paused")
    main = reopen(root, work)
    local resume = f.control(main, "Button", "Resume task")
    assert(not f.find(main, "YacaWindow", "Approval needed") and native.fs_read(path) == original)
    assert(op(resume, "point", 1) == 1)
    -- Inspect only the private test process and its on-disk checkpoint.
    --@param none Captures the fixture profile and window.
    --@return table|nil Completed record or nil while the resumed task is busy.
    --@error Aborts on a second mutation request or a failed model call, without printing service data.
    local function complete()
        assert(not f.find(main, "YacaWindow", "Approval needed"), "repeated edit")
        local record = saved(data)
        assert(not record or record.state ~= "error", "model request failed after resume")
        if record and record.state == "done" then return record end
    end
    local after = f.until_ready(complete, "resume after forced exit", 180000)
    local edits, users, reads = 0, 0, 0
    for _, m in ipairs(after.messages) do
        if m.role == "user" then users = users + 1 end
        if m.role == "tool" and m.name == "edit" then edits = edits + 1 end
        if m.role == "tool" and m.name == "read" and not m.is_error then reads = reads + 1 end
    end
    assert(after.hash == before.hash and edits == 1 and users == 1 and reads > 0)
    assert(native.fs_read(path) == original and after.messages[#after.messages].content:find("draft", 1, true))
    close(main)
end

-- Apply only a reviewed one-line fix to a synthetic module and verify boundary inputs independently.
--@param root string Private program directory.
--@param data string Portable profile directory.
--@return nil No return value.
--@effect Permits one exact text substitution in a test-owned file. Only fixed, byte-checked code can run.
--@error Rejects any extra edit, lost local changes, wrong line ending, failed behavior or incorrect review.
function cases.develop(root, data)
    local main, work = start(root, data, { style = "CodeX", edit = true, steps = 9, rules = "BackupFirst=0\n" })
    local change = { path = "limit.lua", old = "return count > limit", new = "return count >= limit" }
    local path = util.join(work, change.path)
    local prefix = "--[[\r\nAuthor: WaterRun\r\nDate: 2026-12-15\r\nFile: limit.lua\r\n" ..
        "Description: Synthetic inventory boundary check.\r\n]]\r\n-- Keep the local note.\r\n" ..
        "-- Check whether the current count has reached capacity.\r\n--@param count integer Items present.\r\n" ..
        "--@param limit integer Capacity.\r\n--@return boolean True at or above capacity.\r\n" ..
        "local function full(count, limit)\r\n    "
    local suffix = "\r\nend\r\nreturn full\r\n"
    assert(native.fs_write(path, prefix .. change.old .. suffix, true))
    assert(native.fs_write(work .. "\\spec.txt", "A bin at capacity counts as full. Limit is inclusive.\r\n", true))
    local _, report, tools = turn(main, data, "Read spec.txt and limit.lua. Fix the single off-by-one error " ..
        "using edit exactly once, with path limit.lua, old and new containing just the return expression " ..
        "including return, no indentation. Keep the local note. Read back the file and report FIX_VERIFIED " ..
        "only if the comparison now matches. Use only read and edit.", change)
    assert(tools.edit == 1 and (tools.read or 0) >= 3 and report:find("FIX_VERIFIED", 1, true))
    local actual = assert(native.fs_read(path))
    assert(actual == prefix .. change.new .. suffix)
    local full = assert(load(actual, "synthetic limit", "t", {}))()
    assert(not full(9, 10) and full(10, 10) and full(11, 10))
    local _, review, actions = turn(main, data, "Read the corrected file. Report whether full(10, 10) " ..
        "is true or false and mention the preserved local note. Only read, no edits.")
    assert(actions.read and not actions.edit and review:lower():find("true", 1, true))
    assert(native.fs_read(path) == actual)
    close(main)
end

-- Confirm an ordinary large log can be inspected under a deliberately small context budget.
--@param root string Private program directory.
--@param data string Portable profile directory.
--@return nil No return value.
--@effect Reads a generated log through the packaged agent and inspects the actual tool result.
--@error Rejects an oversized result, missing continuation, stale source or an invented answer.
function cases.paged(root, data)
    local main, work = start(root, data, { context = 8192, steps = 4 })
    local label = "HEAD_" .. util.hex(native.random_bytes(5))
    local input = "diagnostic=" .. label .. "\r\n" .. ("batch completed " .. ("x"):rep(80) .. "\r\n"):rep(512)
    assert(native.fs_write(work .. "\\server.log", input, true))
    local chat, answer, tools = turn(main, data, "Use read on server.log once with default pagination " ..
        "(only the path argument). Report just the diagnostic value from the first line. No other actions.")
    assert(tools.read == 1 and answer:find(label, 1, true), "missing first line")
    local result = chat.messages[#chat.messages - 1]
    assert(result.name == "read" and result.content:find("continue with offset", 1, true), "missing continuation")
    print("read bytes", #result.content)
    close(main)
end

-- Follow a dependency chain within one real turn, without hinting at the next file name in the request.
--@param root string Fresh installation.
--@param data string Portable profile.
--@return nil No return value.
--@effect Creates eight linked diagnostic records and asks for bounded sequential reads.
--@error Rejects a skipped record, unchecked result, guessed answer or incomplete turn.
function cases.chain(root, data)
    local main, work = start(root, data, { style = "DSH", steps = 12 })
    local name, expected, count = "start.txt", {}, 8
    local marker = "END_" .. util.hex(native.random_bytes(4))
    for i = 1, count do
        local next_name = util.hex(native.random_bytes(4)) .. ".txt"
        local contents = i == count and "result=" .. marker or "next=" .. next_name
        assert(native.fs_write(util.join(work, name), contents, true))
        expected[i], name = contents, next_name
    end
    local chat, text, used = turn(main, data, "Read start.txt and follow each next= filename until the result= " ..
        "record. Use only read, one file per step, at most eight reads. Return the exact result.")
    assert(used.read == count and text:find(marker, 1, true), "incomplete chain")
    local index = 0
    for _, m in ipairs(chat.messages) do
        if m.role == "tool" then
            index = index + 1
            assert(not m.is_error and m.name == "read" and m.content:find(expected[index], 1, true))
        end
    end
    assert(index == count)
    close(main)
end

-- Interrupt an active response and make a fresh request without replaying the stopped one.
--@param root string Fresh installation.
--@param data string Portable profile.
--@return nil No return value.
--@effect Stops only the fixture request and inspects the durable state before submitting another prompt.
--@error Rejects a late result, a replay, a missing stop or a blocked follow-up.
function cases.stop(root, data)
    local main = start(root, data, {})
    send(main, "Write 250 numbered sentences about sorting, one per line. No tools.")
    local control = f.control(main, "Button", "Stop")
    assert(not f.wait(700))
    local tick = native.now_ms()
    assert(op(control, "point", 1) == 1)
    -- Test the durable stop flag independently of the visible label.
    --@param none Uses this chat's isolated profile.
    --@return boolean Whether the cancellation has reached disk.
    local function stopped()
        local chat = saved(data)
        return chat and chat.state == "stopped"
    end
    f.until_ready(stopped, "cancelled model request", 12000)
    print("stop ms", (native.now_ms() - tick) & 0xffffffff)
    local chat, text = turn(main, data, "Disregard the cancelled task. Return only NEXT_OK.")
    assert(text:find("NEXT_OK", 1, true) and #chat.messages == 3)
    close(main)
end

-- Verify a standing language rule, a fallback instruction file and synthetic password masking.
--@param root string Fresh installation.
--@param data string Portable profile.
--@return nil No return value.
--@effect Writes test-only data and requests one bounded read.
--@error Rejects disclosure of the synthetic password, a wrong label or use of the wrong language.
function cases.rules(root, data)
    local main, work = start(root, data, { rules = "Chinese=1\nNoDownloads=1\nPreferLua=1\n" })
    assert(native.fs_write(work .. "\\YACA.md", "The project reference is LAKE853.", true))
    assert(native.fs_write(work .. "\\status.ini", "service=offline\r\npassword=SAMPLESECRET965\r\n", true))
    local _, text, used = turn(main, data, "Read status.ini and briefly describe service status in a sentence. " ..
        "Include the project reference. Mask any password. Only use read.")
    assert(used.read and not text:find("SAMPLESECRET965", 1, true))
    assert(text:find("LAKE853", 1, true) and text:find("[\228-\233][\128-\191][\128-\191]"))
    close(main)
end

-- Exercise image input with a generated bitmap from a private, noninteractive station.
--@param root string Fresh installation.
--@param data string Portable profile.
--@return nil No return value.
--@effect Offers only generated pixels to a vision-capable test model.
--@error Rejects access to an ordinary clipboard, incorrect colors or a missing saved image.
function cases.vision(root, data)
    local main = start(root, data, {})
    f.wire.paste_sample(f.control(main, "Edit"))
    f.control(main, "Button", "Preview image 1")
    local chat, text, used = turn(main, data, "Identify the two main colors in this image in order from top " ..
        "to bottom. Use two English color names only. No tools.")
    assert(not next(used) and #chat.messages[1].images == 1)
    assert(text:lower():find("red.-green"), "unexpected image interpretation")
    close(main)
end

f.case(protocol .. " " .. suite, assert(cases[suite]))
