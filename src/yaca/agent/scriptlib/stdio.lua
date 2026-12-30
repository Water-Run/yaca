--[[
Author: WaterRun
Date: 2026-12-30
File: stdio.lua
Description: The io and os tables of the lua tool. The standard ones take file names and commands in the ANSI code page, while scripts, tool results and every other helper use UTF-8, so a Chinese file name could not be opened. These accept UTF-8 names relative to the workspace and otherwise behave like the originals.
]]

local native = require("yaca.native")
local codec = require("yaca.text")
local util = require("yaca.util")
local M = {}

-- Convert a command to the code page in which the C library passes it on.
--@param command any Command line, or nil to ask for a command processor.
--@return any ANSI bytes, or the original value when it is no text or has characters outside the code page.
local function ansi(command)
    return type(command) == "string" and codec.encode(command, "ANSI") or command
end

-- Build both tables for one script.
--@param resolve function Turns a relative or absolute UTF-8 path, or an entry of fs.list, into an absolute path and the
-- path as given. Raises for anything else, so that a missing name never stands for the workspace.
--@param opened function|nil Called with the absolute path of every file that was opened for reading.
--@param noted function|nil Called with the name of the function and the results of a failure, which it returns.
--@param refused function|nil Called with a command line; returns the reason why it must not run, or nil.
--@return table Replacement for io.
--@return table Replacement for os.
function M.new(resolve, opened, noted, refused)
    local input, system = {}, {}
    for name, value in pairs(io) do input[name] = value end
    for name, value in pairs(os) do system[name] = value end

    -- Open a file by its UTF-8 name.
    --@param path string|table Relative or absolute path, or an entry of fs.list.
    --@param mode string|nil Mode as for the standard function; default "r".
    --@return file*|nil Open file.
    --@return string|nil Reason, beginning with the path.
    --@return integer|nil Error number.
    --@effect Creates or empties the file when the mode says so.
    --@error Raises for a value that names no file or an unknown mode.
    function input.open(path, mode)
        local full, given = resolve(path)
        local file, reason, code = native.fs_open(full, mode or "r")
        if not file then
            reason = given .. ": " .. tostring(reason)
            if noted then noted("io.open", nil, reason) end
            return nil, reason, code
        end
        if opened and (mode or "r"):find("^r") then opened(full) end
        return file
    end

    -- Iterate over the lines of a named file, or of the current input.
    --@param path string|table|nil File name or an entry of fs.list.
    --@param ... any Formats as for file:read.
    --@return function Iterator.
    --@return nil Unused state.
    --@return nil Unused control value.
    --@return file*|nil File closed when a for loop ends early.
    --@effect Opens the file and closes it after the last line.
    --@error Raises when the file cannot be opened.
    function input.lines(path, ...)
        if path == nil then return io.lines(nil, ...) end
        local file, reason = input.open(path, "r")
        if not file then error(reason, 2) end
        local formats = table.pack(...)
        -- Read the next item and close the file at its end.
        --@param none Uses the enclosing file and formats.
        --@return any Values read, or nil at the end.
        --@effect Advances or closes the file.
        local function step()
            if io.type(file) ~= "file" then return nil end
            local values = table.pack(file:read(table.unpack(formats, 1, formats.n)))
            if values[1] == nil then file:close() end
            return table.unpack(values, 1, values.n)
        end
        return step, nil, nil, file
    end

    for name, mode in pairs({ input = "r", output = "w" }) do
        local standard = io[name]
        -- Select the default input or output by name or file.
        --@param target string|table|file*|nil File name, entry of fs.list, open file, or nil to ask for the current one.
        --@return file* Current default file.
        --@effect May open a file and change the default.
        --@error Raises when a named file cannot be opened.
        input[name] = function(target)
            if target == nil then return standard() end
            if not io.type(target) then
                local file, reason = input.open(target, mode)
                if not file then error(reason, 2) end
                target = file
            end
            return standard(target)
        end
    end

    -- Start a command with a pipe.
    --@param command string Command line in UTF-8.
    --@param mode string|nil "r" or "w".
    --@return file*|nil Pipe.
    --@return string|nil Failure reason.
    --@effect Starts a process.
    function input.popen(command, mode)
        local reason = refused and type(command) == "string" and refused(command)
        if reason then
            if noted then return noted("io.popen", nil, reason) end
            return nil, reason
        end
        return io.popen(ansi(command), mode)
    end

    -- Run a command and wait for it.
    --@param command string|nil Command line in UTF-8.
    --@return any Results of the standard function.
    --@return string|nil Reason when the command was refused.
    --@effect Starts a process.
    function system.execute(command)
        local reason = refused and type(command) == "string" and refused(command)
        if reason then
            if noted then return noted("os.execute", nil, reason) end
            return nil, reason
        end
        return os.execute(ansi(command))
    end

    -- Delete a file or an empty folder.
    --@param path string|table Relative or absolute path, or an entry of fs.list.
    --@return boolean|nil True on success.
    --@return string|nil Failure reason, beginning with the path.
    --@effect Removes the file or folder.
    --@error Raises for a value that names no file.
    function system.remove(path)
        local full, given = resolve(path)
        local ok, reason = native.fs_remove(full)
        if not ok then return nil, given .. ": " .. tostring(reason) end
        return true
    end

    -- Rename or move a file or folder. An existing target is kept, as with the standard function on Windows.
    --@param from string|table Present path, or an entry of fs.list.
    --@param to string New path.
    --@return boolean|nil True on success.
    --@return string|nil Failure reason, beginning with the present path.
    --@effect Moves the file or folder.
    --@error Raises for a value that names no file.
    function system.rename(from, to)
        local full, given = resolve(from)
        local ok, reason = native.fs_rename(full, (resolve(to)))
        if not ok then return nil, given .. ": " .. tostring(reason) end
        return true
    end

    -- Name a file that does not exist yet. The function of the C library names one in the root of the drive.
    --@param none No arguments.
    --@return string Absolute path in the folder for temporary files.
    function system.tmpname()
        local folder = native.env_get("TEMP") or native.env_get("TMP") or util.join(native.env_get("SystemRoot") or "C:\\Windows", "Temp")
        return util.join(folder, "lua" .. util.hex(native.random_bytes(6)) .. ".tmp")
    end

    -- Read an environment variable as UTF-8, so that a path from it can be used with every helper.
    --@param name string Variable name.
    --@return string|nil Value, or nil when it is not set.
    function system.getenv(name)
        return native.env_get(name)
    end

    return input, system
end

return M
