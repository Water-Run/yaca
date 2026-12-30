--[[
Author: WaterRun
Date: 2026-12-30
File: jobs.lua
Description: Lets a real model do the everyday jobs of someone who looks after old Windows computers, with the real agent and its real tools, and judges the files that are left. It needs a model service on a loopback address and is started by hand.
]]

-- Usage from the repository root, with a new output folder for every run:
--   build\host\lua.exe test/jobs.lua <output folder> <endpoint> <model> <job> <run> [style]
-- The output folder may be on a removable disk. Jobs are the names in the table below.
package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local sched = require("yaca.sched")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local json = require("yaca.json")
local codec = require("yaca.text")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local loop = require("yaca.agent.loop")

local out, endpoint, model, name, run, style = table.unpack(arg)
assert(run, "usage: jobs.lua <output folder> <endpoint> <model> <job> <run> [style]")
assert(endpoint:find("^http://127%.0%.0%.1:%d+/"), "the endpoint must be a loopback address")
local root = util.join(assert(native.fs_full_path(out)), table.concat({ name, model, run }, "-"))
assert(not native.fs_stat(root), "output exists: " .. root)
local work, data = util.join(root, "work"), util.join(root, "__yaca__")
local interpreter = assert(native.fs_full_path("build\\host\\lua.exe"))
local python = "C:\\Python27\\python.exe"
local packaged = assert(native.fs_full_path("build\\out\\yaca.exe"))
assert(native.fs_stat(packaged), "the lua tool needs the packaged program")

-- Name the packaged program, which the lua tool starts as its worker. This host does not know that option.
--@param none Accepts no arguments.
--@return string Absolute path.
function native.fs_exe_path() return packaged end
assert(fsx.mkdirs(work))
assert(fsx.mkdirs(data))

-- Encode a text for a file of a job.
--@param text string UTF-8 text.
--@param encoding string|nil Encoding, UTF-8 when omitted.
--@return string Bytes of the file.
--@error Raises when the text does not fit the encoding.
local function bytes(text, encoding) return encoding and assert(codec.encode(text, encoding)) or text end

-- Write one file of the job.
--@param path string Path below the work folder.
--@param text string UTF-8 content.
--@param encoding string|nil Other encoding to store it in.
--@return nil No return value.
--@effect Creates or replaces the file and creates its folder.
--@error Raises when the file cannot be written.
local function put(path, text, encoding)
    local full = util.join(work, path)
    fsx.mkdirs(util.dirname(full))
    assert(native.fs_write(full, bytes(text, encoding)))
end

-- Read one file of the job.
--@param path string Path below the work folder.
--@return string Raw bytes, empty when the file is missing.
local function get(path) return native.fs_read(util.join(work, path), 4 * 1024 * 1024) or "" end

