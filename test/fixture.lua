--[[
Author: WaterRun
Date: 2026-12-29
File: fixture.lua
Description: Shared Lua test client for private Win32 instances, real controls, temporary Context data and synthetic local HTTP streams. No existing settings or external model is used.
]]

local native = require("yaca.native")
local driver = require("yaca.test")
local util = require("yaca.util")
local fs = require("yaca.fsx")
local json = require("yaca.json")
local sessions = require("yaca.sessions")
local M = { op = driver.op, find = driver.find, wait = driver.wait, wire = driver }
local program = assert(native.fs_full_path(arg[1] or "build\\out\\yaca.exe"))
local staging = util.canonical(assert(native.fs_full_path("build")))
-- On a stick the program records folders of the same stick without a drive letter, and so must the prepared chats.
local volume = staging:match("^(%a):")
sessions.portable_drive = volume and require("yaca.datadir").travels(volume:upper()) and volume:upper() or nil
local binary = assert(native.fs_read(program))
assert(binary:sub(1, 2) == "MZ")

local undrawable = false

-- Copy a window's pixels, or go on without them where Windows cannot draw for another process.
-- A Server 2008 session with a disconnected display returns nothing. The remaining steps still run there,
-- and the printed SKIP line keeps the whole check from counting as passed.
--@param window integer Fixture-owned top-level or child window.
--@return integer|nil Width in physical pixels, or nil without pixels.
--@return integer|nil Height in physical pixels.
--@return string|nil PNG scanlines with a filter byte before each row.
--@effect Prints one SKIP line in each test process that could not read pixels.
--@error Raises for a failed capture on any other system.
function M.capture(window)
    local ok, w, h, pixels = pcall(driver.capture, window)
    if ok then return w, h, pixels end
    local system = native.sys_info()
    assert(system.server and system.major == 6 and system.minor == 0
        and tostring(w):find("window capture failed", 1, true), w)
    if not undrawable then print("SKIP cross-process pixels on disconnected Server 2008. The other steps ran.") end
    undrawable = true
end

-- Remove only this run's private scratch tree, refusing all links.
--@param root string Already checked direct child of the test staging folder.
--@param path string Exact folder within that tree.
--@return nil No return value.
--@effect Removes disposable fixture inputs and output after the isolated program exits.
--@error Aborts on an unexpected path, reparse point or persistent filesystem error.
local function cleanup(root, path)
    assert(util.dirname(root) == staging and util.basename(root):match("^qa%-%x+$") and util.is_within(path, root))
    local stat = assert(native.fs_stat(path))
    assert(not stat.reparse)
    if stat.dir then
        for _, entry in ipairs(assert(native.fs_list(path))) do
            assert(not entry.reparse)
            cleanup(root, util.join(path, entry.name))
        end
    end
    for _ = 1, 160 do
        if native.fs_remove(path) then return end
        driver.wait(75)
    end
    error("fixture still busy: " .. path)
end

-- Run one test case, always detaching the test child and its loopback sockets.
--@param label string Name printed for the check.
--@param body function Receives the private installation root and data directory.
--@return nil No return value.
--@effect Stages a verified program copy and removes only this fixture's files.
--@error Propagates fixture failures after resource cleanup.
function M.case(label, body)
    local root = util.join(staging, "qa-" .. util.hex(native.random_bytes(8)))
    assert(not native.fs_stat(root))
    local data = util.join(root, "__yaca__")
    assert(fs.mkdirs(data))
    assert(native.fs_write(util.join(root, "yaca.exe"), binary, true))
    local ok, err = xpcall(body, debug.traceback, root, data)
    driver.finish()
    local cleared, why = pcall(cleanup, root, root)
    if not cleared then io.stderr:write(tostring(why), "\n") end
    if not ok then error(label .. ": " .. tostring(err), 0) end
    assert(cleared, why)
    print(label .. " PASS")
    io.stdout:flush()
end

