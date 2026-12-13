--[[
Author: WaterRun
Date: 2026-12-13
File: operations_book.lua
Description: Worked examples of the local application tool. Each action is paired with a readback and an explanation of when its target can change.
]]

local control = require("yaca.agent.control")
local json = require("yaca.json")
local M = {}

local groups = {
    { "先看当前状态", "Inspect the current state",
        "请用 yaca 工具报告当前对话权限、正在显示的页面和标签次序。只查询，不切换页面。",
        "Use the yaca tool to report my chat permissions, visible page and tab order. Inspect only. Do not switch pages.",
        { "help", nil, "查询允许的动作", "List permitted actions",
          "先检查应用访问级别。这个列表会随设置和当前权限而改变。若没有需要的动作，请列出原因和人工操作方法。", "Check application access before planning work. Available actions depend on the current mode. If an action is missing, explain why and give the manual steps.", "status" },
        { "status", nil, "确认发起对话", "Identify the originating chat",
          "核对发出要求的工作目录、模式和模型。一个任务执行期间，即使转到另一个标签，发起对话仍是原来的一段。", "Check the originating workspace, mode and model. Switching to another tab while a job runs leaves its origin unchanged.", "view" },
        { "view", nil, "当前可见内容", "Inspect the displayed page",
          "可查看当前页种类、所在位置和可用的导航动作，以及打开的对话框、消息框、正文是否在绘制和最近的界面错误。不要根据标签标题猜测当前处在设置的哪一步。", "Read the document type, its position and the available navigation operations, together with open dialogs and message boxes, whether the transcript is painting and recent interface errors. A tab title alone may not identify an individual settings section.", "tabs" },
        { "settings", nil, "核对公开选项", "Check public preferences",
          "这里列出可以公开查询的值。带 restart_required 的项目已经记录，仍须重启。密钥不在结果中。", "Read the public settings. Entries marked restart_required are saved and awaiting a restart. Credentials are omitted.", "settings" },
        { "commands", nil, "查阅本地命令", "List local commands",
          "当输入前缀被修改后，先查命令表。命令行中的斜杠、模型工具的动作名称和终端命令各有自己的用法。", "Consult this list after changing the prefix. Distinguish local chat commands, model tool action names and commands entered at the terminal.", "help" } },
    { "标签和页面", "Tabs and pages",
        "先查看标签。打开上手导引，核对页名，再返回原对话。不得关闭正在编辑的标签。",
        "Inspect tabs, open Getting started, verify the active page and return to the original chat. Leave all edited tabs open.",
        { "tabs", nil, "查看标签次序", "Read tab order",
          "序号从 1 开始。星号表示当前标签，origin 指出发起任务的对话。打开、关闭和移动后，都应取一次新列表。", "Positions start at 1. A star marks the current tab and origin identifies the requesting chat. Read the list again after opening, closing or moving a tab.", "view" },
        { "open", "help", "打开指定页面", "Open a named page",
          "先确认需要的页面名称在可用列表中。已打开的工具通常会回到原标签。打开页面不会代替填写和保存操作。", "Verify that the page appears in the supported list. Existing pages are normally reused. Opening a page does not fill or save its form.", "view" },
        { "select_tab", "2", "选择第 2 页", "Activate tab two",
          "先核对第 2 项标题。若在等待确认时有人调换了位置，应取新列表重新选择。", "Check the second title first. If the order changes while awaiting a decision, obtain a fresh list and identify the target again.", "tabs" },
        { "move_tab", "3:1", "把第 3 页移到首位", "Move tab three to the front",
          "冒号两边是原序号和目标序号。移动后要查的是标题位置，不要再按旧序号关闭标签。", "The first number is the original position and the second is the destination. Check the new title order before using any further positions.", "tabs" },
        { "previous", nil, "前一页", "Previous tab",
          "适合返回相邻页。若已经调整过顺序，请先查标签列表。", "Use it for a neighbouring tab. Review the list first if the order has changed.", "view" },
        { "next", nil, "后一页", "Next tab",
          "与导引正文的下一项不同。这里切换的是外层标签。", "Moves between application tabs. For a chapter inside the guide use topic.", "view" },
        { "back", nil, "返回上一步", "Return one step",
          "有返回路径的页面可回到来源页。若用于关闭放大的插图，再次核对正文是否恢复。", "Follow the current page's return path. After dismissing a figure, check that the original document is visible again.", "view" },
        { "close_tab", "3", "关闭指定页", "Close one tab",
          "仅在确认目标是可以关闭的普通页面时使用。发起本次操作的对话、尚未保存的内容和进行中的任务都有保护。", "Use only after identifying a disposable page. The requesting chat, unsaved work and active tasks have additional checks.", "tabs" } },
    { "查找会话与目录", "Finding chats and folders",
        "查找标题中有“巡检”的会话。若有多份，列出编号和状态，等我选好后再打开。",
        "Find conversations with Inspection in the title. If several match, report IDs and states. Wait for my choice before opening one.",
        { "find_chat", "Inspection", "按名称找编号", "Find an identifier",
          "使用有区分力的短语。编号比临时行号稳定，尤其在有新对话加入列表时。不要把编号当作 Windows 文件名。", "Choose a distinctive phrase. An ID remains useful after new chats reorder a list. It is not a Windows filename.", "recent" },
        { "recent", nil, "最近活动", "Recent activity",
          "按时间返回，供 open_chat 使用。侧栏为方便查找把书签放在前面，位置未必与此处相同。", "Read the activity order used by open_chat. Sidebar positions can differ because it places marked chats first.", "view" },
        { "marked", nil, "读取标记次序", "Read bookmark order",
          "按手动排列的次序返回。若打算重排某一项，先找出它在完整标记列表中的位置。", "Read manual bookmark order. Locate the entry in the complete marked list before moving it.", "view" },
        { "open_chat", "1", "打开最近的第一条", "Open the first recent chat",
          "只在刚查过 recent 后使用。若目录已经移动，先由使用者解决重新定位问题。", "Use after a fresh recent query. A moved workspace may need the user to locate it first.", "view" },
        { "open_marked", "2", "按标记次序打开", "Open a marked chat",
          "要求至少有两条标记。取消标记后同一数字可能指向其他对话。", "Requires at least two marked entries. Removing a bookmark can change which chat is second.", "view" },
        { "open_id", "0123456789ABCDEF", "按唯一编号打开", "Open by ID",
          "示例数字只展示格式。实际操作必须用 find_chat 的返回值。编号不唯一或文件损坏时，请在界面中核对原件。", "The sample ID illustrates the format. Use an ID returned by find_chat. Resolve duplicates or damaged files manually.", "view" },
        { "workspaces", nil, "查阅登记的目录", "List registered folders",
          "列表仅代表程序已知的目录。移动磁盘可能已经拔出。选择前核对完整路径和盘符。", "Registration records what the application knows. Removable storage may be disconnected. Check the full path and drive letter.", "status" },
        { "workspace", "1", "按序号选工作目录", "Select a workspace by number",
          "必须先查看 workspaces。若现有对话已包含消息，选择另一处工作目录可能产生新对话。", "Check workspaces first. Changing the location of a conversation with existing messages can open another chat.", "tabs" } },
    { "在应用里完成操作", "Operating the application",
        "请打开导引，筛选“Lua”，选择结果中的第一篇。报告当前标题和筛选结果总数。",
        "Open the guide, filter for Lua and choose the first matching article. Report the current title and result count.",
        { "filter", "Lua", "按文字筛选", "Filter by text",
          "只作用于当前页已经提供的查找框。使用空字符串清除。筛选后应以新的结果次序为准。", "Applies to the available search field on the current page. An empty string clears it. Use the new result order after filtering.", "view" },
        { "topic", "1", "按检索次序阅读", "Open a filtered chapter",
          "入门和进阶是组标题，不占编号。筛选后的第一项未必是整份导引的第一章。", "Basics and Advanced are headings and occupy no topic numbers. The first search result need not be the first chapter in the book.", "view" },
        { "zoom", "110", "放大到 110%", "Zoom to 110 percent",
          "在支持缩放的阅读页使用。值在 80 至 150 之间。改回 100 可以撤销本次放大。", "Use a reader that supports zoom. Valid values range from 80 through 150. Restore 100 to undo this enlargement.", "view" },
        { "theme", "light", "选择浅色", "Select light appearance",
          "固定配色下时间轴变灰。需要定时切换时使用 time。此项作用于整个程序。", "A fixed palette disables the time scale. Choose time to return to scheduled changes. This setting applies to the application.", "settings" },
        { "navigation", "on", "显示导航栏", "Show navigation",
          "设置页或窄窗口中可能仍看不见侧栏。切回普通对话并加宽窗口，再判断选择是否生效。", "A settings page or a narrow window may still hide navigation. Return to a normal chat and allow room for the pane.", "settings" },
        { "fold", "tree:on", "折叠工作树", "Fold the workspace tree",
          "tree:off 展开。recent 和 marked 沿用旧名称，二者现在都作用于最近及标记这一栏。", "Use tree:off to expand. The older names recent and marked both control the combined section.", "settings" },
        { "set", "recent_limit=18", "改一个公开选项", "Change one public preference",
          "一次只能给出一个项目和值。先查看原值，改后复查，再根据需要改回。使用这里的选项名，不要粘贴整段 INI。", "Supply one name and value. Read the old value first, verify the change and restore it if necessary. Use the public name instead of pasting an INI section.", "settings" },
        { "reorder", "marked:2:1", "调整标记顺序", "Reorder bookmarks",
          "依次是列表名、原位置和目标位置。其他列表有 models、modes、input 和 shells。只改变次序，不会创建新连接。", "Supply list, source and destination. Other lists include models, modes, input and shells. Reordering cannot create a connection.", "marked" } },
    { "模型与当前任务", "Models and the current job",
        "请查看已保存的模型和当前思考等级，列出下一次提交可以选择的项目。不要发出测试请求。",
        "Inspect saved models and reasoning choices for the next submission. Do not send a test request.",
        { "models", nil, "读取模型次序", "Inspect saved models",
          "先查已保存连接，而非全部服务商的预设目录。查看允许的思考等级。", "Read saved connections rather than the entire built-in catalog. Check supported reasoning choices.", "status" },
        { "select_model", "2", "选择下次使用的模型", "Choose the next model",
          "此选择供下一次提交使用，正在进行的请求仍由发出请求时的连接完成。模型不支持图片时，可另开纯文字对话。", "The new choice applies to the next submission. The in-flight request finishes on its original connection. Use a text-only chat for a model without picture support.", "models" },
        { "reasoning", "high", "设置下次思考等级", "Set reasoning effort",
          "先确认当前型号列出了 high。不支持时改用列表中明确提供的选项。", "Check that high appears in the model's list. Use a listed alternative if it is unavailable.", "status" },
        { "test_model", nil, "实际测试连接", "Send a connection test",
          "这个动作会访问选定服务。只有在确实需要验证连接时才发起。通过后另行验证工具和图片能力。", "This action contacts the chosen service. Use it only for an actual connection test. Verify tools and images separately.", "view" },
        { "new_chat", nil, "新建空白对话", "Create a blank chat",
          "开始另一项工作前核对新标签的目录。旧标签中的草稿不会自动成为新问题。", "Check the new tab's folder before starting another job. A draft on the old tab is not automatically sent as a new question.", "tabs" },
        { "mark", "on", "标记当前对话", "Mark the current chat",
          "使用 off 取消。与切换式的本地命令不同，明确指定 on 可以避免重复操作把标记消掉。", "Use off to remove the mark. An explicit on request avoids toggling a bookmark off by mistake.", "marked" },
        { "rename", "Inspection June", "指定对话标题", "Set a chat title",
          "任务仍在写入时，标题可在本轮结束后更新。用稳定编号核对，不要把临时显示的旧名称当成另一个文件。", "A running task can defer the rename until the end of the turn. Use the stable ID to distinguish a pending title from another file.", "find_chat", "Inspection" },
        { "preview", nil, "查看最近的回答", "Preview the latest reply",
          "需要已经有可供显示的答复。预览中的 Markdown 排版和复制到剪贴板的原文表示同一份内容。", "Requires an existing answer. Rendered Markdown and the copied source represent the same text.", "view" },
        { "follow", nil, "跟随当前输出", "Follow the current output",
          "若正在对照较早的资料，先保留需要的摘录。回到末尾后后续内容会随生成自动滚动。", "Keep any excerpt you need before returning to the end. Later output will then scroll automatically.", "view" } },
}

