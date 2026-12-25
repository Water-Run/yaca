--[[
Author: WaterRun
Date: 2026-12-25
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
local encoding_field = { type = "string", description = "Optional file encoding for unsigned input. Auto, UTF-8, UTF-8 BOM, UTF-16 LE, UTF-16 BE, ANSI, GBK or Big5. Signed files retain their format." }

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

-- Decode console output. Tools on one machine may answer in UTF-8, the OEM code page or UTF-16.
--@param bytes string Raw bytes from the merged output pipe.
--@return string UTF-8 text without NUL characters.
local function console_text(bytes)
    if bytes:sub(1, 2) == "\255\254" then bytes = bytes:sub(3) end
    if bytes:find("^[\t\r\n -~]%z") and #bytes % 2 == 0 and #bytes <= 8388608 then
        -- sfc and wsl write UTF-16 LE even to a pipe.
        local wide = native.text_utf16(bytes, false, false)
        if wide then return wide end
    end
    if bytes:find("\0", 1, true) then bytes = bytes:gsub("%z", "") end
    if utf8.len(bytes) then return bytes end
    -- A single legacy line must not turn the UTF-8 around it into garbage, so decide line by line. Two-byte
    -- UTF-8 is too weak a sign against a double-byte code page: require one longer sequence.
    --@param line string One line with bytes above ASCII.
    --@return string|nil Decoded line, or nil to keep the bytes.
    return (bytes:gsub("[^\n]*[\128-\255][^\n]*", function(line)
        if utf8.len(line) and line:find("[\224-\244]") then return nil end
        return native.text_decode(line, "oem")
    end))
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
    local text = table.concat(head)
    if omitted then
        -- The cut can fall inside a character. Neither edge survives the later clipping to the result limit.
        text = console_text((text:gsub("[\192-\247][\128-\191]*$", ""))) .. "\n[... " .. omitted ..
            " bytes of output omitted ...]\n" .. console_text((table.concat(tail):gsub("^[\128-\191]+", "")))
    else text = console_text(text) end
    text = util.lf(util.valid_utf8(text))
    if note == "cancelled-tree" then
        note = "cancelled"
        text = text .. "\n[No private job. Check for surviving processes and file changes before retrying.]"
        if context.on_notice then context.on_notice("process_tree_check") end
    end
    local reason = timed_out and "timeout" or (note == "cancelled" and "cancelled" or nil)
    return text, code, reason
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
    description = "Read numbered lines of a text file. Follow the suggested offset to continue. Long lines show the first 2000 bytes.",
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
        local out, used = {}, #source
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
        local last, more = fsx.read_lines(path, stat.size, offset, collect, checkpoint, args.encoding)
        if not last then return "Cannot read " .. path .. ": " .. util.valid_utf8(more), true end
        if #out == 0 then return string.format("%s has %d lines; offset %d is past the end.", path, last, offset), true end
        local footer = more and string.format("\n[lines %d-%d; continue with offset %d]", offset, last, last + 1)
            or string.format("\n[end of file, %d lines]", last)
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
    description = "Search the contents of text files up to 2 MiB, or find names with mode=name and a wildcard such as *.log. path may also be one file up to 16 MiB. The query is literal and ignores ASCII case unless regex is true. Check skipped counts before relying on a negative result.",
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
    description = "Create or replace a text file, preserving its encoding and line-ending style. Use edit for small changes.",
    parameters = schema({
        encoding = encoding_field,
        path = { type = "string", description = "File, relative to the workspace or absolute." },
        content = { type = "string", description = "Complete new file content." },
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
        local verb = fsx.stat(path) and "overwrite " or "create "
        return verb .. display(context, path) .. " (" .. util.format_size(#content) .. ")\n\n" .. content
    end,
    -- Write the text with a checked encoding and the existing file's line-ending convention.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Confirmation or error.
    --@return boolean True when the call failed.
    --@effect Creates missing parent directories and atomically replaces the target file.
    run = function(context, args)
        local path = resolve(context, args.path)
        local size, err = documents.publish(path, args, context.cancelled)
        if not size then return "Cannot write " .. path .. ": " .. tostring(err), true end
        return "Wrote " .. display(context, path) .. " (" .. util.format_size(size) .. ").", false
    end,
}

M.edit = {
    name = "edit",
    kind = "write",
    description = "Replace exact text in a file. old must match the file exactly once (include surrounding lines to make it unique) unless all is true.",
    parameters = schema({
        encoding = encoding_field,
        path = { type = "string", description = "File, relative to the workspace or absolute." },
        old = { type = "string", description = "Exact text to replace." },
        new = { type = "string", description = "Replacement text." },
        all = { type = "boolean", description = "Replace every occurrence. Default false." },
    }, { "path", "old", "new" }),
    -- Report the file an edit call changes.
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
        local verb = args.all and "edit (replace all) " or "edit "
        return verb .. display(context, resolve(context, args.path))
            .. "\n\n--- before\n" .. tostring(args.old or "") .. "\n+++ after\n" .. tostring(args.new or "")
    end,
    -- Apply the replacement, matching LF text against CRLF files too.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Confirmation or error.
    --@return boolean True when the call failed.
    --@effect Replaces the file only after a successful match.
    run = function(context, args)
        local path = resolve(context, args.path)
        local size, count = documents.publish(path, args, context.cancelled)
        if not size then return "Cannot edit " .. display(context, path) .. ": " .. tostring(count), true end
        return string.format("Edited %s (%d replacement%s).", display(context, path), count,
            count == 1 and "" or "s"), false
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
    description = "Run one command line with cmd.exe and return its output and exit code. Join several commands with && or &; line breaks are rejected. No console window and no input; do not start interactive programs. Default time limit 120 seconds (max 1800).",
    parameters = schema({
        command = { type = "string", description = "Command line, as typed at a cmd.exe prompt. Use powershell.exe or pwsh.exe explicitly only when installed." },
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
        local line = '"' .. shell .. '" /d /s /c "' .. command .. '"'
        if context.shell then
            line = '"' .. context.shell .. '" -NoProfile -NonInteractive -Command ' .. quote_script(command)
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
        description = "Run noninteractive " .. name .. ".exe with no profile. Use syntax supported by the installed version.",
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
--@return string Standard output or an error diagnostic.
--@return boolean True on failure, cancellation or timeout.
--@effect Starts a separate Lua process and waits through the scheduler. File I/O uses the selected workspace.
function M.script(context, source)
    local budget = math.min(1000, math.max(1, math.tointeger(context.lua_budget) or 200))
    local timeout = math.min(1800, math.max(1, math.tointeger(context.lua_timeout) or 30))
    local command = '"' .. assert(native.fs_exe_path()) .. '" --lua-stdio ' .. budget ..
        (context.lua_libraries == false and " standard" or " extended")
    local text, code, reason = run_process(context, command, context.workspace, timeout, source)
    if reason then return text .. "\n[" .. reason .. "]", true end
    return text, code ~= 0
end

M.lua = {
    name = "lua",
    kind = "lua",
    description = "Use for local computation, counts, log analysis, parsing and multi-file comparisons. Run one bounded Lua 5.5 script and print a compact result. fs.read, fs.write, fs.list and fs.stat accept UTF-8 paths relative to the workspace or absolute paths. For standard io and os calls, use the absolute workspace path in the workspace variable. When extension libraries are enabled, require(name) loads only bundled modules: sqlite (query or change SQLite databases; read-only unless opened with \"rw\"), regex (PCRE2), lpeg and re (PEG parsing), csv, json, xml, yaml, toml, ini, date (parse timestamps, differences), diff (unified diffs, apply patches), glob (recursive file search), archive (read zip, rar, tar, cab, iso, gz; write zip), pe (EXE and DLL imports, exports, versions), win (read-only registry, processes, services, event logs, drives), net (DNS lookup, TCP port check), fmt (text tables, sizes), dump (readable nested tables), text (encodings, line endings), hash (md5, sha1, sha256, file digests), zlib (gzip), url, version, uuid, path and base64.",
    parameters = schema({
        code = { type = "string", description = "Lua source code." },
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
        if context.isolated_lua then return M.script(context, args.code) end
        local output = {}
        local environment = {}
        for _, name in ipairs({ "assert", "error", "ipairs", "next", "pairs", "pcall", "select", "tonumber",
            "tostring", "type", "xpcall", "rawequal", "rawget", "rawset", "rawlen", "setmetatable", "getmetatable" }) do
            environment[name] = _G[name]
        end
        environment.string, environment.table, environment.math = string, table, math
        environment.utf8, environment.os, environment.io = utf8, os, io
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
        environment.print = function(...)
            local parts = {}
            for index = 1, select("#", ...) do parts[index] = tostring((select(index, ...))) end
            output[#output + 1] = table.concat(parts, "\t")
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
        if not chunk then return "Syntax error: " .. tostring(err), true end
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
        if not results[1] then return util.clip_middle(text .. (text ~= "" and "\n" or "") .. "Error: " .. tostring(results[2]), M.RESULT_LIMIT), true end
        if results.n > 1 then
            local values = {}
            for index = 2, results.n do values[#values + 1] = tostring(results[index]) end
            text = text .. (text ~= "" and "\n" or "") .. "=> " .. table.concat(values, ", ")
        end
        return util.clip_middle(text ~= "" and text or "(no output)", M.RESULT_LIMIT), false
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
