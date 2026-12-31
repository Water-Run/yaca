--[[
Author: WaterRun
Date: 2026-12-26
File: build.lua
Description: Builds the single-file yaca.exe: verifies pinned sources, builds stock Lua 5.5 and a static yaca.native module including Mbed TLS, SQLite, LPeg, PCRE2 and libyaml, packages src/ with luainstaller (no-extract single file) and audits the result for Windows XP compatibility.
]]

-- Usage (from Git Bash in the repository root):
--   lua55 tools/build.lua            build build/out/yaca.exe
--   lua55 tools/build.lua candidate  install in build/candidate while the ordinary output is in use
--   lua55 tools/build.lua dist       build, audit and stage the single release asset
--   lua55 tools/build.lua display    link a test interpreter with the application manifest and icons
--   lua55 tools/build.lua preview <checkout>  test LuaInstaller 1.9 under build/preview
--   lua55 tools/build.lua clean      remove build outputs, keep the download cache
-- Environment:
--   YACA_MINGW32  development i686 msvcrt GCC bin directory, independent of the pinned target CRT
--   YACA_JOBS     concurrent compilers, 1 to 64 (default: half of the processors, at most 8)

local deps = dofile("tools/deps.lua")

local ROOT
do
    local cwd_pipe <close> = assert(io.popen("cd"))
    ROOT = assert(cwd_pipe:read("l")):gsub("\\", "/")
end
local MINGW = (os.getenv("YACA_MINGW32") or "C:/SoftWare/msys2/mingw32/bin"):gsub("\\", "/")
local BUILD = ROOT .. "/build"
local CACHE = BUILD .. "/cache"
local SRC = BUILD .. "/src"
local OBJ = BUILD .. "/obj"
local PREFIX = BUILD .. "/prefix"
local GEN = BUILD .. "/gen"
local PREVIEW = arg[1] == "preview"
local OUT = BUILD .. (PREVIEW and "/preview" or arg[1] == "candidate" and "/candidate" or "/out")

-- Every child command runs with the toolchain first on PATH so gcc finds cc1 and its DLLs.
local PATH_PREFIX = 'set "PATH=' .. MINGW:gsub("/", "\\") .. ';%PATH%" && '

local GCC = MINGW .. "/gcc.exe"
local AR = MINGW .. "/ar.exe"
local OBJDUMP = MINGW .. "/objdump.exe"
local STRIP = MINGW .. "/strip.exe"
local NM = MINGW .. "/nm.exe"

local CFLAGS = {
    "-std=gnu11", "-Os", "-DNDEBUG", "-march=i686", "-mtune=generic",
    "-D_WIN32_WINNT=0x0501", "-DWINVER=0x0501", "-fno-ident",
    "-ffunction-sections", "-fdata-sections", "-fno-asynchronous-unwind-tables", "-fno-unwind-tables",
}

-- Nearly all of the program runs in the interpreter. Built for speed it takes about 50 KB more and saves ten to twenty
-- percent of the time.
local LUA_FLAGS = { "-O2" }
-- Packing is a quarter faster and checksums a third, for 15 KB. Built with -Os, crc32_z together with the messages of zlib
-- and MinGW also matches a generic signature of Microsoft Defender, which then refuses to start the program. See BUILD.md.
-- The other libraries gain nothing that can be measured.
local ZLIB_FLAGS = { "-O2" }

