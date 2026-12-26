--[[
Author: WaterRun
Date: 2026-12-26
File: tools.lua
Description: The agent's tools (list, read, search, write, edit, rename, delete, exec, lua): JSON schemas sent to the model, the paths each call touches for permission checks, a human description for approval prompts, and the implementations.
]]

local native = require("yaca.native")
local json = require("yaca.json")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local sched = require("yaca.sched")
local permission = require("yaca.agent.permission")
local control = require("yaca.agent.control")
local documents = require("yaca.agent.documents")
local codec = require("yaca.text")
local scriptlib = require("yaca.agent.scriptlib")
local encoding_field = { type = "string", description = "Files are detected and keep their encoding. Give one only when detection fails, or to write a file in another encoding: UTF-8, UTF-8 BOM, UTF-16 LE, UTF-16 BE, ANSI, GBK or Big5." }

local M = {}

M.RESULT_LIMIT = 30000
M.READ_LINES = 400
M.CONCISE_WINDOW = 12288

-- Build a JSON schema object for tool parameters.
--@param properties table Property schemas by name.
--@param required table Names of required properties.
--@return table JSON schema with explicit object and array markers.
local function schema(properties, required)
    return { type = "object", properties = json.object(properties), required = json.array(required),
        additionalProperties = false }
end

-- Check arguments against the same schemas used to advertise the tools to the model.
--@param tool table Registered tool with a parameters schema and an optional check(args) for rules a schema cannot state.
--@param encoded string JSON arguments assembled from the complete stream.
--@return table|nil Decoded arguments with optional nulls removed, or nil for an invalid request.
--@return string|nil Actionable validation error for the model.
function M.arguments(tool, encoded)
    local args = json.decode(encoded ~= "" and encoded or "{}")
    if not json.is_object(args) then return nil, "Tool arguments must be a JSON object." end
    local parameters = tool.parameters
    for _, name in ipairs(parameters.required) do
        if json.value(args[name]) == nil then return nil, "Missing required argument: " .. name end
        if (name == "path" or name == "from" or name == "to") and args[name] == "" then
            return nil, name .. " must not be empty."
        end
    end
    for name, value in pairs(args) do
        local field = parameters.properties[name]
        if not field then return nil, "Unknown argument: " .. name end
        if value == json.null then
            args[name] = nil
        elseif field.type == "integer" then
            if type(value) ~= "number" or not math.tointeger(value) then return nil, name .. " must be an integer." end
        elseif type(value) ~= field.type then
            return nil, name .. " must be a " .. field.type .. "."
        elseif field.enum then
            local found = false
            for _, allowed in ipairs(field.enum) do
                if value == allowed then found = true end
            end
            if not found then return nil, name .. " must be one of: " .. table.concat(field.enum, ", ") end
        elseif name == "encoding" and field == encoding_field then
            local _, diagnostic = codec.name(value)
            if diagnostic then return nil, diagnostic end
        elseif field.type == "string" and value:find("\0", 1, true) then
            return nil, name .. " cannot contain NUL."
        end
    end
    if tool.check then
        local problem = tool.check(args)
        if problem then return nil, problem end
    end
    return args
end

-- Resolve a tool path argument against the workspace.
--@param context table Tool context with workspace.
--@param path string|nil Relative or absolute path; nil or empty means the workspace.
--@return string Canonical absolute path.
--@error Raises if the path contains a NUL that a Win32 string would truncate.
local function resolve(context, path)
    if type(path) ~= "string" or path == "" then return context.workspace end
    if path:find("\0", 1, true) then error("a Windows path cannot contain NUL", 2) end
    return util.canonical(util.join(context.workspace, path))
end

-- Show a path relative to the workspace when it lies inside it.
--@param context table Tool context with workspace.
--@param path string Canonical absolute path.
--@return string Relative path, "." for the workspace, or the absolute path.
local function display(context, path)
    if util.is_within(path, context.workspace) then
        local root = util.normalize(context.workspace)
        local start = #root + (root:sub(-1) == "\\" and 1 or 2)
        local relative = path:sub(start)
        return relative ~= "" and relative or "."
    end
    return path
end

