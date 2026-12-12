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
local illustrations = { "main", "start", "updates", "connection", "connections", "workspace", "question",
    "approval", "settings", "ssh", "priorities", "history", "markdown", "appearance", "dark", "storage",
    "general", "providers" }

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
            page = { title = line, parts = {}, figures = {} }
            pages[#pages + 1] = page
            code, grid = false, false
        elseif page then
            local parts = page.parts
            if line:match("^%.%. code::") then
                code = true
            elseif line:match("^%.%. image::") then
                local name = line:match("/([%w_]+)%.png$")
                if name then
                    page.figures[#page.figures + 1] = { name = name, label = next_line:match(":alt: (.*)") or name }
                end
            elseif line:match("^   :%w+:") or line:match("^%-%-+$") or line:match("^~~+$") then
                -- Skip directive attributes and section rules after their meaning has been applied.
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
    local topics, search, label, preview, previous, following, description
    local expanded, visible = false, false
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
        if not keys then
            for _, id in ipairs({ label, search, topics, title, link, view.transcript }) do native.ui_show(id, not expanded) end
            for _, id in ipairs({ preview, previous, following, description }) do native.ui_show(id, visible) end
            if visible then
                local top = expanded and 8 or math.max(140, h * 49 // 100)
                if expanded then x = 10 end
                local width = w - x - 12
                if not expanded then kit.place(view.transcript, x, 55, width, top - 62) end
                kit.place(preview, x, top, width, h - top - 47)
                local controls = tab.multiple and 72 or 0
                kit.place(description, x, h - 33, width - controls, 23)
                native.ui_show(previous, tab.multiple)
                native.ui_show(following, tab.multiple)
                kit.place(previous, w - 74, h - 38, 30, 29)
                kit.place(following, w - 42, h - 38, 30, 29)
                return
            end
        end
        kit.place(view.transcript, x, 58, w - x - 16, h - 72)
    end
    if keys then
        native.ui_text(title, t("shortcuts"))
        -- Reflect saved input priority changes each time the shortcut document becomes active.
        --@param event table|nil Activation event.
        --@return nil No return value.
        --@effect Replaces the key list using current preferences.
        local function refresh(event)
            local line = native.ui_reading(view.transcript, true)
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
            native.ui_reading(view.transcript, false, line)
        end
        kit.on(form, "reload", refresh)
        refresh()
    else
        local chapters = M.chapters(native.ui_manual(i18n.language == "zh"))
        local matches = {}
        label = kit.create("label", form, { text = t("find_help"), strong = true })
        search = kit.create("edit", form)
        topics = kit.create("list", form, { row_height = 30 })
        local gallery = { index = 1 }
        for i, name in ipairs(illustrations) do gallery[name] = i + (i18n.language == "zh" and 400 or 500) end
        preview = kit.create("button", form, { flat = true, text = t("picture") })
        description = kit.create("label", form, { muted = true, small = true, end_ellipsis = true })
        previous = kit.create("button", form, { text = t("previous_image"), tab = 3, symbol = "prev" })
        following = kit.create("button", form, { text = t("next_image"), tab = 3, symbol = "next" })
        -- Decode exactly one illustration from the current chapter, preserving the text when unavailable.
        --@param index integer One-based image position.
        --@return nil No return value.
        --@effect Replaces the bitmap and updates its caption, counter and navigation controls.
        local function image(index)
            local figures = gallery.figures
            local figure = figures[index]
            gallery.index = index
            local resource = figure and gallery[figure.name]
            if resource ~= gallery.resource then
                visible = native.ui_picture(preview, resource or 0)
                gallery.resource = resource
            end
            tab.illustrated, tab.multiple = visible, #figures > 1
            if visible then
                native.ui_text(description, t("image_hint", index, #figures, figure.label))
                native.ui_enable(previous, index > 1)
                native.ui_enable(following, index < #figures)
            end
            if not visible then expanded = false end
        end
        -- Select a neighboring image, or switch between the reading and enlarged views.
        --@param event table Gallery command.
        --@return nil No return value.
        --@effect Updates only this chapter and leaves the document's scroll position intact.
        local function change(event)
            if event.id == previous or event.id == following then
                image(math.max(1, math.min(#gallery.figures, gallery.index + (event.id == previous and -1 or 1))))
            else
                expanded = not expanded
                layout()
                native.ui_focus(preview)
            end
        end
        for _, id in ipairs({ previous, following, preview }) do kit.on(id, "click", change) end
        -- Render only a changed topic, restoring the last line and illustration when revisited.
        --@param event table|nil List selection notification.
        --@return nil No return value.
        --@effect Updates the title and read-only document.
        local function show(event)
            local item = matches[native.ui_index(topics)]
            if item and gallery.topic == item then return end
            local old = gallery.topic
            gallery.figures, expanded = item and item.figures or {}, false
            if old then old.index = gallery.index end
            gallery.topic = item
            image(item and item.index or 1)
            layout()
            native.ui_text(title, item and item.title or t("guide_title"))
            local runs = item and markdown.render(item.body, true) or { { text = t("no_topics") } }
            local position = native.ui_reading(view.transcript, true)
            if old then old.line = position end
            window.truncate(view, 0)
            for _, run in ipairs(runs) do window.append(view, run.text, run.style) end
            native.ui_reading(view.transcript, false, item and item.line or 0)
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
