--[[
Author: WaterRun
Date: 2026-12-16
File: reference_book.lua
Description: Bilingual text of the guide's reference topics: the preset model list, the model tools and their permission rules, config.ini and the command-line options. Also holds the short purpose of each model tool that the handbook places in the tool table.
]]

local M = {}

-- Short purpose of each model tool, keyed by the tool name in tools.ORDER. Kept brief for a table cell.
M.tools = {
    delegate = { "将独立任务交给子代理，汇总答复", "Runs independent subtasks and collects their answers" },
    list = { "列出名称、大小和修改时间，最多 3 层", "Names, sizes and dates, up to 3 levels" },
    read = { "按行读取文本，默认每次 400 行", "Reads text by line, 400 lines by default" },
    search = { "按内容或文件名查找", "Finds text in files, or file names" },
    write = { "新建或整体替换文本文件", "Creates or replaces a text file" },
    edit = { "精确替换文件中的一段文字", "Replaces an exact passage in a file" },
    rename = { "移动或改名，目标已存在时失败", "Moves or renames; fails if the target exists" },
    delete = { "删除文件或空文件夹", "Deletes a file or an empty folder" },
    pwsh = { "运行 PowerShell 7 命令", "Runs PowerShell 7 commands" },
    powershell = { "运行 Windows PowerShell 命令", "Runs Windows PowerShell commands" },
    exec = { "通过 cmd.exe 运行命令", "Runs commands through cmd.exe" },
    lua = { "在内置 Lua 中运行脚本", "Runs a script in the built-in Lua" },
    ssh = { "在已配置的主机上运行一条命令", "Runs one command on a configured host" },
    rdp = { "打开远程桌面或请求一张经你确认的截图", "Open a saved desktop or ask to share one approved image" },
    yaca = { "查询或操作 yaca 本身", "Inspects or operates yaca itself" },
}

