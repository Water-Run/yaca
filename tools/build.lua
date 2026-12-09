--[[
Author: WaterRun
Date: 2026-12-09
File: build.lua
Description: Builds the single-file yaca.exe: verifies pinned sources, compiles Lua 5.5, Mbed TLS and the native layer into one static Lua library, packages src/ with luainstaller (no-extract single file) and audits the result for Windows XP compatibility.
]]

-- Usage (from Git Bash in the repository root):
--   lua55 tools/build.lua            build build/out/yaca.exe
--   lua55 tools/build.lua clean      remove build outputs, keep the download cache
-- Environment:
--   YACA_MINGW32  directory holding an i686 msvcrt gcc (default C:/SoftWare/msys2/mingw32/bin)

local deps = dofile("tools/deps.lua")

local ROOT = (io.popen("cd"):read("l") or "."):gsub("\\", "/")
local MINGW = (os.getenv("YACA_MINGW32") or "C:/SoftWare/msys2/mingw32/bin"):gsub("\\", "/")
local BUILD = ROOT .. "/build"
local CACHE = BUILD .. "/cache"
local SRC = BUILD .. "/src"
local OBJ = BUILD .. "/obj"
local PREFIX = BUILD .. "/prefix"
local GEN = BUILD .. "/gen"
local OUT = BUILD .. "/out"

-- Every child command runs with the toolchain first on PATH so gcc finds cc1 and its DLLs.
local PATH_PREFIX = 'set "PATH=' .. MINGW:gsub("/", "\\") .. ';%PATH%" && '

local GCC = MINGW .. "/gcc.exe"
local AR = MINGW .. "/ar.exe"
local WINDRES = MINGW .. "/windres.exe"
local OBJDUMP = MINGW .. "/objdump.exe"
local STRIP = MINGW .. "/strip.exe"

local CFLAGS = {
    "-std=gnu11", "-O2", "-DNDEBUG", "-march=i686", "-mtune=generic",
    "-D_WIN32_WINNT=0x0501", "-DWINVER=0x0501", "-fno-ident",
    "-ffunction-sections", "-fdata-sections",
}

-- Libraries and objects appended by the compiler wrapper when luainstaller links an executable.
local LINK_EXTRA = {
    "-mwindows", "-static", "-static-libgcc", "-Wl,--gc-sections",
    "-lws2_32", "-lole32", "-luuid",
}

-- Imports that do not exist on Windows XP SP3 or pull a CRT that XP lacks.
local BANNED_IMPORTS = {
    "bcrypt", "BCrypt", "InitializeCriticalSectionEx", "SRWLock", "ConditionVariable",
    "InitOnce", "GetTickCount64", "CancelIoEx", "CancelSynchronousIo",
    "GetFileInformationByHandleEx", "SetFileInformationByHandle", "CreateSymbolicLink",
    "GetFinalPathNameByHandle", "FlsAlloc", "FlsGetValue", "FlsSetValue", "FlsFree",
    "CompareStringEx", "LCMapStringEx", "GetLocaleInfoEx", "CreateEventEx",
    "GetSystemTimePreciseAsFileTime", "WaitOnAddress", "if_nametoindex", "inet_pton",
    "inet_ntop", "freopen_s", "vsnprintf_s", "api-ms-win", "ucrtbase", "VCRUNTIME",
    "SetProcessDpiAwarenessContext", "GetDpiForWindow", "libwinpthread", "libgcc_s",
}

-- gdi32 and comctl32 are loaded at run time; see native/ui.c.
local ALLOWED_DLLS = {
    ["kernel32.dll"] = true, ["user32.dll"] = true, ["advapi32.dll"] = true,
    ["shell32.dll"] = true, ["ole32.dll"] = true, ["ws2_32.dll"] = true,
    ["msvcrt.dll"] = true,
}

-- Print a progress line.
--@param ... string Message fragments joined with spaces.
--@return nil No return value.
--@effect Writes to stdout and flushes it.
local function say(...)
    io.write("[build] ", table.concat({ ... }, " "), "\n")
    io.flush()
end

-- Abort the build with a message.
--@param message string Failure description.
--@return nil Does not return.
--@effect Writes to stderr and exits the process with status 1.
local function die(message)
    io.stderr:write("[build] FAILED: ", message, "\n")
    os.exit(1)
end

-- Quote one argument for cmd.exe / CreateProcess command lines.
--@param value string Raw argument.
--@return string Argument wrapped in double quotes when it contains spaces or quotes.
local function quote(value)
    if value:find('[%s"]') then
        return '"' .. value:gsub('"', '\\"') .. '"'
    end
    return value
end

