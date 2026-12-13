--[[
Author: WaterRun
Date: 2026-12-13
File: diagnostics_book.lua
Description: Searchable troubleshooting chapters keyed to the actual interface messages. Each entry names a check, a recovery action and a way to verify the outcome.
]]

local i18n = require("yaca.i18n")
local M = {}

local pages = {
    { "启动与配置恢复", "Startup and settings recovery",
        { "private_ini", "双击配置文件以前，先确认标题栏所示的程序和“关于”内的数据文件夹属于同一份 yaca。把文件复制到本机专用的临时目录，记下复制时间。寻求帮助时只摘出有关的节和项目名。密钥值、代理用户名与口令、私钥位置和个人路径都要去掉。",
          "Match the program to the data folder shown in About. Keep a dated copy in a private local folder. When asking for assistance include just the section and key names. Remove credentials, proxy accounts, private key locations and personal paths." },
        { "invalid_ini", "从最近一次手工改动的地方查起。节标题要有成对的方括号。每项单独一行，检查是否合并了两行、重复写了同一项、把半角等号写成了全角。若用其他编辑器保存过，确认文件仍为 UTF-8。先在副本中撤销最近的改动，比较上下各一节。",
          "Start at the last manual change. Check the brackets around each section, one assignment per line, repeated keys and the use of a plain equals sign. Check UTF-8 after saving in another editor. Revert the last edit in a copy and compare the adjacent sections." },
        { "pending_ini", "记下各对话当前所用的连接，保存未提交的设置。处理完随问、正待确认的操作及本地终端后再打开配置。若文件在外部已经改变，不要把先前打开的全文写回去。重新打开现有文件，逐项合并需要保留的值。",
          "Record the connection used by each chat and save pending settings. Finish side questions, approvals and terminal work. If the file changed outside yaca, reopen the current file and merge individual changes. An old editor buffer could replace newer settings." },
        { "repair_default", "在提示框内先核对归档路径。选“复制提示词”可留到另一台机器使用。选“新建修复对话”会把这段文字放进空白草稿。重新设好连接，核对路径是否适合交给服务商，再发送。原文件留在 Archive 中，切勿把归档原件移到当前文件上。核对完成后，先恢复语言和常用目录，再逐一测试连接。",
          "Check the archive path. Copy the prompt for use on another computer or start a repair chat with the prompt as a draft. Set up a connection again. Review the path before sending. Leave the archived file intact. Restore language and preferred folders first, then test each connection." } },
    { "找回对话记录", "Recovering a conversation",
        { "repair_kept", "先用资源管理器核对文件长度和修改时间。零字节文件没有可供重建的消息正文，应先查备份目录。文件有内容时，复制原件并对副本操作。新建修复对话前核对文件名，文件名也可能含有客户或项目名称。提示词只给出位置及核对步骤。工作目录中需要另行准备可供模型检查的脱敏样本。",
          "Check the file size and modification date in Explorer. A zero-byte file has no messages to reconstruct. Look for a backup first. Otherwise make a copy. A filename can identify a customer or project. Review it before sending the proposed request. Prepare a sanitized example separately if analysis requires content." },
        { "in_use", "查看标题相同的各个标签，按起始时间和工作目录识别所需记录。先保存仍有用的输入，等任务和随问结束后关闭相应标签。查阅备份时，把备份复制到单独位置。原件、待修副本和备份各存一处，以免随后一次自动备份改写比对依据。",
          "Compare the starting time and workspace of tabs with similar names. Preserve any draft, finish the task and side question, then close the tab. Copy a backup to a separate place for inspection. Keep the original, repair copy and reference backup apart." },
        { "title_taken", "同一工作目录可以有多次检查。可在标题末尾加上日期和批次，例如“账单核对 06-14 上午”。在消息详情中记下 ID，改名后再核对一次。若任务仍在写入，等它结束后检查文件名。不要在资源管理器中同时替它改名。",
          "Add the date or run to distinguish checks of one workspace. Record the ID in conversation details. Check it again after renaming. If the task is writing to the XML, wait for completion before inspecting the filename. Avoid a simultaneous rename in Explorer." },
        { "invalid_title", "把标题当作单个文件名填写。使用短横线代替时间中的冒号。去掉末尾的点和空格，避开 CON、NUL、COM1 等设备名。工作目录的层次也占用路径长度。可先试一个简短名称，成功后再逐步补上便于辨认的部分。",
          "Enter a single filename. Use hyphens in place of time separators. Remove trailing spaces and dots. Avoid device names such as CON, NUL and COM1. Deep folders also consume path space. Try a short title first, then add identifying words." } },
    { "解锁与连接密钥", "Keys and unlocking",
        { "key_unavailable", "确认这份配置是在哪台计算机、哪个 Windows 账号下建立的。先在原账号上测试。若准备把程序移到 U 盘，趁原账号仍能解锁时更改密钥存储方式，在目标机完成一次连接测试后再收好原副本。",
          "Identify the original computer and Windows account. Test there first. For a removable drive, change storage while the original account can still unlock the key. Keep the original copy until a connection test on the other machine succeeds." },
        { "key_wrong", "检查大小写、键盘布局、输入法和首尾空格。独处时可短暂使用眼睛按钮核对输入，随即重新遮盖。若同一密码可打开旧副本，请分别保存两份文件，核对最近修改的连接。密码提示只能帮助回忆。忘记密码时需重新取得密钥。",
          "Check Caps Lock, keyboard layout and spaces. In private, briefly reveal the field to check it and hide it again. If an older copy opens with this password, preserve both files and identify the most recently changed profile. A hint cannot recover a forgotten password." },
        { "key_invalid", "加密记录作为一个整体保存。手工复制时如果少了一段、断成两行或混入其他连接的字段，请从同一份完好的配置重新取得该连接，或重新输入服务商签发的密钥。不要把密文当作 API Key 填入明文栏。",
          "An encrypted record belongs together. If a copied field was split, truncated or mixed with another connection, restore it from a single intact source or enter the provider key again. Never paste the encrypted record into the plain API key field." },
        { "key_bad_hint", "提示中可写保管位置的代号或取用方法。不要写密码的前几位、完整口令、密钥片段或能直接猜出密码的问题。采用新提示后，重新打开连接，确认提示能起到提醒作用，确认密码栏仍遮盖。",
          "Use a reference to the storage location or retrieval procedure. Avoid password prefixes, key fragments and obvious clues. Reopen the connection after saving. Confirm that the hint helps you locate the password and the protected fields remain concealed." } },
    { "模型地址和地区", "Endpoints and regions",
        { "check_address", "在渠道预设中重新选择一次地区，抄下接口地址和型号。与自定义连接逐段对照主机、端口、路径及最后的操作名称。尤其注意地址中重复的 v1 或遗漏的 messages。先试一句短问候，再试请求列出空目录。分别记录能否收到文字和工具调用。",
          "Select the region again in the preset. Compare host, port, path and operation with the custom address. Look for a duplicated v1 or missing messages path. Test a short greeting and a request to list an empty folder separately. Record which one works." },
        { "region_key", "同一服务在不同地区可使用不同的账号、额度及型号。把地区写在自己的连接名称中。若在另一台机器上曾经接通，先核对那里选用的服务入口和型号。选择模型以后，再根据当前账号实际可用的列表核对一次。",
          "Accounts, quotas and models can differ by region. Record the region with the connection. Compare the service entry and model with a working computer. Check the model against the list available to this account." },
        { "new_key", "先核对修改后的主机拼写。若本意只想切换型号，应返回原连接修改模型名称。需要两个地址时可分别建立连接，先完成新地址的测试，再决定是否保留原连接。不要把原密钥交给尚未核实的转发服务。",
          "Check the spelling of the new host first. To change only the model, return to the original profile. For two addresses set up two connections. Test the new one before retiring the old profile. Keep the original key away from unverified gateways." },
        { "invalid_proxy", "查看所在网络是否需要 HTTP 代理。若需要，分别从网络管理员处核对主机与端口。机器名后的端口使用半角冒号分隔。若只在办公室网络使用代理，可保留另一条直连配置。在测试记录中隐去代理账号和内部主机名。",
          "Find out whether this network requires an HTTP proxy. Confirm the host and port separately. Use a plain colon between the two values. Keep a direct profile for use elsewhere if appropriate. Omit proxy accounts and internal hostnames from shared reports." } },
    { "连接测试与重试", "Testing and retrying requests",
        { "check_auth", "先确认当前选中了哪条连接。密钥能够解锁只说明本机可读。若列表可取而指定模型的请求被拒绝，请核对密钥所属项目、型号的访问权限以及接口地区。重新签发密钥后，先在一条连接中更新并测试，确认无误再处理其他副本。",
          "Check the selected connection. Unlocking establishes only that the key can be read locally. If a listing works but a model request fails, check project membership, model access and region. Test a replacement key on one connection before updating other copies." },
        { "check_limit", "记下失败时刻和同时运行的任务数。暂停额外的连接测试与重复发送，按服务返回的等待时间重试一次。倘若一条短问题能够通过而大对话仍失败，核对服务的每分钟用量和上下文限制。把一次任务的累计用量和单次请求的限制分开记录。",
          "Record the time and number of running tasks. Pause additional tests and respect the provider's retry interval. If a short request works, compare the large conversation with per-minute and context limits. Record cumulative use separately from single-request limits." },
        { "poe_unknown", "先搜索厂商和型号中的关键字，确认选中行与搜索结果一致。用不涉及项目资料的短问题做文字测试。然后在空目录中请模型只做一次列目录操作。回到时间线查看是否实际出现工具名和结果。若只得到一段操作说明，不能据此确认工具可用。",
          "Search by vendor and model keyword, then inspect the selected row. Test plain text with a harmless question. Request a single listing of an empty folder. Look for a tool name and result in the transcript. A written description of the operation does not establish tool support." },
        { "check_stream", "记下最后看见的是正文、工具请求还是工具结果。若最后一步涉及写文件，先在本机检查目标文件的内容、大小和时间。网络中断时服务端或本地操作可能已经完成。重新接通后先请模型核对现场，只继续尚未完成的部分。",
          "Identify the last visible reply, tool request or result. For writes, check the local file contents, size and time first. Work might already have completed when the connection was lost. After reconnecting, ask the model to check the outcome before continuing." } },
    { "输出中断和随问", "Incomplete replies and side questions",
        { "check_tokens", "打开本次所用连接，查看最大输出。若曾为短问答设置较小的数值，可先在服务支持的范围内适当增加。把长答复分成摘要、证据和建议三次请求。思考等级较高时，先试较短的问题，观察可见正文能否完整结束。",
          "Inspect maximum output on this connection. Increase a small limit within the provider's supported range. Divide a long answer into summary, evidence and recommendations. At a high reasoning level try a shorter question and check whether the visible reply finishes." },
        { "previous_error", "返回原对话，先核对最后一条用户消息和最后一条已记录的操作。若此前只是读文件，可从下一段继续。若刚发起移动、删除或远程操作，先查两端实际结果。再次运行前，说明已经确认的结果和明确不应重做的步骤。",
          "Check the last user message and last recorded action. Continue a read at the next range. After a move, deletion or remote operation, inspect the actual state at both ends. Specify completed steps that must not be repeated." },
        { "btw_no_tools", "随问适合解释正在看的几句话。选中需要解释的文字，指出疑问所在，例如“第 3 行的拒绝访问和第 7 行是同一个目录吗”。要核实磁盘上的文件、取得新日志或执行命令，请回到主输入框，明确范围和允许的操作。",
          "Use a side question to interpret existing text. Select the relevant lines and ask whether the two reported failures concern the same folder. To inspect files, fetch logs or run commands, return to the main composer and specify the scope." },
        { "btw_busy", "先看随问小窗中有没有尚在输出的答复。需要改问时，保留有用的摘录，停止这次随问，等输入可用后再发送。主任务可能仍在继续。关闭随问前回到主对话核对任务状态，避免把两处的停止按钮混用。",
          "Check the side window for an active reply. To change the question, keep useful text, stop this side question and wait for input to become available. Check the main task separately. It may still be running." } },
    { "文件、图片和剪贴板", "Files, pictures and the clipboard",
        { "file_path_limit", "加入文件后在输入框检查每个带引号的路径。若文件都在同一目录，通常只要给出工作目录和文件名规则，例如“列出当日的 .log，最多读取最近两份”。告诉模型要读哪部分。把路径写进问题不会自动上传整份文件。",
          "Inspect the quoted paths inserted in the composer. For many files in one folder give a pattern, such as today's .log files, and ask for the two most recent ones. Specify what to read. Inserting a path does not upload the entire file." },
        { "image_invalid", "先在本机看图程序打开原图，核对能否正常显示。遇到从网页复制的图片，剪贴板内可能只有链接。可把所需部分另存为 PNG 或 JPEG，用加号菜单选择图片，确认输入区出现缩略图。检查四周有无账号、客户名称及其他窗口的内容。",
          "Open the image locally first. Copying from a website may have supplied only a link. Save the relevant area as PNG or JPEG and choose it from the plus menu. Check the thumbnail. Inspect the edges for account names, customer information and unrelated windows." },
        { "image_command", "问题只涉及图片中的一行文字时，可在随问里手工录入这一行，说明原来的换行位置。需要辨认图形、位置或颜色时，改用支持图片的主对话。发送前确认当前工作目录和所选模型，重新核对缩略图顺序。",
          "For one line of text, transcribe it into the side question and mark the original line breaks. Use an image-capable main conversation for position, shape or color. Verify workspace, model and the order of thumbnails before sending." },
        { "copy_failed", "有些程序短时间内独占剪贴板。先松开鼠标，等其他复制操作结束后重试。可在空白记事本中粘贴，核对首尾各一行，特别是长命令中的引号及换行。确认复制成功后再关闭修复提示框或原对话。",
          "Another program may temporarily hold the clipboard. Release the mouse and finish other copy operations before trying again. Paste into a blank editor and compare the first and last lines, quotes and line breaks. Confirm success before closing the original window." } },
    { "添加和迁移工作目录", "Adding and moving workspaces",
        { "absolute_path", "从资源管理器的地址栏复制完整路径。盘符后的反斜杠表示盘的根目录，例如 `D:\\`。先去掉末尾的文件名，保留它的上级目录。输入一个不存在的末级目录后按回车，检查上一级确已存在，再按“创建并使用”。",
          "Copy the full folder path from the Explorer address bar. A backslash after a drive letter denotes its root. Remove any trailing filename. For a new folder, enter its path and press Enter. Verify the existing parent, then choose Create and use." },
        { "folder_timeout", "先在资源管理器中打开同一位置。移动磁盘重新接入后盘符可能已改变。网络位置可能需要先登录。确认目标已经就绪后，重新选择目录，核对工作树的完整路径。若只是想读已有答复，可先查看保存的记录。",
          "Open the location in Explorer. Check a reconnected drive's letter and sign in to a network location if required. Select the folder again when ready and verify the full path in the tree. Saved replies can be inspected separately." },
        { "workspace_guard", "在“最近及标记”找到同一目录下的所有对话，逐个检查标题栏的工作路径。把尚未发送的文字另存，核对待发送图片，处理随问和待确认的请求。确定任务都已结束，再开始更改登记位置。",
          "Find the conversations for this folder and check the full path at the top of each. Preserve unsent text and inspect pending images. Finish side questions and outstanding approvals. Change the registration once work has stopped." },
        { "workspace_collision", "源位置和目标位置都可能各有自己的 XML 记录。先备份两边，按 ID 和修改时间核对。迁移时选择没有同名记录的目的地。操作完核对工作树分组，再各打开一份早期和近期对话检查，保留两边原始备份。",
          "Both old and new locations can have XML records. Back up each and compare IDs and modification dates. Select a destination without a collision. Check grouping in the tree and open both a recent and an older record. Keep both backups." } },
    { "权限判断与重复操作", "Review and repeated actions",
        { "review_timeout", "记录时限和待确认的操作。若操作是写入文件，先看完整路径、替换范围和旧文件是否仍存在。判断超时后，操作会等待你的决定。若需要另外查证，可以先拒绝，让模型列清依据。修改时限只影响随后发起的判断。",
          "Record the interval and action. For a write, check the full path, replacement range and the previous file. When review expires the action awaits your decision. Decline if you need more information. A new interval applies to later reviews." },
        { "review_manual", "展开详情。若命令中切换了目录、用了相对路径或拼接了多个动作，请先核对每一步实际指向的位置。可请模型把检查和修改分开，先列出受影响的文件，说明预期前后差异，待核实后单独提出修改。",
          "Open details. Check directory changes, relative paths and commands that combine several operations. Ask for an inspection followed by a separate change. Review the list of affected files and expected differences first." },
        { "reason_repeated", "对照最近两次工具调用的名称、参数、结果和时间。结果相同时，重试往往只会再得到同样的错误。请模型说明上一次失败的原因，先做一项能够验证原因的检查。如果写入已经完成，要求读回核实，避免重复追加。",
          "Compare names, arguments, results and times of preceding calls. Ask what changed since the previous failure and request a check of that explanation. If a write already succeeded, request a read-back to avoid a duplicate append." },
        { "approval_unavailable", "本次操作没有获得许可。保留原来的错误文字，先查看最近一条工具结果。把复杂请求改成一次能够完整核对的小操作，例如仅说明目标目录下有哪些文件。若仍无法看全详情，应停止并记录触发步骤和程序版本。",
          "This request was refused. Keep the error text and inspect the last tool result. Try one small inspection with a clear scope. If the complete action is still unavailable, stop and record the steps and version." } },
    { "代码、日志和编码", "Code, logs and encodings",
        { "code_limit", "先从文件属性查长度。查看很大的日志时，指出所需的时间段和行号，让模型分段读取，留下每次读取的起止位置。请它分别报告命中和跳过的文件。若要修改，另存一个只含所需几行的样本，先在样本中试改。",
          "Check the file length in Properties. Read a large log by time and line range, keeping the start and end of each batch. Request separate counts of hits and skipped files. Try edits on a small sample first." },
        { "code_conflict", "先把编辑框中的版本另存到新文件，再重新打开原件。查明是否有另一编辑器、定时任务或模型正在写入。记下两份文件的修改时间。逐段核对差异，合并后用原来的程序重新读取，确认变更属于当前版本。",
          "Save the buffer to a new file and reopen the original. Check for another editor, scheduled task or model writing to it. Record both modification times. Reconcile differences section by section and test the result in the original program." },
        { "code_unrepresentable", "旧编码可能无法表示新增的姓名、特殊符号或其他语言。先另存 UTF-8 副本，关闭后重开确认文字。如果下游程序只认原编码，保留原件，改用能够表示的文字并逐处核对。不要接受问号替换后再覆盖唯一副本。",
          "A legacy encoding may lack a new name or symbol. Save a UTF-8 copy and reopen it. When the receiving program requires the old encoding, keep the original and check every substitution before saving." },
        { "reader_invalid", "查看文件是否为普通文字。若扩展名为 .md，仍需检查内容和实际长度。复制一小段到新的 UTF-8 文件，放入标题、空行、中文和一个配对的代码围栏。先确认样本显示正常，再逐段核对原稿中的异常位置。",
          "Verify the contents and length even for an .md file. Create a small UTF-8 sample with a heading, a blank line, non-ASCII text and a matched pair of code fences. Check that sample before locating the affected passage in the original." } },
    { "解压缩和核对文件", "Extracting and checking archives",
        { "zip_bad", "先核对文件是否已经传输完毕。用提供方给出的文件长度或摘要比对下载副本。若文件由多个分卷组成，先询问提供方能否提供一个独立、完整的普通压缩包。即使能列出部分文件，校验未通过时也应保留原件并停止使用解出的内容。",
          "Check that transfer has finished. Compare the length or digest with the supplier's record. Ask for a complete standalone archive if it was delivered in volumes. A partial listing does not establish that extraction succeeded. Keep the original if validation fails." },
        { "zip_limit", "内置工具适合小型压缩包。输入上限为 64 MiB，单个文件为 32 MiB，展开后合计 256 MiB，最多 4096 项。文件数和展开后的总量都要查。可请提供方只打包所需的子目录，分批解到各自的新目录内。核对目录清单后再使用。",
          "The built-in tool accepts up to 64 MiB of input, 32 MiB per member, 256 MiB in total after extraction and 4096 entries. Check both count and unpacked size. Request smaller collections by subfolder and verify each listing in a separate destination." },
        { "zip_exists", "先在资源管理器中查看已有目录。它可能保存着上次解出的版本。给这一次另起名称，例如 `sample-02`。解压完成后先比对清单、文件长度和需要使用的配置，再决定怎样合并。不要为了清空目标先删除旧目录。",
          "Inspect the existing folder. It may contain an earlier version. Choose a new name such as `sample-02`. Compare listings, sizes and configuration files before merging the results. Keep the previous folder." },
        { "zip_folder", "选一个上级已存在的本地目录，确认当前用户可在其中新建文件夹，检查剩余空间。若路径很长，可选层次较少的位置。先解到新目录，逐项查看内容。只有确认来源和用途后，才考虑运行其中的程序。",
          "Choose an existing local parent where you can create a folder. Check free space and try a shorter parent path for deeply nested names. Extract into a new directory and inspect its contents before using the files." } },
    { "终端与远程连接", "Terminals and remote connections",
        { "terminal_encoding", "看解释器列表当前选中的是哪一项。先分别输入不含中文的短命令，确认所用进程正常。若已安装 pwsh，可切换后再输入需要的字符。不同解释器保留各自的目录和变量，执行前请先查看当前目录。",
          "Identify the selected interpreter. Try a short command containing only ASCII. If pwsh is installed, select it and retry the required characters. Check the working folder first. Each interpreter has its own directory and variables." },
        { "ssh_invalid", "逐项核对服务器名称、端口、登录名和私钥文件的位置。主机指纹要与管理员单独提供的记录核对。地址改变、主机重装或指纹不同，应先查明原因再保存。需要请人协助时只给出错误类别，不要附上私钥文件。",
          "Check host, port, user and the private key location. Compare the host fingerprint with a separate record from the administrator. Establish the reason for a changed host or fingerprint before saving. Never attach private key material to a support request." },
        { "remote_prompt_long", "按 UTF-8 字节计算。中文在文件中通常占用多个字节。只保留目标主机的用途、允许检查的目录、禁做事项和回报格式。将具体任务留给本次提问。删除重复段落后保存，再重新打开核对末尾的约束仍在。",
          "The limit counts UTF-8 bytes. Keep the host's purpose, allowed folders, restrictions and reporting format. Put the immediate job in the question. Reopen the saved connection and confirm that the final restrictions are still present." } },
    { "备份与退出", "Backups and shutdown",
        { "backup_bad", "打开“关于”查看数据文件夹。在它以外选一个可写的完整路径。先选一份小对话，按“备份所选”，再执行“检查状态”。从“打开备份目录”查文件名、长度和时间。副本所在的磁盘与工作磁盘若是同一块，仍要另行考虑磁盘损坏的风险。",
          "Find the data folder in About. Choose a writable absolute path outside it. Back up one small chat and check its status. Open the backup folder and compare name, size and date. A second copy on the same drive remains vulnerable to loss of that drive." },
        { "workspace_changed", "在准备删除的间隔中可能又保存了新消息。取消这次操作，重新打开工作目录，按更新时间核对增加或更改的对话。重新备份需要保留的 XML，确认可用后再决定是否移除。不要照着旧的项目数重复确认。",
          "A message may have been saved after you inspected the list. Cancel the current operation and reopen the workspace. Check for recently changed chats by time. Back up the current XML files before deciding whether to remove them." },
        { "close_busy", "先切到正在运行的对话，查看末尾是否有待确认的请求。需要停止时，记下最后一项操作，等待状态栏改变。若任务会产生文件，核对文件是否完整。返回后再关闭标签。停止请求不会自动撤销已经完成的改动。",
          "Switch to the active chat and inspect pending requests. To stop, note the last action and wait for the status to change. Verify any files that were being written. Close the tab afterwards. Stopping does not undo completed work." },
        { "active_task", "逐个查看状态为进行中或等待确认的标签。检查随问窗口、终端和正在保存的设置。保留未发送的内容。运行结束以后从“文件”菜单重新启动，检查先前有星号的项目和窗口标题。若启用了托盘，先确认旧实例已经退出。",
          "Check running tabs, pending approvals, side questions, terminals and edits in Settings. Preserve unsent content. Restart from File after work finishes. Check previously marked settings and the title. If the tray is enabled, confirm that the old instance actually exited." } },
    { "检查可用更新", "Checking for available updates",
        { "update_failed", "先查看当前网络能否访问项目的发行页。浏览器能打开网页时，程序访问发行列表仍可能受代理或请求次数限制。记下检查时间，等一段时间再试。现场机器不能联网时，可由另一台获准联网的计算机取得发行包。",
          "Check access to the project's releases page. Access to the list can be limited by a proxy or request quota even if a browser displays the page. Record the time and try again later. Use another authorized computer to obtain a package for an offline system." },
        { "update_invalid", "对照“关于”里的打包时间和发行页的实际发布时间。逐项查看版本标签、预览标记、所含文件和说明。多个预览版可能共用一个主版本号。若日期或发行资料不全，请保留当前副本，等发布信息齐全后再决定是否更换。",
          "Compare the packaging time in About with the publication date. Check tag, preview status, files and notes. Several previews may share the same version number. Keep the current copy if publication information is incomplete." },
        { "update_save_failed", "先核对程序旁的数据目录是否可写，是否被另一个实例同时更改。把当前版本和查看到的线上版本记下来。重新打开程序并核对设置。检查更新只列出可用发行包。实际更换程序前，保存草稿，备份数据，在单独目录试运行新文件。",
          "Check that the data folder is writable and whether another instance has changed it. Record both versions. Reopen the program and check preferences. Download and installation are manual. Preserve drafts, back up data and try a new executable separately." } },
}

-- Publish the exact searchable message, followed by recovery steps and the other language for matching a support report.
--@param book table Advanced guide chapters.
--@param zh boolean Select Simplified Chinese.
--@return nil No return value.
--@effect Adds independent reader records in diagnostic order.
--@error Reports translation drift in static diagnostic labels.
function M.append(book, zh)
    for _, page in ipairs(pages) do
        local rows = {}
        for index = 3, #page do
            local row = page[index]
            rows[#rows + 1] = "## " .. i18n.diagnostic(zh and "zh" or "en", row[1])
            rows[#rows + 1] = row[zh and 2 or 3]
            rows[#rows + 1] = "> " .. i18n.diagnostic(zh and "en" or "zh", row[1])
        end
        book[#book + 1] = { title = (#book + 1) .. (zh and ". 排错 · " or ". Diagnosis · ") .. page[zh and 1 or 2],
            body = table.concat(rows, "\n\n"), figures = {} }
    end
end

return M