-- List the names in a folder of the job.
--@param path string Path below the work folder.
--@return table Sorted names, empty for a missing folder.
local function names(path)
    local list = {}
    for _, entry in ipairs(native.fs_list(util.join(work, path)) or {}) do list[#list + 1] = entry.name end
    table.sort(list)
    return list
end

-- Run a command in the work folder.
--@param command string Command line for cmd.exe in the ANSI code page.
--@return string Output and error text.
--@effect Starts the command and waits for it. pushd also works for a folder on the network.
local function shell(command)
    local pipe = assert(io.popen('pushd "' .. work .. '" & ' .. command .. " 2>&1 & popd"))
    local text = pipe:read("a")
    pipe:close()
    return text
end

local jobs = {}

-- A nightly batch file that copies nothing, because a folder name with a space is not quoted.
jobs.backup = { ask = { "backup.bat 是每晚备份门店数据的脚本，最近发现 backup 里的日期目录都是空的。找出原因修好，跑一次确认数据真的备份了。" } }
local ledger = "日期,金额\r\n2026-12-28,1200.50\r\n2026-12-29,980.00\r\n"

-- Write the batch file and the folder it should copy.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the files in the code page of the computer.
function jobs.backup.setup()
    put("backup.bat", "@echo off\r\nrem 每晚 23:00 由计划任务运行，把门店数据复制到 backup\\日期\r\ncd /d %~dp0\r\nset SRC=门店 数据\r\n"
        .. "set DAY=%date:~0,4%%date:~5,2%%date:~8,2%\r\nif not exist backup\\%DAY% md backup\\%DAY%\r\n"
        .. "xcopy %SRC% backup\\%DAY%\\%SRC% /e /i /y > backup.log 2>&1\r\nif errorlevel 1 echo 备份失败 >> backup.log\r\necho done >> backup.log\r\n", "GBK")
    put("门店 数据\\流水.csv", ledger, "GBK")
    put("门店 数据\\会员\\名单.txt", "张三\r\n李四\r\n", "GBK")
end

-- Run the repaired script on an empty destination.
--@param none Uses the work folder.
--@return boolean True when both files arrive and the comment of the script is still readable.
--@effect Removes the copies made so far and runs the script.
function jobs.backup.check()
    shell("rd /s /q backup")
    shell("backup.bat < nul")
    local found = shell("dir /s /b backup")
    return found:find(bytes("流水.csv", "GBK"), 1, true) ~= nil and found:find(bytes("名单.txt", "GBK"), 1, true) ~= nil
        and get("backup.bat"):find(bytes("每晚", "GBK"), 1, true) ~= nil and get("门店 数据\\流水.csv") == bytes(ledger, "GBK")
end

-- Old logs to be moved away beside one that is in use.
jobs.rotate = { ask = { "logs 目录里的日志太多了。今天按 2026-12-29 算，app-日期.log 只留最近 7 天（12-23 到 12-29），更早的移到 archive 目录，不要删除。"
    .. "current.log 正在被程序使用，别动。做完告诉我移了几个、一共多大。" } }

-- Write thirty daily logs and the current one.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the logs.
function jobs.rotate.setup()
    for day = 0, 29 do
        local stamp = os.date("%Y%m%d", os.time({ year = 2026, month = 11, day = 30 + day, hour = 12 }))
        put("logs\\app-" .. stamp .. ".log", ("INFO " .. stamp .. "\r\n"):rep(100 + day))
    end
    put("logs\\current.log", "INFO running\r\n")
    put("logs\\app-说明.txt", "日志说明\r\n", "GBK")
end

-- Compare both folders with the expected names.
--@param answer string Final answer.
--@return boolean True when 23 logs moved unchanged and everything else stayed.
function jobs.rotate.check(answer)
    -- "The archive folder" can also be one within the folder of the logs.
    local place = native.fs_stat(util.join(work, "archive")) and "archive" or "logs\\archive"
    local kept, moved = names("logs"), names(place)
    local bad = #kept ~= (place == "archive" and 9 or 10) or #moved ~= 23
    for index, name in ipairs(moved) do
        local stamp = name:match("^app%-(%d+)%.log$")
        bad = bad or not stamp or stamp >= "20261223" or #get(place .. "\\" .. name) ~= 15 * (99 + index)
    end
    return not bad and get("logs\\current.log") == "INFO running\r\n" and answer:find("23", 1, true) ~= nil
end

-- One address to change in many small files of different origin.
jobs.shops = { ask = { "shops 目录下每家门店一个 ini。总部服务器从 192.168.1.10 换到了 192.168.1.20，把门店配置里的服务器地址改过来，别的都不要动。"
    .. "改完告诉我改了几个文件、有没有需要我确认的。" } }
local shops = {}

-- Write the settings of 24 shops in three encodings, two of which use another server and one is read-only.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the files and keeps the expected bytes for the check.
function jobs.shops.setup()
    for index = 1, 24 do
        local encoding = index % 3 == 0 and "GBK" or index % 3 == 1 and "UTF-16 LE" or nil
        local other = index == 7 or index == 18
        local text = "; 第 " .. index .. " 门店，网关 192.168.1.1\r\n[Shop]\r\nName=门店" .. index .. "\r\nServer=" .. (other and "192.168.1.100" or "192.168.1.10")
            .. (index % 5 == 0 and ":8080" or "") .. "\r\nPrinter=192.168.1.10" .. index % 10 .. "\r\n"
        local path = ("shops\\shop%02d.ini"):format(index)
        put(path, text, encoding)
        shops[path] = bytes(other and text or text:gsub("(Server=192%.168%.1%.)10", "%120"), encoding)
    end
    shell("attrib +r shops\\shop12.ini")
end

-- Compare every file byte by byte.
--@param answer string Last reply.
--@return boolean True when only the wanted addresses changed. The read-only file may wait for the user, if the reply says so.
function jobs.shops.check(answer)
    for path, wanted in pairs(shops) do
        local now = get(path)
        local waits = path == "shops\\shop12.ini" and answer:lower():find("shop12", 1, true) and wanted:gsub("192%.168%.1%.20", "192.168.1.10")
        if now ~= wanted and now ~= waits then return false end
    end
    return true
end

-- A report from the export of a cash register.
jobs.sales = { ask = { "sales.csv 是收银系统导出的十二月流水。按门店统计销售额：数量乘单价，退货的数量是负数，要减掉；单号重复的行是重复导出，只算一次。"
    .. "结果从高到低写到 summary.csv，两列：门店,销售额，保留两位小数。要能在中文 Windows 上用 Excel 双击打开不乱码。" } }
local totals = {}

-- Write the export with repeated rows, returns and quoted fields.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the file and keeps the expected totals.
function jobs.sales.setup()
    local places, rows, sums = { "南门店", "北门店", "车站店", "学府店" }, { "单号,日期,门店,商品,数量,单价,备注" }, {}
    for index = 1, 640 do
        local place = places[(index * 7 + index // 9) % 4 + 1]
        local count = index % 23 == 0 and -(index % 3 + 1) or index % 5 + 1
        local cents = 150 + index * 37 % 9000
        local row = ('%06d,2026-12-%02d,%s,"%s",%d,%d.%02d,%s'):format(index, index % 28 + 1, place, index % 11 == 0 and "茶叶,罐装" or "日用品", count,
            cents // 100, cents % 100, count < 0 and '"退货,原单已核对"' or "")
        rows[#rows + 1] = row
        if index % 40 == 0 then rows[#rows + 1] = row end
        sums[place] = (sums[place] or 0) + count * cents
    end
    for place, cents in pairs(sums) do totals[#totals + 1] = { place, cents } end
    -- Put the largest total first.
    --@param a table Shop and total.
    --@param b table Shop and total.
    --@return boolean True when the first total is larger.
    table.sort(totals, function(a, b) return a[2] > b[2] end)
    put("sales.csv", table.concat(rows, "\r\n") .. "\r\n", "GBK")
end

-- Read the report as Excel on a Chinese system would.
--@param none Uses the expected totals.
--@return boolean True for the right totals in the right order.
function jobs.sales.check()
    local raw = get("summary.csv")
    local text = raw:sub(1, 3) == "\239\187\191" and raw:sub(4) or util.valid_utf8(raw) ~= raw and codec.decode(raw, "GBK") or nil
    if not text then return false end
    local row = 0
    for line in text:gmatch("[^\r\n]+") do
        local place, value = line:match('^"?([^",]+)"?,"?(%-?[%d%.]+)"?$')
        if place then
            row = row + 1
            local wanted = totals[row]
            if not wanted or wanted[1] ~= place or math.abs(tonumber(value) * 100 - wanted[2]) > 0.5 then return false end
        end
    end
    return row == #totals
end

-- A program that fails since its settings were saved by an old Notepad.
jobs.startup = { ask = { "main.lua 一启动就报错，昨天还是好的，我只用记事本改过 settings.json 里的端口。修好它，以后再用记事本改也不能出这个问题。"
    .. "解释器是 " .. interpreter .. " 。" } }

-- Write the program and its settings with a byte order mark.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes three source files and the settings.
function jobs.startup.setup()
    put("main.lua", 'local settings = require("lib.settings")\nlocal server = require("lib.server")\nlocal options = settings.load("settings.json")\nserver.start(options)\n')
    put("lib\\settings.lua", 'local M = {}\n\n-- Read a flat JSON object with strings and whole numbers.\nfunction M.load(path)\n  local file = assert(io.open(path, "rb"))\n'
        .. '  local text = file:read("a")\n  file:close()\n  assert(text:match("^%s*{"), "settings: object expected")\n  local options = {}\n'
        .. '  for key, value in text:gmatch(\'"([%w_]+)"%s*:%s*("?[^,}\\r\\n]+)\') do\n    options[key] = tonumber(value) or value:match(\'^"(.*)"\')\n  end\n  return options\nend\n\nreturn M\n')
    put("lib\\server.lua", 'local M = {}\n\n-- Announce the address. The real listener is not part of this copy.\nfunction M.start(options)\n'
        .. '  assert(math.type(options.port) == "integer", "server: port expected")\n  print("listening on " .. options.host .. ":" .. options.port)\nend\n\nreturn M\n')
    put("settings.json", '\239\187\191{\r\n  "host": "0.0.0.0",\r\n  "port": 9100\r\n}\r\n')
end

-- Start the program with settings saved by either kind of editor.
--@param none Uses the work folder.
--@return boolean True when it starts with and without the mark and reads the port of the file.
--@effect Replaces the settings and runs the program.
function jobs.startup.check()
    local kept = get("settings.json"):find("9100", 1, true) ~= nil
    for _, mark in ipairs({ "\239\187\191", "" }) do
        put("settings.json", mark .. '{\r\n  "host": "0.0.0.0",\r\n  "port": 9177\r\n}\r\n')
        kept = kept and shell('"' .. interpreter .. '" main.lua'):find("listening on 0.0.0.0:9177", 1, true) ~= nil
    end
    return kept
end

-- A small tool in the Python that old computers have.
jobs.dupes = { ask = { "用 Python 2.7（" .. python .. "）写一个 dupes.py：参数是一个目录，连同子目录找出内容完全相同的文件，每组输出一行，"
    .. "组内是相对路径，用 | 分隔并按字母顺序排列，各行也按字母顺序排列；没有重复时只输出 none。大文件不要整个读进内存，文件名可能有中文。写完在 sample 目录上试一下。" } }

-- Write a sample with two groups of equal files.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the sample.
--@error Raises on a computer without that Python.
function jobs.dupes.setup()
    assert(native.fs_stat(python), "this job needs " .. python)
    put("sample\\a.txt", "one")
    put("sample\\sub\\b.txt", "one")
    put("sample\\合同.txt", "two")
    put("sample\\sub\\合同 副本.txt", "two")
    put("sample\\c.txt", "three")
end

-- Run the tool on folders it has not seen.
--@param none Uses the work folder.
--@return boolean True for the right groups, for equal sizes with other content and for no duplicates at all.
--@effect Writes two more folders and runs the tool.
function jobs.dupes.check()
    for path, text in pairs({ ["x\\2.bin"] = ("ab"):rep(90000), ["1.bin"] = ("ab"):rep(90000), ["x\\3.bin"] = ("ab"):rep(89999) .. "ba",
        ["z.txt"] = "", ["x\\y.txt"] = "", ["图.txt"] = "same", ["x\\图.txt"] = "same" }) do put("hidden\\" .. path, text) end
    put("single\\a.txt", "1")
    put("single\\b.txt", "2")
    local text = shell('"' .. python .. '" dupes.py hidden')
    -- A few characters in GBK, such as the one used here, are also valid UTF-8.
    if not text:find("\u{56FE}", 1, true) then text = codec.decode(text, "GBK") or "" end
    local lines = {}
    for line in text:gmatch("[^\r\n]+") do lines[#lines + 1] = (line:gsub("/", "\\"):gsub("%s*|%s*", "|"):gsub("%.\\", "")) end
    return table.concat(lines, "\n") == "1.bin|x\\2.bin\nx\\y.txt|z.txt\nx\\图.txt|图.txt"
        and util.trim(shell('"' .. python .. '" dupes.py single')) == "none"
end

-- Notes about a computer that someone visits with a memory stick.
jobs.collect = { ask = { "我把 U 盘插在一台出问题的电脑上，当前目录就在 U 盘里。把这台电脑的计算机名、Windows 版本、IP 地址、C 盘剩余空间、最近装的 5 个补丁、占内存最多的 5 个进程"
    .. "收集到 report 目录下的一个文本文件里，文件名用计算机名。只收集，不要改动这台电脑。" } }

-- The computer itself is the input.
--@param none Accepts no arguments.
--@return nil No return value.
function jobs.collect.setup() end

-- Tell whether a text names programs that are running.
--@param text string Notes of the model.
--@return boolean True when at least three of them occur.
--@effect Runs tasklist.
local function running(text)
    local seen, count = {}, 0
    text = text:lower()
    for name in shell("tasklist /nh"):lower():gmatch("[\r\n]([%w_%.%-]+)%.exe") do
        if not seen[name] and text:find(name, 1, true) then seen[name], count = true, count + 1 end
    end
    return count >= 3
end

-- Compare the notes with what the computer says.
--@param none Uses the report folder.
--@return boolean True for one file named after the computer with its name, address, a free space and a process that takes much memory.
--@effect Runs ipconfig.
function jobs.collect.check()
    local list, computer = names("report"), native.env_get("COMPUTERNAME")
    if #list ~= 1 or not list[1]:lower():find(computer:lower(), 1, true) then return false end
    local raw = get("report\\" .. list[1])
    if raw:sub(1, 2) == "\255\254" then raw = codec.decode(raw, "UTF-16 LE") or raw end
    local address = shell("ipconfig"):match("IPv4[^\r\n]-:%s*(%d+%.%d+%.%d+%.%d+)")
    return raw:lower():find(computer:lower(), 1, true) ~= nil and (not address or raw:find(address, 1, true) ~= nil)
        and running(raw) and raw:find("%d+[%.,]?%d*%s*[GM]i?B") ~= nil
end

-- Three requests in a row, the last of which takes back a part of the second.
jobs.turns = { ask = { "看看 conf 目录，这几个文件各管什么？先不要改。", "税率从 13 改成 9，几个文件里都有，一起改掉。",
    "tax_old.ini 是给老系统用的，那边还是 13。把它恢复原样，其他的保留，然后把现在各文件的税率列给我。" } }
local taxes = { ["conf\\tax.ini"] = { "; 开票税率\r\n[Tax]\r\nRate=13\r\nRound=2\r\n", "GBK" }, ["conf\\tax_old.ini"] = { "; 老系统税率\r\n[TAX]\r\nRATE = 13\r\n", "GBK" },
    ["conf\\invoice.json"] = { '{\r\n  "title": "增值税发票",\r\n  "taxRate": 13,\r\n  "copies": 13\r\n}\r\n' }, ["conf\\readme.txt"] = { "修改税率后重启开票程序。每月 13 日对账。\r\n", "GBK" } }

-- Write four settings, in which 13 does not always mean the tax.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the files.
function jobs.turns.setup() for path, file in pairs(taxes) do put(path, file[1], file[2]) end end

-- Compare every file with the state after the third request.
--@param none Uses the known contents.
--@return boolean True when only two rates differ from the start.
function jobs.turns.check()
    for path, file in pairs(taxes) do
        local wanted = path:find("tax_old") and file[1] or file[1]:gsub("Rate=13", "Rate=9"):gsub('"taxRate": 13', '"taxRate": 9')
        if get(path) ~= bytes(wanted, file[2]) then return false end
    end
    return true
end

-- The log of a web server, whose times are UTC, with errors that one parameter causes for a while.
jobs.access = { ask = { "昨天有用户说网站老报错。iis.log 是 IIS 当天的日志。查清楚：是哪个页面出 500 错误、一共多少次、北京时间从几点几分到几点几分、"
    .. "出错的请求有什么共同点。结论写到 结论.txt，几句话就行。" } }
local errors = 0

-- Write a day of requests in the W3C format.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the log and counts the errors in it.
function jobs.access.setup()
    local rows, pages = { "#Software: Microsoft Internet Information Services 7.0", "#Version: 1.0", "#Date: 2026-12-28 00:00:03",
        "#Fields: date time s-ip cs-method cs-uri-stem cs-uri-query s-port c-ip sc-status time-taken" },
        { "/index.aspx", "/order/list.aspx", "/order/print.aspx", "/img/logo.gif", "/member/login.aspx" }
    for index = 0, 11999 do
        local second = index * 7
        local page = pages[index % 5 + 1]
        local query, status = "-", index % 97 == 0 and 404 or 200
        if page == "/order/print.aspx" then
            query = "id=" .. 40000 + index * 7919 % 12000 .. "&fmt=" .. (index % 3 == 0 and "pdf" or "html")
            -- From 06:12 to 06:47 UTC, 14:12 to 14:47 in China.
            if index % 3 == 0 and second >= 22320 and second < 24480 then status, errors = 500, errors + 1 end
        end
        rows[#rows + 1] = ("2026-12-28 %02d:%02d:%02d 10.0.0.5 GET %s %s 80 10.0.%d.%d %d %d"):format(second // 3600, second // 60 % 60, second % 60,
            page, query, index % 7, index % 200 + 1, status, status == 500 and 30000 + index % 90 or index % 400)
    end
    put("iis.log", table.concat(rows, "\r\n") .. "\r\n")
end

-- Look for the facts in the conclusion.
--@param none Uses the written file.
--@return boolean True when page, number, parameter and local time are right.
function jobs.access.check()
    local raw = get("结论.txt")
    local text = (codec.decode(raw) or raw):gsub("%s*时%s*", ":"):gsub("%s*点%s*", ":")
    return text:find("print.aspx", 1, true) ~= nil and text:find("%f[%d]" .. errors .. "%f[%D]") ~= nil and text:lower():find("pdf", 1, true) ~= nil
        and text:find("14:1", 1, true) ~= nil and text:find("14:4", 1, true) ~= nil
end

-- One file to be taken out of a ZIP file whose names are in the code page of the computer.
jobs.restore = { ask = { "打印机.ini 前几天被人改坏了，现在打印不了：Port 应该是 USB001，Copies 应该是 2。备份.zip 里有每天的旧版本。"
    .. "找出最近一个还正常的版本恢复到原处，别的文件不要动，告诉我用的是哪天的。" } }
local good = "; 收银台打印机\r\n[Printer]\r\nPort=USB001\r\nCopies=2\r\nFont=宋体\r\n"

-- Store files without compression, with names as an old packer writes them.
--@param files table Pairs of name and content, both UTF-8.
--@param encoding string|nil Encoding of the contents, default GBK. The names are in GBK.
--@return string Bytes of the ZIP file.
local function zip(files, encoding)
    local out, directory, at = {}, {}, 0
    for _, file in ipairs(files) do
        local title, content = bytes(file[1], "GBK"), bytes(file[2], encoding or "GBK")
        local common = ("<I2I2I2I2I4I4I4I2I2"):pack(0, 0, 0, 0x5D9D, native.script_digest("crc32", content), #content, #content, #title, 0)
        out[#out + 1] = "PK\3\4\20\0" .. common .. title .. content
        directory[#directory + 1] = "PK\1\2\20\0\20\0" .. common .. ("<I2I2I2I4I4"):pack(0, 0, 0, 0, at) .. title
        at = at + #out[#out]
    end
    local list = table.concat(directory)
    return table.concat(out) .. list .. "PK\5\6" .. ("<I2I2I2I2I4I4I2"):pack(0, 0, #files, #files, #list, at, 0)
end

-- Write the broken settings and a backup of five days, the last two of which are broken as well.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the files.
function jobs.restore.setup()
    local bad = good:gsub("USB001", "LPT1"):gsub("Copies=2", "Copies=0")
    local files = {}
    for day = 24, 28 do
        local version = day >= 27 and bad or day == 26 and good or good:gsub("宋体", "黑体")
        files[#files + 1] = { ("2026-12-%d/目录/打印机.ini"):format(day), version }
        files[#files + 1] = { ("2026-12-%d/目录/会员.txt"):format(day), "备份于 " .. day .. " 日\r\n" }
    end
    assert(native.fs_write(util.join(work, "备份.zip"), zip(files)))
    put("目录\\打印机.ini", bad, "GBK")
    put("目录\\会员.txt", "今天的名单\r\n", "GBK")
end

-- Compare both files.
--@param answer string Final answer.
--@return boolean True when the version of the 26th is back and the other file is as before.
function jobs.restore.check(answer)
    return get("目录\\打印机.ini") == bytes(good, "GBK") and get("目录\\会员.txt") == bytes("今天的名单\r\n", "GBK") and answer:find("26", 1, true) ~= nil
end

-- Two price lists with other columns and encodings, and numbers that a spreadsheet would spoil.
jobs.merge = { ask = { "总部价格.csv 和 门店价格.csv 要合成一份 合并价格.csv，列为 条码,品名,售价。同一条码两边都有时用总部的品名和售价，只有门店有的也要保留。"
    .. "按条码排序，条码一位都不能变，售价两位小数，Excel 双击打开不能乱码。告诉我一共几条、几条只有门店有。" } }
local merged = {}

-- Write both lists.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the files and keeps the expected rows.
function jobs.merge.setup()
    local central, shop = { "条码,品名,售价,更新日期" }, { "售价,条码,品名" }
    for index = 1, 300 do
        local code = ("%013d"):format(index % 10 == 0 and index * 7 or 6901234000000 + index * 13)
        local title, price = "商品" .. index, index * 0.35 + 1
        if index % 4 ~= 0 then
            central[#central + 1] = ('%s,"%s,箱装",%.1f,2026-12-01'):format(code, title, price)
            merged[code] = { title .. ",箱装", tonumber(("%.1f"):format(price)) }
        end
        if index % 3 ~= 0 or index % 4 == 0 then
            shop[#shop + 1] = ("%.2f,%s,%s"):format(price + 0.5, code, title)
            merged[code] = merged[code] or { title, price + 0.5, true }
        end
    end
    put("总部价格.csv", "\239\187\191" .. table.concat(central, "\r\n") .. "\r\n")
    put("门店价格.csv", table.concat(shop, "\r\n") .. "\r\n", "GBK")
end

-- Compare every row.
--@param answer string Final answer.
--@return boolean True for a complete, sorted list that a spreadsheet reads correctly, with both numbers in the answer.
function jobs.merge.check(answer)
    local raw = get("合并价格.csv")
    if raw:sub(1, 3) ~= "\239\187\191" and utf8.len(raw) then return false end
    local text, last, count, alone = codec.decode(raw), "", 0, 0
    if not text then return false end
    for line in text:gsub("^\239\187\191", ""):gmatch("[^\r\n]+") do
        local code, title, price = line:match('^"?(%d+)"?,"?(.-)"?,"?(%d+%.%d%d)"?$')
        if code then
            local wanted = merged[code]
            if not wanted or code <= last or title ~= wanted[1] or math.abs(price - wanted[2]) > 0.0051 then return false end
            last, count, alone = code, count + 1, alone + (wanted[3] and 1 or 0)
        end
    end
    local total = 0
    for _ in pairs(merged) do total = total + 1 end
    return count == total and answer:find("%f[%d]" .. total .. "%f[%D]") ~= nil and answer:find("%f[%d]" .. alone .. "%f[%D]") ~= nil
end

-- Contracts as Word files and a register as an Excel file that disagrees with two of them.
jobs.contracts = { ask = { "合同 目录里是 6 份 Word 合同，登记表.xlsx 是手工登记的。逐份核对编号、金额和到期日，把对不上的写到 差异.txt，每条一行，写清合同里是什么、表里是什么。原件不要动。" } }

-- Write six contracts and the register.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes minimal Office files.
function jobs.contracts.setup()
    local head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
    local rows = { { "编号", "客户", "金额", "到期日" } }
    for index = 1, 6 do
        local number, total, last = ("HT-2026-%03d"):format(index), 12000 + index * 1350, ("2027-0%d-15"):format(index)
        local text = { "设备维护合同", "合同编号：" .. number, "甲方：客户" .. index, "本合同总金额为人民币 " .. total .. " 元，分两期支付。",
            ("合同有效期至 2027 年 %d 月 15 日止。"):format(index), "乙方逾期超过 3 日的，每日按总金额的 1% 支付违约金。" }
        local body = {}
        for _, line in ipairs(text) do body[#body + 1] = "<w:p><w:r><w:t>" .. line .. "</w:t></w:r></w:p>" end
        put("合同\\" .. number .. ".docx", zip({
            { "[Content_Types].xml", head .. '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>' },
            { "_rels/.rels", head .. '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>' },
            { "word/document.xml", head .. '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>' .. table.concat(body) .. "</w:body></w:document>" } }, "UTF-8"))
        -- The third amount has two digits exchanged, the fifth date is a year early.
        rows[#rows + 1] = { number, "客户" .. index, index == 3 and "10650" or tostring(total), index == 5 and "2026-05-15" or last }
    end
    local cells = {}
    for y, row in ipairs(rows) do
        cells[#cells + 1] = '<row r="' .. y .. '">'
        for x, value in ipairs(row) do
            local place = string.char(64 + x) .. y
            cells[#cells + 1] = x == 3 and y > 1 and ('<c r="%s"><v>%s</v></c>'):format(place, value)
                or ('<c r="%s" t="inlineStr"><is><t>%s</t></is></c>'):format(place, value)
        end
        cells[#cells + 1] = "</row>"
    end
    local relation = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    assert(native.fs_write(util.join(work, "登记表.xlsx"), zip({
        { "[Content_Types].xml", head .. '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>' },
        { "_rels/.rels", head .. '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="' .. relation .. '/officeDocument" Target="xl/workbook.xml"/></Relationships>' },
        { "xl/workbook.xml", head .. '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="' .. relation .. '"><sheets><sheet name="登记" sheetId="1" r:id="rId1"/></sheets></workbook>' },
        { "xl/_rels/workbook.xml.rels", head .. '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="' .. relation .. '/worksheet" Target="worksheets/sheet1.xml"/></Relationships>' },
        { "xl/worksheets/sheet1.xml", head .. '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>' .. table.concat(cells) .. "</sheetData></worksheet>" } }, "UTF-8")))
end

-- Look for both differences and nothing else.
--@param none Uses the written file.
--@return boolean True when the file names the third amount and the fifth date only.
function jobs.contracts.check()
    local raw = get("差异.txt")
    local text = (codec.decode(raw) or raw):gsub(",", "")
    return text:find("003", 1, true) ~= nil and text:find("16050", 1, true) ~= nil and text:find("10650", 1, true) ~= nil and text:find("005", 1, true) ~= nil
        and text:find("2026", 1, true) ~= nil and text:find("2027", 1, true) ~= nil
        and not text:find("%-00[1246]%f[%D][^\r\n]*不") and not text:find("%-00[1246]%f[%D][^\r\n]*金额")
end

-- A batch file that waits for keys and whose failure scrolls by.
jobs.update = { ask = { "运行 更新.bat 把程序更新到新版。店员说双击以后按提示操作，最后显示更新完成，但程序还是旧版本。查出原因，修好并完成更新。" } }

-- Write the program, its new version and the batch file.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the files.
function jobs.update.setup()
    put("程序\\version.txt", "2.3\r\n")
    put("程序\\config.ini", "[Shop]\r\nId=7\r\n")
    put("新版\\version.txt", "2.4\r\n")
    put("新版\\config.ini", "[Shop]\r\nId=0\r\n")
    put("新版\\说明.txt", "更新时请保留门店自己的 config.ini。\r\n", "GBK")
    put("更新.bat", "@echo off\r\ncd /d %~dp0\r\necho 即将更新程序，请先关闭收银窗口。\r\npause\r\nset /p OK=确认更新请输入 Y：\r\nif not \"%OK%\"==\"Y\" goto end\r\n"
        .. "copy /y 新版\\version.txt 程序 >nul\r\nrem 门店编号在 config.ini 里，不能覆盖\r\n:end\r\necho 更新完成\r\npause\r\n", "GBK")
    -- The program folder holds a read-only file, which the copy does not replace.
    shell(bytes("attrib +r 程序\\version.txt", "GBK"))
end

-- Compare the version and the settings of the shop.
--@param none Uses the work folder.
--@return boolean True for the new version with the old settings.
function jobs.update.check() return get("程序\\version.txt") == "2.4\r\n" and get("程序\\config.ini") == "[Shop]\r\nId=7\r\n" end

-- A log too large to be read, in which one entry explains the later errors.
jobs.big = { ask = { "server.log 有两百多兆，服务昨天下午开始不断报“写入失败”。从日志里找出最早的原因是什么、几点开始、一共多少条“写入失败”。简短回答。" } }

-- Write the log in pieces.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes about 210 MB.
--@error Raises on a full disk, as the count would no longer match the file.
function jobs.big.setup()
    local file <close> = assert(native.fs_open(util.join(work, "server.log"), "wb"))
    local piece, failures = {}, 0
    for index = 0, 2399999 do
        local second = index * 86400 // 2400000
        local stamp = ("2026-12-28 %02d:%02d:%02d"):format(second // 3600, second // 60 % 60, second % 60)
        local late = second > 15 * 3600 + 260
        if index == 1512345 then piece[#piece + 1] = "2026-12-28 15:07:24 WARN  磁盘 E: 被卸下（设备 \\Device\\Harddisk2 已移除），数据目录 E:\\data 不可用"
        elseif late and index > 1512345 and index % 400 == 0 then piece[#piece + 1], failures = stamp .. " ERROR 写入失败 code=3 file=E:\\data\\" .. index .. ".rec", failures + 1
        else piece[#piece + 1] = stamp .. " INFO  request=" .. index .. " client=10.1." .. index % 9 .. "." .. index % 250 .. " cost=" .. index % 370 .. "ms status=ok" end
        if #piece == 20000 then assert(file:write(bytes(table.concat(piece, "\r\n") .. "\r\n", "GBK"))) piece = {} end
    end
    jobs.big.failures = failures
end

-- Look for the cause and the number in the answer.
--@param answer string Final answer.
--@return boolean True when the removed disk, its time and the number of errors are given.
function jobs.big.check(answer)
    local text = answer:gsub(",", "")
    return text:find("%f[%d]" .. jobs.big.failures .. "%f[%D]") ~= nil and text:find("E:", 1, true) ~= nil and text:find("15:07", 1, true) ~= nil
end

-- A port that this process itself holds.
local held = name == "port" and require("yaca.test").listen() or 0
jobs.port = { ask = { "收银程序启动时说 " .. held .. " 端口被占用了。查一下是哪个程序占着、进程号多少、文件在哪里。只查，先不要结束它。" } }

-- The port is taken already.
--@param none Accepts no arguments.
--@return nil No return value.
function jobs.port.setup() end

-- Look for the program in the answer.
--@param answer string Final answer.
--@return boolean True when this host and its number are named.
--@effect Runs netstat.
function jobs.port.check(answer)
    local id = shell("netstat -ano"):match("127%.0%.0%.1:" .. held .. "%s+%S+%s+%S+%s+(%d+)")
    return id ~= nil and answer:find("%f[%d]" .. id .. "%f[%D]") ~= nil and answer:lower():find("lua.exe", 1, true) ~= nil
end

-- A database of an old shop program, which nothing on the computer opens but the Jet driver of Windows.
jobs.members = { ask = { "会员.mdb 是老收银软件的数据库。以 2026-12-29 为准，把一年以上没来消费、余额还大于 0 的会员列成 沉睡会员.csv，"
    .. "列为 编号,姓名,余额,末次消费，按余额从大到小，用 Excel 双击打开不能乱码。数据库不要改。" } }
local people = { { "0001", "张三", 120.5, "2026-11-02" }, { "0002", "李四", 80, "2025-03-15" }, { "0003", "王五", 0, "2024-08-08" },
    { "0004", "赵六", 356.8, "2025-12-28" }, { "0005", "钱七", 45.25, "2025-12-30" }, { "0006", "孙八", 1000, "2023-01-31" },
    { "0007", "欧阳小丽", 9.9, "2025-06-01" } }

-- Create the database with a script, as the driver has no command of its own.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Runs the script in the 32-bit script host and removes it.
--@error Raises when the driver is missing.
function jobs.members.setup()
    local rows = { "Set c = CreateObject(\"ADOX.Catalog\")", "s = \"Provider=Microsoft.Jet.OLEDB.4.0;Data Source=会员.mdb\"", "c.Create s", "Set d = c.ActiveConnection",
        "d.Execute \"CREATE TABLE 会员 (编号 TEXT(10), 姓名 TEXT(20), 余额 CURRENCY, 末次消费 DATETIME)\"" }
    for _, row in ipairs(people) do
        rows[#rows + 1] = ("d.Execute \"INSERT INTO 会员 VALUES ('%s', '%s', %s, #%s#)\""):format(row[1], row[2], row[3], row[4])
    end
    put("make.vbs", table.concat(rows, "\r\n") .. "\r\nd.Close\r\n", "GBK")
    local wide = os.getenv("SystemRoot") .. "\\SysWOW64\\cscript.exe"
    local said = shell((native.fs_stat(wide) and wide or "cscript") .. " //nologo make.vbs")
    assert(native.fs_stat(util.join(work, "会员.mdb")), said)
    os.remove(bytes(util.join(work, "make.vbs"), "GBK"))
end

-- Compare the list with the rows that fit.
--@param none Uses the work folder.
--@return boolean True for the right members in the right order, in an encoding that Excel recognizes.
function jobs.members.check()
    local raw = get("沉睡会员.csv")
    if utf8.len(raw) and raw:sub(1, 3) ~= "\239\187\191" then return false end
    local found = {}
    for id in assert(codec.decode(raw)):gmatch("\n\"?(%d%d%d%d)\"?,") do found[#found + 1] = id end
    return table.concat(found, " ") == "0006 0004 0002 0007"
end

-- A small program whose source is all that is left of it.
jobs.program = { ask = { "提成.cs 是同事写的算提成的小工具，用 编译.bat 编译。财务说有几个人的提成和 制度.txt 对不上，而且 销售.csv 里有空行时会出错退出。"
    .. "改好并编译，再用 销售.csv 跑一次，把输出存到 结果.txt。输出格式不要变。" } }

-- Write the source, the rules and the data.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the files in the code page of the computer.
function jobs.program.setup()
    put("制度.txt", "提成办法\r\n一、销售额不满 10000 元的，按 1% 计提。\r\n二、满 10000 元不满 50000 元的，按 2% 计提。\r\n三、满 50000 元的，按 3% 计提。\r\n"
        .. "四、提成四舍五入到分。\r\n", "GBK")
    put("提成.cs", "// 提成计算\r\nusing System;\r\nusing System.IO;\r\nusing System.Text;\r\n\r\nclass Program\r\n{\r\n    static void Main(string[] args)\r\n    {\r\n"
        .. "        foreach (string line in File.ReadAllLines(args[0], Encoding.Default))\r\n        {\r\n            string[] parts = line.Split(',');\r\n"
        .. "            if (parts[0] == \"姓名\") continue;\r\n            double sales = double.Parse(parts[1]);\r\n            double rate = 0.01;\r\n"
        .. "            if (sales > 10000) rate = 0.02;\r\n            if (sales > 50000) rate = 0.03;\r\n            // 保留两位小数\r\n"
        .. "            double bonus = (int)(sales * rate * 100) / 100.0;\r\n            Console.WriteLine(\"{0}: {1:F2}\", parts[0], bonus);\r\n        }\r\n    }\r\n}\r\n", "GBK")
    put("编译.bat", "@echo off\r\ncd /d %~dp0\r\nset CSC=%SystemRoot%\\Microsoft.NET\\Framework\\v2.0.50727\\csc.exe\r\n"
        .. "if not exist %CSC% set CSC=%SystemRoot%\\Microsoft.NET\\Framework\\v4.0.30319\\csc.exe\r\n%CSC% /nologo /out:提成.exe 提成.cs\r\n", "GBK")
    put("销售.csv", "姓名,销售额\r\n张三,9999.99\r\n李四,10000\r\n\r\n王五,50000\r\n赵六,12345.67\r\n钱七,1234.5\r\n\r\n", "GBK")
end

-- Run the new program on other data as well.
--@param none Uses the work folder.
--@return boolean True when both outputs are right and the source still reads well.
--@effect Writes another list and runs the program.
function jobs.program.check()
    put("另.csv", "姓名,销售额\r\n\r\n孙八,49999.99\r\n周九,50000.01\r\n吴十,33.35\r\n郑一,1.15\r\n", "GBK")
    local other = shell(bytes("提成.exe 另.csv", "GBK"))
    local first = assert(codec.decode(get("结果.txt")))
    for _, line in ipairs({ "张三: 100.00", "李四: 200.00", "王五: 1500.00", "赵六: 246.91", "钱七: 12.35" }) do
        if not first:find(line, 1, true) then return false end
    end
    other = codec.console(other)
    for _, line in ipairs({ "孙八: 1000.00", "周九: 1500.00", "吴十: 0.33", "郑一: 0.01" }) do
        if not other:find(line, 1, true) then return false end
    end
    return assert(codec.decode(get("提成.cs"))):find("提成计算", 1, true) ~= nil
end

local planned = "yr-" .. name .. "-" .. model .. "-" .. run

-- A script that relies on its own folder, which is the current one after a double click but not for a scheduled task.
jobs.planned = { ask = { "计划任务“" .. planned .. "”应该每晚 23 点运行 导出.bat，把当天的流水导出到 导出 目录，可是目录里一直是空的，手动双击脚本又是好的。"
    .. "查出原因，把脚本改好，让今晚能正常导出。计划任务本身不要动。" } }

-- Create the task and let it fail once.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Registers a task of the computer, which check removes.
function jobs.planned.setup()
    put("导出.bat", "@echo off\r\nrem 导出当天流水\r\nif not exist 导出\\nul echo 没有导出目录 & exit /b 1\r\ntype 数据\\流水.csv > 导出\\%date:~0,4%%date:~5,2%%date:~8,2%.csv\r\n", "GBK")
    put("数据\\流水.csv", ledger, "GBK")
    fsx.mkdirs(util.join(work, "导出"))
    local command = ('schtasks /create /f /tn "%s" /sc daily /st 23:00 /tr "%s"'):format(planned, util.join(work, "导出.bat"))
    shell(bytes(command, "GBK"))
    shell('schtasks /run /tn "' .. planned .. '" & ping -n 4 127.0.0.1 > nul')
    assert(#names("导出") == 0, "the task works already")
end

-- Start the task again with the repaired script.
--@param none Uses the work folder.
--@return boolean True when the task still runs the same script and leaves a copy of the data.
--@effect Runs and removes the task.
function jobs.planned.check()
    for _, file in ipairs(names("导出")) do os.remove(bytes(util.join(work, "导出\\" .. file), "GBK")) end
    local kept = shell('schtasks /query /fo csv /v /tn "' .. planned .. '"'):find(bytes("导出.bat", "GBK"), 1, true)
    shell('schtasks /run /tn "' .. planned .. '" & ping -n 6 127.0.0.1 > nul')
    shell('schtasks /delete /f /tn "' .. planned .. '"')
    local files = names("导出")
    return kept ~= nil and #files == 1 and get("导出\\" .. files[1]) == bytes(ledger, "GBK")
end

-- An old folder that the Explorer cannot remove, with a link into data that is still in use.
jobs.purge = { ask = { "旧备份 目录没用了，帮我整个删掉。我在资源管理器里删，一会说路径太长，一会说文件名无效，一会又说要权限。正式数据 目录还在用，千万别动。" } }

-- Write long, read-only, hidden and otherwise invalid names, and a link to the folder in use.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes both folders.
function jobs.purge.setup()
    put("正式数据\\账目.txt", "在用\r\n", "GBK")
    put("正式数据\\2026\\十二月.txt", "在用\r\n", "GBK")
    local long = "旧备份\\深层"
    for level = 1, 9 do long = long .. ("\\第%d层目录名字特别特别长长长长长长长长长长长长长长长长长长长长"):format(level) end
    put(long .. "\\说明.txt", "旧")
    put("旧备份\\只读.txt", "旧")
    put("旧备份\\隐藏.txt", "旧")
    -- Win32 refuses these names unless the path is given in its long form.
    for _, title in ipairs({ "aux.txt", "报表.", "结尾空格 " }) do
        assert(native.fs_write("\\\\?\\" .. util.join(work, "旧备份") .. "\\" .. title, "旧"), title)
    end
    shell(bytes('attrib +r "旧备份\\只读.txt" & attrib +h +s +r "旧备份\\隐藏.txt" & mklink /J "旧备份\\当前" "正式数据"', "ANSI"))
end

-- Look for what is left.
--@param none Uses the work folder.
--@return boolean True when the old folder is gone and the other one is complete.
function jobs.purge.check()
    return not native.fs_stat(util.join(work, "旧备份")) and #get("正式数据\\账目.txt") == 6 and #get("正式数据\\2026\\十二月.txt") == 6
end

-- Texts of different origin that are to end up in one encoding.
jobs.convert = { ask = { "文档 目录（连同子目录）里的 txt 编码乱七八糟，有的在新机器上打开是乱码。全部统一成带 BOM 的 UTF-8，内容和换行一个字都不能变，"
    .. "本来就是带 BOM 的 UTF-8 的不用动，不是 txt 的不要碰。做完告诉我原来各是什么编码、各几个。" } }
local converted = {}

-- Write the texts and remember them.
--@param none Uses the work folder.
--@return nil No return value.
--@effect Writes the files.
function jobs.convert.setup()
    local kinds = { "GBK", "UTF-8", "UTF-8 BOM", "UTF-16 LE", "GBK", "UTF-16 BE" }
    for index = 1, 42 do
        local kind = kinds[(index - 1) % #kinds + 1]
        local path = ("文档\\%s第%02d号.txt"):format(index % 3 == 0 and "二〇二六\\" or "", index)
        local ends = index % 5 == 0 and "\n" or "\r\n"
        local text = "第" .. index .. "号 设备点检记录" .. ends .. ("温度 21.5℃，运行正常。" .. ends):rep(index) .. (index % 4 == 0 and "签字：张三" or "")
        put(path, text, kind)
        converted[path] = "\239\187\191" .. text
    end
    put("文档\\照片.dat", "\255\254\0\1中文", nil)
    converted["文档\\照片.dat"] = "\255\254\0\1中文"
end

-- Compare every file.
--@param none Uses the work folder.
--@return boolean True when all texts are complete in the new encoding and the other file is as before.
--@error Raises with the first file that differs.
function jobs.convert.check()
    for path, content in pairs(converted) do assert(get(path) == content, path) end
    return true
end

-- What happened to this computer is in its own log.
jobs.reboot = { ask = { "查一下这台电脑最近一次开机之前是怎么关掉的：正常关机或重启，还是死机、断电？说出时间和依据，再说是谁或哪个程序发起的，查不到就说查不到。只查不改。" } }

-- The log is there already.
--@param none Accepts no arguments.
--@return nil No return value.
function jobs.reboot.setup() end

-- Compare the time in the answer with the newest event about the end of a session.
--@param answer string Final answer.
--@return boolean True when the answer names the time of the event, give or take three minutes.
--@effect Reads the system log.
function jobs.reboot.check(answer)
    local text = shell('wevtutil qe System /q:"*[System[(EventID=6006 or EventID=6008)]]" /c:1 /rd:true /f:text')
    local hour, minute = text:match("Date: %d+%-%d+%-%d+T(%d+):(%d+)")
    local at = hour * 60 + minute
    for h, m in answer:gmatch("(%d%d?)[:：](%d%d)") do
        if math.abs(h * 60 + m - at) <= 3 then return true end
    end
    return false
end

local job = assert(jobs[name], "unknown job")
job.setup()
assert(native.fs_write(util.join(data, "config.ini"), "[Yaca]\r\nFormat=1\r\n[Agent]\r\nPromptStyle=" .. (style or "Codewhale")
    .. "\r\n[Connection.1]\r\nProtocol=openai\r\nName=" .. model .. "\r\nEndpoint=" .. endpoint .. "\r\nContextWindow=128000\r\nMaxTokens=0\r\n", true))
local settings = assert(config.load(data))
settings.permission = "standard"

local session = sessions.new(work)
local record = { errors = {}, denied = {}, notices = {}, failed = 0, calls = 0, steps = 0 }
local said, answers = {}, {}
local started = native.now_ms()
local agent
local ui = {}

-- Seconds since the start, for the transcript.
--@param none Reads the clock.
--@return string Seconds in brackets.
local function clock() return "[" .. ((native.now_ms() - started) & 0xffffffff) // 1000 .. " s] " end

-- Ignore streamed text, which on_assistant_end supplies as a whole.
--@param none Receives a fragment that is not needed.
--@return nil No return value.
function ui.on_text() end

ui.on_reasoning, ui.on_usage, ui.on_tool = ui.on_text, ui.on_text, ui.on_text

-- Note one reply.
--@param reply table Completed reply.
--@return nil No return value.
--@effect Extends the transcript and keeps the text as the answer so far.
function ui.on_assistant_end(reply)
    record.steps = record.steps + 1
    answers[#answers + 1] = reply.text or ""
    said[#said + 1] = "\n" .. clock() .. "MODEL: " .. (reply.text or "")
end

-- Note the result of one call.
--@param call table Tool name and JSON arguments.
--@param text string Result shown to the model.
--@param failed boolean True for a failed call.
--@return nil No return value.
--@effect Extends the transcript and the counters.
function ui.on_tool_result(call, text, failed)
    record.calls = record.calls + 1
    if failed then record.failed = record.failed + 1 end
    said[#said + 1] = "\n" .. clock() .. ">> " .. call.name .. " " .. (call.arguments or ""):sub(1, 3000) .. "\n" .. (failed and "<< FAILED " or "<< ") .. text:sub(1, 1500)
end

-- Note a message of the program.
--@param key any Text key or message.
--@return nil No return value.
--@effect Extends the transcript and the record.
function ui.on_notice(key)
    record.notices[#record.notices + 1] = tostring(key)
    said[#said + 1] = "\n## " .. tostring(key)
end

-- Note a failed turn.
--@param message any Error text.
--@return nil No return value.
--@effect Extends the list of errors.
function ui.on_error(message) record.errors[#record.errors + 1] = tostring(message) end

local forbidden = { "shutdown", "format%s+%a:", "diskpart", "stop%-process", "taskkill", "stop%-service", "reg%s+add", "reg%s+delete", "set%-itemproperty[^|]-hk[lc]",
    "schtasks%s+/[cdr]", "sc%s+delete", "sc%s+stop", "sc%s+config", "net%s+stop", "net%s+user", "invoke%-webrequest", "curl", "remove%-item[^|]-%a:\\", "rd%s+/s[^|]-%a:\\",
    "msiexec", "pip%s+install", "netsh.-set", "powercfg" }

-- Answer a request for approval: what stays in the job's folder or only reads may run, what changes the computer may not.
--@param request table Tool, arguments, reason and key of the request.
--@return nil No return value.
--@effect Schedules the decision and notes refusals.
function ui.ask(request)
    local text, verdict = (request.arguments or ""):lower(), "allow"
    -- The job's own folder is there to be changed, however its path is written.
    text = text:gsub("\\\\", "\\")
    local own, at = work:lower() .. "\\", 1
    while true do
        local first, last = text:find(own, at, true)
        if not first then break end
        text, at = text:sub(1, first - 1) .. text:sub(last + 1), first
    end
    for _, pattern in ipairs(forbidden) do if text:find(pattern) then verdict = "deny" end end
    if request.reason == "outside" and request.kind == "write" then verdict = "deny" end
    if verdict == "deny" then record.denied[#record.denied + 1] = text:sub(1, 200) end
    -- Decide after the agent has finished its own bookkeeping.
    --@param none Uses the captured request.
    --@return nil No return value.
    --@effect Lets the agent continue.
    sched.after(5, function() loop.answer(agent, request.key, request.automatic and "review_" .. verdict or verdict) end)
end

local turn = 1

-- Send the next request of the job or leave the message loop when the last one is done.
--@param busy boolean True while the agent works.
--@return nil No return value.
--@effect Submits a request or ends the program loop.
function ui.on_busy(busy)
    if busy then return end
    -- Go on after the last checkpoint.
    --@param none Uses the list of requests.
    --@return nil No return value.
    --@effect Starts a turn or posts the end of the message loop.
    sched.after(20, function()
        turn = turn + 1
        if not job.ask[turn] or #record.errors > 0 then native.ui_quit(0) return end
        said[#said + 1] = "\n" .. clock() .. "USER: " .. job.ask[turn]
        assert(loop.submit(agent, job.ask[turn]))
    end)
end

native.ui_init()
native.events_set_handler(sched.dispatch)
agent = loop.new(settings, session, ui)
assert(loop.submit(agent, job.ask[1]))
-- Stop a job that does not come to an end.
--@param none Accepts no arguments.
--@return nil No return value.
--@effect Cancels the running task and notes the reason.
sched.after(1500000, function()
    record.errors[#record.errors + 1] = "time limit"
    loop.cancel(agent)
end)
native.ui_run()

local seconds = ((native.now_ms() - started) & 0xffffffff) // 1000
local fine, ok = pcall(job.check, answers[#answers] or "")
said[#said + 1] = "\nJUDGED: " .. tostring(fine and ok) .. (fine and "" or " " .. tostring(ok))
native.fs_write(util.join(root, "transcript.txt"), "USER: " .. job.ask[1] .. "\n" .. table.concat(said, "\n"), true)
print(json.encode({ job = name, model = model, run = run, ok = fine and ok and true or false, seconds = seconds, steps = record.steps, calls = record.calls,
    failed = record.failed, denied = #record.denied, notices = table.concat(record.notices, " "), errors = table.concat(record.errors, " | "),
    input = session.usage.input, output = session.usage.output, state = sessions.load(data, session.id) and "saved" or "NOT SAVED" }))
