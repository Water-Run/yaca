--[[
Author: WaterRun
Date: 2026-12-13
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
            { "F2", "rename_chat" }, { "Ctrl+S", "save_binding" }, { "Ctrl+W", "close_tab" }, { "Ctrl+Tab", "next_tab" }, { "Ctrl+Shift+Tab", "previous_tab" },
            { "Ctrl+Shift+PgUp", "tab_left" }, { "Ctrl+Shift+PgDn", "tab_right" },
            { "Ctrl+1…8 / Ctrl+9", "key_tab" }, { "Alt+F4", "key_close" } },
        { t("priorities"), { "Ctrl+L", "key_editor" }, { enter, "key_send", 1 }, { "Ctrl+Enter", "key_send", 2 },
            { "Alt+Enter", "key_send", 3 }, { newline, "key_newline" }, { "Ctrl+J", "btw" },
            { "Ctrl+Shift+C", "copy" }, { "Esc", "stop" }, { "Up / Down / Tab", "key_completion" },
            { "Ctrl+Up / Ctrl+Down", "key_order" }, { "Ctrl+F / F3", "key_find" },
            { "Ctrl+Z,X,C,V,A", "key_edit" }, { "F1", "guide_title" }, { "Ctrl+F1", "shortcuts" } },
    }
    return groups
end

