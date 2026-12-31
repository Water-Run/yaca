--[[
Author: WaterRun
Date: 2026-12-22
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

-- Take the version from the program and ensure that all compiled metadata describes the same release.
--@param none Uses files under the repository root.
--@return string Version without a leading tag prefix.
--@error Rejects malformed, noncanonical or inconsistent release versions.
local function check_version()
    local version = assert(read("src/yaca/app.lua"):match('M%.VERSION = "([%d.]+)"'), "Invalid version")
    assert(version:match("^%d+%.%d+$"), "Invalid version")
    for part in version:gmatch("%d+") do
        assert(#part <= 5 and tonumber(part) <= 65535 and tostring(tonumber(part)) == part, "Invalid version component")
    end
    local number = version:gsub("%.", ",") .. ",0,0"
    local checks = {
        ["src/yaca/http.lua"] = { 'M.USER_AGENT = "yaca/' .. version .. '"' },
        ["native/yaca.manifest"] = { 'name="WaterRun.yaca" version="' .. version .. '.0.0"' },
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
--@param none Reads the current build output, or a separate audited image with --candidate.
--@return nil No return value.
--@effect Atomically writes each generated file without removing extra files or changing the running program.
--@error Rejects unexpected architecture, stale version resources, an occupied directory or failed publication.
local function stage()
    local path = arg[1] == "--candidate" and "build/candidate/yaca.exe" or "build/out/yaca.exe"
    local version, exe = check_version(), read(path)
    assert(#exe < 10000000, "The release image must be smaller than 10 MB")
    local offset = string.unpack("<I4", exe, 61) + 1
    assert(exe:sub(1, 2) == "MZ" and exe:sub(offset, offset + 5) == "PE\0\0\x4c\x01"
        and string.unpack("<I2", exe, offset + 24) == 0x10b and string.unpack("<I2", exe, offset + 92) == 2,
        "Expected a 32-bit Intel Windows GUI executable")
    local pe = require("yaca.agent.scriptlib.pe").new(native.fs_full_path)
    local resource = assert(pe.read(path)).version
    local fixed = version .. ".0.0"
    assert(resource and resource.file == fixed and resource.product == fixed
        and resource.FileVersion == version and resource.ProductVersion == version,
        "Executable version mismatch: rebuild yaca.exe for " .. version)
    assert(read(path) == exe, "Executable changed during version verification")
    local digest = util.hex(native.sha256(exe)):lower()
    local folder = arg[1] == "--candidate" and ("build\\packages\\v" .. version .. "-" .. digest:sub(1, 12))
        or ("build\\release\\v" .. version)
    assert(fsx.mkdirs(folder))
    assert(not native.fs_stat(folder).reparse, "Release folder is a link")
    for _, item in ipairs(assert(native.fs_list(folder))) do
        assert(item.name == "yaca.exe" and not item.dir and not item.reparse, "Unexpected release asset")
    end
    local home = "https://github.com/Water-Run/yaca/blob/v" .. version .. "/"
    local notes = string.format([[# yaca %s

Windows 2000 – Windows 11 design target · x86 (32-bit) · Portable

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

-- Assemble the optional local manual with its actual screenshots, CRLF text and offline HTML links.
--@param none Reads UTF-8 documents from the checkout and invokes the Docutils CLI for HTML only.
--@return nil No return value.
--@effect Writes an independent reading copy under build/manual/Manual.
--@error Rejects missing pictures, failed rendering and incomplete documents.
local function manual()
    local output = "build/manual/Manual/"
    -- The names of the copies and their sources. Pictures of the manual are looked up beside the copy.
    local documents = { { "en", "docs/manual/en.rst" }, { "zh", "docs/manual/zh.rst" },
        { "THIRD_PARTY_NOTICES", "THIRD_PARTY_NOTICES.rst" } }
    local renderer = os.getenv("DOCUTILS") or "docutils"
    assert(renderer:match("^[%w%._:%-/\\]+$"), "set DOCUTILS to a CLI path without shell metacharacters")
    assert(fsx.mkdirs(output))
    require("tools.make_icon").preview(output .. "logo.png", 288)
    assert(native.fs_write(output .. "LICENSE", (util.lf(read("LICENSE")):gsub("\n", "\r\n"))))
    assert(native.fs_write(output .. "guide.css", [[body { margin:2em auto; padding:0 2em; max-width:60em;
font:16px/1.7 'Segoe UI','Microsoft YaHei',sans-serif; color:#161922; background:white }
a,h1,h2 { color:#152d8b } h1 { margin-top:1.8em; border-bottom:1px solid #dce0eb }
h1.title { margin-top:0 } img { max-width:100%; height:auto } img.align-right {float:right}
img.align-center {display:block; margin:1em auto; border:1px solid #dce0eb}
table { border-collapse:collapse; border:0; width:100% } td,th { padding:6px 10px; text-align:left;
border:0; border-bottom:1px solid #e1e4ed; vertical-align:top } pre,blockquote,th { background:#f3f5fa }
pre,blockquote { margin:1em 0; padding:12px 16px; border-left:3px solid #2441af; overflow:auto }
tt,pre {font-family:Consolas,monospace} tt { color:#006392 } .field-list {width:auto}
]]))
    for _, document in ipairs(documents) do
        local name = document[1]
        local source = util.lf(read(document[2])):gsub("(%.%. image:: )%.%./", "%1docs/")
        local html = source:gsub("logo%.svg", "logo.png")
        local lines, skipping = {}, false
        for _, line in ipairs(util.lines(source)) do
            if line:match("^%.%. image::") or line:match("^%.%. contents::") then skipping = true
            elseif skipping and line:match("^   :") then
                -- Omit attributes belonging to the removed picture or generated contents.
            else
                if not skipping or line ~= "" then lines[#lines + 1] = line end
                skipping = false
            end
        end
        local text = table.concat(lines, "\r\n") .. "\r\n"
        for _, reference in ipairs(documents) do
            local pattern = "<" .. util.escape_pattern(reference[1] .. ".rst") .. ">"
            text = text:gsub(pattern, "<" .. reference[1] .. ".txt>")
            html = html:gsub(pattern, "<" .. reference[1] .. ".html>")
        end
        assert(native.fs_write(output .. name .. ".txt", text))
        for image in html:gmatch("%.%. image:: (docs/[%w_/-]+%.png)") do
            assert(fsx.mkdirs(util.dirname(output .. image)))
            assert(native.fs_write(output .. image, read(image)))
        end
        local input = "build/manual/" .. name .. ".render.rst"
        assert(native.fs_write(input, html))
        local cmd = renderer:gsub("/", "\\") .. " --writer=html4 --halt=warning --no-file-insertion --no-raw --syntax-highlight=none"
            .. " --stylesheet=guide.css --link-stylesheet " .. input .. " " .. output .. name .. ".html"
        assert(os.execute(cmd), "Docutils failed for " .. name)
        assert(native.fs_remove(input))
    end
    print(output)
end

if arg[1] == "--manual" then manual() else stage() end
