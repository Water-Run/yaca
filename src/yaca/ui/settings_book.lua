--[[
Author: WaterRun
Date: 2026-12-16
File: settings_book.lua
Description: Bilingual text of the guide topics about settings: the settings pages, key storage, the Prompts page, the data location, the workspace picker, the yaca tool and the temporary SSH server. Also holds the descriptions of the standing rules and the grouping of application actions that the handbook turns into lists.
]]

local M = {}

-- What each standing rule asks of the model, keyed by the rule id used in prompt.RULES and [Prompt].
-- The handbook adds the interface caption and the default state from the live rule list.
M.rules = {
    protect_home = {
        "不删除、移动、改名或清空用户主目录，其中的桌面、文档、下载和 AppData 等顶层文件夹，以及盘符根目录；在其他位置递归删除之前先核对确切路径。",
        "Never delete, move, rename or empty the user profile, its top-level folders such as Desktop, Documents, Downloads and AppData, or a drive root; confirm the exact path before any other recursive deletion." },
    protect_system = {
        "除非你点名要求，不改动 Windows 和 Program Files 文件夹、引导文件、驱动程序、服务和全机的注册表项。",
        "Leave the Windows and Program Files folders, boot files, drivers, services and machine-wide registry keys alone unless you name the exact change." },
    powershell_vars = {
        "在 PowerShell 中不给 `$HOME`、`$PWD` 等自动变量赋值；删除、移动或递归修改之前，确认路径变量非空且指向预期的位置，前一步失败即停止。",
        "In PowerShell, never assign to automatic variables such as `$HOME` or `$PWD`; before a deletion, move or recursive change, confirm that the path variable is set and points where intended, and stop if an earlier step failed." },
    backup_first = {
        "修改已有的配置文件或脚本之前，在旁边保留一份 `.bak` 副本，并说明位置。",
        "Before editing an existing configuration file or script, keep a `.bak` copy beside it and say where it is." },
    no_downloads = {
        "不从网络下载并运行程序、安装包或脚本，需要时请你自行取得。",
        "Never download and run programs, installers or scripts from the internet; ask you to obtain them instead." },
    mask_secrets = {
        "文件或输出中出现的密码、API Key、令牌和私钥，一律遮盖后再显示。",
        "Show passwords, API keys, tokens and private keys found in files or output only in masked form." },
    prefer_lua = {
        "计数、解析、比较文件、统计日志、处理结构化数据和批量改文本时，写一段有界的 Lua 脚本，而不是连串调用命令；只有 Lua 做不到的程序和系统命令才交给命令解释器。",
        "For counting, parsing, comparing files, log statistics, structured data and batch text edits, write one bounded Lua script instead of a series of shell commands; use the shell only for programs and system commands Lua cannot reach." },
    brief = {
        "答复只给结果、关键证据和下一步，不主动展开背景。",
        "Reply with the result, the key evidence and the next step, without background unless asked." },
    chinese = {
        "无论用哪种语言提问，都用简体中文答复。",
        "Reply in Simplified Chinese whatever the language of the request." },
}

-- Groups of yaca tool actions for the action list. Names absent from the running build are skipped.
M.action_groups = {
    { "查询", "Queries", { "status", "view", "tabs", "settings", "models", "recent", "marked", "workspaces",
        "commands", "find_chat", "help" } },
    { "页面与标签", "Pages and tabs", { "open", "select_tab", "move_tab", "close_tab", "previous", "next", "back",
        "topic", "zoom", "filter", "follow", "preview" } },
    { "外观与选项", "Appearance and options", { "theme", "navigation", "fold", "set", "reorder" } },
    { "对话与模型", "Chats and models", { "new_chat", "open_chat", "open_marked", "open_id", "workspace",
        "select_model", "reasoning", "test_model", "mark", "rename" } },
    { "权限模式", "Permission mode", { "mode" } },
    { "临时 SSH 服务器", "Temporary SSH server", { "ssh_server" } },
}

