--[[
Author: WaterRun
Date: 2026-12-13
File: settings_book.lua
Description: Field-by-field examples of portable preferences and local checks. Examples are illustrative and never read the user's configuration.
]]

local M = {}

local groups = {
    { "Interface", "窗口与托盘", "Window and tray", "常规", "General",
        { "SystemTray", "0", "1", "显示托盘图标。它决定能否选择关闭时收入托盘。", "Show the notification icon and the associated close choices.",
            "启用后先查任务栏的隐藏图标区。若 Explorer 刚刚重新启动，先等图标重新出现，再把窗口收到托盘。", "Look among hidden icons as well as visible ones. After Explorer restarts, allow the icon to reappear before hiding the window." },
        { "CloseToTray", "0", "1", "选择窗口右上角关闭按钮的行为。托盘关闭时不采用这一项。", "Choose the action of the window close button. This preference is inactive when the tray is off.",
            "先在空白对话试一次，点击图标还原。再用文件菜单中的退出结束程序。若关闭后仍在后台工作，检查这两项。", "Try it from a blank chat and restore by clicking the icon. Use Exit on the File menu to quit. Check both tray settings if yaca stays active after closing the window." },
        { "ConfirmExit", "0", "1", "即使没有未完成的工作，退出前也要求确认。", "Ask for confirmation even with no unfinished work.",
            "把窗口收到托盘不会退出。想试退出提醒，请选择退出并在提示中选择否。关闭此项后仍会检查任务和草稿。", "Hiding in the tray does not quit. To test the prompt choose Exit, then decline. Running jobs and drafts are checked even with this setting off." },
        { "Navigation", "1", "0", "记录导航栏的显示选择。极窄窗口会暂时让出导航栏的位置。", "Remember whether navigation should be visible. Narrow windows can temporarily hide it.",
            "先加宽窗口，再按 Ctrl+B。若当前是设置页，先切回对话。隐藏导航栏不会清除工作树和标记。", "Widen the window and press Ctrl+B. If Settings is open, return to a chat first. Hiding navigation retains the workspace tree and bookmarks." } },
    { "Interface", "工作树与列表", "Tree and lists", "常规", "General",
        { "RecentCount", "12", "20", "列出多少条最近使用的普通对话，可选 1 至 100。上方标记条目单独保留。", "Number of ordinary recent chats, from 1 to 100. Marked chats keep their own places at the top.",
            "设为 1 后标记另一条旧对话，检查列表。要查找超过限制的旧条目，打开全部对话再输入标题或目录。", "Set it to 1 and mark an older chat to check the list. Open All chats and enter a title or location to reach records beyond the limit." },
        { "NavWidth", "224", "280", "导航栏申请的宽度。窗口不够宽时，程序优先给对话留出位置。", "Requested navigation width. The conversation keeps a minimum amount of room when the window is narrow.",
            "拖动竖向分隔线，放开后切换标签。将鼠标停在过长的名称或工作树节点上核对完整文字。", "Drag the vertical divider, release it and switch tabs. Point at a clipped label or tree node to inspect its full text." },
        { "RecentHeight", "0", "192", "零表示自动分配高度。非零值来自最近列表与工作树之间的分隔线。", "Zero selects automatic height. A nonzero value records the divider between the chat list and the tree.",
            "若实际高度小于记录值，检查可用的行数和树的剩余空间。收起工作树后可将较多位置留给对话。", "Actual height also depends on the row count and space needed for the tree. Collapse the tree to give more room to conversations." },
        { "Collapsed", "0", "4", "记录各栏的收起状态。工作树使用值 4，合并的对话栏使用值 3。", "Stores folded sections. The tree uses 4 and the combined chat section uses 3.",
            "旧版分别保存最近和标记栏。任一栏原来展开时，合并后仍能看到对话。不要靠改这个数值来删除条目。", "Older copies stored recent and marked sections separately. If either was open the merged list remains visible. This setting cannot delete any entries." } },
    { "Interface", "时间与外观", "Time and appearance", "外观", "Appearance",
        { "Theme", "time", "dark", "time 按本机时间切换，light 和 dark 固定使用一种配色。", "time follows the local clock. light and dark select a fixed palette.",
            "两枚滑块变灰时先检查是否选择时间模式。若正在使用 Windows 高对比度，系统配色优先。", "If the handles are gray, check whether the time mode is selected. Windows high contrast takes precedence." },
        { "LightStart", "07:15", "08:00", "浅色开始时间，使用 24 小时写法。时间轴上空格键切换当前滑块。", "Start of light hours in 24-hour notation. Space switches the active handle.",
            "要从八点起使用浅色，先用鼠标大致定位，再用左右键微调。确认文字已经显示 08:00 后再移到另一端。", "Drag near 08:00 and fine-tune with Left or Right. Check the displayed time before selecting the other handle." },
        { "LightEnd", "18:45", "19:30", "此刻开始使用深色。两个时刻可跨午夜，不能相同。", "Start of dark hours. The interval can cross midnight. The two times must differ.",
            "夜班若要 20:00 至次日 06:00 用浅色，可把开始设为 20:00、结束设为 06:00。午夜仍在浅色区间内。", "For a night shift, set the start to 20:00 and the end to 06:00. Midnight then belongs to the light interval." },
        { "Animate", "1", "0", "控制界面动画。远程桌面或绘图较慢时可关掉。", "Control interface animation. Try switching it off over Remote Desktop or on slow displays.",
            "重复拖动相同的标签并滚动同一段答复，比较指针响应和文字稳定性。动画设置不会改变模型的生成速度。", "Compare the same tab drag and scroll gesture before and after. Animation settings do not change the model's output rate." },
        { "HighContrast", "0", "1", "提高文字和控件边界的明暗差。", "Increase contrast between controls, text and the page.",
            "分别查看禁用项、输入框边界和已选行。若明暗模式不再起作用，还要检查 Windows 辅助功能中的系统设置。", "Check disabled items, edit borders and the selected row. If the palette stops following the theme, check Windows accessibility settings too." } },
    { "Interface", "文字与时钟", "Text and clock", "常规、外观", "General, Appearance",
        { "Language", "auto", "zh", "auto 采用 Windows 界面语言。可指定 zh 或 en。", "auto follows the Windows interface. Use zh or en to choose explicitly.",
            "切换语言后先看星号，再重新启动。语言不会改写工作文件，也不会翻译旧对话。需要模型换一种语言作答，请在消息中说明。", "Look for the star and restart. Changing the interface does not rewrite files or translate saved chats. Specify a reply language in the request itself." },
        { "TextScale", "100", "115", "正文相对字号为 80 至 150。先用预览行检查中文和英文字母。", "Relative text size from 80 to 150. Check both Chinese text and Latin characters in the preview.",
            "双击滑块可回到 100%。文档页自己的缩放另行调整。若只有一页的字号异常，先在该页点击百分数复位。", "Double-click the slider to restore 100%. Each document can have separate zoom. If only one page looks unusual, click the percentage on that page first." },
        { "PreferSans", "1", "0", "正文优先采用无衬线字体。选项随下次启动生效。", "Prefer a sans-serif face for ordinary text after the next start.",
            "检查中文、数字和标点是否完整。不同机器可用字体有差别。字形缺失时先排除系统字体不全的可能。", "Inspect punctuation, digits and Chinese text. Installed fonts vary across computers. Check for missing glyphs on the target system." },
        { "PreferMono", "1", "0", "代码优先使用等宽字体。普通状态说明使用界面字体。", "Prefer a fixed-width code face. Ordinary status descriptions use the interface font.",
            "用一段带缩进的代码和一行混合中英文的日志比较。切换后若不满意，改回本次启动的值，星号即消失。", "Compare an indented listing and a mixed-language log. Restore the value used at launch to remove the pending-change star." },
        { "Clock", "24", "12", "常规页的时钟写法。时间轴仍使用本地 24 小时刻度。", "Clock format in General. The schedule keeps its 24-hour local scale.",
            "核对中午和午夜的显示，注意 AM 和 PM。不要为改变显示写法而调整系统时区。", "Check noon and midnight and distinguish AM from PM. A display format change does not require a new time zone." },
        { "DateStyle", "1", "3", "可选年在前的两种写法、日月年或月日年。", "Choose either year-first format or put the day or month first.",
            "在常规页看示例日期。跨地区交接时写出四位年份，并注明日期中哪一段代表月份。", "Check the sample date. When exchanging notes internationally, write the full year and make the month unambiguous." } },
    { "Agent", "任务与应用访问", "Tasks and application access", "权限模式、常规", "Permission modes, General",
        { "DefaultMode", "Std", "Readonly", "新建或重新打开对话时采用的模式。在一段对话下方切换的是当前对话。", "Mode selected for new or reopened chats. The buttons below an existing chat affect that chat.",
            "先改成只读，再另开标签检查。不必为了临时调查而更改所有后续对话的默认设置。", "Choose read-only and open another tab to verify the change. A temporary investigation may require only the current chat's mode button." },
        { "PromptStyle", "Codewhale", "Pi", "改变任务的安排和答复重点。可以选择 Codewhale、DSH、OpenCode、Pi 或 CodeX。", "Select the approach to work and reporting. Choices are Codewhale, DSH, OpenCode, Pi and CodeX.",
            "比较风格时应保持模型、任务和权限相同。更改这里不会提供缺少的命令解释器或新账号。", "Use the same task, model and permissions when comparing styles. This choice does not supply missing programs or accounts." },
        { "ApplicationAccess", "control", "readonly", "控制模型是否可以查询或操作 yaca 本身。off 关闭，readonly 限于查询，control 提供允许的界面操作。", "off disables the application tool. readonly allows queries. control enables the permitted interface actions.",
            "先要求报告当前标签。再让模型解释拟议的操作。若只想核对状态，用查询级别即可。各类操作仍受权限规则限制。", "Ask for the current tab, then ask for an explanation of any proposed action. Query access is sufficient for inspection. Permission rules still apply." },
        { "ReviewSeconds", "36", "60", "一次独立判断的等待时间，范围 3 至 120 秒。", "Time allowed for one independent review, from 3 to 120 seconds.",
            "它与模型连接超时不同。若判断常因时间不足而需要人工处理，先查服务延迟，再调整等待时间。", "This differs from the model connection timeout. Check service latency before allowing more time for repeated manual fallbacks." },
        { "MaxSteps", "80", "40", "限制一次任务循环的模型请求轮数。一个答复可以提出几个操作。", "Limit model steps in a task loop. A single reply can propose several operations.",
            "任务总在相同位置停下时，先查最后几个工具结果。对于找不到文件、权限拒绝等情况，增加轮数通常不能解决原因。", "If the task stalls at the same point, read the last tool results. Increasing the limit rarely fixes a missing file or a denied operation." },
        { "ConfirmYolo", "1", "1", "选择 Yolo 时保留确认。", "Keep a confirmation when choosing Yolo.",
            "在陌生机器上开始工作前先核对默认模式和工作目录。即使只打算查看文件，也应确认解释器和写入权限的范围。", "Check the default mode and workspace before working on another machine. Even a viewing task deserves a review of command and write access." } },
    { "Permission.User", "五项权限", "Five permission rules", "权限模式", "Permission modes",
        { "Read", "allow", "allow", "列目录、读取和搜索工作目录中的资料。", "List, read and search working files.",
            "检查日志时通常只需这一项。读取结果可能送到模型，仍应先把不宜分享的材料移出练习目录。", "Often sufficient for checking logs. Results may be sent to the model. Keep private material out of the practice workspace." },
        { "Write", "review", "confirm", "新写、覆盖、精确修改和改名等操作的规则。", "Rule for writing, replacing, editing and renaming.",
            "从逐次确认开始比较容易了解会改动什么。检查目标路径和替换内容，不要只看文件名。", "Individual confirmations help you learn which changes are proposed. Inspect the full path and replacement text." },
        { "Delete", "confirm", "deny", "删除文件或空目录的单独规则。", "Separate rule for removing files or empty directories.",
            "禁止删除并不等同于禁止覆盖。若只需调查，还应检查写入以及命令和 Lua 两项。", "Blocking removal still permits other rules to allow replacement. For inspection, check both writes and command execution." },
        { "Shell", "review", "deny", "适用于系统命令、Lua 和需要执行程序的远程工具。", "Covers shell commands, Lua and remote tools that invoke programs.",
            "程序以当前 Windows 账号运行。命令可以有多个效果。要求模型说明每个参数和预期输出，再决定是否允许。", "Programs run with the Windows account's rights. One command can have several effects. Review arguments and expected results." },
        { "OutsideWorkspace", "review", "deny", "直接文件操作超出工作目录时的附加检查。", "Additional check for direct file operations outside the workspace.",
            "移动文件时同时核对来源和目的地。链接可能指向另一处目录。此项不能把任意命令或脚本限制在目录内。", "Check both paths when moving a file. A link may lead elsewhere. This rule cannot confine arbitrary scripts to a folder." } },

    { "Model", "连接身份与额度", "Connection and limits", "模型连接", "Model connections",
        { "Protocol", "openai", "anthropic", "选择请求和返回数据的格式。兼容 Chat Completions 时用 openai，Messages 使用 anthropic。", "Select the request and response format. openai selects Chat Completions and anthropic selects Messages.",
            "先确认服务商给的接口格式，再看模型名字。只改协议不会自动把任意网址变成另一种接口。", "Check the protocol supplied by the service before the model name. Changing this value alone cannot convert an arbitrary endpoint." },
        { "Endpoint", "", "http://127.0.0.1:8080/v1/chat/completions", "模型请求的目的地址。示例是本机回环地址，只有已经启动兼容服务时才可使用。", "Destination of model requests. The loopback example requires a compatible service already listening on this computer.",
            "核对协议、主机、端口和路径。在确认服务身份前不要填写凭据。更换主机后应使用对应的密钥。", "Check protocol, host, port and path before entering credentials. Use the matching key after changing hosts." },
        { "Name", "", "local-chat", "服务要求的精确标识。示例名称只作说明。", "Exact identifier expected by the service. The example name is illustrative.",
            "遇到型号不存在的错误时检查大小写、空格、连字符和区域。供应商网页展示名称可能不同于接口标识。", "On an unknown-model error, check region, case, spaces and hyphens. A marketing name can differ from the API identifier." },
        { "ContextWindow", "128000", "65536", "估算可用上下文时采用的容量。选择服务预设后初始值可能不同。", "Capacity used for estimating the context window. A service preset can supply a different initial value.",
            "不要按照历史文件大小设置此数。工具定义、以往结果和当前输入都要占用上下文。先核实账号可用的上限。", "The XML file size is not a suitable setting. Tools, prior results and new input all consume context. Check the account's limit." },
        { "MaxTokens", "0", "2048", "单次输出上限。零使用适配器或服务默认值。", "Output limit for a single response. Zero leaves the choice to the adapter or service.",
            "若总在一句话中间结束，查看是否报告达到长度限制。也要检查连接是否中断。单次上限与对话累计输出是两个数。", "For a reply ending mid-sentence look for a length warning and check for disconnection. This limit is separate from cumulative conversation output." },
        { "Count", "1", "2", "保存的连接位置数。第一条位于 Model，其他条目由设置页管理。", "Number of connection slots. The first uses Model. The settings page manages additional entries.",
            "不要只修改这个数字来增加连接。使用新增和保存，重新打开后检查每一项。移动顺序后，编号命令也随之变化。", "Use Add and Save to create connections. Reopen the list to verify them. Numbers used by commands follow the new order after rearrangement." } },
    { "Lua", "脚本运行条件", "Script execution", "Lua", "Lua",
        { "OfferTool", "1", "0", "是否向模型提供 Lua 工具。手工脚本编辑区另行使用。", "Whether to offer Lua to the model. The manual script editor is separate.",
            "关闭后开始一个新任务，要求先报告可用工具。旧对话中已经出现的 Lua 记录不会因关掉开关而删除。", "Start a fresh task after disabling the tool and ask which tools are available. Existing script records remain in history." },
        { "Libraries", "1", "0", "允许加载随附的扩展库。关闭后仍可使用标准函数和 fs。", "Enable the bundled extension modules. Standard functions and fs remain available when disabled.",
            "脚本若在 require 处失败，先查开关和模块名称。不要把第三方 DLL 放进数据目录来代替随附库。", "For a failure at require, check the switch and module name before looking for an external dependency. The data folder is not a plug-in directory." },
        { "TimeoutSeconds", "30", "45", "脚本运行时间上限。单位为秒，范围 1 至 1800。", "Script time allowance from 1 to 1800 seconds.",
            "读取很慢的共享目录前可先把少量资料复制到本机。即使时间够用，脚本也可能先达到指令数限制。", "For a slow share, try a small local sample first. A script can reach its instruction limit before the time limit." },
        { "InstructionMillions", "200", "50", "以百万条虚拟机指令为单位。范围 1 至 1000。", "Virtual machine instruction allowance in millions, from 1 to 1000.",
            "若循环反复处理同一批数据，先修正退出条件。验证短样本后再扩大范围，并记录实际处理的行数。", "Check the termination condition of a loop that repeats a batch. Increase the input only after a short sample works, recording the number of lines processed." } },
    { "Backup", "备份目的地", "Backup destination", "备份与日志", "Backup and logs",
        { "Enabled", "0", "1", "任务结束后安排复制对话 XML。先核实目标目录再开启。", "Schedule conversation XML copies at the end of tasks. Check the target before enabling.",
            "建立一段小型测试对话，等待结束后点击检查状态。若仍显示未备份，检查是否选对了机器和副本所在的子目录。", "Complete a small test conversation and check its status. If it is not backed up, check the machine and destination subfolder." },
        { "Directory", "C:\\YACABAK", "E:\\YacaCopies", "备份根目录。程序会在下面区分本机副本。", "The root below which yaca separates machine-specific copies.",
            "先到资源管理器核对可用空间和写入权限。换盘后再次检查盘符。含图对话的 XML 也含图片，按原文件的保密要求保存。", "Check free space and write access. Verify drive letters after reconnecting removable media. XML can contain pictures and needs the same protection as the source material." } },
    { "Log", "日志的保留办法", "Program logs", "备份与日志", "Backup and logs",
        { "Enabled", "1", "1", "允许写入程序事件。要排查启动、任务停止和保存问题时可保留此项。", "Record program events. Useful when investigating startup, task termination and saving problems.",
            "记录本机时间和对话编号，再到 LOG 中查找相邻事件。程序日志不能代替对话 XML，也不能恢复工作文件。", "Note local time and chat ID before looking in LOG. Event logs cannot replace conversation XML or restore project files." },
        { "Rotation", "daily", "hourly", "按日、小时或大小另开文件。频繁运行任务时可按小时划分。", "Rotate by day, hour or size. Hourly files may help during frequent operations.",
            "排查跨越午夜的工作时，同时检查前一天末尾和第二天开头。不要只凭最新日志的文件名判断任务何时开始。", "For a job crossing midnight, inspect the end of the previous day and the start of the next one. The latest filename alone cannot establish the start time." },
        { "SizeMB", "4", "16", "按大小分卷时使用的数值，范围 1 至 1024。", "Size used for size-based rotation, from 1 to 1024.",
            "旧分卷仍会占用空间。准备长期在移动磁盘上运行时，定期查总容量和空闲空间。清理前另存仍需调查的时间段。", "Old log files still occupy space. Check overall usage and free space regularly on removable media. Preserve files covering any ongoing investigation before cleanup." } },
}

