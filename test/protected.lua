--[[
Author: WaterRun
Date: 2026-12-13
File: protected.lua
Description: Real Win32 model protection tests. A private fixture uses fake credentials with a synthetic server and checks cancellation, wrong passwords and resuming exactly once.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local config = require("yaca.config")
local secret = require("yaca.secret")
local wire, op = f.wire, f.op

-- Protect, restart and unlock one custom loopback profile. No user password or account is read.
--@param root string Disposable program and workspace.
--@param data string Temporary configuration.
--@return nil No return value.
--@effect Creates one temporary encrypted connection and sends one authenticated request to localhost.
--@error Raises if plaintext is persisted, if invalid credentials cause a request or if the draft is lost.
f.case("Windows key defaults, password hint, cancel, retry and single delivery", function(root, data)
    local port = wire.listen()
    f.configure(data)
    f.start(root, root)
    local main = f.control()
    f.click(f.menu(main, 1209, "Model connections"), "Add")
    local picker = f.control(main, nil, "Add model")
    f.click(picker, "Custom")
    local page = f.control(main, nil, "Model and connection")
    local storage = f.control(page, "ComboBox", nil, 2)
    assert(op(storage, "index") == 1)
    assert(op(storage, "choices") == (secret.windows_available() and 3 or 2))
    op(storage, "choose", op(storage, "choices"))
    local warning = f.control(nil, "#32770", "Key storage")
    f.control(warning, "Static", "Write this key to config.ini in plain text? Anyone with access to the file can use the key.")
    op(warning, "menu", 7)
    -- Declining plaintext must restore the first protected option before any key is entered.
    --@param none Uses the private editor and its confirmation.
    --@return boolean True when the dialog is gone and the protected default has been restored.
    f.until_ready(function() return not op(warning, "exists") and op(storage, "index") == 1 end, "decline plaintext")
    op(storage, "choose", secret.windows_available() and 2 or 1)
    f.wait(150)
    op(f.control(page, "Edit"), "text", "http://127.0.0.1:" .. port .. "/v1/chat/completions")
    op(f.control(page, "Edit", nil, 2), "text", "unit-model")
    local api_key, password = "fixture-credential-not-a-real-key", "synthetic test password"
    op(f.control(page, "Edit", nil, 3), "text", api_key)
    f.wait(550)
    assert(not native.fs_read(data .. "\\config.ini"):find(api_key, 1, true))
    local first, confirm, reminder = f.control(page, "Edit", nil, 8), f.control(page, "Edit", nil, 9), f.control(page, "Edit", nil, 10)
    assert(op(first, "masked") ~= 0 and op(confirm, "masked") ~= 0)
    f.click(page, "Show password")
    assert(op(first, "masked") == 0 and op(confirm, "masked") ~= 0)
    f.click(page, "Hide password")
    assert(op(first, "masked") ~= 0)
    for _, bad in ipairs({ "", "中文", string.rep("a", 37) }) do
        op(first, "text", bad)
        op(confirm, "text", bad)
        f.click(page, "Save")
        f.control(page, "Static", "Enter a password of 3 to 36 characters.")
        assert(not native.fs_read(data .. "\\config.ini"):find("pw1:", 1, true))
    end
    op(first, "text", password)
    op(confirm, "text", password)
    for _, forbidden in ipairs({ password, api_key }) do
        op(reminder, "text", "avoid " .. forbidden)
        f.click(page, "Save")
        f.control(page, "Static", "Remove the password or key from the hint.")
        assert(not native.fs_read(data .. "\\config.ini"):find(forbidden, 1, true))
    end
    op(reminder, "text", "fixture note")
    f.click(page, "Save")
    -- Wait for authenticated encryption and the subsequent INI write to finish.
    --@param none Uses only the synthetic installation.
    --@return boolean True when the encrypted record is present.
    f.until_ready(function() return native.fs_read(data .. "\\config.ini"):find("pw1:", 1, true) ~= nil end, "seal password")
    local settings = assert(config.load(data))
    assert(settings.api_key == "" and settings.key_hint == "fixture note" and secret.mode(settings) == "password")
    assert(not settings.source:find(api_key, 1, true) and not settings.source:find(password, 1, true))
    op(main, "close")
    f.exit(0)
    f.start(root, root)
    main = f.control()
    local editor = f.control(main, "Edit")
    local message = "Private test message"
    op(editor, "text", message)
    f.click(main, "Send")
    local box = f.control(nil, nil, "Unlock key")
    f.control(box, "Static", "Hint  fixture note")
    f.click(box, "Cancel")
    assert(not wire.request(200) and op(editor, "text") == message)
    f.click(main, "Send")
    box = f.control(nil, nil, "Unlock key")
    local input = f.control(box, "Edit")
    op(input, "text", "invalid")
    f.click(box, "OK")
    f.control(box, "Static", "Incorrect password or modified key. Try again.")
    -- The failed request must re-enable input without releasing any network action.
    --@param none Uses the password editor.
    --@return boolean True when another attempt is possible.
    f.until_ready(function() return op(input, "enabled") == 1 end, "password retry")
    assert(not wire.request(200) and op(editor, "text") == message)
    op(input, "text", password)
    f.click(box, "OK")
    local peer, header, bytes = wire.request(20000)
    assert(peer, "missing loopback request after valid retry")
    assert(header:find("Bearer " .. api_key, 1, true), "protected credential was not applied")
    assert(bytes:find(message, 1, true), "draft was not resumed")
    f.answer(peer, f.stream("openai", "KEY_ACCEPTED"))
    f.expect(main, "KEY_ACCEPTED")
    assert(not wire.request(200))
    assert(op(editor, "text") == "")
    op(main, "close")
    f.exit(0)
    for _, item in ipairs(native.fs_list(data .. "\\LOG")) do
        local log = assert(native.fs_read(data .. "\\LOG\\" .. item.name))
        assert(not log:find(message, 1, true) and not log:find(password, 1, true) and not log:find(api_key, 1, true))
    end
end)

if secret.windows_available() then
    -- Exercise the default in a real user session without selecting a storage method.
    --@param root string Disposable executable folder.
    --@param data string Temporary settings and log folder.
    --@return nil No return value.
    --@effect Saves a synthetic Windows-protected key, restarts the program and sends one local request.
    --@error Rejects plaintext, a password prompt or a missing or duplicate local request after restart.
    f.case("Default Windows protection after restart", function(root, data)
        local port = wire.listen()
        f.configure(data)
        f.start(root, root)
        local main = f.control()
        f.click(f.menu(main, 1209, "Model connections"), "Add")
        local picker = f.control(main, nil, "Add model")
        f.click(picker, "Custom")
        local page = f.control(main, nil, "Model and connection")
        local key = "windows-synthetic-credential"
        op(f.control(page, "Edit"), "text", "http://127.0.0.1:" .. port .. "/v1/chat/completions")
        op(f.control(page, "Edit", nil, 2), "text", "unit-model")
        op(f.control(page, "Edit", nil, 3), "text", key)
        f.wait(360)
        assert(not native.fs_read(data .. "\\config.ini"):find("win1:", 1, true))
        f.click(page, "Save")
        -- Wait for the application's deferred write before the simulated restart.
        --@param none Captures only the fixture installation.
        --@return boolean True when the default Windows envelope has been committed.
        f.until_ready(function() return native.fs_read(data .. "\\config.ini"):find("win1:", 1, true) ~= nil end, "default protection")
        local settings = assert(config.load(data))
        assert(settings.api_key == "" and not settings.source:find(key, 1, true))
        op(main, "close")
        f.exit(0)
        f.start(root, root)
        main = f.control()
        op(f.control(main, "Edit"), "text", "Local test")
        f.click(main, "Send")
        local peer, header = wire.request(15000)
        assert(peer and header:find("Bearer " .. key, 1, true))
        f.answer(peer, f.stream("openai", "LOCAL_ACCEPTED"))
        f.expect(main, "LOCAL_ACCEPTED")
        assert(not wire.request(200))
        op(main, "close")
        f.exit(0)
    end)
end
