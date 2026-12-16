--[[
Author: WaterRun
Date: 2026-12-16
File: manual_screens.lua
Description: Capture bilingual documentation from the verified Win32 program with synthetic conversations, a private loopback server and a fresh local workspace. No real key or model request is involved.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local fsx = require("yaca.fsx")
local util = require("yaca.util")
local sessions = require("yaca.sessions")
local config = require("yaca.config")
local i18n = require("yaca.i18n")
local png = require("tools.png")
local t = i18n.t
local output = assert(native.fs_full_path(assert(arg[2], "supply an unused screenshot directory")))
local workspace = util.canonical(assert(native.fs_full_path(arg[3] or "C:\\YacaSample")))
assert(not native.fs_stat(output), "output already exists")
assert(not native.fs_stat(workspace), "sample folder already exists")
assert(fsx.mkdirs(output))
local log = "08:30:00  INFO   Backup started\r\n08:30:04  ERROR  Access denied: D:\\Archive\\orders.zip\r\n08:30:05  INFO   Backup stopped\r\n"
local sample = util.join(workspace, "backup.log")
local words = {
    zh = {
        inspect = "请读 backup.log，查明备份失败的原因。",
        reply = "## 备份因访问被拒绝而中止\n第 2 行显示，08:30:04 访问 `D:\\Archive\\orders.zip` 时被拒绝。一秒后，备份任务停止。\n\n**建议先核对运行账号。** 计划任务使用的账号可能与你登录时使用的账号不同。日志没有说明是目录还是文件拒绝了访问。",
        question = "我能在这个目录里新建文件，为什么备份还是失败了？",
        answer = "你新建文件时用的是当前登录账号。备份可能由另一个账号运行。\n\n即使是同一个账号，能新建文件也不一定能覆盖已有的 orders.zip。先查看计划任务的运行账号，再检查压缩包本身的权限。",
        write = "把诊断结果写入当前目录的 summary.txt。",
        summary = "08:30:04  访问 D:\\Archive\\orders.zip 被拒绝。\n请核对备份任务的运行账号和目标文件的权限。",
        denied = "未写入 summary.txt。原日志保持不变。",
        prompt = "修改前说明原因。",
        review = "复核 backup.log。日志能证明是哪一个账号写入失败吗？",
        finding = "## 日志没有记录账号\n第 2 行只记录了时间、拒绝访问和目标路径。请核对计划任务的运行账号，再检查该账号对现有压缩包的权限。",
        report = "复核完成。日志没有记录账号，需要另查计划任务的运行身份。",
        follow = "请列出下一步要核对的两项信息。",
        example = "# 备份任务检查\n\n**检查对象**　`orders.zip`　·　*每天 08:30 运行*\n\n| 时间 | 步骤 | 结果 |\n|:---|:---|:---|\n| 08:30:00 | 启动计划任务 | 成功 |\n| 08:30:04 | 写入压缩包 | 拒绝访问 |\n\n## 复查清单\n\n- [x] 核对日志时间\n- [ ] 确认任务的运行账号\n- [ ] 检查目标目录与现有文件的权限\n\n> 先保留原始日志，再决定是否调整权限。\n\n",
    },
    en = {
        inspect = "Read backup.log. Why did the backup fail?",
        reply = "## The backup stopped after an access error\nLine 2 shows that access to `D:\\Archive\\orders.zip` was denied at 08:30:04. The job stopped one second later.\n\n**Check the account that runs the job.** It may differ from your sign-in account. The log does not say whether the folder or the file denied access.",
        question = "I can create files in that folder. Why did the backup fail?",
        answer = "You created the file under your own account. The backup may run under a different account.\n\nEven the same account may be able to create files but not replace an existing orders.zip. Check the scheduled task account and the permissions on the archive.",
        write = "Save the diagnosis as summary.txt in this folder.",
        summary = "08:30:04  Access denied to D:\\Archive\\orders.zip.\nCheck the backup account and permissions on the archive.",
        denied = "Nothing was written to summary.txt. The original log is unchanged.",
        prompt = "Explain each change before making it.",
        review = "Review backup.log. Does it identify the account that failed to write?",
        finding = "## No account appears in the log\nLine 2 gives the time, the access error and the destination. Check which account runs the scheduled task, then check its access to the existing archive.",
        report = "Review complete. Check the scheduled task to identify the account.",
        follow = "Which two details should I check next?",
        example = "# Backup review\n\n**Archive**   `orders.zip`   ·   *Daily at 08:30*\n\n| Time | Step | Result |\n|:---|:---|:---|\n| 08:30:00 | Start scheduled task | Success |\n| 08:30:04 | Write archive | Access denied |\n\n## Checklist\n\n- [x] Check the timestamp\n- [ ] Identify the task account\n- [ ] Check folder and file permissions\n\n> Keep the original log before changing access rights.\n\n",
    },
}

-- Exercise one language using real controls and an exclusive test folder.
--@param root string Private installation.
--@param data string Temporary portable settings.
--@return nil No return value.
--@effect Writes screenshots, serves fixed tool requests and denies the sample write.
--@error Raises if an expected page, transcript or control does not appear.
local function illustrate(root, data)
    local language, text = i18n.language, words[i18n.language]
    local directory = util.join(output, language)
    assert(native.fs_mkdir(directory))
    f.configure(data, f.wire.listen(), "openai", language, "[Agent]\r\nDefaultMode=Std\r\n")
    assert(config.change(assert(config.load(data)), { animate = true, tray = true, close_to_tray = true, subagents = true }))
    assert(sessions.register(data, workspace))
    local markdown = root .. "\\backup.md"
    assert(native.fs_write(markdown, text.example .. "```log\n" .. log .. "```\n"))
    f.start(root, markdown, workspace)
    local viewer = f.control(nil, nil, t("reader"))
    local main = f.control()
    -- Capture only the isolated application frame or the specified transient dialog.
    --@param name string Stable illustration filename without extension.
    --@param window integer|nil Optional owned dialog.
    --@return nil No return value.
    --@effect Saves a lossless, unedited view of the control hierarchy.
    --@error Propagates rendering or PNG errors.
    local function shot(name, window)
        f.wait(320)
        local w, h, pixels
        for attempt = 1, 6 do
            w, h, pixels = f.wire.capture(window or main)
            -- An inactive desktop sometimes returns a solid black child rectangle.
            -- Retry the entire frame, without replacing any pixels in the captured image.
            local row, run = w * 3 + 1, 0
            for y = 20, h - 10, 6 do
                local start = y * row + 2
                local blank = pixels:sub(start, start + row - 2):find(("\0"):rep(3 * 24), 1, true)
                run = blank and run + 1 or 0
                if run >= 4 then break end
            end
            if run < 4 then break end
            assert(attempt < 6, "missing document surface: " .. name)
            f.wait(150)
        end
        local samples = 0
        for y = 8, h - 8, 16 do
            for x = 8, w - 8, 16 do
                local i = (y - 1) * (w * 3 + 1) + 2 + (x - 1) * 3
                if pixels:sub(i, i + 2) ~= "\0\0\0" then samples = samples + 1 end
            end
        end
        assert(samples > w * h // 512, "blank capture on a disconnected desktop: " .. name)
        -- Figures are stored at 96 DPI with one palette; they are embedded in the executable.
        w, h, pixels = png.shrink(w, h, pixels, math.max(1, f.op(main, "dpi") // 96))
        png.write(util.join(directory, name .. ".png"), w, h, png.reduce(w, h, pixels))
    end
    -- Activate an integral settings section and check it belongs to the common settings window.
    --@param command integer Main menu command.
    --@param key string Localization key of the displayed page.
    --@return integer Visible property page handle.
    --@effect Navigates within the same tab.
    --@error Raises on an unexpected window.
    local function show(command, key)
        return f.menu(main, command, t(key))
    end
    shot("markdown")
    f.close(main, viewer)
    local editor = f.control(main, "Edit")
    shot("start")
    local registry = show(1003, "folders")
    shot("workspace")
    f.close(main, registry)
    local general = show(1206, "general")
    -- Use the example installation name in the read-only path label. The profile stays isolated.
    f.op(f.control(general, "Static", data), "text", "C:\\yaca\\__yaca__")
    shot("general")
    show(1214, "prompts_title")
    shot("prompts")
    show(1216, "subagents")
    shot("subagents")
    show(1213, "sounds_title")
    shot("sounds")
    local modes = show(1011, "permission_modes")
    f.op(f.control(modes, "Edit"), "text", text.prompt)
    shot("settings")
    show(1012, "send_options")
    shot("priorities")
    show(1210, "ssh_title")
    shot("ssh")
    local shells = show(1211, "shells_title")
    f.op(f.control(shells, "ComboBox"), "choose", 3)
    f.wait(200)
    local console = f.rich(shells)
    f.op(console, "replace", "type backup.log")
    f.op(console, "key", 13)
    f.expect(shells, "orders.zip")
    shot("shells")
    f.click(shells, t("stop"))
    local interpreter = show(1212, "lua_title")
    local code = f.rich(interpreter)
    f.op(code, "text", "local text = assert(fs.read('backup.log', 65536))\r\nfor line in text:gmatch('[^\\r\\n]+') do\r\n    if line:find('ERROR') then print(line) end\r\nend")
    f.click(interpreter, t("lua_check"))
    shot("lua")
    f.op(code, "text", "")
    f.wait(350)
    f.click(show(1209, "connections"), t("add_connection"))
    local picker = f.control(main, nil, t("add_model"))
    shot("providers")
    f.click(picker, "DeepSeek")
    local profile = f.control(nil, nil, t("settings_title"))
    assert(not f.find(profile, "Static", t("endpoint")))
    shot("connection")
    f.close(main, general)
    f.click(show(1209, "connections"), t("edit_connection"))
    local primary = f.control(main, nil, t("settings_title"))
    f.click(primary, t("test"))
    local peer, request = f.request()
    assert(not request.tools and request.messages[#request.messages].content == "ping")
    f.answer(peer, f.stream("openai", "OK"))
    f.wait(250)
    local connections = show(1209, "connections")
    f.click(connections, t("add_connection"))
    f.click(f.control(nil, nil, t("add_model")), t("custom_service"))
    local second = f.control(nil, nil, t("settings_title"))
    f.op(f.control(second, "Edit"), "text", "https://lab.example/v1/chat/completions")
    f.op(f.control(second, "Edit", nil, 2), "text", "lab-chat")
    f.click(second, t("save"))
    f.wait(380)
    show(1209, "connections")
    local models = f.control(connections, "ListBox")
    assert(f.op(models, "count") == 2)
    f.op(models, "row", 2)
    shot("connections")
    f.close(main, connections)
    f.click(main, "Readonly")
    f.op(editor, "text", text.inspect)
    f.click(main, t("send"))
    local read = f.request()
    f.answer(read, f.stream("openai", nil, { { "read", { path = "backup.log" }, "read_log" } }))
    local reply, question = f.request()
    assert(question.messages[#question.messages].content:find("Access denied", 1, true))
    -- Stream the answer in two parts and end with a usage report, as a service does, so the
    -- footer shows a measured rate and the header a context share.
    local cut = utf8.offset(text.reply, utf8.len(text.reply) // 2)
    local tail = f.stream("openai", text.reply:sub(cut), nil, true)
        .. 'data: {"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":2841,"completion_tokens":'
        .. #text.reply // 3 .. '}}\n\ndata: [DONE]\n\n'
    f.answer(reply, f.stream("openai", text.reply:sub(1, cut - 1), nil, true), 200, tail)
    f.wait(900)
    assert(f.wire.respond(reply, tail, false))
    f.expect(main, "orders.zip")
    f.wait(350)
    f.menu(main, 1018)
    f.expect(main, "orders.zip")
    shot("main")
    show(1019, "storage")
    shot("storage")
    f.menu(main, 1008)
    f.expect(main, "orders.zip")
    f.op(editor, "text", "/ask " .. text.question)
    f.click(main, t("send"))
    local side = f.control(nil, nil, t("btw_title", "/"))
    local channel, body = f.request()
    assert(not body.tools)
    f.answer(channel, f.stream("openai", text.answer))
    f.control(side, "Static", t("btw_done"))
    shot("question", side)
    f.op(side, "close")
    f.wait(150)
    f.click(main, "Std")
    f.op(editor, "text", text.write)
    f.click(main, t("send"))
    local write = f.request()
    f.answer(write, f.stream("openai", nil, { { "write", { path = "summary.txt", content = text.summary }, "write_log" } }))
    local approval = f.control(main, nil, t("approval_title"))
    local assess = f.request()
    local dpi = f.op(main, "dpi")
    f.op(main, "resize", 1090 * dpi // 96, 841 * dpi // 96)
    f.op(main, "resize_end")
    shot("approval", main)
    f.answer(assess, f.stream("openai", "ASK"))
    f.click(approval, t("deny"))
    local denial = f.request()
    f.answer(denial, f.stream("openai", text.denied))
    f.expect(main, text.denied)
    f.op(main, "resize", 1090 * dpi // 96, 768 * dpi // 96)
    f.op(main, "resize_end")
    assert(not native.fs_stat(util.join(workspace, "summary.txt")))
    f.wait(500)
    local panel = f.menu(main, 1034, t("multi_panel"))
    f.click(panel, t("multi_new"))
    local child = f.control(main, nil, t("multi_child"))
    local input = f.control(child, "Edit")
    f.click(child, t("worker_review"))
    f.control(child, "Button", t("multi_access", "Readonly"))
    f.op(input, "text", text.review)
    shot("roles")
    f.click(child, t("multi_start"))
    local scan = f.request()
    f.answer(scan, f.stream("openai", nil, { { "read", { path = "backup.log" }, "review_log" } }))
    local result, evidence = f.request()
    assert(evidence.messages[#evidence.messages].content:find("Access denied", 1, true))
    f.answer(result, f.stream("openai", text.finding))
    local parent, receipt = f.request()
    assert(not receipt.tools)
    f.answer(parent, f.stream("openai", text.report))
    f.control(child, "Button", t("multi_resume"))
    f.control(child, "Button", language == "en" and "1 step" or "1 步")
    f.op(input, "text", text.follow)
    shot("team")
    f.op(input, "text", "")
    f.wait(360)
    f.click(child, t("multi_parent"))
    f.finished(main, text.report)
    f.menu(main, 1034)
    local theme = show(1205, "appearance")
    shot("appearance")
    f.click(theme, t("dark"))
    f.wait(200)
    f.menu(main, 1008)
    f.expect(main, text.report)
    f.op(f.rich(main), "scrollbar", 6)
    f.wait(540)
    shot("dark")
    local history = show(1002, "open_title")
    f.op(f.control(history, "Edit"), "text", "backup")
    shot("history")
    f.close(main, history)
    local updates = show(1303, "updates")
    local check = f.control(updates, "Button", t("update_check"))
    local start = native.now_ms()
    while f.op(check, "enabled") == 0
        and (native.now_ms() - start) & 0xffffffff < 23000 do f.wait(100) end
    shot("updates")
    -- The menu helper waits for a paint and can consume a fast process exit.
    assert(f.op(main, "menu", 1005) == 1)
    f.exit(0)
end

-- Save both language sets and clean only the newly reserved sample directory.
--@param none Uses the command-line workspace and output.
--@return nil No return value.
--@effect Creates private fixtures for each UI language.
--@error Propagates setup and navigation failures.
local function run()
    assert(native.fs_write(sample, log, true))
    for _, language in ipairs({ "en", "zh" }) do
        i18n.choose(language, 0)
        f.case("Manual " .. language .. " (25 figures)", illustrate)
    end
end

assert(native.fs_mkdir(workspace))
local ok, err = xpcall(run, debug.traceback)
if native.fs_read(sample) == log then assert(native.fs_remove(sample)) end
assert(native.fs_remove(workspace))
assert(ok, err)