-- Each record holds a topic id and, per language, the title and the Markdown body.
M.topics = {
    { id = "settings",
      zh = { "设置页一览", [[
**设置** 菜单直接打开指定分类。右上角的设置图标回到上次查看的分类，首次打开时
显示 **常规**。在设置页再点图标，会返回上一个仍打开的标签，保留当前设置页。
分类排在页面上方，窗口较窄时改为下拉列表。设置写入 `config.ini`。标有星号的
项目在重新启动后生效。

设置页暂时收起导航栏。点击设置图标左侧的 **多代理面板**，会回到最近查看且仍打开
的对话并展开面板。没有打开的对话时，这个按钮停用。

- **常规**：界面语言，日期和时间格式，托盘与关闭方式，启动时检查更新，导航栏和
  最近对话条数，数据位置，Yaca 内置工具。
- **模型连接**：已保存的连接及其顺序，测试连接，密钥状态与解锁。
- **权限模式**：新对话默认模式，模式排序，切换到 Yolo 时确认，User 模式的规则和
  附加提示词，自主判断时限。
- **提示词**：提示词风格，常设规则，上下文压缩阈值，本机环境提示。
- **子代理** 默认关闭。更改总开关后需要重启。可设置同时运行数、使用积极性和权限。子任务受主对话权限限制。
- **外观**：深浅色和浅色时段，高对比度，正文字号和字体，消息时间与思考过程的
  显示，界面动画。
- **提示音**：总开关，音量，各事件的开关与试听。
- **发送方式**：引导、插入、排队的顺序，反转 Enter 和 Shift+Enter，命令符。
- **远程连接**：SSH 与远程桌面连接，临时 SSH 服务器。
- **命令解释器**：pwsh、Windows PowerShell 和 CMD 的使用顺序，交互式终端。
- **Lua**：是否向模型提供 Lua 工具，扩展库，运行限制，手动运行脚本。
- **备份与日志**：对话备份的目录和状态，运行日志的分文件方式。

**设置** 菜单底部的 **打开配置文件** 用记事本打开 `config.ini`，保存后的修改经检查即载入。

**另请参阅**  提示词；数据位置与恢复出厂设置；config.ini 参考。
]] },
      en = { "Settings at a glance", [[
The **Settings** menu opens a category directly. The settings icon opens
**General** on first use and returns to your last category on later visits.
Click it again to return to the last other tab still open. The category list
becomes a drop-down list in narrow windows. Changes are saved in `config.ini`.
Starred items take effect after a restart.

Settings temporarily hides navigation. Click **Multi-agent panel** beside the settings
icon to open the pane in the last chat you viewed that is still open. The
button is disabled when no chat is open.

- **General**: interface language, date and time formats, notification area
  and close behavior, update check at startup, navigation pane and number of
  recent chats, data location, Yaca tool access.
- **Model connections**: saved connections and their order, connection test,
  key state and unlocking.
- **Permission modes**: default for new chats, mode order, confirmation before
  Yolo, User mode rules and additional instructions, review timeout.
- **Prompts**: prompt style, standing rules, compaction threshold and notes about this computer.
- **Subagents** are off by default. Restart after changing the switch.
  Other settings control concurrency, initiative and the permission ceiling.
- **Appearance**: light and dark hours, high contrast, text size and fonts,
  display of message times and reasoning, interface animation.
- **Sounds**: master switch, volume, individual events and preview.
- **Input and sending**: order of guide, insert and queue, swapping Enter and
  Shift+Enter, command prefix.
- **Remote connections**: SSH and Remote Desktop profiles, temporary SSH
  server.
- **Command shells**: order of pwsh, Windows PowerShell and CMD, interactive
  terminal.
- **Lua**: whether the model may use the Lua tool, extension libraries, run
  limits, manual scripts.
- **Backup and logs**: conversation backup folder and status, rotation of the
  activity log.

**Open configuration file**, at the bottom of the **Settings** menu, opens
`config.ini` in Notepad; saved changes are checked and taken over.

**See also**  Prompts; Data location and factory reset; config.ini reference.
]] } },

    { id = "keys",
      zh = { "密钥的保存与解锁", [[
每条模型连接的 API Key 可以用三种方式保存，在编辑连接时的 **密钥存储** 中选择。

| 方式 | 何时解开 | 适用场合 |
| --- | --- | --- |
| **Windows 保护** | 使用时自动解开 | 固定在本机使用 |
| **密码加密** | 每次运行首次使用时输入密码 | 随 U 盘携带 |
| **明文（不推荐）** | 无需解开 | 临时测试 |

加密的密钥与接口的主机绑定。更换服务地址或地区后，需要为新地址重新输入密钥。

## 查看状态与解锁
在 **设置 > 模型连接** 中选中一条连接，下方的 **所选连接** 一栏显示它的密钥
状态，例如“密钥由密码保护，尚未解锁。首次使用时询问密码。”。密码加密的连接
旁边另有一个按钮：

- **解锁密钥**：现在输入密码。开始长任务之前先解锁，任务中途就不会被询问。
- **取消解锁**：清除本次运行已经解开的密钥，例如离开电脑之前。下次使用时重新
  询问密码。

密码和解开的密钥只保存在内存中，不写入任何文件，退出程序后即不复存在。

## 密码与密钥数据
新保存的密码加密密钥带有校验值，输错密码和密钥数据损坏会分别提示。输错密码时
重新输入即可；数据损坏说明配置中的密文被改动、截断或来自另一条连接，需要选择
**编辑**，再选择 **更换密钥** 重新填写。较早保存的密钥没有校验值，两种情况只有
一条笼统的提示，更换密钥或 **更改密码** 之后即改为新格式。各条提示的处理方法见
“排错：模型连接与密钥”。

忘记密码后无法恢复密钥，只能向服务商重新取得。**密码提示** 以明文保存，程序会
拒绝含有密码或密钥的提示。

## 换用其他电脑
**Windows 保护** 的密钥只能由原电脑上的原账户解开。准备把 yaca 带到别处之前，
在原电脑上把存储方式改为 **密码加密**；到新电脑上解锁并测试连接之后，再处理
原来的副本。

**另请参阅**  数据位置与恢复出厂设置；入门 3.1“填写连接设置”。
]] },
      en = { "Storing and unlocking keys", [[
The API key of each model connection can be stored in one of three ways,
chosen under **Key storage** when you edit the connection.

| Method | When it opens | Suited to |
| --- | --- | --- |
| **Windows protection** | Automatically when used | Use on this computer |
| **Password encryption** | At first use in each run | Carrying on a USB drive |
| **Plain text (not recommended)** | Never locked | Brief tests |

An encrypted key is bound to the host of the endpoint. After changing the
address or region of a service, enter the key again for the new address.

## Checking and unlocking a key
Select a connection in **Settings > Model connections**. The **Selected
connection** group below shows the state of its key, for example "The key is
password protected and locked. The password is asked on first use." A
password-protected connection has an additional button:

- **Unlock key** asks for the password now. Unlock before a long task so that
  it is not interrupted later.
- **Lock key** discards the key unlocked in this run, for example before you
  leave the computer. The next use asks for the password again.

The password and the unlocked key stay in memory, are never written to a file
and are gone when yaca exits.

## Passwords and key data
A newly saved password-encrypted key carries a check value, so a wrong
password and damaged key data produce different messages. After a wrong
password, simply try again. Damaged data means the encrypted record in the
configuration was altered, truncated or copied from another connection;
choose **Edit**, then **Replace key**, and enter the key again. Keys saved
earlier lack the check value and give a single combined message until the key
is replaced or the password is changed with **Change password**. The remedy
for each message is given under "Troubleshooting: model connections and keys".

A forgotten password cannot be recovered; obtain a new key from the provider.
The password hint is stored as plain text, and yaca refuses a hint that
contains the password or the key.

## Moving to another computer
A key under **Windows protection** opens only for the original account on the
original computer. Before taking yaca elsewhere, switch the connection to
**Password encryption** on the original computer. Unlock and test it on the
new computer before discarding the old copy.

**See also**  Data location and factory reset; Basics, section 3.1,
"Connection details".
]] } },

    { id = "prompts",
      zh = { "提示词", [[
**设置 > 提示词** 决定系统提示词中可以调整的部分：工作方式、常设规则，以及程序
根据这台电脑附加的说明。这一页的改动在重新启动后生效：一次运行期间提示词保持
不变，服务端可以复用缓存，减少用量和等待时间。**User 模式附加提示词** 同样在
重新启动后生效。

## 提示词风格
五种风格以各自参照的编程 Agent 命名，规定模型怎样安排工作和汇报结果，不改变
任何权限。初始为 **Codewhale**。

- **Codewhale**：先定简短的计划和检查点，修改前后检查工作区，结束时记录改动、
  测试和遗留风险。
- **DSH**（DeepSeek Harness）：保持稳定的任务目标，小批量取证，逐条解读工具
  结果之后再决定下一步。
- **OpenCode**：先读邻近的上下文，遵循项目已有的写法，小范围修改并运行最近的
  检查。
- **Pi**：目标明确时从最小的有效操作开始，核对结果后简短答复；目标不清时只问
  一个问题。
- **CodeX**（OpenAI Codex）：以验证为终点，复现问题或先定验收检查，修复原因，
  保留无关的改动，最后复查全部改动并说明验证情况。

现场排障时，**DSH** 和 **Pi** 的步骤较为克制；开发和修复代码时，**CodeX** 和
**OpenCode** 更重视测试与复查。

风格也用于主模型派工、子代理执行和结果汇报。新建子代理时可选择通用、
调查、实施或复核。调查和复核只能读取。主代理可以按编号追问同一对话中
已结束且未关闭的子代理。职责与权限上限保留。详见入门第 5.6 节。

## 常设规则
常设规则写进每一次请求，对所有对话和模式都有效。它们约束模型的做法，但不是
权限：规则不能放开被禁止的操作，程序也不会依据规则拦截操作。

<<rules>>

## 本机环境提示
这一栏只读，显示程序根据这台电脑的情况附加给模型的说明。可能出现的有：

- Windows XP、Server 2003 等旧版本：提醒每一步要小，磁盘和内存有限。
- 没有 PowerShell：建议把解析、计数和编码转换交给内置 Lua。
- 物理内存不超过 1 GB：要求分页读取大文件。
- 本机 ANSI 代码页为 GBK、Big5 等：说明无签名文本使用的编码。

普通的新电脑无需这些说明，栏内显示“这台电脑无需额外的环境提示。”。

## 模型收到哪些内容
每次请求的系统提示词依次包括：

1. 角色和通用的工作规则；
2. 提示词风格和已开启的常设规则；
3. 本机信息：Windows 版本、计算机名、Windows 账户名、是否以管理员身份运行，以及
   环境提示；
4. 本轮可用工具的使用说明；
5. 工作目录和本机日期；
6. 项目说明：数据文件夹中的 `AGENTS.md`，以及在工作目录中依次查找到的第一个
   `AGENTS.md`、`CLAUDE.md` 或 `YACA.md`，每份读取前 32 KB；
7. 当前权限模式的规则，**User** 模式下还有附加提示词。

其后才是对话记录、工具结果和所附图片。服务商因此能看到计算机名和账户名，在
客户的电脑上工作时请留意。

**另请参阅**  在旧版 Windows 上工作；入门 5.2“设置 User 模式”。
]] },
      en = { "Prompts", [[
**Settings > Prompts** controls the adjustable parts of the system prompt: the
working approach, the standing rules and the notes yaca adds about this
computer. Changes on this page take effect after a restart. The prompt stays
the same throughout a run, so the service can reuse its cache, which reduces
usage and waiting time. **Additional instructions for User mode** likewise
take effect after a restart.

## Prompt style
The five styles are named after the coding agents whose approach they follow.
A style governs how the model organizes its work and reports results; it
changes no permission. The initial style is **Codewhale**.

- **Codewhale**: sets a short plan with checkpoints, inspects the working tree
  before and after edits, and closes with a record of changes, tests and
  remaining risks.
- **DSH** (DeepSeek Harness): keeps a stable objective, gathers evidence in
  small batches and interprets every tool result before choosing the next
  step.
- **OpenCode**: reads the immediate context, follows the conventions of the
  project, makes focused edits and runs the closest available checks.
- **Pi**: for a clear request, starts with the smallest useful action, checks
  the result and answers briefly; when the goal is unclear, asks a single
  question.
- **CodeX** (OpenAI Codex): works through to verification, reproducing the
  problem or defining an acceptance check, fixing the cause, preserving
  unrelated changes and reviewing the final changes with a note on what was
  verified.

For on-site troubleshooting, **DSH** and **Pi** take measured steps; for
development and code fixes, **CodeX** and **OpenCode** put more weight on
tests and review.

The style also guides the parent when assigning work, the child during
execution and the final report. Choose General, Explore, Implement or Review
before sending. Explore and Review are read-only. The parent can follow up
with an open, finished subagent in the same chat by number. The role and
access limit remain in effect. See section 5.6 in Getting started.

## Standing rules
Standing rules are included in every request and apply to all chats and modes.
They govern how the model works, but they are not permissions: a rule cannot
allow a blocked operation, and yaca does not block operations on the strength
of a rule.

<<rules>>

## About this computer
This read-only box shows the notes yaca adds to the prompt for this computer.
They may include:

- An older release such as Windows XP or Server 2003: keep each step small, as
  disks and memory are limited.
- No PowerShell: leave parsing, counting and encoding conversion to the
  built-in Lua.
- 1 GB of physical memory or less: read large files in pages.
- An ANSI code page such as GBK or Big5: the encoding of text without a
  signature.

An ordinary modern computer needs none of these, and the box shows "This
computer needs no extra environment notes."

## What the model receives
The system prompt of every request contains, in order:

1. the role and the general working rules;
2. the prompt style and the standing rules that are on;
3. information about this computer: the Windows version, computer name,
   Windows account name, whether yaca runs as administrator, and the
   environment notes;
4. instructions for the tools available in this turn;
5. the workspace and the local date;
6. project instructions: `AGENTS.md` in the data folder and the first of
   `AGENTS.md`, `CLAUDE.md` or `YACA.md` found in the workspace, the first
   32 KB of each;
7. the rules of the current permission mode, plus the additional instructions
   in **User** mode.

The conversation, tool results and attached pictures follow. The provider can
therefore see the computer name and account name, which deserves attention on
a customer's computer.

**See also**  Working on older Windows; Basics, section 5.2, "Configure User
mode".
]] } },

    { id = "data",
      zh = { "数据位置与恢复出厂设置", [[
yaca 的设置、对话、日志和归档都保存在一个数据文件夹中。**设置 > 常规** 的
**数据位置** 一栏显示当前使用的文件夹，**打开数据文件夹** 在资源管理器中打开它。

## 三种位置
- **原地（随程序）**：`yaca.exe` 旁的 `__yaca__`。程序和数据可以一起复制或随
  U 盘携带，这是初始选择。
- **本机（此 Windows 用户）**：当前用户本地应用数据目录下的 `yaca`，例如
  `C:\Users\用户名\AppData\Local\yaca`。适合程序放在只读位置，或由多人共用。
- **自定义文件夹**：任意完整路径，记录在程序旁的 `yaca-data.txt` 中。适合把数据
  放到另一块磁盘。

此外，命令行参数 `--data 文件夹` 可以为单次运行指定数据文件夹，不改变上述设置。

## 启动时的查找顺序
1. 命令行中的 `--data`；
2. 程序旁的 `__yaca__`；
3. `yaca-data.txt` 第一行写明的文件夹，不存在时程序会建立它，无法使用时跳过并
   在设置页注明；
4. 本机用户目录中的 `yaca`。

都找不到时视为首次运行：程序所在的文件夹可以写入，就在旁边建立 `__yaca__`，
否则使用本机用户目录。另一处标准位置还有一份未使用的数据时，设置页会列出它的
路径，程序不会自动合并或删除它。

## 切换位置
1. 在 **数据位置** 中选择新的位置；选择 **自定义文件夹** 时填写完整路径。
2. 点击 **切换并重启**，核对提示中的目标路径后确认。

程序把全部数据复制到新位置（目标已有 yaca 数据时直接使用它），把原来的
`__yaca__` 或本机目录改名为“原名.moved-日期-时间”保留作备份，然后重新启动。
从自定义文件夹切出时，原文件夹保持不动，只删除 `yaca-data.txt`。核对新位置
无误后，可以自行删除备份。

## 随 U 盘使用
- 选择 **原地（随程序）**，退出 yaca 之后再拔出 U 盘。
- 数据位于 U 盘等可移动磁盘时，同一磁盘上的工作目录按盘内的相对位置记录。换到
  另一台电脑后，即使盘符改变，对话仍归在原来的工作目录下。
- 模型密钥选择 **密码加密**。**Windows 保护** 的密钥只能由原电脑的原账户解开。

## 恢复出厂设置
**恢复出厂设置…** 把 `config.ini` 改名为“config.ini.reset-日期-时间”，然后重新
启动。全部设置回到初始值，包括模型连接和密钥；对话、日志、归档和备份保持不变。
需要找回某项设置时，可以打开改名后的文件查看。

> **注意**  切换位置和恢复出厂设置都会立即重新启动程序。请先等待任务、随问和
> 备份结束，并保存需要的草稿。

**另请参阅**  密钥的保存与解锁；命令行参数；入门第 9 章“便携数据与项目说明”。
]] },
      en = { "Data location and factory reset", [[
yaca keeps its settings, conversations, logs and archives in one data folder.
**Data location** under **Settings > General** shows the folder in use, and
**Open data folder** opens it in Explorer.

## Three locations
- **Beside the program**: `__yaca__` next to `yaca.exe`. Program and data can
  be copied together or carried on a USB drive. This is the initial choice.
- **For this Windows user**: `yaca` in the local application data folder of
  the current user, for example `C:\Users\name\AppData\Local\yaca`. Suitable
  when the program sits in a read-only place or is shared by several people.
- **Chosen folder**: any full path, recorded in `yaca-data.txt` beside the
  program. Suitable for keeping the data on another disk.

In addition, the command-line option `--data folder` selects a data folder for
a single run without changing these settings.

## Order of search at startup
1. `--data` on the command line;
2. `__yaca__` beside the program;
3. the folder named on the first line of `yaca-data.txt`, which yaca creates
   if missing, or skips with a note on the settings page if unusable;
4. `yaca` in the folder of the current user.

If none is found, this is a first run: yaca creates `__yaca__` beside the
program when that folder is writable, and otherwise uses the folder of the
current user. If the other standard location holds an unused copy of yaca
data, the settings page lists its path; yaca never merges or deletes it.

## Switching the location
1. Under **Data location**, select the new location; for **Chosen folder**,
   enter the full path.
2. Click **Switch and restart**, check the target path in the message and
   confirm.

yaca copies all data to the new location (or uses the yaca data already
there), renames the old `__yaca__` or user folder to "name.moved-date-time" as
a backup and restarts. When leaving a chosen folder, that folder stays as it
is and only `yaca-data.txt` is removed. Once the new location is verified, you
may delete the backup yourself.

## Working from a USB drive
- Select **Beside the program**, and exit yaca before removing the drive.
- When the data is on a removable drive, workspaces on the same drive are
  recorded relative to it. On another computer the chats stay with their
  workspaces even if the drive letter changes.
- Use **Password encryption** for model keys. A key under **Windows
  protection** opens only for the original account on the original computer.

## Factory reset
**Restore defaults…** renames `config.ini` to "config.ini.reset-date-time" and
restarts. All settings return to their initial values, including model
connections and keys; conversations, logs, archives and backups remain. To
recover a particular setting, open the renamed file.

> **Caution**  Switching the location and restoring defaults both restart
> yaca at once. Let tasks, side questions and backups finish first, and keep
> any drafts you need.

**See also**  Storing and unlocking keys; Command-line options; Basics,
chapter 9, "Portable data and project instructions".
]] } },

    { id = "picker",
      zh = { "选择工作目录", [[
**文件 > 新建工作目录**、导航栏工作树旁的加号和 `/addfolder` 都打开同一个选择
页，用法与资源管理器相近。

- 左侧分三组：**选择盘符** 列出各个驱动器及其卷标或类型；**常用位置** 包括桌面、
  文档和 yaca 所在文件夹；**已有工作目录** 列出已登记的目录和各自的对话数。
- 右侧列出当前位置的子文件夹。单击把它选为目标，双击进入；单击空白处，目标回到
  当前文件夹。底部的状态行始终显示目标路径。
- **后退**、**前进** 和 **上一级** 按浏览的经过移动。也可以在地址栏中粘贴完整
  路径，按 `Enter` 直接使用；路径两端的引号可以保留，只写盘符也可以。

右下角的按钮随目标而变：目标尚未登记时为 **添加并使用**，已经登记时为 **使用此
目录**，目标不存在时为 **创建并使用**。

## 新建文件夹
在地址栏输入新文件夹的完整路径，按 `Enter`。程序确认上一级存在后，提示文件夹
不存在，按钮变为 **创建并使用**。核对拼写后点击它，程序只建立最后一级。按
`Enter` 本身从不创建文件夹，以免打错的路径变成新目录。

## 网络位置与大目录
可以输入 `\\服务器\共享` 形式的网络路径。读取超时的时候，先在资源管理器中打开
同一位置，确认已经登录、磁盘已经连接，再重试。一个文件夹只列出前 8192 项，更深
的位置可以直接输入路径。

选定之后，空白对话直接使用这个目录；对话中已有消息时，程序另开一段新对话。

**另请参阅**  入门 4.1“选择工作目录”；排错：启动、工作目录与对话。
]] },
      en = { "Choosing a workspace", [[
**File > Add workspace**, the plus beside the workspace tree in the navigation
pane and `/addfolder` all open the same picker, which works much like
Explorer.

- The left pane has three groups: **Drives** lists each drive with its label
  or type; **Places** holds the desktop, documents and the folder holding
  yaca; **Workspaces** lists the registered folders and their chat counts.
- The right pane lists the subfolders of the current location. Click one to
  choose it as the destination and double-click to open it; clicking an empty
  area returns the destination to the current folder. The status line at the
  bottom always shows the destination.
- **Back**, **Forward** and **Up** move through the locations you visited. You
  can also paste a full path into the address bar and press `Enter` to use it
  at once; surrounding quotation marks and a bare drive letter are accepted.

The button at the bottom right follows the destination: **Add and use** for a
folder not yet registered, **Use this folder** for a registered one and
**Create and use** for one that does not exist.

## Creating a folder
Enter the full path of the new folder in the address bar and press `Enter`.
Once yaca confirms that the parent exists, it reports the folder as missing
and the button becomes **Create and use**. Check the spelling and click it;
only the last level is created. `Enter` alone never creates a folder, so a
mistyped path does not become a new directory.

## Network locations and large folders
Network paths such as `\\server\share` are accepted. If reading times out,
open the same location in Explorer to make sure you are signed in and the
drive is connected, then try again. Only the first 8192 items of a folder are
listed; enter a deeper path directly.

After the choice, a blank chat uses the folder at once; a chat that already
has messages is kept, and yaca opens a new chat.

**See also**  Basics, section 4.1, "Choose a workspace"; Troubleshooting:
startup, workspaces and conversations.
]] } },

    { id = "control",
      zh = { "让模型操作 yaca", [[
yaca 内置工具 `yaca` 让模型查询和操作 yaca 本身，例如报告当前对话的模式和模型、
切换标签、打开导引的某一章。**设置 > 常规** 的 **Yaca 内置工具** 决定它对所有
对话开放到什么程度：

- **关闭**：不向模型提供这个工具。
- **只读**：只能查询。
- **控制**：可以查询，也可以操作界面。这是初始值。

每项动作还要服从发起对话的权限规则：查询类动作按 **读取** 规则处理，其余动作按
**写入** 规则处理。因此在 **Readonly** 下只能查询；在 **Std** 下，界面操作先由
模型自主判断。

## 动作一览
<<actions>>

## 两项单独的许可
- **允许模型切换权限模式（S、R、Y、U）** 与访问级别在同一栏，初始不选，只在
  **控制** 级别下可用。选中后，模型可以按你的要求切换发起对话的权限模式，从下一
  次请求起生效；切换到 Yolo 时，仍按 **切换到 Yolo 时确认** 的设置请你确认。
- **允许模型配置和启动 SSH 服务器** 位于 **临时 SSH 服务器** 页的 **模型** 一栏，
  初始选中。启动服务器还要求 **命令和 Lua** 规则未被禁止。

## 不能做的事
这个工具不能批准待确认的操作，不能读取密钥、配置文件或其他对话，也不能修改权限
规则和访问级别。`set` 只接受常规、外观和输入类的选项，例如正文字号、深浅色和
提示词风格。模型完成操作后，应调用 `view` 或相应的列表核对结果。

**另请参阅**  入门 5.4“让模型操作 yaca”；临时 SSH 服务器。
]] },
      en = { "Letting the model operate yaca", [[
The built-in `yaca` tool lets the model inspect and operate yaca itself, for
example to report the mode and model of the current chat, switch tabs or open
a chapter of this guide. **Yaca tool access** under **Settings > General**
sets how far it is open to all chats:

- **Off**: the tool is not offered to the model.
- **Read only**: queries only.
- **Control**: queries and interface actions. This is the initial value.

Each action is also subject to the permission rules of the requesting chat:
queries follow the **Read** rule and all other actions the **Write** rule. In
**Readonly** the model can therefore only query; in **Std** interface actions
first go to model review.

## Actions
<<actions>>

## Two separate permissions
- **Allow the model to switch permission modes (S, R, Y, U)** sits with the
  access levels, is clear initially and is available only at the **Control**
  level. When selected, the model can switch the permission mode of the
  requesting chat at your request, effective from the next request; switching
  to Yolo still asks for confirmation according to **Confirm before switching
  to Yolo**.
- **Allow model control of the SSH server** is in the
  **Model** group of the **Temporary SSH server** page and is selected
  initially. Starting the server also requires that the **Shell and Lua**
  rule is not blocked.

## What the tool cannot do
The tool cannot approve pending operations, read keys, the configuration file
or other chats, or change permission rules and access levels. `set` accepts
only general, appearance and input options, such as text size, light or dark
appearance and prompt style. After an action, the model should call `view` or
the relevant list to verify the result.

**See also**  Basics, section 5.4, "Letting the model operate yaca";
Temporary SSH server.
]] } },

    { id = "sshd",
      zh = { "临时 SSH 服务器", [[
临时 SSH 服务器让另一台电脑通过网络登录这台电脑，在命令提示符中工作。它适合在
局域网内远程协助：你在自己的电脑上，连接现场那台运行 yaca 的机器。服务器只在
你点击 **启动** 后运行，退出 yaca 时随之停止。

## 启动服务器
1. 选择 **工具 > 临时 SSH 服务器**，或者打开 **设置 > 远程连接**，切换到 **临时
   SSH 服务器** 标签。
2. 核对 **端口**（初始为 2222）和 **用户名**（初始为当前 Windows 账户名）。
3. 点击 **生成** 得到 12 位随机密码，或自行填写。密码留空时，启动时自动生成。
4. 点击 **启动**。指示灯显示“正在监听端口 2222”，有人登录后显示会话数。
5. 把 **本机地址** 中的一个地址，连同端口、用户名、密码和 **主机指纹**，告知要
   连接的人。

端口和用户名在启动时保存；密码不保存，只保留到程序退出。服务器运行期间这几项
不能修改，需要更改时先 **停止**。

## 从另一台电脑连接
可以使用 OpenSSH 或 PuTTY。较新的 Windows 10 和 Windows 11 自带 `ssh` 命令：

~~~bat
ssh -p 2222 Administrator@192.168.1.20
~~~

首次连接时，核对客户端显示的指纹与 **主机指纹** 一致。主机密钥在第一次启动时
生成，保存为数据文件夹中的 `sshd_host_key`，此后指纹保持不变。

登录后得到一个 `cmd.exe` 命令提示符，也可以在 `ssh` 命令末尾直接附上一条命令。
同时最多两个会话。服务器只接受密码登录，每次连接可试三次，空闲 10 分钟后断开，
不提供文件传输和端口转发。**当前连接** 列出来源地址、端口和登录状态。
选中一行后点击 **断开选中**，或点击 **全部断开**。确认后停止所列客户端的
连接和命令，服务器继续监听。

**设置 > 提示音 > 程序** 可分别设置 SSH 客户端提示音。两声短音后，上扬表示接入，
两声低音表示拒绝，下滑表示断开。接入只表示收到了客户端标识。
启停使用提示信息音，故障使用警告音。

## 检查能否连通
- **检查可用性** 从本机连接服务器，确认它在应答。本机能连通而其他电脑连不上时，
  问题通常在防火墙或网络。
- **Windows 防火墙** 一行显示名为“yaca SSH”的入站规则是否已为当前端口放行。
  **放行** 和 **移除规则** 需要管理员权限，Windows 会请求确认。

## 让模型管理服务器
**模型** 一栏的 **允许模型配置和启动 SSH 服务器** 初始选中。选中时，模型可以通过
yaca 内置工具查看状态、检查可用性、修改端口和用户名、启动或停止服务器；启动还
要求发起对话的 **命令和 Lua** 规则未被禁止。模型启动服务器时生成的密码会出现
在对话中，并随对话文件保存。

> **警告**  知道密码的人可以通过网络，以运行 yaca 的 Windows 账户身份执行任何
> 命令；yaca 以管理员身份运行时，SSH 会话同样具有管理员权限。只在需要时启动，
> 用完立即停止，不要在不受信任的网络上开放端口。

**另请参阅**  让模型操作 yaca；入门 6.4“远程连接”。
]] },
      en = { "Temporary SSH server", [[
The temporary SSH server lets another computer sign in to this one over the
network and work at a command prompt. It suits remote assistance on a local
network: you stay at your own computer and connect to the machine on site
that runs yaca. The server runs only after you click **Start** and stops when
yaca exits.

## Starting the server
1. Choose **Tools > Temporary SSH server**, or open **Settings > Remote
   connections** and switch to the **Temporary SSH server** tab.
2. Check the **Port** (initially 2222) and the **User name** (initially the
   current Windows account name).
3. Click **Generate** for a random 12-character password, or enter your own.
   If the password is left empty, one is generated at start.
4. Click **Start**. The indicator shows "Listening on port 2222" and, once
   someone signs in, the number of sessions.
5. Give the person connecting one of the **Addresses**, together with the
   port, user name, password and **Host fingerprint**.

Port and user name are saved when the server starts; the password is not
saved and is kept only until yaca exits. These fields cannot be changed while
the server runs; **Stop** it first.

## Connecting from another computer
Use OpenSSH or PuTTY. Recent releases of Windows 10 and Windows 11 include the
`ssh` command:

~~~bat
ssh -p 2222 Administrator@192.168.1.20
~~~

On the first connection, check that the fingerprint shown by the client
matches the **Host fingerprint**. The host key is created on the first start
and stored as `sshd_host_key` in the data folder, so the fingerprint stays the
same afterwards.

A signed-in user gets a `cmd.exe` command prompt, or can append a single
command to the `ssh` command line. At most two sessions run at a time. The
server accepts password sign-in only, allows three attempts per connection,
disconnects after 10 idle minutes and offers no file transfer or port
forwarding. **Current connections** lists addresses, ports and sign-in states.
Select a row and click **Disconnect** or click **Disconnect all**. Confirming
ends the listed connections and their commands. The server keeps listening.

**Settings > Sounds > Application** has separate SSH cues. After two short
pulses, a rising tone signals a connection, two low notes a refusal and a
falling tone a disconnection. A connection means the client identified itself.
Start and stop use the information tone. Faults use the warning tone.

## Checking that it can be reached
- **Check availability** connects to the server from this computer to confirm
  that it answers. If this computer can connect but others cannot, the cause
  is usually the firewall or the network.
- The **Windows Firewall** line shows whether the inbound rule named "yaca
  SSH" allows the current port. **Allow** and **Remove rule** need
  administrator rights, and Windows asks for confirmation.

## Letting the model manage the server
**Allow model control of the SSH server**, in the **Model**
group, is selected initially. While it is selected, the model can use the
yaca tool to read the state, check availability, change the port and user
name, and start or stop the server; starting also requires that the
**Shell and Lua** rule of the requesting chat is not blocked. A password
generated when the model starts the server appears in the conversation and is
saved with the conversation file.

> **Warning**  Anyone who knows the password can run any command over the
> network as the Windows account running yaca; when yaca runs as
> administrator, SSH sessions have administrator rights too. Start the server
> only when needed, stop it as soon as you are done, and never open the port
> on an untrusted network.

**See also**  Letting the model operate yaca; Basics, section 6.4, "Remote
connections".
]] } },
}

return M
