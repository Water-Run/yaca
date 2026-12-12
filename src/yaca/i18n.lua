--[[
Author: WaterRun
Date: 2026-12-12
File: i18n.lua
Description: User interface strings in Simplified Chinese and English. The language follows the Windows UI language unless config.ini sets one.
]]

local M = {}

local STRINGS = {
    zh = {
        app_title = "yaca",
        menu_file = "文件(&F)",
        menu_new = "新对话(&N)",
        menu_open = "打开对话(&O)...",
        menu_workspace = "选择工作目录(&W)...",
        menu_data = "打开数据文件夹(&D)",
        menu_exit = "退出(&X)",
        menu_chat = "对话(&C)",
        menu_stop = "停止(&S)",
        menu_resume = "继续任务(&R)",
        menu_compact = "压缩上下文(&K)",
        menu_settings = "设置(&S)",
        menu_model = "模型与连接(&M)...",
        menu_standard = "标准权限：写入和命令先问我(&T)",
        menu_readonly = "只读：只能查看(&R)",
        menu_help = "帮助(&H)",
        menu_about = "关于 yaca(&A)",
        workspace = "工作目录：",
        change = "更改...",
        send = "发送",
        steer = "补充指示",
        redirected = "已中断本次回复，按补充指示继续。",
        stop = "停止",
        you = "你",
        assistant = "yaca",
        ready = "就绪",
        thinking = "正在思考...",
        running_tool = "正在运行：%s",
        waiting_approval = "等待你的确认",
        stopped = "已停止。",
        retrying = "模型服务暂时不可用，%d 秒后重试（第 %d 次，共 2 次）。",
        compacting = "正在压缩上下文...",
        compacted = "上下文已压缩。",
        max_tokens = "回复因长度上限被截断。",
        max_steps = "已达到单轮步数上限，发送消息可以继续。",
        error = "出错了：%s",
        denied = "已拒绝",
        tokens = "输入 %s / 输出 %s tokens",
        welcome_title = "yaca 是一个随身携带的 AI Agent。",
        welcome_body = "在下面输入任务，按 Enter 发送，Shift+Enter 换行。\n比如：“这台电脑为什么开机很慢？”或者“帮我看看 D 盘被什么占满了”。\n\n写文件、删除和运行命令之前都会先问你。",
        need_setup = "还没有连接模型。请在“设置 → 模型与连接”里填写接口地址和模型名称。",
        settings_title = "模型与连接",
        protocol = "协议",
        endpoint = "接口地址",
        endpoint_hint = "完整地址，包含 API 路径，例如 https://api.openai.com/v1/chat/completions",
        model_name = "模型名称",
        api_key = "API Key",
        context_window = "上下文长度",
        max_output = "最大输出（0 = 默认）",
        proxy = "HTTP 代理（可空）",
        timeout = "超时（秒）",
        language = "界面语言",
        language_auto = "跟随系统",
        test = "测试连接",
        save = "保存",
        cancel = "取消",
        testing = "正在测试...",
        test_ok = "连接成功，模型回复：%s",
        test_failed = "连接失败：%s",
        invalid_endpoint = "接口地址无效：%s",
        need_model = "请填写模型名称。",
        approval_title = "需要你的确认",
        approval_kind_read = "读取",
        approval_kind_write = "修改文件",
        approval_kind_exec = "运行代码",
        approval_text = "yaca 想要%s（%s）：",
        reason_read_outside = "读取工作目录以外的内容",
        reason_outside = "会改动工作目录以外的内容",
        reason_linked = "路径中的链接可能指向工作目录以外",
        reason_repeated = "已连续请求同一操作，请确认是否再执行一次",
        reason_write = "会改动文件",
        reason_exec = "会在这台电脑上运行代码",
        allow = "允许",
        allow_session = "本次会话都允许",
        deny = "拒绝",
        open_title = "打开对话",
        open = "打开",
        delete = "删除",
        no_sessions = "还没有保存的对话。",
        delete_confirm = "删除这个对话？此操作无法撤销。",
        untitled = "（未命名）",
        pick_workspace = "选择 yaca 的工作目录：",
        busy = "请先停止当前任务。",
        about = "yaca %s\n\n随身携带的通用 AI Agent。\n单文件，兼容 Windows XP SP3 起的系统。\n\n数据文件夹：\n%s\n\nGPL-3.0 · https://github.com/Water-Run/yaca",
        restart_language = "界面语言会在下次启动时生效。",
    },
    en = {
        app_title = "yaca",
        menu_file = "&File",
        menu_new = "&New conversation",
        menu_open = "&Open conversation...",
        menu_workspace = "Choose &workspace...",
        menu_data = "Open &data folder",
        menu_exit = "E&xit",
        menu_chat = "&Chat",
        menu_stop = "&Stop",
        menu_resume = "&Resume task",
        menu_compact = "Compact &context",
        menu_settings = "&Settings",
        menu_model = "&Model and connection...",
        menu_standard = "S&tandard: ask before writes and commands",
        menu_readonly = "&Read-only: look, don't touch",
        menu_help = "&Help",
        menu_about = "&About yaca",
        workspace = "Workspace:",
        change = "Change...",
        send = "Send",
        steer = "Steer",
        redirected = "Reply interrupted. Continuing with your new instructions.",
        stop = "Stop",
        you = "You",
        assistant = "yaca",
        ready = "Ready",
        thinking = "Thinking...",
        running_tool = "Running: %s",
        waiting_approval = "Waiting for your approval",
        stopped = "Stopped.",
        retrying = "Model service temporarily unavailable. Retrying in %d s (attempt %d of 2).",
        compacting = "Compacting the context...",
        compacted = "Context compacted.",
        max_tokens = "The reply hit the length limit and was cut off.",
        max_steps = "Reached the step limit for one turn. Send a message to continue.",
        error = "Error: %s",
        denied = "denied",
        tokens = "in %s / out %s tokens",
        welcome_title = "yaca is an AI agent you can carry around.",
        welcome_body = "Type a task below. Enter sends, Shift+Enter adds a line.\nFor example: \"Why does this PC boot so slowly?\" or \"What is filling up drive D?\"\n\nyaca asks before it writes files, deletes anything or runs commands.",
        need_setup = "No model is connected yet. Open Settings > Model and connection and fill in the endpoint and model name.",
        settings_title = "Model and connection",
        protocol = "Protocol",
        endpoint = "Endpoint",
        endpoint_hint = "Full URL including the API path, e.g. https://api.openai.com/v1/chat/completions",
        model_name = "Model name",
        api_key = "API key",
        context_window = "Context length",
        max_output = "Max output (0 = default)",
        proxy = "HTTP proxy (optional)",
        timeout = "Timeout (seconds)",
        language = "Language",
        language_auto = "Follow Windows",
        test = "Test",
        save = "Save",
        cancel = "Cancel",
        testing = "Testing...",
        test_ok = "Connected. The model replied: %s",
        test_failed = "Connection failed: %s",
        invalid_endpoint = "Invalid endpoint: %s",
        need_model = "Fill in the model name.",
        approval_title = "Approval needed",
        approval_kind_read = "read",
        approval_kind_write = "change files",
        approval_kind_exec = "run code",
        approval_text = "yaca wants to %s (%s):",
        reason_read_outside = "reads outside the workspace",
        reason_outside = "changes something outside the workspace",
        reason_linked = "a link in the path may lead outside the workspace",
        reason_repeated = "the same action was requested repeatedly",
        reason_write = "changes files",
        reason_exec = "runs code on this computer",
        allow = "Allow",
        allow_session = "Allow for this session",
        deny = "Deny",
        open_title = "Open conversation",
        open = "Open",
        delete = "Delete",
        no_sessions = "No saved conversations yet.",
        delete_confirm = "Delete this conversation? This cannot be undone.",
        untitled = "(untitled)",
        pick_workspace = "Choose the folder yaca works in:",
        busy = "Stop the current task first.",
        about = "yaca %s\n\nA general-purpose AI agent you can carry around.\nOne file, runs on Windows XP SP3 and later.\n\nData folder:\n%s\n\nGPL-3.0 · https://github.com/Water-Run/yaca",
        restart_language = "The new language takes effect the next time yaca starts.",
    },
}

M.language = "en"

-- Choose the interface language.
--@param setting string "auto", "zh" or "en".
--@param ui_language integer Windows UI language id from sys_info().
--@return string Chosen language code.
--@effect Sets the language used by subsequent lookups.
function M.choose(setting, ui_language)
    if setting == "zh" or setting == "en" then
        M.language = setting
    else
        M.language = (ui_language % 1024) == 0x04 and "zh" or "en"
    end
    return M.language
end

-- Look up and format a string.
--@param key string String key.
--@param ... any Values for string.format placeholders.
--@return string Localized text, or the key itself when missing.
--@error Propagates a formatting error when supplied values do not match the placeholders.
function M.t(key, ...)
    local text = STRINGS[M.language][key] or STRINGS.en[key] or key
    if select("#", ...) > 0 then return string.format(text, ...) end
    return text
end

return M
