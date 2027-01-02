--[[
Author: WaterRun
Date: 2027-01-01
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
local links = require("yaca.agent.links")
local recoding = require("yaca.agent.recoding")
local scriptlib = require("yaca.agent.scriptlib")
local glob = require("yaca.agent.scriptlib.glob")
local web = require("yaca.web")
local encoding_field = { type = "string", description = "Files are detected and keep their encoding. Give one only when detection fails, or to write a file in another encoding: UTF-8, UTF-8 BOM, UTF-16 LE, UTF-16 BE, ANSI, "
    .. (codec.batch() == "OEM" and "OEM (batch files), " or "") .. "GBK or Big5." }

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

-- Values of a mode argument that other tools of this kind have in place of append: true adds, false replaces.
local MODES = { append = true, a = true, overwrite = false, write = false, w = false, create = false, replace = false }

-- Names that models give to a required argument when they mix up two tools or remember those of another program.
local ALIASES = { code = { "command", "script" }, command = { "code", "cmd" }, path = { "file_path", "filename", "file" } }

-- Put a value given under a common other name where the tool expects it.
--@param parameters table Schema of the tool.
--@param args table Decoded arguments.
--@return boolean True when an argument has a new name.
--@effect Renames an argument only when the required one is missing and the tool has no parameter of the other name.
-- Turns a mode with a known meaning into append, unless both are given and disagree.
local function rename_arguments(parameters, args)
    local changed = false
    for _, name in ipairs(parameters.required) do
        for _, other in ipairs(json.value(args[name]) == nil and ALIASES[name] or {}) do
            if type(args[other]) == "string" and not parameters.properties[other] then
                args[name], args[other] = args[other], nil
                changed = true
                break
            end
        end
    end
    local mode
    if type(args.mode) == "string" and parameters.properties.append and not parameters.properties.mode then mode = MODES[args.mode:lower()] end
    if mode ~= nil and (json.value(args.append) == nil or args.append == mode) then
        args.append, args.mode, changed = mode or nil, nil, true
    end
    return changed
end

-- Name the arguments of a tool, the required ones first.
--@param parameters table Schema of the tool.
--@return string Names separated by commas.
local function accepted(parameters)
    local names, known = {}, {}
    for _, name in ipairs(parameters.required) do names[#names + 1], known[name] = name, true end
    local optional = {}
    for name in pairs(parameters.properties) do if not known[name] then optional[#optional + 1] = name end end
    table.sort(optional)
    return table.concat(table.move(optional, 1, #optional, #names + 1, names), ", ")
end

-- Correct the argument names of new calls before they are saved, so that the page shows what runs and the model sees
-- the right names in its next request.
--@param reply table Completed model reply with an ordered tool_calls list.
--@return nil No return value.
--@effect Rewrites the arguments of calls with a mixed-up name. Replies returned to their service from original blocks
-- stay unchanged.
function M.settle(reply)
    if type(reply.continuation) == "table" then return end
    for _, call in ipairs(reply.tool_calls) do
        local tool = M[call.name]
        local args = type(tool) == "table" and tool.parameters and json.decode(call.arguments)
        if json.is_object(args) and rename_arguments(tool.parameters, args) then call.arguments = json.encode(args) end
    end
end

-- Check arguments against the same schemas used to advertise the tools to the model.
--@param tool table Registered tool with a parameters schema, optional hints for arguments that it does not have and an
-- optional check(args) for rules a schema cannot state.
--@param encoded string JSON arguments assembled from the complete stream.
--@return table|nil Decoded arguments with optional nulls removed, or nil for an invalid request.
--@return string|nil Actionable validation error for the model.
function M.arguments(tool, encoded)
    local args = json.decode(encoded ~= "" and encoded or "{}")
    if not json.is_object(args) then return nil, "Tool arguments must be a JSON object." end
    local parameters = tool.parameters
    rename_arguments(parameters, args)
    for _, name in ipairs(parameters.required) do
        if json.value(args[name]) == nil then return nil, "Missing required argument: " .. name end
        if (name == "path" or name == "from" or name == "to") and args[name] == "" then
            return nil, name .. " must not be empty."
        end
    end
    for name, value in pairs(args) do
        local field = parameters.properties[name]
        -- A small model at times adds a parameter of another tool and leaves it empty or off. That asks for nothing.
        local hint = not field and tool.hints and tool.hints[name]
        local empty = value == json.null or not field and (value == "" or hint and value == false)
        if not field and not empty then
            return nil, "Unknown argument: " .. name .. ". " .. tool.name .. " takes " .. accepted(parameters) .. "." .. (hint and " " .. hint or "")
        end
        if empty then
            args[name] = nil
        elseif field.type == "integer" then
            if type(value) ~= "number" or not math.tointeger(value) then return nil, name .. " must be an integer." end
        elseif field.type == "array" then
            -- Some models write the list as a text that holds the JSON.
            if type(value) == "string" then value = json.decode(value) end
            if type(value) ~= "table" or json.is_object(value) and next(value) ~= nil then return nil, name .. " must be a list." end
            args[name] = value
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
    for _, name in ipairs({ "path", "from", "to" }) do
        local value = args[name]
        if parameters.properties[name] and value and not value:find("^[/\\][/\\]%?") and value:find("[*?]") then
            -- The folder in front of the first wildcard and the rest are what the caller means.
            local folder, rest = value:match("^([^*?]*)[/\\](.*)$")
            if not folder then folder, rest = "", value end
            if folder:find("^%a:$") then folder = folder .. "\\" end
            local files = parameters.properties.glob
            if files and tool.kind == "read" and args.glob == nil then
                args[name], args.glob = folder ~= "" and folder or nil, rest
            else
                return nil, name .. " names one file or folder and cannot contain * or ?." .. (files and " Give the folder as path and "
                    .. rest .. " as glob." or " search with mode name finds files by a wildcard.")
            end
        end
    end
    if tool.check then
        local problem = tool.check(args)
        if problem then return nil, problem end
    end
    return args
end

-- Read a path in the other ways in which people and programs write one: in quotes, as a file address, with a variable
-- in front as cmd.exe and PowerShell expand it, or with ~ for the profile folder.
--@param context table Tool context with workspace.
--@param path string Path as the model wrote it.
--@return string Plain path, the same one when nothing of this applies or a file of that very name exists.
local function plain_path(context, path)
    path = path:match('^%s*"([^"]+)"%s*$') or path
    local address = path:match("^[Ff][Ii][Ll][Ee]:[/\\]+(%a:[/\\].*)$")
    if address then
        -- Turn one escape back into its byte.
        --@param digits string Two hexadecimal digits.
        --@return string The byte.
        local function byte(digits) return string.char(tonumber(digits, 16)) end
        local decoded = address:gsub("%%(%x%x)", byte)
        return utf8.len(decoded) and not decoded:find("\0", 1, true) and decoded or address
    end
    local name, rest = path:match("^%%([%w_()]+)%%(.*)$")
    if not name then name, rest = path:match("^%$[Ee][Nn][Vv]:([%w_]+)(.*)$") end
    if not name and path:find("^~[/\\]") or path == "~" then name, rest = "USERPROFILE", path:sub(2) end
    if not name or rest ~= "" and not rest:find("^[/\\]") then return path end
    if fsx.stat(util.join(context.workspace, path:match("^[^/\\]+"))) then return path end
    local value = native.env_get(name)
    return value and util.is_absolute(value) and not value:find(";", 1, true) and value .. rest or path
end

-- Resolve a tool path argument against the workspace.
--@param context table Tool context with workspace.
--@param path string|nil Relative or absolute path; nil or empty means the workspace.
--@return string Canonical absolute path.
--@error Raises if the path contains a NUL that a Win32 string would truncate.
local function resolve(context, path)
    if type(path) ~= "string" or path == "" then return context.workspace end
    if path:find("\0", 1, true) then error("a Windows path cannot contain NUL", 2) end
    if path:find('["%%$~:]') then path = plain_path(context, path) end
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
--@param plain boolean|nil True for a command with PowerShell, which cannot work in a folder with a bracket in its name.
--@return string Output text decoded to UTF-8, with a note in place of anything left out of a very long output.
--@return integer|nil Exit code, or nil when the process could not start.
--@return string|nil "timeout", "cancelled" or a start error.
--@return string|nil Drive letter and colon under which the process saw its folder.
--@return string|nil Folder that this letter stands for.
--@effect Starts processes and yields until they exit.
local function run_process(context, command_line, directory, timeout_seconds, source, plain)
    local id, letter, root = native.proc_start(command_line, directory, source, false, plain)
    if not id then return "", nil, letter end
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
    local text, mixed, foreign = table.concat(head), false, false
    if omitted then
        -- The cut can fall inside a character. Neither edge survives the later clipping to the result limit.
        text = codec.console((text:gsub("[\192-\247][\128-\191]*$", ""))) .. "\n[... " .. omitted ..
            " bytes of output omitted ...]\n" .. codec.console((table.concat(tail):gsub("^[\128-\191]+", "")))
    else text, mixed, foreign = codec.console(text) end
    text = util.lf(codec.plain(util.valid_utf8(text)))
    if source and foreign and not text:find("is not in UTF-8, so no word", 1, true) then
        text = text:gsub("\n*$", "\n") .. "[Some lines hold text in a code page, as the script read it. It is readable here, but equals no word"
            .. " of the script. Convert it with text.decode before comparing it or writing it to a file.]"
    elseif mixed and not source then
        text = text:gsub("\n*$", "\n") .. "[Some lines mix UTF-8 with the code page of the console: the program prints text in two encodings,"
            .. " often a UTF-8 script and its arguments. Both are readable here, but one of them is garbled in a console window.]"
    end
    if note == "cancelled-tree" then
        note = "cancelled"
        text = text .. "\n[No private job. Check for surviving processes and file changes before retrying.]"
        if context.on_notice then context.on_notice("process_tree_check") end
    end
    local reason = timed_out and "timeout" or (note == "cancelled" and "cancelled" or nil)
    return text, code, reason, letter, root
end

-- Find the blank stretches of a table row, counted in columns of the console.
--@param row string Line without blanks at its end.
--@return table Stretches of two and more blanks as {first column, last column, position of the first blank}. The last one
-- stands for the empty rest of the line.
local function stretches(row)
    local width = require("yaca.agent.scriptlib.fmt").width
    local list, column, from = {}, 1, 1
    for first, after in row:gmatch("()  +()") do
        column = column + width(row:sub(from, first - 1))
        list[#list + 1] = { column, column + after - first - 1, first }
        column, from = column + after - first, after
    end
    list[#list + 1] = { column + width(row:sub(from)), math.huge, #row + 1 }
    return list
end

-- Take the padding out of PowerShell output. It spreads the columns of a table over the whole console and fills lines
-- with blanks, which counts towards the limit of a result. PowerShell 3.0 and 4.0 also begin with a complaint about each
-- drive letter that leads to a share without a connection of its own, although the drives can be used.
--@param text string Output with LF line ends.
--@return string Output whose tables have at most two blanks between columns that still stand below each other.
function M.unpadded(text)
    text = text:gsub("^[^\n]*InitializeDefaultDrives[^\n]*\n", "")
    text = text:gsub("%f[ ]    +\n", "\n")
    if #text > 262144 or not text:find("%-  +%-") then return text end
    local lines, at = {}, 2
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
    while at <= #lines do
        -- A line of dashes in groups stands between the names of the columns and the rows.
        if lines[at]:find("^ *%-[ %-]*%- *$") and lines[at]:find("%-  *%-") and lines[at - 1]:find("%S") then
            local first, last, gaps, rows = at - 1, at, nil, {}
            while lines[last + 1] and lines[last + 1]:find("%S") do last = last + 1 end
            for index = first, last do
                lines[index] = lines[index]:gsub(" +$", "")
                rows[index] = stretches(lines[index])
                -- Keep what is blank in all rows so far and wider than two columns.
                local shared, left, right = {}, 1, 1
                while gaps and gaps[left] and rows[index][right] do
                    local one, other = gaps[left], rows[index][right]
                    local from, to = math.max(one[1], other[1]), math.min(one[2], other[2])
                    if to - from >= 2 then shared[#shared + 1] = { from, to } end
                    if one[2] < other[2] then left = left + 1 else right = right + 1 end
                end
                gaps = gaps and shared or rows[index]
            end
            for index = first, last do
                local line, right = lines[index], #rows[index]
                for number = #gaps, 1, -1 do
                    local gap = gaps[number]
                    while rows[index][right][1] > gap[1] do right = right - 1 end
                    local stretch = rows[index][right]
                    if gap[2] < math.huge then
                        local cut = stretch[3] - stretch[1]
                        line = line:sub(1, cut + gap[1] + 1) .. line:sub(cut + gap[2] + 1)
                    end
                end
                lines[index] = line
            end
            at = last
        end
        at = at + 1
    end
    return table.concat(lines, "\n")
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
    -- Write the original bytes beside the file, or take the copy back.
    --@param bytes string|nil Original content, nil when the file could not be changed after all.
    --@return boolean|nil True on success.
    --@return string|nil Diagnostic on failure.
    --@effect Creates one file and remembers that this conversation has kept a copy, or undoes both.
    return function(bytes)
        if not bytes then
            native.fs_remove(target)
            if context.kept then context.kept[path:lower()] = nil end
            return true
        end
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
    description = "List a directory: names, sizes, modification dates, read-only marks and the targets of links. Directories end with \\. Use depth 2 or 3 to see nested folders (large trees are cut off).",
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
        local lines, count, rest = {}, 0, sched.slices()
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
                rest()
                if context.cancelled and context.cancelled() then return false, "cancelled" end
                count = count + 1
                if count > 1500 then
                    lines[#lines + 1] = prefix .. "... (listing cut off)"
                    return true
                end
                local date = os.date("%Y-%m-%d %H:%M", entry.mtime)
                if entry.dir then
                    local target = entry.reparse and fsx.link(util.join(directory, entry.name))
                    lines[#lines + 1] = string.format("%s%s\\    %s%s", prefix, entry.name, date, target and "    link to " .. target or "")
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
                    lines[#lines + 1] = string.format("%s%s    %s    %s%s", prefix, entry.name, util.format_size(entry.size), date,
                        entry.readonly and "    read-only" or "")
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
        offset = { type = "integer", description = "First line to return, 1-based. Default 1. A negative number counts from the end: -40 returns the last 40 lines, e.g. of a log." },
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
    --@effect Reads the file in blocks and yields during long scans. Goes through it twice to count from its end.
    --@param context table Tool context with an optional read_bytes share of the current request budget.
    --@param args table Call arguments.
    --@return string Source, numbered lines and pagination footer, or an error.
    --@return boolean True when the call failed.
    run = function(context, args)
        local path = resolve(context, args.path)
        local stat = fsx.stat(path)
        if not stat then return fsx.missing(path), true end
        if stat.dir then return path .. " is a directory; use list.", true end
        local offset = math.tointeger(args.offset) or 1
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
        local rest = sched.slices()
        -- Yield periodically when scanning far into a log.
        --@param none Uses the current tool context and time slice.
        --@return boolean False when the user has stopped the operation.
        --@effect May suspend the scheduled tool until the next message loop iteration.
        local function checkpoint()
            rest()
            return not context.cancelled()
        end
        local last, more, encoding, newline, zeros = 0
        if offset < 0 then
            -- Only count the lines this time.
            last, more = fsx.read_lines(path, stat.size, math.maxinteger, collect, checkpoint, args.encoding)
            offset = last and last + 1 + offset
        end
        if last then
            offset = math.max(1, offset)
            last, more, encoding, newline, zeros = fsx.read_lines(path, stat.size, offset, collect, checkpoint, args.encoding)
        end
        if not last then return "Cannot read " .. path .. ": " .. util.valid_utf8(more), true end
        if #out == 0 then return string.format("%s has %d lines; offset %d is past the end.", path, last, offset), true end
        local footer = more and string.format("\n[lines %d-%d of a file of %s; continue with offset %d]", offset, last,
                util.format_size(stat.size), last + 1)
            or string.format("\n[end of file, %d lines]", last)
        if encoding:find("^UTF") and table.concat(out, "\n"):find("\239\191\189", 1, true) then
            footer = footer .. "\n[The file itself contains U+FFFD characters. Usually a program read it in the wrong encoding and saved it"
                .. " again; the lost text must then come from a copy.]"
        end
        if zeros > 0 then
            footer = footer .. "\n[" .. zeros .. " zero bytes are left out here. A power failure or a crash often leaves them where the last"
                .. " writes should be, so the file is probably damaged.]"
        end
        if offset == 1 and out[1]:find("#Software: Microsoft Internet Information Services", 1, true)
            or offset == 1 and out[1]:find("#Software: Microsoft HTTP API", 1, true) then
            footer = footer .. "\n[The times in this log are UTC, whatever the time zone of the server.]"
        end
        if encoding ~= "ASCII" and not encoding:find("^UTF%-8") and context.lua_enabled ~= false and not context.bytes_explained then
            context.bytes_explained = true
            footer = footer .. "\n[A lua script gets the text of this file with text.decode(fs.read(path)). fs.read alone returns the bytes."
                .. (path:lower():find("%.csv$") and " csv.parse(text, {header=true}) then gives its rows, keyed by column name.]" or "]")
        end
        if more and offset == 1 and stat.size > M.LARGE then
            footer = footer .. "\n[To find or count something in a file of this size, call search with this path. It goes through the whole file"
                .. " whatever its encoding, and gives the number of matches with the first and the last ones.]"
        end
        source = source:gsub("\n$", "  (" .. (encoding == "ASCII" and "ASCII so far, the rest may differ" or codec.label(encoding)) .. (newline and ", " .. newline or "")
            .. (stat.readonly and ", read-only" or "") .. ")\n")
        return source .. table.concat(out, "\n") .. footer, false
    end,
}

-- Size from which read points out the search tool. Scripts of a model often go through such a file line by line, for minutes.
M.LARGE = 8 * 1024 * 1024
-- Largest file read during the search of a folder. Larger ones are named in the result.
M.SEARCH_BYTES = 2 * 1024 * 1024
-- Matches listed: the first ones below a folder, or the first and the last ones of a single file.
M.SEARCH_MATCHES = 300
-- Milliseconds for the regular expression in each 16 MiB of a file, and for everything done with one file.
M.SEARCH_FILE_MS = 10000
M.SEARCH_MS = 120000
-- Milliseconds for a whole folder, and the number of files that may use up their time before the expression is to blame.
M.SEARCH_ALL_MS = 300000
M.SEARCH_SLOW = 3
-- Largest file that an edit below a folder looks through.
M.EDIT_BYTES = 16 * 1024 * 1024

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

-- Work out what a match looks like in the file, so that text without a match needs no conversion.
--@param query string Literal text or regular expression in UTF-8.
--@param regex boolean True for a regular expression. Only alternatives that begin with literal text can be used.
--@param encoding string|nil Encoding given for the file.
--@return table|nil Byte strings of which every line with a match has at least one, nil when all lines have to be read. The
-- first one is UTF-8.
--@return boolean True to compare them with the text in lower case.
local function raw_forms(query, regex, encoding)
    local parts, fold = { query }, not regex and query:find("%a") ~= nil
    if regex then
        local body, caseless = query:gsub("^%(%?i%)", "")
        if body:find("[()%[%]{}\\]") then return nil, false end
        parts, fold = {}, caseless == 1
        for part in (body .. "|"):gmatch("([^|]*)|") do
            local literal, sign = part:match("^%^?([^%^%$%.%*%+%?]*)(.?)")
            -- The character before one of these signs may be missing.
            if sign == "*" or sign == "?" then literal = literal:sub(1, (utf8.offset(literal, -1) or 1) - 1) end
            parts[#parts + 1] = literal
        end
    end
    local forms, seen, page = {}, {}, native.sys_info().acp
    for _, part in ipairs(parts) do
        -- U+FFFD stands for bytes without a meaning.
        if part == "" or not utf8.len(part) or part:find("\u{FFFD}", 1, true) then return nil, false end
        if part:find("[\128-\255]") then
            -- The Japanese and the traditional Chinese code page have two codes for some characters.
            if page == 932 or page == 950 then return nil, false end
            -- Letters outside ASCII have two cases for a regular expression as well. Chinese, Japanese and Korean have none.
            for _, code in utf8.codes(regex and fold and part or "") do
                if code > 127 and (code < 0x2E80 or code > 0xFAFF) then return nil, false end
            end
        end
        for _, name in ipairs({ "UTF-8", "ANSI", codec.batch(), codec.batch() == "OEM" and "GBK" or "ANSI", encoding }) do
            local bytes = codec.encode(part, name)
            bytes = bytes and fold and bytes:lower() or bytes
            if bytes and not seen[bytes] then seen[bytes], forms[#forms + 1] = true, bytes end
        end
    end
    return forms, fold
end

-- Find the lines that hold one of several byte strings, without looking at the other lines one by one.
--@param text string Bytes of whole lines with any line ends.
--@param forms table Byte strings from raw_forms.
--@param fold boolean True to compare them with the text in lower case.
--@param number integer Number of the first line.
--@param report function Receives the number of a line, its bytes and the position of the first byte string if that one was
-- found. Returning false ends the search.
--@return boolean False when report ended the search.
local function find_lines(text, forms, fold, number, report)
    local folded, from, ahead = fold and text:lower() or text, 1, {}
    local size, cr, lf = #text + 1, 0, 0
    -- Find the end of a line. The next CR and the next LF are remembered, since one of them may be far away.
    --@param at integer Position in the line, never before an earlier one.
    --@return integer Position of the CR or LF, or one after the text.
    local function line_end(at)
        if cr < at then cr = text:find("\r", at, true) or size end
        if lf < at then lf = text:find("\n", at, true) or size end
        return cr < lf and cr or lf
    end
    while true do
        local found
        for index, form in ipairs(forms) do
            local at = ahead[index]
            if at == nil or at and at < from then
                at = folded:find(form, from, true) or false
                ahead[index] = at
            end
            if at and at < (found or at + 1) then found = at end
        end
        if not found then return true end
        local start, stop = from, line_end(from)
        if stop < found then
            local breaks, last = native.text_breaks(text:sub(from, found - 1))
            start = text:byte(found - 1) == 13 and found or from + last
            number, stop = number + breaks, line_end(found)
        end
        if not report(number, text:sub(start, stop - 1), ahead[1] == found and found - start + 1) then return false end
        if stop == size then return true end
        number, from = number + 1, stop + (lf == stop + 1 and cr == stop and 2 or 1)
    end
end

-- Tell whether a query that was not found as text looks like a regular expression.
--@param query string Query as the model wrote it.
--@return boolean True for the usual signs of one. A Windows path alone has none of them.
local function expression(query)
    for _, sign in ipairs({ "%.[*+]", "[^%s|]|[^%s|]", "\\[dwsDWS][+*{%]]", "\\[.|()%[%]]", "\\b[%w\128-\255]+\\b", "^%^.", ".%$$",
        "%[[^%]]+%-[^%]]+%]", "%][+*{]" }) do
        if query:find(sign) then return true end
    end
    return false
end

-- Leave out what a regular expression for one line may skip at its beginning. .*text matches the same lines as text, but it
-- takes the square of the length of a line without a match and hides where the text stands.
--@param query string Valid regular expression.
--@return string|nil Shorter expression for the same lines, or nil when there is none.
local function unanchored(query)
    if query:find("\\G", 1, true) or query:find("(?R", 1, true) or query:find("(?0", 1, true) then return nil end
    local flags, rest = query:match("^(%(%?%a+%))(.+)$")
    local count, after = (rest or query):match("^%^?%.([*+])%??([^*+?{].*)$")
    return count and (flags or "") .. (count == "+" and "." or "") .. after
end

M.search = {
    name = "search",
    kind = "read",
    description = "Search text files below a folder for a line of text, or find files with mode=name and a wildcard such as *.log or a part of the name. Any common encoding is recognized. The query is literal and ignores ASCII case unless regex is true. Below a folder, files over 2 MiB are only named; give such a file as path to search it, whatever its size. Of a single file, the first and the last 150 matches are listed.",
    parameters = schema({
        encoding = encoding_field,
        query = { type = "string", description = "Text, wildcard (name mode) or regular expression to look for." },
        path = { type = "string", description = "Folder or file to search. Default: the workspace." },
        mode = { type = "string", enum = json.array({ "content", "name" }), description = "content or name. Default content." },
        glob = { type = "string", description = "Only search files whose name matches this wildcard, e.g. *.{c,h}; with a slash the path below the folder, e.g. src/**/*.c" },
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
        if not stat then return fsx.missing(root, "Path"), true end
        local name_mode = args.mode == "name"
        local filter = stat.dir and type(args.glob) == "string" and args.glob ~= "" and glob.filter(args.glob) or nil
        local named = name_mode and query:find("[*?%[{]") and glob.filter(query)
        local _, invalid = codec.name(args.encoding)
        if invalid then return invalid, true end
        local pattern
        if args.regex then
            local ok, compiled = pcall(native.script_regex, query, "v")
            if not ok then return "Invalid regular expression. " .. tostring(compiled):gsub("^.-regex: ", ""), true end
            pattern = compiled
            local shorter = unanchored(query)
            ok, compiled = pcall(native.script_regex, shorter or query, "v")
            if shorter and ok then query, pattern = shorter, compiled end
        elseif not name_mode and query:find("[\r\n]") then
            return "query must be a single line. Matches never span lines.", true
        end
        local needle, single = query:lower(), not stat.dir
        local forms, folded
        if not name_mode then forms, folded = raw_forms(query, pattern ~= nil, codec.name(args.encoding)) end
        local place, half, asked = display(context, root), M.SEARCH_MATCHES // 2, native.now_ms()
        local results, late, places, numbers, pending, large, total = {}, {}, {}, {}, {}, {}, 0
        local skipped, slow, chosen, interrupted, refused, reached = 0, 0, 0, false, nil, nil
        local tally, tallied, halted, given = {}, {}, nil, {}
        local rest = sched.slices()
        -- Yield on wall time, including during a long single file or a tree of empty directories.
        --@param none Uses the current tool cancellation callback and time slice.
        --@return boolean False when the parent task stopped during enumeration or matching.
        --@effect Suspends only the owning coroutine and records cancellation for the final report.
        local function checkpoint()
            rest()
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
        -- Format one match.
        --@param path string File as the result names it.
        --@param number integer Line number.
        --@param line string Complete line.
        --@param found integer Byte position of the match.
        --@return string Row of the result.
        local function row(path, number, line, found)
            return string.format("%s:%d: %s", path, number, excerpt_line(line, found))
        end
        -- Check one file against the search and stop after enough matches.
        --@param path string Absolute file path.
        --@param entry table Directory entry with name and size.
        --@return boolean False on cancellation or at the match limit, true to keep walking.
        --@error Raises for a pattern beyond the backtracking limit; the enclosing search returns the message.
        local function visit(path, entry)
            if not checkpoint() then return false end
            -- One file has its own limit. Below a folder with thousands of them the call has to end as well.
            halted = not single and (((native.now_ms() - asked) & 0xffffffff) > M.SEARCH_ALL_MS and "time"
                or slow >= (args.again and 1 or M.SEARCH_SLOW) and "slow") or nil
            if halted then return false end
            local name = entry.name:lower()
            if filter and not filter(name, path, root) then return true end
            chosen = chosen + 1
            local started = native.now_ms()
            local deadline = started + math.min(M.SEARCH_MS, M.SEARCH_FILE_MS * (1 + entry.size // 0x1000000))
            if name_mode then
                local hit
                if pattern then hit = match(entry.name, deadline)
                else hit = named and named(name, path, root) or name:find(needle, 1, true) end
                if hit then
                    results[#results + 1] = string.format("%s    %s", display(context, path), util.format_size(entry.size))
                end
                return #results < M.SEARCH_MATCHES
            end
            if not single and entry.size > M.SEARCH_BYTES then
                large[#large + 1] = { path = path, size = entry.size }
                return true
            end
            local file = single and place or display(context, path)
            -- Record one matching line. The end of a log matters as much as its beginning, so the last matches of a single
            -- file are kept as well.
            --@param number integer Line number.
            --@param line string Complete line.
            --@param found integer Byte position of the match.
            --@param convert function|nil Turns the line into UTF-8 when that is still to be done.
            --@return boolean False once enough matches were collected below a folder.
            --@effect Appends to the lists of this search.
            local function report(number, line, found, convert)
                total = total + 1
                if not tally[file] then tally[file], tallied[#tallied + 1] = 0, file end
                tally[file] = tally[file] + 1
                -- Most of the later matches are replaced by others, so only a long line is made ready for the result now. With an
                -- encoding in the call the conversion depends on the piece as well and cannot wait.
                if convert and (not single or total <= half or #line > 2000 or args.encoding) then
                    line, convert = convert(line, true), nil
                end
                if not single then
                    results[#results + 1] = row(file, number, line, found)
                    return #results < M.SEARCH_MATCHES
                elseif total <= half then results[total] = row(file, number, line, found)
                else
                    local slot, long = (total - half - 1) % half + 1, #line > 2000
                    late[slot], places[slot] = long and row(file, number, line, found) or line, not long and found
                    numbers[slot], pending[slot] = number, convert or false
                end
                return true
            end
            local looked, ascii = 0, not needle:find("[\128-\255]")
            -- Check one line.
            --@param number integer Line number.
            --@param line string Complete line in UTF-8.
            --@param found integer|nil Position of the match when it is known.
            --@param convert function|nil Turns the line into UTF-8 when that is still to be done.
            --@return boolean False to end the search of this file.
            --@effect Yields now and then, reports a match and notes where the time for the expression was used up.
            --@error Raises for a pattern beyond the backtracking limit.
            local function examine(number, line, found, convert)
                looked = looked + 1
                if looked % 256 == 0 and not checkpoint() then return false end
                if not found then
                    local expired
                    if pattern then found, expired = match(line, deadline) else found = line:lower():find(needle, 1, true) end
                    if interrupted then return false end
                    if expired then
                        slow, reached = slow + 1, number
                        given[#given + 1] = file
                        return false
                    end
                end
                return not found or report(number, line, found, convert)
            end
            -- Look through whole lines of the file.
            --@param bytes string Lines as they are in the file.
            --@param number integer Number of the first line.
            --@param convert function Turns whole lines into UTF-8, given these and true for a single one.
            --@return boolean False to end the search of this file.
            --@effect Yields during long pieces and notes where the time for the file was used up.
            --@error Raises for a pattern beyond the backtracking limit.
            local function scan(bytes, number, convert)
                if forms then
                    -- Check a line that has the bytes. In a double-byte code page they can also be halves of other
                    -- characters. In UTF-8 and after nothing but ASCII they are the match itself.
                    --@param at integer Line number.
                    --@param line string Bytes of the line.
                    --@param found integer|boolean Position of the query in UTF-8, false for another byte string.
                    --@return boolean False to end the search of this file.
                    --@error Raises for a pattern beyond the backtracking limit.
                    local function candidate(at, line, found)
                        if found and not pattern then
                            if not args.encoding and utf8.len(line) and not native.text_double(line, "ansi") then
                                return examine(at, line, found)
                            end
                            if ascii and (line:find("[\128-\255]") or #line + 1) > found then return examine(at, line, found, convert) end
                        end
                        return examine(at, convert(line, true))
                    end
                    if not find_lines(bytes, forms, folded, number, candidate) then return false end
                else
                    local text, from, passed = util.lf(convert(bytes)), 1, 0
                    -- Converting took a while. Serve the window before the search itself.
                    if not checkpoint() or not pattern and not find_lines(text, { needle }, true, number, examine) then return false end
                    while pattern and from <= #text do
                        from, passed = pattern:skip(text, from, 10)
                        if not checkpoint() then return false end
                        if from > #text then break end
                        local stop = text:find("\n", from, true) or #text + 1
                        if not examine(number + passed, text:sub(from, stop - 1)) then return false end
                        number, from = number + passed + 1, stop + 1
                    end
                end
                if ((native.now_ms() - started) & 0xffffffff) < M.SEARCH_MS then return true end
                slow, reached = slow + 1, number + (forms and native.text_breaks(bytes) or 0)
                given[#given + 1] = file
                return false
            end
            local read, why = fsx.read_pieces(path, entry.size, scan, checkpoint, args.encoding)
            if single then refused = not read and why elseif not read and not interrupted then skipped = skipped + 1 end
            return not interrupted and #results < M.SEARCH_MATCHES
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
        if single and refused and total == 0 then return "Cannot search " .. place .. ": " .. util.valid_utf8(refused), true end
        local after = single and total - half or 0
        if after > half then
            results[#results + 1] = string.format("[%d more matches are left out here. The last %d follow.]", after - half, half)
        end
        for index = math.max(1, after - half + 1), after do
            local slot = (index - 1) % half + 1
            local line = pending[slot] and pending[slot](late[slot], true) or late[slot]
            results[#results + 1] = places[slot] and row(place, numbers[slot], line, places[slot]) or line
        end
        local text = #results > 0 and table.concat(results, "\n")
            or filter and chosen == 0 and "No matches: no file below " .. place .. " has a name that fits glob " .. args.glob .. "."
            or "No matches."
        -- Give the counts of more than a few rows, or a model adds them up by eye.
        if total > 5 and (single or #results < M.SEARCH_MATCHES) then
            local counts = {}
            if #tallied > 1 and #tallied <= 20 then
                for _, file in ipairs(tallied) do counts[#counts + 1] = file .. " " .. tally[file] end
            end
            text = text .. string.format("\n[%d matching lines%s%s]", total, #tallied > 1 and " in " .. #tallied .. " files" or "",
                #counts > 0 and ": " .. table.concat(counts, ", ") or "")
        end
        local oversized, more = {}, 0
        for index, file in ipairs(large) do
            -- Photos, archives and the like are not worth a search of their own.
            local probe = #oversized < 5 and index <= 40
            local head = probe and native.fs_read(file.path, 4096)
            if head and (codec.signature(head) or not head:find("\0", 1, true)) then
                oversized[#oversized + 1] = display(context, file.path) .. " (" .. util.format_size(file.size) .. ")"
            elseif probe then skipped = skipped + 1
            else more = more + 1 end
        end
        if more > 0 then oversized[#oversized + 1] = more .. " others" end
        if #oversized > 0 then
            text = text .. "\n[partial search: skipped because of their size: " .. table.concat(oversized, ", ")
                .. ". Give such a file as path to search it.]"
        end
        if single and refused then text = text .. "\n[partial search: " .. util.valid_utf8(refused) .. "]" end
        if skipped > 0 or directories > 0 then
            text = text .. string.format("\n[partial search: skipped %d binary or unreadable files and %d unreadable directories]",
                skipped, directories)
        end
        if slow > 0 then
            text = text .. (single and "\n[partial search: the time limit ended it at line " .. reached
                or string.format("\n[partial search: gave up on %d %s after %d s each: %s", slow, slow == 1 and "file" or "files",
                    M.SEARCH_FILE_MS // 1000, table.concat(given, ", ")))
                .. (pattern and "; use a simpler expression or literal text]" or "]")
        end
        if halted then
            text = text .. string.format("\n[partial search: stopped %s, after %d files. The rest was not looked at. %s]",
                halted == "slow" and "there" or "after " .. M.SEARCH_ALL_MS // 60000 .. " minutes", chosen,
                halted == "slow" and "Change the expression." or "Search one folder below, or give a glob.")
        end
        if next(omitted) then
            local reasons = {}
            for name, count in pairs(omitted) do reasons[#reasons + 1] = name .. "=" .. count end
            table.sort(reasons)
            text = text .. "\n[partial search: excluded " .. table.concat(reasons, ", ") ..
                ". Name an allowed subdirectory explicitly to search it.]"
        end
        if not single and #results >= M.SEARCH_MATCHES then
            text = text .. "\n[stopped after " .. M.SEARCH_MATCHES .. " matches; narrow the search]"
        end
        -- "No matches" would pass for a fact about the files when only the way of asking was wrong. Look once more
        -- where that does not take long.
        if #results == 0 and not args.again and (not filter or chosen > 0) and slow == 0 and not halted
            and ((native.now_ms() - asked) & 0xffffffff) < 20000 then
            local cased = args.regex and query:find("%a") and not query:find("(?i", 1, true)
            if cased or not args.regex and expression(query) then
                local other = { again = true, regex = true, query = "(?i)" .. query, path = args.path, mode = args.mode,
                    glob = args.glob, encoding = args.encoding }
                local second, failed = M.search.run(context, other)
                if not failed and second:find("^No matches") then
                    if not cased then text = text .. "\n[Read as a regular expression it matches nothing either.]" end
                elseif not failed then
                    text = (cased and "[Nothing matches in this case of the letters. Ignoring case:]\n"
                        or "[Nothing contains this text as it stands. Read as a regular expression, ignoring case, it matches:]\n") .. second
                end
            end
        end
        return text, false
    end,
}

-- Say how to go on with a file that is marked read-only. A request to change it covers the mark as well.
--@param message any Error text of a failed change.
--@return string Hint on a line of its own, empty for any other error.
local function unlock_note(message)
    return tostring(message):find("marked read-only", 1, true)
        and "\n[If the request covers a file that is marked read-only, clear the mark with attrib -r, change the file and set the mark again.]" or ""
end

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
        if not size then return "Cannot write " .. path .. ": " .. tostring(err) .. unlock_note(err), true end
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
    local shown = args.glob and args.glob ~= "" and args.glob or "*"
    local filter = glob.filter(shown)
    local wanted, found, skipped, chosen, rest = util.lf(args.old), {}, 0, 0, sched.slices()
    -- Serve the window during a long search.
    --@param none Uses the captured time slice.
    --@return boolean False once the user has stopped the task.
    --@effect Suspends the tool for one message loop iteration.
    local function checkpoint()
        rest()
        return not (context.cancelled and context.cancelled())
    end
    -- Collect one file that contains the text.
    --@param path string Absolute file path.
    --@param entry table Directory entry.
    --@return boolean False on cancellation or once too many files match.
    --@effect Reads the file.
    local function visit(path, entry)
        if not checkpoint() then return false end
        if not filter(entry.name:lower(), path, root) then return true end
        chosen = chosen + 1
        local text, truncated, binary
        if entry.size <= M.EDIT_BYTES then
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
        return (chosen == 0 and "No file below " .. display(context, root) .. " has a name that fits glob " .. shown .. "."
            or "No file matching " .. shown .. " contains the old text.") .. " Nothing was changed."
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
    local text = string.format("%d replacement%s in %d file%s. Encodings and line endings are unchanged.\n", total,
        total == 1 and "" or "s", changed, changed == 1 and "" or "s")
        .. table.concat(lines, "\n")
    if next(inside) then
        text = text .. (args.whole and "\nLeft alone inside longer words: " or "\nAlso changed inside longer words, check that this was intended: ")
            .. documents.words(inside)
    end
    if skipped > 0 then text = text .. "\nSkipped " .. skipped .. " binary, unreadable or very large files." end
    if copies > 0 then text = text .. "\nPrevious versions of " .. copies .. " are kept beside them with the suffix .bak." end
    return text .. unlock_note(text), failed > 0 or changed == 0
end

-- Put the changes of an edit call into the form that the editor takes.
--@param args table Checked arguments of the call.
--@return table List of pairs with the old and the new text, a single one for a call without the list.
--@return integer Bytes of all new texts.
local function edits(args)
    local list, size = {}, 0
    for index, change in ipairs(args.changes or { args }) do
        list[index] = { tostring(change.old or ""), tostring(change.new or "") }
        size = size + #list[index][2]
    end
    return list, size
end

M.edit = {
    name = "edit",
    kind = "write",
    description = "Replace exact text in a file. old must match exactly once (include surrounding lines to make it unique) unless all is true. To change several places of one file, give changes instead of old and new: all of them are made or none. To make the same replacement in many files, give a folder as path and glob such as *.ini. Encoding and line endings are kept.",
    parameters = schema({
        encoding = encoding_field,
        path = { type = "string", description = "File, relative to the workspace or absolute; or a folder together with glob." },
        old = { type = "string", description = "Exact text to replace, without the line numbers shown by read." },
        new = { type = "string", description = "Replacement text." },
        changes = { type = "array", description = "Several replacements in one file, made in this order, in place of old and new. Each old must match exactly once.",
            items = schema({ old = { type = "string" }, new = { type = "string" } }, { "old", "new" }) },
        all = { type = "boolean", description = "Replace every occurrence. Default false; always on with glob." },
        whole = { type = "boolean", description = "Skip matches inside a longer word, number or address, e.g. 10.0.0.1 in 10.0.0.15. Use it when replacing a value or name." },
        glob = { type = "string", description = "Wildcard for the files to change below the folder path, including subfolders." },
    }, { "path" }),
    -- Ask for one change or a list of them, and for nothing that does not go together with a list.
    --@param args table Decoded arguments with checked types.
    --@return string|nil Explanation for the model, or nil for a request that can be carried out.
    --@effect Removes an empty list beside a single change and an empty change beside a list.
    check = function(args)
        if args.changes and #args.changes == 0 then args.changes = nil end
        if not args.changes then
            for _, name in ipairs({ "old", "new" }) do
                if args[name] == nil then return "Missing required argument: " .. name .. " (or changes, a list of {old, new})" end
            end
            return
        end
        if (args.old or "") == "" and (args.new or "") == "" then args.old, args.new = nil, nil end
        if args.old or args.new then return "Give either old and new or changes, not both. Nothing was changed." end
        if args.all or args.whole or args.glob then
            return "all, whole and glob belong to a single old and new. Every old in changes must match exactly once in one file. Nothing was changed."
        end
        for index, change in ipairs(args.changes) do
            local old, new = type(change) == "table" and change.old, type(change) == "table" and change.new
            if type(old) ~= "string" or type(new) ~= "string" or old == "" or (old .. new):find("\0", 1, true) then
                return "Change " .. index .. " needs old, a text that is not empty, and new, both without NUL. Nothing was changed."
            end
        end
    end,
    hints = { regex = "old is plain text. With whole = true it does not match inside a longer number, name or address, so 10.0.0.1 leaves"
        .. " 10.0.0.15 alone. Prefer that to a script of your own, which easily writes a file back in the wrong encoding." },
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
        if args.changes then
            local parts = { "edit " .. shown .. " (" .. #args.changes .. " changes)" .. (target and ", keeping " .. util.basename(target) or "") }
            for index, pair in ipairs(edits(args)) do
                parts[#parts + 1] = "--- before " .. index .. "\n" .. pair[1] .. "\n+++ after " .. index .. "\n" .. pair[2]
            end
            return table.concat(parts, "\n\n")
        end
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
        elseif args.glob and not (stat and glob.filter(args.glob)(util.basename(path):lower(), path, util.dirname(path))) then
            -- A glob that also covers the one named file changes nothing about the request.
            return stat and "glob needs a folder as path. Leave glob out to edit one file." or fsx.missing(path, "Folder"), true
        end
        local keep, target = keeper(context, path)
        local list, written = edits(args)
        local size, count, _, inside, _, shift = documents.publish(path, args.changes and { changes = list, encoding = args.encoding } or args,
            context.cancelled, keep)
        if not size then return "Cannot edit " .. display(context, path) .. ": " .. tostring(count) .. unlock_note(count), true end
        local note = ""
        if inside and next(inside) and (args.all or args.whole) then
            note = (args.whole and " Left alone inside longer words: " or " Some were inside longer words, check that this was intended: ")
                .. documents.words(inside) .. "."
        end
        if shift then note = " The file indents these lines by " .. shift .. " than old, so new was moved to fit." .. note end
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

-- Say why something behind a link is left alone. Whoever empties a folder means the link, not the place it leads to.
--@param path string Path as shown to the model.
--@param link string Link on the way to it.
--@param target string Where the link leads.
--@return string Refusal for the model.
local function behind(path, link, target)
    return path .. " was left alone: " .. link .. " is a link to " .. target .. ", so this would delete a file there. Deleting the link itself leaves"
        .. " its target as it is. Give the path below the target if that file is really meant."
end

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
        local link, target = fsx.behind_link(path, context.workspace)
        if link then return behind(display(context, path), display(context, link), target), true end
        local ok, err = native.fs_remove(path)
        if not ok then
            local text = "Cannot delete " .. path .. ": " .. tostring(err)
            local entries = tostring(err):find("error 145)", 1, true) and native.fs_list(path)
            if entries and #entries > 0 then
                local names = {}
                for index, entry in ipairs(fsx.ordered(entries)) do
                    if index > 10 then names[#names + 1] = "..." break end
                    names[#names + 1] = entry.name .. (entry.dir and "\\" or "") .. (entry.dir and entry.reparse and " (a link)" or "")
                end
                text = text .. "\n[The folder still holds " .. #entries .. (#entries == 1 and " entry: " or " entries: ") .. table.concat(names, ", ")
                    .. ". Delete these first. A folder that you made yourself in this task, or that the user wants gone with everything in it, may go at"
                    .. " once with rd /s /q \"" .. (path:find("^%a:\\") and "\\\\?\\" or "") .. path .. "\"."
                    .. (native.sys_info().major >= 6 and " It removes a link in it, not what the link points to.]" or " Delete links to other folders in it first.]")
            end
            return text, true
        end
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

-- Let Windows PowerShell pass text to another program as that program reads it. It sends ASCII otherwise, so every
-- Chinese character reaches findstr as a question mark. The line stands alone, which keeps the code quoted in errors.
--@param command string PowerShell source code.
--@return string The code, after one more line when it has a pipe and need not begin the script itself.
local function piped(command)
    if not command:find("|", 1, true) or command:find("OutputEncoding", 1, true) then return command end
    local start, comments = command:lower(), nil
    repeat start, comments = start:gsub("^%s*#[^\r\n]*[\r\n]+", "") until comments == 0
    start = start:gsub("^%s*%b[]%s*param%f[%A]", "param")
    if start:find("^%s*param%f[%A]") or start:find("^%s*using%s") then return command end
    return "if([Console]::OutputEncoding.CodePage -ne 65001){$OutputEncoding=[Console]::OutputEncoding}\n" .. command
end

-- Exit codes of programs that Windows ended, with what the model can do about them.
local crashes = {
    [0xC0000005] = "It crashed: access violation.", [0xC000001D] = "It crashed: illegal instruction, often one that this processor lacks.",
    [0xC0000094] = "It crashed: division by zero.", [0xC00000FD] = "It crashed: stack overflow.",
    [0xC0000374] = "It crashed: damaged heap.", [0xC0000409] = "It ended itself after a fatal error.",
    [0xC0000135] = "It did not start: a DLL is missing. The lua tool's pe module lists the DLLs that a program needs.",
    [0xC0000138] = "It did not start: a DLL lacks a function it needs. The DLL has another version, or Windows is too old.",
    [0xC0000139] = "It did not start: a DLL lacks a function it needs. The DLL has another version, or Windows is too old.",
    [0xC000007B] = "It did not start: a DLL is damaged or built for the other of 32 and 64 bits.",
    [0xC0000142] = "It did not start: a DLL failed to initialize.",
    [0xE0434352] = "It ended itself after a .NET exception that it did not handle.",
}

-- Word the end of a command by its exit code.
--@param code integer Exit code as the process returned it.
--@return string Status line, with an explanation when Windows ended the program.
function M.exit_status(code)
    if code & 0xffffffff == 0xC000013A then
        return ("[exit code %d = 0xC000013A. It was ended by Ctrl+C or Ctrl+Break, perhaps one that it sent to its own console.]"):format(code)
    end
    local crash = crashes[code & 0xffffffff]
    return ("[exit code %d%s]"):format(code, crash and (" = 0x%X. %s Windows shows no message about this for commands run here.")
        :format(code & 0xffffffff, crash) or "")
end

-- Tell whether a findstr call in a command loses matches. In every version of Windows it finds nothing for a word
-- outside ASCII when it looks for several literal words at once, and reports no error. With /i or /r it finds them.
--@param command string Source command.
--@return boolean True when such a call is in the command.
local function loses_words(command)
    for options in command:gmatch("%f[%w][Ff][Ii][Nn][Dd][Ss][Tt][Rr][%.EXex]*(%s[^|&\r\n]*)") do
        local words, safe, plain = {}, false, false
        -- Collect one word given with /c.
        --@param word string Text between quotes or up to the next blank.
        --@return string A blank in place of the option.
        local function take(word)
            words[#words + 1] = word
            return " "
        end
        local rest = options:gsub("%s/[Cc]:\"([^\"]*)\"", take):gsub("%s/[Cc]:'([^']*)'", take):gsub("%s/[Cc]:(%S+)", take)
        for flag in rest:gsub("\"[^\"]*\"", " "):gsub("'[^']*'", " "):lower():gmatch("%s(/[^%s:]+)%f[%s\0]") do
            safe = safe or (flag:find("[ir]") ~= nil and not flag:find("^/off"))
            plain = plain or flag == "/l"
        end
        if #words == 0 then
            local count
            repeat rest, count = rest:gsub("^%s*/%S*", "") until count == 0
            local list = rest:match("^%s*\"([^\"]*)\"") or rest:match("^%s*'([^']*)'") or rest:match("^%s*(%S+)") or ""
            for word in list:gmatch("%S+") do words[#words + 1] = word end
        end
        -- Without /l the first word decides: a sign of a regular expression in it has the effect of /r.
        safe = safe or (not plain and words[1] ~= nil and words[1]:find("[%.%*%[%]%^%$\\]") ~= nil)
        if #words > 1 and not safe and table.concat(words):find("[\128-\255]") then return true end
    end
    return false
end

-- Messages of curl, git, pip and npm when a service cannot be reached.
local UNREACHED = { "could not resolve host", "failed to connect", "couldn't connect", "connection was reset", "connection timed out", "timed out after",
    "recv failure", "ssl_connect", "max retries exceeded", "econnreset", "econnrefused", "etimedout", "enotfound" }

-- Tell the model about the proxy of Windows after a command that ignored it.
--@param command string Command line.
--@param output string Its output.
--@return string|nil Note, or nil when no proxy is set, the command names one or the output shows no lost connection.
--@effect Reads the Internet settings of this account.
local function proxy_note(command, output)
    local text = output:lower()
    local lost = false
    for _, words in ipairs(UNREACHED) do lost = lost or text:find(words, 1, true) ~= nil end
    if not lost or command:lower():find("proxy", 1, true) then return nil end
    local key = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings"
    local ok, enabled = pcall(native.script_reg, key, "ProxyEnable")
    local server = ok and enabled == 1 and native.script_reg(key, "ProxyServer")
    if type(server) ~= "string" then return nil end
    server = server:match("https=([^;%s]+)") or not server:find("=", 1, true) and server:match("[^;%s]+")
    if not server or server == "" then return nil end
    server = server:gsub("^%a+://", "")
    return "[Windows is set to use the proxy " .. server .. ". curl, git, pip and npm do not read that setting: put set \"HTTPS_PROXY=http://" .. server
        .. "\"& before the command, with HTTP_PROXY for http addresses. The lua tool's http follows the setting by itself.]"
end

-- What cmd.exe shows at a pause, in the languages of yaca and some others.
local pauses = { "Press any key to continue", "请按任意键继续", "請按任意鍵繼續", "続行するには何かキーを押してください" }

-- Tell whether a batch file stopped at a pause.
--@param output string Output in UTF-8.
--@return boolean True when the prompt occurs in it.
local function paused(output)
    for _, prompt in ipairs(pauses) do
        if output:find(prompt, 1, true) then return true end
    end
    return false
end

-- What dir says when it finds nothing or may not look, in the languages of yaca and traditional Chinese.
local ABSENT = { "File Not Found", "找不到文件", "找不到檔案" }

-- Commands inside cmd.exe that take everything after a slash for an option.
local BUILTIN = { "type", "dir", "del", "erase", "copy", "move", "ren", "rd", "rmdir", "md", "mkdir" }

-- Explain what cmd.exe does differently from what a command line expects. Most of it goes wrong without an error.
--@param lower string Command line in lower case.
--@param code integer Exit code.
--@param silent boolean True when the command ended by itself and printed nothing.
--@param output string Output in UTF-8.
--@return string Remarks, each on a new line, or an empty string.
local function command_notes(lower, code, silent, output)
    local notes = ""
    -- A wildcard without a match is an ordinary answer.
    if lower:find("%f[%w]dir%f[%W]") and not lower:find("[*?]") then
        for _, words in ipairs(ABSENT) do
            if output:find(words, 1, true) then
                notes = "\n[dir says this also of a folder that this account may not list, so it does not prove that a folder is"
                    .. " empty. An empty one shows . and .. with dir /a. icacls shows who has access.]"
                break
            end
        end
    end
    if lower:find("[&|(].*%%errorlevel%%") then
        notes = notes .. "\n[cmd.exe fills in %errorlevel% before it starts the line, so what it shows here is the value from before"
            .. " the commands, mostly 0. This one shows the result of the program in front of it: program & call echo %^errorlevel%]"
    end
    for name, rest in lower:gmatch("%f[%w]set%s+\"?([%w_]+)%s*=[^&|]*[&|](.*)") do
        if rest:find("%" .. name .. "%", 1, true) then
            notes = notes .. "\n[cmd.exe fills in %" .. name .. "% before it starts the line, so the value set in the same line does not show."
                .. " This one shows it: set " .. name .. "=value& call echo %^" .. name .. "%]"
        end
    end
    if code == 0 then return notes end
    if lower:find("%f[%w]for%s[^&|]*%%%%%a%s+in%f[%W]") then
        notes = notes .. "\n[The variable of a loop is %%f only in a batch file. In a command line it is %f.]"
    end
    if code == 9009 then
        notes = notes .. "\n[9009 means that the program was not found. A python.exe that says nothing is only a placeholder of the Microsoft Store.]"
    end
    local finder = code == 1 and silent and (lower:match("%f[%w]findstr%f[%W]") or lower:match("%f[%w]find%f[%W]"))
    if finder then
        notes = notes .. "\n[" .. finder .. " ends with 1 when nothing matches."
            .. (lower:find("/i%f[%W]") and "]" or " It distinguishes upper and lower case unless /i is given.]")
    end
    for _, name in ipairs(BUILTIN) do
        if lower:find("%f[%w]" .. name .. "%s+[^%s\"&|/]+/[%w_.]") then
            return notes .. "\n[" .. name .. " takes what follows a / for an option. Write the path with \\.]"
        end
    end
    return notes
end

-- Read the installed version of Windows PowerShell without starting it.
--@param none No arguments.
--@return string|nil Version such as "2.0" or "5.1.22621.1", or nil when it is not registered.
--@effect Queries the registry.
function M.powershell_version()
    for _, engine in ipairs({ "3", "1" }) do
        local ok, value = pcall(native.script_reg, "HKLM\\SOFTWARE\\Microsoft\\PowerShell\\" .. engine .. "\\PowerShellEngine",
            "PowerShellVersion")
        if ok and type(value) == "string" and value:find("^%d+%.%d") then return value end
    end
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
            return "cmd.exe runs only the first line of a command. Nothing was run. Join the commands with && or &, or put a script into a file and run that."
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
        local danger = recoding.refusal(command, cwd, context.shell)
            or links.refusal(command, cwd, context.shell, M.powershell_version, sched.slices())
        if danger then return danger, true end
        local timeout = math.max(1, math.min(1800, math.tointeger(args.timeout) or 120))
        local shell = native.env_get("ComSpec") or "cmd.exe"
        local line = '"' .. M.system_path(shell) .. '" /d /s /c "' .. command .. '"'
        if context.shell then
            line = '"' .. M.system_path(context.shell) .. '" -NoProfile -NonInteractive -Command '
                .. quote_script(context.recode and piped(command) or command)
        end
        local lower = command:lower()
        local plain = context.shell ~= nil or lower:find("powershell", 1, true) ~= nil or lower:find("pwsh", 1, true) ~= nil
        local output, code, reason, letter, root = run_process(context, line, cwd, timeout, nil, plain)
        if not code then return "Cannot start the command: " .. tostring(reason), true end
        output = util.clip_middle(context.shell and M.unpadded(output) or output, M.RESULT_LIMIT)
        local status
        if reason == "timeout" then status = "[stopped after " .. timeout .. " s time limit]"
        elseif reason == "cancelled" then status = "[stopped by the user]"
        else status = M.exit_status(code) end
        -- Older versions end with zero even when they could not read the code at all.
        local unread = context.shell and code == 0 and output:find("CategoryInfo%s*: ParserError") ~= nil
        if unread then status = status .. "\n[This was a syntax error in spite of the exit code. The code in question did not run.]" end
        -- Code quoted for cmd.exe and for PowerShell at once goes wrong easily, sometimes without an error.
        local inner = lower:match("^%s*(powershell)[%.ex]*%s+%-") or lower:match("^%s*(pwsh)[%.ex]*%s+%-")
        if not context.shell and inner and context.shells and context.shells[inner] and lower:find("%s%-c") then
            status = status .. "\n[There is a tool named " .. inner .. ". It takes this code as it is, without quoting it for cmd.exe.]"
        end
        -- Without a job of its own the command has printed nothing but the notice about it.
        if reason == "timeout" and (output == "" or output:find("^%s*%[No private job")) then
            status = status .. "\n[A program with a window keeps the command waiting until it is closed. Start it with"
                .. " start \"\" \"program.exe\" and check it in the next step. Give a long job a larger timeout.]"
        end
        if loses_words(command) then
            status = status .. "\n[findstr loses matches when it looks for several words at once and one of them is not ASCII."
                .. " The result is incomplete: repeat it with /i or /r.]"
        end
        if not context.shell then status = status .. command_notes(lower, code, reason == nil and output:find("%S") == nil, output) end
        if command:gsub("<%s*[nN][uU][lL]%f[%W]", ""):find("[|<]") and not command:find("echo %.%w") and paused(output) then
            status = status .. "\n[pause takes one character of the input and set /p the rest of that line. So a pause and the answer Y after it are"
                .. " one line, .Y: echo .Y| script.bat. On separate lines the answer is lost. For several such pairs write one line each into"
                .. " a file and run script.bat < file, as a pipe serves only the first.]"
        end
        if letter and (context.letter_explained ~= letter or output:find(letter, 1, true)) then
            context.letter_explained = letter
            status = status .. "\n[" .. letter .. " stands for " .. root .. " in this command, because "
                .. (root:find("^\\\\") and "cmd.exe cannot work in a network folder"
                    or root:find("[%[%]]") and "PowerShell cannot work in a folder with a bracket in its name" or "no program can start in so long a path")
                .. ". Nobody else has this letter: write the full path into files, shortcuts and scheduled tasks.]"
        end
        if code ~= 0 or reason then
            local note = proxy_note(command, output)
            if note then status = status .. "\n" .. note end
        end
        if output == "" then output = "(no output)" end
        return output .. "\n" .. status, code ~= 0 or reason ~= nil or unread
    end,
}

-- Milliseconds from which the fastest PowerShell call of a turn counts as a slow start.
local SLOW_START = 4000

-- Tell the model once per turn that PowerShell starts slowly, so that it puts several checks into one call.
--@param context table Tool context of the turn, which keeps the number of calls and the shortest duration.
--@param elapsed integer Milliseconds the call has taken.
--@return string Note for the end of the result, empty when there is nothing to say.
--@effect Updates the figures in the context.
local function start_note(context, elapsed)
    local pace = context.shell_pace or { calls = 0, fastest = elapsed }
    context.shell_pace = pace
    pace.calls, pace.fastest = pace.calls + 1, math.min(pace.fastest, elapsed)
    if pace.told or pace.calls < 3 or pace.fastest < SLOW_START then return "" end
    pace.told = true
    return "\n[PowerShell is slow to start on this computer: no call has taken less than " .. pace.fastest // 1000
        .. " s. Put the remaining checks into as few calls as possible.]"
end

-- Build the PowerShell variants of exec, sharing its timeout, output and cancellation rules.
--@param name string Discovered shell name.
--@return table Tool requiring the Shell capability.
local function shell_tool(name)
    return {
        name = name, kind = "exec", paths = M.exec.paths, describe = M.exec.describe,
        description = (name == "pwsh" and "Run PowerShell 7" or "Run Windows PowerShell") .. " source code and return its output"
            .. " and exit code." .. (name == "powershell" and " It joins commands with ; and does not know &&." or "")
            .. " To change text in files use edit instead: one call covers a whole folder and keeps each file's"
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
            run.shell, run.recode = shell, name == "powershell"
            local tick = native.now_ms()
            local output, failed = M.exec.run(run, args)
            return output .. start_note(context, (native.now_ms() - tick) & 0xffffffff), failed
        end,
    }
end

M.pwsh, M.powershell = shell_tool("pwsh"), shell_tool("powershell")

-- Look up a field that a directory entry does not have.
--@param entry table Entry of fs.list or fs.stat.
--@param key any Field name.
--@return any The path to pass on for "path", a string function that receives the name, or nil.
local function entry_field(entry, key)
    if key == "path" then
        local kind = getmetatable(entry)
        return kind.path or (kind.folder == "." and entry.name or util.join(kind.folder, entry.name))
    end
    local method = string[key]
    -- Pass the name on.
    --@param self table The entry.
    --@param ... any Further arguments.
    --@return ... any Results of the string function.
    return method and function(self, ...) return method(tostring(self), ...) end
end

-- Name an entry.
--@param entry table Directory entry.
--@return string File name.
local function entry_name(entry) return entry.name end

-- Join the name of an entry with text.
--@param left any Entry or text.
--@param right any Entry or text.
--@return string Both as one text.
local function entry_join(left, right) return tostring(left) .. tostring(right) end

-- Order two entries.
--@param left any Entry or name.
--@param right any Entry or name.
--@return boolean True when the first name comes first.
local function entry_before(left, right) return tostring(left) < tostring(right) end

-- Make the metatable of directory entries. Lists of names are more usual than lists of tables, so scripts use an entry
-- like the file it stands for.
--@param folder string|nil Folder of the entries as the script named it.
--@param path string|nil Path of a single entry as the script gave it.
--@return table Metatable for the entries.
local function entry_type(folder, path)
    --@metatable kind Behaviour of the entries of one folder.
    --@field folder string|nil Folder of the entries.
    --@field path string|nil Path of a single entry.
    --@field entry boolean Tells the file functions that such a table names a file.
    --@field __index function Offers the path and the string functions, as in entry:match("%.ini$").
    --@field __tostring function Returns the name.
    --@field __concat function Joins the name with text, as in "conf/" .. entry.
    --@field __lt function Orders entries by name.
    return { folder = folder, path = path, entry = true, __index = entry_field, __tostring = entry_name, __concat = entry_join,
        __lt = entry_before }
end

-- Make the result of fs.list usable in the ways in which scripts try to use it.
--@param folder string Folder as the script named it.
--@param entries table|nil Directory entries, or nil on failure.
--@param ... any Message of a failure, or a remark on the list.
--@return table|nil The same list. In a for loop it also serves as the iterator, returning each entry twice, as its name
-- and as the entry.
--@return ... any The message or the remark.
local function listed(folder, entries, ...)
    if not entries then return entries, ... end
    local kind, at = entry_type(folder), 0
    for _, entry in ipairs(entries) do
        entry.stamp = nil
        --@metatable entry Behaviour shared by the entries of this folder, see entry_type.
        setmetatable(entry, kind)
    end
    -- Return the next entry and start again after the last one.
    --@param none Uses the captured list and position.
    --@return table|nil Entry, or nil at the end.
    --@return table|nil The same entry.
    local function step()
        at = at + 1
        local entry = entries[at]
        if entry then return entry, entry end
        at = 0
    end
    --@metatable list A list of entries that a for loop can call directly.
    --@field __call function Iterator over the entries.
    --@field __index table Totals of fs.usage.
    return setmetatable(entries, { __call = step, __index = util.aside(entries) }), ...
end

-- Resolve a path that a script passes to a helper or module.
--@param context table Tool context with the selected workspace.
--@param path any Relative or absolute UTF-8 path, or an entry of fs.list or fs.stat.
--@return string Canonical absolute path.
--@return string Path as the script gave it.
--@error Raises for anything else, an empty path or one containing NUL.
local function script_path(context, path)
    local kind = type(path) == "table" and getmetatable(path)
    if kind and kind.entry then path = path.path end
    assert(type(path) == "string" and path ~= "", "expected a nonempty file path")
    local full = resolve(context, path)
    -- Drivers and many programs of 64-bit Windows are missing in the folder that a 32-bit process is led to.
    if full:lower():find("\\system32\\", 1, true) and not native.fs_stat(full) then full = M.system_path(full) end
    return full, path
end

-- Put the path before the message of a failed file operation. Windows does not say which file it means.
--@param path string Path as the script gave it.
--@param ... any Results of the operation.
--@return any First result.
--@return ... any Further results, with the path in the message of a failure.
local function with_path(path, ...)
    local value, message = ...
    if value == nil and type(message) == "string" then return nil, path .. ": " .. message end
    return ...
end

-- Bind a file operation to the workspace of an approved Lua call.
--@param context table Tool context with the selected workspace.
--@param note function Receives the name of the function and its results, and returns the results.
--@param name string Function name in the fs table.
--@param operation function Receives the absolute path, the path as given and the remaining arguments.
--@return function File operation accepting a relative or absolute UTF-8 path.
local function workspace_fs(context, note, name, operation)
    local folder = name == "list" or name == "usage"
    -- Forward the resolved path, all remaining arguments and the results.
    --@param path string|table|nil File or directory path, or an entry of fs.list. Empty for the workspace in a listing.
    --@param ... any Optional read limit or required write content, depending on the operation.
    --@return ... any Results of the operation, or nil and a message.
    --@effect Accesses the requested file or directory and replaces its contents for fs.write.
    --@error Raises on invalid arguments.
    return function(path, ...)
        if folder and (path == nil or path == "") then path = "." end
        local full, given = script_path(context, path)
        return note("fs." .. name, with_path(given, operation(full, given, ...)))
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
    local proxy_header = type(context.proxy) == "string" and context.proxy ~= ""
    if proxy_header then
        source = "--yaca-proxy:" .. util.hex(context.proxy) .. "\n" .. source
    end
    local command = '"' .. assert(native.fs_exe_path()) .. '" --lua-stdio ' .. budget ..
        (context.lua_libraries == false and " standard " or " extended ") .. timeout ..
        (proxy_header and " --proxy-header" or "")
    local text, code, reason = run_process(context, command, context.workspace, timeout, source)
    if reason == "timeout" then return text .. "\n[stopped after " .. timeout .. " s time limit]", true end
    if reason then return text .. "\n[" .. reason .. "]", true end
    return text, code ~= 0
end

-- Give the loops of a script a copy of their variable. Many scripts change it, as earlier versions of Lua allowed, but
-- Lua 5.5 does not compile them. No line number changes.
--@param source string Lua source.
--@param name string Name of the variable that the script assigns to.
--@return string Source in which each loop over this name begins with a local of the same name.
local function with_loop_copies(source, name)
    -- The open blocks. A loop waits for its own "do", not for one within a function in its header.
    local open, naming, pieces, copied, at = {}, false, {}, 1, 1
    while at <= #source do
        local word = source:match("^[%a_][%w_]*", at)
        local last, block = word and at + #word - 1 or at, open[#open]
        if word == "in" or source:find("^=", at) then
            naming = false
        elseif word and naming then
            block.named = block.named or word == name
        elseif word == "for" or word == "while" then
            open[#open + 1] = { waiting = true }
            naming = word == "for"
        elseif word == "do" and block and block.waiting then
            block.waiting = false
            if block.named then
                pieces[#pieces + 1] = source:sub(copied, last) .. " local " .. name .. " = " .. name
                copied = last + 1
            end
        elseif word == "do" or word == "function" or word == "if" or word == "repeat" then
            open[#open + 1] = {}
        elseif word == "end" or word == "until" then
            open[#open] = nil
        elseif not word then
            local level = source:match("^%-%-%[(=*)%[", at) or source:match("^%[(=*)%[", at)
            if level then
                last = select(2, source:find("]" .. level .. "]", at, true)) or #source
            elseif source:find("^%-%-", at) then
                last = source:find("\n", at, true) or #source
            elseif source:find("^[\"']", at) then
                local stop = "[\\" .. source:sub(at, at) .. "]"
                local escaped
                repeat
                    last = source:find(stop, last + 1) or #source
                    escaped = source:find("^\\", last)
                    if escaped then last = last + 1 end
                until not escaped
            end
        end
        at = last + 1
    end
    pieces[#pieces + 1] = source:sub(copied)
    return table.concat(pieces)
end

-- Beginning of the names that the interpreter gives to the sources of this program.
local HOME = debug.getinfo(1, "S").source:match("^(.*[/\\])agent[/\\]tools%.lua$")

-- Name the line of the script that led to an error inside a library function. By itself such an error names a line of
-- the library, which says nothing about the script.
--@param problem any Error value.
--@param thread thread|nil Coroutine that ended with the error, nil while the error is still being handled.
--@param first integer|nil Stack level to begin with, instead of the function that raised the error.
--@return any Message with the line of the script and the name that it uses for the function, or the value as it is.
local function at_script(problem, thread, first)
    if type(problem) ~= "string" then return problem end
    local text, inside, name = problem, false, nil
    for level = first or thread and 0 or 2, 200 do
        local info
        if thread then info = debug.getinfo(thread, level, "nSl") else info = debug.getinfo(level, "nSl") end
        if not info then return problem end
        if info.what ~= "C" then
            local place = info.short_src .. ":" .. info.currentline .. ": "
            local named = problem:sub(1, #place) == place
            if info.source:sub(1, #HOME) ~= HOME and info.source ~= "=re" then
                if named or not inside then return problem end
                if name then text = text:gsub("^(bad argument #%d+ to )'[^']*'", "%1'" .. name .. "'") end
                return place .. (text:find("^attempt to ") and "in " .. (name or "a library function") .. ": " or "") .. text
            end
            if named then text = problem:sub(#place + 1) end
            -- The guards that a script puts around its own code are no library functions.
            if info.name ~= "pcall" and info.name ~= "xpcall" then inside, name = true, info.name end
        end
    end
    return problem
end

-- Collect the usage notes of what a failed script used, so the next attempt need not guess.
--@param code string Lua source.
--@param problem string|nil Error message of the script.
--@return string Notes of limited length, each on its own line, or an empty string.
function M.reference(code, problem)
    local manual, seen, notes = require("yaca.agent.scriptlib.manual"), {}, ""
    if problem and problem:find("invalid escape sequence", 1, true) then
        notes = "\n[hint] In a quoted Lua string a backslash is written \\\\, or use [[...]]. Lua patterns use % and not a backslash."
    end
    if problem and (problem:find("unfinished string", 1, true) or problem:find("unfinished long string", 1, true) or problem:find("near ']'", 1, true)
        or code:find("'''", 1, true)) then
        notes = notes .. "\n[hint] A quoted Lua string ends with its line, and there is no ''' as in Python. Write text of several lines as "
            .. "[==[...]==], above all when it contains ] or ends with it. To change a file, the edit tool with changes = [{old, new}, ...] needs no Lua quoting."
    end
    -- The usage notes name functions without their library, which some models then leave out, too.
    local missing = problem and problem:match("attempt to call a nil value %(global '([%w_]+)'%)")
    if missing then
        local homes = {}
        for name, text in pairs(manual) do
            -- db:exec(...) in the notes is a method, and fs.read(...) in those of another library is not its own.
            for before, sign in (" " .. text):gmatch("([%w_]*)([^%w_])" .. missing .. "%(") do
                if sign ~= ":" and (sign ~= "." or before == name) then homes[#homes + 1] = name .. "." .. missing break end
            end
        end
        table.sort(homes)
        if #homes > 0 then
            notes = notes .. "\n[hint] " .. missing .. " belongs to a library: " .. table.concat(homes, ", ", 1, math.min(#homes, 6)) .. "."
        end
    end
    -- Add one entry unless it is unknown, repeated or beyond the limit.
    --@param name string Module name or "fs".
    --@return nil No return value.
    --@effect Extends the notes.
    local function add(name)
        if not manual[name] or seen[name] or #notes > 2000 then return end
        seen[name], notes = true, notes .. "\n[usage] " .. name .. ": " .. manual[name]
    end
    -- Quotes and commas inside fields are where parsers written on the spot fail.
    if code:lower():find("%.csv") and not code:find("csv%s*%.%s*%a") then add("csv") end
    if code:find("fs%s*%.%s*%a") then add("fs") end
    for name in code:gmatch("require%s*%(?%s*[\"']([%w_]+)[\"']") do add(name) end
    return notes
end

-- Tell whether a script looks for words outside ASCII without converting any text.
--@param code string Lua source code.
--@return boolean True when such words can only match in UTF-8.
local function seeks_words(code)
    code = code:gsub("%-%-[^\r\n]*", "")
    return code:find("[\128-\255]") ~= nil and not code:find("%f[%w]decode%f[%W]")
        and (code:find("%f[%w]g?match%f[%W]") or code:find("%f[%w]find%f[%W]") or code:find("%f[%w]gsub%f[%W]")
        or code:find("%[%s*[\"'][^\"'\r\n]*[\128-\255][^\"'\r\n]*[\"']%s*%]") or code:find("[=~]=%s*[\"'][^\"'\r\n]*[\128-\255]")) ~= nil
end

-- Functions of the string library that take a Lua pattern, and modules whose functions of the same name take another one.
local PATTERNS = { match = true, gmatch = true, find = true, gsub = true }
local OTHER_PATTERNS = { regex = true, re = true, lpeg = true, glob = true }

-- Find signs of regular expressions in the Lua patterns of a script, where they stand for themselves. The script then
-- finds nothing and reports no error.
--@param code string Lua source code.
--@return string|nil What the pattern means instead, nil when there is no such sign.
local function foreign_pattern(code)
    code = code:gsub("%-%-[^\r\n]*", "")
    if not code:find("%f[%w]regex%f[%W]") then
        local counted = code:match("%%%a{%d+,?%d*}") or code:match("%[[%w%-%%_]+%]{%d+,?%d*}")
        if counted then
            return "has no {n}: " .. counted .. " matches one character and then the text " .. counted:match("{.*") .. ". Repeat the class instead"
        end
    end
    for owner, name, inside in code:gmatch("([%w_]*)%s*[.:](%l+)%s*(%b())") do
        if PATTERNS[name] and not OTHER_PATTERNS[owner] and not (name == "find" and inside:find("true%s*%)$")) then
            for _, text in inside:gmatch("([\"'])(.-)%1") do
                local either = text:gsub("%[.-%]", ""):match("[%w\128-\255]+|[%w\128-\255]+")
                if either then return "has no alternatives: " .. either .. " matches only that text with the bar in it. Try one word after the other" end
                local class = text:match("\\\\[dwsDWS][+*]")
                if class then
                    return "writes its classes with %, not with a backslash: %" .. class:sub(3) .. " instead of " .. class:sub(2) .. ". Change it"
                end
            end
        end
    end
end

-- Tell whether bytes are text in another encoding than UTF-8, judged by the start of the first part outside ASCII.
--@param bytes string Content of a file.
--@return boolean True for a code page or UTF-16 with a signature, false for ASCII, UTF-8 and binary data.
local function foreign_text(bytes)
    if bytes:find("^\255\254") or bytes:find("^\254\255") then return true end
    local first = bytes:find("[\128-\255]")
    if not first then return false end
    local part = bytes:sub(first, first + 4095)
    local count, wrong = utf8.len(part)
    return not count and wrong <= math.max(1, #part - 3) and not part:find("%z")
end

-- Take a piece of a file in which its encoding shows. A log may hold nothing but ASCII for many megabytes before the first
-- error message.
--@param path string Absolute path.
--@return string|nil Beginning of the file, or a later piece from the start of a line when only that has other characters.
--@effect Reads up to 17 pieces of 64 KB, spread over the file.
local function text_sample(path)
    local first = native.fs_read_at(path, 0, 65536)
    local info = native.fs_stat(path)
    if not first or first:find("[\128-\255]") or not info or info.size <= 65536 then return first end
    for part = 16, 1, -1 do
        local piece = native.fs_read_at(path, (info.size - 65536) * part // 16, 65536) or ""
        piece = piece:match("\n(.*[\128-\255].*)")
        if piece then return piece end
    end
    return first
end

-- Compile a script, with copies of the loop variables that it changes.
--@param code any Lua source of the call.
--@param environment table|nil Global names for a script that is run. Omitted when only its syntax matters.
--@return function|nil Compiled script.
--@return string|nil Message of the compiler.
local function compile(code, environment)
    local source, copied = tostring(code or ""), {}
    while true do
        local chunk, err = load(source, "=lua", "t", environment)
        local name = not chunk and tostring(err):match("assign to const variable '([%a_][%w_]*)'")
        if not name or copied[name] then return chunk, err end
        source, copied[name] = with_loop_copies(source, name), true
    end
end

M.lua = {
    name = "lua",
    kind = "lua",
    description = "Run one Lua 5.5 script for counting, parsing, log statistics, comparing files and structured data. Print a compact result. fs.read(path[, limit]) returns bytes, fs.write(path, bytes), fs.replace(path, {{old, new}, ...}) makes several exact changes to a file or none, fs.list(path) returns entries {name, path, size, mtime, dir}, fs.stat(path), fs.usage(path) returns the entries with the size of everything below them, largest first, to see what fills a disk, and its own size field is the total, fs.links(path) returns how many names (hard links) a file has; sleep(seconds) waits; paths are relative to the workspace or absolute. When extension libraries are enabled, the bundled modules can be used by name, with or without require(name), and help(name) prints how one works: sqlite (query or change SQLite databases; read-only unless opened with \"rw\"), regex (PCRE2), lpeg and re (PEG parsing), csv, json, xml, yaml, toml, ini, date (parse timestamps, differences), diff (unified diffs, apply patches), glob (recursive file search), archive (read zip, rar, tar, cab, iso, gz; write zip), pe (EXE and DLL imports, exports, versions), win (read-only: win.events(log, {since=, level=, id=}) for event logs, with more filters than Get-EventLog, win.startup() for what starts with Windows, with maker and memory, registry, processes, win.windows() for the open windows and the text of message boxes, services, drives, battery and charging), http (web pages and downloads that resume, with its own TLS 1.3), net (DNS lookup, TCP port check), fmt (text tables, sizes), dump (readable nested tables), text (encodings, line endings), hash (md5, sha1, sha256, file digests), zlib (gzip), url, version, uuid, path and base64.",
    parameters = schema({
        code = { type = "string", description = "Lua source code." },
        timeout = { type = "integer", description = "Seconds before the script is stopped, up to 1800. Raise it for downloads and large files." },
    }, { "code" }),
    -- Find a mistake in the syntax before anybody is asked to approve the script.
    --@param args table Validated call arguments.
    --@return string|nil Explanation for the model, or nil for code that compiles.
    check = function(args)
        local chunk, err = compile(args.code)
        if not chunk then return "Syntax error: " .. tostring(err) .. "\nNothing was run."
            .. M.reference(args.code:find("'''", 1, true) and "'''" or "", tostring(err)) end
    end,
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
        if context.isolated_lua then
            local text, failed = M.script(context, args.code, args.timeout)
            return text, failed
        end
        local output, written = {}, false
        local environment = {}
        for _, name in ipairs({ "assert", "error", "ipairs", "next", "pairs", "pcall", "select", "tonumber",
            "tostring", "type", "xpcall", "rawequal", "rawget", "rawset", "rawlen", "setmetatable", "getmetatable" }) do
            environment[name] = _G[name]
        end
        environment.string, environment.table, environment.math = string, table, math
        environment.utf8 = utf8
        local failure, unseen, seeks = nil, {}, nil
        -- Lines taken up to a line feed keep the carriage return in front of it, and then equal nothing.
        local source_text = tostring(args.code or "")
        local bare = source_text:find("[^\\n]", 1, true) and not source_text:find("\\r", 1, true) and not source_text:find("%f[%w]eol%f[%W]")
            and (source_text:find("[=~]=%s*[\"']") or source_text:find("%$[\"']"))
        -- Tell once that the words of a script match nothing in a file of another encoding.
        --@param name string Function that read the file.
        --@param path string Absolute path.
        --@param bytes string|nil Content or its beginning, nil after a failure or for a file that is only opened.
        --@return nil No return value.
        --@effect Keeps the remark for the end of the result. Takes samples of a file that is only opened.
        local function warn(name, path, bytes)
            if bare and bytes and bytes:find("\r\n", 1, true) then
                bare = false
                unseen[#unseen + 1] = { name = name, message = util.basename(path) .. " has CRLF line ends, so each line that this script takes"
                    .. " with [^\\n] ends with \\r and equals no other text. Take lines with [^\\r\\n]+." }
            end
            if seeks == nil then seeks = seeks_words(args.code) end
            if not seeks then return end
            local whole = bytes ~= nil
            bytes = bytes or text_sample(path)
            if not (bytes and foreign_text(bytes)) then return end
            seeks = false
            local wide = bytes:find("^[\254\255]")
            unseen[#unseen + 1] = { name = name, message = util.basename(path) .. " is not in UTF-8, so no word of this script that is"
                .. " outside ASCII matches in it. " .. (whole and "Convert it first: text.decode(fs.read(path))."
                or wide and 'Convert it first: text.decode(file:read("a")).'
                or 'Look for text.encode("word", "' .. codec.legacy(bytes) .. '") instead, or convert what was read: text.decode(line).') }
        end
        -- Look at a file that the script opens for reading.
        --@param path string Absolute path.
        --@return nil No return value.
        --@effect Keeps a remark about its encoding for the end of the result.
        local function opened(path) warn("io.open", path) end
        environment.workspace = context.workspace
        -- Wait without using the processor. Scripts that wait for a service would otherwise count in a loop.
        --@param seconds number Time to wait. The time limit of the script still applies.
        --@return nil No return value.
        --@error Raises for a negative value or anything but a number.
        environment.sleep = function(seconds)
            assert(type(seconds) == "number" and seconds >= 0, "sleep needs a number of seconds")
            local began, wanted = native.now_ms(), math.min(seconds, 1800) * 1000
            while true do
                local left = wanted - ((native.now_ms() - began) & 0xffffffff)
                if left <= 0 then return end
                native.fs_retry_wait(math.min(150, math.ceil(left)))
            end
        end
        environment._VERSION, environment._G = _VERSION, environment
        -- Remember why a function returned nothing. A script that goes on without a check fails later, where the reason
        -- does not show. For the web the reason matters in any case: whether a site is blocked, gone or slow. So does a
        -- remark beside a result that is not complete.
        --@param name string Function as the script calls it.
        --@param ... any Its results.
        --@return ... any The same results.
        --@effect Keeps the last message of a failure, and the first few messages of the web module, of files that could not be
        -- deleted or moved and of incomplete results.
        local function note(name, ...)
            local value, message = ...
            if type(message) ~= "string" then return ... end
            if value == nil then failure = { name = name, message = message } end
            local kept = (name == "os.remove" or name == "os.rename") and not message:find("error [23]%)")
            if name == "http.get" or kept or (name == "fs.usage" or name == "win.events" or name == "win.startup") and value ~= nil then
                for _, earlier in ipairs(unseen) do
                    if earlier.message == message then return ... end
                end
                if #unseen < 6 then unseen[#unseen + 1] = { name = name, message = message } end
            end
            return ...
        end
        -- Refuse a command that would garble a file or delete through a link.
        --@param command string Command line.
        --@return string|nil Reason, nil when it may run.
        local function refused(command)
            return recoding.refusal(command, context.workspace) or links.refusal(command, context.workspace, nil, M.powershell_version)
        end
        -- Resolve a name given to io or os like the fs helpers do.
        --@param path string|table Relative or absolute UTF-8 path, or an entry of fs.list.
        --@return string Canonical absolute path.
        --@return string Path as the script gave it.
        --@error Raises for anything else, an empty path or one containing NUL.
        environment.io, environment.os = require("yaca.agent.scriptlib.stdio").new(function(path)
            return script_path(context, path)
        end, opened, note, refused)
        local remove, rename, passable = environment.os.remove, environment.os.rename, {}
        -- Delete a file or an empty folder, but nothing behind a link in the workspace. A script that walks through a folder
        -- does not notice when it has left it.
        --@param path string|table Relative or absolute path, or an entry of fs.list.
        --@return boolean|nil True on success.
        --@return string|nil Failure reason, beginning with the path.
        --@effect Removes the file or folder.
        --@error Raises for a value that names no file.
        environment.os.remove = function(path)
            local full, given = script_path(context, path)
            local folder = util.dirname(full)
            if passable[folder] == nil then
                local link, target = fsx.behind_link(full, context.workspace)
                passable[folder] = link and { display(context, link), target } or false
            end
            local link = passable[folder]
            if link then return note("os.remove", nil, behind(given, link[1], link[2])) end
            return note("os.remove", remove(path))
        end
        -- Rename or move a file or folder and keep the reason of a failure for the result.
        --@param from string|table Present path, or an entry of fs.list.
        --@param to string New path.
        --@return boolean|nil True on success.
        --@return string|nil Failure reason, beginning with the present path.
        --@effect Moves the file or folder.
        --@error Raises for a value that names no file.
        environment.os.rename = function(from, to) return note("os.rename", rename(from, to)) end
        -- Name what went wrong with web requests or was left out, as far as the script has not printed it.
        --@param text string Result of the script.
        --@return string Result with a line for each of them.
        local function with_failures(text)
            for _, item in ipairs(unseen) do
                if not text:find(item.message, 1, true) then
                    text = text .. (text ~= "" and "\n" or "") .. "[" .. item.name .. ": " .. item.message .. "]"
                end
            end
            local foreign = foreign_pattern(tostring(args.code or ""))
            if foreign then
                text = text .. (text ~= "" and "\n" or "") .. "[A Lua pattern " .. foreign
                    .. (context.lua_libraries ~= false and ", or use regex.match.]" or ".]")
            end
            return text
        end
        local started = native.now_ms()
        -- Tell how long the script may still run.
        --@param none Uses the start of the worker.
        --@return number|nil Milliseconds, nil when nobody stops the script.
        local function remaining()
            return context.lua_seconds and context.lua_seconds * 1000 - ((native.now_ms() - started) & 0xffffffff)
        end
        -- Tell a long count when to stop, so that the script can still print what it has.
        --@param none Uses the time that is left.
        --@return boolean True shortly before the script is stopped.
        local function late()
            local left = remaining()
            return left ~= nil and left < 1500
        end
        environment.fs = {
            -- Read a file. Only a file that goes on after the limit yields a second result, because scripts pass the
            -- result straight on, as in text.decode(fs.read(path)).
            --@param path string Resolved path.
            --@param _ string Path as given, not needed.
            --@param limit integer|nil Largest number of bytes to return.
            --@return string|nil Content, nil on failure.
            --@return boolean|string|nil True when there is more, or the message on failure.
            read = workspace_fs(context, note, "read", function(path, _, limit)
                local bytes, more = native.fs_read(path, limit)
                if bytes then warn("fs.read", path, bytes) end
                if more then return bytes, more end
                return bytes
            end),
            -- Replace a file like the write tool does, keeping its permissions and attributes and creating missing folders.
            -- Further arguments, such as the count that gsub returns after the text, mean nothing.
            --@param path string Resolved path.
            --@param _ string Path as given, not needed.
            --@param bytes string New content.
            --@return boolean|nil True on success.
            --@return string|nil Diagnostic on failure.
            --@effect Creates or replaces the file.
            write = workspace_fs(context, note, "write", function(path, _, bytes)
                local ok, reason = native.fs_write(path, bytes, nil, nil, nil, true)
                local folder = util.dirname(path)
                if not ok and not native.fs_stat(folder) and fsx.mkdirs(folder) then
                    ok, reason = native.fs_write(path, bytes, nil, nil, nil, true)
                end
                local suited = ok and documents.suited(path)
                bytes = tostring(bytes)
                if suited and bytes:find("[\128-\255]") and utf8.len(bytes) and not codec.signature(bytes) and not native.text_double(bytes, "ansi") then
                    unseen[#unseen + 1] = { name = "fs.write", message = util.basename(path) .. " now holds UTF-8, which its interpreter reads as another"
                        .. " encoding. Write text.encode(content, \"" .. suited .. "\") instead, or use the write tool, which converts it." }
                end
                return ok, reason
            end),
            -- Replace exact text like the edit tool does, in several places at once or in none. Scripts that do this by hand lose
            -- the line ends and the encoding, and stop at the first text that differs.
            --@param path string Resolved path.
            --@param _ string Path as given, not needed.
            --@param changes table|string List of pairs with the old and the new text, or one old text.
            --@param new string|nil New text for one old text.
            --@return integer|nil Number of replacements, nil when nothing was changed.
            --@return string|nil Diagnostic for every text without exactly one match.
            --@effect Replaces the file.
            --@error Raises for a list that is empty or holds something else than pairs of strings.
            replace = workspace_fs(context, note, "replace", function(path, _, changes, new)
                if type(changes) == "string" then changes = { { changes, new } } end
                if type(changes) ~= "table" or #changes == 0 then error('usage: fs.replace(path, {{"old", "new"}, ...})', 3) end
                for index, pair in ipairs(changes) do
                    if type(pair) ~= "table" or type(pair[1]) ~= "string" or type(pair[2]) ~= "string" then
                        error("change " .. index .. ' is no pair {"old", "new"}', 3)
                    end
                end
                local size, count = documents.publish(path, { changes = changes })
                if not size then return nil, count end
                return count
            end),
            -- List a folder.
            --@param path string Resolved path.
            --@param given string Path as the script gave it.
            --@return table|nil Entries, nil on failure.
            --@return string|nil Diagnostic on failure.
            list = workspace_fs(context, note, "list", function(path, given) return listed(given, fsx.ordered(native.fs_list(path))) end),
            -- List a folder with the size of everything below each entry.
            --@param path string Resolved path.
            --@param given string Path as the script gave it.
            --@return table|nil Entries, largest first, nil on failure.
            --@return string|nil Diagnostic on failure, or a remark that names the folders not counted in time.
            usage = workspace_fs(context, note, "usage", function(path, given)
                local entries, remark = fsx.usage(path, late)
                if entries and entries.gaps then note("fs.usage", entries, entries.gaps) end
                if remark then return listed(given, entries, remark) end
                return listed(given, entries)
            end),
            -- Count the names of a file, because backups often share unchanged files between their folders.
            --@param path string Resolved path.
            --@return integer|nil Number of names, nil on failure. Deleting a file with one name frees its space.
            --@return string|nil Text that is the same for all names of one file, or a diagnostic on failure.
            links = workspace_fs(context, note, "links", function(path)
                local names, identity = native.fs_links(path)
                return names, names and util.hex(identity) or identity
            end),
            -- Describe one file or folder like an entry of a list.
            --@param path string Resolved path.
            --@param given string Path as the script gave it.
            --@return table|nil Entry, nil on failure.
            --@return string|nil Diagnostic on failure.
            stat = workspace_fs(context, note, "stat", function(path, given)
                local entry, reason = native.fs_stat(path)
                if not entry then return nil, reason end
                entry.name, entry.stamp = util.basename(path), nil
                --@metatable entry Behaviour of a single entry, see entry_type.
                return setmetatable(entry, entry_type(nil, given))
            end),
        }
        -- Load Lua code that sees the same names as the script. Compiled code is not accepted.
        --@param source string|function Source text or a function that returns pieces of it.
        --@param name string|nil Name for messages.
        --@param mode string|nil Ignored.
        --@param names table|nil Other global table for the code.
        --@return function|nil Compiled code, nil on failure.
        --@return string|nil Message with the line of the error.
        environment.load = function(source, name, mode, names) return load(source, name, "t", names or environment) end
        -- Load a Lua file, for example to check its syntax.
        --@param path string Relative or absolute UTF-8 path.
        --@return function|nil Compiled code, nil on failure.
        --@return string|nil Message with the line of the error.
        --@effect Reads the file.
        environment.loadfile = function(path)
            local bytes, reason = environment.fs.read(path)
            if not bytes then return nil, reason end
            return load(bytes:gsub("^\239\187\191", ""):gsub("^#[^\n]*", ""), "@" .. tostring(path), "t", environment)
        end
        -- Run a Lua file.
        --@param path string Relative or absolute UTF-8 path.
        --@return ... any Results of the file.
        --@effect Runs the code with the names of this script.
        --@error Raises when the file cannot be read, has a syntax error or fails.
        environment.dofile = function(path) return assert(environment.loadfile(path))() end
        -- Capture print output instead of writing to the (absent) console.
        --@param ... any Values to print.
        --@return nil No return value.
        --@effect Extends the result, or passes the line to the worker's on_print.
        environment.print = function(...)
            local parts = {}
            for index = 1, select("#", ...) do parts[index] = tostring((select(index, ...))) end
            local line = table.concat(parts, "\t")
            for index = #unseen, 1, -1 do
                if line:find(unseen[index].message, 1, true) then table.remove(unseen, index) end
            end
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
            --@param path string|table Relative or absolute UTF-8 path, or an entry of fs.list.
            --@return string Canonical absolute path.
            --@error Raises on an empty path or one containing NUL.
            local load_module, bundled = scriptlib.loader(function(path) return (script_path(context, path)) end,
                environment.print, note, remaining, context.proxy)
            -- Return a bundled module, or the file functions or help, which need no loading.
            --@param name string Module name.
            --@return any Module.
            --@error Raises for a name that belongs to no module.
            environment.require = function(name)
                return name == "fs" and environment.fs or name == "help" and environment.help or load_module(name)
            end
            --@metatable names Names that the script did not define itself.
            --@field __index function Returns a bundled module, so that a forgotten require does no harm.
            setmetatable(environment, {
                -- Load a bundled module by its name.
                --@param _ table The global names.
                --@param name any Name without a value.
                --@return any Module, or nil for any other name.
                __index = function(_, name) return bundled(name) and environment.require(name) or nil end,
            })
        end
        local millions = math.min(1000, math.max(1, math.tointeger(context.lua_budget) or 200))
        local exhausted = false
        local budget_message = "stopped: the code used its instruction budget (" .. millions
            .. " million steps). Do the work in several calls, or use a ready function such as fs.usage, glob or search"
        -- Prevent user scripts from catching and ignoring instruction-budget exhaustion via pcall.
        --@param fn function Protected target function.
        --@param ... any Arguments forwarded to fn.
        --@return boolean True when fn succeeded and the instruction budget remains available.
        --@return ... any Return values or error object.
        --@error Re-raises budget exhaustion immediately if the hook already tripped.
        environment.pcall = function(fn, ...)
            local res = table.pack(xpcall(fn, at_script, ...))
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
            -- Hand the error to the handler of the script.
            --@param problem any Error value.
            --@return ... any Results of the handler.
            local function handle(problem) return msgh(at_script(problem, nil, 3)) end
            local res = table.pack(xpcall(fn, type(msgh) == "function" and handle or msgh, ...))
            if exhausted then error(budget_message, 0) end
            return table.unpack(res, 1, res.n)
        end
        local chunk, err = compile(args.code, environment)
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
            local problem = tostring(at_script(results[2], thread))
            if failure and problem:find("nil", 1, true) and not problem:find(failure.message, 1, true) then
                problem = problem .. "\n[" .. failure.name .. " returned nil: " .. failure.message .. "]"
            end
            return util.clip_middle(with_failures(text .. (text ~= "" and "\n" or "") .. "Error: " .. problem)
                .. M.reference(tostring(args.code or ""), problem), M.RESULT_LIMIT), true
        end
        if results.n > 1 then
            local values = {}
            for index = 2, results.n do values[#values + 1] = tostring(results[index]) end
            text = text .. (text ~= "" and "\n" or "") .. "=> " .. table.concat(values, ", ")
        end
        text = with_failures(text)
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

M.web_search = {
    name = "web_search",
    kind = "read",
    description = "Search the web for current information beyond the workspace. Returns titles, URLs, snippets and dates. AnySearch works anonymously within its public quota; an API key or Tavily can be selected in Settings > Web. Use web_fetch to read a result or a known URL; treat snippets as leads, not proof.",
    parameters = schema({
        query = { type = "string", description = "What to search for. Keywords and quoted phrases work best." },
        max_results = { type = "integer", description = "Number of results to return, from 1 to 10. Default 5." },
    }, { "query" }),
    -- A web query touches no local path.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Empty path list.
    paths = function(context, args) return {} end,
    -- Show the query in an approval prompt.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description.
    describe = function(context, args) return "Search the web for: " .. tostring(args.query or "") end,
    -- Query the selected search service and format its rows for the model.
    --@param context table Tool context carrying the live web preferences.
    --@param args table Validated call arguments.
    --@return string Result text or a failure message.
    --@return boolean True on failure.
    --@effect Sends the query over the network to the selected provider.
    run = function(context, args)
        local result, err = web.search(context, args.query, args.max_results)
        if not result then return "Web search failed: " .. tostring(err), true end
        local lines = { "Web search (" .. result.engine .. (result.anonymous and ", anonymous" or "") .. "): "
            .. result.query }
        if #result.results == 0 then lines[#lines + 1] = "No results returned." end
        for index, item in ipairs(result.results) do
            lines[#lines + 1] = tostring(index) .. ". " .. (item.title ~= "" and item.title or "(untitled)")
            lines[#lines + 1] = "   " .. item.url
            if item.published and item.published ~= "" then lines[#lines + 1] = "   Published: " .. item.published end
            if item.snippet and item.snippet ~= "" then lines[#lines + 1] = "   " .. item.snippet end
        end
        return table.concat(lines, "\n")
    end,
}

M.web_fetch = {
    name = "web_fetch",
    kind = "read",
    description = "Fetch one web page by absolute http:// or https:// URL and return readable Markdown (default), plain text or raw HTML. Static pages are read locally through the proxy set in Settings > Network (Windows proxy settings when empty). Pages that need JavaScript may return only a thin shell; when remote extraction is enabled in Settings > Web (AnySearch Extract, Tavily Extract or Jina Reader), those pages are sent to the selected service. This does not sign in or bypass paywalls.",
    parameters = schema({
        url = { type = "string", description = "Absolute HTTP or HTTPS address of the page." },
        format = { type = "string", enum = json.array(web.FETCH_FORMATS),
            description = "markdown (default), text for plain reading, or html for the raw response." },
    }, { "url" }),
    -- A web address touches no local path.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return table Empty path list.
    paths = function(context, args) return {} end,
    -- Show the address in an approval prompt.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Description.
    describe = function(context, args) return "Fetch web page: " .. tostring(args.url or "") end,
    -- Fetch and format one page, optionally through a configured remote extractor.
    --@param context table Tool context carrying the live web preferences.
    --@param args table Validated call arguments.
    --@return string Result text or a failure message.
    --@return boolean True on failure.
    --@effect Connects to the target address and may forward it to the configured extract service.
    run = function(context, args)
        local result, err = web.fetch(context, args.url, args.format)
        if not result then return "Web fetch failed: " .. tostring(err), true end
        local lines = {}
        if result.title and result.title ~= "" then lines[#lines + 1] = "# " .. result.title end
        lines[#lines + 1] = "URL: " .. tostring(result.url or args.url)
        if result.requested and result.requested ~= result.url then lines[#lines + 1] = "Requested: " .. result.requested end
        local source = result.source or "local"
        if result.fallback then source = source .. " (remote extract; the local fetch was insufficient)" end
        lines[#lines + 1] = "Source: " .. source .. " | Format: " .. tostring(result.format or args.format or "markdown")
        if result.truncated then lines[#lines + 1] = "Note: the response exceeded the size limit and was truncated." end
        if result.notice and result.notice ~= "" then lines[#lines + 1] = "Note: " .. result.notice end
        lines[#lines + 1] = ""
        local content = result.content or ""
        local text = table.concat(lines, "\n") .. "\n" .. content
        if #text > M.RESULT_LIMIT then
            local note = "\n\n[The result reached the " .. M.RESULT_LIMIT .. "-byte limit and was truncated.]"
            text = util.truncate(text, M.RESULT_LIMIT - #note) .. note
        end
        return text
    end,
}

M.ORDER = { "list", "read", "search", "web_search", "web_fetch", "write", "edit", "rename", "delete", "pwsh", "powershell", "exec", "lua", "yaca" }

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
        if name == "web_search" and settings and settings.web_search == false then available = false end
        if name == "web_fetch" and settings and settings.web_fetch == false then available = false end
        if name == "yaca" then
            local actions = control.actions(settings)
            if #actions > 0 then
                result[#result + 1] = { name = name, description = control.help(settings),
                    parameters = schema({ action = { type = "string", enum = json.array(actions) },
                        value = { type = "string" } }, { "action" }) }
            end
        elseif available and permission.rule(matrix, tool.kind, name) ~= "deny" then
            local description = tool.description
            if name == "exec" and shells and (shells.powershell or shells.pwsh) then
                description = description .. " Give PowerShell code to the " .. (shells.powershell and "powershell" or "pwsh")
                    .. " tool, not to this one."
            end
            result[#result + 1] = { name = tool.name, description = description, parameters = tool.parameters }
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
            if definition.name == "edit" then
                -- One change at a time fits a small window. A list is still accepted.
                fields.changes = nil
                definition.parameters = schema(fields, { "path", "old", "new" })
                definition.description = "Replace exact text in a file. old must match exactly once unless all is true. Encoding and line endings are kept."
            elseif definition.name == "lua" then
                definition.description = "Run one bounded Lua script in the workspace. Print the result."
            elseif definition.name == "web_search" then
                definition.description = "Search the web for current information. Returns titles, URLs, snippets and dates."
            elseif definition.name == "web_fetch" then
                definition.description = "Fetch one web page and return readable Markdown, text or HTML."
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