-- Format one read or write action exactly as a typed argument object.
--@param action string Public operation name.
--@param value string|nil Optional argument.
--@return string JSON with a fixed name and no live data.
local function request(action, value)
    return json.encode({ action = action, value = value })
end

-- Assemble a searchable set of inspection, action and verification examples.
--@param book table Advanced guide topics.
--@param zh boolean Select Chinese captions.
--@return nil No return value.
--@effect Adds topics without invoking any tool, opening a page or reading private state.
function M.append(book, zh)
    local full = { control_mode = "control", permission = "standard" }
    for _, group in ipairs(groups) do
        local body = { zh and "## 怎样提出要求" or "## Example request", "", "> " .. group[zh and 3 or 4], "",
            zh and "下面每项分别给出动作和复查办法。它们是工具参数示例，请根据自己的列表换掉示例序号。"
                or "Each entry gives an action and a separate readback. These are tool arguments. Substitute current list positions for the sample numbers." }
        for i = 5, #group do
            local item = group[i]
            local read = control.capability(full, item[1], item[2]) == "read"
            body[#body + 1] = "\n## `" .. item[1] .. "`  " .. item[zh and 3 or 4]
            body[#body + 1] = "\n" .. (read and (zh and "**查询**" or "**Query**") or
                (zh and "**操作**" or "**Action**")) .. "  " .. item[zh and 5 or 6]
            body[#body + 1] = "\n~~~json\n" .. request(item[1], item[2]) .. "\n~~~"
            body[#body + 1] = "\n" .. (zh and "复查可用 " or "Read back with ") .. "`" .. request(item[7], item[8]) .. "`"
        end
        book[#book + 1] = { title = (#book + 1) .. ". yaca · " .. group[zh and 1 or 2],
            body = table.concat(body, "\n"), figures = {} }
    end
end

return M
