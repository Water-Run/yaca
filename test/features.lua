--[[
Author: WaterRun
Date: 2026-12-29
File: features.lua
Description: Use the parts of the program that no other check opens and compare what they produce: the history of a packed Git repository, an archive that is unpacked, a reply that is copied, and the examples and recent conversations of the start page.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local driver = require("yaca.test")
local f = require("test.fixture")
local fs = require("yaca.fsx")
local i18n = require("yaca.i18n")
local util = require("yaca.util")
local op = f.op
i18n.language = "en"
local t = i18n.t

-- A repository of six commits, made with git repack. The older commits are stored as differences to the newest one.
local PACK = {
    ["objects\\pack\\pack-eb0ca45bc2fe1f0e4afebf241270db7b639c5640.idx"] = [[
/3RPYwAAAAIAAAAAAAAAAAAAAAEAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAAAAg
AAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAMAAAADAAAAAwAAAAMAAAADAAAAAwAAAAMAAAADAAAAAwAAAAMAAAADAAAAAwAAAAMAAAADAAAAAwAAAAMAAAADAAAAAwAAAAMAAAADAAAAAwAAAAMA
AAADAAAAAwAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAUAAAAFAAAABgAAAAYAAAAGAAAABgAAAAYAAAAGAAAABgAAAAcAAAAHAAAABwAAAAcAAAAHAA
AABwAAAAcAAAAHAAAABwAAAAcAAAAHAAAABwAAAAcAAAAHAAAABwAAAAcAAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAA
AAgAAAAIAAAACQAAAAkAAAAJAAAACQAAAAkAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAALAAAACwAAAAsAAA
ALAAAADAAAAAwAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADwAAAA8AAAAPAAAADwAAAA8AAAAPAAAA
EAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAAB
AAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQ
AAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEQAAABEAAAASAAAAEgAAABIAAAASAAAAEgAAABIAAAASAAAAEg
AAABIAAAASAAAAEgAAABIAAAASAhbRuBZ4qVityLIvWGY+vicmFiEDX5t0Lr9VLth/AD1JREgL/qa6mSAjOhBAPR43ypxv8UmnV+/txGTdOAKdYbJB7Gn9SvajSdiMjWZqPFFEHeH9seWKhk6P51rC
vm9rf0bmnkbPPWr0lNZ3ntILDwrJSVnygRjRTUvBx39jvVQpywq010y4cpVw0pNdacapZnXqJso8wiUm8UjScBwr1HBt7fdOcwph1toL9WG0guq5SNaNdduZCU5X2fAvfspz3Qj5POLjArqH1eot/G
BPugaDR+JoSsb44rfSUouFl9tsoovu0g2mlWHTgV3Qs8tujcOGy1d5tRyEjSz5kSbK+Fm42eqNxXvMCJHt1G0uaYkPrXqWvYN9yqAFTkkoQPVy5Io8t5HS4IOvrwj2psrK3R6tlZZQeb2ImmGFFFKr
Xf3x82Jw/5eJWsD3WDfCYs/LPCHML/Ot7hIitExoCe2rRkgZD2mTVRAZ9cfRFGqcybtMEGA3URmpnquVrQlQ60uvIIoo9ecjkgaX+1ci6lAJUEdnzriURO2fjaV98pOlFZDXaHzs91Tc56BG6B5zQQ
EXAAAA+wAAA/sAAAIQAAAADAAAAYQAAAKcAAAEwQAABJIAAAOdAAAEPQAABNQAAAQOAAAEUAAAA4oAAAUDAAADKQAABH8AAAPM6wykW8L+Hw5K/r8kEnDbe2OcVkA135xOcKAJ2dPw2PnZ4+3Yw8s1
DQ==
]],
    ["objects\\pack\\pack-eb0ca45bc2fe1f0e4afebf241270db7b639c5640.pack"] = [[
UEFDSwAAAAIAAAASnT94nKXSwW3DMAwF0Lum4L1AIMo2JQNF0d5z6wSURccGYtmw1aBZoecO0RU6UDtHjWSDkhfyE+A7sawi4C0lSb2vxVeWCRMltrFvCGMdnHBs65AoJLPwKrmAdUgJY0DygdsmcO
pCdK5vAlElUZx3hOTQ8FsZ5hVeeVrOAi/39Ljd4rO83/qhm6cnQE+e2oqshQe7l9m301iK/O/a/H5+/3x8ARlzHLMAwtwDw3nOJ0iydeu4lHHOUAYusBW+bvsosNsCYwa5yHqFbuB8ksNdcGqhUgu1
WmjUAqkFrxaCWmjVAlo9of9KVL3lH5AMXFLmCIBveJwNxSEOwjAUBmAxsaQeSVKPea97fW3DWSba9a8kZNkpUCzhEFgkt8HALZawz3xbv/XjMgO2DbkC7JwrIpNGSqi5iErkRE1TGrxn4mSuecZlsS
Jcwa0Who85qiA2BJ8nV6BNS2ii0IR1pI6CW+/nwx6RPdHOmN/j/b09rX99jt0fogQorOgIgXh4nBXFsQ3CMBAAwAKkSB6ADsk9BW+//bbZJcXb/ykRijJFKiIxBC0l29DAFpGAa27t1q6fRlWba44l
SaXGPldV8SBMJZITzC6KQMVWSc2FRz1P1oNHZAcBUJxialwaDYMLhVNMOqi0QEFk6Y/b6CEv19PuP4A9wI8xn9vzPd9teLz2my8cuimF5wiDBHicFcuxDcIwEEDRAqRIHoAOyT3N2T47d8ySxr6zS4
SiTEGVSAxBS8k2NLBFJMJvXvXXbu2GaazVkkqgJCX2PZfohJDUS2N2PkluFLmQcs3mmsd6mSwmaUFTbsioaZuqeijQIAsjR26enCNdBthjQFzm8+EvgD3BljHf++tze9jwfB93P+HTKM/oCIQQeJwV
yjEOwjAMQNEBpEo5ABtSdgYcN3Zj7tLBidMRoaqnYKISh2Bl5DYscItKlOW/5S/N0vTTWKsnYymswtxRVeSibSmIhDyEmAw7CAWzRXfRsZ4nr+tR1CxUNSFhgk6ypSTKIVGIhJrJBpv747aNCebbaf
cXwB/WgHPf++tzfXh8vvebH/8qKS/nBYUdeJz7y36WXbekKDVVwcI8xTQ10SglLdnMwCQtKdHAzMLYxDzVyMzCJDHZLM0i1SjJPMXI1GhirD6zkZnhxH5rMSBlZmCgoG0ABFxcz6bsfNq1QsFw4wNZ
ZgCMJBrEOnicS87PK0nNK1Ew4wIAFZUDXKQCeJwzNDAwMzFRSMvMSdUrqShh6D1afYZj4tsruXqZnfxrq6btba49BQDuFQ9RpAJ4nDM0MDAzMVFIy8xJ1SupKGFgjp9dorc/VO9GPYOtp4sH979lu2
YCAMr0DMo6eJxLzs8rSc0rUTDlAgAVkwNbpAJ4nDM0MDAzMVFIy8xJ1SupKGEovT2T0y/85gf9ulPFdzl+2jx6zLQLAOutD2M6eJxLzs8rSc0rUTDhAgAVkQNapAJ4nDM0MDAzMVFIy8xJ1SupKGH4
+Dmp4P/0zqgD3yPMDyWdP22jeEYfAAIGEAk6eJxLzs8rSc0rUTDmAgAVjwNZpAJ4nDM0MDAzMVFIy8xJ1SupKGHw9T54vD55b4jmaa4t1312FE0tuDQZAOWLDvo6eJxLzs8rSc0rUTDiAgAVjQNYpA
J4nDM0MDAzMVFIy8xJ1SupKGFYwOrnqeHwtehJl832iZceNK9fz/ENAN41Dww6eJxLzs8rSc0rUTDkAgAViwNX6wykW8L+Hw5K/r8kEnDbe2OcVkA=
]],
}
local NEWEST, OLDEST = "38029d61b241ec69fd4af6a349d88c8d666a3c51", "a6cacadd1ead95965079bd889a61851452ab5dfd"

-- Read what the program has copied, by pasting it into an input field of the test copy.
--@param input integer Edit control.
--@return string Text of the private clipboard.
--@effect Replaces the text of the field and clears the private clipboard.
--@error Raises outside the private clipboard station.
local function pasted(input)
    assert(driver.private_paste(), "no private clipboard")
    op(input, "text", "")
    driver.private_paste(input)
    return op(input, "text")
end

-- Build an archive without compression.
--@param files table Ordered records {name, content}.
--@return string Bytes of a ZIP file with UTF-8 names.
local function archive(files)
    local parts, central, offset = {}, {}, 0
    for _, file in ipairs(files) do
        local name, content = file[1], file[2]
        local sum = 0xffffffff
        for index = 1, #content do
            sum = sum ~ content:byte(index)
            for _ = 1, 8 do sum = sum & 1 == 1 and sum >> 1 ~ 0xedb88320 or sum >> 1 end
        end
        sum = sum ~ 0xffffffff
        local common = string.pack("<I2I2I2I2I2I4I4I4I2I2", 20, 0x800, 0, 0, 33, sum, #content, #content, #name, 0)
        local entry = "PK\3\4" .. common .. name .. content
        parts[#parts + 1] = entry
        central[#central + 1] = "PK\1\2" .. string.pack("<I2", 20) .. common .. string.pack("<I2I2I2I4I4", 0, 0, 0, 0, offset) .. name
        offset = offset + #entry
    end
    local directory = table.concat(central)
    return table.concat(parts) .. directory .. "PK\5\6" .. string.pack("<I2I2I2I2I4I4I2", 0, 0, #files, #files, #directory, offset, 0)
end

-- Show the history of a repository that Git has packed, read a commit and copy its number.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Writes a small repository into the test folder and uses the private clipboard.
--@error Raises when commits are missing or their text differs.
f.case("Git history", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en")
    local work = util.join(root, "repository")
    assert(fs.mkdirs(util.join(work, ".git\\objects\\pack")))
    for name, text in pairs(PACK) do
        assert(native.fs_write(util.join(work, ".git\\" .. name), (native.base64((text:gsub("%s", "")), true))))
    end
    assert(native.fs_write(util.join(work, ".git\\HEAD"), "ref: refs/heads/main\n"))
    assert(native.fs_write(util.join(work, ".git\\packed-refs"), "# pack-refs with: peeled fully-peeled sorted \n" .. NEWEST .. " refs/heads/main\n"))
    f.start(root, work)
    local main = f.control()
    op(main, "menu", 1023)
    local form = f.control(nil, nil, t("git_title"))
    local list = f.control(form, "ListBox")
    -- Wait for the batches of the history.
    --@param none Captures the list.
    --@return boolean True with all commits.
    f.until_ready(function() return op(list, "count") == 6 end, "six commits")
    local text = f.rich(form)
    assert(op(text, "text"):find(NEWEST, 1, true) and op(text, "text"):find("改动 6", 1, true), op(text, "text"))
    op(list, "row", 6)
    -- Wait for the text of the oldest commit, which is rebuilt from a difference.
    --@param none Captures the text view.
    --@return boolean True once it is shown.
    f.until_ready(function() return op(text, "text"):find("改动 1", 1, true) ~= nil end, "oldest commit")
    local shown = op(text, "text")
    assert(shown:find(OLDEST, 1, true) and shown:find("Sample Author", 1, true)
        and shown:find("Line 12 of a long description that stays the same in every change.", 1, true), shown)
    f.click(form, t("git_copy"))
    assert(pasted(f.control(form, "Edit")) == OLDEST, "copied number")
    op(form, "close")
    f.wait(200)
    op(main, "close")
    f.exit(0)
end)

-- Unpack an archive, refuse to write over the result and refuse a path that leaves the folder.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Unpacks synthetic files inside the test folder.
--@error Raises when contents differ, existing files change or a file appears outside the folder.
f.case("Archive window", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en")
    local good, bad = util.join(root, "sample.zip"), util.join(root, "outside.zip")
    assert(native.fs_write(good, archive({ { "notes/读我.txt", "first\r\n" }, { "data.bin", ("\0\1\2"):rep(3000) } })))
    assert(native.fs_write(bad, archive({ { "../escaped.txt", "no" } })))
    f.start(root, root)
    local main = f.control()
    op(main, "menu", 1027)
    local form = f.control(nil, nil, t("zip"))
    op(f.control(form, "Button", t("zip_open")), "click")
    f.browse(t("zip_open"), good)
    local list = f.control(form, "ListBox")
    -- Wait for the contents of the chosen file.
    --@param none Captures the list.
    --@return boolean True with both entries.
    f.until_ready(function() return op(list, "count") == 2 end, "archive listed")
    local target = op(f.control(form, "Edit"), "text")
    assert(target:lower() == util.join(root, "sample"):lower(), target)
    f.click(form, t("zip_start"))
    -- Wait for the last file.
    --@param none Captures the target folder.
    --@return boolean True once both files are complete.
    f.until_ready(function()
        return native.fs_read(util.join(target, "notes\\读我.txt")) == "first\r\n"
            and native.fs_read(util.join(target, "data.bin")) == ("\0\1\2"):rep(3000)
    end, "archive unpacked")
    f.control(form, "Static", t("zip_done"))
    assert(native.fs_write(util.join(target, "data.bin"), "changed by the user"))
    f.click(form, t("zip_start"))
    f.control(form, "Static", t("zip_exists"))
    assert(native.fs_read(util.join(target, "data.bin")) == "changed by the user", "an existing file was replaced")
    op(f.control(form, "Button", t("zip_open")), "click")
    f.browse(t("zip_open"), bad)
    f.control(form, "Static", t("zip_path"))
    assert(op(f.control(form, "Button", t("zip_start")), "enabled") == 0, "a path outside the folder was accepted")
    assert(not native.fs_stat(util.join(root, "escaped.txt")))
    op(form, "close")
    f.wait(200)
    op(main, "close")
    f.exit(0)
end)

-- Insert an example, open a recent conversation from the start page and copy its last reply.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Uses the private clipboard.
--@error Raises when the draft is lost, another conversation opens or the copy differs from the source.
f.case("Start page and copying", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en")
    f.session(data, root, "Earlier work")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local input = f.control(main, "Edit")
    op(input, "text", "My own line")
    f.click(main, t("starter_1"))
    assert(op(input, "text") == "My own line\r\n" .. t("example_1"), op(input, "text"))
    op(input, "text", "")
    -- The second list belongs to the start page, the first one to the side bar.
    local recent = f.control(main, "ListBox", nil, 2)
    op(recent, "row", 1)
    f.wait(100)
    op(recent, "double")
    f.control(nil, nil, "Earlier work  -  yaca")
    input = f.control(main, "Edit")
    op(input, "text", "Write a list")
    f.click(main, "Send")
    local source = "# Result\n\n- **one** `a\\b`\n- 二\n\n```lua\nprint(1)\n```"
    f.answer(f.request(), f.stream("openai", source))
    f.finished(main, "print(1)")
    f.wait(300)
    op(main, "menu", 1104)
    f.wait(300)
    local copied = pasted(input)
    assert(copied == (source:gsub("\n", "\r\n")), copied)
    op(input, "text", "")
    op(main, "close")
    f.exit(0)
end)
