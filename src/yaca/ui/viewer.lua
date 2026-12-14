--[[
Author: WaterRun
Date: 2026-12-14
File: viewer.lua
Description: Read-only text viewer with optional syntax highlighting. Large files are shown in pages of about
128 KB, cut at line breaks, so memory and lexing time stay small on old computers; a background pass counts
lines so the gutter shows true line numbers. Viewing never writes the file.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local ink = require("yaca.ui.ink")
local source = require("yaca.ui.source")
local codec = require("yaca.text")
local sched = require("yaca.sched")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = { PAGE = 131072, SCAN = 1048576 }

-- Display names of the highlighting families in ink.lua, in the order of the chooser.
M.NAMES = { c = "C / C++", cs = "C#", js = "JavaScript / TypeScript", java = "Java / Kotlin", go = "Go",
    rust = "Rust", php = "PHP", css = "CSS", lua = "Lua", py = "Python", ps1 = "PowerShell", sh = "Shell",
    bat = "Batch", ruby = "Ruby / Perl / R", sql = "SQL", xml = "XML / HTML", json = "JSON", jsonc = "JSONC",
    yaml = "YAML", toml = "TOML", ini = "INI", config = "Config", hcl = "HCL", proto = "Protobuf",
    graphql = "GraphQL", dockerfile = "Dockerfile", make = "Makefile", diff = "Diff", md = "Markdown",
    vb = "Visual Basic", pascal = "Pascal", matlab = "MATLAB", fortran = "Fortran", haskell = "Haskell",
    ocaml = "OCaml / F#", lisp = "Lisp", awk = "AWK / Tcl", csv = "CSV" }

-- Decode one page for display. Viewing needs no lossless round trip, so text that no encoding
-- explains exactly is shown through the ANSI code page instead of being refused.
--@param raw string Page bytes.
--@param preferred string|nil Encoding found on the first page.
--@return string|nil UTF-8 text with LF line ends, or nil for binary data.
--@return string Encoding name, or "binary".
function M.decode(raw, preferred)
    local text, encoding = codec.decode(raw, preferred)
    if not text and preferred then text, encoding = codec.decode(raw) end
    if text then return util.lf(text), encoding end
    local _, zeros = raw:sub(1, 4096):gsub("%z", "")
    if zeros > 32 then return nil, "binary" end
    return util.lf((native.text_decode((raw:gsub("%z", " ")), "ansi"))), "ANSI"
end

-- Find where the next page starts: the first line break at or after the target offset.
--@param chunk string Bytes read from offset base.
--@param base integer File offset of the chunk.
--@param target integer Wanted page start.
--@param wide string|nil "le" or "be" for UTF-16 text.
--@return integer|nil File offset of the page start, or nil when the chunk has no break after the target.
function M.cut(chunk, base, target, wide)
    local at = chunk:find("\n", target - base + 1, true)
    if not at then return nil end
    -- In UTF-16 LE the break is 0A 00; the page starts after the zero byte.
    if wide == "le" then at = at + 1 end
    return base + at
end

-- Open one viewer page in a tab.
--@param owner table Tab that hosts the page.
--@param settings table Preferences with viewer_highlight.
--@param path string|nil File to show at once.
--@return table View with open(path).
--@effect Creates the page; reading starts only for a chosen file.
function M.show(owner, settings, path)
    local form = kit.form(owner, { text = t("viewer_title"), resize = true, min_width = 520, min_height = 300 })
    local open = kit.create("button", form, { text = t("viewer_open") })
    local external = kit.create("button", form, { text = t("viewer_system") })
    local rendered = kit.create("button", form, { text = t("viewer_rendered"), flat = true, symbol = "next" })
    local mode_label = kit.create("label", form, { text = t("viewer_highlight") })
    local mode = kit.create("combo", form)
    local edit = kit.create("rich", form, { code = true, mono = true, readonly = true })
    local gutter = kit.create("gutter", form, { buddy = edit })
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
    local view = {}
    local doc, cancel_scan, cancel_paint, preview

    -- Language used for the current page, or nil for plain text.
    --@param none Reads the chooser and the file name.
    --@return string|nil Highlighting family.
    local function language()
        local choice = native.ui_index(mode)
        if choice == 2 or not doc then return nil end
        if choice >= 3 then return families[choice - 2] end
        local family = ink.language(util.basename(doc.path))
        for _, id in ipairs(families) do if id == family then return family end end
        return nil
    end

    -- Describe the document and the page in the status line and the page controls.
    --@param none Uses the open document.
    --@return nil No return value.
    --@effect Updates labels and button states.
    local function describe()
        if preview then return end
        -- Without a document only the hint shows; paging appears once a file has more than one page.
        for _, id in ipairs({ edit, gutter, status }) do native.ui_show(id, doc ~= nil) end
        local paged = doc ~= nil and (#doc.starts > 1 or not doc.complete)
        for _, id in ipairs({ previous, following, position }) do native.ui_show(id, paged) end
        native.ui_enable(external, doc ~= nil)
        if not doc then
            native.ui_text(status, "")
            native.ui_text(position, "")
            return
        end
        local total = doc.complete and tostring(#doc.starts) or (#doc.starts .. "+")
        native.ui_text(position, t("viewer_page", doc.page, total))
        local first = (doc.lines[doc.page] or 0) + 1
        local text = table.concat({ doc.path, doc.encoding, util.format_size(doc.size),
            t("viewer_lines", first, first + doc.shown - 1) }, "    ")
        if not doc.complete then text = text .. "    " .. t("viewer_indexing", doc.scanned * 100 // math.max(1, doc.size)) end
        if doc.plain then text = text .. "    " .. t("viewer_large") end
        native.ui_text(status, text)
        native.ui_tip(status, text)
        native.ui_enable(previous, doc.page > 1)
        native.ui_enable(following, doc.page < #doc.starts or not doc.complete and doc.starts[doc.page + 1] ~= nil)
        native.ui_show(rendered, ink.language(util.basename(doc.path)) == "md")
    end

    -- Color the page after it is on screen, so a slow lexer never delays the text itself.
    --@param text string Page text.
    --@return nil No return value.
    --@effect Applies or clears the syntax colors.
    local function paint(text)
        if cancel_paint then cancel_paint() cancel_paint = nil end
        local family = language()
        doc.plain = family ~= nil and #text > M.PAGE * 2
        if not family or doc.plain then native.ui_tokens(edit, {}) describe() return end
        -- Lex once the page has been drawn.
        --@param none Captures the page text.
        --@return nil No return value.
        cancel_paint = sched.after(30, function()
            cancel_paint = nil
            if doc then native.ui_tokens(edit, source.tokens(text, family)) end
        end)
        describe()
    end

    -- Show one page of the open document.
    --@param number integer One-based page.
    --@return nil No return value.
    --@effect Reads only that page from disk.
    local function show_page(number)
        local start = doc.starts[number]
        if not start then return end
        local stop = doc.starts[number + 1] or (doc.complete and doc.size) or math.min(doc.size, start + M.PAGE * 4)
        local raw = native.fs_read_at(doc.path, start, math.max(0, stop - start))
        local text = raw and M.decode(raw, doc.encoding ~= "binary" and doc.encoding or nil) or ""
        doc.page = number
        local _, breaks = text:gsub("\n", "")
        doc.shown = breaks + ((text ~= "" and text:sub(-1) ~= "\n") and 1 or 0)
        native.ui_text(edit, (text:gsub("\n", "\r\n")))
        native.ui_rich_top(edit)
        native.ui_gutter_base(gutter, doc.lines[number] or 0)
        paint(text)
    end

    -- Count lines and find page starts in the background, a megabyte at a time.
    --@param none Uses the open document.
    --@return nil No return value.
    --@effect Extends the page table and refreshes the page controls; stops when the file ends.
    local function scan()
        cancel_scan = nil
        if not doc or doc.complete then return end
        local base = doc.scanned
        local chunk = native.fs_read_at(doc.path, base, M.SCAN)
        if not chunk or chunk == "" then doc.complete = true describe() return end
        local stop = base + #chunk
        while true do
            local last = doc.starts[#doc.starts]
            local target = last + M.PAGE
            if target >= doc.size or target >= stop then break end
            local from = math.max(target, base)
            local cut = M.cut(chunk, base, from, doc.wide)
            -- A single line longer than four pages is cut anyway, at a character boundary.
            if not cut and stop - last >= M.PAGE * 4 then
                cut = from
                while cut > base and (chunk:byte(cut - base + 1) or 0) >= 0x80 and chunk:byte(cut - base + 1) < 0xC0 do
                    cut = cut - 1
                end
                if doc.wide and cut % 2 == 1 then cut = cut + 1 end
            end
            if not cut or cut > stop then break end
            -- Lines before the new page: all breaks counted in earlier chunks plus those in this one before it.
            local _, breaks = chunk:sub(1, cut - base):gsub("\n", "")
            doc.starts[#doc.starts + 1] = cut
            doc.lines[#doc.lines + 1] = doc.count + breaks
        end
        local _, breaks = chunk:gsub("\n", "")
        doc.count = doc.count + breaks
        doc.scanned = stop
        if stop >= doc.size then doc.complete = true end
        describe()
        if not doc.complete then cancel_scan = sched.after(10, scan) end
    end

    -- Return to the original source buffer with its selection, scroll position and page index.
    --@param none Uses this viewer's child reader.
    --@return boolean True when a preview was closed.
    --@effect Retires the child reader and restores the source controls.
    local function return_to_text()
        if not preview then return false end
        kit.dispatch({ id = preview.body, type = "close" })
        for _, id in ipairs({ open, external, mode_label, mode }) do native.ui_show(id, true) end
        describe()
        native.ui_focus(edit)
        return true
    end
    owner.back_step = return_to_text
    -- Open a file: detect its encoding from the start, show the first page and start counting lines.
    --@param file string|nil Path, or nil to ask with the open dialog.
    --@return nil No return value.
    --@effect Reads the file; never changes it.
    function view.open(file)
        return_to_text()
        if not file then
            local err
            file, err = native.ui_markdown_file(owner.root, t("viewer_open"), "source")
            if not file then
                if err then native.ui_message(owner.root, t("viewer_title"), err, "error") end
                return
            end
        end
        local stat = native.fs_stat(file)
        if not stat or stat.dir then native.ui_message(owner.root, t("viewer_title"), t("viewer_missing"), "error") return end
        if cancel_scan then cancel_scan() cancel_scan = nil end
        local head = native.fs_read_at(file, 0, 4096) or ""
        local _, encoding = M.decode(head)
        if encoding == "binary" then
            native.ui_message(owner.root, t("viewer_title"), t("viewer_binary"), "info")
            return
        end
        doc = { path = file, size = stat.size or 0, encoding = encoding, starts = { 0 }, lines = { 0 },
            scanned = 0, count = 0, page = 1, shown = 0,
            wide = encoding == "UTF-16 LE" and "le" or encoding == "UTF-16 BE" and "be" or nil }
        if owner.deck then require("yaca.ui.tabs").caption(owner, util.basename(file), owner.symbol or "file") end
        native.ui_show(hint, false)
        if doc.size <= M.PAGE then doc.complete, doc.scanned = true, doc.size end
        show_page(1)
        if not doc.complete then cancel_scan = sched.after(10, scan) end
    end

    -- Place the command row, the document with its gutter and the status row.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Positions every control of the page.
    kit.reflow(form, function(w, h)
        if preview then kit.place(preview.page, 0, 0, w, h) end
        local compact = w < 670
        local bar = compact and 82 or 46
        kit.place(open, 12, 8, 104, 30)
        kit.place(external, 122, 8, 150, 30)
        kit.place(rendered, 278, 8, 140, 30)
        local combo = math.min(220, math.max(140, w // 4))
        local mx, my = compact and 12 or w - combo - 82, compact and 44 or 8
        kit.place(mode_label, mx, my + 6, 66, 22)
        kit.place(mode, mx + 70, my, combo, 360)
        kit.place(gutter, 12, bar, 57, h - bar - 40)
        kit.place(edit, 69, bar, w - 81, h - bar - 40)
        kit.place(hint, 69, bar + (h - bar - 40) // 2 - 20, w - 81, 40)
        kit.place(status, 12, h - 34, w - 220, 24)
        kit.place(previous, w - 202, h - 36, 30, 28)
        kit.place(position, w - 170, h - 34, 126, 24)
        kit.place(following, w - 42, h - 36, 30, 28)
    end)
    -- Choose a file to show.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Opens the file dialog.
    kit.on(open, "click", function(event) view.open() end)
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
    kit.on(mode, "select", function(event) if doc then show_page(doc.page) end end)
    -- Turn the page back.
    --@param event table Button click.
    --@return nil No return value.
    kit.on(previous, "click", function(event) if doc and doc.page > 1 then show_page(doc.page - 1) end end)
    -- Turn the page forward.
    --@param event table Button click.
    --@return nil No return value.
    kit.on(following, "click", function(event) if doc and doc.starts[doc.page + 1] then show_page(doc.page + 1) end end)
    -- Stop the background work before the page is destroyed.
    --@param event table Close notification.
    --@return nil No return value.
    --@effect Cancels pending scans and coloring.
    kit.on(form, "close", function(event)
        if cancel_scan then cancel_scan() cancel_scan = nil end
        if cancel_paint then cancel_paint() cancel_paint = nil end
        if preview then kit.dispatch({ id = preview.body, type = "close" }) end
        doc = nil
        kit.close_modal(form)
    end)
    native.ui_show(rendered, false)
    describe()
    kit.show_modal(form, owner)
    if path then view.open(path) end
    return view
end

return M
