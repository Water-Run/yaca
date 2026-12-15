--[[
Author: WaterRun
Date: 2026-12-15
File: window.lua
Description: Exercise one private copy at a time, including startup recovery, native documents, live property pages, asynchronous workspaces, independent tasks, shortcuts and side questions.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local json = require("yaca.json")
local op, click, menu, wait = f.op, f.click, f.menu, f.wait
local check = f.until_ready

-- Resolve one visible document or Windows message box.
--@param title string|nil Exact title, nil for the current frame.
--@param box boolean|nil True for the system confirmation class.
--@return integer Handle in the private test process.
--@error Raises on a missing page.
local function page(title, box) return f.control(nil, box and "#32770" or "YacaWindow", title) end

-- Resolve a numbered field within one visible test page.
--@param owner integer Parent handle.
--@param index integer|nil One-based control number.
--@param class string|nil Native class, default Edit.
--@return integer Private control handle.
--@error Raises on timeout.
local function field(owner, index, class) return f.control(owner, class or "Edit", nil, index) end

-- Require a named button.
--@param owner integer Active form.
--@param name string Accessible action name.
--@return integer Matched control.
--@error Raises when the requested button is absent.
local function button(owner, name) return f.control(owner, "Button", name) end

-- Wait for a modeless document activation, without relying on a fixed desktop drawing speed.
--@param main integer Main frame.
--@param title string Expected caption.
--@return nil No return value.
--@error Raises if a previous action failed to switch the active tab.
local function active(main, title)
    -- Match only the beginning of this frame's current caption.
    --@param none Uses the expected title and main window.
    --@return boolean True when the expected document is active.
    check(function() return op(main, "text"):sub(1, #title) == title end, title)
end

-- Post a user response to the expected message box.
--@param title string|nil Expected title.
--@param answer integer Windows command id for the chosen response.
--@return nil No return value.
--@effect Answers only a fixture-owned dialog.
--@error Raises if the prompt does not dismiss.
local function answer(title, answer)
    local dialog = page(title, true)
    op(dialog, "menu", answer)
    -- Wait for the dialog itself to close before sending more input.
    --@param none Uses the owned message box.
    --@return boolean True when the box is retired.
    check(function() return not op(dialog, "exists") end, "dismiss message")
end

-- Test incompatible storage, explicit archival, ephemeral SSH secrets and process-level elevation.
--@param root string Temporary installation.
--@param data string Temporary preferences.
--@return nil No return value.
--@effect Cancels the first recovery, accepts the second and declines actual elevation.
--@error Raises on lost data, an exposed credential, a stale context or an unexpected prompt.
f.case("Recovery, SSH settings, reopening and administrator menu", function(root, data)
    f.configure(data)
    local ini = data .. "\\config.ini"
    local original = "; preserve this text\r\n" .. native.fs_read(ini)
    assert(native.fs_write(ini, original))
    assert(native.fs_mkdir(data .. "\\sessions"))
    assert(native.fs_write(data .. "\\sessions\\former.dat", "unrelated file"))
    f.start(root, root)
    op(page(nil, true), "menu", 7)
    f.exit(1)
    assert(#native.fs_list(data) == 2 and native.fs_read(ini) == original)
    f.start(root, root)
    answer(nil, 6)
    local main = page()
    local copies = assert(native.fs_list(data .. "\\Archive"))
    assert(#copies == 1 and native.fs_read(data .. "\\Archive\\" .. copies[1].name .. "\\sessions\\former.dat") == "unrelated file")
    local ssh = menu(main, 1210, "Remote connections")
    click(ssh, "Save")
    assert(op(field(ssh, 1), "focus") == 1, "missing alias not focused")
    op(field(ssh, 1), "text", "fixture")
    click(ssh, "Save")
    assert(op(field(ssh, 2), "focus") == 1, "missing host not focused")
    for _, row in ipairs({ { 1, "fixture" }, { 2, "127.0.0.1" }, { 4, "test-user" },
        { 5, "SHA256:" .. string.rep("A", 43) }, { 7, "TEST-ONLY-SECRET" } }) do
        op(field(ssh, row[1]), "text", row[2])
        wait(55)
    end
    op(field(ssh, 8), "text", "Test note")
    op(field(ssh, 9), "text", "First line\r\nSecond line")
    wait(420)
    assert(#config.load(data).remotes == 0)
    click(ssh, "Save")
    click(ssh, "Add")
    op(field(ssh, 1, "ComboBox"), "choose", 2)
    wait(150)
    op(field(ssh, 1), "text", "desk")
    op(field(ssh, 2), "text", "127.0.0.1:3389")
    click(ssh, "Save")
    assert(op(field(ssh, 2), "focus") == 1 and #config.load(data).remotes == 1)
    op(field(ssh, 2), "text", "localhost")
    click(ssh, "Save")
    -- Both profile edits use a deferred write and may take longer on a busy Server 2008 session.
    --@param none Reads the fixture directory.
    --@return table|nil Complete two-row snapshot when committed.
    local saved = check(function()
        local snapshot = config.load(data)
        if snapshot and #snapshot.remotes == 2 then return snapshot end
    end, "both remote profiles written")
    assert(#saved.remotes == 2 and saved.remotes[1].note == "Test note")
    assert(saved.remotes[1].prompt == "First line\nSecond line" and saved.remotes[2].prompt == "")
    assert(saved.remotes[2].port == 3389 and saved.remotes[2].kind == "rdp")
    assert(not saved.source:find("TEST-ONLY", 1, true))
    f.close(main, ssh)
    local bytes = assert(native.fs_read(ini))
    assert(bytes:find("; preserve this text", 1, true) and bytes:find("Alias = fixture") and not bytes:find("TEST-ONLY", 1, true))
    op(main, "close")
    f.exit(0)
    local chat = f.session(data, root, "Reopen")
    local _, stem = sessions.location(chat.id)
    f.start(root, "--reopen", root, stem)
    main = page()
    active(main, "Reopen")
    menu(main, 1029)
    answer("Restart application", 7)
    active(main, "Reopen")
    local state = op(main, "menu_state", 1016)
    assert(state ~= -1)
    if state & 3 == 0 then
        menu(main, 1016)
        answer("Restart as administrator", 7)
        active(main, "Reopen")
    else print("Already elevated, menu disabled") end
    op(main, "close")
    f.exit(0)
end)

-- A newly created, empty folder must appear without reopening the application.
--@param root string Disposable working directory.
--@param data string Private settings and catalog.
--@return nil No return value.
--@effect Creates one folder after an explicit click in the test workspace only.
--@error Raises if cancellation creates the folder or either workspace tree is stale.
f.case("Create and use an empty workspace", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = page()
    local dock = f.control(main, nil, "Navigation")
    local target = root .. "\\New work"
    for attempt = 1, 2 do
        local catalog = menu(main, 1003, "Workspaces")
        click(catalog, "Add workspace")
        local picker = page("Add workspace")
        local address = field(picker)
        op(address, "text", target)
        op(address, "key", 13)
        local create = button(picker, "Create and use")
        assert(not native.fs_stat(target))
        assert(op(attempt == 1 and button(picker, "Cancel") or create, "point", 1) == 1)
        if attempt == 1 then
            active(main, "Workspaces")
            assert(not native.fs_stat(target))
        end
    end
    active(main, "New chat")
    assert(native.fs_stat(target))
    assert(op(field(dock, 1, "SysTreeView32"), "trees") >= 1)
    local catalog = menu(main, 1003, "Workspaces")
    assert(op(field(catalog, 1, "SysTreeView32"), "trees") >= 1)
    op(main, "close")
    f.exit(0)
end)

-- Verify a context-only tree and destructive confirmation against synthetic data.
--@param root string Disposable working directory.
--@param data string Data under the fixture.
--@return nil No return value.
--@effect Adds and removes only a test workspace, keeping its original business file.
--@error Raises if the root lists drives, freezes, or removes project files.
f.case("Workspace registration, catalog, cancellation and removal", function(root, data)
    f.configure(data)
    local target = root .. "\\example"
    assert(native.fs_mkdir(target))
    local proof = target .. "\\original.txt"
    assert(native.fs_write(proof, "untouched"))
    f.start(root, root)
    local main = page()
    local catalog = menu(main, 1003, "Workspaces")
    assert(op(field(catalog, 1, "SysTreeView32"), "trees") == 0)
    click(catalog, "Add workspace")
    local picker = page("Add workspace")
    local address = field(picker)
    -- Wait for initial selection before entering the pair of replacement addresses.
    --@param none Uses the picker address.
    --@return boolean True once the first scan has initialized the path.
    check(function() return op(address, "text") ~= "" end, "initial location")
    op(address, "text", root .. "\\missing")
    op(address, "key", 13)
    button(picker, "Create and use")
    assert(not native.fs_stat(root .. "\\missing"), "typing must not create a directory")
    op(address, "text", '"' .. target .. '"')
    -- Confirm that a previous failed location cannot replace the selected folder.
    --@param none Uses visible path and eligibility.
    --@return boolean True once this specific scan is ready.
    check(function() return op(button(picker, "Add and use"), "enabled") == 1 end, "direct path entry")
    op(address, "key", 13)
    active(main, "New chat")
    local item = f.session(data, target, "Synthetic")
    op(main, "close")
    f.exit(0)
    local new_path = root .. "\\renamed"
    assert(native.fs_rename(target, new_path))
    proof = new_path .. "\\original.txt"
    f.start(root, root)
    main = page()
    catalog = menu(main, 1003, "Workspaces")
    assert(op(field(catalog, 1, "SysTreeView32"), "trees") >= 1)
    click(catalog, "Relocate")
    picker = page("Relocate")
    address = field(picker)
    -- Wait until the folder browser has installed its initial location before replacing it.
    --@param none Uses the relocation editor.
    --@return boolean True when its initial address is available.
    check(function() return op(address, "text") ~= "" end, "relocation address")
    op(address, "text", new_path)
    click(picker, "Go")
    click(picker, "Use this folder")
    answer("Relocate", 6)
    active(main, "Workspaces")
    assert(not sessions.load(data, item.id))
    item = assert(sessions.list(data)[1])
    assert(item.workspace:lower() == new_path:lower())
    click(catalog, "Remove workspace")
    f.control(page("Remove workspace", true), "Button")
    answer("Remove workspace", 7)
    assert(sessions.load(data, item.id))
    click(catalog, "Remove workspace")
    answer("Remove workspace", 6)
    -- Wait for the mirror transaction and catalog refresh to end.
    --@param none Uses the one synthetic record in this fixture.
    --@return boolean True when the confirmed record has disappeared.
    check(function() return #sessions.list(data) == 0 end, "remove Context")
    assert(native.fs_read(proof) == "untouched")
    op(main, "close")
    f.exit(0)
end)

-- Verify preset isolation, immediate changes, permission ordering and restoration after minimize.
--@param root string Private installation.
--@param data string Data folder.
--@return nil No return value.
--@effect Uses two inactive loopback records, never submitting a model request.
--@error Raises for any unexpected edit loss, secret transfer, stuck tray or misassigned field.
f.case("Provider menu, twelve live categories, time, drafts and tray", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = page()
    local editor = field(main)
    click(main, "Explore this workspace")
    local draft = op(editor, "text")
    assert(draft:find("Inspect this workspace", 1, true))
    click(main, "Send")
    answer("Model required", 2)
    assert(op(editor, "text") == draft)
    click(main, "Send")
    answer("Model required", 1)
    local landing = page("Model connections")
    assert(not f.find(main, "Button", "DeepSeek"))
    click(landing, "Add")
    local pick = page("Add model")
    assert(not f.find(pick, "Static", "Use Windows protection on this PC or password encryption for a USB drive."))
    for _, name in ipairs({ "DeepSeek", "MiMo", "GPT", "Claude", "Gemini", "Grok", "MiniMax", "GLM", "Qwen", "Kimi",
        "Poe", "Alibaba Cloud Bailian", "Custom" }) do
        button(pick, name)
    end
    click(pick, "DeepSeek")
    local edit = page("Model and connection")
    assert(op(field(edit, 1, "ComboBox"), "choices") >= 3)
    assert(op(field(edit), "masked") ~= 0, "preset exposed address or unmasked key")
    assert(not f.find(edit, "Button", "Claude"))
    assert(not f.find(edit, "Static", "Endpoint"))
    click(edit, "Choose a service")
    click(page("Add model"), "Model connections")
    click(page("Model connections"), "Add")
    click(page("Add model"), "Custom")
    edit = page("Model and connection")
    local fields = {}
    for i = 1, 7 do fields[i] = field(edit, i) end
    op(fields[1], "text", "http://127.0.0.1:1/v1/chat/completions")
    op(fields[2], "text", "fixture")
    op(fields[3], "text", "temporary")
    click(edit, "Show API key")
    assert(op(fields[3], "masked") == 0)
    menu(main, 1301, "About")
    op(main, "menu", 1006)
    assert(page("Model and connection") == edit)
    assert(op(fields[3], "masked") ~= 0, "visible key after a tab switch")
    click(edit, "Show API key")
    assert(op(fields[3], "text") == "temporary", "draft disappeared after a tab switch")
    click(edit, "Hide API key")
    op(fields[4], "text", "1024")
    wait(450)
    assert(config.load(data).context_window ~= 1024)
    op(fields[4], "text", "8192")
    op(fields[3], "text", "")
    click(edit, "Save")
    local stored = page("Model connections")
    click(stored, "Edit")
    local reopened = page("Model and connection")
    assert(not f.find(reopened, "Button", "Choose a service"))
    click(reopened, "Model connections")
    page("Model connections")
    local settings = page("Settings")
    local general = menu(main, 1206, "General")
    assert(page("Settings") == settings)
    button(general, "Windows language")
    button(general, "简体中文")
    button(general, "English")
    local count = f.control(general, "Edit", "12")
    op(count, "text", "101")
    f.control(general, "Static", "Choose 1 to 100 recent chats.")
    assert(config.load(data).recent_limit == 12)
    click(general, "Reset Recent chats to 12")
    assert(op(count, "text") == "12")
    op(count, "key", 38)
    wait(250)
    assert(op(count, "text") == "13", "up arrow " .. op(count, "text"))
    op(count, "key", 40)
    wait(250)
    assert(op(count, "text") == "12")
    op(count, "text", "7")
    click(general, "12-hour clock (AM / PM)")
    assert(op(button(general, "24-hour clock"), "checked") == 0)
    assert(op(button(general, "English"), "checked") == 1)
    click(general, "Read only")
    assert(op(button(general, "Control"), "checked") == 0)
    assert(op(button(general, "12-hour clock (AM / PM)"), "checked") == 1)
    op(field(general, 1, "ComboBox"), "choose", 3)
    click(general, "Show yaca in the notification area")
    click(general, "Minimize to the notification area")
    local book = field(settings, 1, "SysTabControl32")
    assert(op(book, "categories") == 12)
    op(book, "property", 5)
    local appearance = page("Appearance")
    local effects = button(appearance, "Enable animations")
    assert(op(effects, "checked") == 0)
    assert(not f.find(appearance, "Button", "Animate the mascot"))
    assert(not f.find(appearance, "Button", "Compact layout"))
    click(appearance, "Enable animations")
    -- Wait for the checkbox event and atomic settings commit before sending another click.
    --@param none Captures the private data directory.
    --@return boolean Whether the stored animation choice is enabled.
    check(function() return config.load(data, true).animate end, "enable animation")
    click(appearance, "Enable animations")
    -- Read without filling defaults while the application is saving.
    --@param none Captures the private data directory.
    --@return boolean Whether the stored animation choice is disabled.
    check(function() return not config.load(data, true).animate end, "disable animation")
    click(appearance, "Enable animations")
    local slider = field(appearance, 1, "msctls_trackbar32")
    op(slider, "slider", 119)
    f.control(appearance, "Static", "119%")
    -- Wait for the actual delayed trackbar commit before testing reset.
    --@param none Captures the private data directory.
    --@return boolean True when the preview and persisted zoom agree.
    check(function() return config.load(data).text_scale == 119 end, "persist text zoom")
    op(field(appearance, 1, "msctls_trackbar32"), "double")
    -- Double-click must reach the saved settings, even when the desktop timer is delayed.
    --@param none Captures the fixture preferences.
    --@return boolean True after the reset.
    check(function() return config.load(data).text_scale == 100 end, "reset text zoom")
    local axis = button(appearance, "Light interval")
    assert(op(axis, "enabled") == 0)
    click(appearance, "Time")
    wait(150)
    assert(op(axis, "enabled") == 1)
    op(axis, "key", 39)
    -- Wait for the time-range debounce, not merely its label.
    --@param none Captures the fixture preferences.
    --@return boolean True after a keyboard step was persisted.
    check(function() return config.load(data).light_start == "07:16" end, "persist time step")
    op(axis, "double")
    -- Wait until the default interval is durable before changing the theme.
    --@param none Captures the fixture preferences.
    --@return boolean True when the saved start matches the default.
    check(function() return config.load(data).light_start == "07:15" end, "restore time interval")
    click(appearance, "High contrast")
    click(appearance, "Prefer monospace for code")
    click(appearance, "Prefer monospace for code *")
    click(appearance, "Prefer monospace for code")
    for _, label in ipairs({ "Light", "Dark" }) do
        click(appearance, label)
        wait(150)
        assert(op(axis, "enabled") == 0)
    end
    op(book, "property", 7)
    local input = page("Input and sending")
    local actions = field(input, 1, "ListBox")
    assert(op(actions, "count") == 3)
    op(actions, "drag", 1, 3)
    wait(250)
    assert(op(actions, "selection") == 3, "unexpected drop row: " .. op(actions, "selection"))
    click(input, "Swap Enter and Shift+Enter")
    op(book, "property", 3)
    local modes = page("Permission modes")
    op(field(modes, 3, "ComboBox"), "choose", 2)
    -- A reviewed write is selectable independently of the built-in modes.
    --@param none Uses only the fixture settings.
    --@return boolean True after persistence.
    check(function() return config.load(data).user_rules.Write == "review" end, "custom review rule")
    assert(op(field(modes, 1, "ListBox"), "count") == 4)
    click(modes, "Move down")
    op(field(modes, 1, "ComboBox"), "choose", 2)
    op(field(modes), "text", "Keep these instructions when changing tabs")
    op(book, "property", 2)
    local connections = page("Model connections")
    click(connections, "Add")
    click(page("Add model"), "Custom")
    local second = page("Model and connection")
    assert(op(field(second, 3), "masked") ~= 0)
    op(field(second), "text", "http://127.0.0.1:2/v1/chat/completions")
    op(field(second, 2), "text", "second model")
    click(second, "Save")
    page("Model connections")
    local profiles = field(connections, 1, "ListBox")
    assert(op(profiles, "count") == 2)
    op(profiles, "row", 2)
    wait(130)
    local up = button(connections, "Move up")
    assert(op(up, "point", 1) == 1)
    -- Wait for the INI commit and the focus handoff on a slow profile volume.
    --@param none Captures the disabled move button and the ordered connection list.
    --@return boolean True only after the selected profile is first and the list owns keyboard focus.
    check(function()
        return op(up, "enabled") == 0 and op(profiles, "selection") == 1 and op(profiles, "focus") == 1
    end, "top connection lost keyboard focus")
    f.close(main, settings)
    active(main, "New chat")
    assert(op(editor, "text") == draft)
    local combo = field(main, 1, "ComboBox")
    assert(op(combo, "choices") == 3 and op(combo, "index") == 1)
    op(combo, "choose", 2)
    click(main, "Yolo")
    answer("Yolo", 7)
    click(main, "Readonly")
    local scope = menu(main, 1204, "Permissions")
    f.control(scope, "Static", "Blocked", 4)
    f.close(main, scope)
    op(main, "minimize")
    wait(450)
    assert(op(main, "minimized") == 1)
    assert(op(main, "visible") == 1)
    op(main, "restore")
    wait(300)
    op(main, "close")
    wait(400)
    assert(op(main, "minimized") == 1)
    local tray = op(main, "visible") == 0
    op(main, tray and "tray" or "restore")
    wait(400)
    assert(op(main, "visible") == 1 and op(editor, "text") == draft)
    print(tray and "Tray restore verified" or "Taskbar fallback verified")
    op(editor, "text", "")
    menu(main, 1301, "About")
    f.control(main, "Button", "GitHub repository")
    local updates = menu(main, 1303, "Check for updates")
    local option = "Check for updates at startup"
    assert(op(button(updates, option), "checked") == 0)
    click(updates, option)
    click(updates, option)
    f.close(main, updates)
    local guide = menu(main, 1302, "Getting started")
    assert(op(field(guide, 1, "ListBox"), "count") == 2 + f.guide_topics("en"))
    click(guide, "Keyboard shortcuts")
    page("Keyboard shortcuts")
    op(main, "menu", 1005)
    f.exit(0)
    local prefs = assert(config.load(data))
    assert(prefs.model == "second model" and prefs.alternatives[1].model == "fixture" and prefs.alternatives[1].context_window == 8192)
    assert(not prefs.source:find("temporary", 1, true))
    assert(prefs.prompt_style == "Codewhale")
    assert(prefs.control_mode == "readonly" and prefs.date_style == 3)
    assert(prefs.default_mode == "readonly", "default: " .. prefs.default_mode)
    assert(prefs.mode_order[1] == "readonly", "mode order: " .. table.concat(prefs.mode_order, ","))
    assert(prefs.reverse, "Enter inversion")
    assert(prefs.order[3] == "guide", "input order: " .. table.concat(prefs.order, ","))
    assert(prefs.tray and prefs.close_to_tray and prefs.high_contrast and not prefs.prefer_mono and prefs.clock12 and prefs.recent_limit == 7,
        ("tray=%s close=%s contrast=%s mono=%s clock12=%s recent=%s"):format(tostring(prefs.tray), tostring(prefs.close_to_tray),
        tostring(prefs.high_contrast), tostring(prefs.prefer_mono), tostring(prefs.clock12), tostring(prefs.recent_limit)))
    assert(prefs.theme == "dark" and prefs.light_start == "07:15" and prefs.light_end == "18:45")
    assert(prefs.user_prompt == "Keep these instructions when changing tabs")
end)
