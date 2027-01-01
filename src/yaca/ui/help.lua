--[[
Author: WaterRun
Date: 2026-12-21
File: help.lua
Description: Searchable offline chapters from the packaged bilingual manual and an independent keyboard reference reflecting the current editor preferences.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local kit = require("yaca.ui.kit")
local window = require("yaca.ui.window")
local sched = require("yaca.sched")
local markdown = require("yaca.ui.markdown")
local i18n = require("yaca.i18n")
local util = require("yaca.util")
local t = i18n.t
local M = {}
local illustrations = { "main", "start", "updates", "connection", "connections", "workspace", "question",
    "approval", "settings", "prompts", "priorities", "history", "markdown", "appearance", "dark", "storage",
    "general", "providers", "shells", "lua" }
-- The guide is offline and still. A recording appears there as the illustration of its final state.
local recordings = { task = "main" }

-- Convert the numbered sections of the bundled manual to Markdown, keeping images in source order.
--@param text string Source of the manual, docs/manual/<language>.rst, in UTF-8.
--@return table Ordered chapters with a title and locally formatted text.
function M.chapters(text)
    local lines, pages = util.lines(util.lf(text)), {}
    local page, code, grid
    local tick = string.char(96)
    for i, line in ipairs(lines) do
        local next_line = lines[i + 1] or ""
        if page and code and line:match("^%S") then
            page.parts[#page.parts + 1] = tick:rep(3) .. "\n"
            code = false
        end
        if line:match("^%d+%. ") and next_line:match("^%-%-+$") then
            page = { title = line, parts = {}, figures = {} }
            pages[#pages + 1] = page
            code, grid = false, false
        elseif page then
            local parts = page.parts
            if line:match("^%.%. code::") then
                code = true
                parts[#parts + 1] = tick:rep(3) .. (line:match("::%s*(%S+)") or "")
            elseif code then
                if line:match("^   ") then parts[#parts + 1] = line:sub(4)
                elseif line == "" and next_line:match("^   ") and parts[#parts]:sub(1, 3) ~= tick:rep(3) then
                    parts[#parts + 1] = ""
                end
            elseif line:match("^%.%. image::") then
                -- Only the still illustrations are packaged. Recordings without a matching still stay online.
                local name = line:match("%.%./images/%a+/([%w_]+)%.png$")
                    or recordings[line:match("%.%./motion/%a+/([%w_]+)%.png$") or ""]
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
                if line:match("^%.%. _") then line = line:sub(5) end
                line = line:gsub(tick:rep(2), tick):gsub(tick .. "_", tick)
                if grid then line = line:gsub(tick, ""):gsub("%*%*", "") end
                parts[#parts + 1] = line
            end
        end
    end
    if page and code then page.parts[#page.parts + 1] = tick:rep(3) end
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
            { "Ctrl+Shift+C", "copy" }, { "Esc Esc", "stop" }, { "Up / Down / Tab", "key_completion" },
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
    local automatic = kit.create("check", form, { text = t("guide_auto_turn"), tip = t("guide_auto_tip") })
    local link = kit.create("button", form, { text = t("shortcuts") })
    local view = { transcript = kit.create("rich", form, { chapter_check = automatic }), illustrated_guide = true }
    -- Reflect the current preference after reopening the guide or adopting an external edit.
    --@param event table|nil Page activation or initial construction.
    --@return nil No return value.
    --@effect Synchronizes the checkbox without changing the current chapter, selection or viewport.
    local function reload(event)
        native.ui_checked(automatic, settings.guide_auto_turn ~= false)
    end
    kit.on(form, "reload", reload)
    reload()
    -- Save the wheel preference independently of manual navigation.
    --@param event table User activation of the checkbox.
    --@return nil No return value.
    --@effect Saves the setting or restores the previous value and reports the write error.
    kit.on(automatic, "click", function(event)
        local ok, err = config.change(settings, { guide_auto_turn = native.ui_checked(automatic) })
        if not ok then
            reload()
            kit.failed(form, t("guide_title"), err)
        end
    end)
    local topics, search, label, preview, redraw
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
            kit.place(label, 14, 14, x - 28, 22)
            kit.place(search, 14, 40, x - 28, 28)
            kit.place(topics, 6, 78, x - 16, h - 92)
        end
        local span = w - x - 16
        local zh = i18n.language == "zh"
        local check_w = zh and 132 or 165
        local link_w = zh and math.min(158, math.max(90, span // 4)) or 158
        local stacked = span < check_w + link_w + (zh and 176 or 209)
        local split = span < check_w + link_w + 6
        local row = stacked and 43 or 14
        local body = row + 44 + (split and 30 or 0)
        local right = w - 16
        local check_x = split and x or right - link_w - check_w - 6
        kit.place(title, x, stacked and 8 or 14, stacked and span or check_x - x - 9, 32)
        kit.place(automatic, check_x, row + 3, math.min(span, check_w), 25)
        kit.place(link, right - math.min(span, link_w), row + (split and 30 or 0), math.min(span, link_w), 31)
        do
            for _, id in ipairs({ label, search, topics, title, automatic, link, view.transcript, previous, following, counter }) do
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
        kit.place(view.transcript, x, body, span, math.max(1, h - body - 51))
        if redraw then redraw() end
    end
    do
        local books = M.books(native.ui_manual(i18n.language == "zh"), i18n.language, settings.prefix)
        local captions = { t("guide_basic"), t("guide_advanced") }
        local matches, indices, positions, last_index = {}, {}, {}, 0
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
        --@param preserve boolean|nil Keep the selection and exact viewport across a palette change.
        --@return nil No return value.
        --@effect Preserves the first visible line on resize and never downloads an image.
        local function render(preserve)
            local w = math.max(64, native.ui_size(view.transcript) - kit.px(36))
            w = math.min(1104, w // 32 * 32)
            if width == w and not preserve then return end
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
            if preserve then native.ui_reading(view.transcript, false)
            else native.ui_reading(view.transcript, false, first) end
        end
        -- A guide may mix pictures with tables, so regenerate both from the active chapter.
        --@param event table Native palette or display metric change.
        --@return nil No return value.
        --@effect Refreshes the active chapter while preserving the reader's selected text.
        kit.on(view.transcript, "format_blocks", function(event)
            if current and not expanded then render(true) end
        end)
        -- Delay bitmap reflow during interactive resizing, without delaying direct chapter selection.
        --@param none Captures the current topic and document lifetime.
        --@return nil No return value.
        --@effect Cancels redundant resize work and renders only the final viewport.
        local function reflow()
            if cancel_resize then cancel_resize() cancel_resize = nil end
            if not width then render() return end
            if not current or #current.figures == 0 and not current.has_code then return end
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
        --@effect Uses the shared Markdown styles and keeps illustrations local to this chapter.
        local function show(event)
            local row = native.ui_index(topics)
            local at = positions[row] or 0
            if row > 0 and not positions[row] and #matches > 0 then
                local upward = row > 1 and last_index == row + 1
                row = row + (upward and -1 or 1)
                at = positions[row] or 0
                native.ui_index(topics, row)
            end
            last_index = row
            local item = matches[at]
            kit.enable(previous, at > 1, topics)
            kit.enable(following, at > 0 and at < #matches, topics)
            tab.topic_index, tab.topic_count = item and at or 0, #matches
            native.ui_text(counter, item and (at .. " / " .. #matches) or "")
            if runs and current == item then return end
            if current then current.line = native.ui_reading(view.transcript) end
            current, width, expanded = item, nil, false
            runs = item and markdown.render(item.body, true, pictures, true) or { { text = t("no_topics") } }
            if item then
                for _, run in ipairs(runs) do if run.fence then item.has_code = true break end end
            end
            native.ui_text(title, item and item.title or t("guide_title"))
            native.ui_tip(title, item and item.title or t("guide_title"))
            redraw = reflow
            layout()
        end
        -- Search both sections, keeping their headings out of the chapter count and navigation targets.
        --@param event table|nil Search field edit or initial display.
        --@return nil No return value.
        --@effect Publishes only populated groups and retains a matching chapter when possible.
        local function filter(event)
            local query = util.trim(native.ui_text(search)):lower()
            local labels, flags, selected = {}, {}, 0
            tab.filter_text = query
            matches, positions, indices = {}, {}, {}
            for section, book in ipairs(books) do
                local first = true
                for _, item in ipairs(book) do
                    item.search = item.search or (captions[section] .. "\n" .. item.title .. "\n" .. item.body):lower()
                    if query == "" or item.search:find(query, 1, true) then
                        if first then
                            labels[#labels + 1], flags[#flags + 1] = captions[section], -2
                            first = false
                        end
                        matches[#matches + 1] = item
                        labels[#labels + 1], flags[#flags + 1] = item.title, -3
                        positions[#labels], indices[#matches] = #matches, #labels
                        if selected == 0 or item == current then selected = #labels end
                    end
                end
            end
            kit.items(topics, labels, selected, flags)
            show()
        end
        -- Select a real chapter, skipping decorative headings, for mouse, keyboard and application callers.
        --@param at integer One-based chapter number in the current search.
        --@return boolean True when the requested chapter exists.
        --@effect Dismisses any enlarged figure and restores the selected reading position.
        function tab.topic(at)
            if not indices[at] then return false end
            if expanded then collapse() end
            native.ui_index(topics, indices[at])
            show()
            return true
        end
        -- Move across the section boundary without requiring a separate mode switch.
        --@param event table Previous, next or a wheel event at the document boundary.
        --@return nil No return value.
        --@effect Keyboard and button visits remember positions. Wheel transitions start at the nearer edge.
        local function step(event)
            local wheel = event.type == "chapter"
            if wheel and not native.ui_checked(automatic) then return end
            local direction = wheel and event.number or event.id == previous and -1 or 1
            local at = tab.topic_index + direction
            if not matches[at] or expanded then return end
            if wheel then matches[at].line = 0 end
            if tab.topic(at) and wheel and direction < 0 then native.ui_chat(view.transcript, "tail") end
        end
        kit.on(previous, "click", step)
        kit.on(following, "click", step)
        kit.on(view.transcript, "chapter", step)
        kit.on(search, "change", filter)
        kit.on(topics, "select", show)
        -- Selecting a row while the list still has its creation size scrolls past the first heading.
        layout()
        filter()
    end
    -- Activate the companion page without losing the selected chapter.
    --@param event table Link click.
    --@return nil No return value.
    --@effect Opens or selects the other tab.
    kit.on(link, "click", function(event) navigate("shortcuts") end)
    kit.on(form, "resize", layout)
    kit.show_modal(form, tab)
    native.ui_focus(search or view.transcript)
end

-- Build a fresh searchable index: the packaged manual as Basics and the handbook topics as Advanced.
--@param manual string Embedded RST in the requested language.
--@param language string Interface language code.
--@param prefix string|nil Active command prefix, or slash when running standalone checks.
--@return table Exactly two ordered chapter arrays. Section headings are not selectable chapters.
function M.books(manual, language, prefix)
    return { M.chapters(manual), require("yaca.ui.handbook").chapters(language, prefix or "/") }
end

return M
