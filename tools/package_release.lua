--[[
Author: WaterRun
Date: 2026-12-12
File: package_release.lua
Description: Validate all public version markers and stage one audited Win32 GUI image with a separate GitHub release description, using only the existing Lua build host.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local util = require("yaca.util")
local fsx = require("yaca.fsx")

-- Read a repository file from the build root.
--@param path string Project-relative name.
--@return string Complete binary file.
--@error Rejects missing or incomplete input.
local function read(path)
    local data, why = native.fs_read(path)
    assert(data and not why, "Cannot read " .. path)
    return data
end

-- Ensure both guides, the component notices and all compiled metadata describe the same release.
--@param none Uses files under the repository root.
--@return string Version without a leading tag prefix.
--@error Rejects malformed, noncanonical or inconsistent release versions.
local function check_version()
    local version = assert(read("README.rst"):match("^yaca (%d+%.%d+%.%d+)[\r\n]"), "Invalid version")
    for part in version:gmatch("%d+") do
        assert(#part <= 5 and tonumber(part) <= 65535 and tostring(tonumber(part)) == part, "Invalid version component")
    end
    local number = version:gsub("%.", ",") .. ",0"
    assert(read("README-zh.rst"):match("^yaca (%d+%.%d+%.%d+)[\r\n]") == version, "README version mismatch")
    local checks = {
        ["THIRD_PARTY_NOTICES.rst"] = { "yaca " .. version .. ": Third-Party Notices" },
        ["src/yaca/app.lua"] = { 'M.VERSION = "' .. version .. '"' },
        ["src/yaca/http.lua"] = { 'M.USER_AGENT = "yaca/' .. version .. '"' },
        ["native/yaca.manifest"] = { 'name="WaterRun.yaca" version="' .. version .. '.0"' },
        ["native/yaca.rc"] = { "FILEVERSION " .. number, "PRODUCTVERSION " .. number,
            '"FileVersion", "' .. version .. '"', '"ProductVersion", "' .. version .. '"' },
    }
    for path, markers in pairs(checks) do
        local source = read(path):gsub("%s+", " ")
        for _, marker in ipairs(markers) do assert(source:find(marker, 1, true), "Version mismatch in " .. path) end
    end
    return version
end

-- Verify the final PE, hash it once and publish an exact program copy and separate release notes.
--@param none Reads the current build output.
--@return nil No return value.
--@effect Atomically writes each generated file without removing extra files or changing the running program.
--@error Rejects an unexpected architecture, an occupied release directory or failed publication.
local function stage()
    local version, exe = check_version(), read("build/out/yaca.exe")
    local offset = string.unpack("<I4", exe, 61) + 1
    assert(exe:sub(1, 2) == "MZ" and exe:sub(offset, offset + 5) == "PE\0\0\x4c\x01"
        and string.unpack("<I2", exe, offset + 24) == 0x10b and string.unpack("<I2", exe, offset + 92) == 2,
        "Expected a 32-bit Intel Windows GUI executable")
    local folder = "build\\release\\v" .. version
    assert(fsx.mkdirs(folder))
    assert(not native.fs_stat(folder).reparse, "Release folder is a link")
    for _, item in ipairs(assert(native.fs_list(folder))) do
        assert(item.name == "yaca.exe" and not item.dir and not item.reparse, "Unexpected release asset")
    end
    local digest = util.hex(native.sha256(exe)):lower()
    local home = "https://github.com/Water-Run/yaca/blob/v" .. version .. "/"
    local notes = string.format([[# yaca %s

Windows XP SP3 – Windows 11 · x86 (32-bit) · Portable

下载 **yaca.exe**。升级前退出程序，备份并保留同目录下的 `__yaca__` 文件夹。

Download **yaca.exe**. To upgrade, close yaca, back up the `__yaca__` folder and keep it beside the replacement program.

[简体中文](%sREADME-zh.rst) · [English](%sREADME.rst) · [Notices](%sTHIRD_PARTY_NOTICES.rst) · [GPL-3.0](%sLICENSE)

Artifact: yaca.exe
Bytes: %d
SHA-256: %s
]], version, home, home, home, home, #exe, digest)
    local target = folder .. "\\yaca.exe"
    assert(native.fs_write(target, exe))
    assert(native.fs_write(folder .. ".md", (notes:gsub("([^\n])\n(Bytes:)", "%1  \n%2"):gsub("(%d)\nSHA", "%1  \nSHA"))))
    assert(read(target) == exe, "Release image changed during staging")
    print(target)
end

stage()
