--[[
Author: WaterRun
Date: 2026-12-14
File: handbook.lua
Description: Assembles the Advanced book of the offline guide. Topic text lives in the content modules; this module fixes the topic order, fills the reference lists from the live registries (provider catalog, model tools, standing rules, application actions and interface messages), adapts command examples to the current prefix and reports undocumented entries for the tests.
]]

local catalog = require("yaca.providers.catalog")
local tools = require("yaca.agent.tools")
local prompt = require("yaca.agent.prompt")
local control = require("yaca.agent.control")
local commands = require("yaca.commands")
local i18n = require("yaca.i18n")
local M = {}

-- Topic order of the Advanced book. Every id names exactly one record in the content modules.
M.ORDER = { "routine", "legacy", "loop", "context", "copying", "settings", "presets", "keys", "prompts",
    "data", "picker", "control", "sshd", "tools", "ini", "cli",
    "trouble_start", "trouble_model", "trouble_tools", "trouble_other" }

local advanced = require("yaca.ui.advanced")
local settings_book = require("yaca.ui.settings_book")
local reference_book = require("yaca.ui.reference_book")
local diagnostics_book = require("yaca.ui.diagnostics_book")
local MODULES = { advanced, settings_book, reference_book, diagnostics_book }

-- Look up an interface caption in the language of the book rather than the running interface.
--@param language string Book language, "zh" or "en".
--@param key string String key without replacement fields.
--@return string|nil Exact caption, or nil when the key has no fixed text in that language.
local function caption(language, key)
    local ok, text = pcall(i18n.diagnostic, language, key)
    return ok and text or nil
end

-- Pick the Chinese or English half of a bilingual pair.
--@param pair table Two strings, Chinese first.
--@param language string Book language.
--@return string Text in the requested language.
local function pick(pair, language)
    return language == "zh" and pair[1] or pair[2]
end

-- Join display items with the list separator of the book language.
--@param items table Strings in display order.
--@param language string Book language.
--@return string One line of text.
local function join(items, language)
    return table.concat(items, language == "zh" and "、" or ", ")
end

-- Name a catalog service the way the provider picker shows it.
--@param index integer Position in catalog.rows.
--@param language string Book language.
--@return string Localized service name.
local function service(index, language)
    local row = catalog.rows[index]
    return language == "zh" and row.zh or row.title
end

-- Find a catalog service by its title, so text that names a service survives a reordered catalog.
--@param title string English service title.
--@return integer|nil Position in catalog.rows.
local function service_index(title)
    for index, row in ipairs(catalog.rows) do if row.title == title then return index end end
    return nil
end

-- Translate reasoning levels into the captions of the reasoning menu.
--@param levels table Level ids from catalog.efforts.
--@param language string Book language.
--@return string Localized, separated list.
local function efforts(levels, language)
    local names = {}
    for i, level in ipairs(levels) do names[i] = caption(language, "effort_" .. level) or level end
    return join(names, language)
end

