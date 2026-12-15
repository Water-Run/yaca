--[[
Author: WaterRun
Date: 2026-12-15
File: rdp_view.lua
Description: Test manual and per-profile RDP sharing through the desktop, permission and model message pipeline with a synthetic presentation window and a loopback service.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local driver = require("yaca.test")
local sched = require("yaca.sched")
local config = require("yaca.config")
local fs = require("yaca.fsx")
local util = require("yaca.util")
local op = driver.op
local output = util.dirname(native.fs_exe_path())
assert(util.is_within(output, native.fs_full_path("build")) and util.basename(output):match("^display%-%x+$"))
local data = config.data_dir()
assert(not native.fs_stat(data) and fs.mkdirs(data), "fresh display fixture required")
driver.observe_self()
local lang = arg[1] == "en" and "en" or "zh"
local theme = arg[2] == "dark" and "dark" or "light"
local settings = assert(config.load(data))
local preferences = { language = lang, theme = theme, animate = false, automatic = false }
local protocol = arg[3] or "openai"
local first_arg = arg[1]
arg[1] = "build/out/yaca.exe"
local f = require("test.fixture")
arg[1] = first_arg
local remote = require("yaca.remote")
local profile = remote.blank("rdp")
profile.alias, profile.host = "lab", "127.0.0.1"
preferences.remotes, preferences.protocol = { profile }, protocol
preferences.model, preferences.variant, preferences.api_key = "test-images", "custom", "local-only"
preferences.endpoint = "http://127.0.0.1:" .. driver.listen() .. (protocol == "openai" and "/v1/chat/completions" or "/v1/messages")
assert(config.change(settings, preferences))
local ticket = driver.sample_desktop(true)
-- Substitute the local presentation fixture for the Windows launcher only.
--@param host string|nil Expected loopback host, or nil for the capability check.
--@param port integer|nil Expected saved port.
--@return boolean True for the synthetic client.
--@return string|nil Process identity only for a launch.
--@error Rejects any other destination.
native.ui_rdp = function(host, port)
    if not host then return true end
    assert(host == "127.0.0.1" and port == 3389)
    return true, ticket
end
local app = assert(require("yaca.app").start({ "--selftest", output }))
local main = assert(driver.find(0, "YacaWindow"))
local t = require("yaca.i18n").t

-- Resume only after pending layout and native paint messages have reached the host.
--@param delay integer Milliseconds before the next checkpoint.
--@return nil No return value.
--@effect Schedules one coroutine wakeup.
local function wait(delay)
    local key = "screen:" .. native.now_ms()
    -- Wake this scenario inside the usual application message pump.
    --@param none Captures the test wait key.
    --@return nil No return value.
    --@effect Resumes this test only.
    sched.after(delay, function() sched.wake(key) end)
    sched.wait(key)
end

-- Let the UI process checkpoints and network events between bounded socket probes.
--@param none Uses the fixture listener.
--@return integer Local peer handle.
--@return string JSON body of the new request.
--@error Rejects a missing request or timed-out preview.
local function request()
    for _ = 1, 90 do
        local peer, _, body = driver.request(40)
        if peer then return peer, body end
        wait(60)
    end
    error("no local model request")
end

-- Verify the destination, exact image, deliberate rejection and closed window behavior.
--@param none Uses the local fixture and a fresh empty chat.
--@return nil No return value.
--@effect Exercises the user's review decision without an external session or connection.
--@error Rejects unintended attachment, hidden credential access or vanished image input.
local function visit()
    wait(230)
    local chat = assert(app.tabs.active.chat)
    local row = app.settings.remotes[1]
    assert(row and not remote.snapshot(row))
    assert(remote.connect(row))
    local screenshot = assert(remote.snapshot(row))
    local sample = assert(require("yaca.images").parse(screenshot))
    assert(sample.width == 420 and sample.height == 240)
    local other = remote.blank("rdp")
    other.alias, other.host = "lab", "127.0.0.2"
    assert(not remote.snapshot(other))
    assert(not native.ui_rdp_snapshot(ticket:sub(1, 4) .. string.rep("\0", 8)))
    local mode = chat.settings.permission
    local loop = require("yaca.agent.loop")
    local title = t("rdp_preview") .. "  ·  lab"
    -- Wait for the local consent UI, not a predetermined screen paint delay.
    --@param none Captures the exact test dialog title.
    --@return integer Visible review window.
    --@effect Pumps the private event loop while the model response and tool call are dispatched.
    --@error Rejects an absent or unreachable prompt.
    local function review()
        for _ = 1, 100 do
            wait(60)
            local dialog = driver.find(0, "YacaWindow", title)
            if dialog then return dialog end
        end
        error("preview missing")
    end
    chat.settings.permission = "yolo"
    local encoded = native.base64(screenshot, false)
    for _, reason in ipairs({ "cancel", "changed" }) do
        assert(loop.submit(chat.agent, "Request one lab image for " .. reason))
        local client = request()
        f.answer(client, f.stream(protocol, nil, { { "rdp", { target = "lab", action = "view" }, reason } }))
        local preview = review()
        op(assert(driver.find(preview, "Button", t("rdp_capture"))), "click")
        wait(180)
        if reason == "changed" then chat.settings.permission = "readonly" end
        op(assert(driver.find(preview, "Button", t(reason == "cancel" and "cancel" or "rdp_send"))), "click")
        local final, denied = request()
        assert(not denied:find(encoded, 1, true), "declined or stale image shared")
        f.answer(final, f.stream(protocol, "NO_IMAGE_SENT"))
        for _ = 1, 100 do if not chat.agent.running then break end wait(70) end
        assert(not chat.agent.running)
        chat.settings.permission = "yolo"
    end
    assert(loop.submit(chat.agent, "Review one lab image"))
    local peer, body = request()
    assert(body:find('"view"', 1, true) and not body:find(encoded, 1, true), "bad initial request")
    f.answer(peer, f.stream(protocol, nil, { { "rdp", { target = "lab", action = "view" }, "view1" } }))
    local dialog = review()
    local send = assert(driver.find(dialog, "Button", t("rdp_send")))
    assert(op(send, "enabled") == 0)
    op(assert(driver.find(dialog, "Button", t("rdp_capture"))), "click")
    wait(320)
    assert(op(send, "enabled") == 1 and not driver.request(80), "automatic send")
    local w, h, rgb = driver.capture(dialog)
    require("tools.png").write(util.join(output, "preview.png"), w, h, rgb)
    op(send, "click")
    local second, answer = request()
    assert(answer:find(encoded, 1, true), "missing image part")
    assert(not answer:find("OPWindow", 1, true))
    f.answer(second, f.stream(protocol, "VISUAL_OK"))
    for _ = 1, 100 do if not chat.agent.running then break end wait(70) end
    assert(not chat.agent.running)
    local found
    for _, item in ipairs(chat.session.messages) do
        if item.images then
            assert(not found and item.role == "user" and item.images[1].bytes == screenshot)
            found = true
        end
    end
    assert(found, "missing approved image")
    chat.settings.permission = mode
    app.menu(1210)
    wait(240)
    local section = assert(driver.find(main, "YacaWindow", t("ssh_title")))
    op(assert(driver.find(section, "Button", t("rdp_preview"))), "click")
    wait(230)
    dialog = assert(driver.find(0, "YacaWindow", title))
    op(assert(driver.find(dialog, "Button", t("rdp_capture"))), "click")
    wait(210)
    local attach = assert(driver.find(dialog, "Button", t("rdp_attach")))
    assert(op(attach, "enabled") == 1)
    driver.sample_desktop(false)
    assert(not remote.snapshot(row))
    op(assert(driver.find(dialog, "Button", t("rdp_capture"))), "click")
    wait(160)
    assert(op(attach, "enabled") == 0, "stale image survived failed refresh")
    op(assert(driver.find(dialog, "Button", t("cancel"))), "click")
    wait(160)
    assert(not chat.window.images and not driver.request(50))
    ticket = driver.sample_desktop(true)
    assert(remote.connect(row))
    op(assert(driver.find(section, "Button", t("rdp_preview"))), "click")
    local manual = review()
    op(assert(driver.find(manual, "Button", t("rdp_capture"))), "click")
    wait(180)
    op(assert(driver.find(manual, "Button", t("rdp_attach"))), "click")
    wait(230)
    assert(chat.window.images and #chat.window.images == 1 and not driver.request(60), "manual image not held as draft")
    app.menu(1210)
    wait(180)
    local auto = assert(driver.find(section, "Button", t("rdp_auto")))
    assert(op(auto, "checked") == 0, "auto sharing was not off by default")
    op(auto, "click")
    wait(100)
    op(assert(driver.find(main, "Button", t("save"))), "click")
    wait(300)
    assert(config.load(data, true).remotes[1].auto_view, "grant not persisted")
    app.menu(1001)
    wait(180)
    local direct = app.tabs.active.chat
    assert(direct ~= chat and not direct.window.images)
    direct.settings.permission = "standard"
    assert(loop.submit(direct.agent, "Inspect one authorized frame"))
    local start, offer = request()
    assert(offer:find("On-demand aliases: lab", 1, true) and not offer:find(encoded, 1, true))
    f.answer(start, f.stream(protocol, nil, { { "rdp", { target = "lab", action = "view" }, "automatic" } }))
    local complete, payload = request()
    assert(payload:find(encoded, 1, true) and not driver.find(0, "YacaWindow", title), "direct frame missing")
    f.answer(complete, f.stream(protocol, "AUTOMATIC_OK"))
    for _ = 1, 100 do if not direct.agent.running then break end wait(70) end
    assert(not direct.agent.running)
    app.menu(1001)
    wait(160)
    local blocked = app.tabs.active.chat
    blocked.settings.permission = "readonly"
    assert(loop.submit(blocked.agent, "Do not share images"))
    local first, limited = request()
    assert(not limited:find("On-demand aliases: lab", 1, true))
    f.answer(first, f.stream(protocol, nil, { { "rdp", { target = "lab", action = "view" }, "blocked" } }))
    local follow, refused = request()
    assert(not refused:find(encoded, 1, true) and not driver.find(0, "YacaWindow", title))
    f.answer(follow, f.stream(protocol, "BLOCKED_OK"))
    for _ = 1, 100 do if not blocked.agent.running then break end wait(70) end
    driver.sample_desktop(false)
    app.menu(1210)
    wait(200)
    local host = assert(driver.find(section, "Edit", nil, 2))
    assert(op(host, "text") == "127.0.0.1")
    op(host, "text", "127.0.0.2")
    wait(170)
    assert(op(auto, "checked") == 0, "grant followed a changed server")
    op(assert(driver.find(main, "Button", t("cancel"))), "click")
    wait(160)
    assert(op(auto, "checked") == 1, "cancel did not restore the saved grant")
    op(auto, "click")
    wait(100)
    op(assert(driver.find(main, "Button", t("save"))), "click")
    wait(270)
    assert(not config.load(data, true).remotes[1].auto_view, "revocation not persisted")
    print("RDP preview, identity, one-frame grants, revocation, permission and draft checks PASS", protocol)
    native.ui_quit(0)
end

-- Stop this private run with a usable diagnostic on the first unexpected condition.
--@param message string Failure and stack trace from the scheduled test.
--@return nil No return value.
--@effect Prints the failure and exits only this test host.
local function fail(message)
    io.stderr:write(message, "\n")
    native.ui_quit(1)
end

sched.spawn(visit, fail)
os.exit(native.ui_run())
