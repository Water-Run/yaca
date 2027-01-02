--[[
Author: WaterRun
Date: 2027-01-02
File: regression.lua
Description: Run isolated Win32 checks serially against a matched package and display host. Publish per-case logs, replay commands and a machine-readable verdict even if another case fails.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local sched = require("yaca.sched")
local util = require("yaca.util")
local fs = require("yaca.fsx")
local json = require("yaca.json")
local verdict = require("test.regression_result")
local program = arg[1] or "build/out/yaca.exe"
local only = arg[2]
local host = "build/host/lua.exe"
local display = "build/host/display.exe"
local root = assert(native.fs_full_path("."))
local run = util.hex(native.random_bytes(8))
local folder = "build/regression/" .. run
local cases = {}

-- Register a fixed test command. No command text from the caller is evaluated.
--@param id string Unique replay key.
--@param title string User-visible behavior under examination.
--@param kind string display runs the in-process UI, desktop drives the real EXE, private isolates clipboard, unit runs offline logic.
--@param script string Base name of a checked-in Lua test.
--@param args string Space-separated constants from this catalog only.
--@param checkpoint string Final observable success marker.
--@param seconds integer|nil Timeout in seconds, default 60.
--@return nil No return value.
--@effect Appends to the ordered plan and verifies keys are unique.
local function add(id, title, kind, script, args, checkpoint, seconds)
    for _, row in ipairs(cases) do assert(row.id ~= id, id) end
    cases[#cases + 1] = { id = id, title = title, kind = kind, script = script,
        args = args, checkpoint = checkpoint, seconds = seconds or 60 }
end

add("package", "成品窗口的标签与四种权限", "desktop", "packaged_strip", folder .. "/package.png", "Packaged strip PASS")
add("instance", "重复启动、前置、进行中的对话和正常退出", "desktop", "instance", folder .. "/instance.png", "Tray instance PASS", 100)
add("session-end", "注销和关机前的任务与草稿保护", "desktop", "session_end", "", "Logoff protection PASS")
add("surface", "显式文件转交与现有窗口导航", "desktop", "surface", "", "Navigation and repeated launch PASS")
for _, item in ipairs({ "zh light 96 930", "en dark 120 930", "zh dark 144 795", "en light 192 810" }) do
    add("motion-" .. item:match("%d+"), "指针移动、反向选择与后台切换", "display",
        "transitions", item, "transition endpoints PASS")
end
add("gaze", "外观预览、关于页与欢迎页的完整重绘和跟随", "display", "gaze", "zh dark shots", "About and welcome motion PASS")
add("gaze-light", "浅色外观预览与双眼跟随", "display", "gaze", "zh light shots", "About and welcome motion PASS")
add("checks-zh", "关闭动画时复选框无需悬停恢复", "display", "choice_paint", "zh light 192", "choice repaint PASS")
add("checks-en", "恢复动效和复选框标题改名", "display", "choice_paint", "en dark 120", "choice repaint PASS")
add("symbols", "标签栏与工具图标的边界和对比度", "display", "symbols", "en dark shots", "symbol coverage PASS")
add("tree", "工作树连线、目录标记和运行状态", "display", "tree_lines", "zh dark 144", "workspace tree branches and live path PASS")
add("draft", "长草稿、换行、选区与随问滚动，列表重排时的点击", "display", "drafts", "zh light 96 shots", "draft scrolling PASS")
add("sliders", "滑块拖动、焦点、取消与复位", "display", "sliders", "zh dark 120", "interval PASS")
add("navigation", "导航栏、设置切换与关闭返回", "display", "strip", "en light", "strip navigation, settings return and close fallback PASS")
add("sounds", "试听按下、连续切换与 Lua 悬浮提示", "display", "sound_preview", "zh light", "preview and hints PASS")
add("console", "命令高亮、滚动锚点与切换解释器", "display", "console", "zh light shots", "console navigation PASS")
for _, lang in ipairs({ "zh light 790x620x96", "en dark 860x610x120" }) do
    add("settings-" .. lang:sub(1, 2), "全部设置分类及模型表单", "display",
        "settings_layout", lang, "exceptions\t0")
end
add("tabs", "拖动排序、切换、源码与预览返回", "private", "tabs", "", "Blank new chats PASS")
add("scroll", "流式答复和长文滚动定位", "private", "scroll", "", "Read notices during loading PASS")
add("thinking", "展开思考、时间及消息操作", "private", "timeline", "", "Conversation timing and disclosure PASS")
add("guide", "中英文导引看图、返回与滚动换页", "private", "illustration", "", "Illustration round trip en PASS")
add("approval", "双语审批倒计时、缩放及切换", "desktop", "inline", "", "Inline decision geometry zh PASS", 100)
add("connection", "连接配置中按钮可见且能点击", "desktop", "geometry", "", "Reachable model actions en PASS")
add("temporary", "临时对话、停止和独立历史", "private", "trial", "openai", "Temporary connection chat PASS")
add("recovery", "损坏、被占用、空白和只读的配置与对话，工作目录不在时查看对话", "private", "recovery", "",
    "Conversation held, empty or read-only PASS", 120)
add("data-ui", "重启草稿、日志编号、标记顺序和模型别名", "private", "data_ui", "", "same-model aliases PASS", 120)
add("workspaces", "整组移除的文件身份和空白标签", "desktop", "workspace_actions", "", "Workspace actions PASS")
add("rename", "历史改名时保留同名替换件", "desktop", "rename", "", "Rename from history PASS")
add("archived", "归档、查找、恢复对话和移除工作目录时的计数", "desktop", "archived_chats", folder .. "/archived", "Archive and restore PASS", 120)
add("backup", "手动备份和排队中的同名替换", "desktop", "manual_backup", "", "Queued backup keeps selected identity PASS")
add("terminal", "CMD 与可用的 PowerShell 会话", "private", "terminal", "", "Interactive local interpreter PASS")
add("legacy-package", "旧系统导入、核心工具及完整图文界面", "desktop", "legacy_package", folder .. "/legacy", "Legacy package PASS", 350)
add("staging", "候选程序版本资源与暂存目录一致", "desktop", "staging", "", "Candidate version guard PASS")
add("legacy-child", "无便携目录时传递 64 KiB 至 2 MiB 脚本", "private", "legacy_child", "", "Legacy Lua pipe PASS", 80)
add("transport", "旧系统 HTTP 和模型流式调用", "private", "transport", "", "anthropic lost PASS", 120)
add("queued-model", "排队任务使用已确认的连接", "desktop", "exequeue", "", "queued route PASS")
add("argument-budget", "两种协议的大参数保存后可重开", "desktop", "exebroad", "", "Both protocols reopened PASS", 150)
add("guard-backup", "原件损坏时保留可读备份", "desktop", "backup_integrity", "", "Readable backup PASS")
add("compacting", "换模型后的压缩提示、进度、停止与服务失败", "desktop", "compacting", "", "Stopped and failed compaction PASS", 120)
-- Every case runs in a job of this runner. Before Windows 8 jobs do not nest, so the program under test gets none.
local info = native.sys_info()
add("crash", "压缩、答复、命令和保存中强制结束后的恢复", "desktop", "crash",
    (info.major < 6 or info.major == 6 and info.minor < 2) and "outer" or "", "Forced end while saving PASS", 180)
add("long-chat", "长对话连续上滚与加载更多，原文、草稿与请求视图一致", "desktop", "long_chat", "", "Long conversation scrolling PASS", 150)
add("menus", "空白、进行中和已完成的对话中逐个执行菜单命令", "private", "menus", "", "Commands around a task PASS", 330)
add("controls", "各页面上的每个按钮、选项、列表和输入框", "private", "controls", "", "Every control of the pages PASS", 420)
add("features", "Git 记录、解压、起始页和复制的结果", "private", "features", "", "Start page and copying PASS", 120)
add("restart", "重新启动后继续对话，数据文件夹来回迁移，恢复默认设置", "desktop", "relocate", "", "Defaults restored PASS", 150)
add("outage", "断网、断流、代理或网关失去上游、对话文件被占用、工作目录的服务器离线", "desktop", "outage", "", "Start without the server of the last workspace PASS", 180)
add("retry-guide", "重试前接收引导", "desktop", "retry_guide", "", "anthropic retry guide PASS")
add("proxy-invalid", "无效代理阻止直连", "desktop", "proxy_guard", "", "Invalid proxy PASS")
add("settings-tablet", "平板横屏设置与连接编辑器", "display", "settings_layout", "zh light 1366x720x96", "exceptions\t0")
add("settings-scaled", "放大到 150% 时的设置与下拉选项", "display", "settings_layout", "zh light 1100x740x144", "exceptions\t0")
for _, case in ipairs({"watch", "marks", "inserts", "removed", "spelling", "trial"}) do
    add("state-" .. case, "外部配置、标记和等待保存的附图", "desktop", "conversation_state", case,
        "Controller " .. case .. " PASS")
end
add("winpe-text", "缺少 RichEdit 时的纯文本会话", "desktop", "conversation_state", "plain", "Controller plain PASS")
add("clipboard", "隔离剪贴板的位图粘贴与模型投递", "private", "clipboard", "", "private bitmap paste and delivery PASS")
add("attach-menu", "输入框里文件和图片的右键菜单", "private", "attach_menu", "", "attachment context menu PASS", 120)
add("attach-edit", "文件菜单子菜单里的编辑命令", "desktop", "attach_edit", "", "editor commands of the file menu PASS")
add("unit", "协议、权限、存储、提示音与报告判定", "unit", "run", "", "passed, 0 failed", 600)

-- Scripts that need more time, or cover less common functions. They run with "extended" in place of a case, or by name.
if only then
    for _, row in ipairs({
        { "cli", "重定向的命令行说明与三种访问级别", "desktop", "cli", "", "Redirected CLI discovery PASS" },
        { "bookmarks", "标记对话的排序、筛选和原工作目录", "private", "bookmarks", "", "Bookmark layout and stable drag PASS", 90 },
        { "code-copy", "代码块上的复制按钮", "private", "codecopy", "", "Code block copy action PASS" },
        { "archives", "压缩包的读取与解压路径规则", "desktop", "codecs", "", "Static archive readers PASS", 90 },
        { "app-actions", "模型调用程序自身功能", "desktop", "control", "", "Live application actions across tabs PASS", 120 },
        { "app-targets", "审批期间切换页面后的操作对象", "desktop", "control_targets", "", "Application control rejects moved target PASS", 90 },
        { "small-window", "小上下文模型的首次请求与结果裁剪", "desktop", "agent_contract", "", "anthropic small window 8192 PASS", 120 },
        { "gateways", "答复中断、达到长度上限和重新打开后的继续", "desktop", "gateways", "", "Reflected credential and pending draft PASS", 180 },
        { "large-chat", "25 MB 对话的打开、继续和到达大小上限", "desktop", "large_chat", "", "Conversation near its size limit PASS", 180 },
        { "review", "独立复核的允许、拒绝、超时、人工接管，以及后台、最小化和服务故障时的复核", "desktop", "review", "", "Permission review crossed stop PASS", 300 },
        { "guards", "编辑器有改动时关闭和重启", "desktop", "guards", "", "Close and restart with a pending editor event PASS" },
        { "numbers", "数字输入、步进按钮和滚轮", "private", "inputs", "", "Numeric input and wheel routing PASS", 90 },
        { "stall", "连接已断但未关闭时，两分钟后重新请求", "desktop", "stall", "", "Silent connection PASS", 240 },
        { "images", "图片选择、预览、移除与发送", "private", "pictures", "", "anthropic image message PASS", 120 },
        { "key-guard", "密钥保护、密码错误、取消与重启后使用", "desktop", "protected", "", "Default Windows protection after restart PASS", 120 },
        { "presets", "全部预设的模型表单", "private", "providers", "", "Kimi billing region and credential isolation PASS", 240 },
        { "side-question", "随问窗口的键盘操作、历史与草稿", "private", "sideview", "", "Side answer history en PASS", 90 },
        { "stop", "停止嵌套的 PowerShell", "desktop", "stop", "", "Stop during nested PowerShell PASS", 90 },
        { "studio", "Lua 与命令行窗口、编辑器和解释器设置", "private", "studio", "", "Integrated Lua, editor and shell preferences PASS", 120 },
        { "parallel", "多个对话同时进行、延后审批与随问", "private", "tasks", "", "anthropic /ask cancellation and isolation PASS", 120 },
        { "commands", "输入框的命令补全", "private", "typing", "", "Pointer completion over welcome and transcript PASS", 90 },
        { "workflow", "悬停操作、改名、选择备份与只读说明", "private", "workflow", "", "Hover actions, live rename, list selection and documentation PASS", 120 },
        { "documents", "长文档与历史对话的加载、滚动和源码视图", "private", "reader", "", "Rich history replay PASS", 120 },
        { "tables", "表格、中英混排与窄窗口", "display", "typography", "zh light", "right", 90 },
        { "checkpoints", "后台保存、版本冲突、插入与停止", "private", "checkpoints", "", "Checkpoint conflict, insertion and stop PASS", 120 },
        { "catalog", "大量对话的筛选与全选", "private", "catalog", "", "Large backup catalog PASS", 120 },
        { "drawing", "缩放窗口、切换文档与流式滚动时的绘制", "private", "drawing", "", "Drawing and follow PASS", 120 },
        { "interaction", "动画开启时的指针、换页与 GDI 数量", "private", "interaction", "", "Interactive paint and navigation PASS", 120 },
        { "replay", "多轮对话重开与换色", "private", "replay", "", "Many-turn replay and palette PASS", 180 },
        { "soak", "设置与文档反复开关", "private", "soak", "", "Document and property sheet endurance PASS", 240 },
        { "roundtrip", "随机顺序的设置页与窗口尺寸", "private", "roundtrip", "", "Seeded property navigation PASS", 240 },
    }) do
        add(table.unpack(row))
        cases[#cases].extended = true
    end
end

-- Tell whether a case belongs to this run.
--@param row table Registered case.
--@return boolean True for the named case, or for one of the group that was asked for.
local function selected(row)
    if only == "extended" then return row.extended == true end
    return not only or row.id == only
end

local results = json.array({})
local report = { run = run, program = program, filter = only, results = results, total = #cases, passed = 0, failed = 0 }
local osinfo = native.sys_info()
report.system = { major = osinfo.major, minor = osinfo.minor, build = osinfo.build,
    service_pack = osinfo.service_pack, server = osinfo.server, wow64 = osinfo.wow64 }
local command = host .. " test/regression.lua " .. program

-- Persist the running verdict after every case so an interrupted suite cannot look complete.
--@param state string RUNNING, PASS, FAIL or BLOCKED.
--@return nil No return value.
--@effect Replaces the current JSON report in the new run folder.
--@error Fails closed if the report cannot be written.
local function save(state)
    report.state = state
    assert(native.fs_write(folder .. "/report.json", json.encode(report)))
end

-- Verify all three binary identities before opening a desktop or touching fixture data.
--@param none Uses the build receipt next to the requested EXE.
--@return string Display host image for private per-case copies.
--@error Rejects ambiguous scripts, stale builds, missing files or unknown test names.
local function preflight()
    assert(not arg[3] and (program == "build/out/yaca.exe" or program == "build/candidate/yaca.exe"),
        "Usage: build/host/lua.exe test/regression.lua build/out/yaca.exe [case-id|extended]")
    if only then
        report.total = 0
        for _, row in ipairs(cases) do if selected(row) then report.total = report.total + 1 end end
        assert(report.total > 0, "Unknown case " .. only)
    end
    local receipt = program:gsub("yaca%.exe$", "regression.sha256")
    local expected = {}
    for digest in assert(native.fs_read(receipt)):gmatch("%S+") do expected[#expected + 1] = digest end
    assert(#expected == 3, "Invalid build receipt " .. receipt)
    local image
    for i, file in ipairs({ program, native.fs_exe_path(), display }) do
        image = assert(native.fs_read(file))
        assert(util.hex(native.sha256(image)):lower() == expected[i], "Different build: " .. file)
    end
    report.sha256 = expected[1]
    return image
end

-- Collect output until the process exits. A timeout never counts as a successful checkpoint.
--@param line string Checked-in program and arguments, passed directly to CreateProcess.
--@param seconds integer Per-child wall-clock allowance.
--@return integer Process exit code.
--@return boolean Whether the watchdog fired.
--@return string Combined stdout and stderr.
--@effect Starts a child, cancels its process job on timeout and retires the event handlers.
--@error Propagates launch or scheduler errors.
local function execute(line, seconds)
    local id = assert(native.proc_start(line, root))
    local key, chunks, expired = "regression:" .. id, {}, false
    -- Retain the complete diagnostic, including a crash that did not pass through a Lua assertion.
    --@param event table Process output or termination record.
    --@return nil No return value.
    --@effect Appends to the log or resumes the waiting case on exit.
    sched.on("proc", id, function(event)
        if event.type == "data" then chunks[#chunks + 1] = event.data
        elseif event.type == "exit" then sched.wake(key, event.number) end
    end)
    -- Stop only the child owned by the currently pending case.
    --@param none Captures the process slot.
    --@return nil No return value.
    --@effect Marks the result and requests termination of this job.
    local cancel = sched.after(seconds * 1000, function()
        expired = true
        native.proc_kill(id)
    end)
    local code = sched.wait(key)
    cancel()
    sched.off("proc", id)
    return code, expired, table.concat(chunks)
end

-- Give every display scenario its own isolated data directory and fresh native host.
--@param row table Selected test with fixed arguments.
--@param image string Matched display.exe bytes.
--@param result table Destination for reproduction details.
--@return string Captured log.
--@effect Creates the private host, runs one child and records its verdict.
--@error Rejects an occupied staging directory, invalid fixture or unavailable process.
local function check(row, image, result)
    local exe, flags = host, ""
    if row.kind == "display" then
        result.evidence = "build/display-" .. run .. string.format("%04x", #results)
        assert(not native.fs_stat(result.evidence) and native.fs_mkdir(result.evidence), "occupied fixture")
        exe = result.evidence .. "/lua.exe"
        assert(native.fs_write(exe, image, true))
    end
    if row.kind ~= "unit" then
        local isolate = row.kind == "private" and "'.',true" or "'.'"
        flags = ' -e "require(\'yaca.test\').isolate(' .. isolate .. ')"'
    end
    local target = (row.kind == "desktop" or row.kind == "private") and (" " .. program) or ""
    local line = exe:gsub("/", "\\") .. " -E" .. flags .. " test/" .. row.script .. ".lua" .. target .. " " .. row.args
    local code, expired, log = execute(line, row.seconds)
    if row.kind == "display" then native.fs_remove(exe) end
    if row.id == "package" and native.fs_stat(row.args) then result.evidence = row.args end
    if row.id == "legacy-package" and native.fs_stat(row.args) then result.evidence = row.args end
    result.code = code
    result.state, result.reason = verdict.classify(code, expired, log, row.checkpoint)
    return log
end

-- Run the selected plan in order. Continue after a failure and make every unverified case visible.
--@param none Uses the fixed catalog, an optional case id or group and a unique report directory.
--@return nil No return value.
--@effect Writes report.json, summary.txt and per-case logs, then exits with a failing code unless all pass.
--@error Propagates preflight or report errors to the suite failure handler.
local function run_checks()
    local image = preflight()
    local system = ("Windows %d.%d.%d %s %s %s"):format(osinfo.major, osinfo.minor, osinfo.build,
        osinfo.service_pack, osinfo.server and "Server" or "Workstation", osinfo.wow64 and "WOW64" or "x86")
    print(system, "Report " .. folder .. "/report.json  SHA256 " .. report.sha256)
    local lines = { system, "SHA256 " .. report.sha256 }
    for _, row in ipairs(cases) do
        if selected(row) then
            local label = row.id .. "  " .. row.title .. "  " .. row.args
            local result = { id = row.id, title = row.title, args = row.args, script = row.script,
                state = "RUNNING", log = folder .. "/" .. row.id .. ".log", replay = command .. " " .. row.id }
            results[#results + 1] = result
            save("RUNNING")
            print(("[%d/%d] %s"):format(#results, report.total, label))
            io.stdout:flush()
            local start = native.now_ms()
            local ok, log = pcall(check, row, image, result)
            result.ms = (native.now_ms() - start) & 0xffffffff
            if not ok then result.state, result.reason, log = "BLOCKED", tostring(log), tostring(log) end
            assert(native.fs_write(result.log, log))
            local text = ("%s %d ms  %s"):format(result.state, result.ms, label)
            if result.state == "PASS" then
                report.passed = report.passed + 1
            else
                report.failed = report.failed + 1
                text = text .. "\n  " .. result.reason .. "\n  Log " .. result.log .. "\n  Retry " .. result.replay
                if result.evidence then text = text .. "\n  Evidence " .. result.evidence end
            end
            lines[#lines + 1] = text
            print(text)
            io.stdout:flush()
            save("RUNNING")
        end
    end
    assert(#results == report.total and report.total > 0)
    local summary = ("%d/%d passed, %d failed or unverified"):format(report.passed, report.total, report.failed)
    print(summary, folder)
    assert(native.fs_write(folder .. "/summary.txt", summary .. "\n" .. table.concat(lines, "\n") .. "\n"))
    save(report.failed == 0 and "PASS" or "FAIL")
    native.ui_quit(report.failed == 0 and 0 or 1)
end

-- Retain a failed preflight or harness crash independently of individual test assertions.
--@param message string Error and traceback from the coordinator.
--@return nil No return value.
--@effect Records a blocked run and exits with status 2 even if the report disk is unavailable.
local function abort(message)
    report.error = message
    io.stderr:write("BLOCKED  ", folder, "\n", message, "\n")
    pcall(save, "BLOCKED")
    native.ui_quit(2)
end

assert(not native.fs_stat(folder) and fs.mkdirs(folder))
native.ui_init()
native.events_set_handler(sched.dispatch)
sched.spawn(run_checks, abort)
os.exit(native.ui_run())