-- Write a local test configuration with optional extra sections.
--@param data string Disposable portable folder.
--@param port integer|nil Optional synthetic model listener port.
--@param protocol string|nil Fixture protocol key.
--@param language string|nil Display language, default English.
--@param extra string|nil Additional INI sections.
--@return nil No return value.
--@effect Writes settings without a real endpoint, secret or automatic update check.
--@error Propagates fixture creation failure.
function M.configure(data, port, protocol, language, extra)
    local source = "[Yaca]\r\nFormat=1\r\n[Interface]\r\nLanguage=" .. (language or "en") .. "\r\nTheme=light\r\nAnimate=0\r\nSystemTray=0\r\nCloseToTray=0\r\n[Updates]\r\nAutomatic=0\r\n"
    if port then
        source = source .. "[Connection.1]\r\nProtocol=" .. (protocol or "openai") .. "\r\nName=local-chat\r\nEndpoint=http://127.0.0.1:"
            .. port .. "/v1/chat/completions\r\n"
    end
    assert(native.fs_write(util.join(data, "config.ini"), source .. (extra or "")))
end

-- Launch the private program copy with properly quoted test-owned arguments.
-- Windows can start an input helper on a new desktop. It inherits the working directory and outlives the
-- test, so the program starts in the staging folder rather than in the one that is removed afterwards.
--@param root string Private folder that holds the program copy.
--@param ... string Individual fixture arguments.
--@return nil No return value.
--@effect Starts only the private yaca.exe.
--@error Rejects quotes inside test arguments and launch failures.
function M.start(root, ...)
    local values = { ... }
    for i, value in ipairs(values) do
        assert(not value:find('"', 1, true))
        values[i] = '"' .. value .. '"'
    end
    driver.start(util.join(root, "yaca.exe"), staging, table.concat(values, " "))
end

-- Wait for the private executable to terminate and verify its exit status.
--@param code integer Expected exit code.
--@return nil No return value.
--@error Raises after a bounded wait or on an unexpected status.
function M.exit(code)
    local result = driver.wait(30000)
    assert(result == code, "exit " .. tostring(result) .. ", expected " .. code)
end

-- Wait for the program to end and for the copy it has started in its place.
--@param root string Directory containing yaca.exe.
--@return integer Main window of the new instance.
--@effect Makes the new process the test child.
--@error Raises when the first instance fails or no new one opens a window within half a minute.
function M.follow(root)
    M.exit(0)
    local start = native.now_ms()
    while not driver.follow(util.join(root, "yaca.exe")) do
        assert((native.now_ms() - start) & 0xffffffff < 30000, "the program did not start again")
        driver.wait(50)
    end
    return M.control()
end

