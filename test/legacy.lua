--[[
Author: WaterRun
Date: 2026-12-22
File: legacy.lua
Description: Exercise the Windows 2000 and XP storage, image, clock and command environment boundaries in the ordinary unit suite.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local util = require("yaca.util")
local config = require("yaca.config")
local driver = require("yaca.test")
local nt5 = require("tools.nt5")

-- Keep the program gate sensitive to an incompatible CRT even if the PE version is correct.
--@param none Uses synthetic disassembly and PE descriptors.
--@return nil No return value.
--@error Rejects an accidental widening of the CPU or import policy.
test("legacy linked program gate", function()
    local scalar = "00400000 <_main>:\n  400000: mov eax,edx\n"
    local vector = "  416685: movd xmm2,eax\n"
    equal(nt5.instructions(scalar), 1)
    assert(not pcall(nt5.instructions, scalar .. vector))
    assert(not pcall(nt5.instructions, ""))
    equal(nt5.instructions(scalar .. "00416680 <_mbedtls_aesni_crypt_ecb>:\n" .. vector), 1)
    local reset = "00412ab0 <_sse_mxcsr_reset>:\n"
    local load_flags = "  412abc: ldmxcsr DWORD PTR ds:0x8ac648\n"
    assert(not pcall(nt5.instructions, scalar .. reset .. load_flags))
    local guarded = reset .. "  412ab3: call 414010 <___mingw_has_sse>\n  412ab8: test eax,eax\n"
        .. "  412aba: je 412ac3 <_sse_mxcsr_reset+0x13>\n" .. load_flags
    assert(not pcall(nt5.instructions, scalar .. guarded))
    local probe = "00414010 <___mingw_has_sse>:\n  414020: cpuid\n  414022: bt edx,0x19\n"
        .. "  414025: jae 414040\n  414027: movaps xmm0,xmm0\n"
    assert(nt5.instructions(scalar .. guarded .. probe) > 0)
    assert(not pcall(nt5.instructions, scalar .. guarded .. probe .. vector))
    local dll = { dll = "KERNEL32.dll", functions = { "GetTickCount" } }
    local pe = { bits = 32, machine = "x86", subsystem = "gui", os_version = "5.0",
        subsystem_version = "5.0", imports = { dll } }
    local policy = assert(native.fs_read("tools/nt5-imports.txt"))
    equal(nt5.imports(pe, policy), 1)
    dll.delay = true
    assert(not pcall(nt5.imports, pe, policy))
    dll.delay = false
    for _, symbol in ipairs({ "GetTickCount64", "gettickcount", "#1" }) do
        dll.functions[1] = symbol
        assert(not pcall(nt5.imports, pe, policy))
    end
end)

-- Measure UTF-16 units, including both halves of supplementary characters.
--@param path string Valid UTF-8 directory.
--@return integer Windows length excluding the terminator.
local function units(path)
    local length = 0
    for _, ch in utf8.codes(path) do length = length + (ch > 65535 and 2 or 1) end
    return length
end

-- Check the old 259/260 boundary and the directory creation threshold separately.
--@param none Uses the run's scratch folder only.
--@return nil No return value.
--@effect Writes, replaces, copies and removes disposable files.
--@error Rejects a silent truncation, failed profile reload or leftover sibling.
test("legacy path publication", function()
    local prefix = scratch .. "\\测试😀\\"
    for _, n in ipairs({ 231, 232, 240, 274 }) do
        local folder = prefix .. n .. string.rep("a", math.max(1, n - units(prefix) - 3))
        local settings = assert(config.load(folder))
        settings.user_prompt = "round trip"
        assert(config.save(settings))
        equal(assert(config.load(folder)).user_prompt, "round trip")
        local file = util.join(folder, "test.txt")
        assert(native.fs_write(file, "old", true))
        assert(not native.fs_write(file, "conflict", true))
        equal(native.fs_read(file), "old")
        assert(native.fs_write(file, "new"))
        local other = file .. ".copy"
        assert(native.fs_copy_new(file, other))
        assert(native.fs_remove(file))
        assert(native.fs_rename(other, file))
        equal(native.fs_read_at(file, 0, 3), "new")
        assert(native.fs_remove(file))
        for _, item in ipairs(assert(native.fs_list(folder))) do assert(not item.name:match("^~yaca%-")) end
    end
end)

-- Cross the 32-bit tick rollover in the middle of the settings watch interval.
--@param none Uses simulated millisecond readings.
--@return nil No return value.
--@error Rejects premature expiry or an unbounded watch after rollover.
test("legacy clock wrap", function()
    local start = 0xffffff00
    equal(util.elapsed_ms(start, 0), 256)
    equal(util.elapsed_ms(start, 1799743), 1799999)
    equal(util.elapsed_ms(start, 1799744), 1800000)
    equal(util.elapsed_ms(20, 21), 1)
    local age, exact = driver.legacy_uptime()
    assert(exact and math.abs(native.script_win_info().uptime - age) <= 3)
end)

-- Exercise both memory decoders including a one-block neutral grayscale JPEG.
--@param none Uses an embedded PNG sample and a minimal baseline JPEG with zero coefficients.
--@return nil No return value.
--@effect Allocates and releases temporary bitmaps in the native test host.
--@error Rejects a required system codec, malformed input acceptance or missing size limits.
test("legacy built-in picture codecs", function()
    local png = native.base64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=", true)
    local codes = "\1" .. string.rep("\0", 16)
    local jpeg = "\255\216\255\219\0\67\0" .. string.rep("\1", 64)
        .. "\255\192\0\11\8\0\1\0\2\1\1\17\0\255\196\0\38\0" .. codes .. "\16" .. codes
        .. "\255\218\0\8\1\1\0\0\63\0\63\255\217"
    local w, h = driver.picture_size(png)
    equal(w, 1)
    equal(h, 1)
    w, h = driver.picture_size(jpeg)
    equal(w, 2)
    equal(h, 1)
    assert(not driver.picture_size(png:sub(1, 24)))
    assert(not driver.picture_size(png:sub(1, 16) .. string.pack(">I4I4", 8192, 8192) .. png:sub(25)))
    assert(not driver.picture_size("invalid"))
end)

-- Keep the legacy guidance aligned with a stock system containing only CMD.
--@param none Uses a synthetic inventory, without modifying the host environment.
--@return nil No return value.
--@error Rejects modern shell tools or missing legacy guidance.
test("legacy agent inventory", function()
    local tools = require("yaca.agent.tools")
    local prompt = require("yaca.agent.prompt")
    local defs = tools.definitions("standard", nil, {})
    for minor = 0, 1 do
        local info = { major = 5, minor = minor, memory_mb = 128, acp = 936 }
        equal(prompt.windows_name(info), minor == 0 and "Windows 2000" or "Windows XP")
        local guide = prompt.guidance({ definitions = defs, concise = true }, info)
        assert(guide:find("Shell order: exec.", 1, true) and guide:find("Legacy Windows", 1, true))
        assert(not guide:find("powershell") and not guide:find("pwsh"))
    end
    -- The notes about the first PowerShell are long. In a small window they must leave room for the result of a call.
    local small = tools.definitions("standard", nil, { powershell = "powershell.exe" }, { context_window = 4096 })
    local info = { major = 6, minor = 0, memory_mb = 4096, acp = 936, powershell = "1.0" }
    local full, short = prompt.guidance({ definitions = small }, info), prompt.guidance({ definitions = small, concise = true }, info)
    assert(full:find("assume the ANSI code page", 1, true) and not short:find("assume the ANSI code page", 1, true), short)
    assert(short:find("Version 1.0 has no try", 1, true) and #short <= 2200, #short)
    local checked
    for _, definition in ipairs(small) do
        if definition.name == "edit" then
            checked = true
            equal(table.concat(definition.parameters.required, " "), "path old new")
            assert(not definition.parameters.properties.changes and definition.parameters.properties.old)
        end
    end
    assert(checked and tools.edit.parameters.properties.changes, "the shared definition lost a field")
end)
