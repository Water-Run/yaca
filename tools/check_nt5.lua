--[[
Author: WaterRun
Date: 2026-12-22
File: check_nt5.lua
Description: Verify the final stripped program with the test host's PE reader and the checked-in NT 5 import inventory.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local pe = require("yaca.agent.scriptlib.pe").new(native.fs_full_path)
local image = assert(pe.read(assert(arg[1], "expected program path")))
local policy = assert(native.fs_read("tools/nt5-imports.txt"))
print("Windows 2000 SP4 / XP SP3 import slots verified", require("tools.nt5").imports(image, policy))