-- Only the console test host uses the preload hook. LuaInstaller registers the static GUI module.
local SYSTEM_LIBRARIES = { "ws2_32", "ole32", "uuid", "gdi32", "comctl32", "z" }
local LINK_EXTRA = {
    "-DluaL_openselectedlibs=yaca_openlibs", OBJ .. "/native/preload.o", OBJ .. "/native/driver.o",
    PREFIX .. "/lib/libyaca.a", PREFIX .. "/lib/liblua.a",
    "-static", "-static-libgcc", "-Wl,--gc-sections", "-L" .. PREFIX .. "/lib",
}
for _, name in ipairs(SYSTEM_LIBRARIES) do LINK_EXTRA[#LINK_EXTRA + 1] = "-l" .. name end

-- Imports that do not exist on Windows XP SP3 or pull a CRT that XP lacks.
local BANNED_IMPORTS = {
    "bcrypt", "BCrypt", "InitializeCriticalSectionEx", "SRWLock", "ConditionVariable",
    "CreateWellKnownSid", "ConvertSidToStringSidA", "ConvertStringSecurityDescriptorToSecurityDescriptorA",
    "getaddrinfo", "freeaddrinfo", "PrintWindow", "CryptProtectData", "CryptUnprotectData",
    "InitOnce", "GetTickCount64", "CancelIoEx", "CancelSynchronousIo",
    "GetFileInformationByHandleEx", "SetFileInformationByHandle", "CreateSymbolicLink",
    "GetFinalPathNameByHandle", "FlsAlloc", "FlsGetValue", "FlsSetValue", "FlsFree",
    "CompareStringEx", "LCMapStringEx", "GetLocaleInfoEx", "CreateEventEx",
    "GetSystemTimePreciseAsFileTime", "WaitOnAddress", "if_nametoindex", "inet_pton",
    "inet_ntop", "freopen_s", "vsnprintf_s", "api-ms-win", "ucrtbase", "VCRUNTIME",
    "SetProcessDpiAwarenessContext", "GetDpiForWindow", "libwinpthread", "libgcc_s",
}

-- Keep the application import policy independent of the packager system DLL list.
local ALLOWED_DLLS = {
    ["kernel32.dll"] = true, ["user32.dll"] = true, ["advapi32.dll"] = true,
    ["shell32.dll"] = true, ["ole32.dll"] = true, ["ws2_32.dll"] = true,
    ["msvcrt.dll"] = true, ["gdi32.dll"] = true, ["comctl32.dll"] = true,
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
--@return string Argument wrapped in quotes when it contains whitespace, quotes or command separators.
local function quote(value)
    if value:find('[%s"&|<>^()]') then
        return '"' .. value:gsub('"', '\\"') .. '"'
    end
    return value
end

-- Run a command and stop the build when it fails.
--@param arguments table Program and arguments, quoted individually.
--@param description string What the command does, for the failure message.
--@return nil No return value.
--@effect Starts a child process; exits the build on a non-zero status.
--@error Stops the build if the child command fails.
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
--@error Stops the build if the command cannot run, returns a nonzero status or its output cannot be read.
local function capture(command)
    local pipe, message = io.popen(PATH_PREFIX .. command, "r")
    if not pipe then die(tostring(message)) end
    local output, err = pipe:read("a")
    local ok = pipe:close()
    if not output or not ok then die("command failed: " .. command .. (err and ("\n" .. err) or "")) end
    return output
end

-- Test whether a path exists.
--@param path string File or directory path.
--@return boolean True when the path can be opened or listed.
--@effect Queries cmd.exe for directories when opening the path as a file fails.
local function exists(path)
    local file = io.open(path, "rb")
    if file then file:close() return true end
    return os.execute('if exist "' .. path:gsub("/", "\\") .. '" (exit 0) else (exit 1)') == true
end

-- Create a directory and its parents.
--@param path string Directory path with forward slashes.
--@return nil No return value.
--@effect Creates directories.
--@error Stops the build if directory creation fails.
local function mkdir(path)
    if not os.execute('if not exist "' .. path:gsub("/", "\\") .. '" mkdir "' .. path:gsub("/", "\\") .. '"') then
        die("cannot create " .. path)
    end
end

-- Delete a directory tree.
--@param path string Directory path with forward slashes.
--@return nil No return value.
--@effect Removes files.
--@error Stops the build if the directory tree cannot be removed.
local function rmtree(path)
    if not os.execute('if exist "' .. path:gsub("/", "\\") .. '" rmdir /s /q "' .. path:gsub("/", "\\") .. '"') then
        die("cannot clean " .. path)
    end
end

-- Remove one named build product if present, preserving all adjacent files.
--@param path string Absolute file path of the build product.
--@return nil No return value.
--@effect Deletes the named file.
--@error Stops if the existing file cannot be removed.
local function remove_product(path)
    if exists(path) then
        local ok, err = os.remove(path)
        if not ok then die("cannot remove " .. path .. ": " .. tostring(err)) end
    end
end

-- Read a whole file.
--@param path string File path.
--@return string File bytes.
--@error Stops the build when the file cannot be read.
local function read_file(path)
    local file = io.open(path, "rb")
    if not file then die("cannot read " .. path) end
    local data, err = file:read("a")
    file:close()
    if not data then die("cannot read " .. path .. ": " .. tostring(err)) end
    return data
end

-- Write a whole file.
--@param path string File path.
--@param data string Bytes to write.
--@return nil No return value.
--@effect Creates or replaces the file; stops the build on failure.
--@error Stops on an open, write or close failure.
local function write_file(path, data)
    local file = io.open(path, "wb")
    if not file then die("cannot write " .. path) end
    local written, write_err = file:write(data)
    local closed, close_err = file:close()
    if not written or not closed then die("cannot write " .. path .. ": " .. tostring(write_err or close_err)) end
end

-- Compute the SHA-256 of a file with certutil, which every supported build host has.
--@param path string File path.
--@return string Lower-case hexadecimal digest, or empty text if the successful output has no digest.
--@effect Starts certutil.
--@error Stops if certutil fails.
local function sha256(path)
    local output = capture('certutil -hashfile "' .. path:gsub("/", "\\") .. '" SHA256')
    local digest = output:match("\n%s*([%x ]+)\r?\n")
    return digest and digest:gsub(" ", ""):lower() or ""
end

-- Download a pinned file into the cache when missing and verify its digest.
--@param entry table Dependency entry with url, file and sha256.
--@return string Path of the verified cached file.
--@effect May download over the network; stops the build on a digest mismatch.
--@error Stops on a failed download, digest mismatch or failure to install a verified file.
local function fetch(entry)
    local path = CACHE .. "/" .. entry.file
    local input = path
    if not exists(path) then
        say("download", entry.url)
        input = path .. ".part"
        run({ "curl", "-fsSL", "--retry", "3", "--retry-all-errors", "-o", input, entry.url }, "download " .. entry.file)
    end
    local digest = sha256(input)
    if digest ~= entry.sha256 then
        die(entry.file .. " digest " .. digest .. " does not match the pinned " .. entry.sha256)
    end
    if input ~= path then
        local ok, err = os.rename(input, path)
        if not ok then die("cannot install " .. path .. ": " .. tostring(err)) end
    end
    return path
end

-- Unpack one archive with the tar.exe that comes with Windows 10 and later, or with the one on PATH.
--@param archive string Verified archive.
--@param directory string Existing directory that receives the members.
--@param description string What the command does, for the failure message.
--@return nil No return value.
--@effect Writes files below the directory.
--@error Stops the build if the archive cannot be unpacked.
local function unpack_archive(archive, directory, description)
    local system_tar = (os.getenv("SystemRoot") or "C:/Windows"):gsub("\\", "/") .. "/System32/tar.exe"
    if exists(system_tar) then
        run({ system_tar, "-xf", archive, "-C", directory }, description)
    else
        run({ "tar", "--force-local", "-xf", archive, "-C", directory }, description)
    end
end

-- Use the exact committed launcher sources, ignoring worktree edits in the dependency cache.
--@param checkout string LuaInstaller release checkout or explicit preview repository.
--@param entry table Directory identity and verified commit.
--@return string Build-local generator root.
--@effect Exports the selected tree without modifying the generator or the dependency checkout.
--@error Stops if the selected revision cannot be exported.
local function generator(checkout, entry)
    local root = SRC .. "/" .. entry.directory .. "-generator"
    local archive = OBJ .. "/generator.tar"
    mkdir(OBJ)
    mkdir(root)
    run({ "git", "-C", checkout, "archive", "--format=tar", "-o", archive, entry.commit }, "export LuaInstaller")
    unpack_archive(archive, root, "unpack verified LuaInstaller")
    return root
end

-- Clone the pinned luainstaller release into the cache and check its commit.
--@param none No arguments.
--@return string Path of the luainstaller checkout.
--@effect May clone over the network; stops the build when the commit differs.
--@error Stops if the checkout cannot be obtained or does not match the pinned commit.
local function fetch_luainstaller()
    local entry = deps.luainstaller
    local probe = io.popen('curl.exe -fsSL --max-time 8 https://api.github.com/repos/Water-Run/luainstaller/releases/latest 2>NUL')
    local data = probe and probe:read("a")
    if probe then probe:close() end
    local release = data and data:match('"tag_name"%s*:%s*"(v%d+%.%d+%.%d+)"')
    if release and release ~= entry.tag then
        die("LuaInstaller " .. release .. " is available. Verify its tag and refresh tools/deps.lua and the notices before packaging.")
    elseif not release then say("release lookup unavailable, using verified LuaInstaller", entry.tag) end
    local path = CACHE .. "/" .. entry.directory
    if not exists(path .. "/bin/luai.lua") then
        say("clone luainstaller", entry.tag)
        run({ "git", "clone", "-q", "--depth", "1", "--branch", entry.tag, entry.url, path }, "clone luainstaller")
    end
    local head = capture('git -C "' .. path .. '" rev-parse HEAD'):gsub("%s+", "")
    if head ~= entry.commit then die("luainstaller commit " .. head .. " is not the pinned " .. entry.commit) end
    return generator(path, entry)
end

-- Extract a verified archive into build/src unless it is already there.
--@param entry table Dependency entry with directory name.
--@param archive string Verified archive path.
--@return string Extracted source directory.
--@effect Runs tar and applies the entry's verified patch, if it has one.
--@error Stops if archive extraction or the pinned patch check or application fails.
local function extract(entry, archive)
    local directory = SRC .. "/" .. entry.directory
    local stamp = directory .. "/.yaca-ready"
    local identity = entry.sha256 .. "\n" .. (entry.patch_sha256 or "") .. "\n"
    local patch = entry.patch and (ROOT .. "/" .. entry.patch)
    if patch and sha256(patch) ~= entry.patch_sha256 then die(entry.patch .. " digest does not match deps.lua") end
    if exists(stamp) and read_file(stamp) == identity then return directory end
    rmtree(directory)
    mkdir(SRC)
    say("extract", entry.file)
    unpack_archive(archive, SRC, "extract " .. entry.file)
    if patch then
        local bundled = capture("git --exec-path"):gsub("%s+$", "") .. "/../../../usr/bin/patch.exe"
        local patch_tool = exists(bundled) and bundled or "patch"
        say("patch", entry.patch)
        run({ patch_tool, "--batch", "--forward", "--fuzz=0", "-p1", "-d", directory, "-i", patch }, "apply " .. entry.patch)
    end
    write_file(stamp, identity)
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

-- Compile the development-only comment checker against pinned native grammar sources.
--@param lua_dir string Verified Lua sources.
--@return nil No return value.
--@effect Extracts the three parser archives and links a standalone audit executable.
--@error Fails if the regular build has not yet produced the Lua library or a digest does not match.
local function build_auditor(lua_dir)
    local inputs = {
        { "tree-sitter", "tree-sitter", "0.25.10", "ad5040537537012b16ef6e1210a572b927c7cdc2b99d1ee88d44a7dcdc3ff44c" },
        { "tree-sitter-grammars", "tree-sitter-lua", "0.5.0", "cf01b93f4b61b96a6d27942cf28eeda4cbce7d503c3bef773a8930b3d778a2d9" },
        { "tree-sitter", "tree-sitter-c", "0.24.2", "2eeb4db31f8fa0865e45488503d13403923bcb485a1bdb637abff8c42dd97364" },
    }
    local roots = {}
    for i, input in ipairs(inputs) do
        local org, name, version, digest = table.unpack(input)
        local entry = { url = "https://codeload.github.com/" .. org .. "/" .. name .. "/tar.gz/refs/tags/v" .. version,
            directory = name .. "-" .. version, file = name .. "-v" .. version .. ".tar.gz", sha256 = digest }
        roots[i] = extract(entry, fetch(entry))
    end
    local core = roots[1] .. "/lib"
    mkdir(BUILD .. "/host")
    run({ GCC, "-std=gnu11", "-O1", "-static", "-I" .. core .. "/include", "-I" .. core .. "/src",
        "-I" .. lua_dir .. "/src", "tools/syntax.c", core .. "/src/lib.c", roots[2] .. "/src/parser.c",
        roots[2] .. "/src/scanner.c", roots[3] .. "/src/parser.c", PREFIX .. "/lib/liblua.a",
        "-o", BUILD .. "/host/comments.exe" }, "build comment checker")
end

-- Choose how many compilers may run together, leaving half of the processors to the desktop.
--@param none Reads YACA_JOBS and the processor count reported by Windows.
--@return integer Number of concurrent compiler processes, from 1 through 8 unless YACA_JOBS sets it.
local function job_limit()
    local chosen = math.tointeger(tonumber(os.getenv("YACA_JOBS") or ""))
    if chosen and chosen >= 1 and chosen <= 64 then return chosen end
    local processors = math.tointeger(tonumber(os.getenv("NUMBER_OF_PROCESSORS") or "")) or 2
    return math.max(1, math.min(8, processors // 2))
end

-- Compile a set of C sources to objects, skipping objects that already exist.
--@param sources table Absolute source paths.
--@param out_directory string Directory receiving the objects.
--@param includes table Include directories.
--@param extra table Additional compiler flags.
--@return table Object paths in source order.
--@effect Starts one compiler process per missing object, a bounded number at a time, and prints their diagnostics.
--@error Stops on compiler or object installation failure after the running compilers end; a partial object is never reused.
local function compile(sources, out_directory, includes, extra)
    mkdir(out_directory)
    local objects, built = {}, 0
    local running, limit = {}, job_limit()
    -- Wait for the oldest compiler, show its messages and install the finished object.
    --@param none Uses the queue of started compilers.
    --@return string|nil Failure description, or nil when the object was installed.
    --@effect Closes one child pipe and renames its partial object.
    local function collect()
        local job = table.remove(running, 1)
        local output = job.pipe:read("a") or ""
        local ok = job.pipe:close()
        if output ~= "" then io.write(output) io.flush() end
        if not ok then return "compile " .. job.source .. "\n  " .. job.command end
        local renamed, err = os.rename(job.partial, job.object)
        if not renamed then return "cannot install " .. job.object .. ": " .. tostring(err) end
        built = built + 1
    end
    -- Let every started compiler finish before the build stops, so none writes into a later run.
    --@param message string First failure.
    --@return nil Does not return.
    --@effect Drains the queue, then exits the build.
    local function abort(message)
        while #running > 0 do collect() end
        die(message)
    end
    for _, source in ipairs(sources) do
        local object = out_directory .. "/" .. source:match("([^/]+)%.c$") .. ".o"
        objects[#objects + 1] = object
        if not exists(object) then
            local arguments = { GCC }
            if source:match("/loslib%.c$") then
                arguments[#arguments + 1] = "-D_TIME_BITS=64"
                arguments[#arguments + 1] = "-DYACA_LUA_CLOCK"
                arguments[#arguments + 1] = "-include"
                arguments[#arguments + 1] = ROOT .. "/native/clock64.h"
            end
            for _, flag in ipairs(CFLAGS) do arguments[#arguments + 1] = flag end
            for _, flag in ipairs(extra or {}) do arguments[#arguments + 1] = flag end
            for _, include in ipairs(includes) do arguments[#arguments + 1] = "-I" .. include end
            arguments[#arguments + 1] = "-c"
            arguments[#arguments + 1] = source
            arguments[#arguments + 1] = "-o"
            local partial = object .. ".part"
            arguments[#arguments + 1] = partial
            for index, value in ipairs(arguments) do arguments[index] = quote(value) end
            local command = table.concat(arguments, " ")
            if #running >= limit then
                local failure = collect()
                if failure then abort(failure) end
            end
            local pipe, message = io.popen(PATH_PREFIX .. command .. " 2>&1", "r")
            if not pipe then abort("cannot start the compiler: " .. tostring(message)) end
            running[#running + 1] = { pipe = pipe, source = source, object = object, partial = partial, command = command }
        end
    end
    while #running > 0 do
        local failure = collect()
        if failure then abort(failure) end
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

-- Generate the C source embedding the re module of the verified LPeg archive.
--@param lpeg string Extracted LPeg source tree.
--@return string Generated C file path.
--@effect Writes build/gen/lpeg_re.c.
local function generate_re(lpeg)
    mkdir(GEN)
    local source = read_file(lpeg .. "/re.lua")
    local out = { "/* Generated by tools/build.lua from " .. deps.lpeg.file .. " re.lua; do not edit. */",
        "#include <stddef.h>", "const char yaca_lpeg_re[] = {" }
    for first = 1, #source, 24 do
        out[#out + 1] = table.concat({ source:byte(first, math.min(first + 23, #source)) }, ",") .. ","
    end
    out[#out + 1] = "0};"
    out[#out + 1] = "const size_t yaca_lpeg_re_size = sizeof(yaca_lpeg_re) - 1;"
    local path = GEN .. "/lpeg_re.c"
    write_file(path, table.concat(out, "\n") .. "\n")
    return path
end

-- Copy the distributed generic PCRE2 configuration, public header and character tables, as its
-- non-CMake build instructions describe. The public header goes to a directory of its own so the
-- generic config.h is visible only while PCRE2 itself is compiled.
--@param pcre2 string Extracted PCRE2 source tree.
--@return string Directory holding pcre2.h for the binding.
--@return string Directory holding config.h and pcre2_chartables.c for the library.
--@effect Writes build/gen/pcre2/include and build/gen/pcre2/build.
local function generate_pcre2(pcre2)
    local include, private = GEN .. "/pcre2/include", GEN .. "/pcre2/build"
    mkdir(include)
    mkdir(private)
    write_file(include .. "/pcre2.h", read_file(pcre2 .. "/src/pcre2.h.generic"))
    write_file(private .. "/config.h", read_file(pcre2 .. "/src/config.h.generic"))
    write_file(private .. "/pcre2_chartables.c", read_file(pcre2 .. "/src/pcre2_chartables.c.dist"))
    return include, private
end

-- Write the version macros libyaml's autotools build would put in config.h.
--@param none Uses the pinned dependency entry.
--@return string Directory holding the generated config.h.
--@effect Writes build/gen/yaml/config.h.
local function generate_yaml()
    local directory = GEN .. "/yaml"
    mkdir(directory)
    local major, minor, patch = deps.libyaml.version:match("^(%d+)%.(%d+)%.(%d+)$")
    write_file(directory .. "/config.h", table.concat({
        "/* Generated by tools/build.lua for " .. deps.libyaml.file .. "; do not edit. */",
        "#define YAML_VERSION_MAJOR " .. major, "#define YAML_VERSION_MINOR " .. minor,
        "#define YAML_VERSION_PATCH " .. patch, '#define YAML_VERSION_STRING "' .. deps.libyaml.version .. '"', "" }, "\n"))
    return directory
end

-- Turn the circular source artwork into the native renderer's ordered geometry table.
--@param none Reads the checked-in SVG, whose orbit and faces use named circles.
--@return nil No return value.
--@effect Writes build/gen/mark.inc for the current build.
--@error Stops on an unexpected layer order, missing coordinate or invalid color.
local function generate_mark()
    local names = { "orbit", "planet", "eye", "pupil", "smile", "satellite", "moonEye", "moonPupil", "moonSmile" }
    local layers, rows = {}, {}
    for tag in read_file(ROOT .. "/logo.svg"):gmatch("<circle%s+([^>]+)/>") do
        local a = {}
        for key, value in tag:gmatch('([%w%-]+)="([^"]+)"') do a[key] = value end
        if a.id then layers[a.id] = a end
    end
    for _, name in ipairs(names) do
        local a = layers[name]
        if not a then die("missing logo layer: " .. name) end
        local ink = (a.stroke or a.fill or ""):match("^#(%x%x%x%x%x%x)$")
        local on, off = (a["stroke-dasharray"] or "0 0"):match("^([%d.]+) ([%d.]+)$")
        if not ink or not on then die("invalid logo stroke: " .. a.id) end
        local ratio = a.transform and assert(tonumber(a.transform:match("scale%(1 ([%d.]+)%)"))) or 1
        rows[#rows + 1] = string.format("  {%.8f, %.8f, %.8f, %.8f, %.8f, %.8f, %.8f, %.8f, 0x%s},",
            assert(tonumber(a.cx)), assert(tonumber(a.cy)), assert(tonumber(a.r)),
            tonumber(a["stroke-width"]) or 0, tonumber(on), tonumber(off), -(tonumber(a["stroke-dashoffset"]) or 0), ratio, ink)
    end
    write_file(GEN .. "/mark.inc", "static const mark_circle artwork[] = {\n" .. table.concat(rows, "\n") .. "\n};\n")
    -- The official monochrome GitHub SVG uses one closed sequence of absolute cubic curves.
    local svg = read_file(ROOT .. "/third_party/brands/github.svg")
    local curve = assert(svg:match(' d="M([%d%. C]+)V0Z"'), "unexpected GitHub mark")
    local points = {}
    for x, y in curve:gmatch("([%d%.]+) ([%d%.]+)") do
        points[#points + 1] = string.format("%d, %d,", math.floor(x * 100 + 0.5), math.floor(y * 100 + 0.5))
    end
    assert(#points > 3 and #points % 3 == 1 and points[1] == points[#points], "invalid GitHub curves")
    write_file(GEN .. "/github.inc", "static const short github_points[] = {\n" .. table.concat(points, "\n") .. "\n};\n")
end

-- Archive objects through a response file so long paths stay within the cmd.exe limit.
--@param name string Library file name relative to the prefix lib directory.
--@param objects table Ordered object paths.
--@return nil No return value.
--@effect Replaces the named static archive and writes its response file.
--@error Stops the build if writing the response or creating the archive fails.
local function archive(name, objects)
    local library = PREFIX .. "/lib/" .. name
    local response = OBJ .. "/" .. name .. ".rsp"
    local quoted = {}
    for index, object in ipairs(objects) do quoted[index] = quote(object) end
    write_file(response, table.concat(quoted, "\n") .. "\n")
    remove_product(library)
    run({ AR, "rcs", library, "@" .. response }, "archive " .. name)
    say("static library", library, tostring(#objects) .. " objects")
end

-- Names of the C library that the toolchain supplies itself or resolves to an old export, so that no import of this name
-- arises. The check of the finished program confirms it.
local SUPPLIED = {}
for name in ("__acrt_iob_func _localtime32 _mktime32 atan2 exp fmod sqrt strnicmp strtoll"):gmatch("%S+") do SUPPLIED[name] = true end

-- Compare the system functions that our own code links with those known from Windows 2000 SP4 and XP SP3. The check of
-- the finished program decides. This one names a new function before anything is packaged.
--@param objects table Object files.
--@return nil No return value.
--@effect Runs nm.
--@error Stops the build at a function without evidence. Such a function is looked up at run time.
local function check_functions(objects)
    local known, parts, exported, own = {}, {}, {}, {}
    for name in read_file(ROOT .. "/tools/nt5-imports.txt"):gmatch("%.dll ([%w_]+)") do known[name] = true end
    for index, object in ipairs(objects) do parts[index] = quote(object) end
    local crt = capture(quote(GCC) .. " -print-file-name=libmsvcrt.a"):gsub("%s+$", "")
    for name in capture(quote(NM) .. " " .. quote(crt)):gmatch(" I __imp__([%w_]+)") do exported[name] = true end
    if not exported.malloc then die("no list of C library functions in " .. crt) end
    local listing = capture(quote(NM) .. " " .. table.concat(parts, " "))
    for name in listing:gmatch(" [TDBC] _([%w_]+)") do own[name] = true end
    for symbol, size in listing:gmatch(" U _([%w_]+)(@?)") do
        local name = symbol:gsub("^_imp__", "")
        if not known[name] and not own[name] and (size == "@" or exported[name] and not SUPPLIED[name]) then
            die("unverified Windows 2000/XP function " .. name)
        end
    end
end

-- Build stock Lua and the static yaca.native module with its TLS implementation, CA bundle and script libraries.
--@param lua_dir string Extracted Lua source directory.
--@param tls_dir string Extracted and patched Mbed TLS directory.
--@param pem string Verified CA bundle path.
--@param markdown string Extracted MD4C source tree.
--@param expat string Extracted Expat source tree.
--@param sqlite string Extracted SQLite amalgamation directory.
--@param lpeg string Extracted LPeg source tree.
--@param pcre2 string Extracted PCRE2 source tree.
--@param yaml string Extracted libyaml source tree.
--@return nil No return value.
--@effect Compiles sources and writes build/prefix/{include,lib}.
local function build_library(lua_dir, tls_dir, pem, markdown, expat, sqlite, lpeg, pcre2, yaml)
    mkdir(OBJ)
    local stamp = OBJ .. "/dependency-inputs.txt"
    local zlib = extract(deps.zlib, fetch(deps.zlib))
    local stb = fetch(deps.stb)
    local identity = table.concat({ deps.lua.sha256, deps.mbedtls.sha256, deps.mbedtls.patch_sha256,
        deps.mingw_crt.sha256, deps.zlib.sha256, read_file(ROOT .. "/native/clock64.h"),
        read_file(ROOT .. "/native/clock64.c"),
        GCC, capture(quote(GCC) .. " -dumpfullversion -dumpversion"), table.concat(CFLAGS, " "), table.concat(LUA_FLAGS, " "),
        table.concat(ZLIB_FLAGS, " ") }, "\n")
    if not exists(stamp) or read_file(stamp) ~= identity then
        rmtree(OBJ .. "/lua")
        rmtree(OBJ .. "/mbedtls")
        rmtree(OBJ .. "/zlib")
        write_file(stamp, identity)
    end
    local lua_sources = {}
    for _, name in ipairs(c_files(lua_dir .. "/src")) do
        if name ~= "lua.c" and name ~= "luac.c" then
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
    native_sources[#native_sources + 1] = generate_re(lpeg)
    native_sources[#native_sources + 1] = markdown .. "/src/md4c.c"
    native_sources[#native_sources + 1] = markdown .. "/src/entity.c"
    for _, name in ipairs({ "xmlparse", "xmlrole", "xmltok", "xcs" }) do
        native_sources[#native_sources + 1] = expat .. "/lib/" .. name .. ".c"
    end
    generate_mark()
    mkdir(PREFIX .. "/include")
    mkdir(PREFIX .. "/lib")
    local compression = {}
    for _, unit in ipairs({ "adler32", "compress", "crc32", "deflate", "inffast", "inflate", "inftrees",
        "trees", "uncompr", "zutil" }) do compression[#compression + 1] = zlib .. "/" .. unit .. ".c" end
    archive("libz.a", compile(compression, OBJ .. "/zlib", { zlib }, ZLIB_FLAGS))
    for _, header in ipairs({ "zlib.h", "zconf.h" }) do
        write_file(PREFIX .. "/include/" .. header, read_file(zlib .. "/" .. header))
    end
    write_file(GEN .. "/stb_image.h", read_file(stb))
    for _, header in ipairs({ "lua.h", "luaconf.h", "lualib.h", "lauxlib.h", "lua.hpp" }) do
        write_file(PREFIX .. "/include/" .. header, read_file(lua_dir .. "/src/" .. header))
    end
    -- Keep the OS module self-contained for the audit host and standalone relinking.
    lua_sources[#lua_sources + 1] = ROOT .. "/native/clock64.c"
    archive("liblua.a", compile(lua_sources, OBJ .. "/lua", { lua_dir .. "/src" }, LUA_FLAGS))
    -- Cache a byte-exact dependency snapshot. Include generated geometry and all local headers.
    local fingerprint = { identity, deps.expat.sha256, deps.md4c.sha256, deps.stb.sha256,
        deps.sqlite.sha256, deps.lpeg.sha256, deps.pcre2.sha256, deps.libyaml.sha256 }
    local regex_include, regex_private = generate_pcre2(pcre2)
    local yaml_config = generate_yaml()
    for _, path in ipairs({ ROOT .. "/native/yaca.h", ROOT .. "/native/expat_config.h", GEN .. "/mark.inc",
        GEN .. "/github.inc", ROOT .. "/tools/driver.c", ROOT .. "/tools/preload.c" }) do
        fingerprint[#fingerprint + 1] = read_file(path)
    end
    for _, path in ipairs(native_sources) do fingerprint[#fingerprint + 1] = read_file(path) end
    local native_stamp = OBJ .. "/native-inputs"
    local snapshot = table.concat(fingerprint, "\0")
    if not exists(native_stamp) or read_file(native_stamp) ~= snapshot then
        rmtree(OBJ .. "/native")
        write_file(native_stamp, snapshot)
    end
    local codec = extract(deps.libarchive, fetch(deps.libarchive)) .. "/libarchive"
    local includes = { PREFIX .. "/include", tls_dir .. "/include", markdown .. "/src", expat .. "/lib", ROOT .. "/native", GEN, codec, sqlite,
        regex_include, yaml .. "/include" }
    local flags = { "-Wall", "-Wextra", "-Wno-unused-parameter", "-DXML_STATIC" }
    local objects = compile(native_sources, OBJ .. "/native", includes, flags)
    check_functions(objects)
    local tls_clock = { "-include", ROOT .. "/native/clock64.h" }
    for _, object in ipairs(compile(tls_sources, OBJ .. "/mbedtls", { tls_dir .. "/include", tls_dir .. "/library" }, tls_clock)) do
        objects[#objects + 1] = object
    end
    local readers = {}
    for _, name in ipairs({ "archive_entry", "archive_entry_sparse", "archive_entry_xattr", "archive_read",
        "archive_read_open_memory", "archive_read_support_filter_gzip", "archive_read_support_format_cab",
        "archive_read_support_format_rar", "archive_read_support_format_rar5", "archive_read_support_format_tar",
        "archive_string", "archive_string_sprintf", "archive_time", "archive_util", "archive_virtual",
        "archive_windows", "archive_blake2sp_ref", "archive_blake2s_ref", "archive_acl", "archive_check_magic",
        "archive_crc32", "archive_ppmd7",
        -- Readers used only by the lua tool's archive module. Without a configured crypto backend the
        -- cryptor and HMAC units are stubs, so encrypted ZIP members report an error.
        "archive_read_support_format_zip", "archive_read_support_format_raw", "archive_read_support_format_iso9660",
        "archive_cryptor", "archive_hmac", "archive_ppmd8", "archive_rb", "archive_read_add_passphrase" }) do readers[#readers + 1] = codec .. "/" .. name .. ".c" end
    local platform = ROOT .. "/native/archive_port"
    local marker = OBJ .. "/archive-inputs"
    local stamp = table.concat({ identity, deps.libarchive.sha256, read_file(platform .. "/config.h") }, "\n")
    if not exists(marker) or read_file(marker) ~= stamp then
        rmtree(OBJ .. "/archive")
        write_file(marker, stamp)
    end
    for _, object in ipairs(compile(readers, OBJ .. "/archive", { platform, codec, zlib },
        { "-DHAVE_CONFIG_H=1", "-DLIBARCHIVE_STATIC", "-DNTDDI_VERSION=0x05010000", "-Os" })) do
        objects[#objects + 1] = object
    end
    -- Compile one pinned library into its own object directory, rebuilt when its inputs change.
    --@param sources table Absolute source paths.
    --@param name string Object directory name under build/obj.
    --@param paths table Include directories.
    --@param extra table Library-specific compiler flags.
    --@param digest string Verified archive digest.
    --@return nil No return value.
    --@effect Writes objects and an inputs stamp, and appends the objects to the static library list.
    local function component(sources, name, paths, extra, digest)
        local directory = OBJ .. "/" .. name
        local inputs = table.concat({ identity, digest, table.concat(extra, " ") }, "\n")
        if not exists(directory .. "/inputs.txt") or read_file(directory .. "/inputs.txt") ~= inputs then
            rmtree(directory)
            mkdir(directory)
            write_file(directory .. "/inputs.txt", inputs)
        end
        for _, object in ipairs(compile(sources, directory, paths, extra)) do objects[#objects + 1] = object end
    end
    -- SQLite 3.53 keeps the XP-compatible Windows layer. Drop extension loading, ANSI paths, mutexes and
    -- unused interfaces. A read-only connection is enforced by the binding, not by a compile option.
    component({ sqlite .. "/sqlite3.c" }, "sqlite", { sqlite }, { "-DSQLITE_THREADSAFE=0",
        "-DSQLITE_OMIT_LOAD_EXTENSION", "-DSQLITE_DEFAULT_MEMSTATUS=0", "-DSQLITE_OMIT_DEPRECATED", "-DSQLITE_DQS=0",
        "-DSQLITE_MAX_EXPR_DEPTH=200", "-DSQLITE_OMIT_SHARED_CACHE", "-DSQLITE_OMIT_PROGRESS_CALLBACK",
        "-DSQLITE_OMIT_DECLTYPE", "-DSQLITE_OMIT_AUTOINIT", "-DSQLITE_LIKE_DOESNT_MATCH_BLOBS",
        "-DSQLITE_WIN32_NO_ANSI", "-DSQLITE_ENABLE_MATH_FUNCTIONS" }, deps.sqlite.sha256)
    local patterns = {}
    for _, name in ipairs({ "lpcap", "lpcode", "lpcset", "lptree", "lpvm" }) do patterns[#patterns + 1] = lpeg .. "/" .. name .. ".c" end
    component(patterns, "lpeg", { lpeg, lua_dir .. "/src" }, {}, deps.lpeg.sha256)
    -- PCRE2's 8-bit interpreter with Unicode support. The units for JIT, DFA matching, pattern
    -- conversion, serialization, substitution and table generation are not needed by the binding.
    local regex = { regex_private .. "/pcre2_chartables.c" }
    for _, name in ipairs({ "auto_possess", "chkdint", "compile", "compile_cgroup", "compile_class", "context", "error",
        "extuni", "find_bracket", "match", "match_data", "newline", "ord2utf", "pattern_info", "script_run",
        "string_utils", "study", "tables", "ucd", "valid_utf", "xclass" }) do
        regex[#regex + 1] = pcre2 .. "/src/pcre2_" .. name .. ".c"
    end
    component(regex, "pcre2", { regex_private, regex_include, pcre2 .. "/src" }, { "-DHAVE_CONFIG_H",
        "-DPCRE2_CODE_UNIT_WIDTH=8", "-DPCRE2_STATIC", "-DSUPPORT_UNICODE", "-DHAVE_STDINT_H", "-DHAVE_INTTYPES_H" },
        deps.pcre2.sha256 .. deps.pcre2.patch_sha256)
    local parser = {}
    for _, name in ipairs({ "api", "reader", "scanner", "parser" }) do parser[#parser + 1] = yaml .. "/src/" .. name .. ".c" end
    component(parser, "yaml", { yaml_config, yaml .. "/include" }, { "-DHAVE_CONFIG_H", "-DYAML_DECLARE_STATIC" },
        deps.libyaml.sha256)
    archive("libyaca.a", objects)
    compile({ ROOT .. "/tools/preload.c", ROOT .. "/tools/driver.c" }, OBJ .. "/native", includes, flags)
end

-- Link a 32-bit console interpreter from the same static library, used to run luainstaller and tests.
--@param lua_dir string Extracted Lua source directory.
--@param display boolean Include the same manifest, DPI settings and icons as the packaged application.
--@return string Interpreter path.
--@effect Links lua.exe for ordinary tools, or display.exe with the GUI resources for isolated layout tests.
--@error Stops if compilation of the application resources or the final link fails.
local function build_host_lua(lua_dir, display)
    mkdir(BUILD .. "/host")
    local exe = BUILD .. (display and "/host/display.exe" or "/host/lua.exe")
    local arguments = { GCC }
    for _, flag in ipairs(CFLAGS) do arguments[#arguments + 1] = flag end
    arguments[#arguments + 1] = "-I" .. lua_dir .. "/src"
    arguments[#arguments + 1] = lua_dir .. "/src/lua.c"
    if display then
        -- Keep the resource separate from the cached object compiled from native/display.c.
        local resource = OBJ .. "/display-resources.o"
        run({ MINGW .. "/windres.exe", "-I", ROOT .. "/native", "-i", ROOT .. "/native/yaca.rc",
            "-O", "coff", "-o", resource }, "compile display resources")
        arguments[#arguments + 1] = resource
    end
    for _, flag in ipairs(LINK_EXTRA) do arguments[#arguments + 1] = flag end
    arguments[#arguments + 1] = "-Wl,--export-all-symbols"
    arguments[#arguments + 1] = "-o"
    arguments[#arguments + 1] = exe
    run(arguments, "link test interpreter")
    say("host interpreter", exe)
    return exe
end

-- Prepare a private GCC target profile. The MSYS2 compiler defaults to Pentium 4 even
-- for its own static CRT. Recompile the linked numeric and time helpers from upstream
-- for plain i686. Neither the toolchain installation nor LuaInstaller is modified.
--@param none Uses the verified MinGW sources and the configured development GCC.
--@return string Child-only environment for LuaInstaller and its compiler subprocesses.
--@effect Builds private static runtime archives and a GCC options file under build/obj.
--@error Stops if the target, installed libraries or source compilation cannot be verified.
local function target_environment()
    local source = extract(deps.mingw_crt, fetch(deps.mingw_crt)) .. "/mingw-w64-crt"
    local version = capture(quote(GCC) .. " -dumpfullversion -dumpversion"):match("^%d+%.%d+%.%d+")
    if not version then die("cannot locate the target GCC version") end
    local target = OBJ .. "/nt5"
    local profile = target .. "/i686-w64-mingw32/" .. version
    local support = MINGW .. "/../lib/gcc/i686-w64-mingw32/" .. version
    if not exists(support .. "/cc1.exe") then die("missing i686 GCC support files: " .. support) end
    mkdir(profile)
    write_file(profile .. "/specs", "*cc1_options:\n+ -march=i686 -mtune=generic\n\n")
    local libraries = {
        { "mingwex", "mingwex", "stdio/mingw_pformat", "gdtoa/strtodg", "gdtoa/misc", "gdtoa/strtopx",
          "gdtoa/smisc", "gdtoa/g__fmt", "misc/__mingw_raise_matherr_ret", "misc/__mingw_has_sse" },
        { "msvcrt", "msvcrt_extra", "misc/_mkgmtime32", "secapi/_localtime32_s", "secapi/_gmtime32_s",
          "misc/msvcr80pre_sse_mxcsr_reset" },
    }
    for _, library in ipairs(libraries) do
        local name = "lib" .. library[1] .. ".a"
        local original = MINGW .. "/../lib/" .. name
        local staging = profile .. "/" .. name
        local members = capture(quote(AR) .. " t " .. quote(original))
        write_file(staging, read_file(original))
        for i = 3, #library do
            local member = "lib32_lib" .. library[2] .. "_a-" .. library[i]:match("[^/]+$") .. ".o"
            if not members:find(member, 1, true) then die("unexpected MinGW runtime layout: " .. member) end
            local object = target .. "/" .. member
            local args = { GCC, "-std=gnu99", "-Os", "-march=i686", "-mtune=generic", "-fno-builtin",
                "-D_CRTBLD", "-D_WIN32_WINNT=0x0501", "-D__MSVCRT_VERSION__=0x600",
                "-D__USE_MINGW_ANSI_STDIO=0", "-I" .. source .. "/include" }
            if library[1] == "msvcrt" then
                args[#args + 1] = "-D__LIBMSVCRT__"
                args[#args + 1] = "-D__LIBMSVCRT_OS__"
            end
            for _, flag in ipairs({ "-c", source .. "/" .. library[i] .. ".c", "-o", object }) do
                args[#args + 1] = flag
            end
            run(args, "compile i686 " .. library[i])
            run({ AR, "rcs", staging, object }, "archive i686 " .. member)
        end
    end
    return 'set "GCC_EXEC_PREFIX=' .. target .. '/" && set "COMPILER_PATH=' .. support ..
        '" && set "LIBRARY_PATH=' .. PREFIX .. '/lib;' .. support .. ';' .. MINGW .. '/../lib" && '
end

-- Package src/ into the single-file executable with luainstaller.
--@param luainstaller string luainstaller checkout path.
--@param lua string 32-bit interpreter built from the same Lua sources.
--@return string Path of the produced executable.
--@effect Clears a build-owned staging directory and creates the executable there.
--@error Stops if luainstaller fails or omits the executable.
local function package(luainstaller, lua)
    local staging = OBJ .. "/package"
    rmtree(staging)
    mkdir(staging)
    -- Store one absolute instant. The desktop applies the running computer's time zone at display time.
    local source = staging .. "/src"
    run({ "xcopy.exe", (ROOT .. "/src"):gsub("/", "\\"), source:gsub("/", "\\"), "/E", "/I", "/Q", "/Y" },
        "stage application sources")
    local entry = source .. "/main.lua"
    local binding = 'local native = require("yaca.native")'
    local original = read_file(entry)
    local _, at = original:find(binding, 1, true)
    if not at then die("missing native binding in staged entry point") end
    write_file(entry, original:sub(1, at) .. "\nnative.packed_at = " .. os.time() .. original:sub(at + 1))
    local environment = target_environment()
    local options = {
        "--static-module " .. quote("yaca.native=" .. PREFIX .. "/lib/libyaca.a"),
        "--windows-subsystem gui --windows-utf8-args --windows-version 5.0 --gc-sections --compression zlib",
        "--windows-resource " .. quote(ROOT .. "/native/yaca.rc"),
    }
    for _, name in ipairs(SYSTEM_LIBRARIES) do options[#options + 1] = "--link-library " .. name end
    local command = table.concat({
        PATH_PREFIX .. environment .. 'set "LUAI_CC=' .. GCC:gsub("/", "\\") .. '"',
        '&& set "LUA_PATH=" && set "LUA_CPATH="',
        '&& ' .. quote(lua) .. " " .. quote(luainstaller .. "/bin/luai.lua"),
        "-b --file --file-mode no-extract",
        "--lua-prefix " .. quote(PREFIX),
        "--max-deps 200",
        table.concat(options, " "),
        "-o " .. quote(staging .. "/yaca"),
        quote(entry),
    }, " ")
    say("luainstaller", PREVIEW and ("preview from " .. luainstaller) or deps.luainstaller.version)
    if not os.execute('cd /d "' .. ROOT:gsub("/", "\\") .. '" && ' .. command) then die("luainstaller failed") end
    for _, candidate in ipairs({ staging .. "/yaca.exe", staging .. "/yaca/yaca.exe" }) do
        if exists(candidate) then return candidate end
    end
    die("luainstaller produced no yaca.exe under " .. staging)
end

-- Check the PE header and imports of the final executable for Windows XP compatibility.
--@param exe string Executable path.
--@return string Import report for the successfully audited executable.
--@effect Runs objdump on the staged executable.
--@error Stops if objdump fails, PE metadata is missing, or an import violates the XP baseline.
local function audit(exe)
    local dump = capture(quote(OBJDUMP) .. " -p " .. quote(exe))
    if not dump:find("file format pei%-i386") then die("yaca.exe is not a 32-bit PE") end
    local subsystem = dump:match("Subsystem%s+(%x+)")
    if subsystem ~= "00000002" then die("subsystem is " .. tostring(subsystem) .. ", expected 2 (Windows GUI)") end
    local major = dump:match("MajorSubsystemVersion%s+(%d+)")
    local minor = dump:match("MinorSubsystemVersion%s+(%d+)")
    if major ~= "5" or minor ~= "0" then die("subsystem version is " .. tostring(major) .. "." .. tostring(minor)) end
    if not dump:find("DLL Name: ", 1, true) then die("missing DLL import table") end
    for dll in dump:gmatch("DLL Name: ([^%s]+)") do
        if not ALLOWED_DLLS[dll:lower()] then die("unexpected DLL import: " .. dll) end
    end
    for _, banned in ipairs(BANNED_IMPORTS) do
        if dump:find(banned, 1, true) then die("incompatible static import found: " .. banned) end
    end
    -- The msvcrt.dll of Windows 2000 and XP exports none of the secure CRT functions.
    for name in dump:gmatch("%x+%s+<none>%s+%x+%s+([%w_]+_s)%s") do
        die("secure CRT import unavailable before Vista: " .. name)
    end
    say("audit", "PE32 GUI " .. major .. "." .. minor .. ", system imports checked")
    return dump
end

-- Run the complete build.
--@param none Uses the global arg table.
--@return nil No return value.
--@effect Cleans build outputs, or builds and audits yaca.exe and optionally stages the release asset.
--@error Exits the build on failure.
local function main()
    if arg[1] == "clean" then
        local version = read_file(ROOT .. "/src/yaca/app.lua"):match('M%.VERSION = "(%d+%.%d+)"')
        for _, path in ipairs({ SRC, OBJ, PREFIX, GEN, BUILD .. "/tools" }) do rmtree(path) end
        remove_product(BUILD .. "/host/lua.exe")
        remove_product(BUILD .. "/host/display.exe")
        remove_product(BUILD .. "/host/comments.exe")
        remove_product(BUILD .. "/preview/yaca.exe")
        remove_product(BUILD .. "/preview/imports.txt")
        remove_product(OUT .. "/yaca.exe")
        remove_product(OUT .. "/imports.txt")
        remove_product(OUT .. "/regression.sha256")
        remove_product(BUILD .. "/candidate/regression.sha256")
        remove_product(BUILD .. "/preview/regression.sha256")
        if version then
            remove_product(BUILD .. "/release/v" .. version .. "/yaca.exe")
            remove_product(BUILD .. "/release/v" .. version .. ".md")
        end
        say("clean done (cache and portable user data kept)")
        return
    end
    mkdir(CACHE)
    if not exists(GCC) then die("i686 gcc not found at " .. GCC .. " (set YACA_MINGW32)") end
    local machine = capture(quote(GCC) .. " -dumpmachine"):gsub("%s+", "")
    if machine ~= "i686-w64-mingw32" then die("compiler targets " .. machine .. ", need i686-w64-mingw32") end
    local lua_dir = extract(deps.lua, fetch(deps.lua))
    if arg[1] == "audit" then build_auditor(lua_dir) return end
    local tls_dir = extract(deps.mbedtls, fetch(deps.mbedtls))
    local pem = fetch(deps.cacert)
    local markdown = extract(deps.md4c, fetch(deps.md4c))
    local expat = extract(deps.expat, fetch(deps.expat))
    local sqlite = extract(deps.sqlite, fetch(deps.sqlite))
    local lpeg = extract(deps.lpeg, fetch(deps.lpeg))
    local pcre2 = extract(deps.pcre2, fetch(deps.pcre2))
    local yaml = extract(deps.libyaml, fetch(deps.libyaml))
    build_library(lua_dir, tls_dir, pem, markdown, expat, sqlite, lpeg, pcre2, yaml)
    if arg[1] == "display" then build_host_lua(lua_dir, true) return end
    local host_lua = build_host_lua(lua_dir, false)
    if arg[1] == "host" then return end
    local display = build_host_lua(lua_dir, true)
    local luainstaller
    if PREVIEW then
        if not arg[2] or not exists(arg[2] .. "/bin/luai.lua") then die("preview needs a LuaInstaller checkout") end
        luainstaller = generator(arg[2]:gsub("\\", "/"), { directory = "luainstaller-preview", commit = "HEAD" })
    else
        luainstaller = fetch_luainstaller()
    end
    local exe = package(luainstaller, host_lua)
    local listing = capture(quote(OBJDUMP) .. " -d -j .text -Mintel --no-show-raw-insn " .. quote(exe))
    say("i686", tostring(require("tools.nt5").instructions(listing)), "baseline instructions checked")
    run({ STRIP, "--strip-all", exe }, "strip")
    local imports = audit(exe)
    run({ host_lua, "tools/check_nt5.lua", exe }, "check Windows 2000 and XP imports")
    local budget = 10000000
    local bytes = #read_file(exe)
    if bytes >= budget then die(("yaca.exe is %d bytes, must be below %d"):format(bytes, budget)) end
    mkdir(OUT)
    run({ "move", "/Y", exe:gsub("/", "\\"), ((OUT .. "/yaca.exe"):gsub("/", "\\")) },
        "install audited yaca.exe")
    write_file(OUT .. "/imports.txt", imports)
    local size = #read_file(OUT .. "/yaca.exe")
    local digest = sha256(OUT .. "/yaca.exe")
    local hosts = { digest, sha256(host_lua), sha256(display) }
    for _, identity in ipairs(hosts) do assert(#identity == 64, "Missing desktop test binary hash") end
    write_file(OUT .. "/regression.sha256", table.concat(hosts, "\n") .. "\n")
    say("done", OUT .. "/yaca.exe", string.format("%.1f KiB", size / 1024), "sha256=" .. digest)
    say("desktop tests pending", "build/host/lua.exe test/regression.lua build/" .. OUT:match("[^/]+$") .. "/yaca.exe")
    if arg[1] == "dist" then
        run({ host_lua, "tools/package_release.lua" }, "stage x86 program and release notes")
    end
end

main()
