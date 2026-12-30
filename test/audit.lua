--[[
Author: WaterRun
Date: 2026-12-30
File: audit.lua
Description: Exercise portable session adoption, valid Git branch names, partial searches and pre-release security, storage, protocol and scriptlib regressions in disposable local directories.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local util = require("yaca.util")
local fs = require("yaca.fsx")
local config = require("yaca.config")
local tools = require("yaca.agent.tools")

-- Reopen a same-volume history using a fresh catalog with a different drive letter.
--@param none Uses an independent session module and one synthetic conversation.
--@return nil No return value.
--@effect Writes an isolated settings file and XML without switching the host's drive.
--@error Rejects false recovery prompts, lost bytes or an incorrectly reconstructed path.
test("portable history alone or mixed with drive folders", function()
    local data = util.join(scratch, "volume")
    assert(config.load(data))
    local first = assert(loadfile("src/yaca/sessions.lua"))()
    first.portable_drive = "P"
    local item = first.new("P:\\Logs")
    item.messages = { { role = "user", content = "Travel" } }
    assert(first.save(data, item))
    local path = assert(first.path(data, item.id))
    local raw = assert(native.fs_read(path))
    equal(item.id, "~\\Logs\\Travel")
    for _, letter in ipairs({ "P", "R" }) do
        local fresh = assert(loadfile("src/yaca/sessions.lua"))()
        fresh.portable_drive = letter
        equal(fresh.list(data)[1].workspace, letter .. ":\\Logs")
        assert(config.load(data, true))
        assert(config.load(data))
        equal(native.fs_read(path), raw)
    end
    assert(fs.mkdirs(util.join(data, "CONTEXT\\C")))
    assert(config.load(data))
    equal(native.fs_read(path), raw)
end)

-- Resolve valid local and packed references while keeping unsafe paths out of file operations.
--@param none Uses synthetic SHA-1 names and a private repository.
--@return nil No return value.
--@effect Writes HEAD, refs and packed-refs below the temporary installation.
--@error Raises if an ordinary name is rejected or a malformed reference is followed.
test("Git branches with Unicode and punctuation", function()
    local git = require("yaca.git")
    local root = util.join(scratch, "branches")
    local base = util.join(root, ".git")
    local head, digest = util.join(base, "HEAD"), ("a"):rep(40)
    assert(fs.mkdirs(util.join(base, "refs\\heads\\codex")))
    assert(fs.mkdirs(util.join(base, "objects")))
    for _, name in ipairs({ "现场", "test+ui", "v1.0", "feat@2" }) do
        local ref = "refs/heads/codex/" .. name
        assert(native.fs_write(head, "ref: " .. ref .. "\n"))
        assert(native.fs_write(util.join(base, ref), digest .. "\n"))
        equal(assert(git.open(root)).branch, "codex/" .. name)
    end
    assert(native.fs_write(util.join(base, "packed-refs"), digest .. " refs/heads/修复+2\n"))
    assert(native.fs_write(head, "ref: refs/heads/修复+2\n"))
    equal(assert(git.open(root)).head, digest)
    for _, name in ipairs({ "../HEAD", "codex//现场", "codex\\现场", "bad:ref", ".hidden", "conflict.lock", "a@{b" }) do
        local ref = "refs/heads/" .. name
        assert(native.fs_write(util.join(base, "packed-refs"), digest .. " " .. ref .. "\n"))
        assert(native.fs_write(head, "ref: " .. ref .. "\n"))
        assert(not git.open(root), name)
    end
end)

-- Compare the result of an implicit exclusion with a deliberate search of a named directory.
--@param none Uses one synthetic log in a normally excluded directory.
--@return nil No return value.
--@effect Creates a private dependency directory and runs two direct searches.
--@error Rejects an unqualified negative result or a lost explicitly requested match.
test("search identifies excluded subtrees", function()
    local root = util.join(scratch, "exclusion")
    assert(fs.mkdirs(util.join(root, "node_modules")))
    assert(native.fs_write(util.join(root, "node_modules\\only.log"), "probe-937"))
    local broad, failed = tools.search.run({ workspace = root }, { query = "probe-937" })
    assert(not failed and broad:find("partial search") and broad:find("node_modules"), broad)
    local direct, err = tools.search.run({ workspace = root }, { query = "probe-937", path = "node_modules" })
    assert(not err and direct:find("only.log:1: probe-937", 1, true), direct)
end)

-- Block Windows path aliases (trailing dots/spaces, device prefixes) from bypassing private data isolation.
--@param none Uses disposable workspace and __yaca__ directories.
--@return nil No return value.
--@effect Creates temporary files under scratch and tests containment predicates.
--@error Raises if any alias bypasses protection or an unrelated sibling is falsely blocked.
test("private data folder alias protection", function()
    local ws = util.join(scratch, "alias_ws")
    local data = util.join(ws, "__yaca__")
    local sibling = util.join(ws, "__yaca__other")
    assert(fs.mkdirs(data) and fs.mkdirs(sibling))
    assert(native.fs_write(util.join(data, "config.ini"), "[Yaca]\r\nFormat=2\r\n"))
    assert(native.fs_write(util.join(sibling, "note.txt"), "ok"))
    assert(util.is_within(util.join(ws, "__yaca__.\\config.ini"), data))
    assert(util.is_within(util.join(ws, "__yaca__   \\config.ini"), data))
    assert(native.fs_within(util.join(ws, "__yaca__.\\config.ini"), data))
    assert(native.fs_within("\\\\?\\" .. data .. "\\config.ini", data))
    assert(not util.is_within(util.join(sibling, "note.txt"), data))
    assert(not native.fs_within(util.join(sibling, "note.txt"), data))
end)

-- Clear FILE_ATTRIBUTE_READONLY during verified rollback and ignore empty .workspace-lock in empty CONTEXT.
--@param none Uses disposable directories under scratch.
--@return nil No return value.
--@effect Sets and clears read-only attributes on a private test file and loads a clean config.
--@error Raises if read-only discard fails or an empty CONTEXT lock triggers an archive conflict.
test("read-only rollback and empty workspace-lock adoption", function()
    local target = util.join(scratch, "ro_rollback.txt")
    assert(native.fs_write(target, "immutable"))
    assert(os.execute('attrib +R "' .. target .. '" >nul 2>&1'))
    local digest, identity = assert(native.fs_snapshot(target))
    assert(native.fs_discard_copy(target, identity, digest))
    assert(not native.fs_stat(target))
    local empty_data = util.join(scratch, "empty_wlock")
    assert(fs.mkdirs(util.join(empty_data, "CONTEXT")))
    assert(native.fs_write(util.join(empty_data, "CONTEXT\\.workspace-lock"), ""))
    assert(config.load(empty_data))
end)

-- Verify archive handling for case-differing parents, PK-prefixed tar entries, CLOCK$ and file/dir collisions.
--@param none Builds minimal USTAR archives in memory and extracts into scratch.
--@return nil No return value.
--@effect Creates temporary extracted directories under scratch.
--@error Raises if valid archives fail or unsafe archive layouts pass inspection.
test("archive case-insensitive directories, PK tar and collisions", function()
    local archive = require("yaca.archive")
    -- Build one 512-byte USTAR header plus padded file payload.
    --@param name string Archive member name.
    --@param body string Member content.
    --@return string Padded tar member bytes.
    local function tar_entry(name, body)
        local hdr = name .. string.rep("\0", 100 - #name)
            .. "0000644\0" .. "0000000\0" .. "0000000\0"
            .. string.format("%011o\0", #body) .. string.format("%011o\0", 1700000000)
            .. "        " .. "0" .. string.rep("\0", 100) .. "ustar\0" .. "00" .. string.rep("\0", 247)
        local sum = 0
        for i = 1, 512 do sum = sum + hdr:byte(i) end
        hdr = hdr:sub(1, 148) .. string.format("%06o\0 ", sum) .. hdr:sub(157)
        return hdr .. body .. string.rep("\0", (512 - (#body % 512)) % 512)
    end
    local plan1 = assert(archive.inspect(tar_entry("Foo/a.txt", "1") .. tar_entry("foo/b.txt", "2") .. string.rep("\0", 1024)))
    local dest1 = util.join(scratch, "arch_case_out")
    assert(archive.extract(plan1, dest1))
    equal(native.fs_read(util.join(dest1, "Foo\\a.txt")), "1")
    equal(native.fs_read(util.join(dest1, "foo\\b.txt")), "2")
    assert(archive.inspect(tar_entry("PKGBUILD", "pkgname=demo\n") .. string.rep("\0", 1024)))
    assert(not archive.name("CLOCK$", 0x800))
    local bad_plan, bad_err = archive.inspect(tar_entry("item", "f") .. tar_entry("item/sub.txt", "s") .. string.rep("\0", 1024))
    assert(not bad_plan and bad_err == "zip_path")
end)

-- Detect in-place file rewrites that grow the file while preserving pure append-only tailing.
--@param none Uses a private multi-page file under scratch.
--@return nil No return value.
--@effect Rewrites a temporary file in place using standard I/O.
--@error Raises if page 2 silently reads shifted bytes after an in-place prepend.
test("viewer detects in-place growth rewrite", function()
    local viewer = require("yaca.ui.viewer")
    local path = util.join(scratch, "grow_inplace.txt")
    local body = ("line-initial-0123456789\r\n"):rep(6000)
    assert(native.fs_write(path, body))
    local doc = { path = path, family = "text", pages = { { offset = 0, line = 0 } } }
    assert(viewer.page(doc, 1))
    local handle = assert(io.open(path, "wb"))
    handle:write("INSERTED!!" .. body)
    handle:close()
    local ok, err = viewer.page(doc, 2)
    assert(not ok and err == "viewer_changed")
end)

-- Verify protocol adapters, sparse JSON rejection, long URL host validation and btw error cleanup.
--@param none Runs pure in-memory protocol, JSON, URL and side-question checks.
--@return nil No return value.
--@error Raises on regression in error:null handling, sparse encoding or state cleanup.
test("providers, json, http and btw edge cases", function()
    local openai = require("yaca.providers.openai")
    local anthropic = require("yaca.providers.anthropic")
    local json = require("yaca.json")
    local http = require("yaca.http")
    local btw = require("yaca.agent.btw")

    local evs = {}
    -- Collect emitted stream deltas.
    --@param event table Delta table emitted by the adapter.
    --@return nil No return value.
    local function collect(event) evs[#evs + 1] = event end
    local st = openai.new_state()
    equal(openai.feed(st, "message", '{"choices":[{"delta":{"content":"Hi","reasoning_content":"","reasoning":"R"},"finish_reason":""}],"error":null}', collect), nil)
    equal(#evs, 2)
    equal(st.stop_reason, nil)
    local sst = openai.new_state()
    equal(openai.single(sst, '{"choices":[{"message":{"role":"assistant","content":"Done"},"finish_reason":"stop"}],"error":null}', collect), nil)
    equal(openai.error_message('{"error":{"message":null}}'), nil)
    equal(openai.error_message('{"error":{"code":"bad"}}'), nil)

    local ast = anthropic.new_state()
    equal(anthropic.feed(ast, "content_block_start", '{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"","name":"read","input":null}}', collect), nil)
    equal(anthropic.feed(ast, "content_block_stop", '{"type":"content_block_stop","index":0}', collect), nil)
    equal(anthropic.feed(ast, "message_delta", '{"type":"message_delta","delta":{"stop_reason":"tool_use"}}', collect), nil)
    equal(anthropic.feed(ast, "message_stop", '{"type":"message_stop"}', collect), nil)
    local reply = assert(anthropic.finish(ast))
    equal(reply.tool_calls[1].id, "toolu_1")
    equal(reply.tool_calls[1].arguments, "{}")

    local sparse = { "a", "b", "c", "d" }
    sparse[2] = nil
    sparse[6] = "x"
    assert(not pcall(json.encode, sparse))
    assert(not http.parse_url("https://" .. string.rep("a", 260) .. ".example.com/"))

    local state = {}
    -- Dummy callback for btw error-cleanup test.
    --@param none Unused.
    --@return nil No return value.
    local function noop() end
    assert(not pcall(btw.ask, state, { context_window = 32000 }, {}, "", "q", noop, noop))
    equal(state.request, nil)
end)

-- Verify search ReDoS guard, Lua instruction budget under pcall and custom command prefix quoting.
--@param none Uses disposable workspace and in-memory Lua execution.
--@return nil No return value.
--@effect Runs one bounded Lua snippet and one regular expression search.
--@error Raises if a ReDoS pattern runs, pcall bypasses budget or non-slash prefixes fail.
test("search ReDoS guard, lua pcall budget and custom prefix literals", function()
    local commands = require("yaca.commands")
    local ws = util.join(scratch, "redos_ws")
    assert(fs.mkdirs(ws))
    assert(native.fs_write(util.join(ws, "a.txt"), string.rep("a", 3000) .. "!b\n"))
    local out, failed = tools.search.run({ workspace = ws }, { path = ".", query = "(a*)*b", regex = true })
    assert(failed and out:find("backtracking", 1, true), out)
    assert(not tools.arguments(tools.search, '{"query":"a","lua_pattern":true}'))

    local code = 'local n = 0; while n < 20 do pcall(function() while true do end end); n = n + 1 end; print(n)'
    local lout, lfail = tools.lua.run({ workspace = ws, lua_budget = 1, lua_libraries = false }, { code = code })
    assert(lfail and lout:find("instruction budget", 1, true), lout)

    equal(commands.literal("..help", "."), ".help")
    equal(commands.literal("!!std", "!"), "!std")
    equal(commands.literal("//help", "/"), "/help")
end)

-- Verify scriptlib zlib trailing magic, YAML anchor scoping/tags, SQLite depth limit and clock64 bounds.
--@param none Runs in-memory native library checks.
--@return nil No return value.
--@error Raises on regression in zlib, YAML, SQLite expression depth or year-10000 formatting.
test("scriptlib zlib, yaml, sqlite depth and clock64 bounds", function()
    local json = require("yaca.json")
    local zdata = assert(native.script_deflate("hello world", "zlib"))
    equal(assert(native.script_inflate(zdata .. "\31\139", "zlib")), "hello world")

    assert(not pcall(native.script_yaml_decode, "---\na: &anchor x\n---\nb: *anchor\n", true, json.null))
    local tagged = assert(native.script_yaml_decode('v: !!int "true"\n', false, json.null))
    equal(type(tagged.v), "string")
    equal(tagged.v, "true")

    local db = assert(native.sqlite_open(":memory:", "rwc"))
    local deep_ok, deep_err = pcall(db.exec, db, "SELECT 1" .. string.rep("+1", 1500))
    db:close()
    assert(not deep_ok and tostring(deep_err):find("Expression tree is too large", 1, true), tostring(deep_err))

    assert(not pcall(os.date, "!%Y-%m-%d", 253402300800))
end)

-- Split mixed console output at every byte and compare the joined batches with the whole text.
--@param none Uses UTF-8 text and, where the console code page has double-byte characters, a legacy line.
--@return nil No return value.
--@error Raises when a batch boundary garbles a character or a complete legacy line is held back.
test("console output cut inside a character", function()
    local codec = require("yaca.text")
    local whole = "进度：磁盘检查 50%\r\n第二行没有错误\r\n"
    for cut = 1, #whole - 1 do
        local first = whole:sub(1, cut)
        local held = codec.unfinished(first)
        assert(held >= 0 and held <= 3, "held " .. held)
        equal(codec.console(first:sub(1, #first - held)) .. codec.console(first:sub(#first - held + 1) .. whole:sub(cut + 1)), whole)
    end
    equal(codec.unfinished("plain text"), 0)
    equal(codec.unfinished("C:\\>"), 0)
    equal(codec.unfinished("done \240\159\152"), 3)
    local legacy = native.text_ansi("找不到文件", 936)
    if not legacy or native.text_decode(legacy, "oem") ~= "找不到文件" then return end
    equal(codec.unfinished(legacy), 0)
    for cut = 1, #legacy - 1 do equal(codec.unfinished("dir: " .. legacy:sub(1, cut)), cut % 2) end
    equal(codec.console("第一行正常\n" .. legacy .. "\n第三行正常"), "第一行正常\n找不到文件\n第三行正常")
    -- A UTF-8 script that prints an argument in the code page writes both on one line.
    local text, mixed = codec.console("已添加 [1] " .. native.text_ansi("买牛奶", 936) .. " 完成\n完成\n")
    equal(text, "已添加 [1] 买牛奶 完成\n完成\n")
    equal(mixed, true)
    text, mixed = codec.console(legacy .. ": " .. native.text_ansi("乗客", 936) .. "\n已添加\n")
    equal(text, "找不到文件: 乗客\n已添加\n")
    equal(mixed, false)
end)

-- Look up every text that the program names. An unknown name would be shown as it is, for example as the hint of a button.
--@param none Reads the sources beside the tests.
--@return nil No return value.
--@error Raises with the names that are missing in one of the languages.
test("interface texts exist in both languages", function()
    local texts, missing, seen = assert(native.fs_read("src/yaca/i18n.lua")), {}, 0
    -- Check the files of one folder and those below it.
    --@param folder string Folder with Lua sources.
    --@return nil No return value.
    --@effect Collects missing names.
    local function look(folder)
        for _, item in ipairs(assert(native.fs_list(folder))) do
            local path = folder .. "/" .. item.name
            if item.dir then look(path)
            elseif item.name:find("%.lua$") and item.name ~= "i18n.lua" then
                for key in assert(native.fs_read(path)):gmatch("%f[%w_.]t%(%s*\"([%w_]+)\"%s*[,)]") do
                    seen = seen + 1
                    local _, count = texts:gsub("%f[%w_]" .. key .. " = \"", "")
                    if count < 2 then missing[#missing + 1] = item.name .. ": " .. key end
                end
            end
        end
    end
    look("src/yaca")
    assert(seen > 500, "too few names were found: " .. seen)
    equal(table.concat(missing, ", "), "")
end)
