--[[
Author: WaterRun
Date: 2026-12-13
File: advanced.lua
Description: Offline advanced lessons for the built-in guide. Each topic uses the same Markdown renderer and navigation as the illustrated introductory book.
]]

local M = {}

local zh = {
    { "从一项检查说起", [[
有一项每天夜间执行的备份，昨晚没有生成压缩包。现有一份
`backup.log` 和一份计划任务的说明。怎样请 yaca 帮忙？

## 先划定范围

将这两个文件的副本放在 `C:\YacaSample`。打开新对话，选择这个目录，
切换到 **Readonly**。先核对窗口上方的路径，再输入下列文字。

> 只查本目录。读 backup.log，列出昨晚最后一次成功和第一次失败的时间。
> 引用日志行号。资料不足的地方请注明。

若结果指出“拒绝访问”，再问“哪一行说明了运行账号？若没有，请说明
还要查什么”。这样可以区分日志所载的事实和有待核实的原因。

## 留下可复查的记录

输入 `/rename 夜间备份检查`，然后按 `Ctrl+D` 标记对话。关闭标签后，
从标记列表再打开它。核对标题、目录、原问题和引文。下面各节沿用这个
例子，说明程序怎样保存记录和办理一项任务。
]] },
    { "程序、数据与工作目录", [[
## 三处位置各有用途

| 位置 | 用途 |
| --- | --- |
| `yaca.exe` 所在目录 | 存放程序和随附的数据文件夹 |
| `__yaca__` | 本机设置、对话和运行日志 |
| `C:\YacaSample` | 本次检查的工作文件 |

对话中提到的相对路径从工作目录算起。工作目录可以和程序分开放置。
把程序装在 U 盘上，不会使硬盘上的项目文件也随盘移动。

程序把会话按工作目录分组。在本例中，可从 **关于 yaca** 打开数据
文件夹，再查看 `CONTEXT\C\YacaSample`。文件夹的层次便于查找原项目。
网络共享另列在 `CONTEXT\UNC` 下。

## 换用另一台机器

先退出程序，复制所需资料。新机器的盘符可能不同。先核对目录和账号，
再继续原任务。Windows 保护的密钥可能需要重新输入。搬动数据文件夹前，
另存一份完整副本。
]] },
    { "读懂 config.ini", [[
`config.ini` 是按用途分节的文本文件。方括号内是节名，等号左边是
项目名，右边是值。下面摘录了几项，供对照本机设置。

```ini
[Interface]
SystemTray=1
CloseToTray=0
RecentCount=12

[Lua]
OfferTool=1
Libraries=1
```

此例显示托盘图标。按窗口的关闭按钮会退出程序。若将第二项改成
`1`，关闭窗口会把程序收到托盘。关闭托盘功能时，原来的选择仍然保留。

## 试一试

在 **设置 > 常规** 修改最近对话的数量，再打开配置文件，查找
`RecentCount`。程序把选择写进了文件。标有星号的项目在下次启动时
才采用新值，改回原值时星号消失。

日常调整宜用设置窗口。直接编辑前先备份，避免用旧副本覆盖刚保存的
设置。向别人说明故障时，只摘录所需的节，删去密钥、代理和账号资料。
]] },
    { "读懂会话 XML", [[
每段已保存的对话各占一份 XML。可用 **工具 > 代码编辑器** 打开副本，
查找下列名称。尖括号内的名称指出一项资料的开始和结束。

| 项目 | 记录的内容 |
| --- | --- |
| `YacaContext` | 文件格式和本次保存的代数 |
| `Header` | 名称、标题、编号、日期和状态 |
| `Session` | 模型用量和思考等级 |
| `Facts` | 用户、模型和工具的原始记录 |
| `ModelView` | 压缩后采用的摘要和原记录序号 |

## 为什么要有编号

两个目录都可以有一段叫“夜间备份检查”的对话。改名时，程序保留原有的
`Id`，另行处理 Windows 文件名中的保留字、符号和重名。任务正在写入时，
改名可推迟到保存时办理。请在程序中改名。

`generation` 是保存次数的标记。两个窗口先后编辑同一份记录时，
后保存的窗口若发现磁盘上的版本已经改变，会停止覆盖。此时先保留
两边的内容，再重新打开磁盘上的一份核对。
]] },
    { "一次任务怎样进行", [[
这段反复进行的工作称为 **Agent Loop**。一次发送可以有数次往返。

1. 程序把本次要求、可用工具的说明和有关的谈话记录交给所选模型。
2. 模型可以直接回答，也可以提出一个操作，例如读取 `backup.log`。
3. yaca 核对参数、目录和权限。需要确认时，对话中会列出操作。
4. 工具把结果交还程序。程序将结果和原请求配成一对，交给模型。
5. 模型根据结果继续检查，或写出答复。若达到步数限制，程序会停下。

## 怎样看出是否办妥

“准备读取”只说明计划。看到工具名称和返回的行文，才知道实际
读到了什么。若读到的是“找不到文件”，下一步应核对目录和文件名。
工具报告失败，模型仍有机会根据错误改正参数。

同一项工作若反复失败，可以按 `Esc` 停止，补充线索后再继续。
停止不会撤销已经写入磁盘的内容。
]] },
    { "权限和操作确认", [[
## 先核对将要执行的操作

**Readonly** 适合查阅，**Std** 适合一般工作。**User** 可以分别指定
各类操作的处理方法。执行脚本和命令时，还要考虑当前 Windows 账号本来
具有的权限。

遇到确认请求时，请先看操作名称、路径和命令。需要核对完整参数时，
点击 **详情**。选择拒绝后，可以请模型改用只读办法。

## 自主判断

按设置需要自动判断的操作，会交给另一次模型请求审阅。横线随剩余时间
缩短。等待时间可在权限设置中调整。若没有取得可用的判断，请看对话中
留下的提示，决定如何处理。

在备份检查中，读取错误行和改写计划任务是两件事。若只需查明原因，
就不必授权改写。管理员身份也不能代替对操作范围的核对。
]] },
    { "长对话与上下文", [[
模型一次能读的内容有限。每次交给模型的文字还包括工具说明、项目约定
和前几次操作的结果。窗口下方的用量可供估计。

## 压缩怎样工作

程序估计下次请求将达到上下文容量的四分之三时，会尝试整理较早的
记录。也可输入 `/compact`。摘要交代目标、已办事项和未决问题，
近来的请求和工具结果仍供下次使用。原文留在 XML 的 `Facts` 中。

摘要会有遗漏。要核对某一行的具体内容，请让模型重新读取文件，
并写明日期和行号。对话文件本身有大小限制。工作告一段落时，
可另开新对话，在第一条消息中说明下一步和应查的资料。

## 继续上次的工作

先读最后一条工具结果，再输入 `/resume`。断线前若正写文件，
应先检查磁盘上的结果，避免把已经完成的步骤重做一次。
]] },
    { "用 Lua 核对数字", [[
一份日志有许多重复的记录。只要知道错误次数时，可以请模型用内置
Lua 在本机统计，只交回计数和少数例子。启用工具后仍须遵守权限设置。

## 手工核算

在 **设置 > Lua** 核对工作目录，输入下列脚本，先作语法检查，再运行。

```lua
local s = assert(fs.read("backup.log", 65536))
local total = 0
for line in s:gmatch("[^\r\n]+") do
    if line:find("ERROR", 1, true) then
        total = total + 1
    end
end
print(total)
```

此例只统计文件开头至多 65536 字节内含有大写 ERROR 的非空行。
一行中出现两次也只算一行。换成整份日志前，请先核对大小和编码。

`fs` 使用工作目录。启用附加库后可用 `require("json")` 读取 JSON，
或用 `require("text")` 转换文字编码。单次运行有时间和指令数限制。
]] },
    { "连接、地区和工具", [[
连接保存了模型名称、接口、密钥和用量限制。服务商可能把境内和
境外账号分开管理，也可能把不同业务空间分开计费。请选择签发密钥的
地区。切换地址时，旧密钥会从编辑框中清除。

## 建议的检查顺序

1. 先用 **测试连接** 确认服务有答复。
2. 新建对话，请它说出当前目录中一个已知文件的名称。
3. 再要求读取该文件的第一行。核对工具记录和实际内容。
4. 若能聊天却没有工具记录，请核对模型是否支持工具调用，以及当前
   权限和工具开关。

模型服务与远程连接各有用途。前者产生答复，后者指定某次操作应去的
机器。使用远程连接时，请注明别名。核对远端目录后再操作。
]] },
    { "追查一次故障", [[
## 先把故障缩小到一步

| 现象 | 先查什么 |
| --- | --- |
| 能发送，读不到文件 | 窗口上方的工作目录和工具返回的路径 |
| 读取中文出现乱码 | 用编辑器查看编码，再指定 GBK、Big5 或 UTF-8 |
| 接口拒绝请求 | 账号地区、型号、密钥和代理 |
| 对话不能保存 | 程序目录的写入权限、剩余空间和其他窗口 |

对话 XML 记录工作经过。`LOG` 中的日志用来按时间查找程序事件。
自动备份只复制对话 XML。工作目录中的原文件要另行备份。

## 报告问题

从 **帮助 > 关于 yaca** 记下版本和打包时间。说明 Windows 版本、
显示比例、所选语言，以及能够重新出现问题的最短操作步骤。
从 **帮助 > 问题反馈** 打开仓库的问题页。提交前遮住截图中的
密钥、密码、私人路径和对话内容。
]] },
}