-- Run a command and stop the build when it fails.
--@param arguments table Program and arguments, quoted individually.
--@param description string What the command does, for the failure message.
--@return nil No return value.
--@effect Starts a child process; exits the build on a non-zero status.
local function run(arguments, description)
    local parts = {}
    for index, value in ipairs(arguments) do parts[index] = quote(value) end
    local command = table.concat(parts, " ")
    local ok = os.execute(PATH_PREFIX .. command)
    if not ok then die(description .. "\n  " .. command) end
end

-- Run a command and return its standard output.
--@param command string Complete command line.
--@return string Captured output (possibly empty).
--@effect Starts a child process.
local function capture(command)
    local pipe = assert(io.popen(PATH_PREFIX .. command, "r"))
    local output = pipe:read("a") or ""
    pipe:close()
    return output
end

-- Test whether a path exists.
--@param path string File or directory path.
--@return boolean True when the path can be opened or listed.
local function exists(path)
    local file = io.open(path, "rb")
    if file then file:close() return true end
    return os.execute('if exist "' .. path:gsub("/", "\\") .. '\\*" (exit 0) else (exit 1)') == true
end

-- Create a directory and its parents.
--@param path string Directory path with forward slashes.
--@return nil No return value.
--@effect Creates directories.
local function mkdir(path)
    os.execute('if not exist "' .. path:gsub("/", "\\") .. '" mkdir "' .. path:gsub("/", "\\") .. '"')
end

-- Delete a directory tree.
--@param path string Directory path with forward slashes.
--@return nil No return value.
--@effect Removes files.
local function rmtree(path)
    os.execute('if exist "' .. path:gsub("/", "\\") .. '" rmdir /s /q "' .. path:gsub("/", "\\") .. '"')
end

-- Read a whole file.
--@param path string File path.
--@return string File bytes.
--@error Stops the build when the file cannot be read.
local function read_file(path)
    local file = io.open(path, "rb")
    if not file then die("cannot read " .. path) end
    local data = file:read("a")
    file:close()
    return data
end

-- Write a whole file.
--@param path string File path.
--@param data string Bytes to write.
--@return nil No return value.
--@effect Creates or replaces the file; stops the build on failure.
local function write_file(path, data)
    local file = io.open(path, "wb")
    if not file then die("cannot write " .. path) end
    file:write(data)
    file:close()
end

-- Compute the SHA-256 of a file with certutil, which every supported build host has.
--@param path string File path.
--@return string Lower-case hexadecimal digest, or an empty string on failure.
--@effect Starts certutil.
local function sha256(path)
    local output = capture('certutil -hashfile "' .. path:gsub("/", "\\") .. '" SHA256')
    local digest = output:match("\n%s*([%x ]+)\r?\n")
    return digest and digest:gsub(" ", ""):lower() or ""
end

-- Download a pinned file into the cache when missing and verify its digest.
--@param entry table Dependency entry with url, file and sha256.
--@return string Path of the verified cached file.
--@effect May download over the network; stops the build on a digest mismatch.
local function fetch(entry)
    local path = CACHE .. "/" .. entry.file
    if not exists(path) then
        say("download", entry.url)
        run({ "curl", "-fsSL", "-o", path, entry.url }, "download " .. entry.file)
    end
    local digest = sha256(path)
    if digest ~= entry.sha256 then
        die(entry.file .. " digest " .. digest .. " does not match the pinned " .. entry.sha256)
    end
    return path
end

-- Clone the pinned luainstaller release into the cache and check its commit.
--@param none No arguments.
--@return string Path of the luainstaller checkout.
--@effect May clone over the network; stops the build when the commit differs.
local function fetch_luainstaller()
    local entry = deps.luainstaller
    local path = CACHE .. "/" .. entry.directory
    if not exists(path .. "/bin/luai.lua") then
        say("clone luainstaller", entry.tag)
        run({ "git", "clone", "-q", "--depth", "1", "--branch", entry.tag, entry.url, path }, "clone luainstaller")
    end
    local head = capture('git -C "' .. path .. '" rev-parse HEAD'):gsub("%s+", "")
    if head ~= entry.commit then die("luainstaller commit " .. head .. " is not the pinned " .. entry.commit) end
    return path
end

