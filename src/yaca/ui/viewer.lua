--[[
Author: WaterRun
Date: 2026-12-25
File: viewer.lua
Description: Read-only code and text pages with on-demand file access and optional syntax highlighting.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local ink = require("yaca.ui.ink")
local codec = require("yaca.text")
local sched = require("yaca.sched")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = { PAGE = 131072 }

-- Display names of the highlighting families in ink.lua, in the order of the chooser.
M.NAMES = { c = "C / C++", cs = "C#", js = "JavaScript / TypeScript", java = "Java / Kotlin", go = "Go",
    rust = "Rust", php = "PHP", css = "CSS", lua = "Lua", py = "Python", ps1 = "PowerShell", sh = "Shell",
    bat = "Batch", ruby = "Ruby / Perl / R", sql = "SQL", xml = "XML / HTML", json = "JSON", jsonc = "JSONC",
    yaml = "YAML", toml = "TOML", ini = "INI", config = "Config", hcl = "HCL", proto = "Protobuf",
    graphql = "GraphQL", dockerfile = "Dockerfile", make = "Makefile", diff = "Diff", md = "Markdown",
    vb = "Visual Basic", pascal = "Pascal", matlab = "MATLAB", fortran = "Fortran", haskell = "Haskell",
    ocaml = "OCaml / F#", lisp = "Lisp", awk = "AWK / Tcl", csv = "CSV" }

-- End a non-final page at a complete line, or a character boundary within an oversized line.
--@param raw string Full window of file bytes starting at a known character boundary.
--@param encoding string|nil Encoding from an earlier page or the initial byte order mark.
--@return string Nonempty prefix. The following page starts at the first unused byte.
local function prefix(raw, encoding)
    if encoding == "UTF-16 LE" or encoding == "UTF-16 BE" then
        local unit = encoding == "UTF-16 LE" and "<I2" or ">I2"
        for i = #raw - 1, 1, -2 do
            if string.unpack(unit, raw, i) == 10 then return raw:sub(1, i + 1) end
        end
        local last = string.unpack(unit, raw, #raw - 1)
        if last == 13 or (last >= 0xd800 and last <= 0xdbff) then return raw:sub(1, -3) end
    else
        local stop = raw:match("^.*\n()")
        if stop then return raw:sub(1, stop - 1) end
        if raw:sub(-1) == "\r" then return raw:sub(1, -2) end
        if not encoding or encoding == "UTF-8" or encoding == "UTF-8 BOM" then
            local _, partial = utf8.len(raw)
            if partial and partial >= #raw - 2 and raw:byte(partial) >= 0xc2 then
                return raw:sub(1, partial - 1)
            end
        end
    end
    return raw
end

-- Read one bounded page. Retain only the visible text and offsets for pages reached so far.
--@param doc table File path, generation, established encoding and previously visited page boundaries.
--@param number integer One-based destination page, initially one.
--@return boolean|nil True on success. Failure leaves the displayed page intact.
--@return string|nil Message key for a changed or unreadable file, or binary data.
--@effect Reads at most PAGE bytes and records the next byte offset and line number.
function M.page(doc, number)
    local start = doc.pages[number]
    local raw, size, identity, stamp = native.fs_read_at(doc.path, start.offset, M.PAGE)
    if raw and doc.size then
        if identity ~= doc.identity or size < doc.size or (size == doc.size and stamp ~= doc.stamp) then
            return nil, "viewer_changed"
        end
        if size > doc.size then
            -- Allow append-only log growth, but reject in-place rewrites that shifted prior bytes.
            if doc.head and native.fs_read_at(doc.path, 0, #doc.head) ~= doc.head then
                return nil, "viewer_changed"
            end
            if start.prev_tail and start.offset >= #start.prev_tail and
                native.fs_read_at(doc.path, start.offset - #start.prev_tail, #start.prev_tail) ~= start.prev_tail then
                return nil, "viewer_changed"
            end
        end
    end
    if not raw or (#raw == 0 and number > 1) or (#raw < M.PAGE and start.offset + #raw < size) then
        return nil, "viewer_missing"
    end
    local encoding = doc.encoding or codec.signature(raw)
    local more = start.offset + #raw < size
    if more then raw = prefix(raw, encoding) end
    local text, name = codec.decode(raw, encoding)
    -- A legacy double-byte character may straddle a page containing no line break.
    if not text and more and #raw == M.PAGE and not raw:find("[\n%z]") then
        local shorter = raw:sub(1, -2)
        text, name = codec.decode(shorter, encoding)
        if text then raw = shorter end
    end
    if not text and encoding then text, name = codec.decode(raw) end
    if not text or text:find("\0", 1, true) then return nil, "viewer_binary" end
    text = util.lf(text)
    local _, breaks = text:gsub("\n", "")
    local stop = start.offset + #raw
    if number == 1 then doc.head = raw:sub(1, 64) end
    doc.page, doc.size, doc.text, doc.encoding = number, size, text, name
    doc.identity, doc.stamp = identity, stamp
    doc.shown = math.max(1, breaks + (text:sub(-1) == "\n" and 0 or 1))
    doc.progress = size == 0 and 100 or stop * 100 // size
    doc.pages[number + 1] = more and { offset = stop, line = start.line + breaks, prev_tail = raw:sub(-64) } or nil
    return true
end

-- Choose and validate a source file before changing tabs or dismissing a preview.
--@param root integer Owning main window.
--@param path string|nil Supplied path, or nil to ask the user.
--@return table|nil First page ready for display, or nil on cancellation or error.
--@effect Opens the file picker when needed and reports read errors to its owner.
function M.open(root, path)
    if not path then
        local err
        path, err = native.ui_markdown_file(root, t("viewer_title"), "source")
        if not path then
            if err then native.ui_message(root, t("viewer_title"), err, "error") end
            return
        end
    end
    local doc = { path = path, family = ink.language(path), pages = { { offset = 0, line = 0 } } }
    local ok, problem = M.page(doc, 1)
    if not ok then native.ui_message(root, t("viewer_title"), t(problem), "error") return end
    return doc
end

-- Create the reusable source tab without allocating an editor until a file is ready.
--@param owner table Tab that hosts the page.
--@param settings table Preferences with viewer_highlight.
--@return function Installs a document returned by M.open.
--@effect Creates and binds the page controls.
function M.show(owner, settings)
    local form = kit.form(owner, { text = t("viewer_title"), resize = true, min_width = 520, min_height = 300 })
    local open = kit.create("button", form, { text = t("viewer_open") })
    local external = kit.create("button", form, { text = t("viewer_system") })
    local rendered = kit.create("button", form, { text = t("viewer_rendered"), flat = true, symbol = "next" })
    local mode_label = kit.create("label", form, { text = t("viewer_highlight") })
    local mode = kit.create("combo", form)
    local hint = kit.create("label", form, { text = t("viewer_empty"), muted = true, center = true })
    local status = kit.create("label", form, { small = true, muted = true, rail = true, end_ellipsis = true })
    local previous = kit.create("button", form, { text = t("viewer_previous"), symbol = "prev", tab = 3 })
    local following = kit.create("button", form, { text = t("viewer_next"), symbol = "next", tab = 3 })
    local position = kit.create("label", form, { small = true, center = true })
    local families, labels = {}, { t("hl_auto"), t("hl_off") }
    for _, row in ipairs(ink.languages()) do
        families[#families + 1] = row[1]
        labels[#labels + 1] = M.NAMES[row[1]] or row[1]
    end
    kit.items(mode, labels, settings.viewer_highlight == false and 2 or 1)
    local doc, edit, gutter, preview, cancel_paint
    local width, height

    -- Fit the syntax chooser alongside the file actions whenever there is room.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Positions the active preview or the visible source controls.
    local function layout(w, h)
        width, height = w, h
        if preview then kit.place(preview.page, 0, 0, w, h) end
        kit.place(open, 12, 8, 82, 30)
        kit.place(hint, 12, h // 2 - 20, w - 24, 40)
        if not doc then return end
        local actions = doc.family == "md" and 432 or 242
        local compact = w - actions < 226
        local bar = compact and 82 or 46
        kit.place(external, 100, 8, 142, 30)
        kit.place(rendered, 248, 8, 184, 30)
        local combo = math.min(220, w - 94 - (compact and 0 or actions))
        local mx, my = compact and 12 or w - combo - 82, compact and 44 or 8
        kit.place(mode_label, mx, my + 6, 66, 22)
        kit.place(mode, mx + 70, my, combo, 360)
        kit.place(gutter, 12, bar, 57, h - bar - 40)
        kit.place(edit, 77, bar, w - 89, h - bar - 40)
        kit.place(status, 12, h - 34, w - (doc.size > M.PAGE and 220 or 24), 24)
        kit.place(previous, w - 202, h - 36, 30, 28)
        kit.place(position, w - 170, h - 34, 126, 24)
        kit.place(following, w - 42, h - 36, 30, 28)
    end
    kit.reflow(form, layout)

    -- Show line numbers and encoding before the path so long paths truncate last.
    --@param none Uses the displayed page and its remembered line offset.
    --@return nil No return value.
    --@effect Updates the status and paging controls without moving the selection.
    local function describe()
        if preview then return end
        local first = doc.pages[doc.page].line + 1
        local text = table.concat({ t("viewer_lines", first, first + doc.shown - 1), doc.encoding,
            util.format_size(doc.size), doc.plain and t("viewer_large") or doc.path }, "    ")
        native.ui_text(status, text)
        native.ui_tip(status, doc.plain and text .. "    " .. doc.path or text)
        native.ui_show(rendered, doc.family == "md")
        for _, id in ipairs({ previous, following, position }) do native.ui_show(id, doc.size > M.PAGE) end
        if doc.size > M.PAGE then
            native.ui_text(position, t("viewer_page", doc.page, doc.progress))
            native.ui_enable(previous, doc.page > 1)
            native.ui_enable(following, doc.pages[doc.page + 1] ~= nil)
        end
    end

    -- Reuse the decoded page when the user changes highlighting.
    --@param none Reads the current document and syntax chooser.
    --@return nil No return value.
    --@effect Replaces any pending color pass, preserving the text, scroll offset and selection.
    local function paint()
        if cancel_paint then cancel_paint() cancel_paint = nil end
        local choice = native.ui_index(mode)
        local family = choice == 1 and doc.family or families[choice - 2]
        doc.plain = M.NAMES[family] and #doc.text > M.PAGE
        if M.NAMES[family] and not doc.plain then
            -- Color only the current page after the native field has had a chance to paint.
            --@param none Captures the chosen highlighting family.
            --@return nil No return value.
            --@effect Applies syntax attributes to the read-only buffer.
            cancel_paint = sched.after(30, function()
                cancel_paint = nil
                native.ui_tokens(edit, require("yaca.ui.source").tokens(doc.text, family))
            end)
        else
            native.ui_tokens(edit, {})
        end
        describe()
    end

    -- Replace the source buffer only when a new page has been loaded successfully.
    --@param number integer|nil Destination page, or nil to display the preloaded first page.
    --@return nil No return value.
    --@effect Updates text, gutter, focus and syntax for the selected page.
    local function show_page(number)
        if number then
            if not doc or not doc.pages[number] then return end
            local ok, problem = M.page(doc, number)
            if not ok then native.ui_message(owner.root, t("viewer_title"), t(problem), "error") return end
        end
        native.ui_text(edit, (doc.text:gsub("\n", "\r\n")))
        native.ui_rich_top(edit)
        native.ui_gutter_base(gutter, doc.pages[doc.page].line)
        paint()
        native.ui_focus(edit)
    end

    -- Return to the original source buffer with its selection, scroll position and page index.
    --@param none Uses this viewer's child reader.
    --@return boolean True when a preview was closed.
    --@effect Retires the child reader and restores the source controls.
    local function return_to_text()
        if not preview then return false end
        kit.dispatch({ id = preview.body, type = "close" })
        for _, id in ipairs({ open, external, mode_label, mode, edit, gutter, status }) do native.ui_show(id, true) end
        describe()
        native.ui_focus(edit)
        return true
    end
    owner.back_step = return_to_text

    -- Install a validated file in this tab and discard only the old preview.
    --@param file table First page returned by M.open.
    --@return nil No return value.
    --@effect Allocates the source field once and reuses it for later files.
    local function display_file(file)
        return_to_text()
        if not edit then
            edit = kit.create("rich", form, { code = true, mono = true, readonly = true })
            gutter = kit.create("gutter", form, { buddy = edit })
            kit.on(edit, "restyle", paint)
            native.ui_show(hint, false)
            for _, id in ipairs({ external, mode_label, mode, status }) do native.ui_show(id, true) end
        end
        doc = file
        if owner.deck then require("yaca.ui.tabs").caption(owner, util.basename(doc.path), "file") end
        native.ui_layout(form, layout, width, height)
        show_page()
    end

    -- Choose a file to show.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Opens the file dialog.
    kit.on(open, "click", function(event)
        local file = M.open(owner.root)
        if file then display_file(file) end
    end)
    -- Hand the file to the Windows editor, for example to change it.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Starts Notepad or the registered editor with the file.
    kit.on(external, "click", function(event)
        if not doc then return end
        local ok, err = native.ui_file(owner.root, doc.path, "edit")
        if not ok then native.ui_message(owner.root, t("viewer_title"), tostring(err), "error") end
    end)
    -- Show a Markdown file formatted.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Embeds Markdown over this document without opening a second tab.
    kit.on(rendered, "click", function(event)
        if not doc or preview then return end
        local reader = require("yaca.ui.reader")
        -- Show a child reader without replacing the original text page.
        --@param file string Validated local Markdown file.
        --@param text string Decoded full document.
        --@return nil No return value.
        --@effect Hides source controls and shows a fresh preview viewport.
        local function display(file, text)
            preview = { page = kit.create("page", form), root = owner.root, parent = owner }
            local w, h = native.ui_size(form)
            native.ui_move(preview.page, 0, 0, w, h)
            for _, id in ipairs({ open, external, rendered, mode_label, mode, edit, gutter, status,
                previous, following, position }) do native.ui_show(id, false) end
            -- Release the embedded viewport after stopping all rendering timers.
            --@param none Uses this viewer's single preview.
            --@return nil No return value.
            --@effect Destroys preview controls only.
            function preview.done()
                kit.destroy(preview.page)
                preview = nil
            end
            reader.show(preview, util.basename(file), text, { back = t("back_to_viewer"), open = return_to_text })
        end
        reader.open(owner.root, doc.path, display)
    end)
    -- Re-color the page in the chosen language, or show it plain.
    --@param event table Chooser selection.
    --@return nil No return value.
    --@effect Recolors only the current buffer.
    kit.on(mode, "select", function(event) if doc then paint() end end)
    -- Turn the page back.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Restores the preceding source page when available.
    kit.on(previous, "click", function(event) if doc then show_page(doc.page - 1) end end)
    -- Turn the page forward.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Reads the next page only when requested.
    kit.on(following, "click", function(event) if doc then show_page(doc.page + 1) end end)
    -- Stop the background work before the page is destroyed.
    --@param event table Close notification.
    --@return nil No return value.
    --@effect Cancels pending coloring and closes the preview.
    kit.on(form, "close", function(event)
        if cancel_paint then cancel_paint() cancel_paint = nil end
        if preview then kit.dispatch({ id = preview.body, type = "close" }) end
        doc = nil
        kit.close_modal(form)
    end)
    for _, id in ipairs({ external, rendered, mode_label, mode, status, previous, following, position }) do
        native.ui_show(id, false)
    end
    kit.show_modal(form, owner)
    return display_file
end

return M