-- Table of preset services with their default model and reasoning choices.
--@param language string Book language.
--@return string Markdown table built from the provider catalog.
local function presets(language)
    local zh = language == "zh"
    local lines = { zh and "| 服务 | 默认型号 | 思考等级 |" or "| Service | Default model | Reasoning |", "| --- | --- | --- |" }
    local poe = service_index("Poe")
    for index, row in ipairs(catalog.rows) do
        local levels = index == poe and (zh and "随型号而定" or "Depends on the model")
            or efforts(catalog.efforts(catalog.defaults(index)), language)
        lines[#lines + 1] = "| " .. service(index, language) .. " | `" .. catalog.label(index, row.model) .. "` | " .. levels .. " |"
    end
    lines[#lines + 1] = "| " .. (caption(language, "custom_service") or "Custom") .. " | " .. (zh and "自行填写" or "Your own")
        .. " | " .. efforts(catalog.efforts(catalog.defaults(catalog.custom)), language) .. " |"
    return table.concat(lines, "\n")
end

-- Literal endpoint list for proxies and firewalls, including regional and workspace hosts.
--@param language string Book language.
--@return string Markdown code block followed by the region codes for workspace addresses.
local function endpoints(language)
    local zh = language == "zh"
    local out, codes = { "~~~text" }, nil
    -- Add one service heading with its addresses below it.
    --@param label string Service name, optionally with region captions.
    --@param urls table Complete endpoint URLs.
    --@return nil No return value.
    --@effect Appends lines to the code block.
    local function add(label, urls)
        out[#out + 1] = label
        for _, url in ipairs(urls) do out[#out + 1] = "  " .. url end
    end
    for index, row in ipairs(catalog.rows) do
        local name, urls = service(index, language), { catalog.destination(index, row.model, 1) }
        local regions = catalog.regions(index, row.model, urls[1])
        if regions[1] == "mainland" then
            urls[2] = catalog.destination(index, row.model, 2)
            name = name .. (zh and "（" or " (") .. join({ caption(language, regions[1]) or regions[1],
                caption(language, regions[2]) or regions[2] }, language) .. (zh and "）" or ")")
        elseif regions[1] == "legacy_beijing" then
            local sample = catalog.destination(index, row.model, 2, "workspace") or ""
            urls[2] = sample:gsub("^https://workspace%.[%w%-]+%.", zh and "https://<业务空间ID>.<地域>." or "https://<workspace-id>.<region>.")
            codes = {}
            for i = 2, #regions do
                codes[#codes + 1] = "`" .. regions[i] .. "`" .. (zh and "（" or " (") .. (caption(language, regions[i]) or regions[i])
                    .. (zh and "）" or ")")
            end
        end
        add(name, urls)
        if catalog.label(index, "kimi-for-coding") ~= "kimi-for-coding" then
            add(zh and "Kimi Code（kimi-for-coding）" or "Kimi Code (kimi-for-coding)",
                { catalog.destination(index, "kimi-for-coding", 1), catalog.destination(index, "kimi-for-coding", 2) })
        end
    end
    out[#out + 1] = "~~~"
    if codes then
        out[#out + 1] = ""
        out[#out + 1] = (zh and "其中 `<地域>` 可为 " or "Here `<region>` is one of ") .. join(codes, language) .. (zh and "。" or ".")
    end
    return table.concat(out, "\n")
end

-- Number of Poe models offered by the picker, for the note on the Poe directory.
--@param language string Book language, unused because the number is language independent.
--@return string Decimal count.
local function poe_count(language)
    local index = service_index("Poe")
    return tostring(index and #catalog.models(index) or 0)
end

-- Name the permission rule that governs a model tool, using the captions of the User mode rules.
--@param name string Tool name from tools.ORDER.
--@param language string Book language.
--@return string Localized rule caption or captions.
local function tool_rule(name, language)
    local kind = tools[name].kind
    local read, write = caption(language, "axis_Read"), caption(language, "axis_Write")
    if name == "delegate" then return language == "zh" and "主对话权限上限" or "Parent permissions" end
    if name == "yaca" then return join({ read, write }, language) end
    if kind == "read" then return read end
    if kind == "exec" or kind == "lua" then return caption(language, "axis_Shell") end
    if name == "delete" then return caption(language, "axis_Delete") end
    if name == "rename" then return join({ write, caption(language, "axis_Delete") }, language) end
    return write
end

-- Table of every model tool with its permission rule and purpose.
--@param language string Book language.
--@return string Markdown table in the order the tools are offered.
local function tool_table(language)
    local zh = language == "zh"
    local lines = { zh and "| 工具 | 规则 | 用途 |" or "| Tool | Rule | Purpose |", "| --- | --- | --- |" }
    for _, name in ipairs(tools.ORDER) do
        local purpose = reference_book.tools[name]
        lines[#lines + 1] = "| `" .. name .. "` | " .. tool_rule(name, language) .. " | " .. (purpose and pick(purpose, language) or "") .. " |"
    end
    return table.concat(lines, "\n")
end

-- List of standing rules with their captions, initial state and meaning.
--@param language string Book language.
--@return string Markdown list in the order of the Prompts page.
local function rules(language)
    local zh = language == "zh"
    local lines = {}
    for _, rule in ipairs(prompt.RULES) do
        local name = caption(language, "rule_" .. rule[1]) or rule[1]
        local state = zh and (rule[2] and "初始开启" or "初始关闭") or (rule[2] and "on initially" or "off initially")
        local text = settings_book.rules[rule[1]]
        lines[#lines + 1] = "- **" .. name .. "**" .. (zh and "（" .. state .. "）：" or " (" .. state .. "): ")
            .. (text and pick(text, language) or "")
    end
    return table.concat(lines, "\n")
end

-- Every action of the yaca tool that this build can offer, with both separate permissions granted.
--@param none Uses a synthetic chat snapshot, never the user's settings.
--@return table Set of action names.
local function offered_actions()
    local names = {}
    local full = { control_mode = "control", control_modes = true, sshd_model = true, permission = "yolo" }
    for _, name in ipairs(control.actions(full)) do names[name] = true end
    return names
end

-- Grouped list of the yaca tool actions available in this build.
--@param language string Book language.
--@return string Markdown list; groups without an available action are omitted.
local function actions(language)
    local offered, lines = offered_actions(), {}
    for _, group in ipairs(settings_book.action_groups) do
        local names = {}
        for _, name in ipairs(group[3]) do
            if offered[name] then names[#names + 1] = "`" .. name .. "`" end
        end
        if #names > 0 then
            lines[#lines + 1] = "- **" .. pick(group, language) .. "**" .. (language == "zh" and "：" or ": ") .. join(names, language)
        end
    end
    return table.concat(lines, "\n")
end

local GENERATORS = { presets = presets, endpoints = endpoints, poe_count = poe_count, tools = tool_table,
    rules = rules, actions = actions }

-- Render troubleshooting entries with the exact interface message as each heading.
--@param entries table Records of message key and remedies.
--@param language string Book language.
--@return string Markdown sections; entries whose message is unavailable are skipped.
local function diagnoses(entries, language)
    local parts = {}
    for _, entry in ipairs(entries) do
        local message = caption(language, entry[1])
        if message then parts[#parts + 1] = "## " .. message .. "\n\n" .. (language == "zh" and entry[2] or entry[3]) end
    end
    return table.concat(parts, "\n\n")
end

-- Collect topic records from all content modules, keyed by id.
--@param none Reads the loaded content modules.
--@return table Records by id.
--@return table Ids that occur more than once.
local function records()
    local result, duplicates = {}, {}
    for _, book in ipairs(MODULES) do
        for _, record in ipairs(book.topics) do
            if result[record.id] then duplicates[#duplicates + 1] = record.id end
            result[record.id] = record
        end
    end
    return result, duplicates
end

-- Write local command examples with the active prefix, leaving paths and other code alone.
--@param text string Markdown with commands written as `/name`.
--@param prefix string Active command prefix.
--@return string Markdown using the active prefix.
local function with_prefix(text, prefix)
    if prefix == "/" then return text end
    -- Replace the slash of one registered command token.
    --@param name string Word following the slash.
    --@return string|nil Rewritten token, or nil to keep the original text.
    return (text:gsub("`/(%a+)", function(name)
        if commands.records[name:lower()] then return "`" .. prefix .. name end
    end))
end

-- Build the numbered topics of the Advanced book for one language.
--@param language string Book language; anything other than "zh" selects English.
--@param prefix string|nil Active command prefix, a slash when omitted.
--@return table Topics with title, Markdown body and an empty illustration list.
function M.chapters(language, prefix)
    language = language == "zh" and "zh" or "en"
    local all, result = records(), {}
    for i, id in ipairs(M.ORDER) do
        local record = all[id]
        if record then
            local page = record[language]
            -- Fill a placeholder from the matching registry.
            --@param name string Placeholder name between double angle brackets.
            --@return string|nil Generated Markdown, or nil to keep an unknown placeholder visible.
            local body = page[2]:gsub("<<([%w_]+)>>", function(name)
                return GENERATORS[name] and GENERATORS[name](language)
            end)
            if record.entries then body = body .. "\n" .. diagnoses(record.entries, language) end
            result[#result + 1] = { title = #result + 1 .. ". " .. page[1], body = with_prefix(body, prefix or "/"), figures = {} }
        end
    end
    return result
end

-- Report registry entries the guide does not yet describe, so a test fails when the program grows.
--@param none Compares the content modules with the live registries.
--@return table Descriptions of the gaps, empty when the guide is complete.
function M.gaps()
    local gaps, all, duplicates = {}, records()
    for _, id in ipairs(duplicates) do gaps[#gaps + 1] = "duplicate topic " .. id end
    local listed = {}
    for _, id in ipairs(M.ORDER) do
        listed[id] = true
        if not all[id] then gaps[#gaps + 1] = "missing topic " .. id end
    end
    for id in pairs(all) do if not listed[id] then gaps[#gaps + 1] = "unlisted topic " .. id end end
    for _, name in ipairs(tools.ORDER) do
        if not reference_book.tools[name] then gaps[#gaps + 1] = "tool " .. name end
    end
    for _, rule in ipairs(prompt.RULES) do
        if not settings_book.rules[rule[1]] then gaps[#gaps + 1] = "rule " .. rule[1] end
        for _, language in ipairs({ "zh", "en" }) do
            if not caption(language, "rule_" .. rule[1]) then gaps[#gaps + 1] = language .. " caption rule_" .. rule[1] end
        end
    end
    local grouped = {}
    for _, group in ipairs(settings_book.action_groups) do
        for _, name in ipairs(group[3]) do grouped[name] = true end
    end
    for name in pairs(offered_actions()) do
        if not grouped[name] then gaps[#gaps + 1] = "action " .. name end
    end
    for id, record in pairs(all) do
        for _, entry in ipairs(record.entries or {}) do
            for _, language in ipairs({ "zh", "en" }) do
                if not caption(language, entry[1]) then gaps[#gaps + 1] = id .. " " .. language .. " message " .. entry[1] end
            end
        end
    end
    table.sort(gaps)
    return gaps
end

return M
