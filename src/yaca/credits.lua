--[[
Author: WaterRun
Date: 2026-12-12
File: credits.lua
Description: Bilingual, offline project credits separating linked libraries, design references, provider marks and the original notices shipped in this executable.
]]

local native = require("yaca.native")
local i18n = require("yaca.i18n")
local M = {}

-- Compose the credits document from the selected language and the bundled license resource.
--@param none Uses the live interface language.
--@return string Markdown for the internal reader. No network request is made.
function M.text()
    local zh = i18n.language == "zh"
    local parts = {
        zh and "# 项目致谢" or "# Project credits",
        zh and "感谢以下项目的作者、维护者和贡献者。" or "With thanks to the authors, maintainers and contributors of these projects.",
        zh and "## 程序与构建" or "## Runtime and build",
        "- Lua 5.5.1 · LuaInstaller 1.9.0 · MinGW-w64\n- Mbed TLS · Mozilla CA · libssh2\n- Expat · MD4C · zlib",
        zh and "## 设计参考" or "## Design references",
        zh and "提示词风格和任务循环参考以下项目。yaca 使用自己的 Windows 工具、权限和会话实现。"
            or "These projects informed the prompt styles and agent loop. Windows tools, permissions and session storage are implemented by yaca.",
        "- Codewhale · github.com/codewhale-hq/Codewhale\n- DeepSeek Harness (DSH) · github.com/deepseek-ai/deepseek-harness\n- OpenCode · github.com/anomalyco/opencode\n- Pi · Claude Code · OpenAI Codex\n- Windows Common Controls · IBM Carbon Design System",
        zh and "## 模型服务和图标" or "## Services and trademarks",
        "DeepSeek · Xiaomi MiMo · OpenAI GPT · Claude · Gemini · Grok · MiniMax · GLM · Qwen · Kimi · Poe · " ..
            (zh and "阿里云百炼" or "Alibaba Cloud Bailian") .. " · GitHub",
        zh and "服务名称和标志归各自权利人所有，用于标识对应服务。Git 是本地仓库格式的来源。"
            or "Service names and marks identify the respective services and belong to their owners. The local repository viewer reads Git formats.",
        zh and "## 第三方声明" or "## Third-party notices",
        "~~~text\n" .. native.ui_manual(false, true) .. "\n~~~",
    }
    return table.concat(parts, "\n\n")
end

return M