-- Each record holds a topic id and, per language, the title and the Markdown body.
M.topics = {
    { id = "presets",
      zh = { "预设模型清单", [[
选择 **设置 > 模型连接**，点击 **新增**，即可看到下列服务。预设已经包含协议和
接口地址，选定服务后，只需选择型号、填入密钥。型号列表可以用 **筛选型号** 缩小；
列表中没有的型号，选择 **其他模型…** 手动填写。可用型号、额度和图片支持以服务商
和账号为准。

<<presets>>

## 各服务的说明
- **Claude** 是唯一使用 Anthropic Messages 协议的预设，其余服务使用 OpenAI Chat
  Completions。**最大输出** 为 0 时，Messages 协议按 8192 处理。型号名称中的版本
  号用连字符书写，例如 `claude-opus-5-5`。
- **Gemini** 使用 Google 提供的 OpenAI 兼容接口。
- **MiniMax**、**GLM** 和 **Kimi** 可在 **服务地区** 中选择中国内地或国际接口，
  两处的密钥互不通用。
- **Kimi** 的 `kimi-for-coding`（Kimi K2.8 Preview）使用 Kimi Code 的密钥和单独
  的接口。
- **Qwen** 和 **阿里云百炼** 可用北京的原有地址，也可以在 **服务地区** 中选择地域，
  再填写控制台提供的 **业务空间 ID**。百炼列出多家厂商在百炼上提供的型号。
- **Poe** 的型号列表依据 Poe 公开的模型目录，共 <<poe_count>> 个。标有 **需测试**
  的型号，目录注明支持工具，但没有列出兼容接口，使用前请先测试连接和工具调用。
- **自定义** 适用于任何兼容上述两种协议的服务，包括本机或局域网中运行的模型。
  服务无需密钥时，密钥可以留空。

## 接口地址
需要在代理或防火墙中放行时，可以参考下列地址。

<<endpoints>>

**另请参阅**  密钥的保存与解锁；入门第 3 章“连接模型”。
]] },
      en = { "Preset models", [[
Choose **Settings > Model connections** and click **Add** to see the services
below. A preset already holds the protocol and endpoint, so after choosing a
service you only select a model and enter the key. **Filter models** narrows
the model list; for a model that is not listed, choose **Other model…** and
type its name. Available models, quotas and picture support depend on the
provider and the account.

<<presets>>

## Notes on the services
- **Claude** is the only preset that uses the Anthropic Messages protocol; the
  other services use OpenAI Chat Completions. With **Max output** set to 0,
  the Messages protocol uses 8192. Version numbers in its model names are
  written with hyphens, for example `claude-opus-5-5`.
- **Gemini** uses the OpenAI-compatible endpoint provided by Google.
- **MiniMax**, **GLM** and **Kimi** offer a China mainland and an
  international endpoint under **Service region**; keys do not carry over
  between the two.
- `kimi-for-coding` (Kimi K2.8 Preview) under **Kimi** uses a Kimi Code key
  and its own endpoint.
- **Qwen** and **Alibaba Cloud Bailian** can use the original Beijing address,
  or a region chosen under **Service region** together with the **Workspace
  ID** from the console. Bailian lists models that several vendors offer
  through Bailian.
- The **Poe** model list follows the public Poe model directory and holds
  <<poe_count>> models. A model marked **Check access** is listed with tool
  support but without a compatible endpoint; test the connection and tool
  calls before relying on it.
- **Custom** covers any service compatible with either protocol, including
  models running on this computer or the local network. If the service needs
  no key, leave the key empty.

## Endpoints
The following addresses may help when a proxy or firewall must allow them.

<<endpoints>>

**See also**  Storing and unlocking keys; Basics, chapter 3, "Connecting a
model".
]] } },

    { id = "tools",
      zh = { "模型工具与权限规则", [[
模型只能通过下列工具接触这台电脑。每种工具归入一项权限规则，**User** 模式按这些
规则逐项设置；其他模式的规则见入门 5.1。

<<tools>>

直接操作文件的工具（`list` 至 `delete`）若涉及工作目录以外的路径，或路径经过
链接，还要同时满足 **工作目录外** 规则，取两者中较严的一项。

- 规则为 **禁止** 的工具不会提供给模型。PowerShell 工具只在本机找到相应程序时
  提供，并按 **设置 > 命令解释器** 的顺序排列；`ssh` 和 `rdp` 只在配置了相应的
  远程连接时提供；`lua` 可以在 **设置 > Lua** 中单独关闭。
- 文件工具不能读写 yaca 自己的数据文件夹。模型需要了解设置时，应当使用 `yaca`
  工具。
- 命令、PowerShell 和 Lua 不受工作目录限制，能够访问当前 Windows 账户能访问的
  任何位置。

**另请参阅**  让模型操作 yaca；入门第 6 章“文件与命令”。
]] },
      en = { "Model tools and permission rules", [[
The model can reach this computer only through the tools below. Each tool
belongs to one permission rule, and **User** mode sets these rules one by one;
the rules of the other modes are given in Basics, section 5.1.

<<tools>>

When a direct file tool (`list` through `delete`) touches a path outside the
workspace, or a path through a link, the **Outside folder** rule applies as
well, and the stricter of the two decides.

- A tool whose rule is **Blocked** is not offered to the model. The
  PowerShell tools are offered only when the program is found on this
  computer, in the order set under **Settings > Command shells**; `ssh` and
  `rdp` only when a matching remote connection is configured; `lua` can be
  turned off separately under **Settings > Lua**.
- The file tools cannot read or write the data folder of yaca. For settings,
  the model should use the `yaca` tool.
- Commands, PowerShell and Lua are not confined to the workspace and can reach
  any location the current Windows account can reach.

**See also**  Letting the model operate yaca; Basics, chapter 6, "Files and
commands".
]] } },

    { id = "ini",
      zh = { "config.ini 参考", [[
`config.ini` 位于数据文件夹中，是按节保存全部设置的 UTF-8 文本文件。日常调整请
使用设置页；准备多份 U 盘副本或核对某项取值时，再直接查看文件。

## 各节内容
- `[Interface]`：语言、外观、字号、托盘、导航栏、最近对话条数、标记次序和导引的滚动自动换页。
- `[Input]`：发送顺序、Enter 反转和命令符。
- `[Agent]`：新对话默认模式、模式排序、提示词风格、Yaca 内置工具、命令解释器
  顺序、自主判断时限、步数上限和上次的工作目录。
- `[Prompt]`：常设规则的开关。
- `[Permission.User]`：User 模式的五项规则和附加提示词。
- `[Subagents]` 保存子代理开关、并发上限、积极性和权限。默认关闭。
  设置 `Enabled=1` 并重启后启用。积极性从 0 到 4，0 表示仅手动派遣，2 为默认值。
- `[Connection.1]` 起依次保存各模型连接，每项包含自己的代理和超时。
- `[Remote.1]` 起依次保存各远程连接。两组均从 1 连续编号。
- `[SSHServer]`：临时 SSH 服务器的端口、用户名和模型控制开关。
- `[Lua]`：Lua 工具、扩展库和运行限制。
- `[Backup]`、`[Log]`：对话备份和运行日志。
- `[Sound]`：提示音。
- `[Workspaces]`：最近使用的工作目录。
- `[Updates]`：启动时检查更新。

`[Agent]` 节的 `MaxSteps` 只能在文件中修改，它限制一轮任务向模型请求的次数，
初始为 80，可设 1 至 1000。

## 编辑文件
**设置 > 打开配置文件** 用记事本打开它。此后半小时内，程序每两秒检查一次文件；
保存的内容通过检查（语法、`[Yaca]` 节的 `Format=3` 和主要数值的范围）即载入，
打开的设置页随之关闭。不合格时程序说明原因，原有设置保持不变。超过半小时再编辑，
或改用其他编辑器时，请先退出 yaca，以免运行中的程序保存设置时覆盖你的修改。

无法识别的项目原样保留，超出范围的数值按初始值处理。明文密钥写在 `ApiKey`，
加密的密钥写在 `ProtectedKey`，密码提示写在 `KeyHint`；不要把加密记录粘贴进
`ApiKey`。

> **注意**  文件中可能有明文密钥、代理地址和工作目录的路径。发给他人之前，请
> 删去这些项目。

**另请参阅**  设置页一览；排错：启动、工作目录与对话。
]] },
      en = { "config.ini reference", [[
`config.ini`, in the data folder, is a UTF-8 text file that holds every
setting in sections. Use the settings pages for everyday changes; read the
file directly when preparing several USB copies or checking a value.

## Sections
- `[Interface]`: language, appearance, text size, notification area,
  navigation pane, number of recent chats, order of marked chats and
  scrolling across pages in the guide.
- `[Input]`: send order, Enter reversal and command prefix.
- `[Agent]`: default mode for new chats, mode order, prompt style, Yaca tool
  access, shell order, review timeout, step limit and last workspace.
- `[Prompt]`: the standing rules that are on or off.
- `[Permission.User]`: the five User mode rules and the additional
  instructions.
- `[Subagents]` holds the switch, limit, initiative and permissions.
  Subagents are off by default. Set `Enabled=1` and restart to enable them.
  Initiative ranges from 0 (manual dispatch only) to 4. The default is 2.
- `[Connection.1]` starts the list of models, each with its own proxy
  and timeout.
- `[Remote.1]` starts the list of remote connections. Number both
  lists consecutively from 1.
- `[SSHServer]`: port, user name and model control of the temporary SSH
  server.
- `[Lua]`: the Lua tool, extension libraries and run limits.
- `[Backup]`, `[Log]`: conversation backups and the activity log.
- `[Sound]`: notification sounds.
- `[Workspaces]`: recently used workspaces.
- `[Updates]`: the update check at startup.

`MaxSteps` in `[Agent]` can be changed only in the file. It limits the number
of model requests in one turn; the initial value is 80, and the range is 1 to
1000.

## Editing the file
**Settings > Open configuration file** opens it in Notepad. For the next
half hour yaca checks the file every two seconds; saved contents that pass the
check (syntax, `Format=3` in the `[Yaca]` section and the ranges of the main
numbers) are taken over, and an open settings page closes. If the check fails,
yaca says why and keeps the current settings. To edit later or in another
editor, exit yaca first, so the running program does not write over the change
when it saves settings.

Unknown entries are kept as they are, and out-of-range numbers fall back to
their initial values. A plain-text key is stored in `ApiKey`, an encrypted key
in `ProtectedKey` and a password hint in `KeyHint`; never paste an encrypted
record into `ApiKey`.

> **Caution**  The file may contain plain-text keys, proxy addresses and
> workspace paths. Remove them before sending the file to anyone.

**See also**  Settings at a glance; Troubleshooting: startup, workspaces and
conversations.
]] } },

    { id = "cli",
      zh = { "命令行参数", [[
`yaca.exe` 可以带下列参数启动。在命令提示符中运行时，文字输出可以重定向到文件，
例如 `yaca.exe --status --json > status.txt`。

| 参数 | 作用 |
| --- | --- |
| `文件夹路径` | 以该文件夹为工作目录启动 |
| `文件.md` | 以排版视图打开 Markdown 文档 |
| `压缩包` | 在解压缩工具中打开 ZIP、RAR、TAR、CAB 等压缩包 |
| `其他文件` | 以只读方式查看代码或文本，例如日志 |
| `--data 文件夹` | 本次运行使用指定的数据文件夹 |
| `--version` | 输出版本号 |
| `--help` | 输出用法和可以打开的页面名 |
| `--status [--json]` | 输出配置摘要 |
| `--commands [筛选]` | 输出本地命令清单 |
| `--page 名称` | 在新窗口中打开指定页面 |

**Yaca 内置工具** 为 **关闭** 时，`--status` 和 `--commands` 不输出内容；`--page`
要求它为 **控制**。把文件夹或文件拖到 `yaca.exe` 上，效果与给出路径相同。

**另请参阅**  数据位置与恢复出厂设置；入门 5.4“让模型操作 yaca”。
]] },
      en = { "Command-line options", [[
`yaca.exe` accepts the following arguments. When it runs from a command
prompt, text output can be redirected to a file, for example
`yaca.exe --status --json > status.txt`.

| Argument | Effect |
| --- | --- |
| `folder` | Starts with that folder as the workspace |
| `file.md` | Opens the Markdown document formatted |
| `archive` | Opens a ZIP, RAR, TAR, CAB or similar archive in the archive tool |
| `other file` | Opens code or text, such as a log, in a read-only tab |
| `--data folder` | Uses the given data folder for this run |
| `--version` | Prints the version |
| `--help` | Prints the usage and the page names that can be opened |
| `--status [--json]` | Prints a summary of the configuration |
| `--commands [filter]` | Prints the local commands |
| `--page name` | Opens the named page in a new window |

`--status` and `--commands` print nothing while **Yaca tool access** is
**Off**, and `--page` requires **Control**. Dragging a folder or a file onto
`yaca.exe` has the same effect as giving its path.

**See also**  Data location and factory reset; Basics, section 5.4, "Letting
the model operate yaca".
]] } },
}

return M
