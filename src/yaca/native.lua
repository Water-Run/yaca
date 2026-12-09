--[[
Author: WaterRun
Date: 2026-12-09
File: native.lua
Description: Returns the yaca.native C module that the yaca static Lua library preloads. Tests running on a stock interpreter install a stand-in through package.loaded before requiring application modules.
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
