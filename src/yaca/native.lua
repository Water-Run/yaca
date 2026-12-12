--[[
Author: WaterRun
Date: 2026-12-12
File: native.lua
Description: Allows LuaInstaller 1.8 to resolve the statically preloaded module during dependency scanning. The 1.9 static module declaration bypasses this file.
]]

local loaded = package.loaded["yaca.native"]
if loaded then return loaded end

local loader = package.preload["yaca.native"]
if not loader then
    error("yaca.native is not available: run yaca.exe, or install a test stand-in in package.loaded", 2)
end
local module = loader("yaca.native")
package.loaded["yaca.native"] = module
return module
