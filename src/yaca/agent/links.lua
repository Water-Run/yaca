--[[
Author: WaterRun
Date: 2026-12-30
File: links.lua
Description: Stops commands that would empty a folder through a link in it. Several programs walk into a junction and delete what they find, although it belongs to another folder: robocopy with /MIR or /PURGE in every version of Windows, Remove-Item up to PowerShell 4, forfiles and for /r with del, DeleteFolder of the scripting runtime and rmtree of Python up to 3.7. rd /s and the delete tool take away only the link.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local codec = require("yaca.text")

local M = { SCRIPT = 65536, TIME = 2500 }
local scripts = { bat = true, cmd = true, ps1 = true, vbs = true, js = true, py = true }
local moves = { cd = true, chdir = true, pushd = true, sl = true, ["set-location"] = true, ["push-location"] = true }

-- Find out which program in a text would follow links while it deletes.
--@param lower string Command or script in lower case.
--@param shell boolean True for the code of Windows PowerShell.
--@param version function Returns the version of Windows PowerShell or nil.
--@return string|nil Name of the program for the message, nil when there is none.
--@return boolean True when only the destination of a copy is emptied.
local function follower(lower, shell, version)
    local other
    local erases = lower:find("%f[%w]del%f[%W]") or lower:find("%f[%w]erase%f[%W]") or lower:find("%f[%w]rd%f[%W]") or lower:find("%f[%w]rmdir%f[%W]")
    if erases and lower:find("%f[%w]forfiles%f[%W]") then other = "forfiles"
    elseif erases and lower:find("%f[%w]for%s+/r%f[%W]") then other = "for /r"
    elseif lower:find("%f[%w]deletefolder%f[%W]") then other = "DeleteFolder"
    elseif lower:find("%f[%w]rmtree%f[%W]") then other = "rmtree of a Python before 3.8"
    elseif (shell or lower:find("%f[%w]powershell")) and lower:find("%s%-r[ecurs]*%f[^%w]") and (lower:find("remove-item", 1, true)
        or lower:find("%f[%w]r[mid][%w]*%s") or lower:find("%f[%w]del%s") or lower:find("%f[%w]erase%s") or lower:find("$_.delete", 1, true))
        and (tonumber((version() or "2"):match("^%d+")) or 2) < 5 then other = "Remove-Item -Recurse of this PowerShell" end
    if other then return other, false end
    if lower:find("%f[%w]robocopy") and (lower:find("/mir%f[%W]") or lower:find("/purge%f[%W]")) then return "robocopy with /MIR or /PURGE", true end
    return nil, false
end

-- Divide a command into words. Quoted text is one word, and so is a path that PowerShell puts together from parts.
--@param text string Command or script.
--@return table Words in their order, each with text and quoted.
local function split(text)
    local list, at, plus, parts = {}, 1, false, nil
    while at <= #text do
        local quote = text:match("^[\"']", at)
        local word, after
        if quote then word, after = text:match("^" .. quote .. "([^" .. quote .. "]*)" .. quote .. "?()", at)
        else word, after = text:match("^([^%s\"'|;&(){}<>,=]+)()", at) end
        at = word and after or at + 1
        local last = list[#list]
        if not word or word == "" then goto continue end
        if not quote and word == "+" and last then plus = true
        elseif not quote and (word:lower() == "join-path" or word:lower():find("::combine$")) then parts = 0
        elseif plus then last.text, plus = last.text .. word, false
        elseif parts == 1 and not word:find("^%-%a") then last.text, parts = last.text .. "\\" .. word, nil
        elseif not parts or not word:find("^%-%a") then list[#list + 1], parts = { text = word, quoted = quote ~= nil }, parts and 1 end
        ::continue::
    end
    return list
end

-- Find the folder that a word names.
--@param word string Path, perhaps with a pattern at its end.
--@param base string Folder in which the command runs at this point.
--@return string|nil Absolute path of an existing folder.
--@return table|nil Its description.
local function folder(word, base)
    if word:find("[%c\"<>|]") or word == "" or not utf8.len(word) then return nil end
    word = word:gsub("/", "\\"):gsub("^.-::(%a:\\)", "%1"):gsub("^\\\\%?\\(%a:\\)", "%1"):gsub("[^\\]*[*?][^\\]*$", "")
    local path = util.canonical(util.join(base, word))
    local stat = fsx.stat(path)
    if stat and stat.dir then return path, stat end
end

-- Read the variables that a command sets itself, as far as their values are written out in it.
--@param text string Command or script.
--@param base string Folder in which it starts.
--@param place string Folder of the script, or base for a command.
--@return function Puts values in place of the variables in a word and tells whether any is left unknown.
local function values(text, base, place)
    local known = { cd = base, pwd = base, psscriptroot = place }
    -- Look a variable of PowerShell up, which does not mix them with those of the environment.
    --@param name string Name of a variable.
    --@return string|nil Value, nil to leave the name.
    local function own(name) return known[name:lower()] end
    -- Look a variable of cmd.exe up.
    --@param name string Name of a variable.
    --@return string|nil Value, nil to leave the name.
    local function get(name) return known[name:lower()] or native.env_get(name) end
    -- Replace the variables of a word.
    --@param word string One word of the command.
    --@return string The word with every known value.
    --@return boolean True when a variable is left.
    local function expand(word)
        word = word:gsub("%%~dp0", (place:gsub("%%", "%%%%")) .. "\\"):gsub("%$[Ee][Nn][Vv]:([%w_]+)", native.env_get)
            :gsub("%$([%w_]+)", own):gsub("%%([%w_]+)%%", get):gsub("!([%w_]+)!", get)
        return word, word:find("%$") ~= nil or word:find("%%[%w~]") ~= nil or word:find("![%w_]+!") ~= nil
    end
    for at, name in text:gmatch("()%$([%w_]+)%s*=%f[^=]") do
        local first, found
        for _, item in ipairs(split(text:match("^%$[%w_]+%s*=%s*([^\r\n;|]+)", at) or "")) do
            local word = expand(item.text)
            first, found = first or word, found or folder(word, base)
        end
        known[name:lower()] = found or first
    end
    for name, value in text:gmatch("[Ss][Ee][Tt]%s+\"?([%w_]+)=([^\"&|\r\n]*)") do known[name:lower()] = expand(util.trim(value)) end
    return expand
end

-- Look through a command, the code quoted in it and the scripts that it starts.
--@param text string Command or script.
--@param base string Folder in which it runs.
--@param place string|nil Folder of the script. Nil for a command that the model has written.
--@param shell boolean True for the code of Windows PowerShell.
--@param scope table Fields version, rest and began of this check.
--@param depth integer Number of texts around this one.
--@return string|nil Reason for the model, nil when nothing speaks against the command.
local function scan(text, base, place, shell, scope, depth)
    text = text:gsub("%${([%w_]+)}", "$%1")
    if text:lower():find("%s%-c[oman]*%s+\"") then text = text:gsub("\\\"", "'") end
    local lower = text:lower()
    local program, copies = follower(lower, shell, scope.version)
    local expand = values(text, base, place or base)
    local copied, moving, named, unsure, quoted = nil, false, false, false, false
    local others = {}
    -- Look for links with the time that is left for the whole command.
    --@param root string Absolute folder.
    --@param all boolean|nil As for fsx.leading_out.
    --@return string|nil Link.
    --@return string|nil Its target.
    local function leading(root, all)
        return fsx.leading_out(root, math.max(50, M.TIME - ((native.now_ms() - scope.began) & 0xffffffff)), all, scope.rest)
    end
    -- Refuse a folder with a link that leads out of it.
    --@param path string Absolute folder.
    --@param stat table Its description.
    --@param whole boolean True when the folder itself is walked through by a program that takes a link for a folder.
    --@return string|nil Reason for the model.
    local function check(path, stat, whole)
        local link, target = path, whole and stat.reparse and fsx.link(path) or nil
        if not target then link, target = leading(path) end
        return link and "Not run: " .. link .. " is a link to " .. target .. ", and " .. program .. " deletes what lies there as well. Delete the link first with"
            .. " the delete tool, which leaves its target alone. A whole folder goes with rd /s /q in cmd.exe, which never follows a link." or nil
    end
    for _, item in ipairs(split(text)) do
        local word, unknown = expand(item.text)
        local name = word:lower()
        local kind = name:match("%.(%w+)$")
        if item.quoted and depth < 3 and follower(name, shell or lower:find("%f[%w]powershell") ~= nil, scope.version) then
            quoted = true
            local reason = scan(item.text, base, place, shell or lower:find("%f[%w]powershell") ~= nil, scope, depth + 1)
            if reason then return reason end
        elseif scripts[kind] and depth < 3 and not unknown and utf8.len(word) and not word:find("%c") then
            local path = util.canonical(util.join(base, word))
            local stat = fsx.stat(path)
            local bytes = stat and not stat.dir and stat.size <= M.SCRIPT and native.fs_read(path, M.SCRIPT)
            local source = bytes and codec.decode(bytes)
            local reason = source and scan(source, base, util.dirname(path), kind == "ps1", scope, depth + 1)
            if reason then return (reason:gsub("^Not run: ", "Not run: in " .. util.basename(path):gsub("%%", "%%%%") .. ", ", 1)) end
        elseif moves[name] then moving = true
        elseif moving and not name:find("^[/%-]%a") then base, moving = folder(word, base) or base, false
        elseif program then
            if name:find("robocopy%f[%W]") or name:find("robocopy$") then copied = 0
            elseif not name:find("^[/%-]%a") then
                copied = copied and copied + 1
                -- The source of a copy is not changed.
                local path, stat = nil, nil
                if copied ~= 1 and not unknown then path, stat = folder(word, base) end
                -- What a loop goes through comes from a folder that stands elsewhere in the command.
                if unknown and (copied == 2 or not copies and copied ~= 1 and not word:find("^%%%%?%a$") and not word:find("^%$_")) then unsure = true end
                if path and (copied == 2 or not copies) then
                    named = true
                    -- The folder in which a command runs may itself be reached through a link. That one is meant.
                    local reason = check(path, stat, not copies and path ~= base)
                    if reason then return reason end
                elseif path then others[#others + 1] = { path, stat } end
            end
        end
    end
    if not program or quoted or place or named or copies and not unsure then return nil end
    if not unsure then return check(base, {}, false) end
    -- The folder is known only when the command runs. Every link that is within reach counts then.
    for _, other in ipairs(others) do
        local reason = check(other[1], other[2], false)
        if reason then return reason end
    end
    local link, target = leading(base, true)
    return link and "Not run: " .. program .. " would empty a folder whose name does not stand in the command, and " .. link .. " is a link to " .. target
        .. ", where it would delete as well. Write the full path of the folder in place of the variable, or delete the link first with the delete tool." or nil
end

-- Refuse a command that would delete the content of another folder through a link.
--@param command string Command line or PowerShell code.
--@param cwd string Folder in which it runs.
--@param shell string|nil Path of the PowerShell that runs it, nil for cmd.exe.
--@param version function Returns the version of Windows PowerShell or nil.
--@param rest function|nil Called again and again during a long check; may yield to keep the window responsive.
--@return string|nil Reason for the model, nil when the command may run.
function M.refusal(command, cwd, shell, version, rest)
    return scan(command, cwd, nil, shell ~= nil and not shell:lower():find("pwsh", 1, true), { version = version, rest = rest, began = native.now_ms() }, 0)
end

return M
