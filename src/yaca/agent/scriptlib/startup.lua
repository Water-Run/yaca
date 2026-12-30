--[[
Author: WaterRun
Date: 2026-12-29
File: startup.lua
Description: The lua tool's win.startup: lists what starts with Windows or at sign-in. Reads the Run keys of both registry views, the startup folders, the sign-in settings, apps of the store, automatic services and scheduled tasks with a start or sign-in trigger, together with the maker of each program, whether the entry is switched off and how much memory the program takes now. Changes nothing.
]]

local native = require("yaca.native")
local fsx = require("yaca.fsx")
local util = require("yaca.util")
local utf16 = require("yaca.agent.scriptlib.pe").utf16

local M = {}

local CURRENT = "Microsoft\\Windows\\CurrentVersion\\"
local SERVICES = "HKLM\\SYSTEM\\CurrentControlSet\\Services\\"
local WINLOGON = "Microsoft\\Windows NT\\CurrentVersion\\"
local TASK_BYTES = 262144
-- Apps of the store register what they start here. Their programs lie in folders closed to the user.
local APPS = "HKCU\\Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\CurrentVersion\\AppModel\\SystemAppData"

-- Read where a shortcut leads. Windows itself would search for a target that has moved, which is not wanted here.
--@param path string Path of the .lnk file.
--@return string|nil Target and arguments, nil for a shortcut without a stored path.
--@error Raises on a damaged file. The caller treats that like a missing target.
local function shortcut(path)
    local bytes = assert(native.fs_read(path, 65536))
    assert(string.unpack("<I4", bytes) == 76)
    local flags, at, target, texts = string.unpack("<I4", bytes, 21), 77, nil, {}
    if flags & 1 ~= 0 then at = at + 2 + string.unpack("<I2", bytes, at) end
    if flags & 2 ~= 0 then
        local size, header, kinds, _, base = string.unpack("<I4I4I4I4I4", bytes, at)
        if kinds & 1 ~= 0 then
            if header >= 36 then target = utf16(bytes:sub(at + string.unpack("<I4", bytes, at + 28), at + size - 1))
            else target = native.text_decode(bytes:match("^[^\0]*", at + base), "ansi") end
        end
        at = at + size
    end
    -- Name, relative path, working folder and arguments follow, each only if its bit is set.
    for _, bit in ipairs({ 4, 8, 16, 32 }) do
        if flags & bit ~= 0 then
            local count = string.unpack("<I2", bytes, at)
            local length = flags & 128 ~= 0 and count * 2 or count
            local text = bytes:sub(at + 2, at + 1 + length)
            texts[bit] = flags & 128 ~= 0 and utf16(text) or native.text_decode(text, "ansi")
            at = at + 2 + length
        end
    end
    -- Without a stored path the target may follow with variables, or be given from the folder of the shortcut.
    while not target and at + 8 <= #bytes do
        local size, mark = string.unpack("<I4I4", bytes, at)
        if size < 8 then break end
        if mark == 0xA0000001 then target = utf16(bytes:sub(at + 268, at + 787)) end
        at = at + size
    end
    if (not target or target == "") and (texts[8] or "") ~= "" then target = util.canonical(util.join(util.dirname(path), texts[8])) end
    if not target or target == "" then return nil end
    local arguments = texts[32]
    return (target:find(" ", 1, true) and '"' .. target .. '"' or target) .. (arguments and arguments ~= "" and " " .. arguments or "")
end

-- Replace variables such as %ProgramFiles% as Windows does at sign-in.
--@param text string Text of the registry or a task.
--@return string Text with the known variables replaced. A 32-bit process has other program folders than the user.
local function expand(text)
    -- Look up one variable.
    --@param name string Name between the percent signs.
    --@return string|nil Its value, nil to leave the text as it is.
    return (text:gsub("%%([%w_()]+)%%", function(name)
        local wider = ({ programfiles = "ProgramW6432", commonprogramfiles = "CommonProgramW6432" })[name:lower()]
        return wider and native.env_get(wider) or native.env_get(name)
    end))
end

