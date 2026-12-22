--[[
Author: WaterRun
Date: 2026-12-22
File: credits.lua
Description: Bilingual, offline project credits separating linked libraries, design references, provider marks and the original notices shipped in this executable.
]]

local native = require("yaca.native")
local i18n = require("yaca.i18n")
-- Logos shown only where the owner's terms allow use in acknowledgments. Others are named in text.
local M = { pictures = { ["yaca:lua"] = 601, ["yaca:mingw"] = 602 } }

-- Compose the credits document from the selected language and the bundled license resource.
--@param none Uses the live interface language.
--@return string Markdown for the internal reader. No network request is made.
function M.text()
    local zh = i18n.language == "zh"
    local parts = {
        zh and "感谢以下项目的作者、维护者和贡献者。" or "With thanks to the authors, maintainers and contributors of these projects.",
        zh and "## 程序与构建" or "## Runtime and build",
        "- Lua 5.5.1 · LuaInstaller 1.9.1 · MinGW-w64\n- Mbed TLS · Mozilla CA\n- Expat · MD4C · zlib · libarchive · stb_image\n- SQLite · LPeg · PCRE2 · libyaml",
        "![Lua](yaca:lua)   " .. (zh and "Lua 标志 © 1998 Lua.org，图形设计 Alexandre Nakonechnyj。"
            or "Lua logo © 1998 Lua.org. Graphic design by Alexandre Nakonechnyj."),
        "![MinGW-w64](yaca:mingw)   " .. (zh and "MinGW-w64 标志由 Dave Gauer 设计，依 CC BY-SA 4.0 使用。"
            or "MinGW-w64 logo by Dave Gauer, used under CC BY-SA 4.0."),
        zh and "其余项目的标志或未提供，或须另行授权，此处以名称致谢。"
            or "Other projects either have no logo or require permission for its use, and are credited by name.",
        zh and "## 设计参考" or "## Design references",
        zh and "提示词风格和任务循环参考以下项目。yaca 使用自己的 Windows 工具、权限和会话实现。"
            or "These projects informed the prompt styles and agent loop. Windows tools, permissions and session storage are implemented by yaca.",
        "- Codewhale · github.com/codewhale-hq/Codewhale\n- DeepSeek Harness (DSH) · github.com/deepseek-ai/deepseek-harness\n- OpenCode · github.com/anomalyco/opencode\n- Pi · Claude Code · OpenAI Codex\n- Windows Common Controls · IBM Carbon Design System",
        zh and "## 模型服务和图标" or "## Services and trademarks",
        "DeepSeek · Xiaomi MiMo · OpenAI GPT · Claude · Gemini · Grok · MiniMax · GLM · Qwen · Kimi · Poe · " ..
            (zh and "阿里云百炼" or "Alibaba Cloud Bailian") .. " · GitHub",
        zh and "服务名称和标志归各自权利人所有，用于标识对应服务。Git 是本地仓库格式的来源。"
            or "Service names and marks identify the respective services and belong to their owners. The local repository viewer reads Git formats.",
    }
    return table.concat(parts, "\n\n")
end

-- Read the embedded simple table and keep multi-line license names in the proper column.
--@param summary string RST from the components heading through the first set of reference targets.
--@return string Markdown component list and explanatory paragraphs without RST directives.
local function components(summary)
    local out, rules, rows = {}, 0, {}
    for line in (summary .. "\n"):gmatch("(.-)\n") do
        if line:match("^=+  =+  =+") then
            rules = rules + 1
            if rules == 3 then
                for _, row in ipairs(rows) do
                    out[#out + 1] = "- **" .. row[1] .. "**  ·  " .. row[2] .. "  ·  " .. row[3]
                end
            end
        elseif rules == 2 then
            local name = line:sub(1, 27):gsub("%s+$", ""):gsub("`([^`]+)`_", "%1")
            if name ~= "" then
                rows[#rows + 1] = { name, line:sub(30, 51):gsub("%s+$", ""), line:sub(54) }
            elseif rows[#rows] then
                rows[#rows][3] = rows[#rows][3] .. " " .. line:match("^%s*(.-)%s*$")
            end
        elseif rules ~= 1 and not line:match("^%.%. _") and not line:match("^%-%-+$") then
            out[#out + 1] = line:gsub("^1%. Components$", "## 1. Components"):gsub("``", "`")
        end
    end
    return table.concat(out, "\n"):gsub("%s+$", "") .. "\n"
end

-- Link clean section headings to the full verbatim license excerpts in the offline document.
--@param none Uses the embedded notices on demand.
--@return string Markdown without the RST title page, navigation or field directives.
function M.notices()
    local raw = native.ui_manual(false, true):gsub("\r\n", "\n")
    local summary, body = raw:match("\n(1%. Components\n.-)\n(2%. [^\n]+\n.*)")
    if not summary then return "~~~text\n" .. raw .. "\n~~~" end
    local out, fenced = { components(summary) }, false
    for line in (body .. "\n"):gmatch("(.-)\n") do
        if line:match("^%d+%. ") then
            if fenced then out[#out + 1] = "~~~\n" end
            out[#out + 1] = "## " .. line .. "\n"
            fenced = false
        elseif line == "::" or line == ".. code:: text" then
            out[#out + 1] = "~~~text"
            fenced = true
        elseif fenced then
            out[#out + 1] = line:gsub("^   ", "")
        elseif not line:match("^%-%-+$") then
            out[#out + 1] = line
        end
    end
    if fenced then out[#out + 1] = "~~~" end
    return table.concat(out, "\n")
end

return M
