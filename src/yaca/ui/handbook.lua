--[[
Author: WaterRun
Date: 2026-12-13
File: handbook.lua
Description: Bilingual offline field reference. Tool signatures, connection presets, reasoning levels and command examples are derived from the same registries used for live requests.
]]

local tools = require("yaca.agent.tools")
local catalog = require("yaca.providers.catalog")
local commands = require("yaca.commands")
local json = require("yaca.json")
local ink = require("yaca.ui.ink")
local M = {}

-- Insert one numbered chapter while keeping the unnumbered group title separate from navigation.
--@param book table Destination list for a single guide section.
--@param title string Localized concise topic.
--@param body string Markdown text assembled from public, static information.
--@return nil No return value.
--@effect Appends a topic with independent reading state.
local function add(book, title, body)
    book[#book + 1] = { title = (#book + 1) .. ". " .. title, body = body, figures = {} }
end

local examples = {
    list = { "目录清单", "Directory listings", { path = "reports", depth = 2 },
        "列出 reports 和下一层子目录，按日期找出可能属于上周的报表。只报出候选文件。",
        "List reports and its immediate subfolders. Identify last week's candidate reports by date. Give names only.",
        "先用一层了解规模，再对一个有关的子目录增加深度。目录名后有反斜杠。修改时间用于筛选，不能单凭它断定文件内容属于哪一天。",
        "Inspect one level to get your bearings. Increase depth only for a promising branch. A trailing backslash identifies a folder. Modification time narrows the candidates but does not establish the reporting period.",
        "若结果被截短，缩小到具体子目录。网络盘不可用时先检查盘符和连接，空清单与读取失败是两种情况。",
        "A truncated listing calls for a narrower path. Check the drive or connection if a share is unavailable. Distinguish a successful empty result from a failed enumeration." },
    read = { "按行读取", "Reading by line", { path = "backup.log", offset = 30, limit = 15, encoding = "GBK" },
        "用 GBK 查看 backup.log 第 30 至 44 行。摘出第一个错误和它前面的操作。给出行号。",
        "Read lines 30 through 44 of backup.log as GBK. Quote the first error and the preceding operation with line numbers.",
        "offset 从 1 算起。若第 30 行已经是错误的后半段，请从第 20 行重读。遇到续读位置，应从提示的位置接着读。原文中的行号和工具加在左边的行号可能不同。",
        "Offsets begin at 1. If line 30 begins in the middle of a failure, go back to line 20. Follow the reported continuation offset for the next batch. Distinguish line numbers added by the tool from numbers in the file.",
        "单行过长时只显示开头。若一份 JSON 挤在一行，改用有限长度的 Lua 解析，先报告文件大小和解析是否完整。",
        "Very long lines are abbreviated. For a single-line JSON document, check its size and use bounded Lua parsing. State whether the whole document was examined." },
    search = { "搜索内容与名称", "Searching names and text", { path = "logs", mode = "content", glob = "*.log", query = "denied" },
        "在 logs 下的 .log 文件里找 denied。列出命中行、所属文件和跳过的文件数。",
        "Find denied in .log files below logs. Give matching lines, filenames and the skipped count.",
        "查内容用 content，找文件名用 name。先用普通文字，确需匹配变化的数字时再选 Lua 模式。Lua 模式与常见正则表达式的转义写法不同。例如一串数字写作 %d+。",
        "Use content for file contents and name for filenames. Start with plain text. Lua patterns have their own escaping rules. A sequence of digits is written %d+.",
        "内容搜索跳过超过 2 MiB 的文件。没有匹配时仍要核对跳过数、通配符和文字编码。若已知文件很大，直接分段读。",
        "Content searches skip files over 2 MiB. A negative result needs the skipped count, filename filter and encoding. Read a known large file in sections." },
    write = { "写出新文件", "Writing a new file", { path = "findings.txt", content = "Source: backup.log\r\nResult: access denied\r\n", encoding = "UTF-8" },
        "在练习目录写 findings.txt。若文件已存在就停下。只写已核实的两项，写完读回。",
        "Create findings.txt in the practice folder. Stop if it exists. Write only the two established facts and read it back.",
        "write 接受完整内容。先说明文件是新建还是替换。对于已有文件，先读原件并核对编码和换行。局部改动宜使用 edit。",
        "write takes the complete contents. Decide whether the file is new or a replacement. For an existing file read the original and check its encoding and line endings. Use edit for a local change.",
        "若磁盘已满或目标只读，先保留草稿。重新选一个可写位置后再确认。写入成功只说明文件已保存，还需由使用它的程序重新读取。",
        "Keep the draft on a full disk or a read-only target. Choose a writable destination and confirm again. After saving, verify that the intended program accepts the file." },
    edit = { "精确替换", "Exact edits", { path = "sample.ini", old = "[Archive]\nRetry=2", new = "[Archive]\nRetry=4", all = false },
        "只改 Archive 节的 Retry 项。先展示将要替换的原文和替换后的结果。",
        "Change only Retry in the Archive section. Show the original and replacement first.",
        "旧文字须精确匹配。前导空格、制表符和大小写都要留意。若一项出现两次，可把节名或相邻两行包含在定位文字中。",
        "The original passage must match exactly. Check leading spaces, tabs and case. Include the section name or nearby lines when a value appears twice.",
        "匹配数为零时重新读文件。若文件刚被其他程序改写，以新内容为准重新安排。不要把 all 改成 true 来消除单处修改的歧义。",
        "Read the file again after a zero-match result. Another program may have changed it. Keep all false when a single replacement is intended." },
    rename = { "移动与改名", "Renaming and moving", { from = "test-report.tmp", to = "test-report.txt" },
        "确认 test-report.tmp 已关闭、test-report.txt 尚不存在，再为练习文件改名。完成后列出所在目录。",
        "Check that test-report.tmp is closed and test-report.txt does not exist. Rename the sample and list its folder.",
        "from 和 to 分别是原路径与新路径。若需同时移动目录和改名，请先核对两处位置的盘符、权限和已有文件。",
        "from is the source and to is the destination. When changing folders as well as names, check both drives, permissions and existing files first.",
        "目标已存在时操作失败。不要先删除目标。比较两份资料，视情况另取一个名称。跨卷迁移重要文件时，建议先复制并核对。",
        "An existing destination causes a failure. Keep it and compare the files before choosing a different name. For an important cross-volume move, copy and verify first." },
    delete = { "删除前的核对", "Before deletion", { path = "practice-only.tmp" },
        "只检查 practice-only.tmp 的路径和大小。等我核对后才办理删除。",
        "Inspect the path and size of practice-only.tmp. Wait for my decision before removing it.",
        "本例只用于可丢弃的练习文件。删除前核对完整路径、目录和备份。工具可处理单个文件或空目录。文件管理器里的回收站设置不能作为恢复保证。",
        "Use only a disposable sample. Verify the full path, directory and backup. This tool accepts a single file or an empty folder. Do not depend on the Recycle Bin for recovery.",
        "目录非空时先了解剩余文件。不要因操作失败而改用范围更大的命令。若要保留资料，选择取消，另作归档。",
        "Inspect the remaining files in a nonempty directory. Do not widen the operation because the first attempt failed. Cancel and archive any material you need to keep." },
    exec = { "CMD 命令", "CMD commands", { command = "dir /a:-d /b", cwd = ".", timeout = 30 },
        "用 CMD 在当前练习目录列出普通文件名。返回命令、工作目录和退出码。",
        "List file names in the practice folder using CMD. Report the command, directory and exit code.",
        "模型的 exec 是一次非交互运行。运行结束后，临时环境变量不会传到下一次调用。需要保留状态时，可在命令解释器页自行逐行试验。",
        "The model's exec tool makes a noninteractive invocation. Its temporary variables do not carry over to the next call. For a persistent manual session, use the terminal on the Shells page.",
        "命令有输出仍可能失败。查退出码和错误行。遇到要求键盘输入的命令，应停下来改用非交互参数或由自己操作。",
        "A command can print output and still fail. Check its exit code and error lines. If it waits for input, stop and choose a noninteractive form or run it manually." },
    powershell = { "Windows PowerShell", "Windows PowerShell", { command = "$Host.Version", cwd = ".", timeout = 30 },
        "请先报告 Windows PowerShell 版本。只使用这个版本已有的命令查看当前路径。",
        "Report the Windows PowerShell version first. Use commands available in that version to show the current location.",
        "Windows PowerShell 的可用版本随系统而异。先查看 $Host.Version，旧版未必有 $PSVersionTable。执行前先用 Get-Command 核对所需命令。",
        "Windows PowerShell varies across computers. Check $Host.Version first. Older versions may lack $PSVersionTable. Verify required commands with Get-Command.",
        "出现找不到命令时，检查实际启动的是 powershell.exe 还是 pwsh.exe。对于普通文本检查，也可改用内置读取和 Lua。",
        "If a command is missing, check whether powershell.exe or pwsh.exe started. Plain text work may be possible with built-in file tools and Lua." },
    pwsh = { "新版 PowerShell", "PowerShell (pwsh)", { command = "Get-ChildItem -LiteralPath . | Select-Object -First 5 Name,Length", cwd = ".", timeout = 30 },
        "先核对 pwsh 路径和版本，再列出当前目录中前五项的名称与大小。",
        "Check the pwsh path and version, then show names and sizes for the first five entries in this folder.",
        "pwsh 与 Windows PowerShell 可以并存。参数中的竖线在当前 PowerShell 进程内传递对象。只选择要看的属性，可以减少无关的输出。",
        "pwsh and Windows PowerShell can coexist. Pipeline stages pass objects within the same process. Select the properties you want to keep output short.",
        "可执行文件可能由其他软件随附。路径改变后请在设置中重新核对。不要假定另一台机器也有相同的模块或版本。",
        "Another application may supply the executable. Check its path after an update. Other computers may have different modules and versions." },
    lua = { "内置 Lua", "Built-in Lua", { code = "local a = {12,5,18}\nlocal n = 0\nfor _, v in ipairs(a) do n = n + v end\nprint(n)" },
        "用内置 Lua 核对三项数量 12、5、18 的合计，给出脚本和结果。不要读取其他资料。",
        "Use built-in Lua to check the sum of 12, 5 and 18. Show the script and result without reading other data.",
        "结果应为 35。一次调用适合完成一项有限的计算。两次模型调用之间不保留 Lua 变量。文件操作使用 fs，所需扩展库须在设置中启用。",
        "Expect 35. Complete a bounded calculation in one invocation. Lua variables do not persist between model tool calls. Use fs for files and enable any required optional libraries in settings.",
        "若达到时间或指令限制，先减少输入规模，确定计算会正常结束。语法检查只能找出语法错误，不能判断公式是否正确。",
        "If a time or instruction limit is reached, reduce the input and check that the algorithm terminates. A syntax check cannot verify the formula." },
    ssh = { "SSH 远程命令", "SSH remote command", { target = "reports", command = "pwd", timeout = 30 },
        "在已经配置的 reports 别名上只查看当前目录。请把远端系统与本机分开说明。",
        "Show the current remote directory on the configured reports alias. Separate remote observations from local ones.",
        "这里假定 reports 是已获准使用的类 Unix 测试主机。先核对主机、账号和指纹。Windows 远端使用与那台主机解释器相符的命令。",
        "This example assumes an authorized Unix-like test host. Check host, account and fingerprint first. On a Windows host, choose syntax appropriate to the remote interpreter.",
        "主机指纹改变时暂停连接并向管理员核实。超时不能证明命令没有执行。重新尝试前先确认远端状态。",
        "Stop on a changed host fingerprint and verify it with the administrator. A timeout does not prove a command never ran. Check remote state before retrying." },
    rdp = { "远程桌面", "Remote Desktop", { target = "desk" },
        "请为我打开已保存的 desk 远程桌面，等我自己登录。不要代填口令。",
        "Open the saved desk Remote Desktop connection. Wait for me to sign in. Do not enter a password.",
        "rdp 启动 Windows 的远程桌面客户端。登录和屏幕操作由使用者完成。工具不能读取远端画面，也不能从启动成功推断已经登录。",
        "rdp starts the Windows Remote Desktop client. You sign in and operate the desktop. The tool cannot see the remote screen or infer a successful sign-in from a launch.",
        "若客户端未出现，检查本机是否具备远程桌面客户端以及别名的类型。请勿把口令写进对话或连接的附加说明。",
        "If no window appears, check the local client and alias type. Keep passwords out of the chat and the extra instructions for the connection." },
    yaca = { "让模型查看 yaca", "Inspecting yaca", { action = "view" },
        "先用 yaca 工具查看允许的动作，再读当前页和标签列表。告诉我当前是哪一页。不要修改设置。",
        "Use the yaca tool to inspect available actions, the current view and the tab list. Identify the page. Leave settings unchanged.",
        "status 表示发起请求的对话，view 表示当前显示的页面。两者在打开设置、导引或工具时可以不同。要操作某一行，应先读相应列表。",
        "status describes the requesting chat. view describes the visible page. They can differ while settings, the guide or a utility is open. Read the corresponding list before using a position.",
        "若返回动作不可用，检查设置中的应用访问级别和当前对话权限。只读访问可用于调查。需要用户决定的操作应由用户完成。",
        "If an action is unavailable, check application access and conversation permissions. Read-only access is useful for inspection. The user must make approval decisions." },
}

local fields = {
    command = "交给所选解释器的命令", code = "本次运行的 Lua 源码", target = "已经配置的连接别名",
    timeout = "等待秒数，超时后检查实际结果", cwd = "运行命令的目录", query = "要找的文字、名称或模式",
    path = "工作目录下的相对路径或绝对路径", depth = "列出几层，范围为 1 至 3",
    offset = "起始行号，从 1 开始", limit = "本次读取的最多行数", old = "必须找到的原文", new = "替换后的原文",
    all = "是否替换全部匹配处", content = "文件的完整新内容", from = "原文件或目录名", to = "新文件或目录名",
    encoding = "无签名文件的文字编码", mode = "按文件内容或文件名查找", glob = "限制文件名的通配符",
    lua_pattern = "按 Lua 模式解释查询", action = "当前对话可用的应用操作", value = "操作所需的名称、序号或取值",
}

-- Generate parameter lists from the actual public schemas, without displaying an account or a command result.
--@param target table Advanced guide.
--@param zh boolean Whether to use Chinese explanations.
--@return nil No return value.
--@effect Adds one worked example for each tool known to the installed program.
local function tool_pages(target, zh)
    for _, id in ipairs(tools.ORDER) do
        local spec, example = tools[id], assert(examples[id])
        local required, keys = {}, {}
        for _, key in ipairs(spec.parameters.required or {}) do required[key] = true end
        for key in pairs(spec.parameters.properties) do keys[#keys + 1] = key end
        table.sort(keys)
        local rows = { zh and "## 请模型办理" or "## Request", "", "> " .. example[zh and 4 or 5], "",
            example[zh and 6 or 7], "", zh and "## 查看操作参数" or "## Checking the arguments", "",
            "~~~json", json.encode(example[3]), "~~~", "" }
        for _, key in ipairs(keys) do
            local property = spec.parameters.properties[key]
            local needed = required[key] and (zh and "必填" or "required") or (zh and "可选" or "optional")
            local detail = zh and fields[key] or property.description
            rows[#rows + 1] = "- `" .. key .. "` (" .. property.type .. ", " .. needed .. ")  "
                .. (detail or (key == "action" and "An operation available in this chat." or "The action's argument."))
        end
        rows[#rows + 1] = zh and "\n## 怎样复查\n" or "\n## Checking the result\n"
        rows[#rows + 1] = example[zh and 8 or 9]
        add(target, id .. "  ·  " .. example[zh and 1 or 2], table.concat(rows, "\n"))
    end
end

local commands_by_task = {
    { "管理一次任务", "Managing a turn",
        { "ask", "What does this error mean?", "另开随问。主任务会继续。随问不承担改变原任务方向的作用。", "Ask separately while the main job continues. Give changes to the job in its own chat." },
        { "stop", "", "中止当前任务。看到停止状态后，查看最后一次工具调用的结果。", "Stop the current task. When it stops, inspect the last tool result." },
        { "resume", "", "从可继续的记录发出下一次请求。中断发生在写入期间时先查磁盘。", "Continue a resumable record. Check the disk first if a write was interrupted." },
        { "compact", "", "为长对话整理摘要。任务忙或记录很短时不能办理。", "Produce a summary for a long chat. Wait until idle and enough history exists." },
        { "status", "", "在下方核对模式、模型、思考等级和所在标签的序号。", "Inspect the current mode, model, reasoning effort and tab number." } },
    { "保留与查找对话", "Keeping and finding chats",
        { "new", "", "开启独立标签。原有草稿仍在先前的标签中。", "Start a separate chat while retaining the old draft." },
        { "rename", "June backup", "改名后先核对新标题。任务进行中可能要等到下一次保存。", "Check the new title after renaming. A busy chat can wait for its next save." },
        { "mark", "", "切换书签。已经标记时再次执行将取消标记。", "Toggle a bookmark. A second invocation removes it." },
        { "recent", "2", "打开按最近次序列出的第 2 条对话。编号按最近活动计算，书签另有手工顺序。", "Open the second chat by recent activity. The manual bookmark order is separate." },
        { "history", "backup", "在所有记录中查找包含 backup 的标题、路径或编号。清空查找框恢复列表。", "Filter the complete list by title, path or identifier. Clear the field to restore the list." },
        { "marked", "backup", "只在标记的对话中筛选。移动筛选结果不会交换没有显示的条目。", "Search only bookmarked chats. Hidden entries keep their order when filtered results move." },
        { "copy", "", "复制当前对话最近一条答复。若要较早的消息，使用名称行右侧的复制按钮。", "Copy the latest answer. For an older message use the copy icon on its speaker line." },
        { "preview", "", "用独立阅读页查看最近的答复，可单独调整缩放。", "Read the latest reply on a separate page with independent zoom." } },
    { "连接与思考等级", "Models and reasoning",
        { "model", "2", "选择列表中的第二条已保存连接。只有一个连接时，先不带数字打开列表。", "Use saved connection two. Omit the number to inspect the list first." },
        { "effort", "high", "选择高思考等级。可以使用的级别由当前型号决定，缺少时查看下拉项。", "Select high effort when available. Check the model's list for supported values." },
        { "test", "", "向选定服务发出小型测试。能收到文字答复后，再另外检查工具能力。", "Send a small connection test. Verify tool use separately after receiving a text reply." },
        { "remote", "", "打开远程连接设置。填写别名不会自动连接远端。", "Open remote settings. Entering an alias alone does not start a connection." },
        { "shells", "", "打开解释器页面。核对可用状态、顺序和完整路径。", "Open the interpreter page. Check availability, order and executable paths." } },
    { "更改操作范围", "Selecting a permission mode",
        { "readonly", "", "在工作目录内检查。先用它确认需要改动的对象。", "Inspect the workspace first and identify the object that may need changing." },
        { "std", "", "回到标准权限。写入和命令等操作需要独立判断。", "Return to standard permissions with independent review for writes and commands." },
        { "user", "", "使用自己保存的权限表和附加说明。先看工作目录外的规则。", "Apply the saved matrix and extra instructions. Review the outside-workspace rule." },
        { "yolo", "", "选择宽松模式前先核对备份和目录。会按设置请求确认。", "Check scope and backups before selecting the permissive mode. A confirmation may appear." },
        { "permissions", "", "查看当前对话可以办理的操作和限制。", "Review the actions and limits for this conversation." },
        { "modes", "", "更改以后采用的默认模式、顺序、提示词风格和等待时间。", "Set the default mode, ordering, task style and review interval." } },
    { "切换标签与目录", "Tabs and locations",
        { "workspace", "", "查看已登记目录及各自的对话。核对完整路径后再使用。", "Inspect registered folders and their chats. Verify the full path before using one." },
        { "addfolder", "", "添加现有目录或明确创建最后一级文件夹。取消不会更换工作目录。", "Register an existing directory or explicitly create its last component. Cancel to keep the old folder." },
        { "sidebar", "", "显示或收起导航栏。窗口太窄时先加宽窗口。", "Toggle navigation. Widen the window if there is not enough room." },
        { "tab", "2", "按标签栏显示的次序切到第 2 页，序号从 1 开始。", "Select the second tab. Positions begin at one." },
        { "next", "", "使用下一个标签。适合在两个项目间核对结果。", "Visit the following tab to compare work in two projects." },
        { "prev", "", "回到前一个标签。切换不会重新发送任务。", "Visit the previous tab without resubmitting a task." },
        { "move", "1", "把当前标签移到首位。先记住需要保留的标签标题。", "Move the active tab to the first position. Identify it by title before moving." },
        { "follow", "", "回到答复末尾并继续跟随新内容。若需摘录，先复制选区。", "Return to the end and follow new output. Copy a selected excerpt first." } },
    { "打开本机工具", "Opening local utilities",
        { "editor", "", "用内置编辑器打开文本，检查行号和编码。", "Open the text editor and check line numbers and encoding." },
        { "markdown", "", "选取本机 Markdown 文件。原文和阅读视图使用同一份资料。", "Choose a Markdown file. Source and rendered views use the same local contents." },
        { "lua", "", "打开脚本编辑区。先核对工作目录，再检查语法和运行。", "Open the script editor. Check the working folder before syntax checking and running." },
        { "git", "", "查看当前目录的仓库资料。若找不到，确认打开的是正确的工作树。", "Inspect the local repository. If absent, verify the workspace." },
        { "zip", "", "打开解压工具，核对归档内容和目标目录后再解压。", "Review an archive and its destination before extracting." },
        { "data", "", "通过资源管理器查看程序数据文件夹。复制整份资料前先退出程序。", "Inspect the data folder in Explorer. Exit before making a complete copy." },
        { "config", "", "在内置编辑器查看配置。注意连接段可能包含敏感资料。", "Inspect configuration in the built-in editor. Connection sections may contain sensitive information." } },
    { "查阅设置和说明", "Preferences and help",
        { "settings", "", "打开常规设置。检查托盘、日期、时间和最近条数。", "Open General to check the tray, date, clock and recent count." },
        { "appearance", "", "预览字体和字号，选择明暗切换的办法。", "Preview text size, choose fonts and set the appearance schedule." },
        { "theme", "time", "采用时间模式。也可把 time 换成 dark 或 light。", "Use scheduled switching. Substitute dark or light for a fixed palette." },
        { "input", "", "调整发送优先级和换行按键。拖动后查看底部提示。", "Change send priorities and newline keys. Check the hint below the editor." },
        { "backup", "", "检查备份目录和同步状态。仅勾选自动备份不能证明已有副本。", "Check the target and synchronization state. Enabling backups alone does not verify a copy." },
        { "updates", "", "查询版本，查看发布时间。下载和替换由自己办理。", "Look up releases and publication dates. Download and replace the program yourself." },
        { "commands", "model", "按关键字筛选命令。省略关键字查看全部。", "Filter the command list. Omit the keyword to see every entry." },
        { "help", "", "打开这份导引。左边搜索框可同时检索两个部分。", "Open this guide. The search field covers both sections." },
        { "keys", "", "查看依当前设置列出的按键。修改发送顺序后可在这里复核。", "Show keys for the current settings. Verify them after reordering send actions." },
        { "about", "", "核对版本、打包时间、Lua 版本和数据位置。", "Check the version, packaging time, Lua version and data location." },
        { "credits", "", "查看项目致谢和许可资料。从第三方声明返回原页继续阅读。", "Read the credits and licenses. Return from notices to the previous reading position." } },
}

-- Build a task-oriented command directory with examples adapted to the current prefix.
--@param book table Introductory pages.
--@param zh boolean Whether the guide is Chinese.
--@param prefix string Current command prefix.
--@return nil No return value.
--@effect Adds command chapters while preserving their original grouping.
local function command_pages(book, zh, prefix)
    for _, section in ipairs(commands_by_task) do
        local body = {}
        for i = 3, #section do
            local entry = section[i]
            if commands.records[entry[1]] then
                local sample = prefix .. entry[1] .. (entry[2] == "" and "" or " " .. entry[2])
                body[#body + 1] = "## `" .. sample .. "`\n\n" .. entry[zh and 3 or 4]
            end
        end
        add(book, (zh and "命令 · " or "Commands · ") .. section[zh and 1 or 2], table.concat(body, "\n\n"))
    end
end

local advice = {
    { "卡片下方的示例名和请求使用的模型标识可能不同。连接测试和用量都以保存的标识为准。遇到工具连续调用中断，应同时核对模型名和思考等级。切换服务地址后请用新对话复查。",
      "A card can show a descriptive example while requests use a service identifier. Check the saved identifier and reasoning effort when investigating a broken tool sequence. Recheck in a fresh chat after changing the endpoint." },
    { "先用普通型号核实账号，再比较高速型号。两次应使用同一问题和相同输出限制。若一个可用而另一个返回权限错误，先核对该账号可以使用的型号。",
      "Verify the account with a standard model before comparing a high-speed variant. Use the same request and output limit for both. Check model entitlement if one works and another returns an access error." },
    { "此预设使用 Chat Completions。部分网关只提供其他协议，不能只凭模型名称判断接口兼容性。先用简短文字，再查一次目录，最后才试图片，便于查清失败在哪一步。",
      "This preset uses Chat Completions. Some gateways support other protocols only. Test a short text, a directory listing and finally a picture to locate the failing step." },
    { "Claude 预设使用 Messages 接口。卡片名称的小数点和实际型号中的连字符可能不同。自定义网关若提供的是兼容 Chat Completions 的服务，请按网关要求选协议。",
      "The Claude preset uses Messages. The model identifier may use hyphens where the card shows a decimal point. Choose the protocol your gateway actually offers for a custom connection." },
    { "此处使用兼容接口。经代理转接时注意工具结果能否继续送到同一个模型。如果能回答文字却不能继续工具调用，先对照直连接口和网关的返回字段。",
      "This preset uses a compatible endpoint. Check whether tool results can be returned to the same model through a proxy. When ordinary text works but tool continuation fails, compare the gateway with a direct connection." },
    { "先核对版本号中的小数点和连字符。如果选择了高思考等级，先用一个有已知答案的小问题测量首个输出的等待时间，再调整超时值。",
      "Check dots and hyphens in the identifier. Before increasing a timeout at high reasoning effort, measure the first output delay with a small question whose answer you know." },
    { "确认密钥所属的平台和服务地区，再选型号。M 系列的大小写、连字符和版本后缀都是标识的一部分。若只能在另一地区使用，请另建连接，以便同时保留原设置。",
      "Match the key to its platform and region before choosing the model. Keep the case, hyphens and version suffix of the M-series identifier. Use another connection to keep both regions available." },
    { "国内服务和国际服务使用各自的密钥。想比较思考开关的影响时，先核实是同一地区、同一型号。没有某一等级时，保留默认设置即可。",
      "Use the key issued for the selected service. Compare thinking settings on the same model and in the same region. Leave the default when an effort level is unavailable." },
    { "此处集中列出千问系列。若服务商给了业务空间专用地址，请在相应的地域填写业务空间 ID。需要接入其他厂商的模型时，可查看阿里云百炼一节。",
      "This group lists Qwen models. For a workspace-specific address, enter your workspace ID in the matching region. See Alibaba Cloud Bailian for models from other providers." },
    { "Kimi 开放平台和 Kimi Code 各用各的密钥。K2.8 Preview 选择 kimi-for-coding。重新打开连接时，确认服务地区、主机和型号三者相符。切换主机后重新填写对应密钥。",
      "The Kimi platform and Kimi Code use separate keys. For K2.8 Preview select kimi-for-coding. On reopening a connection, check its region, host and model. Enter the matching key after changing hosts." },
    { "用厂商名和型号片段共同筛选，例如输入 Google flash。筛选时第一行可能是保留的原选择。先看实际选中项，再进行测试。带星号的型号需要另外核对兼容接口的工具能力。",
      "Combine publisher and model fragments in the filter, for example Google flash. The first row may retain the current model. Check the actual selection before testing. Models marked with a star need a separate tool-compatibility check." },
    { "先确定计费所在的地域。业务空间 ID 只填域名最前面的标识，无需粘贴整个网址。此处列出的其他厂商型号以百炼接口所需名称为准。专用订阅接口应按服务说明配置。",
      "Identify the billing region first. Enter only the workspace identifier, not the complete URL. Other providers' models here use Bailian identifiers. Configure dedicated subscription endpoints according to their service instructions." },
}

-- Present published defaults from the installed catalog. Never read a saved key or contact a provider.
--@param book table Destination for model selection pages.
--@param zh boolean Whether to display the local Chinese captions.
--@return nil No return value.
--@effect Adds one searchable page per provider, including its regions and compatible identifiers.
local function providers(book, zh)
    for i, provider in ipairs(catalog.rows) do
        local defaults = catalog.defaults(i)
        local rows = { advice[i][zh and 1 or 2], "", zh and "## 接口与地区" or "## Endpoints and regions", "",
            "`" .. defaults.protocol .. "`", "", "~~~text", defaults.endpoint }
        local regions = catalog.regions(i, defaults.model, defaults.endpoint)
        for region = 2, #regions do
            rows[#rows + 1] = catalog.destination(i, defaults.model, region, "workspace-id")
        end
        if i == 10 then
            rows[#rows + 1] = catalog.destination(i, "kimi-for-coding", 1)
            rows[#rows + 1] = catalog.destination(i, "kimi-for-coding", 2)
        end
        rows[#rows + 1] = "~~~"
        rows[#rows + 1] = zh and "\n## 随程序提供的型号\n" or "\n## Models in this build\n"
        rows[#rows + 1] = zh and "上下文一栏为选中型号时的初始设置。实际额度、图片和工具支持由服务商及账号决定。\n"
            or "Context is the starting setting in the editor. Service and account limits, tool availability and picture support can differ.\n"
        rows[#rows + 1] = zh and "| 模型标识 | 上下文 | 思考选项 |" or "| Model ID | Context | Reasoning |"
        rows[#rows + 1] = "|---|---:|---|"
        for _, name in ipairs(catalog.models(i)) do
            local _, _, check = catalog.describe(i, name)
            defaults.model = name
            local levels = catalog.efforts(defaults)
            rows[#rows + 1] = "| `" .. name .. "`" .. (check and " ★" or "") .. " | " .. catalog.context_size(i, name)
                .. " | " .. table.concat(levels, ", ") .. " |"
        end
        add(book, (zh and "模型 · " or "Models · ") .. (zh and provider.zh or provider.title), table.concat(rows, "\n"))
    end
end

-- Document the aliases accepted by this installation in the code editor and Markdown reader.
--@param book table Destination chapter list.
--@param zh boolean Whether to display Chinese.
--@return nil No return value.
--@effect Includes a literal syntax example and one row per family of related lexers.
local function languages(book, zh)
    local rows = { zh and "在正文中，用一对反引号标记命令或文件名。多行程序前后各用一行三个反引号，第一行紧接语言名。也可用三个波浪号。结束标记单独放在一行。"
        or "Put a single pair of backticks around an inline command or file name. Start a block with three backticks followed by a language name. Put the closing fence on its own line. Three tildes are also accepted.",
        "", "~~~~text", "```ini", "[Interface]", "SystemTray=1", "```", "~~~~", "",
        zh and "阅读时可见下面的效果。代码中的大小写、缩进和空行保留。" or "The same passage appears below, retaining case, indentation and blank lines.",
        "", "~~~ini", "[Interface]", "SystemTray=1", "~~~", "",
        zh and "## 语言标记和文件扩展名\n" or "## Language tags and file extensions\n",
        zh and "按相近的注释和文字规则分组。高亮提供阅读线索，不能用来判定语法或程序能否运行。未识别的名称仍保留代码块。很长的行或文件可能只显示原文。\n"
            or "Related formats share basic comment and token rules. Coloring aids reading. It does not validate syntax. Unrecognized tags retain a code block. Very large files or lines may use plain text.\n" }
    for _, family in ipairs(ink.languages()) do
        rows[#rows + 1] = "- `" .. family[1] .. "`   " .. family[2]
    end
    add(book, zh and "代码块与语言标记" or "Code blocks and languages", table.concat(rows, "\n"))
end

-- Complete the two books with generated, offline reference material.
--@param basic table Introductory chapters, including the illustrated manual.
--@param advanced table Additional lessons on storage, execution and recovery.
--@param zh boolean Select Chinese captions.
--@param prefix string Active local command prefix.
--@return nil No return value.
--@effect Appends exercises, command examples and detailed references to the supplied lists.
function M.extend(basic, advanced, zh, prefix)
    require("yaca.ui.practice").append(basic, zh)
    command_pages(basic, zh, prefix)
    require("yaca.ui.settings_book").append(advanced, zh)
    require("yaca.ui.diagnostics_book").append(advanced, zh)
    languages(advanced, zh)
    tool_pages(advanced, zh)
    require("yaca.ui.operations_book").append(advanced, zh)
    providers(advanced, zh)
end

return M
