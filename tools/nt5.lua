--[[
Author: WaterRun
Date: 2026-12-22
File: nt5.lua
Description: Check the packed x86 program against Windows 2000 SP4 and XP SP3 import evidence and reject unguarded vector instructions in the linked code.
]]

local M = {}

-- Match every import by DLL and case-sensitive export name, including duplicates.
--@param image table Parsed PE description from the bundled reader.
--@param policy string One lower-case library and one verified export per line.
--@return integer Number of verified import slots.
--@error Rejects unexpected headers, empty or delayed tables and unverified symbols.
function M.imports(image, policy)
    assert(image.bits == 32 and image.machine == "x86" and not image.dll and image.subsystem == "gui"
        and image.os_version == "5.0" and image.subsystem_version == "5.0" and not image.clr, "expected native x86 GUI 5.0")
    local allow, count = {}, 0
    for line in policy:gmatch("[^\r\n]+") do
        assert(line:match("^[%w_]+%.dll [%w_]+$"), "bad NT5 import row: " .. line)
        allow[line] = true
    end
    for _, entry in ipairs(image.imports) do
        assert(not entry.delay and #entry.functions > 0, "unexpected import descriptor " .. entry.dll)
        for _, name in ipairs(entry.functions) do
            local key = entry.dll:lower() .. " " .. name
            assert(allow[key], "unverified Windows 2000/XP import: " .. key)
            count = count + 1
        end
    end
    assert(count > 0, "missing NT5 imports")
    return count
end

-- Check before stripping while MinGW's SSE probe and Mbed TLS acceleration routines are named.
--@param listing string GNU objdump -d -j .text -Mintel --no-show-raw-insn output.
--@return integer Number of inspected instructions outside guarded functions.
--@error Rejects empty output and SIMD registers or SSE-only operations outside the runtime-dispatched implementations.
function M.instructions(listing)
    local symbol, count, probe, reset = "", 0, 0, 0
    local checked, restored = false, false
    for line in listing:gmatch("[^\r\n]+") do
        local label = line:match("^%x+ <(.-)>:$")
        if label then symbol, probe, reset = label, 0, 0 end
        local address, op, operands = line:match("^%s*(%x+):%s+([%w%.]+)%s*(.*)")
        if not op then goto next_line end
        if symbol == "___mingw_has_sse" then
            if op == "cpuid" then probe = 1
            elseif probe == 1 and op == "bt" and operands == "edx,0x19" then probe = 2
            elseif probe == 2 and op == "jae" then probe = 3
            elseif probe == 3 and op == "movaps" and operands == "xmm0,xmm0" then
                checked, probe = true, 0
                goto next_line
            end
        elseif symbol == "_sse_mxcsr_reset" then
            if op == "call" and operands:find("<___mingw_has_sse>", 1, true) then reset = 1
            elseif reset == 1 and op == "test" and operands == "eax,eax" then reset = 2
            elseif reset == 2 and op == "je" then reset = tonumber(operands:match("^%x+"), 16)
            elseif op == "ldmxcsr" and reset > tonumber(address, 16) then
                restored, reset = true, 0
                goto next_line
            else reset = 0 end
        end
        if not symbol:match("^_mbedtls_aesni_") and not symbol:match("^_aesni_set") then
            if operands:match("%f[%w][xyz]?mm%d") or op == "ldmxcsr" or op == "stmxcsr"
                or op == "movnti" or op == "sfence" or op == "lfence" or op == "mfence" or op == "emms" then
                error("CPU instruction outside i686 baseline in " .. symbol .. ": " .. line, 0)
            end
            count = count + 1
        end
        ::next_line::
    end
    assert(not restored or checked, "missing CRT SSE capability check")
    assert(count > 0, "missing i686 disassembly")
    return count
end

return M