-- Poll a child state instead of relying on the speed of the host display driver.
--@param predicate function Returns a truthy value on completion.
--@param description string Failure message on timeout.
--@param timeout integer|nil Explicit deadline in milliseconds for deliberately slow fixtures.
--@return any Predicate result on success.
--@effect Polls in short intervals with a default deadline of 25 seconds.
--@error Raises if the test child exits or the condition remains unmet.
function M.until_ready(predicate, description, timeout)
    local start = native.now_ms()
    repeat
        local value = predicate()
        if value then return value end
        local status = driver.wait(35)
        assert(not status, "test child exited " .. tostring(status) .. ": " .. description)
    until (native.now_ms() - start) & 0xffffffff > (timeout or 25000)
    -- Name the windows that are open now. A dialog in front of the page is the usual reason.
    local open = {}
    for _, class in ipairs({ "YacaWindow", "#32770", "#32768" }) do
        for index = 1, 4 do
            local ok, window = pcall(M.find, 0, class, nil, index)
            if not ok or not window then break end
            local words = {}
            for _, child in ipairs(select(2, pcall(driver.op, window, "children")) or {}) do
                local known, kind = pcall(driver.op, child, "class")
                local shown, text = pcall(driver.op, child, "text")
                if class == "#32770" and known and shown and kind == "Static" and text ~= "" then words[#words + 1] = text:sub(1, 200) end
            end
            local named, title = pcall(driver.op, window, "text")
            local usable, enabled = pcall(driver.op, window, "enabled")
            open[#open + 1] = class .. " \"" .. (named and title or "?") .. "\"" .. (usable and enabled ~= 1 and " disabled" or "") .. (#words > 0 and ": " .. table.concat(words, " ") or "")
        end
    end
    error("timeout: " .. description .. (#open > 0 and "\nopen windows: " .. table.concat(open, "; ") or ""))
end

-- Resolve a visible child or document in the private fixture.
--@param parent integer|nil Native parent, or nil for top level.
--@param class string|nil Native class, default YacaWindow.
--@param title string|nil Exact caption.
--@param index integer|nil One-based occurrence.
--@return integer Owned window handle.
--@error Raises on missing or hidden controls.
function M.control(parent, class, title, index)
    -- Find only a visible subtree of the child launched by this test.
    --@param none Uses the requested control identity.
    --@return integer|nil Control handle, if created.
    local function lookup() return driver.find(parent or 0, class or "YacaWindow", title, index) end
    return M.until_ready(lookup, (class or "window") .. " " .. (title or "") .. " #" .. (index or 1))
end

-- Locate either supported RichEdit class after the child finishes a redraw transaction.
--@param page integer Fixture-owned document.
--@return integer Handle of the visible control.
--@error Raises if neither implementation becomes visible before timeout.
function M.rich(page)
    -- Retry both alternatives because the preferred class may be temporarily hidden while painting.
    --@param none Captures the parent being inspected.
    --@return integer|nil Visible native view, or nil while loading.
    return M.until_ready(function()
        return driver.find(page, "RICHEDIT50W") or driver.find(page, "RichEdit20W")
    end, "rich view")
end

-- Click a specific enabled control without using the system cursor.
--@param parent integer Owning dialog or tab.
--@param caption string Accessible button caption.
--@param index integer|nil Optional match number.
--@return integer Clicked button handle.
--@effect Posts a button action and lets its controller handle the event.
--@error Raises if the action cannot be activated.
function M.click(parent, caption, index)
    local id = M.control(parent, "Button", caption, index)
    -- Let the active controller finish validation before clicking.
    --@param none Captures the requested handle.
    --@return boolean True when the action is enabled.
    M.until_ready(function() return driver.op(id, "enabled") == 1 end, caption)
    assert(driver.op(id, "click") == 1)
    driver.wait(145)
    return id
end

-- Locate the filename edit nested in the standard Windows common dialog combo.
--@param parent integer Window belonging to the disposable application.
--@return integer|nil Editable child or nil before the dialog has initialized.
local function filename(parent)
    for _, child in ipairs(driver.op(parent, "children")) do
        if driver.op(child, "class") == "ComboBox" then
            local input = M.find(child, "Edit")
            if input then return input end
        end
        local edit = filename(child)
        if edit then return edit end
    end
end

-- Fill one standard Windows file dialog with a generated path.
--@param title string Expected picker title.
--@param file string|nil Fixture-owned file, or nil to cancel.
--@return nil No return value.
--@effect Completes the file picker, including the standard missing-folder prompt.
--@error Rejects a missing or disabled filename edit.
function M.browse(title, file)
    local picker = M.control(nil, "#32770", title)
    M.wait(320)
    -- Server 2008 can remember the first disposable directory after the fixture has removed it.
    local missing = M.find(0, "#32770", "位置不可用") or M.find(0, "#32770", "Location is not available")
    if missing and driver.op(picker, "enabled") == 0 then
        driver.op(missing, "menu", 1)
        -- Wait for the file picker to regain control after the missing-directory notice.
        --@param none Uses the fixture-owned common dialog.
        --@return boolean True after Windows accepts filename input again.
        M.until_ready(function() return driver.op(picker, "enabled") == 1 end, "file picker enabled")
    end
    if not file then
        assert(driver.op(picker, "menu", 2) == 1)
        -- Wait for Windows to dismiss the modal picker before posting another command to its owner.
        --@param none Observes the child process and the exact picker that received Cancel.
        --@return boolean True after the original picker leaves the visible window list.
        M.until_ready(function() return not M.find(0, "#32770", title) end, "dismiss " .. title)
        return
    end
    local path = assert(filename(picker) or M.find(picker, "Edit"), "missing filename edit")
    driver.op(path, "text", file)
    driver.op(picker, "menu", 1)
end

-- Invoke a shared application command and optionally wait for a named page.
--@param main integer Main frame.
--@param id integer Registered menu command.
--@param title string|nil Optional expected caption.
--@return integer|nil Page handle for a named command.
--@effect Posts one menu command to the test-owned frame.
--@error Raises when a requested page does not open.
function M.menu(main, id, title)
    assert(driver.op(main, "menu", id) == 1)
    driver.wait(110)
    if title then return M.control(main, "YacaWindow", title) end
end

-- Close a tab and verify its host has actually retired.
--@param main integer Application frame.
--@param page integer Document or embedded page expected to disappear.
--@return nil No return value.
--@effect Posts the Ctrl+W action.
--@error Raises if the controller keeps the document open.
function M.close(main, page)
    M.menu(main, 1006)
    -- Wait for the original document to be removed, not merely hidden.
    --@param none Uses the original page handle.
    --@return boolean True after destruction.
    M.until_ready(function() return not driver.op(page, "exists") end, "document retirement")
end

-- Read a visible transcript from either supported RichEdit implementation.
--@param parent integer Frame or owned side question.
--@param marker string Literal expected text.
--@return string Visible answer including the marker.
--@error Raises on timeout or if the private program exits.
function M.expect(parent, marker)
    -- Check both XP-era and newer RichEdit classes.
    --@param none Captures the test parent.
    --@return string|nil Matching transcript if present.
    local function read()
        local rich = driver.find(parent, "RICHEDIT50W") or driver.find(parent, "RichEdit20W")
        local text = rich and driver.op(rich, "text")
        if text and text:find(marker, 1, true) then return text end
    end
    return M.until_ready(read, marker)
end

-- Wait for a complete foreground turn before checking its XML, resuming it or closing its frame.
--@param parent integer Main window containing the selected chat, with no side window.
--@param marker string Required reply fragment or error, which may arrive before the save finishes.
--@return string Transcript including the requested fragment.
--@effect Polls only the private frame, without advancing a pending approval.
--@error Fails on an absent marker, an unfinished task or unexpected application exit.
function M.finished(parent, marker)
    local text = M.expect(parent, marker)
    -- The Stop button stays visible through the last checkpoint, including XML failure handling.
    --@param none Uses the main window of the isolated application.
    --@return boolean True after the active task has returned to idle.
    M.until_ready(function()
        return not driver.find(parent, "Button", "Stop") and not driver.find(parent, "Button", "停止")
    end, "turn completion after " .. marker)
    return text
end

-- Read what the user said from a request, where the reminder of the working style follows it.
--@param text string Text of a message in a request.
--@return string Text without the reminder.
--@error Raises when the reminder is missing.
function M.said(text)
    return assert(text:match("^(.-)\n\n%[yaca, not the user: working style [^\n]*%]$"), text)
end

-- Receive one test-only JSON request, without involving a real service.
--@param none Uses the fixture listener.
--@return integer Peer id.
--@return table Parsed request.
--@error Raises on timeout or malformed input.
function M.request()
    local peer, header, body = driver.request(15000)
    assert(peer and header:find("POST ", 1, true), "expected a local model POST")
    return peer, assert(json.decode(body))
end

-- Produce a streamed reply or an incrementally fragmented tool batch in either protocol.
--@param protocol string openai or anthropic.
--@param text string|nil Reply text, nil for a tool call.
--@param calls table|nil Array of name, argument object and optional id.
--@param partial boolean|nil Omit terminal events.
--@return string UTF-8 SSE data.
function M.stream(protocol, text, calls, partial)
    local events = {}
    -- Append one complete SSE frame to the script.
    --@param value table Wire event.
    --@return nil No return value.
    --@effect Retains the event in the pending stream.
    local function emit(value) events[#events + 1] = "data: " .. json.encode(value) .. "\n\n" end
    local openai = protocol == "openai"
    if text then
        if openai then emit({ choices = { { delta = { content = text } } } })
        else emit({ type = "content_block_delta", index = 0, delta = { type = "text_delta", text = text } }) end
    end
    for i, call in ipairs(calls or {}) do
        local name, args, id = call[1], json.encode(call[2]), call[3] or "call_" .. call[1]
        if not openai then
            emit({ type = "content_block_start", index = i - 1,
                content_block = { type = "tool_use", id = id, name = name, input = json.object() } })
        end
        for n, bytes in ipairs({ args:sub(1, 5), args:sub(6) }) do
            if openai then
                local piece = { index = i - 1, id = n == 1 and id or nil,
                    ["function"] = { name = n == 1 and name or nil, arguments = bytes } }
                emit({ choices = { { delta = { tool_calls = { piece } } } } })
            else emit({ type = "content_block_delta", index = i - 1, delta = { type = "input_json_delta", partial_json = bytes } }) end
        end
        if not openai then emit({ type = "content_block_stop", index = i - 1 }) end
    end
    if not partial then
        if openai then
            emit({ choices = { { delta = json.object(), finish_reason = calls and "tool_calls" or "stop" } } })
            events[#events + 1] = "data: [DONE]\n\n"
        else
            emit({ type = "message_delta", delta = { stop_reason = calls and "tool_use" or "end_turn" } })
            emit({ type = "message_stop" })
        end
    end
    return table.concat(events)
end

-- Serve a complete reply or hold the final bytes for a concurrent request.
--@param peer integer Loopback connection id.
--@param body string First response fragment.
--@param status integer|nil HTTP status code.
--@param tail string|nil Bytes reserved for later delivery.
--@return nil No return value.
--@effect Sends a fixed response with accurate Content-Length and optional retry delay.
--@error Raises if the private program has dropped the connection.
function M.answer(peer, body, status, tail)
    local head = "HTTP/1.1 " .. (status or 200) .. " Fixture\r\nContent-Type: text/event-stream\r\nContent-Length: "
        .. (#body + #(tail or "")) .. "\r\nConnection: close\r\n"
    if status == 503 then head = head .. "Retry-After: 1\r\n" end
    assert(driver.respond(peer, head .. "\r\n" .. body, tail ~= nil))
end

-- Create a real Context XML in the synthetic workspace using the product serializer.
--@param data string Fixture installation data directory.
--@param root string Desired workspace.
--@param title string Chat title and single initial user message.
--@return table Persisted test session.
--@effect Writes an XML generation with no credentials.
--@error Raises if the fixture cannot be saved.
function M.session(data, root, title)
    local session = sessions.new(root)
    session.title = title
    session.messages = { { role = "user", content = title } }
    assert(sessions.save(data, session))
    return session
end

-- Count the chapters the guide must list: the numbered chapters of the bundled manual plus the handbook topics.
--@param language string "zh" for the Chinese manual, anything else for the English one.
--@return integer Selectable topics, excluding the two group headings.
--@error Raises when the manual cannot be read from the repository root.
function M.guide_topics(language)
    local file = assert(io.open(language == "zh" and "README-zh.rst" or "README.rst", "rb"))
    local text = file:read("a"):gsub("\r\n", "\n")
    file:close()
    local count, previous = 0, nil
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        if previous and previous:match("^%d+%. ") and line:match("^%-%-+$") then count = count + 1 end
        previous = line
    end
    return count + #require("yaca.ui.handbook").ORDER
end

return M