-- Extract a verified archive into build/src unless it is already there.
--@param entry table Dependency entry with directory name.
--@param archive string Verified archive path.
--@return string Extracted source directory.
--@effect Runs tar and, for Mbed TLS, applies the pinned XP patch.
local function extract(entry, archive)
    local directory = SRC .. "/" .. entry.directory
    local stamp = directory .. "/.yaca-ready"
    if exists(stamp) then return directory end
    rmtree(directory)
    mkdir(SRC)
    say("extract", entry.file)
    local system_tar = (os.getenv("SystemRoot") or "C:/Windows"):gsub("\\", "/") .. "/System32/tar.exe"
    if exists(system_tar) then
        run({ system_tar, "-xf", archive, "-C", SRC }, "extract " .. entry.file)
    else
        run({ "tar", "--force-local", "-xf", archive, "-C", SRC }, "extract " .. entry.file)
    end
    if entry.patch then
        local patch = ROOT .. "/" .. entry.patch
        if sha256(patch) ~= entry.patch_sha256 then die(entry.patch .. " digest does not match deps.lua") end
        say("patch", entry.patch)
        run({ "patch", "--batch", "--forward", "--fuzz=0", "-p1", "-d", directory, "-i", patch }, "apply " .. entry.patch)
    end
    write_file(stamp, "ok\n")
    return directory
end