-- Make the list.
--@param pe table The pe module, whose read takes an absolute path.
--@param all boolean True to include the services and tasks that belong to Windows.
--@return table Entries {kind, name, command, where, enabled} with display, state, delayed, runs, path, maker, about, memory,
-- missing and windows where they apply. The list has windows, the number of entries left out, and gaps, a remark on what
-- could not be read.
--@effect Reads the registry, services, processes, startup folders, task files and version resources.
function M.list(pe, all)
    local windows = util.normalize(native.env_get("SystemRoot") or "C:\\Windows")
    local real, info = fsx.unredirected(), native.sys_info()
    local entries, seen, running, gaps = { windows = 0 }, {}, {}, {}
    local processes, children = {}, {}
    for _, process in ipairs(native.script_processes() or {}) do
        processes[process.pid or 0] = process
        children[process.ppid or 0] = children[process.ppid or 0] or {}
        table.insert(children[process.ppid or 0], process)
        if process.path then
            local key = process.path:lower()
            running[key] = (running[key] or 0) + (process.memory or 0)
        end
    end

    -- Complete the list.
    --@param none Uses the captured entries and remarks.
    --@return table The list.
    local function finish()
        entries.gaps = #gaps > 0 and table.concat(gaps, ". ") or nil
        --@metatable list The list of entries with its named fields.
        --@field __index table The fields windows and gaps, kept apart from the entries.
        return setmetatable(entries, { __index = util.aside(entries) })
    end

    -- Add up the memory of a service and of all processes it started, which end together with it.
    --@param pid integer|nil Process of the service.
    --@return integer|nil Bytes, nil for a service that does not run or that this account may not look at.
    local function tree(pid)
        local sum, stack, counted = nil, { processes[pid ~= 0 and pid or -1] }, {}
        while #stack > 0 do
            local process = table.remove(stack)
            counted[process] = true
            if process.memory then sum = (sum or 0) + process.memory end
            for _, child in ipairs(children[process.pid] or {}) do
                -- A process number is used again after its owner has gone, so a child cannot be older than its parent.
                if not counted[child] and (not child.start or not process.start or child.start >= process.start) then stack[#stack + 1] = child end
            end
        end
        return sum
    end

    -- Find the file that a part of a command means.
    --@param text string File name or path.
    --@return string|nil Path of an existing file. A network path is taken as it is, because asking for it can take long.
    local function locate(text)
        if text:find("^\\\\") then return text end
        local places = { text }
        if not text:find("^%a:[\\/]") then
            places = { util.join(windows, text), util.join(windows .. "\\System32", text) }
            if not text:find("[\\/]") then
                for folder in (native.env_get("PATH") or ""):gmatch("[^;\"]+") do
                    if folder:find("^%a:[\\/]") then places[#places + 1] = util.join(folder, text) end
                end
            end
        end
        for _, place in ipairs(places) do
            for _, ending in ipairs({ "", ".exe" }) do
                local found = native.fs_stat(real(place .. ending))
                if found and not found.dir then return place .. ending end
            end
        end
    end

    -- Find the program of a command line.
    --@param command string Command line with variables.
    --@return string|nil Path of the program.
    --@return string Rest of the command line.
    local function program(command)
        local text = expand(command):gsub("^%s+", ""):gsub("^\\%?%?\\", "")
        local relative = text:lower():match("^\\?systemroot\\()")
        if relative then text = windows .. "\\" .. text:sub(relative) end
        local quoted, after = text:match('^"([^"]+)"(.*)$')
        if quoted then return locate(quoted), after end
        -- Without quotes a path with blanks is ambiguous. Windows takes the shortest beginning that is a file.
        local at = 1
        while true do
            local blank = text:find("[%s,]", at)
            local found = text ~= "" and locate(text:sub(1, (blank or 0) - 1))
            if found then return found, blank and text:sub(blank + 1) or "" end
            if not blank then return nil, "" end
            at = blank + 1
        end
    end

    -- Add an entry together with what its program tells about itself.
    --@param entry table Entry with kind, name, command and where.
    --@param module string|nil Library that a service runs inside a shared process.
    --@param optional boolean|nil True to leave the entry out if it belongs to Windows.
    --@return nil No return value.
    local function add(entry, module, optional)
        local path, rest = program(module or entry.command or "")
        if path and util.basename(path):lower() == "rundll32.exe" then path = program(rest) or path end
        if path then
            local key = path:lower()
            if not seen[key] then
                local image = not path:find("^\\\\") and pe.read(real(path))
                local version = image and image.version or {}
                seen[key] = { maker = version.CompanyName, about = version.FileDescription }
            end
            entry.path, entry.maker, entry.about = path, seen[key].maker, seen[key].about
            if entry.kind ~= "service" then entry.memory = running[key] end
            entry.windows = entry.maker ~= nil and entry.maker:find("^Microsoft") ~= nil
                and key:sub(1, #windows + 1) == windows:lower() .. "\\" or nil
        elseif entry.command and entry.command ~= "" then entry.missing = true end
        if entry.enabled == nil then entry.enabled = true end
        if optional and entry.windows and not all then entries.windows = entries.windows + 1
        else entries[#entries + 1] = entry end
    end

    -- Tell whether the user switched an entry off in the task manager of Windows 8 and later.
    --@param hive string HKLM or HKCU.
    --@param group string Run, Run32 or StartupFolder.
    --@param name string Name of the value or file.
    --@return boolean False for an entry that Windows skips.
    local function approved(hive, group, name)
        local state = native.script_reg(hive .. "\\SOFTWARE\\" .. CURRENT .. "Explorer\\StartupApproved\\" .. group, name)
        return not (type(state) == "string" and state ~= "" and state:byte() & 1 == 1)
    end

    local bits = info.wow64 and { "64", "32" } or { "64" }
    for _, hive in ipairs({ "HKLM", "HKCU" }) do
        local doubled = {}
        for _, view in ipairs(bits) do
            for _, key in ipairs({ "Run", "RunOnce", "Policies\\Explorer\\Run" }) do
                local shown = hive .. "\\SOFTWARE\\" .. (view == "32" and "Wow6432Node\\" or "") .. CURRENT .. key
                local list = native.script_reg(shown)
                local names = {}
                for name, value in pairs(list and list.values or {}) do
                    -- Keys of the user are the same in both views.
                    local known = hive == "HKCU" and view == "32" and doubled[key .. "\0" .. name] == value
                    if view == "64" then doubled[key .. "\0" .. name] = value end
                    if not known and type(value) == "string" and list.types[name]:find("SZ", 1, true) and value ~= "" then names[#names + 1] = name end
                end
                table.sort(names)
                for _, name in ipairs(names) do
                    add({ kind = "run", name = name, command = list.values[name], where = shown,
                        enabled = key ~= "Run" or approved(hive, view == "32" and "Run32" or "Run", name) })
                end
            end
        end
        local folders = native.script_reg(hive .. "\\SOFTWARE\\" .. CURRENT .. "Explorer\\User Shell Folders")
        local folder = folders and folders.values[hive == "HKLM" and "Common Startup" or "Startup"]
        folder = type(folder) == "string" and util.normalize(expand(folder))
        for _, item in ipairs(folder and fsx.ordered(native.fs_list(folder)) or {}) do
            local name = item.name:lower()
            if not item.dir and name ~= "desktop.ini" then
                local path, ok, command = util.join(folder, item.name), true, nil
                if name:find("%.lnk$") then ok, command = pcall(shortcut, path) else command = '"' .. path .. '"' end
                add({ kind = "folder", name = item.name, command = ok and command or nil, where = folder,
                    enabled = approved(hive, "StartupFolder", item.name) })
            end
        end
        -- The sign-in settings matter only where they differ from the normal ones.
        for name, normal in pairs({ Shell = "explorer.exe", Userinit = windows:lower() .. "\\system32\\userinit.exe" }) do
            local key = hive .. "\\SOFTWARE\\" .. WINLOGON .. "Winlogon"
            local command = native.script_reg(key, name)
            local plain = type(command) == "string" and command:lower():gsub("[%s,]+$", "") or ""
            if plain ~= "" and plain ~= normal and plain ~= "userinit.exe" and plain ~= "userinit" then
                add({ kind = "logon", name = name, command = command, where = key })
            end
        end
    end
    for _, view in ipairs(bits) do
        local key = "HKLM\\SOFTWARE\\" .. (view == "32" and "Wow6432Node\\" or "") .. WINLOGON .. "Windows"
        local list = native.script_reg(key)
        local command = list and list.values.AppInit_DLLs
        if type(command) == "string" and command:find("%S") then
            add({ kind = "logon", name = "AppInit_DLLs", command = command, where = key,
                enabled = info.major < 6 or list.values.LoadAppInit_DLLs == 1 })
        end
    end

    local packages = info.major >= 10 and native.script_reg(APPS)
    for _, package in ipairs(packages and packages.keys or {}) do
        local parts = native.script_reg(APPS .. "\\" .. package)
        for _, part in ipairs(parts and parts.keys or {}) do
            local state = native.script_reg(APPS .. "\\" .. package .. "\\" .. part, "State")
            -- 0 and 1 are switched off, 2 is switched on, 3 and 4 are set by a policy to off and on.
            if type(state) == "number" then
                add({ kind = "app", name = package:match("^(.-)_%w+$") or package, display = part, where = APPS .. "\\" .. package, enabled = state == 2 or state == 4 })
            end
        end
    end

    local services, reason = native.script_services()
    if not services then gaps[#gaps + 1] = "services: " .. tostring(reason) end
    for _, service in ipairs(services or {}) do
        if service.start == "auto" then
            local key = SERVICES .. service.name
            local settings = native.script_reg(key .. "\\Parameters")
            settings = settings and settings.values or {}
            -- Wrappers such as nssm, srvany and cygrunsrv keep the program that matters in their parameters.
            local inner = settings.Application or settings.AppPath
            local arguments = settings.AppParameters or settings.AppArgs
            local shared = service.path and service.path:lower():find("svchost.exe", 1, true)
            local module = shared and (settings.ServiceDll or native.script_reg(key, "ServiceDll"))
            add({ kind = "service", name = service.name, display = service.display, command = service.path, where = key,
                state = service.state, memory = not shared and tree(service.pid) or nil, delayed = native.script_reg(key, "DelayedAutoStart") == 1 or nil,
                runs = type(inner) == "string" and inner .. (type(arguments) == "string" and " " .. arguments or "") or nil },
                type(module) == "string" and '"' .. module .. '"' or nil, true)
        end
    end

    if info.major < 6 then
        gaps[#gaps + 1] = "scheduled tasks are not read on this version of Windows"
        return finish()
    end
    local top, closed = windows .. "\\System32\\Tasks", 0
    local folders = { top }
    while #folders > 0 do
        local folder = table.remove(folders)
        local list = fsx.ordered(native.fs_list(real(folder)))
        if not list then closed = closed + 1 end
        for _, item in ipairs(list or {}) do
            local path = util.join(folder, item.name)
            if item.dir then folders[#folders + 1] = path
            else
                local bytes = native.fs_read(real(path), TASK_BYTES)
                -- Most tasks run at a time or on an event. Only those with a trigger of the wanted kind are parsed.
                local plain = bytes and bytes:gsub("\0", "") or ""
                if not bytes then closed = closed + 1 end
                if plain:find("<LogonTrigger", 1, true) or plain:find("<BootTrigger", 1, true) then
                    local ok, root = pcall(native.xml_parse, bytes, false, true)
                    local parts = {}
                    for _, part in ipairs(ok and root.children or {}) do
                        if type(part) == "table" then parts[part.name] = part.children end
                    end
                    -- Find a setting of the task.
                    --@param list table|nil Children of an element.
                    --@param name string Element name.
                    --@return string|nil Text of the element.
                    local function setting(list, name)
                        for _, part in ipairs(list or {}) do
                            if type(part) == "table" and part.name == name then return part.value end
                        end
                    end
                    local starts, enabled = false, setting(parts.Settings, "Enabled") ~= "false"
                    for _, trigger in ipairs(parts.Triggers or {}) do
                        if type(trigger) == "table" and (trigger.name == "LogonTrigger" or trigger.name == "BootTrigger")
                            and setting(trigger.children, "Enabled") ~= "false" then starts = true end
                    end
                    for _, action in ipairs(starts and parts.Actions or {}) do
                        if type(action) == "table" and action.name == "Exec" then
                            local command, arguments = setting(action.children, "Command") or "", setting(action.children, "Arguments")
                            if command:find(" ", 1, true) and not command:find('^"') then command = '"' .. command .. '"' end
                            add({ kind = "task", name = path:sub(#top + 1), where = path, enabled = enabled,
                                command = command .. (arguments and arguments ~= "" and " " .. arguments or "") }, nil, true)
                        end
                    end
                end
            end
        end
    end
    if closed > 0 then
        gaps[#gaps + 1] = closed .. " task files or folders are closed to this account, so scheduled tasks may be missing here"
    end
    return finish()
end

return M