-- Run a child process from a scheduled coroutine and collect its output.
--@param context table Tool context: set_canceller(fn) lets the agent stop the process.
--@param command_line string Full command line for CreateProcess.
--@param directory string Working directory.
--@param timeout_seconds integer Time limit after which the process tree is killed.
--@param source string|nil Private source to send via the worker's standard input.
--@return string Output text decoded to UTF-8, with a note in place of anything left out of a very long output.
--@return integer|nil Exit code, or nil when the process could not start.
--@return string|nil "timeout", "cancelled" or a start error.
--@effect Starts processes and yields until they exit.
local function run_process(context, command_line, directory, timeout_seconds, source)
    local id, err = native.proc_start(command_line, directory, source)
    if not id then return "", nil, err end
    local head, tail, chunks, omitted, timed_out = {}, {}, nil, nil, false
    chunks = head
    -- Keep the start and the end of the output, which the reader bounds, and wake the tool at exit.
    --@param event table Native proc event ("data", "omitted" or "exit").
    --@return nil No return value.
    sched.on("proc", id, function(event)
        if event.type == "data" then chunks[#chunks + 1] = event.data
        elseif event.type == "omitted" then omitted, chunks = event.number, tail
        elseif event.type == "exit" then
            sched.off("proc", id)
            sched.wake("proc:" .. id, event.number, event.data)
        end
    end)
    -- Kill the process tree when the time limit passes.
    --@param none No arguments.
    --@return nil No return value.
    local cancel_timer = sched.after(timeout_seconds * 1000, function()
        timed_out = true
        native.proc_kill(id)
    end)
    -- Let the agent's Stop button kill the process tree.
    --@param none No arguments.
    --@return nil No return value.
    context.set_canceller(function()
        native.proc_kill(id)
    end)
    local code, note = sched.wait("proc:" .. id)
    cancel_timer()
    context.set_canceller(nil)
    local text, mixed = table.concat(head), false
    if omitted then
        -- The cut can fall inside a character. Neither edge survives the later clipping to the result limit.
        text = codec.console((text:gsub("[\192-\247][\128-\191]*$", ""))) .. "\n[... " .. omitted ..
            " bytes of output omitted ...]\n" .. codec.console((table.concat(tail):gsub("^[\128-\191]+", "")))
    else text, mixed = codec.console(text) end
    text = util.lf(codec.plain(util.valid_utf8(text)))
    if mixed then
        text = text:gsub("\n*$", "\n") .. "[Some lines mix UTF-8 with the code page of the console: the program prints text in two encodings,"
            .. " often a UTF-8 script and its arguments. Both are readable here, but one of them is garbled in a console window.]"
    end
    if note == "cancelled-tree" then
        note = "cancelled"
        text = text .. "\n[No private job. Check for surviving processes and file changes before retrying.]"
        if context.on_notice then context.on_notice("process_tree_check") end
    end
    local reason = timed_out and "timeout" or (note == "cancelled" and "cancelled" or nil)
    return text, code, reason
end

-- Name a system program in the native folder. A 32-bit process that starts C:\Windows\System32\cmd.exe on 64-bit
-- Windows gets the 32-bit shell, which misses bcdedit, pnputil and other tools and sees the 32-bit registry.
--@param path string Absolute path of a program about to be started.
--@return string Path through Sysnative when Windows provides it, otherwise the same path.
--@effect Reads file attributes.
function M.system_path(path)
    local root = util.normalize(native.env_get("SystemRoot") or "C:\\Windows")
    local folder = root .. "\\System32\\"
    if path:sub(1, #folder):lower() ~= folder:lower() or not native.sys_info().wow64 then return path end
    local full = root .. "\\Sysnative\\" .. path:sub(#folder + 1)
    return native.fs_stat(full) and full or path
end

-- Configuration files and scripts that get a copy before their first change in a conversation.
local kept_types = {}
for kind in ("ini cfg conf config cnf xml json yaml yml toml properties reg inf env bat cmd ps1 psm1 psd1 vbs wsf js sh py pl lua sql hosts"):gmatch("%S+") do
    kept_types[kind] = true
end

-- Largest Git index searched for a file name.
local INDEX_BYTES = 32 * 1024 * 1024
--@metatable indexes Git indexes read during a multi-file change, by path.
--@field __mode string Fixed "v": the text is released at the next collection.
local indexes = setmetatable({}, { __mode = "v" })

-- Look a file up in the list of files a Git working tree tracks.
--@param index string Path of the index file.
--@param name string Path below the working tree, with forward slashes.
--@return boolean True when the file is tracked, or when the index cannot be searched.
--@effect Reads the index, or uses the copy read last.
local function tracked(index, name)
    local stat = fsx.stat(index)
    if not stat then return false end
    if stat.size > INDEX_BYTES then return true end
    local entry = indexes[index]
    if not entry or entry.size ~= stat.size or entry.mtime ~= stat.mtime then
        local bytes = native.fs_read(index)
        if not bytes then return true end
        entry = { size = stat.size, mtime = stat.mtime, text = bytes:lower(), packed = bytes:byte(8) == 4 }
        indexes[index] = entry
    end
    -- Version 4 shortens names against their predecessor, so they cannot be found by a plain search.
    if entry.packed then return true end
    name = name:lower()
    -- The search text is in lower case, so the length byte is compared in the same form.
    local length = string.pack(">I2", math.min(#name, 0xFFF)):lower()
    local from = 1
    while true do
        local first, last = entry.text:find(name .. "\0", from, true)
        if not first then return false end
        -- The name follows its length in the low 12 bits of the flags, with two more bytes in extended entries.
        for _, back in ipairs({ 2, 4 }) do
            local high, low = entry.text:byte(first - back, first - back + 1)
            if low and string.char(high & 0x0F, low) == length then return true end
        end
        from = last
    end
end

-- Tell whether version control can bring back the content of a file.
--@param path string Resolved file.
--@return boolean True for a file tracked by Git, and for any file in a Subversion or Mercurial working copy.
--@effect Reads file attributes in the parent folders and the Git index.
local function versioned(path)
    local folder = util.dirname(path)
    while true do
        for _, mark in ipairs({ ".svn", ".hg" }) do
            if native.fs_stat(util.join(folder, mark)) then return true end
        end
        local mark = util.join(folder, ".git")
        local stat = native.fs_stat(mark)
        if stat then
            if not stat.dir then
                -- A linked working tree or a submodule names its own directory in a small file.
                local target = (native.fs_read(mark, 4096) or ""):match("^gitdir: ([^\r\n]+)")
                if not target then return false end
                mark = util.canonical(util.join(folder, target))
            end
            return tracked(util.join(mark, "index"), (path:sub(#util.join(folder, "x")):gsub("\\", "/")))
        end
        local parent = util.dirname(folder)
        if parent == folder then return false end
        folder = parent
    end
end

-- Choose where the previous version of a file is kept, when the user's rules ask for it.
--@param context table Tool context with prompt_rules and the paths already copied in this conversation.
--@param path string Resolved file about to be changed.
--@return string|nil Unused path beside the file, or nil when no copy is needed.
--@effect Reads file attributes and the version control index of the folder.
local function copy_target(context, path)
    local rules, kept = context.prompt_rules, context.kept or {}
    if not rules or rules.backup_first == false or kept[path:lower()] then return end
    local name = util.basename(path):lower()
    local stat = kept_types[name:match("[^.]+$")] and fsx.stat(path)
    if not stat or stat.dir or stat.reparse or versioned(path) then return end
    local target = path .. ".bak"
    if not native.fs_stat(target) then return target end
    return path .. os.date(".%Y%m%d-%H%M%S.bak")
end

-- Prepare the copy made just before a file is replaced.
--@param context table Tool context.
--@param path string Resolved file about to be changed.
--@return function|nil Callback for documents.publish, or nil when no copy is needed.
--@return string|nil Path of the copy.
local function keeper(context, path)
    local target = copy_target(context, path)
    if not target then return end
    -- Write the original bytes beside the file.
    --@param bytes string Original content.
    --@return boolean|nil True on success.
    --@return string|nil Diagnostic on failure.
    --@effect Creates one file and remembers that this conversation has kept a copy.
    return function(bytes)
        local ok, err = native.fs_write(target, bytes, true)
        if not ok then return nil, "Cannot keep a copy as " .. target .. ": " .. tostring(err) .. ". The file was not changed." end
        if context.kept then context.kept[path:lower()] = target end
        return true
    end, target
end

-- Tell the model where the previous version of a changed file is.
--@param context table Tool context.
--@param path string Changed file.
--@param target string|nil Path returned by keeper.
--@return string Sentence to append, or an empty string when no copy was made.
--@effect Reads file attributes.
local function kept_note(context, path, target)
    return target and native.fs_stat(target) and " Previous version: " .. util.basename(target) .. "." or ""
end

M.list = {
    name = "list",
    kind = "read",
    description = "List a directory: names, sizes and modification dates. Directories end with \\. Use depth 2 or 3 to see nested folders (large trees are cut off).",
    parameters = schema({
        path = { type = "string", description = "Directory, relative to the workspace or absolute. Default: the workspace." },
        depth = { type = "integer", description = "How many levels to show, 1-3. Default 1." },
    }, {}),
    -- Report the directory a list call reads.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Canonical paths.
    paths = function(context, args)
        return { resolve(context, args.path) }
    end,
    -- Summarize a list call for people.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description.
    describe = function(context, args)
        return "list " .. display(context, resolve(context, args.path))
    end,
    -- List a directory tree up to the requested depth.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Listing text.
    --@return boolean True when the call failed.
    run = function(context, args)
        local root = resolve(context, args.path)
        local depth = math.max(1, math.min(3, math.tointeger(args.depth) or 1))
        local lines, count, tick = {}, 0, native.now_ms()
        -- Append one directory level, recursing while depth remains.
        --@param directory string Absolute directory.
        --@param prefix string Indentation for this level.
        --@param level integer Current depth, starting at 1.
        --@return boolean True after listing this level or reaching the entry limit; false on a listing error.
        --@return string|nil Error message on failure.
        local function walk(directory, prefix, level)
            local entries, err = native.fs_list(directory)
            if not entries then return false, err end
            table.sort(entries, fsx.by_name)
            for _, entry in ipairs(entries) do
                if coroutine.isyieldable() and ((native.now_ms() - tick) & 0xffffffff) >= 24 then
                    sched.tick()
                    tick = native.now_ms()
                end
                if context.cancelled and context.cancelled() then return false, "cancelled" end
                count = count + 1
                if count > 1500 then
                    lines[#lines + 1] = prefix .. "... (listing cut off)"
                    return true
                end
                local date = os.date("%Y-%m-%d %H:%M", entry.mtime)
                if entry.dir then
                    lines[#lines + 1] = string.format("%s%s\\    %s", prefix, entry.name, date)
                    if level < depth and not entry.reparse and not fsx.SKIP_DIRECTORIES[entry.name:lower()] then
                        local path = util.join(directory, entry.name)
                        if not context.data_dir or not util.is_within(path, context.data_dir) then
                            local ok, why = walk(path, prefix .. "  ", level + 1)
                            if not ok and why == "cancelled" then return false, why end
                            if not ok then lines[#lines + 1] = prefix .. "  [unreadable folder]" end
                            if count > 1500 then return true end
                        end
                    end
                else
                    lines[#lines + 1] = string.format("%s%s    %s    %s", prefix, entry.name, util.format_size(entry.size), date)
                end
            end
            return true
        end
        local ok, err = walk(root, "", 1)
        if not ok then return "Cannot list " .. root .. ": " .. tostring(err), true end
        if #lines == 0 then return root .. " is empty.", false end
        return root .. "\n" .. table.concat(lines, "\n"), false
    end,
}

M.read = {
    name = "read",
    kind = "read",
    description = "Read numbered lines of a text file in any common encoding. The first line of the result names the encoding and line ending. Continue with the offset given at the end. Lines are cut after 2000 bytes.",
    parameters = schema({
        encoding = encoding_field,
        path = { type = "string", description = "File, relative to the workspace or absolute." },
        offset = { type = "integer", description = "First line to return, 1-based. Default 1." },
        limit = { type = "integer", description = "Maximum number of lines. Default 400." },
    }, { "path" }),
    -- Report the file a read call reads.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Canonical paths.
    paths = function(context, args)
        return { resolve(context, args.path) }
    end,
    -- Summarize a read call for people.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description.
    describe = function(context, args)
        return "read " .. display(context, resolve(context, args.path))
    end,
    -- Read a named page of numbered lines, leaving space for other reads and the model reply.
    --@effect Reads the file in blocks and yields during long scans.
    --@param context table Tool context with an optional read_bytes share of the current request budget.
    --@param args table Call arguments.
    --@return string Source, numbered lines and pagination footer, or an error.
    --@return boolean True when the call failed.
    run = function(context, args)
        local path = resolve(context, args.path)
        local stat = fsx.stat(path)
        if not stat then return "File not found: " .. path, true end
        if stat.dir then return path .. " is a directory; use list.", true end
        local offset = math.max(1, math.tointeger(args.offset) or 1)
        local limit = math.max(1, math.min(2000, math.tointeger(args.limit) or M.READ_LINES))
        local budget = math.min(M.RESULT_LIMIT, context.read_bytes or M.RESULT_LIMIT)
        if budget < 256 then return "Not enough context to read a page. Compact before continuing.", true end
        local source = "File: " .. util.clip_middle(display(context, path), math.min(512, budget // 4)) .. "\n"
        local out, used = {}, #source + 24
        -- Keep whole previews and reserve enough room for the continuation footer.
        --@param number integer Source line number.
        --@param text string UTF-8 line preview.
        --@return boolean False if the next line belongs on a subsequent page.
        --@effect Adds an accepted preview to the output and charges its byte count.
        local function collect(number, text)
            local row = string.format("%6d  %s", number, text)
            if #out >= limit then return false end
            if used + #row + 1 > budget - 96 then
                if #out > 0 then return false end
                row = util.truncate(row, budget - used - 103) .. " [...]"
            end
            out[#out + 1] = row
            used = used + #row + 1
            return true
        end
        local last_tick = native.now_ms()
        -- Yield periodically when scanning far into a log.
        --@param none Uses the current tool context and last yield time.
        --@return boolean False when the user has stopped the operation.
        --@effect May suspend the scheduled tool until the next message loop iteration.
        local function checkpoint()
            if coroutine.isyieldable() and ((native.now_ms() - last_tick) & 0xffffffff) >= 30 then
                sched.tick()
                last_tick = native.now_ms()
            end
            return not context.cancelled()
        end
        local last, more, encoding, newline = fsx.read_lines(path, stat.size, offset, collect, checkpoint, args.encoding)
        if not last then return "Cannot read " .. path .. ": " .. util.valid_utf8(more), true end
        if #out == 0 then return string.format("%s has %d lines; offset %d is past the end.", path, last, offset), true end
        local footer = more and string.format("\n[lines %d-%d; continue with offset %d]", offset, last, last + 1)
            or string.format("\n[end of file, %d lines]", last)
        if encoding:find("^UTF") and table.concat(out, "\n"):find("\239\191\189", 1, true) then
            footer = footer .. "\n[The file itself contains U+FFFD characters. Usually a program read it in the wrong encoding and saved it"
                .. " again; the lost text must then come from a copy.]"
        end
        source = source:gsub("\n$", "  (" .. codec.label(encoding) .. (newline and ", " .. newline or "") .. ")\n")
        return source .. table.concat(out, "\n") .. footer, false
    end,
}

M.SEARCH_BYTES = 2 * 1024 * 1024
M.SEARCH_FILE_BYTES = 16 * 1024 * 1024
M.SEARCH_FILE_MS = 10000

-- Format one matching line around the match.
--@param line string Complete source line in UTF-8.
--@param found integer Byte position of the match.
--@return string Trimmed excerpt with ellipses for omitted parts.
local function excerpt_line(line, found)
    local first = found > 220 and (utf8.offset(line, 0, found - 80) or 1) or 1
    local excerpt, clipped = util.truncate(line:sub(first, first + 303), 300)
    local after = (clipped or first + #excerpt <= #line) and " …" or ""
    return (first > 1 and "… " or "") .. util.trim(excerpt) .. after
end

-- Find literal text in a whole document, so files without a match are never split into lines.
--@param text string LF text.
--@param needle string Lowercase literal text without a line break.
--@param report function Receives the line number, the line and the match position; returns false to stop.
--@return nil No return value.
local function find_text(text, needle, report)
    local folded, from, number, counted = text:lower(), 1, 1, 1
    while true do
        local found = folded:find(needle, from, true)
        if not found then return end
        local newline = text:find("\n", counted, true)
        local start = counted
        while newline and newline < found do
            number, start = number + 1, newline + 1
            newline = text:find("\n", start, true)
        end
        counted = start
        local stop = newline or #text + 1
        if report(number, text:sub(start, stop - 1), found - start + 1) == false or not newline then return end
        number, counted, from = number + 1, newline + 1, newline + 1
    end
end

M.search = {
    name = "search",
    kind = "read",
    description = "Search text files below a folder for a line of text, or find files with mode=name and a wildcard such as *.log. Any common encoding is recognized. The query is literal and ignores ASCII case unless regex is true. Files over 2 MiB are skipped and counted; give such a file as path to search up to 16 MiB of it.",
    parameters = schema({
        encoding = encoding_field,
        query = { type = "string", description = "Text, wildcard (name mode) or regular expression to look for." },
        path = { type = "string", description = "Folder or file to search. Default: the workspace." },
        mode = { type = "string", enum = json.array({ "content", "name" }), description = "content or name. Default content." },
        glob = { type = "string", description = "Only search files whose name matches this wildcard, e.g. *.c" },
        regex = { type = "boolean", description = "Treat query as a case-sensitive PCRE regular expression matched within one line, e.g. (?i)error|fail." },
    }, { "query" }),
    -- Report the folder a search call reads.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Canonical paths.
    paths = function(context, args)
        return { resolve(context, args.path) }
    end,
    -- Summarize a search call for people.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description.
    describe = function(context, args)
        return string.format("search %q in %s", tostring(args.query), display(context, resolve(context, args.path)))
    end,
    -- Walk the folder and collect matching names or lines.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Matches or a no-match note.
    --@return boolean True when the call failed.
    run = function(context, args)
        local root = resolve(context, args.path)
        local query = tostring(args.query or "")
        if query == "" then return "query is empty", true end
        local stat = fsx.stat(root)
        if not stat then return "Not found: " .. root, true end
        local name_mode = args.mode == "name"
        local filter = type(args.glob) == "string" and args.glob ~= "" and args.glob:lower() or nil
        local _, invalid = codec.name(args.encoding)
        if invalid then return invalid, true end
        local pattern
        if args.regex then
            local ok, compiled = pcall(native.script_regex, query, "v")
            if not ok then return "Invalid regular expression. " .. tostring(compiled):gsub("^.-regex: ", ""), true end
            pattern = compiled
        elseif not name_mode and query:find("[\r\n]") then
            return "query must be a single line. Matches never span lines.", true
        end
        local needle = query:lower()
        local results, skipped, slow, interrupted = {}, 0, 0, false
        local tick = native.now_ms()
        -- Yield on wall time, including during a long single file or a tree of empty directories.
        --@param none Uses the current tool cancellation callback and captured tick.
        --@return boolean False when the parent task stopped during enumeration or matching.
        --@effect Suspends only the owning coroutine and records cancellation for the final report.
        local function checkpoint()
            if coroutine.isyieldable() and ((native.now_ms() - tick) & 0xffffffff) >= 24 then
                sched.tick()
                tick = native.now_ms()
            end
            interrupted = context.cancelled and context.cancelled() or false
            return not interrupted
        end
        -- Match a regular expression in short slices, so a costly pattern leaves the window responsive.
        --@param text string One line or file name in UTF-8.
        --@param deadline integer Millisecond count after which the file is given up.
        --@return integer|nil Position of the match, or nil without one.
        --@return boolean|nil True when the time for this file is used up or the search was cancelled.
        --@error Raises when one position needs more backtracking than allowed.
        local function match(text, deadline)
            local at = 1
            while true do
                local first, second = pattern:scan(text, at, 15)
                if first then return first end
                if first == nil then return nil end
                at = second
                if not checkpoint() or ((native.now_ms() - deadline) & 0xffffffff) < 0x80000000 then return nil, true end
            end
        end
        -- Check one file against the search and stop after enough matches.
        --@param path string Absolute file path.
        --@param entry table Directory entry with name and size.
        --@return boolean False on cancellation or at the match limit, true to keep walking.
        --@error Raises for a pattern beyond the backtracking limit; the enclosing search returns the message.
        local function visit(path, entry)
            if not checkpoint() then return false end
            local name = entry.name:lower()
            if filter and not util.glob_match(name, filter) then return true end
            local deadline = native.now_ms() + M.SEARCH_FILE_MS
            -- Record one matching line.
            --@param number integer Line number.
            --@param line string Complete line.
            --@param found integer Byte position of the match.
            --@return boolean False once enough matches were collected.
            --@effect Appends to the shared result list.
            local function report(number, line, found)
                results[#results + 1] = string.format("%s:%d: %s", display(context, path), number, excerpt_line(line, found))
                return #results < 300
            end
            if name_mode then
                local hit
                if pattern then hit = match(entry.name, deadline) else hit = util.glob_match(name, needle) end
                if hit then
                    results[#results + 1] = string.format("%s    %s", display(context, path), util.format_size(entry.size))
                end
                return #results < 300
            end
            local limit = stat.dir and M.SEARCH_BYTES or M.SEARCH_FILE_BYTES
            local text, truncated, binary
            if entry.size <= limit then text, truncated, binary = fsx.read_text(path, limit, args.encoding) end
            if not text or binary or truncated then
                skipped = skipped + 1
            elseif not pattern then
                find_text(text, needle, report)
            else
                if not utf8.len(text) then text = util.valid_utf8(text) end
                -- Reading a large file takes a while. Serve the window before the search itself.
                if not checkpoint() then return false end
                local number, from = 0, 1
                while from <= #text + 1 do
                    local stop = text:find("\n", from, true) or #text + 1
                    local line = text:sub(from, stop - 1)
                    number, from = number + 1, stop + 1
                    if number % 512 == 0 and not checkpoint() then return false end
                    local found, expired = match(line, deadline)
                    if interrupted then return false end
                    if expired then slow = slow + 1 break end
                    if found and not report(number, line, found) then return false end
                end
            end
            return #results < 300
        end
        if not checkpoint() then return "Search cancelled.", true end
        local directories, omitted, ok, result = 0, {}, true, nil
        if stat.dir then
            ok, result, directories, omitted = pcall(fsx.walk, root, visit, checkpoint, context.data_dir)
        else
            ok, result = pcall(visit, root, { name = util.basename(root), size = stat.size })
        end
        if not ok then
            result = tostring(result):gsub("^.-regex: ", "")
            return "The regular expression needs too much backtracking (" .. result .. "). Use a simpler expression.", true
        end
        if interrupted then return "Search cancelled.", true end
        local text = #results > 0 and table.concat(results, "\n") or "No matches."
        if skipped > 0 or directories > 0 then
            text = text .. string.format("\n[partial search: skipped %d large, binary or unreadable files and %d unreadable directories]",
                skipped, directories)
        end
        if slow > 0 then
            text = text .. string.format("\n[partial search: gave up on %d files after %d s each; use a simpler expression]",
                slow, M.SEARCH_FILE_MS // 1000)
        end
        if next(omitted) then
            local reasons = {}
            for name, count in pairs(omitted) do reasons[#reasons + 1] = name .. "=" .. count end
            table.sort(reasons)
            text = text .. "\n[partial search: excluded " .. table.concat(reasons, ", ") ..
                ". Name an allowed subdirectory explicitly to search it.]"
        end
        if #results >= 300 then text = text .. "\n[stopped after 300 matches; narrow the search]" end
        return text, false
    end,
}

M.write = {
    name = "write",
    kind = "write",
    description = "Create or replace a text file, or add to its end with append=true. An existing file keeps its encoding and line endings. Use edit for small changes. Write a long file in parts of up to about 300 lines, the later ones with append=true.",
    parameters = schema({
        encoding = encoding_field,
        path = { type = "string", description = "File, relative to the workspace or absolute." },
        content = { type = "string", description = "Complete new file content, or the text to add." },
        append = { type = "boolean", description = "Add content to the end of the file instead of replacing it. Default false." },
    }, { "path", "content" }),
    -- Report the file a write call changes.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Canonical paths.
    paths = function(context, args)
        return { resolve(context, args.path) }
    end,
    -- Summarize a write call for people.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description including the full proposed file contents.
    describe = function(context, args)
        local content = tostring(args.content or "")
        local path = resolve(context, args.path)
        local verb = fsx.stat(path) and (args.append and "append to " or "overwrite ") or "create "
        local target = copy_target(context, path)
        return verb .. display(context, path) .. " (" .. util.format_size(#content) .. (args.encoding and ", " .. args.encoding or "") .. ")"
            .. (target and ", keeping " .. util.basename(target) or "") .. "\n\n" .. content
    end,
    -- Write the text with a checked encoding and the existing file's line-ending convention.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Confirmation or error.
    --@return boolean True when the call failed.
    --@effect Creates missing parent directories and atomically replaces the target file.
    run = function(context, args)
        local path = resolve(context, args.path)
        local fresh = not fsx.stat(path)
        local keep, target = keeper(context, path)
        local size, err, encoding, _, former = documents.publish(path, args, context.cancelled, keep)
        if not size then return "Cannot write " .. path .. ": " .. tostring(err), true end
        -- Later changes to a file made in this conversation need no copy of its first draft.
        if fresh and context.kept then context.kept[path:lower()] = true end
        return "Wrote " .. display(context, path) .. " (" .. util.format_size(size) .. ", " .. codec.label(encoding) .. ")."
            .. (former and " The file was " .. codec.label(former) .. " before; leave encoding out to keep the encoding of a file." or "")
            .. kept_note(context, path, target), false
    end,
}

-- Most files one call may change.
local EDIT_FILES = 500

-- Apply one replacement to every matching file below a folder.
--@param context table Tool context.
--@param args table Validated call arguments with old, new, glob and optional whole and encoding.
--@param root string Resolved folder.
--@return string Replacements per file and anything left out.
--@return boolean True when nothing was changed or a file failed.
--@effect Replaces files one at a time, keeping copies as the user's rules ask. Yields while searching.
local function edit_files(context, args, root)
    local filter = args.glob and args.glob ~= "" and args.glob:lower() or "*"
    local wanted, found, skipped, tick = util.lf(args.old), {}, 0, native.now_ms()
    -- Serve the window during a long search.
    --@param none Uses the captured tick.
    --@return boolean False once the user has stopped the task.
    --@effect Suspends the tool for one message loop iteration.
    local function checkpoint()
        if coroutine.isyieldable() and ((native.now_ms() - tick) & 0xffffffff) >= 24 then
            sched.tick()
            tick = native.now_ms()
        end
        return not (context.cancelled and context.cancelled())
    end
    -- Collect one file that contains the text.
    --@param path string Absolute file path.
    --@param entry table Directory entry.
    --@return boolean False on cancellation or once too many files match.
    --@effect Reads the file.
    local function visit(path, entry)
        if not checkpoint() then return false end
        if not util.glob_match(entry.name:lower(), filter) then return true end
        local text, truncated, binary
        if entry.size <= M.SEARCH_FILE_BYTES then
            text, truncated, binary = fsx.read_text(path, nil, args.encoding)
            -- One encoding seldom fits a whole folder. A file in another one must not pass for a file without the text.
            if args.encoding and not (text and text:find(wanted, 1, true)) then text, truncated, binary = fsx.read_text(path) end
        end
        if not text or truncated or binary then skipped = skipped + 1
        elseif text:find(wanted, 1, true) then found[#found + 1] = path end
        return #found <= EDIT_FILES
    end
    fsx.walk(root, visit, checkpoint, context.data_dir)
    if not checkpoint() then return "Edit cancelled. No file was changed.", true end
    if #found > EDIT_FILES then return "More than " .. EDIT_FILES .. " files match. Nothing was changed. Narrow path or glob.", true end
    if #found == 0 then
        return "No file matching " .. filter .. " contains the old text. Nothing was changed."
            .. (skipped > 0 and " Skipped " .. skipped .. " binary, unreadable or very large files." or ""), true
    end
    local lines, total, changed, failed, copies, inside = {}, 0, 0, 0, 0, {}
    for _, path in ipairs(found) do
        local keep, target = keeper(context, path)
        local size, count, _, words = documents.publish(path, { old = args.old, new = args.new, all = true, whole = args.whole,
            encoding = args.encoding }, context.cancelled, keep)
        if size then
            total, changed = total + count, changed + 1
            if target and native.fs_stat(target) then copies = copies + 1 end
            lines[#lines + 1] = display(context, path) .. ": " .. count
            for word, number in pairs(words or {}) do inside[word] = (inside[word] or 0) + number end
        elseif args.whole and tostring(count):find("only inside longer words", 1, true) then
            lines[#lines + 1] = display(context, path) .. ": unchanged, " .. count
        else
            failed = failed + 1
            lines[#lines + 1] = display(context, path) .. ": FAILED, " .. tostring(count)
        end
        if not checkpoint() then lines[#lines + 1] = "[stopped by the user; later files were not changed]" failed = failed + 1 break end
    end
    local text = string.format("%d replacement%s in %d file%s.\n", total, total == 1 and "" or "s", changed, changed == 1 and "" or "s")
        .. table.concat(lines, "\n")
    if next(inside) then
        text = text .. (args.whole and "\nLeft alone inside longer words: " or "\nAlso changed inside longer words, check that this was intended: ")
            .. documents.words(inside)
    end
    if skipped > 0 then text = text .. "\nSkipped " .. skipped .. " binary, unreadable or very large files." end
    if copies > 0 then text = text .. "\nPrevious versions of " .. copies .. " are kept beside them with the suffix .bak." end
    return text, failed > 0 or changed == 0
end

M.edit = {
    name = "edit",
    kind = "write",
    description = "Replace exact text in a file. old must match exactly once (include surrounding lines to make it unique) unless all is true. To make the same replacement in many files, give a folder as path and glob such as *.ini. Encoding and line endings are kept.",
    parameters = schema({
        encoding = encoding_field,
        path = { type = "string", description = "File, relative to the workspace or absolute; or a folder together with glob." },
        old = { type = "string", description = "Exact text to replace, without the line numbers shown by read." },
        new = { type = "string", description = "Replacement text." },
        all = { type = "boolean", description = "Replace every occurrence. Default false; always on with glob." },
        whole = { type = "boolean", description = "Skip matches inside a longer word, number or address, e.g. 10.0.0.1 in 10.0.0.15. Use it when replacing a value or name." },
        glob = { type = "string", description = "Wildcard for the files to change below the folder path, including subfolders." },
    }, { "path", "old", "new" }),
    -- Report the file or folder an edit call changes.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Canonical paths.
    paths = function(context, args)
        return { resolve(context, args.path) }
    end,
    -- Show the exact before and after text and indicate whether all matches will be replaced.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description.
    describe = function(context, args)
        local path = resolve(context, args.path)
        local verb = (args.all or args.glob) and "edit (replace all) " or "edit "
        local target = not args.glob and copy_target(context, path)
        local shown, old, new = display(context, path), tostring(args.old or ""), tostring(args.new or "")
        if args.glob then shown = shown == "." and args.glob or shown .. "\\" .. args.glob end
        -- The first line is all that a confirmation shows at once, so a short change belongs there.
        local short = #old <= 60 and #new <= 60 and not (old .. new):find("%c")
        return verb .. shown .. (args.whole and " (whole words)" or "")
            .. (short and ": " .. old .. " → " .. (new == "" and '""' or new) or "")
            .. (target and ", keeping " .. util.basename(target) or "")
            .. "\n\n--- before\n" .. old .. "\n+++ after\n" .. new
    end,
    -- Apply the replacement, matching LF text against CRLF files too.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Confirmation or error.
    --@return boolean True when the call failed.
    --@effect Replaces the file, or each matching file below a folder, only after a successful match.
    run = function(context, args)
        local path = resolve(context, args.path)
        local stat = fsx.stat(path)
        if stat and stat.dir then
            if not args.glob then return "path is a folder. Add glob, such as *.ini, to change every matching file below it.", true end
            if args.old == "" then return "old must not be empty", true end
            return edit_files(context, args, path)
        elseif args.glob and not (stat and util.glob_match(util.basename(path):lower(), args.glob:lower())) then
            -- A glob that also covers the one named file changes nothing about the request.
            return stat and "glob needs a folder as path. Leave glob out to edit one file." or "Folder not found: " .. path, true
        end
        local keep, target = keeper(context, path)
        local size, count, _, inside = documents.publish(path, args, context.cancelled, keep)
        if not size then return "Cannot edit " .. display(context, path) .. ": " .. tostring(count), true end
        local note = ""
        if inside and next(inside) and (args.all or args.whole) then
            note = (args.whole and " Left alone inside longer words: " or " Some were inside longer words, check that this was intended: ")
                .. documents.words(inside) .. "."
        end
        return string.format("Edited %s (%d replacement%s).", display(context, path), count,
            count == 1 and "" or "s") .. note .. kept_note(context, path, target), false
    end,
}

M.rename = {
    name = "rename",
    kind = "write",
    description = "Move or rename a file or folder. Fails when the target exists.",
    parameters = schema({
        from = { type = "string", description = "Existing path." },
        to = { type = "string", description = "New path." },
    }, { "from", "to" }),
    -- Report both paths a rename call changes.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Canonical paths.
    paths = function(context, args)
        return { resolve(context, args.from), resolve(context, args.to) }
    end,
    -- Summarize a rename call for people.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description.
    describe = function(context, args)
        return "rename " .. display(context, resolve(context, args.from)) .. " -> " .. display(context, resolve(context, args.to))
    end,
    -- Move the file or folder.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Confirmation or error.
    --@return boolean True when the call failed.
    --@effect Creates missing destination directories and moves the source.
    run = function(context, args)
        local from, to = resolve(context, args.from), resolve(context, args.to)
        if fsx.stat(to) then return "Target already exists: " .. to, true end
        local made, why = fsx.mkdirs(util.dirname(to))
        if not made then return "Cannot create the destination directory: " .. tostring(why), true end
        local ok, err = native.fs_rename(from, to)
        if not ok then return "Cannot rename: " .. tostring(err), true end
        return "Renamed " .. display(context, from) .. " to " .. display(context, to) .. ".", false
    end,
}

M.delete = {
    name = "delete",
    kind = "write",
    description = "Delete a file or an empty folder.",
    parameters = schema({
        path = { type = "string", description = "File or empty folder to delete." },
    }, { "path" }),
    -- Report the path a delete call removes.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Canonical paths.
    paths = function(context, args)
        return { resolve(context, args.path) }
    end,
    -- Summarize a delete call for people.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description.
    describe = function(context, args)
        return "delete " .. display(context, resolve(context, args.path))
    end,
    -- Remove the file or empty folder.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Confirmation or error.
    --@return boolean True when the call failed.
    --@effect Removes the named file or empty directory.
    run = function(context, args)
        local path = resolve(context, args.path)
        if util.normalize(path):lower() == util.normalize(context.workspace):lower() then
            return "Refusing to delete the workspace itself.", true
        end
        local ok, err = native.fs_remove(path)
        if not ok then return "Cannot delete " .. path .. ": " .. tostring(err), true end
        return "Deleted " .. display(context, path) .. ".", false
    end,
}

-- Resolve only absolute PATH entries. Do not search the workspace for a missing shell.
--@param name string PowerShell executable basename without extension.
--@return string|nil Absolute executable path when installed.
--@effect Queries environment and ordinary file metadata, without launching a probe.
local function locate(name)
    local paths = native.env_get("PATH") or ""
    if name == "powershell" then
        local system = native.env_get("SystemRoot") or "C:\\Windows"
        paths = system .. "\\System32\\WindowsPowerShell\\v1.0;" .. paths
    end
    for entry in paths:gmatch("[^;]+") do
        local path = util.trim(entry):gsub('^"(.*)"$', "%1")
        if path:match("^%a:[\\/]") and not path:find('"', 1, true) then
            local full = util.join(path, name .. ".exe")
            local info = native.fs_stat(full)
            if info and not info.dir then return full end
        end
    end
end

-- Discover PowerShell providers in preference order once per turn.
--@param enabled boolean|nil False to keep only the regular command tool.
--@return table Absolute executable paths keyed by available tool names.
--@effect Reads PATH and the standard Windows PowerShell directory.
function M.shells(enabled)
    if enabled == false then return {} end
    return { pwsh = locate("pwsh"), powershell = locate("powershell") }
end

-- Quote one UTF-16 Windows command argument without exposing it to a second command interpreter.
--@param text string Source command.
--@return string Quoted argument retaining embedded quotes and trailing backslashes.
local function quote_script(text)
    text = text:gsub('(\\*)"', '%1%1\\"'):gsub('(\\+)$', '%1%1')
    return '"' .. text .. '"'
end

M.exec = {
    name = "exec",
    kind = "exec",
    description = "Run one command line and return its output and exit code. cmd.exe already runs it: write the command itself, never cmd /c \"...\" around it, and quote every path with spaces. Join commands with && or &; line breaks are rejected. No console window and no input, so nothing interactive. Default time limit 120 seconds (max 1800).",
    parameters = schema({
        command = { type = "string", description = "Command line, as typed at a cmd.exe prompt, e.g. backup.cmd \"src files\" backup" },
        cwd = { type = "string", description = "Working directory. Default: the workspace." },
        timeout = { type = "integer", description = "Time limit in seconds." },
    }, { "command" }),
    -- Reject text that cmd.exe would silently cut at its first line while still reporting success.
    --@param args table Validated call arguments, whose outer line breaks are removed.
    --@return string|nil Explanation for the model, or nil for a single line.
    check = function(args)
        args.command = args.command:gsub("^[\r\n]+", ""):gsub("%s+$", "")
        if args.command:find("[\r\n]") then
            return "cmd.exe runs only the first line of a command. Nothing was run. Join the commands with && or &, or use the lua tool for a script."
        end
    end,
    -- Report the working directory of a command.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Canonical paths.
    paths = function(context, args)
        return { resolve(context, args.cwd) }
    end,
    -- Summarize a command for people.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description.
    describe = function(context, args)
        local cwd = resolve(context, args.cwd)
        return tostring(args.command or "") .. "\n\n(in " .. cwd .. ")"
    end,
    -- Run the command through cmd.exe and report output and exit code.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Output and exit status.
    --@return boolean True when the command failed.
    --@effect Starts a child in the selected directory and waits for exit, cancellation or timeout.
    run = function(context, args)
        local command = tostring(args.command or "")
        if command:match("^%s*$") then return "command is empty", true end
        local cwd = resolve(context, args.cwd)
        local timeout = math.max(1, math.min(1800, math.tointeger(args.timeout) or 120))
        local shell = native.env_get("ComSpec") or "cmd.exe"
        local line = '"' .. M.system_path(shell) .. '" /d /s /c "' .. command .. '"'
        if context.shell then
            line = '"' .. M.system_path(context.shell) .. '" -NoProfile -NonInteractive -Command ' .. quote_script(command)
        end
        local output, code, reason = run_process(context, line, cwd, timeout)
        if not code then return "Cannot start the command: " .. tostring(reason), true end
        output = util.clip_middle(output, M.RESULT_LIMIT)
        local status
        if reason == "timeout" then status = "[stopped after " .. timeout .. " s time limit]"
        elseif reason == "cancelled" then status = "[stopped by the user]"
        else status = "[exit code " .. code .. "]" end
        if output == "" then output = "(no output)" end
        return output .. "\n" .. status, code ~= 0 or reason ~= nil
    end,
}

-- Build the PowerShell variants of exec, sharing its timeout, output and cancellation rules.
--@param name string Discovered shell name.
--@return table Tool requiring the Shell capability.
local function shell_tool(name)
    return {
        name = name, kind = "exec", paths = M.exec.paths, describe = M.exec.describe,
        description = (name == "pwsh" and "Run PowerShell 7" or "Run Windows PowerShell") .. " source code and return its output"
            .. " and exit code. To change text in files use edit instead: one call covers a whole folder and keeps each file's"
            .. " encoding and line endings.",
        parameters = schema({ command = { type = "string", description = "PowerShell source code." },
            cwd = M.exec.parameters.properties.cwd, timeout = M.exec.parameters.properties.timeout }, { "command" }),
        -- Execute the approved script using the exact path advertised for this turn.
        --@param context table Current workspace and discovered shell paths.
        --@param args table Validated command, working directory and optional timeout.
        --@return string Output and status or an availability error.
        --@return boolean True for a failed command.
        --@effect Starts one bounded, noninteractive process.
        run = function(context, args)
            local shell = context.shells and context.shells[name]
            if not shell then return name .. " is unavailable", true end
            local run = {}
            for key, value in pairs(context) do run[key] = value end
            run.shell = shell
            return M.exec.run(run, args)
        end,
    }
end

M.pwsh, M.powershell = shell_tool("pwsh"), shell_tool("powershell")

-- Bind a native file operation to the workspace of an approved Lua call.
--@param context table Tool context with the selected workspace.
--@param operation function One of fs_read, fs_write, fs_list or fs_stat.
--@return function File operation accepting a relative or absolute UTF-8 path.
local function workspace_fs(context, operation)
    -- Forward the resolved path, all remaining arguments and the native results.
    --@param path string File or directory path.
    --@param ... any Optional read limit or required write content, depending on the operation.
    --@return string|table|boolean|nil Bytes, directory entries, attributes or write success.
    --@return boolean|string|nil Truncation flag for reads, or a message on failure.
    --@effect Accesses the requested file or directory and replaces its contents for fs.write.
    --@error Raises on invalid arguments.
    return function(path, ...)
        assert(type(path) == "string" and path ~= "", "expected a nonempty file path")
        return operation(resolve(context, path), ...)
    end
end

-- Run the editor or an approved model script in a second copy of this executable.
--@param context table Verified working directory, cancellation hook, timeout and instruction budget.
--@param source string UTF-8 Lua source. Never placed on disk or in command arguments.
--@param timeout integer|nil Seconds asked for by the call, instead of the setting.
--@return string Standard output or an error diagnostic.
--@return boolean True on failure, cancellation or timeout.
--@effect Starts a separate Lua process and waits through the scheduler. File I/O uses the selected workspace.
function M.script(context, source, timeout)
    local budget = math.min(1000, math.max(1, math.tointeger(context.lua_budget) or 200))
    local timeout = math.min(1800, math.max(1, math.tointeger(timeout) or math.tointeger(context.lua_timeout) or 30))
    local command = '"' .. assert(native.fs_exe_path()) .. '" --lua-stdio ' .. budget ..
        (context.lua_libraries == false and " standard" or " extended")
    local text, code, reason = run_process(context, command, context.workspace, timeout, source)
    if reason == "timeout" then return text .. "\n[stopped after " .. timeout .. " s time limit]", true end
    if reason then return text .. "\n[" .. reason .. "]", true end
    return text, code ~= 0
end

-- Collect the usage notes of what a failed script used, so the next attempt need not guess.
--@param code string Lua source.
--@param problem string|nil Error message of the script.
--@return string Notes for at most three entries, each on its own line, or an empty string.
function M.reference(code, problem)
    local manual, seen, notes = require("yaca.agent.scriptlib.manual"), {}, ""
    if problem and problem:find("assign to const variable", 1, true) then
        notes = "\n[hint] Loop variables are read-only in Lua 5.5. Copy the value into a local first."
    elseif problem and problem:find("invalid escape sequence", 1, true) then
        notes = "\n[hint] In a quoted Lua string a backslash is written \\\\, or use [[...]]. Lua patterns use % and not a backslash."
    end
    -- Add one entry unless it is unknown, repeated or beyond the limit.
    --@param name string Module name or "fs".
    --@return nil No return value.
    --@effect Extends the notes.
    local function add(name)
        if not manual[name] or seen[name] or #notes > 2000 then return end
        seen[name], notes = true, notes .. "\n[usage] " .. name .. ": " .. manual[name]
    end
    if code:find("fs%s*%.%s*%a") then add("fs") end
    for name in code:gmatch("require%s*%(?%s*[\"']([%w_]+)[\"']") do add(name) end
    return notes
end

M.lua = {
    name = "lua",
    kind = "lua",
    description = "Run one Lua 5.5 script for counting, parsing, log statistics, comparing files and structured data. Print a compact result. fs.read(path[, limit]) returns bytes, fs.write(path, bytes), fs.list(path) returns entries {name, size, mtime, dir}, fs.stat(path); paths are relative to the workspace or absolute. When extension libraries are enabled, require(name) loads bundled modules and help(name) prints how one is used: sqlite (query or change SQLite databases; read-only unless opened with \"rw\"), regex (PCRE2), lpeg and re (PEG parsing), csv, json, xml, yaml, toml, ini, date (parse timestamps, differences), diff (unified diffs, apply patches), glob (recursive file search), archive (read zip, rar, tar, cab, iso, gz; write zip), pe (EXE and DLL imports, exports, versions), win (read-only registry, processes, services, event logs, drives), http (web pages and downloads that resume, with its own TLS 1.3), net (DNS lookup, TCP port check), fmt (text tables, sizes), dump (readable nested tables), text (encodings, line endings), hash (md5, sha1, sha256, file digests), zlib (gzip), url, version, uuid, path and base64.",
    parameters = schema({
        code = { type = "string", description = "Lua source code." },
        timeout = { type = "integer", description = "Seconds before the script is stopped, up to 1800. Raise it for downloads and large files." },
    }, { "code" }),
    -- Report the workspace as the folder Lua code may touch.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Canonical paths.
    paths = function(context, args)
        return { context.workspace }
    end,
    -- Show the code for approval.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description.
    describe = function(context, args)
        return tostring(args.code or "")
    end,
    -- Run the code in a fresh environment with an instruction budget.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Printed output and return values, or the error.
    --@return boolean True when the code failed.
    --@effect Runs the approved code with file and process access under the current account.
    run = function(context, args)
        if context.isolated_lua then return M.script(context, args.code, args.timeout) end
        local output, written = {}, false
        local environment = {}
        for _, name in ipairs({ "assert", "error", "ipairs", "next", "pairs", "pcall", "select", "tonumber",
            "tostring", "type", "xpcall", "rawequal", "rawget", "rawset", "rawlen", "setmetatable", "getmetatable" }) do
            environment[name] = _G[name]
        end
        environment.string, environment.table, environment.math = string, table, math
        environment.utf8 = utf8
        -- Resolve a name given to io or os like the fs helpers do.
        --@param path string Relative or absolute UTF-8 path.
        --@return string Canonical absolute path.
        environment.io, environment.os = require("yaca.agent.scriptlib.stdio").new(function(path)
            return resolve(context, path)
        end)
        environment.workspace = context.workspace
        environment._VERSION = _VERSION
        environment.fs = {
            read = workspace_fs(context, native.fs_read),
            -- Replace a file like the write tool does, keeping its permissions and attributes.
            --@param path string Resolved path.
            --@param bytes string New content.
            --@param exclusive boolean|nil True to require an unused name.
            --@return boolean|nil True on success.
            --@return string|nil Diagnostic on failure.
            --@effect Creates or replaces the file.
            write = workspace_fs(context, function(path, bytes, exclusive)
                return native.fs_write(path, bytes, exclusive, nil, nil, true)
            end),
            list = workspace_fs(context, native.fs_list),
            stat = workspace_fs(context, native.fs_stat),
        }
        -- Capture print output instead of writing to the (absent) console.
        --@param ... any Values to print.
        --@return nil No return value.
        --@effect Extends the result, or passes the line to the worker's on_print.
        environment.print = function(...)
            local parts = {}
            for index = 1, select("#", ...) do parts[index] = tostring((select(index, ...))) end
            local line = table.concat(parts, "\t")
            -- A script worker writes at once, so that a script stopped by its time limit still shows how far it came.
            if context.on_print then context.on_print(line) written = true else output[#output + 1] = line end
        end
        -- Print how a helper table or bundled module is used.
        --@param name string|nil Module name, or "fs". Without a name the available names are printed.
        --@return nil No return value.
        environment.help = function(name)
            local manual = require("yaca.agent.scriptlib.manual")
            if manual[name] then environment.print(name .. ": " .. manual[name]) return end
            local names = {}
            for key in pairs(manual) do names[#names + 1] = key end
            table.sort(names)
            environment.print("help(name) explains one of: " .. table.concat(names, ", "))
        end
        if context.lua_libraries ~= false then
            -- Resolve library paths exactly like the fs helpers. Only bundled modules load; no search path is used.
            --@param path string Relative or absolute UTF-8 path.
            --@return string Canonical absolute path.
            --@error Raises on an empty path or one containing NUL.
            environment.require = scriptlib.loader(function(path)
                assert(type(path) == "string" and path ~= "", "expected a nonempty file path")
                return resolve(context, path)
            end, environment.print)
        end
        local millions = math.min(1000, math.max(1, math.tointeger(context.lua_budget) or 200))
        local exhausted = false
        local budget_message = "stopped: the code used its instruction budget (" .. millions .. " million steps)"
        -- Prevent user scripts from catching and ignoring instruction-budget exhaustion via pcall.
        --@param fn function Protected target function.
        --@param ... any Arguments forwarded to fn.
        --@return boolean True when fn succeeded and the instruction budget remains available.
        --@return ... any Return values or error object.
        --@error Re-raises budget exhaustion immediately if the hook already tripped.
        environment.pcall = function(fn, ...)
            local res = table.pack(pcall(fn, ...))
            if exhausted then error(budget_message, 0) end
            return table.unpack(res, 1, res.n)
        end
        -- Prevent user scripts from catching and ignoring instruction-budget exhaustion via xpcall.
        --@param fn function Protected target function.
        --@param msgh function Error handler function.
        --@param ... any Arguments forwarded to fn.
        --@return boolean True when fn succeeded and the instruction budget remains available.
        --@return ... any Return values or handled error object.
        --@error Re-raises budget exhaustion immediately if the hook already tripped.
        environment.xpcall = function(fn, msgh, ...)
            local res = table.pack(xpcall(fn, msgh, ...))
            if exhausted then error(budget_message, 0) end
            return table.unpack(res, 1, res.n)
        end
        local chunk, err = load(tostring(args.code or ""), "=lua", "t", environment)
        if not chunk then return "Syntax error: " .. tostring(err) .. M.reference("", tostring(err)), true end
        local thread = coroutine.create(chunk)
        local abort_hook
        -- Abort code that runs too long and keep firing on every step so pcall cannot escape it.
        --@param none No arguments.
        --@return nil Does not return normally once the budget is spent.
        --@error Raises inside the approved Lua coroutine to stop it when the instruction budget expires.
        abort_hook = function()
            exhausted = true
            debug.sethook(thread, abort_hook, "crl", 1)
            error(budget_message, 0)
        end
        debug.sethook(thread, abort_hook, "", millions * 1000000)
        local results = table.pack(coroutine.resume(thread))
        local text = table.concat(output, "\n")
        if not results[1] then
            return util.clip_middle(text .. (text ~= "" and "\n" or "") .. "Error: " .. tostring(results[2])
                .. M.reference(tostring(args.code or ""), tostring(results[2])), M.RESULT_LIMIT), true
        end
        if results.n > 1 then
            local values = {}
            for index = 2, results.n do values[#values + 1] = tostring(results[index]) end
            text = text .. (text ~= "" and "\n" or "") .. "=> " .. table.concat(values, ", ")
        end
        return util.clip_middle(text == "" and not written and "(no output)" or text, M.RESULT_LIMIT), false
    end,
}

M.yaca = {
    name = "yaca", kind = "read",
    description = "Inspect or control Yaca using only the actions offered for this conversation.",
    parameters = schema({ action = { type = "string" }, value = { type = "string" } }, { "action" }),
    -- Application actions do not accept paths.
    --@param context table Current tab.
    --@param args table Validated action.
    --@return table Empty file target list.
    paths = function(context, args) return {} end,
    -- Present the exact operation in the conversation's approval strip.
    --@param context table Current tab.
    --@param args table Whitelisted operation.
    --@return string Concise action and value.
    describe = function(context, args) return "yaca " .. args.action .. " " .. (args.value or "") end,
    -- Invoke the originating UI controller, which checks live permissions again.
    --@param context table Current chat and optional control callback.
    --@param args table Validated action and optional value.
    --@return string Operation result or diagnostic.
    --@return boolean True on rejection or failure.
    --@effect May navigate within Yaca or change one of the exposed display properties.
    run = function(context, args)
        if not context.control then return "Application control unavailable.", true end
        return context.control(args.action, args.value)
    end,
}

M.ORDER = { "list", "read", "search", "write", "edit", "rename", "delete", "pwsh", "powershell", "exec", "lua", "yaca" }

-- Return the tool definitions sent to the model.
--@param mode string|boolean Permission key or compatibility flag for the read-only profile.
--@param user table|nil User-defined rules.
--@param shells table|nil Executables discovered for this turn.
--@param settings table|nil Live application access, Lua availability and shell priority preferences.
--@return table Array of {name, description, parameters}.
function M.definitions(mode, user, shells, settings)
    local matrix = permission.matrix(type(mode) == "string" and mode or mode and "readonly" or "standard", user)
    local result = {}
    local order = settings and settings.shell_order
    local next_shell = 0
    for _, name in ipairs(M.ORDER) do
        local name = name
        if order and (name == "exec" or name == "pwsh" or name == "powershell") then
            next_shell = next_shell + 1
            name = order[next_shell] == "cmd" and "exec" or order[next_shell]
        end
        local tool = M[name]
        local available = (name ~= "pwsh" and name ~= "powershell") or (shells and shells[name])
        if name == "lua" and settings and settings.lua_enabled == false then available = false end
        if name == "yaca" then
            local actions = control.actions(settings)
            if #actions > 0 then
                result[#result + 1] = { name = name, description = control.help(settings),
                    parameters = schema({ action = { type = "string", enum = json.array(actions) },
                        value = { type = "string" } }, { "action" }) }
            end
        elseif available and permission.rule(matrix, tool.kind, name) ~= "deny" then
            result[#result + 1] = { name = tool.name, description = tool.description, parameters = tool.parameters }
        end
    end
    -- The registry is shared. Keep every constraint, dropping only descriptive material on small connections.
    if settings and settings.context_window and settings.context_window <= M.CONCISE_WINDOW then
        for _, definition in ipairs(result) do
            local parameters = definition.parameters
            local fields = {}
            for key, field in pairs(parameters.properties) do
                local copy = {}
                for name, value in pairs(field) do
                    if name ~= "description" then copy[name] = value end
                end
                fields[key] = copy
            end
            definition.parameters = schema(fields, parameters.required)
            if definition.name == "lua" then
                definition.description = "Run one bounded Lua script in the workspace. Print the result."
            elseif definition.name == "yaca" then
                definition.description = M.yaca.description
            end
        end
    end
    return result
end

-- Look up a tool by name.
--@param name string Tool name from the model.
--@return table|nil Tool, or nil when unknown.
function M.get(name)
    for _, known in ipairs(M.ORDER) do
        if known == name then return M[name] end
    end
    return nil
end

return M
