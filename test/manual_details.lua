--[[
Author: WaterRun
Date: 2026-12-21
File: manual_details.lua
Description: Capture the supplementary README figures from a private copy of the Windows application. Only synthetic files, loopback replies and an unused sample directory are used.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local util = require("yaca.util")
local fs = require("yaca.fsx")
local i18n = require("yaca.i18n")
local f = require("test.fixture")
local png = require("tools.png")
local t, op = i18n.t, f.op
local output = assert(native.fs_full_path(assert(arg[2], "supply a new output folder")))
local workspace = assert(native.fs_full_path(arg[3] or "C:\\YacaSample"))
local written, dirs = {}, {}
local log = "08:30:00  INFO   Backup started\r\n08:30:04  ERROR  Access denied: D:\\Archive\\orders.zip\r\n08:30:05  INFO   Backup stopped\r\n"

-- Resolve one fixed example path under the newly reserved workspace.
--@param name string Relative example path or a dot for the workspace itself.
--@return string Absolute Windows path.
local function sample(name)
    return name == "." and workspace or util.join(workspace, name)
end

-- Write a new sample and record its exact bytes for cleanup.
--@param name string Relative file name within the fixture.
--@param bytes string Immutable data for a source, log or Git object.
--@return nil No return value.
--@effect Creates any missing fixture subdirectories and one file exclusively.
--@error Stops on a collision or a failed write.
local function put(name, bytes)
    local path = sample(name)
    local parent = util.dirname(path)
    if not native.fs_stat(parent) then
        assert(native.fs_mkdir(parent, true))
        dirs[#dirs + 1] = parent
    end
    assert(native.fs_write(path, bytes, true))
    written[path] = bytes
end

-- Write a loose Git object for the sample repository, with a matching header and file name.
--@param kind string Git object type.
--@param text string Uncompressed object body.
--@return string Object id in hexadecimal.
--@return string Binary object id for a tree entry.
--@effect Writes one new object below the fixture's .git directory.
--@error Propagates a failed digest, compression or file creation.
local function object(kind, text)
    local raw = kind .. " " .. #text .. "\0" .. text
    local digest = native.script_digest("sha1", raw)
    local id = util.hex(digest):lower()
    put(".git\\objects\\" .. id:sub(1, 2) .. "\\" .. id:sub(3), native.script_deflate(raw, "zlib", 6))
    return id, digest
end

-- Generate the same small backup project for both languages.
--@param none Uses the exclusive sample directory and the three lines from the manual.
--@return nil No return value.
--@effect Creates three sample files, a local repository and a ZIP without invoking external tools.
--@error Stops if any object or the archive cannot be created.
local function prepare()
    put("backup.log", log)
    put("backup.ini", "[Backup]\r\nTime=08:30\r\nTarget=D:\\Archive\\orders.zip\r\n")
    put("report.lua", 'for line in io.lines("backup.log") do\r\n    if line:find("ERROR") then print(line) end\r\nend\r\n')
    local zip = require("yaca.agent.scriptlib.archive").new(sample)
    assert(zip.zip("backup.zip", { "backup.log", "backup.ini", "report.lua" }) == 3)
    written[sample("backup.zip")] = assert(native.fs_read(sample("backup.zip")))
    put(".git\\HEAD", "ref: refs/heads/main\n")
    assert(native.fs_mkdir(sample(".git\\objects"), true))
    dirs[#dirs + 1] = sample(".git\\objects")
    local parent, tree = "", ""
    local subjects = { "Record the daily backup schedule", "Keep the log from a failed backup",
        "List failed backup operations\n\nPrint the matching lines from backup.log, including the time and destination." }
    for i, name in ipairs({ "backup.ini", "backup.log", "report.lua" }) do
        local _, blob = object("blob", written[sample(name)])
        tree = tree .. "100644 " .. name .. "\0" .. blob
        local who = "Sample <sample@example.invalid> " .. (1797210000 + i * 3600) .. " +0000\n"
        local id = object("commit", "tree " .. object("tree", tree) .. "\n" .. parent ..
            "author " .. who .. "committer " .. who .. "\n" .. subjects[i] .. "\n")
        parent = "parent " .. id .. "\n"
    end
    assert(native.fs_mkdir(sample(".git\\refs"), true))
    dirs[#dirs + 1] = sample(".git\\refs")
    put(".git\\refs\\heads\\main", parent:sub(8))
end

-- Save an owned window, optionally limiting it to one settings group by its control bounds.
--@param window integer Handle from the private child process.
--@param name string Documentation basename, without extension.
--@param anchor integer|nil A visible control in the desired section.
--@param above integer|nil Logical pixels above the anchor to include.
--@param below integer|nil Logical pixels below the top of the anchor to include.
--@return nil No return value.
--@effect Waits for a paint and writes a PNG of the original pixels to the language folder.
--@error Fails on a missing window, invalid region or failed PNG write.
local function capture(window, name, anchor, above, below)
    -- A synthetic hover lasts only until Windows next checks the pointer position.
    if name ~= "copy" then f.wait(400) end
    local w, h, pixels = f.wire.capture(window)
    local dpi = op(window, "dpi")
    if anchor then
        local _, top = op(window, "bounds")
        local _, y = op(anchor, "bounds")
        local first, last = y - top - above * dpi // 96, y - top + below * dpi // 96
        local margin = 20 * dpi // 96
        assert(first >= 0 and first < last and last <= h)
        local rows = {}
        for row = first, last - 1 do
            local at = row * (3 * w + 1) + 2
            rows[#rows + 1] = "\0" .. pixels:sub(at + 3 * margin, at + 3 * (w - margin) - 1)
        end
        w, h, pixels = w - 2 * margin, #rows, table.concat(rows)
    end
    w, h, pixels = png.shrink(w, h, pixels, math.max(1, dpi // 96))
    png.write(util.join(util.join(output, i18n.language), name .. ".png"), w, h, png.reduce(w, h, pixels))
    print(i18n.language, name, w, h)
    io.stdout:flush()
end

-- Photograph a populated local viewer, archive and repository without displaying private paths.
--@param root string Disposable application folder.
--@param data string Isolated profile folder.
--@return nil No return value.
--@effect Launches and closes two private application instances and saves the three tool figures.
--@error Rejects an empty archive or a missing Git history.
local function files(root, data)
    f.configure(data, nil, nil, i18n.language)
    f.start(root, sample("backup.zip"), workspace)
    local main = f.control()
    local zip = f.control(main, nil, t("zip"))
    assert(op(f.control(zip, "ListBox"), "count") == 3)
    capture(main, "archive")
    f.close(main, zip)
    local git = f.menu(main, 1023, t("git_title"))
    f.expect(git, "List failed backup operations")
    capture(main, "git")
    op(main, "close")
    f.exit(0)
    f.wire.finish()
    f.start(root, sample("backup.log"), workspace)
    -- Let the asynchronous viewer replace its initial empty document before reading the control.
    main = f.control(nil, nil, "backup.log  -  yaca")
    f.expect(f.control(main, nil, t("viewer_title")), "orders.zip")
    capture(main, "viewer")
    op(main, "close")
    f.exit(0)
end

-- Capture the permissions, connection controls, shortcuts and manual in the active language.
--@param root string New application directory.
--@param data string Private settings initialized with a loopback endpoint.
--@return nil No return value.
--@effect Opens local tabs and a temporary conversation, saves screenshots and closes the test application.
--@error Rejects missing controls, unexpected defaults or an incomplete reply.
local function pages(root, data)
    local zh = i18n.language == "zh"
    f.configure(data, f.wire.listen(), "openai", i18n.language)
    f.start(root, workspace)
    local main = f.control()
    local general = f.menu(main, 1206, t("general"))
    op(f.control(general, "Static", data), "text", "C:\\yaca\\__yaca__")
    local access = f.control(general, "Button", t("app_modes"))
    assert(op(access, "checked") == 0 and op(f.control(general, "Button", t("app_control")), "checked") == 1)
    capture(main, "access", access, 34, 67)
    capture(main, "data", f.control(general, "Button", t("data_portable")), 65, 71)
    f.close(main, general)
    local scope = f.menu(main, 1204, t("permissions"))
    f.control(scope, "Static", workspace)
    capture(main, "permissions")
    f.close(main, scope)
    for _, item in ipairs({ { 1304, "shortcuts", "shortcuts" }, { 1031, "cmd_reference", "commands" } }) do
        local tab = f.menu(main, item[1], t(item[2]))
        f.rich(tab)
        capture(main, item[3])
        f.close(main, tab)
    end
    local storage_page = f.menu(main, 1019, t("storage"))
    capture(main, "logging", f.control(storage_page, "Button", t("log_enabled")), 33, 109)
    f.close(main, storage_page)
    local connections = f.menu(main, 1209, t("connections"))
    f.click(connections, t("trial"))
    local trial = f.control(nil, nil, t("trial") .. "  ·  local-chat")
    op(f.control(trial, "Edit"), "text", zh and "Windows 错误 5 是什么意思？" or "What does Windows error 5 mean?")
    f.click(trial, t("send"))
    local peer, req = f.request()
    assert(not req.tools)
    f.answer(peer, f.stream("openai", zh and "**拒绝访问**（ERROR_ACCESS_DENIED）。\n\n检查实际运行程序的账号和目标文件的权限。"
        or "**Access is denied** (ERROR_ACCESS_DENIED).\n\nCheck which account runs the program and what access it has to the file."))
    f.expect(trial, "ERROR_ACCESS_DENIED")
    capture(trial, "trial")
    op(trial, "close")
    f.wait(220)
    f.click(connections, t("add_connection"))
    f.click(f.control(main, nil, t("add_model")), t("custom_service"))
    local page = f.control(main, nil, t("settings_title"))
    op(f.control(page, "Edit"), "text", "https://lab.example/v1")
    op(f.control(page, "Edit", nil, 2), "text", "lab-chat")
    f.control(page, "Static", "https://lab.example/v1/chat/completions")
    capture(main, "custom")
    capture(main, "options", f.control(page, "Edit", nil, 4), 33, 72)
    local storage = f.control(page, "ComboBox", nil, 2)
    op(storage, "choose", require("yaca.secret").windows_available() and 2 or 1)
    f.wait(200)
    op(f.control(page, "Edit", nil, 3), "text", "example-only")
    f.wait(450)
    for i = 8, 9 do
        local field = f.control(page, "Edit", nil, i)
        assert(op(field, "masked") ~= 0)
        op(field, "text", "sample only")
    end
    capture(main, "keys")
    f.click(page, t("save"))
    f.control(main, nil, t("connections"))
    op(main, "close")
    f.exit(0)
end

-- Read the example log through the real tool and open the resulting message metadata.
--@param root string Disposable installation used only for these screenshots.
--@param data string Local profile for the synthetic model.
--@return nil No return value.
--@effect Answers two loopback requests, saves the chat and stages a screenshot without sending it.
--@error Rejects a missing log, missing usage information or an unexpected upload.
local function chat(root, data)
    local zh = i18n.language == "zh"
    f.configure(data, f.wire.listen(), "openai", i18n.language, "[Agent]\r\nDefaultMode=Readonly\r\n")
    f.start(root, workspace)
    local main = f.control()
    local input = f.control(main, "Edit")
    op(input, "text", zh and "请读 backup.log，查明备份失败的原因。" or "Read backup.log. Why did the backup fail?")
    f.click(main, t("send"))
    local peer = f.request()
    f.answer(peer, f.stream("openai", nil, { { "read", { path = "backup.log" } } }))
    local reply, body = f.request()
    assert(body.messages[#body.messages].content:find("Access denied", 1, true))
    local lead = zh and "## 备份失败的原因\n\n" or "## Why the backup stopped\n\n"
    local detail = zh and "第 2 行显示，08:30:04 访问 `D:\\Archive\\orders.zip` 被拒绝。\n\n请核对运行备份的账号是否有权覆盖这个文件。"
        or "Line 2 shows that access to `D:\\Archive\\orders.zip` was denied at 08:30:04.\n\nCheck whether the backup account can replace this file."
    local tail = f.stream("openai", detail, nil, true)
        .. 'data: {"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":2834,"completion_tokens":52}}\n\ndata: [DONE]\n\n'
    f.answer(reply, f.stream("openai", lead, nil, true), 200, tail)
    f.wait(950)
    assert(f.wire.respond(reply, tail, false))
    f.finished(main, zh and "覆盖这个文件" or "replace this file")
    capture(main, "read")
    op(f.rich(main), "hover")
    f.click(main, t("action_details"))
    local info = f.control(nil, nil, t("message_info"))
    f.expect(info, "local-chat")
    -- Leave the dialog buttons outside the figure. PrintWindow can omit their text on Server 2008.
    local dpi = op(info, "dpi")
    op(info, "resize", 640 * dpi // 96, 555 * dpi // 96)
    op(info, "resize_end")
    f.wait(200)
    capture(info, "info", f.rich(info), 8, 418)
    f.click(info, t("close"))
    f.wait(220)
    assert(op(f.control(main, "Button", t("add_content")), "point", 1) == 1)
    local popup = f.control(nil, "#32768")
    op(popup, "key", 40)
    op(popup, "key", 13)
    f.browse(t("image_add"), assert(native.fs_full_path("docs/images/" .. i18n.language .. "/shells.png")))
    f.control(main, "Button", t("image_preview") .. " 1")
    op(input, "text", zh and "截图里的报错和日志里的是同一次吗？" or "Is this the same error as the one in the log?")
    capture(main, "attachment")
    assert(not f.wire.request(120))
    op(input, "text", "")
    f.click(main, t("image_remove") .. " 1")
    op(main, "close")
    f.exit(0)
end

-- Photograph the Advanced book and the results of looking up a literal diagnostic.
--@param root string Disposable installation.
--@param data string Local test preferences.
--@return nil No return value.
--@effect Opens the embedded guide, selects a real topic, filters it and saves both views.
--@error Rejects an absent topic, wrong language or incorrect search result.
local function guide(root, data)
    local language = i18n.language
    f.configure(data, nil, nil, language)
    f.start(root, workspace)
    local main = f.control()
    local page = f.menu(main, 1302, t("guide_title"))
    local list = f.control(page, "ListBox")
    local book = require("yaca.ui.handbook").chapters(language, "/")
    assert(op(list, "count") == 13 + #book + 2)
    assert(op(list, "option", 12) == (language == "zh" and "11. 内置手册" or "11. The built-in manual"))
    local title = book[2].title
    local selected
    for index = 1, op(list, "count") do
        if op(list, "option", index) == title then selected = index break end
    end
    op(list, "row", assert(selected))
    f.expect(page, "Sysnative")
    capture(main, "guide")
    op(f.control(page, "Edit"), "text", t("repair_kept"))
    f.expect(page, t("repair_kept"))
    capture(main, "troubleshooting")
    op(main, "close")
    f.exit(0)
end

-- Show the information available from the shield without requesting elevation or changing settings.
--@param main integer Main frame of the test child.
--@return nil No return value.
--@effect Clicks the already elevated instance's badge and closes only its information box.
--@error Rejects a missing badge or a dialog belonging to another action.
local function shield(main)
    if not native.sys_admin() then print("No administrator badge in this session") return end
    local x, y = op(f.control(main, "Button", t("options")), "bounds")
    for _, child in ipairs(op(main, "children")) do
        if op(child, "class") == "Button" and op(child, "visible") == 1 then
            local _, top, right = op(child, "bounds")
            if right == x and top == y and op(child, "text") == "" then
                op(child, "click")
                local box = f.control(nil, "#32770", t("admin_running"))
                capture(box, "admin")
                op(box, "close")
                -- The owning frame must be enabled again before the next command.
                --@param none Uses the exact message box and the frame which opened it.
                --@return boolean True after the modal loop has handed control back.
                f.until_ready(function() return not op(box, "exists") and op(main, "enabled") == 1 end, "close badge notice")
                return
            end
        end
    end
    error("expected shield to the left of Settings")
end

-- Capture copying a command and the administrator notice in a fresh chat.
--@param root string Private copy of the tested program.
--@param data string Synthetic profile folder.
--@return nil No return value.
--@effect Supplies a loopback example and hovers over its code without reading or writing the clipboard.
--@error Rejects a missing code block action or a failed exchange.
local function actions(root, data)
    local zh = i18n.language == "zh"
    f.configure(data, f.wire.listen(), "openai", i18n.language)
    f.start(root, workspace)
    local main = f.control()
    op(f.control(main, "Edit"), "text", zh and "怎样用 CMD 筛选 backup.log 里的错误？" or "How can I list errors in backup.log from CMD?")
    f.click(main, t("send"))
    local peer = f.request()
    local example = (zh and "在日志所在的目录里运行下面这条命令。" or "Run this in the folder containing the log.")
        .. "\n\n~~~bat\nfindstr /n /i \"ERROR\" backup.log\n~~~\n\n"
        .. (zh and "`/n` 显示行号，`/i` 忽略大小写。" or "`/n` includes line numbers. `/i` ignores case.")
    f.answer(peer, f.stream("openai", example))
    f.finished(main, "findstr")
    f.wait(400)
    local rich = f.rich(main)
    local _, top, _, bottom = op(rich, "bounds")
    for y = 8, bottom - top - 8, 10 do
        op(rich, "hover", 0, 160, y)
        if f.find(main, "Button", t("copy_code")) then break end
    end
    f.control(main, "Button", t("copy_code"))
    capture(main, "copy")
    shield(main)
    assert(op(main, "menu", 1005) == 1)
    f.exit(0)
end

-- Run one suite or the complete set in separate fixtures for Chinese and English.
--@param none Reads the optional suite name from argument four.
--@return nil No return value.
--@effect Creates the example project and a fresh output tree and starts the selected cases.
--@error Propagates file setup and UI failures to the cleanup path.
local function run()
    assert(not arg[4] or ({ files = true, pages = true, chat = true, guide = true, actions = true })[arg[4]], "unknown suite")
    assert(not native.fs_stat(output) and fs.mkdirs(output))
    prepare()
    for _, language in ipairs({ "en", "zh" }) do
        i18n.choose(language, 0)
        assert(native.fs_mkdir(util.join(output, language), true))
        for _, suite in ipairs({ { "files", files }, { "pages", pages }, { "chat", chat },
            { "actions", actions }, { "guide", guide } }) do
            if not arg[4] or arg[4] == suite[1] then f.case(suite[1] .. " " .. language, suite[2]) end
        end
    end
end

assert(native.fs_mkdir(workspace, true), "a new sample directory is required")
local ok, issue = xpcall(run, debug.traceback)
for path, bytes in pairs(written) do
    if native.fs_read(path) == bytes then assert(native.fs_remove(path)) end
end
for index = #dirs, 1, -1 do assert(native.fs_remove(dirs[index])) end
assert(native.fs_remove(workspace))
assert(ok, issue)
