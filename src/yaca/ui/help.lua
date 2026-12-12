--[[
Author: WaterRun
Date: 2026-12-12
File: help.lua
Description: Searchable offline chapters from the packaged bilingual manual and an independent keyboard reference reflecting the current editor preferences.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local window = require("yaca.ui.window")
local markdown = require("yaca.ui.markdown")
local i18n = require("yaca.i18n")
local util = require("yaca.util")
local t = i18n.t
local M = {}

-- Index the numbered chapters of the bundled reStructuredText, omitting picture directives.
--@param text string Release manual source in UTF-8.
--@return table Ordered chapters with a title and locally formatted text.
function M.chapters(text)
    local lines, pages = util.lines(util.lf(text)), {}
    local page, code, grid
    local tick = string.char(96)
    for i, line in ipairs(lines) do
        local next_line = lines[i + 1] or ""
        if line:match("^%d+%. ") and next_line:match("^%-%-+$") then
            page = { title = line, parts = {} }
            pages[#pages + 1] = page
            code, grid = false, false
        elseif page then
            local parts = page.parts
            if line:match("^%.%. code::") then
                code = true
            elseif line:match("^%.%. image::") or line:match("^   :%w+:") or line:match("^%-%-+$") or line:match("^~~+$") then
                -- The manual body is self-contained without its optional screenshots.
            elseif line:match("^===+[= ]*$") then
                if not grid then parts[#parts + 1] = tick:rep(3) grid = true
                elseif next_line == "" then parts[#parts + 1] = tick:rep(3) grid = false end
            elseif next_line:match("^~~+$") then
                parts[#parts + 1] = "## " .. line
            else
                if line:match("^%S") then code = false end
                if code and line:match("^   ") then line = " " .. line end
                if line:match("^%.%. _") then line = line:sub(5) end
                line = line:gsub(tick:rep(2), tick):gsub(tick .. "_", tick)
                if grid then line = line:gsub(tick, ""):gsub("%*%*", "") end
                parts[#parts + 1] = line
            end
        end
    end
    for _, item in ipairs(pages) do
        item.body = table.concat(item.parts, "\n")
        item.parts = nil
    end
    return pages
end

-- Build a keyboard reference without making the guide a second copy of the key list.
--@param settings table Current shortcut order, Enter preference and command prefix.
--@return table Grouped rows with a readable key column.
local function reference(settings)
    local enter, newline = "Enter", "Shift+Enter"
    if settings.reverse then enter, newline = newline, enter end
    local groups = {
        { t("navigation"), { "Ctrl+N / Ctrl+T", "new" }, { "Ctrl+D", "key_mark" }, { "Ctrl+O", "history" }, { "Ctrl+Shift+O", "folders" },
            { "Ctrl+B", "navigation" }, { "Ctrl+M", "reader" }, { "Ctrl+,", "settings_title" },
            { "Ctrl+W", "close_tab" }, { "Ctrl+Tab", "next_tab" }, { "Ctrl+Shift+Tab", "previous_tab" },
            { "Ctrl+1…8 / 9", "key_tab" }, { "Alt+F4", "key_close" } },
        { t("priorities"), { "Ctrl+L", "key_editor" }, { enter, "key_send", 1 }, { "Ctrl+Enter", "key_send", 2 },
            { "Alt+Enter", "key_send", 3 }, { newline, "key_newline" }, { "Ctrl+J", "btw" },
            { "Ctrl+Shift+C", "copy" }, { "Esc", "stop" }, { "Up / Down / Tab", "key_completion" },
            { "Ctrl+Up / Down", "key_order" }, { "Ctrl+F / F3", "key_find" },
            { "Ctrl+Z,X,C,V,A", "key_edit" }, { "F1", "guide_title" }, { "Ctrl+F1", "shortcuts" } },
    }
    return groups
end

-- Display one independent help page. Guide searches remain local and never touch a conversation.
--@param tab table Active tab descriptor.
--@param settings table Shared display and keyboard preferences.
--@param keys boolean True for the keyboard summary.
--@param navigate function Routes the link to the other help page.
--@return nil No return value.
--@effect Installs search, topic selection, page layout and cross-navigation handlers.
function M.show(tab, settings, keys, navigate)
    local form = kit.form(tab, { text = t(keys and "shortcuts" or "guide_title"), resize = true })
    local title = kit.create("label", form, { heading = true, end_ellipsis = true })
    local link = kit.create("button", form, { text = t(keys and "guide_title" or "shortcuts") })
    local view = { transcript = kit.create("rich", form) }
    local topics, search, label
    -- Position the chapter index beside the text and keep all key rows vertically scrollable.
    --@param event table|nil Resize event, nil during initial positioning.
    --@return nil No return value.
    --@effect Moves only native controls in this document.
    local function layout(event)
        local w, h = native.ui_size(form)
        w, h = w * 96 // kit.px(96), h * 96 // kit.px(96)
        local x = keys and 20 or math.max(160, math.min(254, w // 3))
        if not keys then
            kit.place(label, 14, 14, x - 28, 22)
            kit.place(search, 14, 40, x - 28, 28)
            kit.place(topics, 6, 78, x - 16, h - 92)
        end
        kit.place(title, x, 14, w - x - 184, 34)
        kit.place(link, w - 174, 14, 158, 31)
        kit.place(view.transcript, x, 60, w - x - 16, h - 74)
    end
    if keys then
        native.ui_text(title, t("shortcuts"))
        -- Reflect saved input priority changes each time the shortcut document becomes active.
        --@param event table|nil Activation event.
        --@return nil No return value.
        --@effect Replaces the key list using current preferences.
        local function refresh(event)
            window.truncate(view, 0)
            for _, group in ipairs(reference(settings)) do
                window.append(view, group[1] .. "\n", { bold = true, scale = 112 })
                for i = 2, #group do
                    local name, key, priority = table.unpack(group[i])
                    local body = priority and t(key, t("input_" .. settings.order[priority])) or t(key)
                    window.append(view, string.format("%-21s", name), { mono = true, scale = 90 })
                    window.append(view, body .. "\n")
                end
                window.append(view, "\n")
            end
            window.append(view, t("key_prefix", settings.prefix), { italic = true })
            native.ui_rich_top(view.transcript)
        end
        kit.on(form, "reload", refresh)
        refresh()
    else
        local chapters = M.chapters(native.ui_manual(i18n.language == "zh"))
        local matches = {}
        label = kit.create("label", form, { text = t("find_help"), strong = true })
        search = kit.create("edit", form)
        topics = kit.create("list", form, { row_height = 30 })
        -- Render only the selected chapter and start at its first line.
        --@param event table|nil List selection notification.
        --@return nil No return value.
        --@effect Updates the title and read-only document.
        local function show(event)
            local item = matches[native.ui_index(topics)]
            native.ui_text(title, item and item.title or t("guide_title"))
            window.truncate(view, 0)
            if not item then window.append(view, t("no_topics")) return end
            for _, run in ipairs(markdown.render(item.body, true)) do window.append(view, run.text, run.style) end
            native.ui_rich_top(view.transcript)
        end
        -- Search complete chapters using literal text, including non-ASCII words.
        --@param event table|nil Search field edit.
        --@return nil No return value.
        --@effect Filters the chapter list and shows the first match.
        local function filter(event)
            local query, labels = util.trim(native.ui_text(search)):lower(), {}
            matches = {}
            for _, item in ipairs(chapters) do
                if (item.title .. "\n" .. item.body):lower():find(query, 1, true) then
                    labels[#labels + 1], matches[#matches + 1] = item.title, item
                end
            end
            native.ui_items(topics, labels, 1)
            show()
        end
        kit.on(search, "change", filter)
        kit.on(topics, "select", show)
        filter()
    end
    -- Activate the companion page without losing the selected chapter.
    --@param event table Link click.
    --@return nil No return value.
    --@effect Opens or selects the other tab.
    kit.on(link, "click", function(event) navigate(keys and "help" or "shortcuts") end)
    kit.on(form, "resize", layout)
    layout()
    kit.show_modal(form, tab)
    native.ui_focus(search or view.transcript)
end

return M