local en = {
    { "A first investigation", [[
A nightly backup produced no archive. You have a copy of `backup.log`
and a description of the scheduled task. How should you start?

## Set the limits

Put both copies in `C:\YacaSample`. Start a chat in that folder. Select
**Readonly** and check the path at the top of the window. Enter the following.

> Read backup.log in this folder only. Give the times of the last success
> and the first failure last night. Quote line numbers. Point out any gaps.

If the answer mentions access denied, ask which line identifies the
account running the job. If the log does not say, ask what to check next.
Keep the observations separate from possible explanations.

## Keep a record

Enter `/rename Nightly backup` and press `Ctrl+D` to mark the chat.
Close the tab and reopen it from the marked list. Check the title, path,
original request and references. The following lessons use this example.
]] },
    { "Three locations", [[
| Location | Purpose |
| --- | --- |
| Folder containing `yaca.exe` | Program and portable data folder |
| `__yaca__` | Settings, conversations and program logs |
| `C:\YacaSample` | Working files for this investigation |

Relative file names start in the workspace. You can keep yaca on a USB
drive and work on files on a local disk. Moving the drive leaves those
files on the original computer.

Open the data folder from **About yaca**. Look in `CONTEXT\C\YacaSample`.
The folder names follow the original path. Network shares have their
own branch under `CONTEXT\UNC`.

## Changing computers

Close yaca and make a separate copy of the data before moving it.
Drive letters can change. Check the workspace and account before
resuming a task. A key protected by Windows may need to be entered again.
]] },
    { "Reading config.ini", [[
Brackets enclose the section name. In each line the setting appears
on the left of the equals sign and its value on the right. Compare the
following extract with your own file.

```ini
[Interface]
SystemTray=1
CloseToTray=0
RecentCount=12

[Lua]
OfferTool=1
Libraries=1
```

This example keeps an icon in the notification area. Closing the window
exits yaca. Change the second value to `1` to send the window to the
notification area instead. Turning off the icon retains the preference.

## Try it

Change the number of recent chats under **Settings > General**. Open
the configuration file and look for `RecentCount`. A star in the settings
window indicates a saved choice that will take effect at the next start.
Restore the original value to clear the star.

Use the settings window for routine changes. Before editing the file,
make a copy. An older copy may lack recent changes. Remove keys, proxy
details and account names from any excerpt you send to others.
]] },
    { "Inside a conversation", [[
Each saved conversation occupies one XML file. Open a copy in
**Tools > Code editor**. Look for the following names between angle brackets.

| Element | Contents |
| --- | --- |
| `YacaContext` | File format and save generation |
| `Header` | Name, title, identity, dates and state |
| `Session` | Usage and reasoning effort |
| `Facts` | Original messages and tool exchanges |
| `ModelView` | Summary and references to retained messages |

## Why keep a number?

Two folders can each contain a chat called Nightly backup. Renaming a
chat preserves its `Id`. The program handles reserved names, punctuation
and collisions. A requested rename may wait for a running task to save.
Use the rename command inside yaca.

The `generation` attribute changes with each save. When two windows
edit a chat, the second writer checks for a newer generation on disk.
If the versions differ, keep both sets of work and reopen the disk copy
before proceeding.
]] },
    { "Following the Agent Loop", [[
One request may involve several exchanges. The sequence is called
the **Agent Loop**.

1. The program sends the request, relevant conversation and descriptions
   of available tools to the selected model.
2. The model may answer directly or propose an operation such as reading
   `backup.log`.
3. yaca checks the arguments, location and permissions. An operation
   requiring approval appears in the conversation.
4. The tool reports its result. The program matches it to the request
   and passes the result back to the model.
5. The model can investigate further or give its answer. The program
   stops if the step limit is reached.

## Checking the result

An intention to read a file is only a plan. Check the tool entry for
the actual lines returned. If the file was missing, check the path.
The model can often correct an argument after seeing an error.

Press `Esc` if an operation fails repeatedly. Supply the missing detail
before continuing. Stopping leaves completed changes in place.
]] },
    { "Permission decisions", [[
Use **Readonly** for an inspection and **Std** for general work. **User**
allows a separate rule for each kind of action. Commands and scripts
also have the rights of the Windows account running them.

## When asked for a decision

Read the operation, path and command. Choose **Details** to see the
arguments. After declining, you can ask for another method.

## Automatic review

For actions subject to automatic review, a separate request asks the
model to examine the proposal. The line shortens as time runs out.
Adjust the waiting period in permission settings. If no usable decision
arrives, read the message attached to the operation.

Reading the failed backup entry and changing the scheduled task are
separate operations. You can investigate the failure without approving
a change. Check the scope even when running as an administrator.
]] },
    { "Long conversations", [[
A model can accept only a limited amount of material at once. Tool
definitions, project instructions and recent results also take space.
The usage display helps you judge the size of a conversation.

## Compaction

When the estimated request reaches three quarters of the context
window, yaca tries to summarize earlier work. You can also enter
`/compact`. The summary records the goal, results and outstanding work.
Recent requests and tool exchanges remain available. The original
messages stay in the `Facts` section of the XML file.

A summary may omit a detail. Ask for a fresh reading of a particular
line when accuracy matters. Give the date and line number. The XML
file has its own size limit. Start a new chat at a convenient break
and give the next step and the sources to check.

## Resuming

Read the last tool result before entering `/resume`. If the connection
failed during a write, check the file on disk first to avoid repeating
a completed operation.
]] },
    { "Checking a count in Lua", [[
To count recurring errors in a log, ask the model to use the built-in
Lua interpreter locally. Request the total and a few examples. Permission
rules still apply when the tool is enabled.

## A manual check

Open **Settings > Lua** and check the workspace. Enter this script,
check the syntax and run it.

```lua
local s = assert(fs.read("backup.log", 65536))
local total = 0
for line in s:gmatch("[^\r\n]+") do
    if line:find("ERROR", 1, true) then
        total = total + 1
    end
end
print(total)
```

The sample examines up to 65536 bytes from the start. It counts each
nonempty line containing uppercase ERROR once. Check the size and
encoding before adapting it to the whole file.

The `fs` functions use the workspace. With the extra libraries enabled,
`require("json")` provides a JSON reader and `require("text")` provides
encoding conversion. Time and instruction limits apply to each run.
]] },
    { "Connections and tools", [[
A connection holds a model name, endpoint, key and limits. Providers
may keep separate accounts in different regions or bill each workspace
separately. Select the region that issued the key. Changing hosts
clears the key field.

## Suggested checks

1. Use **Test connection** to check for a reply.
2. Start a chat and ask for the name of a known file in the workspace.
3. Ask to read its first line. Compare the tool entry with the file.
4. If the model answers without a tool entry, check its tool support,
   the current permissions and the tool settings.

A model connection supplies answers. A remote connection identifies
the computer for an operation. Name the remote alias explicitly and
check its working directory before proceeding.
]] },
    { "Tracing a fault", [[
## Isolate one step

| Symptom | Check first |
| --- | --- |
| File missing | Workspace and path returned by the tool |
| Garbled text | Editor encoding, then GBK, Big5 or UTF-8 |
| Service refuses a request | Region, model, key and proxy |
| Cannot save a conversation | Folder permissions, disk space and other windows |

The XML records what happened in a chat. The files in `LOG` help you
locate program events by time. Automatic backups copy the conversation
XML. Make a separate backup of the working files.

## Reporting a problem

Note the version and packaging time under **Help > About yaca**.
Include the Windows version, display scale, language and the shortest
sequence of steps that reproduces the problem. Choose **Help > Report
an issue** to open the issue tracker. Conceal passwords, keys, private
paths and conversation text before attaching pictures.
]] },
}

-- Build independent topic records so a reading position belongs only to its current guide.
--@param language string Active interface language.
--@return table Numbered titles, Markdown bodies and empty illustration lists.
function M.chapters(language)
    local result = {}
    for i, entry in ipairs(language == "zh" and zh or en) do
        result[i] = { title = i .. ". " .. entry[1], body = entry[2], figures = {} }
    end
    return result
end

return M