-- List C files in a directory.
--@param directory string Directory path.
--@return table Sorted file names ending in .c.
--@effect Runs a directory listing command.
local function c_files(directory)
    local names = {}
    for name in capture('dir /b "' .. directory:gsub("/", "\\") .. '\\*.c"'):gmatch("[^\r\n]+") do
        names[#names + 1] = name
    end
    table.sort(names)
    return names
end

-- Compile a set of C sources to objects, skipping objects that already exist.
--@param sources table Absolute source paths.
--@param out_directory string Directory receiving the objects.
--@param includes table Include directories.
--@param extra table Additional compiler flags.
--@return table Object paths in source order.
--@effect Starts one compiler process per missing object; stops the build on the first failure.
local function compile(sources, out_directory, includes, extra)
    mkdir(out_directory)
    local objects, built = {}, 0
    for _, source in ipairs(sources) do
        local object = out_directory .. "/" .. source:match("([^/]+)%.c$") .. ".o"
        objects[#objects + 1] = object
        if not exists(object) then
            local arguments = { GCC }
            for _, flag in ipairs(CFLAGS) do arguments[#arguments + 1] = flag end
            for _, flag in ipairs(extra or {}) do arguments[#arguments + 1] = flag end
            for _, include in ipairs(includes) do arguments[#arguments + 1] = "-I" .. include end
            arguments[#arguments + 1] = "-c"
            arguments[#arguments + 1] = source
            arguments[#arguments + 1] = "-o"
            arguments[#arguments + 1] = object
            run(arguments, "compile " .. source)
            built = built + 1
        end
    end
    say("compiled", tostring(built) .. " new of " .. #sources, out_directory:match("[^/]+$"))
    return objects
end

-- Generate the C source embedding the pinned CA bundle.
--@param pem_path string Verified PEM bundle path.
--@return string Generated C file path.
--@effect Writes build/gen/ca_bundle.c.
local function generate_ca(pem_path)
    mkdir(GEN)
    local pem = read_file(pem_path)
    local out = { "/* Generated by tools/build.lua from " .. deps.cacert.file .. "; do not edit. */",
        "#include <stddef.h>", "const char yaca_ca_bundle[] = {" }
    local row = {}
    for index = 1, #pem do
        row[#row + 1] = tostring(pem:byte(index))
        if #row == 24 then
            out[#out + 1] = table.concat(row, ",") .. ","
            row = {}
        end
    end
    row[#row + 1] = "0"
    out[#out + 1] = table.concat(row, ",")
    out[#out + 1] = "};"
    out[#out + 1] = "const size_t yaca_ca_bundle_size = sizeof(yaca_ca_bundle);"
    local path = GEN .. "/ca_bundle.c"
    write_file(path, table.concat(out, "\n") .. "\n")
    return path
end

-- Write the compiler wrapper luainstaller uses, which adds GUI link inputs to executable links.
--@param resource string Compiled resource object path.
--@return string Wrapper path; its name contains "gcc" so luainstaller selects GCC flags.
--@effect Writes build/tools/yaca-gcc.cmd.
local function write_wrapper(resource)
    mkdir(BUILD .. "/tools")
    local extra = { quote(resource) }
    for _, flag in ipairs(LINK_EXTRA) do extra[#extra + 1] = flag end
    local path = BUILD .. "/tools/yaca-gcc.cmd"
    write_file(path, table.concat({
        "@echo off",
        "rem Generated by tools/build.lua: adds yaca GUI link inputs when an executable is linked.",
        "setlocal",
        'set "PATH=' .. MINGW:gsub("/", "\\") .. ';%PATH%"',
        'set "ARGS= %* "',
        'if not "%ARGS: -o =%"=="%ARGS%" if "%ARGS: -c =%"=="%ARGS%" if "%ARGS: -shared =%"=="%ARGS%" goto link',
        '"' .. GCC:gsub("/", "\\") .. '" %*',
        "exit /b %ERRORLEVEL%",
        ":link",
        '"' .. GCC:gsub("/", "\\") .. '" %* ' .. table.concat(extra, " "),
        "exit /b %ERRORLEVEL%",
    }, "\r\n") .. "\r\n")
    return path
end

-- Build the static Lua library that also contains Mbed TLS and the yaca native layer.
--@param lua_dir string Extracted Lua source directory.
--@param tls_dir string Extracted and patched Mbed TLS directory.
--@param pem string Verified CA bundle path.
--@return nil No return value.
--@effect Compiles sources and writes build/prefix/{include,lib}.
local function build_library(lua_dir, tls_dir, pem)
    local lua_sources = {}
    for _, name in ipairs(c_files(lua_dir .. "/src")) do
        if name ~= "lua.c" and name ~= "luac.c" and name ~= "linit.c" then
            lua_sources[#lua_sources + 1] = lua_dir .. "/src/" .. name
        end
    end
    local tls_sources = {}
    for _, name in ipairs(c_files(tls_dir .. "/library")) do
        tls_sources[#tls_sources + 1] = tls_dir .. "/library/" .. name
    end
    local native_sources = {}
    for _, name in ipairs(c_files(ROOT .. "/native")) do
        native_sources[#native_sources + 1] = ROOT .. "/native/" .. name
    end
    native_sources[#native_sources + 1] = generate_ca(pem)
    local objects = {}
    for _, object in ipairs(compile(lua_sources, OBJ .. "/lua", { lua_dir .. "/src" }, {})) do
        objects[#objects + 1] = object
    end
    for _, object in ipairs(compile(tls_sources, OBJ .. "/mbedtls", { tls_dir .. "/include", tls_dir .. "/library" }, {})) do
        objects[#objects + 1] = object
    end
    -- Native objects always rebuild: they are small and track the working tree.
    rmtree(OBJ .. "/native")
    for _, object in ipairs(compile(native_sources, OBJ .. "/native",
        { lua_dir .. "/src", tls_dir .. "/include", ROOT .. "/native" }, { "-Wall", "-Wextra", "-Wno-unused-parameter" })) do
        objects[#objects + 1] = object
    end
    mkdir(PREFIX .. "/include")
    mkdir(PREFIX .. "/lib")
    for _, header in ipairs({ "lua.h", "luaconf.h", "lualib.h", "lauxlib.h", "lua.hpp" }) do
        write_file(PREFIX .. "/include/" .. header, read_file(lua_dir .. "/src/" .. header))
    end
    local library = PREFIX .. "/lib/liblua.a"
    os.remove(library)
    -- Feed the object list through a response file: the command line would exceed cmd.exe limits.
    local response = OBJ .. "/objects.rsp"
    local quoted = {}
    for index, object in ipairs(objects) do quoted[index] = quote(object) end
    write_file(response, table.concat(quoted, "\n") .. "\n")
    run({ AR, "rcs", library, "@" .. response }, "archive liblua.a")
    say("static library", library, tostring(#objects) .. " objects")
end

-- Link a 32-bit console interpreter from the same static library, used to run luainstaller and tests.
--@param lua_dir string Extracted Lua source directory.
--@return string Interpreter path.
--@effect Compiles lua.c and links build/host/lua.exe.
local function build_host_lua(lua_dir)
    mkdir(BUILD .. "/host")
    local exe = BUILD .. "/host/lua.exe"
    local arguments = { GCC }
    for _, flag in ipairs(CFLAGS) do arguments[#arguments + 1] = flag end
    arguments[#arguments + 1] = "-I" .. lua_dir .. "/src"
    arguments[#arguments + 1] = lua_dir .. "/src/lua.c"
    arguments[#arguments + 1] = PREFIX .. "/lib/liblua.a"
    for _, flag in ipairs(LINK_EXTRA) do
        if flag ~= "-mwindows" then arguments[#arguments + 1] = flag end
    end
    arguments[#arguments + 1] = "-Wl,--export-all-symbols"
    arguments[#arguments + 1] = "-o"
    arguments[#arguments + 1] = exe
    run(arguments, "link host lua.exe")
    say("host interpreter", exe)
    return exe
end

-- Compile the manifest and version resources.
--@param none No arguments.
--@return string Resource object path.
--@effect Runs windres.
local function build_resources()
    mkdir(OBJ)
    local object = OBJ .. "/yaca-res.o"
    run({ WINDRES, "-I", ROOT .. "/native", "-O", "coff", "-i", ROOT .. "/native/yaca.rc", "-o", object },
        "compile resources")
    return object
end

-- Package src/ into the single-file executable with luainstaller.
--@param luainstaller string luainstaller checkout path.
--@param wrapper string Compiler wrapper path.
--@param lua string 32-bit interpreter built from the same Lua sources.
--@return string Path of the produced executable.
--@effect Runs luainstaller with LUAI_CC pointing at the wrapper.
local function package(luainstaller, wrapper, lua)
    rmtree(OUT)
    mkdir(OUT)
    local command = table.concat({
        'set "LUAI_CC=' .. wrapper:gsub("/", "\\") .. '"',
        '&& set "LUA_PATH=" && set "LUA_CPATH="',
        '&& ' .. quote(lua) .. " " .. quote(luainstaller .. "/bin/luai.lua"),
        "-b --file --file-mode no-extract",
        "--lua-prefix " .. quote(PREFIX),
        "--max-deps 200",
        "-o " .. quote(OUT .. "/yaca"),
        quote(ROOT .. "/src/main.lua"),
    }, " ")
    say("luainstaller", deps.luainstaller.version)
    if not os.execute('cd /d "' .. ROOT:gsub("/", "\\") .. '" && ' .. command) then die("luainstaller failed") end
    for _, candidate in ipairs({ OUT .. "/yaca.exe", OUT .. "/yaca/yaca.exe" }) do
        if exists(candidate) then return candidate end
    end
    die("luainstaller produced no yaca.exe under " .. OUT)
end

-- Check the PE header and imports of the final executable for Windows XP compatibility.
--@param exe string Executable path.
--@return nil No return value.
--@effect Runs objdump; stops the build on any violation and writes build/out/imports.txt.
local function audit(exe)
    local dump = capture(quote(OBJDUMP) .. " -p " .. quote(exe))
    write_file(OUT .. "/imports.txt", dump)
    if not dump:find("file format pei%-i386") then die("yaca.exe is not a 32-bit PE") end
    local subsystem = dump:match("Subsystem%s+(%x+)")
    if subsystem ~= "00000002" then die("subsystem is " .. tostring(subsystem) .. ", expected 2 (Windows GUI)") end
    local major = dump:match("MajorSubsystemVersion%s+(%d+)")
    local minor = dump:match("MinorSubsystemVersion%s+(%d+)")
    if major ~= "5" or minor ~= "1" then die("subsystem version is " .. tostring(major) .. "." .. tostring(minor)) end
    for dll in dump:gmatch("DLL Name: ([%w%._%-]+)") do
        if not ALLOWED_DLLS[dll:lower()] then die("unexpected DLL import: " .. dll) end
    end
    for _, banned in ipairs(BANNED_IMPORTS) do
        if dump:find(banned, 1, true) then die("post-XP import found: " .. banned) end
    end
    say("audit", "PE32 GUI 5.1, imports limited to system DLLs present on XP")
end

-- Run the complete build.
--@param none Uses the global arg table.
--@return nil No return value.
--@effect Builds build/out/yaca.exe or exits with an error.
local function main()
    if arg[1] == "clean" then
        for _, path in ipairs({ SRC, OBJ, PREFIX, GEN, OUT, BUILD .. "/tools" }) do rmtree(path) end
        say("clean done (cache kept)")
        return
    end
    if not exists(GCC) then die("i686 gcc not found at " .. GCC .. " (set YACA_MINGW32)") end
    local machine = capture(quote(GCC) .. " -dumpmachine"):gsub("%s+", "")
    if machine ~= "i686-w64-mingw32" then die("compiler targets " .. machine .. ", need i686-w64-mingw32") end
    mkdir(CACHE)
    local lua_dir = extract(deps.lua, fetch(deps.lua))
    local tls_dir = extract(deps.mbedtls, fetch(deps.mbedtls))
    local pem = fetch(deps.cacert)
    local luainstaller = fetch_luainstaller()
    build_library(lua_dir, tls_dir, pem)
    local host_lua = build_host_lua(lua_dir)
    local wrapper = write_wrapper(build_resources())
    local exe = package(luainstaller, wrapper, host_lua)
    run({ STRIP, "--strip-all", exe }, "strip")
    audit(exe)
    if exe ~= OUT .. "/yaca.exe" then
        write_file(OUT .. "/yaca.exe", read_file(exe))
    end
    local size = #read_file(OUT .. "/yaca.exe")
    say("done", OUT .. "/yaca.exe", string.format("%.1f KiB", size / 1024), "sha256=" .. sha256(OUT .. "/yaca.exe"))
end

main()