-- Append an illustrative section with a complete example and field-specific checks.
--@param book table Destination guide.
--@param zh boolean Whether Chinese explanations are requested.
--@return nil No return value.
--@effect Builds examples from fixed public values, independent of any account or live INI.
function M.append(book, zh)
    for _, group in ipairs(groups) do
        local body = {
            (zh and "在设置中查看 **" or "In Settings, open **") .. group[zh and 4 or 5] .. (zh and "**。" or "**."),
            zh and "下面是便于对照的片段。修改前保存原文件，只核对需要的项目。" or
                "This extract illustrates the fields. Save the original and check only the settings you intend to change.",
            "", "~~~ini", "[" .. group[1] .. "]",
        }
        for i = 6, #group do body[#body + 1] = group[i][1] .. "=" .. group[i][3] end
        body[#body + 1] = "~~~"
        for i = 6, #group do
            local field = group[i]
            local default = field[2] ~= "" and "`" .. field[2] .. "`" or (zh and "空" or "empty")
            body[#body + 1] = "\n## `" .. field[1] .. "`\n"
            body[#body + 1] = (zh and "初始值为 " or "Initial value is ") .. default .. (zh and "。" or ". ") .. field[zh and 4 or 5]
            body[#body + 1] = "\n" .. field[zh and 6 or 7]
        end
        book[#book + 1] = { title = (#book + 1) .. ". INI · " .. group[zh and 2 or 3],
            body = table.concat(body, "\n"), figures = {} }
    end
end

return M