-- Build the current shortcut reference as standard Markdown with inline-code keystrokes.
--@param settings table Current bindings, including Enter inversion and command prefix.
--@return string Markdown text ready for the offline reader.
function M.keys(settings)
    local sections = {}
    local tick = string.char(96)
    for _, group in ipairs(reference(settings)) do
        sections[#sections + 1] = "## " .. group[1] .. "\n"
        sections[#sections + 1] = "| " .. t("key_binding") .. " | " .. t("key_action") .. " |\n| --- | --- |"
        for i = 2, #group do
            local name, key, priority = table.unpack(group[i])
            local body = priority and t(key, t("input_" .. settings.order[priority])) or t(key)
            local keys = tick .. name:gsub(" / ", tick .. " / " .. tick) .. tick
            sections[#sections + 1] = "| " .. keys .. " | " .. body .. " |"
        end
        sections[#sections + 1] = ""
    end
    sections[#sections + 1] = t("key_prefix", tick .. settings.prefix .. tick)
    return table.concat(sections, "\n")
end

-- Display one independent help page. Guide searches remain local and never touch a conversation.
--@param tab table Active tab descriptor.
--@param settings table Shared display and keyboard preferences.
--@param keys boolean True for the keyboard summary.
--@param navigate function Routes the link to the other help page.
--@return nil No return value.
--@effect Installs search, topic selection, page layout and cross-navigation handlers.
function M.show(tab, settings, keys, navigate)
    if keys then
        -- Read the active shortcuts when the tab is revisited.
        --@param none Reads the shared preference object.
        --@return string Localized Markdown with the latest assignments.
        local function keys_text() return M.keys(settings) end
        -- Navigate from the shortcut reference to the illustrated guide.
        --@param event table Link activation.
        --@return nil No return value.
        --@effect Selects or opens the guide.
        local function guide(event) navigate("help") end
        require("yaca.ui.reader").show(tab, t("shortcuts"), keys_text(), {
            refresh = keys_text, link = t("guide_title"), open = guide })
        return
    end
    local form = kit.form(tab, { text = t("guide_title"), resize = true })
    local title = kit.create("label", form, { heading = true, end_ellipsis = true })
    local link = kit.create("button", form, { text = t("shortcuts") })
    local view = { transcript = kit.create("rich", form) }
    local topics, search, label, preview, redraw
    local part = kit.radios(form, { t("guide_basic"), t("guide_advanced") }, 1)
    local previous, following, shrink, counter
    local expanded = false
    -- Position the chapter index beside the text and keep all key rows vertically scrollable.
    --@param event table|nil Resize event, nil during initial positioning.
    --@return nil No return value.
    --@effect Moves only native controls in this document.
    local function layout(event)
        local w, h = native.ui_size(form)
        w, h = w * 96 // kit.px(96), h * 96 // kit.px(96)
        local x = math.max(192, math.min(254, w // 3))
        do
            kit.radio_row(part, 12, 12, x - 22, 115)
            kit.place(label, 14, 47, x - 28, 22)
            kit.place(search, 14, 72, x - 28, 28)
            kit.place(topics, 6, 110, x - 16, h - 124)
        end
        kit.place(title, x, 14, w - x - 184, 34)
        kit.place(link, w - 174, 14, 158, 31)
        do
            for _, id in ipairs({ part[1], part[2], label, search, topics, title, link, view.transcript, previous, following, counter }) do
                native.ui_show(id, not expanded)
            end
            native.ui_show(preview, expanded)
            native.ui_show(shrink, expanded)
            if expanded then
                kit.place(shrink, 10, 7, 151, 31)
                kit.place(preview, 8, 44, w - 16, h - 52)
                return
            end
            local unit = math.min(122, (w - x - 42) // 3)
            kit.place(previous, x, h - 41, unit, 30)
            kit.place(counter, x + unit + 5, h - 36, w - x - 2 * unit - 26, 24)
            kit.place(following, w - 16 - unit, h - 41, unit, 30)
        end
        kit.place(view.transcript, x, 58, w - x - 16, h - 109)
        if redraw then redraw() end
    end
    do
        local chapters = M.chapters(native.ui_manual(i18n.language == "zh"))
        local books = { chapters, require("yaca.ui.advanced").chapters(i18n.language) }
        local bookmarks, section = {}, 1
        local matches = {}
        label = kit.create("label", form, { text = t("find_help"), strong = true })
        search = kit.create("edit", form)
        tab.search_field = search
        topics = kit.create("list", form, { row_height = 30 })
        local pictures, offsets = {}, {}
        for i, name in ipairs(illustrations) do pictures["yaca:" .. name] = i + (i18n.language == "zh" and 400 or 500) end
        preview = kit.create("button", form, { flat = true, text = t("picture") })
        shrink = kit.create("button", form, { text = t("picture_smaller") .. "  (Esc)", symbol = "prev", left = true })
        native.ui_tip(preview, t("picture_back"))
        previous = kit.create("button", form, { text = t("prev_topic"), symbol = "prev", left = true })
        following = kit.create("button", form, { text = t("next_topic"), symbol = "next" })
        counter = kit.create("label", form, { muted = true, center = true })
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
            local start = 1
            for i, run in ipairs(runs) do
                if run.image then
                    window.append_runs(view, runs, start, i - 1)
                    local index = native.ui_inline(view.transcript, run.image, w)
                    if index then offsets[index], tab.illustrated = run.image, true end
                    window.append(view, (index and "\n" or "") .. run.text .. "\n\n", run.style)
                    start = i + 1
                end
            end
            window.append_runs(view, runs, start)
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
        --@param event table|nil Preview button, zoom-out action or Escape.
        --@return boolean Whether an expanded picture was dismissed.
        --@effect Restores keyboard focus to the scrollable document.
        local function collapse(event)
            if not expanded then return kit.clear_search(search) end
            expanded = false
            layout()
            native.ui_picture(preview, 0)
            native.ui_focus(view.transcript)
            return true
        end
        tab.back_step = collapse
        kit.on(preview, "click", collapse)
        kit.on(shrink, "click", collapse)
        -- Select a chapter without disturbing its position when the selection has not changed.
        --@param event table|nil Topic selection notification.
        --@return nil No return value.
        --@effect Reuses the same Markdown parser and monochrome style rules as the document viewer.
        local function show(event)
            local at = native.ui_index(topics)
            local item = matches[at]
            kit.enable(previous, at > 1, topics)
            kit.enable(following, at > 0 and at < #matches, topics)
            tab.topic_index, tab.topic_count = item and at or 0, #matches
            native.ui_text(counter, item and (at .. " / " .. #matches) or "")
            if runs and current == item then return end
            if current then current.line = native.ui_reading(view.transcript) end
            current, width, expanded = item, nil, false
            runs = item and markdown.render(item.body, true, pictures) or { { text = t("no_topics") } }
            native.ui_text(title, item and item.title or t("guide_title"))
            redraw = reflow
            layout()
        end
        -- Search complete chapters using literal text, including non-ASCII words.
        --@param event table|nil Search field edit.
        --@return nil No return value.
        --@effect Preserves a matching chapter or restores the last chapter read in the chosen section.
        local function filter(event)
            local query, labels = util.trim(native.ui_text(search)):lower(), {}
            local at = 1
            tab.filter_text = query
            matches = {}
            for _, item in ipairs(chapters) do
                if (item.title .. "\n" .. item.body):lower():find(query, 1, true) then
                    labels[#labels + 1], matches[#matches + 1] = item.title, item
                    if item == current or not event and item == bookmarks[section] then at = #matches end
                end
            end
            kit.items(topics, labels, at)
            show()
        end
        -- Keep the search term and independent chapter positions when moving between books.
        --@param event table Activation of a guide section radio button.
        --@return nil No return value.
        --@effect Refreshes the chapter list and reuses the previous scroll position.
        local function switch(event)
            local next_section = kit.radio_index(part)
            if next_section == section then return end
            if current then bookmarks[section] = current end
            section, chapters = next_section, books[next_section]
            filter()
        end
        for _, id in ipairs(part) do kit.on(id, "click", switch) end
        -- Advance within the actual search result, preserving the position on the previous page.
        --@param event table Previous or next button activation.
        --@return nil No return value.
        --@effect Updates the native selection and displays one chapter without wrapping at an end.
        local function step(event)
            local at = native.ui_index(topics) + (event.id == previous and -1 or 1)
            if matches[at] then native.ui_index(topics, at) show() end
        end
        kit.on(previous, "click", step)
        kit.on(following, "click", step)
        -- Select an item in the current filtered list through the public application tool.
        --@param at integer One-based row number in the current search.
        --@return boolean True after an available topic was displayed.
        --@effect Dismisses an enlarged figure first and reuses the normal selection path.
        function tab.topic(at)
            if not matches[at] then return false end
            if expanded then collapse() end
            native.ui_index(topics, at)
            show()
            return true
        end
        kit.on(search, "change", filter)
        kit.on(topics, "select", show)
        filter()
    end
    -- Activate the companion page without losing the selected chapter.
    --@param event table Link click.
    --@return nil No return value.
    --@effect Opens or selects the other tab.
    kit.on(link, "click", function(event) navigate("shortcuts") end)
    kit.on(form, "resize", layout)
    layout()
    kit.show_modal(form, tab)
    native.ui_focus(search or view.transcript)
end

return M
