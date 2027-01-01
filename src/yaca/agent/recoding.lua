--[[
Author: WaterRun
Date: 2027-01-01
File: recoding.lua
Description: Stops commands that would garble a file. Windows PowerShell reads a file without a signature in the ANSI code page, so Get-Content followed by Set-Content turns every character beyond ASCII of a UTF-8 file into others and may swallow line ends.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local codec = require("yaca.text")
local glob = require("yaca.agent.scriptlib.glob")

local M = { READ = 1 << 20, FILES = 300 }
local readers = { "get%-content", "%f[%w]gc%f[%W]", "%f[%w]cat%f[%W]" }
local writers = { "set%-content", "add%-content", "out%-file", "tee%-object", "%f[%w]sc%f[%W]", "writealltext", "writealllines" }

-- Tell whether one of several patterns occurs.
--@param text string Lower case text.
--@param patterns table Lua patterns.
--@return boolean True for a match.
local function any(text, patterns)
    for _, pattern in ipairs(patterns) do if text:find(pattern) then return true end end
    return false
end

-- Tell whether a file holds UTF-8 beyond ASCII without a signature that would say so.
--@param path string Absolute path.
--@return boolean True when the ANSI code page would misread it.
--@effect Reads the beginning of the file.
local function hidden(path)
    local bytes, more = native.fs_read(path, M.READ)
    if not bytes or codec.signature(bytes) or not bytes:find("[\128-\255]") then return false end
    -- The limit may have cut the last character.
    if more then bytes = bytes:gsub("[\192-\255][\128-\191]*$", "") end
    local text, format = codec.decode(bytes)
    return text ~= nil and format == "UTF-8"
end

-- List what may be a path in a command.
--@param text string Command or part of one.
--@return table Quoted texts and single words without variables.
local function names(text)
    local words = {}
    for _, pattern in ipairs({ "\"([^\"]+)\"", "'([^']+)'", "[^%s\"'|;&(){}<>,=]+" }) do
        for word in text:gmatch(pattern) do
            if #word < 260 and utf8.len(word) and not word:find("[%c\"<>|$]") and word:find("[^%.\\/*?]") then words[#words + 1] = (word:gsub("/", "\\")) end
        end
    end
    return words
end

-- Collect the folders from which a command may read, because it can change to another one first.
--@param command string Whole command.
--@param cwd string Folder in which it starts.
--@return table Absolute paths, the start first.
--@effect Reads attributes.
local function places(command, cwd)
    local list = { cwd }
    for _, word in ipairs(names(command)) do
        local path = util.canonical(util.join(cwd, word))
        local stat = #list < 8 and not word:find("[*?]") and fsx.stat(path)
        if stat and stat.dir then list[#list + 1] = path end
    end
    return list
end

-- Find a file in a piece of a command that would be misread.
--@param text string Command or part of one.
--@param bases table Folders in which a relative name may lie.
--@return string|nil Absolute path.
--@effect Reads attributes, folders with a pattern in the text and the beginning of the files found.
local function victim(text, bases)
    local left = M.FILES
    for _, word in ipairs(names(text)) do
        for _, base in ipairs(bases) do
            local path = util.canonical(util.join(base, word))
            local name, folder = util.basename(path), util.dirname(path)
            if not name:find("[*?]") then
                local stat = fsx.stat(path)
                if stat and not stat.dir and hidden(path) then return path end
            elseif name:find("%w") and not folder:find("[*?]") then
                local fits = glob.filter(name)
                for _, entry in ipairs(native.fs_list(folder) or {}) do
                    if left <= 0 then break end
                    local full = util.join(folder, entry.name)
                    if not entry.dir and fits(entry.name:lower(), full, folder) then
                        left = left - 1
                        if hidden(full) then return full end
                    end
                end
            end
        end
    end
end

-- Refuse a command that reads UTF-8 as ANSI text and writes the result.
--@param command string Command line or PowerShell code.
--@param cwd string Folder in which it runs.
--@param shell string|nil Path of the PowerShell that runs it, nil for cmd.exe.
--@return string|nil Reason for the model, nil when the command may run.
--@effect Reads the beginning of files that the command names.
function M.refusal(command, cwd, shell)
    local page, lower = native.sys_info().acp, command:lower()
    if page == 65001 or not any(lower, writers) then return nil end
    if shell and shell:lower():find("pwsh", 1, true) or not shell and not lower:find("%f[%w]powershell") then return nil end
    local bases
    for _, reader in ipairs(readers) do
        for at in lower:gmatch("()" .. reader) do
            local part = command:match("^[^|;){}\r\n]*", at)
            if not part:lower():find("%s%-enc") then
                -- A variable stands for a file that is named elsewhere in the command.
                bases = bases or places(command, cwd)
                local path = victim(part, bases) or part:find("$", 1, true) and victim(command, bases)
                if path then
                    return "Not run: " .. path .. " is UTF-8 without a signature. Windows PowerShell would read it as code page " .. page
                        .. " and write garbled text back. Use the edit tool or fs.replace of the lua tool, or give both Get-Content and the"
                        .. " command that writes -Encoding UTF8."
                end
            end
        end
    end
end

return M
