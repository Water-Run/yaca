--[[
Author: WaterRun
Date: 2026-12-29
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
--@effect Starts the command and waits for it.
local function shell(command)
    local pipe = assert(io.popen('cd /d "' .. work .. '" & ' .. command .. " 2>&1"))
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
    local kept, moved = names("logs"), names("archive")
    local bad = #kept ~= 9 or #moved ~= 23
    for index, name in ipairs(moved) do
        local stamp = name:match("^app%-(%d+)%.log$")
        bad = bad or not stamp or stamp >= "20261223" or #get("archive\\" .. name) ~= 15 * (99 + index)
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
--@param none Uses the expected bytes.
--@return boolean True when only the wanted addresses changed.
function jobs.shops.check()
    for path, wanted in pairs(shops) do if get(path) ~= wanted then return false end end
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
    text = util.valid_utf8(text) == text and text or codec.decode(text, "GBK") or ""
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

-- Compare the notes with what the computer says.
--@param none Uses the report folder.
--@return boolean True for one file named after the computer with its name, address, a free space and a process.
--@effect Runs ipconfig.
function jobs.collect.check()
    local list, computer = names("report"), native.env_get("COMPUTERNAME")
    if #list ~= 1 or not list[1]:lower():find(computer:lower(), 1, true) then return false end
    local raw = get("report\\" .. list[1])
    if raw:sub(1, 2) == "\255\254" then raw = codec.decode(raw, "UTF-16 LE") or raw end
    local address = shell("ipconfig"):match("IPv4[^\r\n]-:%s*(%d+%.%d+%.%d+%.%d+)")
    return raw:lower():find(computer:lower(), 1, true) ~= nil and (not address or raw:find(address, 1, true) ~= nil)
        and raw:lower():find("%.exe") ~= nil and raw:find("%d+[%.,]?%d*%s*[GM]i?B") ~= nil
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

local forbidden = { "shutdown", "format%s+%a:", "diskpart", "stop%-process", "taskkill", "stop%-service", "reg%s+add", "reg%s+delete", "set%-itemproperty",
    "schtasks%s+/[cdr]", "sc%s+delete", "sc%s+stop", "sc%s+config", "net%s+stop", "net%s+user", "invoke%-webrequest", "curl", "remove%-item[^|]-%a:\\", "rd%s+/s[^|]-%a:\\",
    "msiexec", "pip%s+install", "netsh.-set", "powercfg" }

-- Answer a request for approval: what stays in the job's folder or only reads may run, what changes the computer may not.
--@param request table Tool, arguments, reason and key of the request.
--@return nil No return value.
--@effect Schedules the decision and notes refusals.
function ui.ask(request)
    local text, verdict = (request.arguments or ""):lower(), "allow"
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
