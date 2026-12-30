--[[
Author: WaterRun
Date: 2026-12-29
File: advanced.lua
Description: Bilingual text of the guide topics about working with yaca: a routine for on-site work, older Windows releases, the course of a task, long conversations and their files, and copying from replies. The handbook module numbers and assembles the topics.
]]

local M = {}

-- Each record holds a topic id and, per language, the title and the Markdown body.
-- Placeholders such as <<rules>> are filled by the handbook from the live registries.
M.topics = {
    { id = "routine",
      zh = { "现场排障的工作顺序", [[
到现场检查一台陌生的电脑时，可以按下面的顺序使用 yaca。每一步都会留在
对话里，事后可以复查，也便于交给同事接手。

1. **划定范围。** 新建对话，把问题所在的文件夹设为工作目录，例如某项服务的
   日志目录。点击输入框下方的 **R** 切换到 **Readonly**，只允许在工作目录内
   列出、读取和搜索。
2. **先取证据。** 请 yaca 读取日志、列出目录或统计错误次数，并引用文件名和
   行号。在没有 PowerShell 的旧系统上，计数和比对交给内置 Lua。
3. **分开事实与推测。** 要求它把观察到的现象和可能的原因分别列出，并说明还缺
   哪些信息。只想弄清一个细节时用随问，主任务不受影响。
4. **准备修改。** 确定要改的对象之后再放宽权限：切换到 **Std**，或在 **User**
   模式中只放开需要的那一项。常设规则 **修改配置前先备份** 默认开启，模型会在
   原文件旁留一份 `.bak` 副本。
5. **核对结果。** 修改后要求重新读取文件或重新运行检查，不以“已完成”之类的
   答复为准。确认无误后切回 **Readonly**。
6. **留下记录。** 用 `/rename` 给对话起一个能辨认的标题，按 `Ctrl+D` 标记。
   需要交接时，请 yaca 写一段摘要：已核实的事实、做过的改动及恢复办法、尚未
   解决的问题。

> **注意**  命令和 Lua 以当前 Windows 账户的权限运行，可以访问工作目录以外的
> 位置。在服务器或客户的电脑上，请逐项核对待确认的操作，再选择 **允许**。

**另请参阅**  在旧版 Windows 上工作；模型工具与权限规则。
]] },
      en = { "A routine for on-site work", [[
When you examine an unfamiliar computer on site, the following routine keeps
the work orderly. Every step stays in the conversation, where it can be
reviewed later or handed over to a colleague.

1. **Set the scope.** Start a new chat in the folder where the problem lies,
   such as the log folder of a service. Click **R** below the editor to
   select **Readonly**, which allows listing, reading and searching inside
   the workspace only.
2. **Gather evidence first.** Ask yaca to read logs, list folders or count
   errors, quoting file names and line numbers. On older systems without
   PowerShell, leave counting and comparison to the built-in Lua.
3. **Separate facts from theories.** Ask for the observations and the
   possible causes in separate lists, together with the information still
   missing. Use a side question for a single detail; the main task continues.
4. **Prepare the change.** Widen the permissions only once the target is
   known: select **Std**, or allow just the required action in **User** mode.
   The standing rule **Back up before editing configuration** is on by
   default, so the model leaves a `.bak` copy beside the original file.
5. **Verify the result.** After a change, ask for a fresh reading or a repeat
   of the check rather than relying on a reply that says the work is done.
   Return to **Readonly** afterwards.
6. **Keep a record.** Give the chat a recognizable title with `/rename` and
   mark it with `Ctrl+D`. For a handover, ask yaca for a summary of the
   verified facts, the changes made and how to undo them, and open questions.

> **Caution**  Commands and Lua run with the rights of the current Windows
> account and can reach locations outside the workspace. On a server or a
> customer's computer, choose **Allow** only after checking each pending
> operation.

**See also**  Working on older Windows; Model tools and permission rules.
]] } },

    { id = "legacy",
      zh = { "在旧版 Windows 上工作", [[
yaca 的兼容设计目标为 Windows 2000 至 Windows 11。较旧系统的实机验证使用
Windows Server 2008 SP2。Windows 2000 尚未完成实机验证。HTTPS 所需的 TLS 实现
和根证书已经内置，旧系统无需另装组件。内置列表中没有的颁发机构，只要 Windows
信任，证书同样有效。其他差别由程序写进提示词提醒模型，
**设置 > 提示词** 的 **本机环境提示** 显示这台电脑适用的内容。以下几点也需要
你留意。

## 没有 PowerShell 时
Windows XP 和 Windows Server 2003 通常没有 PowerShell，Windows 7 自带的是 2.0
版，许多新命令和参数都不能用。yaca 只向模型提供本机找得到的命令解释器，
**设置 > 命令解释器** 显示各自的状态。只有 `cmd.exe` 时，程序建议模型把解析、
计数、编码转换和日期计算交给内置 Lua，而不是拼接冗长的批处理命令。

## 文字编码
没有字节顺序标记的文本通常使用本机的 ANSI 代码页：简体中文系统为 GBK，繁体
中文系统为 Big5。程序会把代码页告诉模型。读取旧日志出现乱码时，在要求中注明
编码，例如“按 GBK 读取 backup.log”。“查看代码/文本”状态栏显示识别出的编码，可以
用来核对。

## 64 位 Windows 上的文件和注册表视图
yaca 是 32 位程序。在 64 位 Windows 上，它的文件工具访问
`C:\Windows\System32` 时，多数文件会被转到 `C:\Windows\SysWOW64`；要读取原位置的
文件，把路径写成 `C:\Windows\Sysnative`。命令由 64 位的命令解释器运行，看到的是
原来的 `System32` 和注册表，`bcdedit`、`pnputil` 等只有 64 位版本的工具也可以使用。
这适用于 Windows Vista 及以后的 64 位系统；64 位的 Windows XP 和 Windows Server
2003 仍以 32 位视图运行命令，注册表的 `HKLM\SOFTWARE` 会被转到
`HKLM\SOFTWARE\WOW6432Node`。

## 内存、磁盘与网络共享
物理内存不超过 1 GB 时，程序提示模型分页读取大文件、控制输出长度。旧硬盘、
U 盘和网络共享读取较慢，可以先让模型读一小段样本，确定方向后再扩大范围。

**另请参阅**  提示词、入门第 6 章“文件与命令”和第 6.4 节“查看代码/文本”。
]] },
      en = { "Working on older Windows", [[
yaca targets Windows 2000 through Windows 11. Legacy tests use Windows Server
2008 SP2. Windows 2000 itself has not been tested on hardware. The TLS
implementation and root certificates needed for HTTPS are built in, so older
systems need no extra components. A certificate from an authority missing in
that list is accepted when Windows trusts it. yaca tells the model about the
remaining differences in its prompt, and **About this computer** under
**Settings > Prompts** shows what applies to this computer. The following
points also deserve your attention.

## Without PowerShell
Windows XP and Windows Server 2003 usually have no PowerShell, and Windows 7
ships version 2.0, which lacks many newer commands and parameters. yaca offers
the model only the shells it finds on the computer; **Settings > Command
shells** shows their state. When only `cmd.exe` is present, yaca advises the
model to leave parsing, counting, encoding conversion and date arithmetic to
the built-in Lua instead of long batch commands.

## Text encodings
Text without a byte order mark usually uses the ANSI code page of the system:
GBK on Simplified Chinese Windows and Big5 on Traditional Chinese Windows.
yaca tells the model the code page. If an old log appears garbled, name the
encoding in your request, for example "read backup.log as GBK". The
**View code/text** status line shows the detected encoding.

## File and registry views on 64-bit Windows
yaca is a 32-bit program. On 64-bit Windows, most requests of its file tools
for `C:\Windows\System32` are redirected to `C:\Windows\SysWOW64`; name
`C:\Windows\Sysnative` to read the original location. Commands run in 64-bit
shells, which see the real `System32` and registry and can use tools that
exist only in 64-bit form, such as `bcdedit` and `pnputil`. This applies to
64-bit Windows Vista and later. On 64-bit Windows XP and Windows Server 2003,
commands still run in the 32-bit view, where the registry key `HKLM\SOFTWARE`
is redirected to `HKLM\SOFTWARE\WOW6432Node`.

## Memory, disks and network shares
With 1 GB of physical memory or less, yaca asks the model to read large files
in pages and keep its output short. Old disks, USB drives and network shares
are slow; ask the model to read a small sample first and widen the scope once
the direction is clear.

**See also**  Prompts, Basics chapter 6, "Files and commands", and section 6.4, "View code/text".
]] } },

    { id = "loop",
      zh = { "一次任务的经过", [[
从发出一条消息到答复完成，称为一轮任务。一轮任务通常包含模型与工具之间的多次
往返，这一循环称为 **Agent Loop**。

1. 程序把系统提示词、对话记录和本轮可用工具的说明交给所选模型。
2. 模型直接作答，或提出一项或几项操作，例如读取某个文件。
3. yaca 按当前权限模式检查每项操作：允许的立即执行；需要判断的另请模型审阅；
   需要确认的显示在输入框上方，等你决定；禁止的直接拒绝。
4. 操作结果连同原请求交回模型，模型据此继续检查，或写出答复。
5. 模型不再提出操作时，本轮结束。

答复中“准备读取某文件”之类的话只是计划。对话里出现相应的步骤和返回内容，才说明
操作确实执行过。操作失败时，模型会看到错误信息，通常能够自行修正参数再试。

## 内置的界限
- 一轮任务最多向模型请求 300 次，可在 `config.ini` 的 `[Agent] MaxSteps` 中改为
  1 至 1000。达到上限时任务停下，对话状态显示 **可继续**。
- 连接中断、服务暂时不可用（HTTP 408、429、500、502、503、504 或 529）或答复没有
  完整到达时，程序等待片刻后重新请求，已显示的半截答复会撤去。任务已有进展时
  最多重试七次，前后约一分半钟；若是完全连不上网络，或中转服务连不上模型
  （HTTP 502、503、504），则每 30 秒再试一次，最多约 30 分钟。从未用通过的连接
  次数较少，以便尽早发现地址填写错误。
  等待期间状态栏显示进度，也可以停止任务。操作只在答复完整到达后执行，所以重试
  不会重复执行操作。
- 连接可能没有断开却不再有数据。已经开始的答复 120 秒没有新内容，或平时很快就答的
  模型远远超过平时的时间，程序断开重新请求一次。有其他任务在用同一模型时，请求
  可能在排队，此时继续等待，状态栏会说明。
- 状态栏区分等待模型读取、思考、答复和准备操作，并显示已输出的令牌数。数字在增加，
  说明模型还在工作，只是较慢。
- 杀毒、索引或备份软件可能短暂占用对话文件。此时任务暂停，继续尝试保存约一分钟，
  保存后接着做。
- 答复达到输出上限时，模型自动接着写，连续最多三次，此后显示 **答复截断**。
- 任务进行期间，程序不让电脑自动睡眠，显示器仍可关闭。等待你审批时不作此限制。

停止和继续任务的方法见入门 7.1 和 7.2。

**另请参阅**  长对话与对话文件；入门第 5 章“权限与操作范围”。
]] },
      en = { "How a task runs", [[
A turn runs from the moment you send a message until the reply is complete.
It usually involves several exchanges between the model and the tools. This
cycle is called the **Agent Loop**.

1. yaca sends the system prompt, the conversation and descriptions of the
   tools available in this turn to the selected model.
2. The model answers, or proposes one or more operations, such as reading a
   file.
3. yaca checks each operation against the current permission mode. Allowed
   operations run at once; operations under review go to a separate model
   request; operations that need your decision wait above the editor; blocked
   operations are refused.
4. The results return to the model with the original request, and the model
   continues the investigation or writes its answer.
5. The turn ends when the model proposes no further operation.

A sentence such as "I will read the file" is only a plan. An operation has run
when its step and result appear in the conversation. When an operation fails,
the model sees the error and can usually correct its arguments and try again.

## Built-in limits
- A turn sends at most 300 requests to the model. Change this with
  `[Agent] MaxSteps` in `config.ini`, from 1 to 1000. At the limit the task
  stops and the chat shows **Paused**.
- When the connection breaks, the service is temporarily unavailable (HTTP
  408, 429, 500, 502, 503, 504 or 529) or a reply arrives incomplete, yaca
  waits and asks again, removing the partial reply from the screen. Once a
  task has made progress it tries up to seven more times over about a minute
  and a half. Without any network, or when a server in between cannot reach
  the model (HTTP 502, 503 or 504), it then tries every 30 seconds for about 30
  minutes at most. A connection that has never worked is tried fewer times, so
  that a wrong address shows soon. The status bar shows the wait, and you can
  stop the task. Operations run only after a complete reply, so a retry never
  repeats one.
- A connection may stay open and bring nothing any more. When a reply that has
  begun brings nothing for 120 seconds, or a model that usually answers soon
  takes far longer than usual, yaca disconnects and asks once more. While other
  tasks use the same model, the request may be queued. yaca then keeps waiting,
  and the status bar says so.
- The status bar tells reading, thinking, replying and preparing a step apart
  and shows the tokens written so far. While the number grows, the model is at
  work, only slowly.
- A virus scanner, an indexer or a backup may hold the conversation file for a
  moment. The task then pauses, tries to save for about a minute and goes on.
- When a reply reaches the output limit, the model continues by itself, up to
  three times in a row. After that the chat shows **Cut short**.
- While a task runs, yaca keeps the computer from falling asleep by itself;
  the display may still turn off. Waiting for your approval does not count.

Stopping and resuming a task are described in Basics, sections 7.1 and 7.2.

**See also**  Long conversations and conversation files; Basics, chapter 5,
"Permissions and approval".
]] } },

    { id = "context",
      zh = { "长对话与对话文件", [[
## 上下文与压缩
模型一次能处理的内容有限。每次请求除了对话本身，还包括系统提示词、工具说明和
近来的工具结果。会话上方的 **上下文** 显示上次请求占上下文长度的比例。

估计下一次请求将超过上下文长度的 75% 时，程序先把较早的消息概括为摘要，再继续
任务；也可以随时选择 **对话 > 压缩上下文**，或输入 `/compact`。摘要分为目标、
已完成的工作、当前状态和关键事实四部分，最近一次请求及其最新的工具结果原样
保留。原始消息仍完整地保存在对话文件中。

压缩可能需要几分钟。状态栏依次显示正在读取的令牌数、已写出的字数和本次压缩的
用时。可以随时停止，对话保持原样，下次发送时重新压缩。换用上下文窗口较小的
模型后，若对话已经放不下，选择模型时就会提示。

摘要难免省略细节。需要准确引用时，请模型重新读取原文件，并写明行号或时间。对话
很长、工作告一段落时，不妨新建对话，在第一条消息中说明下一步和要查的资料。

## 缓存
一次运行期间，系统提示词保持不变，服务端可以复用缓存，减少用量和首个输出的
等待时间。服务报告缓存数据时，消息 **信息** 中的 **缓存命中** 显示本次输入有
多少令牌来自缓存。提示词设置的改动要在重新启动后才生效，原因就在于此。

## 对话文件
每段对话保存为数据文件夹 `CONTEXT` 下的一个 XML 文件，按工作目录分层存放。文件
由以下几部分组成：

| 元素 | 内容 |
| --- | --- |
| `YacaContext` | 根元素，记录格式版本和保存代数 `generation` |
| `Header` | 名称、标题、编号 `Id`、时间和状态 |
| `Session` | 思考等级和累计用量 |
| `Facts` | 全部原始消息和工具往返 |
| `ModelView` | 压缩后交给模型的摘要和保留消息的序号 |

`Id` 是对话的固定编号，改名不会改变它。两个窗口先后保存同一段对话时，后保存的
一方若发现磁盘上的代数已经变化，会停止覆盖，以免丢失另一方的内容。单个文件
不能超过 32 MiB。超过 24 MiB 时会提醒，这时请新建对话。

> **注意**  对话文件含有消息、命令输出和文件内容。请勿在 yaca 打开对话时修改
> 文件；需要查看时，在对话列表的右键菜单中选择 **打开 XML**。

**另请参阅**  一次任务的经过；入门第 9 章“便携数据与项目说明”。
]] },
      en = { "Long conversations and conversation files", [[
## Context and compaction
A model can handle only a limited amount of text at once. Besides the
conversation, each request carries the system prompt, tool descriptions and
recent tool results. **Context** above the conversation shows the share of the
context window used by the last request.

When the next request is estimated to exceed 75% of the context window, yaca
first condenses earlier messages into a summary and then continues. You can
also choose **Chat > Compact context**, or enter `/compact`, at any time. The
summary has four parts: goal, work done, current state and key facts. The
latest request and its most recent tool results are kept as they are, and the
original messages remain in full in the conversation file.

A summary can take minutes. The status bar shows the tokens being read, the
characters written and the time taken. You can stop at any time. The
conversation then stays as it was, and the next message starts a new summary.
When you choose a model whose context window is too small for the
conversation, yaca tells you at once.

A summary may omit details. When accuracy matters, ask the model to read the
source again and give the line number or time. When a long conversation
reaches a natural break, consider starting a new chat and stating the next
step and the material to check in its first message.

## Caching
The system prompt stays the same throughout a run, so the service can reuse
its cache, which reduces usage and the wait for the first output. When the
service reports it, **Cache hits** in the **Info** of a message shows how many
input tokens came from the cache. This is also why changes to prompt settings
take effect only after a restart.

## Conversation files
Each conversation is saved as one XML file under `CONTEXT` in the data folder,
arranged by workspace. The file consists of the following parts:

| Element | Contents |
| --- | --- |
| `YacaContext` | Root element with the format version and the save `generation` |
| `Header` | Name, title, permanent `Id`, times and state |
| `Session` | Reasoning level and cumulative usage |
| `Facts` | Every original message and tool exchange |
| `ModelView` | Summary given to the model and numbers of retained messages |

The `Id` identifies a conversation permanently and does not change when it is
renamed. If two windows save the same conversation, the later one stops when
it finds a newer generation on disk, so neither loses the other's work. A file
cannot exceed 32 MiB. yaca tells you once it is beyond 24 MiB; start a new
chat then.

> **Caution**  Conversation files contain messages, command output and file
> contents. Do not edit a file while its conversation is open in yaca. To
> inspect it, choose **Open XML** from the context menu of the chat list.

**See also**  How a task runs; Basics, chapter 9, "Portable data and project
instructions".
]] } },

    { id = "copying",
      zh = { "复制答复", [[
对话中的文字可以按不同的范围复制。复制的内容一律使用 Windows 的换行方式，可以
直接粘贴到记事本。

- **一段代码**：指针停在代码块上，点击出现的 **复制代码**。得到代码原文，不含
  语言标记。
- **一条消息**：指向消息，点击时间后面的 **复制**。得到这条消息的 Markdown 原文，
  不含操作记录和思考过程。
- **上次答复**：选择 **对话 > 复制上次答复**，或按 `Ctrl+Shift+C`。得到最近一次
  答复的 Markdown 原文。
- **部分文字**：选中后按 `Ctrl+C`，得到显示出来的文字。
- **整篇答复的原文**：选择 **对话 > 查看上次答复**，在查看器中点击 **复制原文**。

复制成功时，状态栏给出提示，并播放 **已复制** 提示音。剪贴板被其他程序占用时，
稍等片刻再试。

代码块按开头的语言标记着色，例如 `bat`、`ps1`、`lua`、`ini` 和 `json`。请模型
给出命令时，可以要求它为每段代码标明语言，便于阅读和复制。

**另请参阅**  入门 7.3 至 7.5。
]] },
      en = { "Copying replies", [[
Text in a conversation can be copied at several levels. Copied text always
uses Windows line endings and can be pasted directly into Notepad.

- **A code block**: rest the pointer on the block and click **Copy code** when
  it appears. You get the code as written, without the language tag.
- **A message**: point to the message and click **Copy** after its time. You
  get the Markdown source of that message, without steps or reasoning.
- **The last reply**: choose **Chat > Copy last reply**, or press
  `Ctrl+Shift+C`. You get the Markdown source of the latest reply.
- **Part of the text**: select it and press `Ctrl+C` to copy the text as
  displayed.
- **The source of a whole reply**: choose **Chat > View last reply** and click
  **Copy source** in the viewer.

The status bar confirms a successful copy and the **Copied** sound plays. If
another program is holding the clipboard, wait a moment and try again.

Code blocks are colored according to their language tag, such as `bat`,
`ps1`, `lua`, `ini` or `json`. When asking for commands, you can ask the
model to label each block with its language for easier reading and copying.

**See also**  Basics, sections 7.3 to 7.5.
]] } },
}

return M
