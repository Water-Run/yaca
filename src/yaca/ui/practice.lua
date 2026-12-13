--[[
Author: WaterRun
Date: 2026-12-13
File: practice.lua
Description: Bilingual guided exercises for the offline handbook. All examples use disposable files or name a manual check before a change.
]]

local M = {}

local exercises = {
    { "第一封请求", "Your first request", [[
## 准备一份自己知道答案的资料

先在一个空目录中放置 `items.txt`。用代码编辑器输入下面三行，保存为 UTF-8。

~~~text
A-01  12
A-02   5
A-03  18
~~~

从工作树旁边的加号选择该目录。在输入框下方选择 **Readonly**，再问：

> 读取 items.txt，按第二列从大到小排列。写出原行号、编号和数量。只给出三行，不改动文件。

正确的第一项是原第 3 行，最后一项是原第 2 行。点开工具记录，核对读取路径。若连文件名都没有出现在记录中，先查模型能否调用工具。能回答一般问题并不能说明文件工具已经工作。

## 再问一次

接着输入“只核对 A-02 的数量”。如果你已在编辑器中把它改成 6，请明确要求重新读取。对话中以前读到的数值不会随文件自动改变。
]], [[
## Start with a known answer

In an empty folder use the code editor to create `items.txt`. Save these three lines as UTF-8.

~~~text
A-01  12
A-02   5
A-03  18
~~~

Choose this folder with the plus beside Workspaces. Select **Readonly** under the editor and ask:

> Read items.txt. Sort the entries by the second column, largest first. Give the original line number, part number and quantity for each entry. Do not change the file.

The first item should come from line 3, the last from line 2. Check the path in the tool record. If there is no record of a file operation, check the tool support of the selected model. An ordinary text answer proves only that the service responded.

## Repeat the check

Ask for the quantity of A-02 alone. Change it to 6 in the editor and explicitly request a fresh reading. Old observations in a conversation remain unchanged when a file is edited.
]] },
    { "从路径开始工作", "Starting from a path", [[
## 有现成的目录

在资源管理器中复制目录的完整路径。点击 **工作树** 旁的加号。地址栏内的原路径已经选中，直接粘贴即可。路径两端的引号可以保留。按 `Enter`，程序核实该目录可以读取后便可开始使用。

若要从另一块磁盘找目录，打开 **常用位置**。单击子目录选取它，双击可继续向下查找。点向上箭头回到上级目录。选定后核对地址栏，可避免同名目录造成的混淆。

## 目录尚未建立

例如已有 `D:\维修`，准备为本次检查单独建一层 `六月`。输入 `D:\维修\六月` 并确认。只有在程序报告目录不存在后，才会出现 **创建并使用**。先核对拼写，再点击这个按钮。不会替你逐层建立缺少的父目录。

## 对话已有记录时

程序另开对话，原来的消息仍在原目录名下。空白对话则可以沿用。若只想暂时查看另一处目录，使用工作树的菜单或另开标签。
]], [[
## Choosing an existing folder

Copy a full folder path in Explorer and click the plus beside Workspaces. The current address is selected so you can paste immediately. Surrounding quotation marks are accepted. Press `Enter`. yaca checks that it can read the folder before using it.

Choose **Locations** to begin on another drive. Click a child to select it or double-click to browse inside it. The up arrow returns to the parent. Check the address when several folders share a name.

## Creating the final folder

Suppose `D:\Service` exists and you need a separate folder for June. Enter `D:\Service\June`. If the folder is missing, the button changes to **Create and use**. Check the spelling before clicking. Missing parent folders are not created.

A blank chat can use the selected folder. If it already has messages, yaca starts another chat and keeps the old record under its original workspace.
]] },
    { "路径和图片的区别", "Paths and pictures", [[
## 选择合适的输入

| 目的 | 操作 | 模型收到的资料 |
| --- | --- | --- |
| 请模型检查文件 | 加号 → 插入文件路径 | 一段带引号的路径文字 |
| 解释错误对话框 | 加号 → 添加图片 | 选定的图片内容 |
| 比较两幅截图 | 依次粘贴两次 | 按缩略图顺序排列的两幅图 |

同一个 `warning.png` 可以作为路径引用，也可以作为图片发送。复制资源管理器中的文件再粘贴时，输入框出现路径。使用截图工具复制画面再粘贴时，输入框上方出现缩略图。

> 第一张是操作前，第二张是操作后。请只列出变化的文字和按钮，读不清的地方标成“无法辨认”。

先点开缩略图确认顺序。姓名、订单号、密钥和私人目录要先遮住。原图片可能还带有拍摄地点等附加资料。若只需解释一小块区域，可先截取该区域。删除缩略图不会删除磁盘文件。
]], [[
## Choose what the model needs

| Purpose | Action | Material sent |
| --- | --- | --- |
| Inspect a file | Plus → Insert file path | Quoted path text |
| Explain an error box | Plus → Attach image | Picture data |
| Compare screens | Paste two screenshots | Pictures in thumbnail order |

You can refer to `warning.png` by its path or send its pixels. Pasting a file copied in Explorer inserts its path. Pasting a screen capture creates a thumbnail above the editor.

> The first picture was taken before the change, the second afterwards. List changed labels and buttons. Identify any text you cannot read.

Open the thumbnails to check their order. Remove names, order numbers, credentials and private paths before sending. Pictures may contain location metadata. If the relevant area is small, capture just that part. Removing a thumbnail leaves the source file alone.
]] },
    { "找回昨天的工作", "Finding yesterday's work", [[
**最近及标记** 只有一份列表。标记的对话在上，次序由自己决定。其余对话按近来的使用次序排列。一个条目从下面移到上面后，不会再有第二份。取消标记也不会删除记录。

## 试一试

1. 打开两个不同目录，各发一条容易识别的消息。
2. 将指针移到第一条对话上，点击书签。只改变标记，不用先切换标签。
3. 再标记另一条。在书签区域拖动第二条，或使用 `Ctrl+↑`。
4. 收起列表，重新展开，检查次序。退出再启动也应保留。

同名时看第三行路径。工作树把中间没有分支的目录合并显示。`D:` 下只出现 `yaca`，并不表示它一定在盘符的正下方。把指针放在节点上查看完整路径。

如需查找较早的记录，按 `Ctrl+O`，输入标题、部分目录名或编号。只记得一句回答时，可以先按目录缩小范围，再在打开的对话中查找。
]], [[
The **Recent and marked** list shows marked chats first in your chosen order. Other chats follow by recency. A chat occurs only once. Removing a mark leaves the record in place.

## Try it

1. Start chats in two different folders and send a distinctive message in each.
2. Point to the first entry and click its bookmark. The selected tab need not change.
3. Mark the other entry too. Drag within the marked part or use `Ctrl+Up`.
4. Collapse and reopen the section. Check the order again after restarting.

Use the third line to distinguish identical titles. The compact tree can omit intermediate folders on a single branch. A label below `D:` need not be an immediate child of the drive. Point to the entry for its complete path.

Press `Ctrl+O` to search older records by title, part of a folder name or identifier. To find a sentence from an answer, narrow the choices by workspace and search inside the opened chat.
]] },
    { "如何读一条答复", "Reading a reply", [[
## 先看是谁说的

**你** 后面是发出的内容。**yaca** 后面是模型的答复。名称旁显示时间，当天只有时刻，更早的加日期。外观设置可将时间改为居右。精确到秒的时间在详情中。较早的文件若未记载发送时间，则不会据文件日期推算。

模型服务若另外提供思考文字，答复开始后这部分会收起。点击 **展开思考** 可以在原处重读。底下的正式回答不随开合改变。思考文字供本次查看，重新打开保存的记录时可能已不再提供。

## 复制一条，还是复制一段

移到已完成消息的名称行，点击右边的复制图标，取得这条消息的原文。只需其中几行时，在正文中选取后按 `Ctrl+C`。要核对来源，点信息图标，另一个窗口会列出目录、编号和可用的计时资料。

较长答复尚在生成时，可向上翻阅。下箭头表示已离开最新位置。读完后点它回到末尾。宽表格可用横向滚动条，也可以按住 `Shift` 转动滚轮。
]], [[
## Identify the speaker

**You** marks your request and **yaca** marks the reply. The time beside each name shows the clock today and adds the date for older messages. Appearance settings can align it to the right. Details give the time to the second. Older records without a message timestamp show no invented time.

Some providers stream a separate reasoning section. It folds when the answer begins. Click **Show reasoning** to expand it in place. This changes only the presentation. The extra text belongs to the current view and may be unavailable when you reopen the record.

## One message or a selection

Point at a completed speaker line. Its copy icon copies that message's original text. For an excerpt select the lines and press `Ctrl+C`. The information icon opens a separate window showing the workspace, identifier and available measurements.

Scroll up during a long reply to read earlier passages. The down arrow returns to the latest output. Use the horizontal scroll bar or `Shift` with the wheel for wide tables.
]] },
    { "答复慢在哪里", "Locating a delay", [[
状态栏上的数值分两类。输入、输出是这段对话积累的用量。TTFT 和每秒输出量说明最近一次模型请求的情况。一次工作可能先查目录，再读文件，最后才答复，因此两组数字的范围不同。

## 对照三个场面

| 现象 | 下一步 |
| --- | --- |
| 很久才见第一段文字，其后很快 | 用短问题另测一次，核对代理和服务负载 |
| 很快开始，之后逐字很慢 | 比较同一模型、相近长度的两次输出 |
| 速率不低，任务仍很久 | 看是否在等确认、运行命令或重试 |

同一模型的两次比较，要尽量使用相同的上下文和思考等级。一次性返回整份答案时，没有可靠的流式时间间隔。此时速率一栏显示横线。服务没有返回用量时，也不会用中文字数代替 token 数。

## 一次简短的试验

新建对话，要求“只回答 OK，不调用工具”。再用原来的长对话提出同一个要求。比较首段等待时间，并留意第二次请求携带的历史。
]], [[
The status bar has two scopes. Input and output are cumulative conversation totals. TTFT and output rate refer to the latest model request. Looking up a directory, reading a file and answering can require three separate requests.

| Symptom | Next check |
| --- | --- |
| Long wait, then rapid output | Try a short request. Check the proxy and service load. |
| Quick start, then slow output | Compare similar answers from the same model. |
| Good rate, long task | Look for approval waits, commands and retries. |

Keep context length and reasoning effort comparable. When the service returns one complete reply there may be no measurable streaming interval. A dash means there is insufficient evidence. Character counts do not replace the provider's token counts.

## A short experiment

Start a chat and ask for just OK without using tools. Repeat in a long conversation. Compare the first response times and note the history carried by the second request.
]] },
    { "工作中补充一句话", "Changing a task in progress", [[
正在统计四月份的日志时，忽然想到三件事。它们适合用不同的发送方式。

| 补充的话 | 选择 | 原因 |
| --- | --- | --- |
| 时间都按北京时间列出 | 引导 | 下次请求可以带上这条要求 |
| 刚才选错月份，改查五月 | 插入 | 当前方向需要立即纠正 |
| 四月做完后再查三月 | 排队 | 这是另一件可以随后办理的工作 |

输入框底边显示当前按键安排。若调整过发送顺序，以实际显示为准。模型还在执行工具时，补充要求不会使已经执行的操作失效。

若只想问“UTC 是什么意思”，可用 `/ask UTC 是什么意思`。随问有独立的窗口和上下文。需要改变主任务的要求，应回到原对话发送。

停止后检查输入框。尚未送出的引导和排队内容可能已回到草稿。先删去过时的要求，再继续。
]], [[
Suppose yaca is counting events in April. Consider three different additions.

| New instruction | Choice | Reason |
| --- | --- | --- |
| Show all times in Beijing time | Guide | Include a detail in the next request. |
| I chose the wrong month. Use May | Insert | Correct the direction of work now. |
| Check March after April | Queue | Start a separate job afterwards. |

See the key assignments below the editor. They follow your current ordering. An instruction cannot undo an operation already performed.

For a separate question such as “What does UTC mean?” use `/ask What is UTC?`. To change the main job, return to that chat and send an instruction there.

After stopping, inspect the draft. Guidance and queued messages that were never sent may have returned to it. Remove obsolete instructions before proceeding.
]] },
    { "先试改一份副本", "Trying a change on a copy", [[
把练习文件 `sample.ini` 放在独立目录，原文件另存。假定内容如下。

~~~ini
[Primary]
Retry=2
[Archive]
Retry=2
~~~

先在只读模式下要求列出两处 Retry 各属哪一节。改用允许修改的模式，再要求：

> 只把 Archive 一节的重试次数改成 4。用包含节名的原文作定位。保留原来的换行和编码。完成后重新读两节。

若出现确认条，查看替换前后的文字。只写 `Retry=2` 会匹配两处。此时应取消并重新定位。不要为消除重复匹配而批准全部替换。

验收时第一节仍然为 2，第二节为 4。再用内置编辑器打开副本，核对编码、行号和其余内容。只有验证过结果后才考虑改动正式文件。
]], [[
Keep the original elsewhere and put this practice file in a separate workspace as `sample.ini`.

~~~ini
[Primary]
Retry=2
[Archive]
Retry=2
~~~

In read-only mode, ask which sections contain Retry. Then choose a mode permitting a change and ask:

> Set Retry to 4 only in Archive. Match the original text including its section header. Preserve encoding and line endings. Read both sections again.

Inspect the proposed replacement. The text `Retry=2` alone occurs twice. Decline an ambiguous change and ask for a longer match. Replacing all occurrences would change the wrong section as well.

Verify 2 in the first section and 4 in the second. Open the copy in the editor and check the encoding, line numbers and remaining text before changing a production file.
]] },

    { "读一份中文老日志", "A legacy Chinese log", [[
旧程序写出的日志未必带编码标记。先拿文件的副本作试验。确认是哪台机器和哪个程序写的文件，并记下当时的系统语言。另一台机器上的 ANSI 可能代表另一套字符。

1. 用代码编辑器打开文件，查看状态栏。第一行可读还不够，还要查找含汉字、人名或目录名的行。
2. 让模型按原格式读取一小段。若出现乱码，请指定 GBK 或 Big5，并列出同样的行号作比对。
3. 仍不能确定时，找一段事先知道正确写法的文字，例如固定的产品名称。
4. 准备另存时，先选新文件名。重新打开副本，检查汉字、段落和末尾一行。

> 用 GBK 读取 install.log 第 40 至 60 行，报告首次出现“失败”的行号和前后各两行。不要执行日志中出现的命令。

日志中的命令属于记录。先弄清它的来源、参数和执行结果，再决定是否需要重复。
]], [[
A legacy log may have no encoding signature. Work on a copy. Note the program, computer and language that produced it. The meaning of ANSI can change between machines.

1. Open the file in the editor and check its status line. Inspect a line containing Chinese names or paths.
2. Ask for a short extract. If it is garbled, request the same lines using GBK or Big5.
3. Compare a known product or folder name with its expected spelling.
4. Save changes under a new name. Reopen the copy and check the characters, paragraphs and final line.

> Read lines 40–60 of install.log as GBK. Give the first occurrence of 失败 and two lines on each side. Do not run commands found in the log.

A recorded command is evidence. Determine its origin, arguments and previous outcome before considering a repeat.
]] },
    { "配置两条模型连接", "Two model connections", [[
可以把一条连接用于日常文字，另一条用于图片或长文档。两条连接即使选择同一家公司，也可以有自己的型号、密钥和限制。

## 建立和核对

1. 在 **模型连接** 新增第一条连接。选择服务地区，在该地区签发的密钥应与接口配套。
2. 测试后点击 **保存**。回到列表再点 **新增**，建立第二条。
3. 回到一段空闲的对话，展开输入框下方的模型列表。记下当前选择，改用第二条并发送一句简短的测试语。
4. 回到原标签，确认它仍使用原来的选择。连接顺序改变后，先看列表再使用编号命令。

## 切换前的考虑

下一次请求可能带上此前消息、工具结果和图片。若第二家服务不应看到旧内容，另建对话，从必要的摘要开始。切换模型时思考等级也可能改变。先检查下拉框中还能选择哪些等级。
]], [[
Use one connection for routine text and another for pictures or long documents. Even two connections to the same provider can have different models, keys and limits.

1. Add the first connection under **Model connections**. Use the region that issued the key.
2. Test and save it. Return to the list and click **Add** for the second connection.
3. Open the model list in an idle chat. Note the current selection. In a separate chat choose the second connection and send a brief test.
4. Return to the first tab and verify its model. Check the order before using a numeric command after rearranging connections.

A later request can include earlier messages, tool output and pictures. Start a fresh chat with a short summary if the second provider should not see the previous material. Reasoning options can also change with the model.
]] },
    { "权限确认时看什么", "Inspecting an approval", [[
假定你只要求更改一份报表的标题，确认条却列出了一个命令。先展开 **详情**，再逐项核对。

- 对象是否是副本？完整路径、驱动器和扩展名是否符合预期？
- 影响有多大？是一处文字、一个文件，还是一批文件？
- 有没有另外的写入？例如重定向、创建临时文件或覆盖已有输出。
- 完成后用什么核对？是否留下原值和检查方法？

自主判断时，横线表示本次等待还剩多久。需要马上处理时，可按确认条给出的操作作决定。等待结束后仍需人工确认时，应重新看清内容。

一次拒绝后可这样补充：

> 先别运行命令。读出原来的标题和文件编码，说明只改这一行需要的操作。

若任务方向已变，用停止按钮结束。检查已经写入的文件。拒绝下一项操作不会撤销上一项。
]], [[
Suppose you asked to change a report heading and a command appears for approval. Open **Details** first.

- Is the target the copy you intended? Check the drive, full path and extension.
- Does it affect a passage, a file or a collection of files?
- Are there additional writes such as redirection, temporary files or replacement of an existing report?
- How will the outcome be verified? Is the original value known?

The shrinking line shows the remaining automatic review time. Use the available buttons to intervene. If the action still needs manual approval, inspect it again.

> Leave the command pending. Read the original heading and file encoding. Explain how to change only that line.

Stop the task if its purpose has changed. Check any work already saved. Declining a later action leaves earlier changes in effect.
]] },
    { "选择合适的提示词风格", "Choosing a prompt style", [[
在 **设置 > 权限模式** 中选择。下面用同一件工作说明五种安排。

> 备份在凌晨停止了。请根据已有记录说明原因，给出可以核对的处理办法。

| 风格 | 可以着重观察的部分 |
| --- | --- |
| Codewhale | 先区分调查、修复和复查，各阶段留下结果 |
| DSH | 从失败行追到任务编号、运行账号和目标目录 |
| OpenCode | 先找项目内相近的备份脚本，沿用已有约定 |
| Pi | 直接读最有关的记录，简短说明结论和下一步 |
| CodeX | 复现故障，查找影响范围，改正后做正反两次验证 |

这些是 yaca 对任务处理方式的提示。选择名称不会另装客户端、切换服务、扩大操作权限或替换已经保存的用户说明。

想比较效果时，另建两段对话，选同一型号、同一权限和同一份测试资料。观察是否用工具核对了关键事实，是否说明了没能完成的部分。
]], [[
Choose a style under **Settings > Permission modes**. Compare these approaches to one request.

> The backup stopped overnight. Use the records to explain the cause and propose a verifiable remedy.

| Style | What to look for |
| --- | --- |
| Codewhale | Separate investigation, repair and verification into checkpoints |
| DSH | Follow a failure back to its job, account and destination |
| OpenCode | Read nearby backup scripts and follow existing conventions |
| Pi | Examine the most relevant evidence directly and answer briefly |
| CodeX | Reproduce the failure, trace the impact and test positive and negative cases |

These names select instructions inside yaca. Your provider, model, installed programs, permissions and personal instructions stay the same.

To compare results, start two fresh chats with the same model, mode and sample. Check whether the key facts were verified and whether any gaps were reported.
]] },
    { "试用命令解释器", "Trying the terminal", [[
打开 **设置 > 命令解释器**。上方是使用顺序，下方是供自己使用的交互式终端。调整顺序决定模型优先考虑哪些解释器。选中一行决定下方终端使用哪一个。

## CMD

逐行输入，每行按一次 `Enter`。

~~~bat
set YACA_SAMPLE=blue
echo %YACA_SAMPLE%
cd
~~~

第二条应显示 blue，第三条显示当前目录。点 **清屏** 后再试第二条，变量仍在。按向上键调出以前的命令。

## PowerShell 和 pwsh

选择其中一个可用的解释器。另起一个变量，观察同一进程内的计算。

~~~powershell
$amount = 12
$amount + 7
Get-Location
~~~

计算结果应为 19。切换回 CMD，不会将 PowerShell 的变量带过去。**停止** 会结束所选会话。重新开始时应重新设置需要的变量。这里适合逐行命令，要求独占屏幕的程序请在系统控制台中运行。不要输入口令。
]], [[
Under **Settings > Shells**, the upper list controls interpreter preference for the model. Selecting a row chooses the manual terminal below it.

## CMD

Enter one line at a time.

~~~bat
set YACA_SAMPLE=blue
echo %YACA_SAMPLE%
cd
~~~

The second command shows blue. The third shows the working directory. Clear the display and repeat the second command. The variable remains. Use Up for earlier commands.

## Windows PowerShell or pwsh

Select an available interpreter and enter:

~~~powershell
$amount = 12
$amount + 7
Get-Location
~~~

Expect 19. Switching back to CMD leaves the PowerShell variable in its original process. **Stop** ends the selected process. Set up any required variables again after starting a new one. This terminal is for line input. Use a system console for full-screen programs. Do not type passwords here.
]] },
    { "退出、托盘与重启", "Exiting and restarting", [[
## 只离开片刻

最小化按钮把窗口收到任务栏。若需从托盘管理，先在 **常规** 页勾选显示托盘图标。再选择关闭时是否收到托盘。点击图标恢复窗口，右键菜单中可直接打开对话或常用页面。

## 准备拔下 U 盘

1. 打开各个进行中的标签，处理待确认的操作。需要停止时，应等到任务状态改变。
2. 检查编辑器、Lua 脚本和终端。保存要保留的文件，停止不再需要的解释器。
3. 核对对话备份。备份目标若也在这块盘上，应另留一份副本。
4. 在 **文件** 菜单中退出。若仍看到托盘图标，请确认程序已经关闭。

## 更换字体

字号可以先在外观页预览。星号表示选项已经保存，等待下次启动。改回本次启动时的值，星号消失。普通重启和切换管理员身份都要先检查未完成的工作。
]], [[
## A short absence

Minimize leaves a taskbar button. To use the notification area, enable the icon in **General**, then choose what closing the window should do. Click the icon to restore or right-click it to open a chat or page.

## Removing a USB drive

1. Visit running tabs and resolve pending decisions. If you stop a task, wait for its status to change.
2. Check the editor, Lua scripts and terminal. Save files and stop any remaining interpreters.
3. Verify conversation backups. Keep another copy if the backup target is on the same drive.
4. Choose **File > Exit**. Check whether a tray icon remains.

Preview text size in Appearance. A star indicates a saved preference waiting for the next start. Restore the original choice to remove the star. Both normal restart and a change of administrator privileges require a check for unfinished work.
]] },
    { "一次小型恢复演习", "A recovery rehearsal", [[
在测试目录中另放一份程序，建立一段不含私人资料的对话。退出后再做以下练习。不要用唯一的工作副本作试验。

1. 将整个测试数据文件夹另存一份。记下原对话的标题、编号和最后一句话。
2. 若手上已有一份无法读取的 XML，在测试副本中尝试打开。程序保留原件，并显示一段可以复制的修复提示词。
3. 检查提示词中的路径。没有模型连接时可以建立草稿。若按钮明确写着新建并发送，点击后会向当前模型提交显示的请求。
4. 只让模型处理脱敏副本。在另一份测试数据中验证结果，核对标题、编号、最后一条消息和工具配对。

配置文件不兼容时，启动提示会列出需要归档的项目。拒绝时退出，原状保留。接受时移入独立的 Archive 目录，重新建立默认配置。先重新连接模型，再讨论怎样逐项取回旧选项。
]], [[
Use a second copy of yaca and a disposable chat without personal material. Exit before beginning. Keep your only working copy out of this exercise.

1. Copy the complete test data folder. Record the title, identifier and last sentence.
2. If an unreadable XML file is available, open its test copy. yaca retains the file and displays a repair prompt.
3. Review the path in the prompt. With no connection you can prepare a draft. A button explicitly labelled **New chat and send** submits the displayed request to the selected model.
4. Offer only a sanitized working copy. Verify any repair in another test folder and compare the title, identifier, last message and tool pairings.

An incompatible configuration produces a list at startup. Decline to leave the files alone and exit. Accept to archive them under Archive and create defaults. Reconnect a model before discussing how to recover individual settings.
]] },
    { "从一条日志算出用时", "Timing a job from a log", [[
有时一项任务可以完成，用户反映的却是等待太久。先从短记录入手，把各段用时算清楚，再决定需要查哪一部分。

## 准备

在一个空的练习目录中，用代码编辑器把下列四行另存为 `sample.log`。时间属于同一天。保留空格，核对先后次序。

~~~log
10:01:08 INFO open
10:01:12 INFO read
10:01:39 INFO verify
10:01:43 INFO finish
~~~

在主对话中选择这个目录，核对工作路径后输入以下问题。

> 请只读 sample.log。列出相邻两行之间的等待秒数，核对分段之和与首尾时间差。以一张表回答。把推测另列一段。

## 校对答复

第一段用了 4 秒，第二段用了 27 秒，最后一段用了 4 秒。合计 35 秒。日志显示从 read 到 verify 之间等待最久。仅凭这四行，无法判断是读盘、网络还是等待其他进程。请模型说出还需要哪一条记录。

## 换一组条件

把第三行的时刻改到 10:02:01，把第四行改到 10:02:05。保存后说明文件已经更改，请模型重新读取。这次第二段应为 49 秒，合计 57 秒。若仍得到上一次的数字，查看时间线中有没有新的读取记录，核对实际路径和刚才保存的文件。

若有数千行记录，可先请模型用内置 Lua 处理一段已知答案的小样。要求每行都能在原文中查到，遇到时间缺失、重复或跨越午夜时单独列出，不能一律当作零秒。核实样本后再扩大范围。
]], [[
When a job succeeds but takes too long, calculate the intervals first. Use a sample whose answer you can check by hand.

## Preparing the log

Use the editor to save these four lines as `sample.log` in an empty practice folder. All four entries refer to the same day. Preserve the spaces and check their order.

~~~log
10:01:08 INFO open
10:01:12 INFO read
10:01:39 INFO verify
10:01:43 INFO finish
~~~

Select that folder in a conversation and check the displayed path. Enter this request.

> Read sample.log without changing it. Show the elapsed seconds between adjacent entries in a table. Compare their sum with the difference between the first and last times. List assumptions separately.

## Checking the answer

The intervals are 4, 27 and 4 seconds. The total is 35 seconds. The gap between read and verify is longest. The entries alone cannot distinguish disk activity, a network delay or a wait for another process. Ask what evidence would help decide.

## Changing the sample

Set the third time to 10:02:01 and the fourth to 10:02:05. Save the changes. Tell the model the file has changed and ask it to read the file again. The middle interval should be 49 seconds and the total 57. If the old answer reappears, look for a fresh read in the timeline and compare the path with the file you saved.

For a longer log, ask the model to use built-in Lua on a short sample first. Require a source line for each interval. Separate missing times, duplicates and changes of date from normal intervals. Check the sample before extending the calculation.
]] },
    { "怎样核对修复结果", "Verifying a repaired record", [[
修复结果要能由原来的程序重新打开。下面用一份对话记录说明核对方法。先复制一份到练习目录，原件留在原处。凡涉及客户资料、图片或密钥，先在本机检查哪些内容可以交给模型。不要将整份配置或真实对话随故障报告寄出。

## 从文件头开始

下面是两段摘录，只说明对应关系。省略的部分仍须保留。日期末尾的 Z 表示世界时，窗口显示的是本地时间。跨越午夜时先换算日期。

~~~xml
<Id>0123456789ABCDEF</Id>
<Timing elapsed="35000" finished="2026-06-14T02:01:43Z"/>
~~~

~~~xml
<Message seq="2" role="assistant" at="2026-06-14T02:01:12Z">
  <Content>Checked A &amp; B.</Content>
</Message>
~~~

1. 按原来的 Id 核对备份和副本，比较保存次数 generation、标题和更新时间。不要因标题相同就把两段记录拼在一起。
2. 按 seq 逐条查看 Facts。消息中的普通与号在文件里写成 `&amp;`。若看见两次转义，先对照原消息，勿在整个文件中一次替换。
3. 工具返回的 CallId 应能在相应请求中找到。若文件从中间截断，应指出最后一条完整记录。未找到结果时，不能假定操作已经失败并再次执行。
4. 有摘要的文件还要检查 ModelView 中的 Ref。若附件校验失败，应另找完整备份。不要为了让文件通过检查而删除摘要值或伪造长度。

## 试开

在一个独立的可写目录中放置程序副本。用练习数据按同样的目录关系放置修复件。关闭测试程序后再更换副本，重新打开，核对首尾消息、附件数、工作路径和时间。只做查看，勿点“继续任务”。若有缺失，另存一份文字说明。原件仍可用来复查。
]], [[
Check the repaired copy with the program that wrote it. Keep the original in place. Review sensitive messages, images and credentials locally before letting a model inspect any sample. Keep complete configurations and private chats out of support reports.

## Start with the header

The excerpts below illustrate two relationships. They form only part of a document. Preserve the other fields. A trailing Z denotes UTC. The window shows local time, which can fall on another day.

~~~xml
<Id>0123456789ABCDEF</Id>
<Timing elapsed="35000" finished="2026-06-14T02:01:43Z"/>
~~~

~~~xml
<Message seq="2" role="assistant" at="2026-06-14T02:01:12Z">
  <Content>Checked A &amp; B.</Content>
</Message>
~~~

1. Match the original Id. Compare generation, title and update time with a backup. A matching title alone is insufficient to join two records.
2. Follow the seq numbers in Facts. A literal ampersand appears as `&amp;` in XML. Check the original message before correcting any apparent double escaping. Avoid a global replacement.
3. Match each tool result's CallId to its request. Locate the last intact message if the file was cut short. A missing result does not establish that an action failed. Check the effects before repeating it.
4. Where a summary exists, check the Ref entries in ModelView. Look for another backup if an attachment fails its integrity check. Preserve the digest and recorded length.

## Trial opening

Run a separate copy of the program in a writable test folder. Use the matching directory structure for the test data. Close the test program before replacing its sample. Reopen it and check the first and last messages, number of pictures, working path and times. Read only. Leave the task stopped. Keep a separate note of anything still missing, together with the original file.
]] },
    { "整理一份交接记录", "Preparing a handover", [[
同事接手时，最有用的资料通常只有四项。把下面的文字作为要求发送，可以得到便于核对的交接单。

> 写一份交接单。按已经核实、尚待核实、改动、下一步四项排列。每项附文件名或检查结果。不要列出密钥、口令和无关的个人资料。

## 对照原件

- 已经核实：能否在记录中找到对应的命令、时间或原文？
- 尚待核实：哪些只是推测？缺少的是权限、样本还是另一台机器上的记录？
- 改动：列出的文件能否逐项还原？有无额外的输出文件？
- 下一步：接手者应先做哪一步？怎样判断已经完成？

使用复制消息按钮取得原文，在编辑器中另存。正式交付前再通读一次。若需附上原始日志，请先取得资料所有者的许可。
]], [[
Ask for a short handover that can be checked against the record.

> Prepare four sections: verified facts, open questions, changes and next steps. Give filenames or observations for each. Omit credentials and unrelated personal information.

- Verified facts. Can you locate the matching command, time or quotation?
- Open questions. Which statements are assumptions? Are permissions, a sample or records from another machine missing?
- Changes. Can each file be restored? Are there extra output files?
- Next steps. Which check comes first and what would count as success?

Copy the message and save it in the editor. Read the result before handing it over. Check permission to share any original logs separately.
]] },
}

-- Append bilingual practice chapters after the illustrated reference.
--@param book table Newly constructed introductory chapter list.
--@param zh boolean Select Simplified Chinese rather than English.
--@return nil No return value.
--@effect Adds independent topic records without sharing reading positions between windows.
function M.append(book, zh)
    for _, entry in ipairs(exercises) do
        book[#book + 1] = { title = (#book + 1) .. ". " .. entry[zh and 1 or 2], body = entry[zh and 3 or 4], figures = {} }
    end
end

return M
