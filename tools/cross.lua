--[[
Author: WaterRun
Date: 2026-12-26
File: cross.lua
Description: Runs tools/build.lua on macOS or Linux to cross-compile the 32-bit test interpreters with a MinGW-w64 GCC. It translates the few cmd.exe commands of that script and passes everything else on. The application itself is still packaged on Windows, because LuaInstaller builds for its own system only.
]]

-- Usage (Lua 5.5 in the repository root):
--   lua5.5 tools/cross.lua host      build/host/lua.exe
--   lua5.5 tools/cross.lua display   build/host/display.exe
--   lua5.5 tools/cross.lua audit     build/host/comments.exe
-- Environment:
--   YACA_CROSS  prefix of the compiler and its tools (default: i686-w64-mingw32-)

local PREFIX = os.getenv("YACA_CROSS") or "i686-w64-mingw32-"
-- Folder that the build script believes to hold gcc.exe and the other tools.
local TOOLS = "/mingw32/bin"
-- These toolchains prefer the universal CRT, which old systems lack. Their msvcrt library refers back to libmingwex.
local COMPILER = PREFIX .. "gcc -mcrtdll=msvcrt-os"
local LINKER = " -Wl,-u,___ms_vsnprintf"

local execute, popen, getenv = os.execute, io.popen, os.getenv
local root
do
    local pipe <close> = assert(popen("pwd"))
    root = assert(pipe:read("l"))
end

-- Quote a path for the shell.
--@param path string Path with either kind of separator.
--@return string One shell word.
local function word(path)
    return "'" .. path:gsub("\\", "/"):gsub("'", "'\\''") .. "'"
end

-- Turn a command of the build script into one for the shell.
--@param command string Command written for cmd.exe.
--@return string Equivalent command.
--@error Raises for a command that has no translation and for the removal of a folder outside build.
local function translate(command)
    command = command:gsub('^set "PATH=[^"]*" && ', "")
    if command == "cd" then return "pwd" end
    local path = command:match('^if exist "([^"]+)" %(exit 0%) else %(exit 1%)$')
    if path then return "[ -e " .. word(path) .. " ]" end
    path = command:match('^if not exist "([^"]+)" mkdir "[^"]+"$')
    if path then return "mkdir -p " .. word(path) end
    path = command:match('^if exist "([^"]+)" rmdir /s /q "[^"]+"$')
    if path then
        local inside = path:gsub("\\", "/"):sub(1, #root + 7) == root .. "/build/" and not path:find("..", 1, true)
        assert(inside and #path > #root + 7, "refusing to remove " .. path)
        return "rm -rf " .. word(path)
    end
    path = command:match('^certutil %-hashfile "([^"]+)" SHA256$')
    if path then
        return "echo; { sha256sum " .. word(path) .. " 2>/dev/null || shasum -a 256 " .. word(path) .. "; } | cut -c1-64"
    end
    path = command:match('^dir /b "([^"]+)\\%*%.c"$')
    if path then return "cd " .. word(path) .. " && ls *.c" end
    local tool, rest = command:match("^" .. TOOLS .. "/(%w+)%.exe(.*)$")
    if tool == "gcc" then
        local compiles = rest:find(" %-c ") or rest:find("^ %-dump")
        return COMPILER .. rest .. (compiles and "" or LINKER)
    elseif tool then return PREFIX .. tool .. rest end
    assert(command:find("^curl ") or command:find("^git ") or command:find("^patch ") or command:find("^tar "),
        "no translation for: " .. command)
    return (command:gsub("^tar %-%-force%-local ", "tar "))
end

-- Run a translated command.
--@param command string Command written for cmd.exe.
--@return boolean|nil True on success.
--@return string|nil How the command ended.
--@return integer|nil Exit status or signal.
--@effect Starts a child process.
--@error Raises for a command without a translation.
os.execute = function(command) return execute(translate(command)) end

-- Open a pipe to or from a translated command.
--@param command string Command written for cmd.exe.
--@param mode string|nil "r" or "w".
--@return file*|nil Pipe, or nil on failure.
--@return string|nil Error message on failure.
--@effect Starts a child process.
--@error Raises for a command without a translation.
io.popen = function(command, mode) return popen(translate(command), mode or "r") end

-- Report the folder of the translated tools, otherwise the real environment.
--@param name string Variable name.
--@return string|nil Value.
os.getenv = function(name) return name == "YACA_MINGW32" and TOOLS or getenv(name) end

-- Files of the toolchain exist by definition; the first command tells whether it is installed.
local open = io.open

-- Open a file, or this script in place of a tool of the toolchain.
--@param path string File path.
--@param mode string|nil Open mode.
--@return file*|nil File, or nil on failure.
--@return string|nil Error message on failure.
--@return integer|nil System error code on failure.
io.open = function(path, mode)
    return open(path:sub(1, #TOOLS + 1) == TOOLS .. "/" and "tools/cross.lua" or path, mode)
end

assert(arg[1] == "host" or arg[1] == "display" or arg[1] == "audit", "usage: lua5.5 tools/cross.lua host|display|audit")
dofile("tools/build.lua")
