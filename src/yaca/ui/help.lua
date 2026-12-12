--[[
Author: WaterRun
Date: 2026-12-12
File: help.lua
Description: Searchable offline chapters from the packaged bilingual manual and an independent keyboard reference reflecting the current editor preferences.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local window = require("yaca.ui.window")
local sched = require("yaca.sched")
local markdown = require("yaca.ui.markdown")
local i18n = require("yaca.i18n")
local util = require("yaca.util")
local t = i18n.t
local M = {}
local illustrations = { "main", "start", "updates", "connection", "connections", "workspace", "question",
    "approval", "settings", "ssh", "priorities", "history", "markdown", "appearance", "dark", "storage",
    "general", "providers", "shells", "lua" }

-- Convert the numbered sections of the bundled manual to Markdown, keeping images in source order.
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
                    local caption = next_line:match(":alt: (.*)") or name
                    page.figures[#page.figures + 1] = { name = name, label = caption }
                    parts[#parts + 1] = "![" .. caption:gsub("([%[%]])", "\\%1") .. "](yaca:" .. name .. ")"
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
            { "Ctrl+B", "navigation" }, { "Ctrl+M", "reader" }, { "Ctrl+,", "connections" },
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
    local topics, search, label, preview, redraw
    local expanded = false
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
            native.ui_show(preview, expanded)
            if expanded then
                kit.place(preview, 8, 8, w - 16, h - 16)
                return
            end
        end
        kit.place(view.transcript, x, 58, w - x - 16, h - 72)
        if redraw then redraw() end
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
        local pictures, offsets = {}, {}
        for i, name in ipairs(illustrations) do pictures["yaca:" .. name] = i + (i18n.language == "zh" and 400 or 500) end
        preview = kit.create("button", form, { flat = true, text = t("picture") })
        local current, width, runs, cancel_resize
        -- Lay out all paragraphs and their illustrations as one scrollable RichEdit document.
        --@param none Uses the active chapter, viewport and trusted local resource map.
        --@return nil No return value.
        --@effect Preserves the first visible line on resize and never downloads an image.
        local function render()
            local w = math.max(64, native.ui_size(view.transcript) - kit.px(36))
            w = math.min(1104, w // 32 * 32)
            if width == w then return end
            local position = native.ui_reading(view.transcript, true)
            local first = width and position or current and current.line or 0
            width, offsets, tab.illustrated = w, {}, false
            window.truncate(view, 0)
            for _, run in ipairs(runs) do
                if run.image then
                    local index = native.ui_inline(view.transcript, run.image, w)
                    if index then offsets[index], tab.illustrated = run.image, true end
                    window.append(view, (index and "\n" or "") .. run.text .. "\n\n", run.style)
                else window.append(view, run.text, run.style) end
            end
            native.ui_reading(view.transcript, false, first)
        end
        -- Delay bitmap reflow during interactive resizing, without delaying direct chapter selection.
        --@param none Captures the current topic and document lifetime.
        --@return nil No return value.
        --@effect Cancels redundant resize work and renders only the final viewport.
        local function reflow()
            if cancel_resize then cancel_resize() cancel_resize = nil end
            if not width then render() return end
            if not current or #current.figures == 0 then return end
            -- Never re-enter a document that was closed or replaced during the debounce.
            --@param none Uses the originating tab descriptor.
            --@return nil No return value.
            --@effect Rebuilds the chapter at most once per settled width.
            cancel_resize = sched.after(125, function()
                cancel_resize = nil
                if not expanded and kit.belongs(form, tab.page) and tab.body == form then render() end
            end)
        end
        -- Close the guide only after retiring any outstanding resize timer.
        --@param event table Document closure.
        --@return nil No return value.
        --@effect Releases preview work and returns to the previous document.
        kit.on(form, "close", function(event)
            if cancel_resize then cancel_resize() end
            kit.close_modal(form)
        end)
        -- Enlarge only a clicked embedded object, leaving the document and its scroll position intact.
        --@param event table Character position supplied by the native document.
        --@return nil No return value.
        --@effect Shows the enlarged picture after a successful decode.
        kit.on(view.transcript, "figure", function(event)
            local id = offsets[event.number] or offsets[event.number - 1]
            if id and native.ui_picture(preview, id) then
                expanded = true
                layout()
                native.ui_focus(preview)
            end
        end)
        -- Return to the same chapter and discard the separate full-size bitmap.
        --@param event table Activated preview control.
        --@return nil No return value.
        --@effect Restores keyboard focus to the scrollable document.
        kit.on(preview, "click", function(event)
            expanded = false
            layout()
            native.ui_picture(preview, 0)
            native.ui_focus(view.transcript)
        end)
        -- Select a chapter without disturbing its position when the selection has not changed.
        --@param event table|nil Topic selection notification.
        --@return nil No return value.
        --@effect Reuses the same Markdown parser and monochrome style rules as the document viewer.
        local function show(event)
            local item = matches[native.ui_index(topics)]
            if runs and current == item then return end
            if current then current.line = native.ui_reading(view.transcript, true) end
            current, width, expanded = item, nil, false
            runs = item and markdown.render(item.body, true, pictures) or { { text = t("no_topics") } }
            native.ui_text(title, item and item.title or t("guide_title"))
            redraw = reflow
            layout()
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
            kit.items(topics, labels, 1)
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
