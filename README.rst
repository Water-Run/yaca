yaca 1.0.0
==========

.. image:: logo.svg
   :alt: yaca logo
   :width: 144
   :align: right

**Yet Another Coding Agent**, a portable AI agent for Windows.

:Status:    Development version, not yet released.
            Target qualification pending.
:Platforms: Windows XP SP3 to Windows 11, 32-bit and 64-bit
:License:   GNU General Public License v3.0
:Copyright: © 2026 WaterRun

English | `简体中文 <README-zh.rst>`__

.. contents:: Contents
   :depth: 1
   :local:


1. About
--------

yaca, short for Yet Another Coding Agent, is a general-purpose AI agent
with a traditional Windows interface. It runs from a single file,
``yaca.exe``, on Windows XP SP3 through Windows 11. No installation is
required.

You can use yaca for extended software development, but its most common
use is on-site troubleshooting and repair. Carry it on a USB drive to
the computer you need to check. If a backup stops halfway through, for
example, you can ask yaca to find the affected file in the log, check
the task account and permissions, and verify the repair in the same chat.

The model proposes actions. The active permission mode determines
which ones yaca can carry out, which require your approval and which
are blocked. yaca returns the results to the model.

.. image:: docs/images/en/main.png
   :alt: Checking a backup log in read-only mode on Windows Server 2008
   :align: center

To try yaca, connect a model as described in section 3, then follow
the backup example in section 4. Stop after section 4.2 for a read-only
test. The screenshots show Windows Server 2008 with a local test service.


2. Requirements and installation
--------------------------------

2.1 What you need
~~~~~~~~~~~~~~~~~

=============  =============================================================
Windows        XP SP3 through Windows 11, or Windows Server 2003 or later.
               The same file runs on 32-bit and 64-bit systems.
Storage        A writable program folder with room for settings and
               conversations.
Model          An OpenAI-compatible service or an Anthropic Messages
               service that supports streaming and tool calls.
Connection     Direct access to the service or an HTTP proxy. HTTPS
               support and root certificates are built in.
=============  =============================================================

The program does not include a model. When working on an older computer,
you can run the model on another machine on the local network. If that
machine handles inference locally, no internet connection is needed.

2.2 Starting yaca
~~~~~~~~~~~~~~~~~

Put the 32-bit ``yaca.exe`` in a writable folder such as ``D:\yaca``.
Double-click it to start. No separate Lua, Python or .NET installation
is required.

On first use, yaca creates ``__yaca__\config.ini`` beside the program.
On subsequent launches it reads the file and fills in missing defaults.
If it reports an incompatible format, see section 9.

2.3 Working with tabs
~~~~~~~~~~~~~~~~~~~~~

On the **Start** page, type a task or click an example and edit it.
When you send the first message, this tab becomes the conversation.

.. image:: docs/images/en/start.png
   :alt: Start tab with the workspace, examples and task editor
   :align: center

Click **+** or press ``Ctrl+T`` to start a new conversation. The arrow
beside **+** opens **All chats**, **Workspaces**, **Settings** and other
pages. Each chat keeps its own workspace, draft, mode and model choice.

The left pane shows **Marked chats**, **Recent chats** and the
**Workspace tree**. Click a heading to fold or expand its section.
Click **All** or **Browse** for a separate page. Drag a divider to
adjust the width or recent list height. Press ``Ctrl+B`` to hide or
show the pane. It folds away on narrow windows.

Click **×** on a tab or press ``Ctrl+W`` to close the current page.
Saved conversations remain available. Stop a running task before
closing its tab. Closing the last tab opens a new Start page.

By default, minimizing keeps the program on the taskbar. If you select
**Minimize to the notification area** in **Settings**, click
the tray icon to restore the window. Right-click it to start a chat
or exit. Tasks continue while minimized and wait for any approval.

2.4 Finding your way around
~~~~~~~~~~~~~~~~~~~~~~~~~~~

Press ``F1`` to open **Getting started**. Choose a chapter on the left
or search for a term such as “backup”. The instructions and figures
appear on the right. Click a figure to enlarge it, then click again
to return to the text. Use the arrows below a figure to browse the
other illustrations in the chapter.

In the main window, check the workspace below the tab strip. Relative
paths start in this folder. Below the editor, check the mode on the
left and the model on the right. When you submit a task, tool requests
and results appear in the conversation. You can switch to another tab
while the task runs.

========  =================================================================
File      Start or open a chat, open Markdown, choose a folder or exit.
Edit      Undo, cut, copy, paste, delete, select all or find text.
View      Show the navigation pane, set colors, focus the editor or move
          between tabs.
Chat      Ask a side question, mark a chat, stop or resume a task, inspect
          permissions or copy a reply.
Tools     Configure models, SSH, input priorities, backups and logs.
Help      Read Getting started, review shortcuts or check for updates.
========  =================================================================

Choose **Tools > Settings**. Options take effect as you change them.
Addresses and times apply once they are complete and valid. The asterisk
beside **Language** indicates that changing it requires a restart. You
can follow Windows or choose Chinese or English.

2.5 Checking for updates
~~~~~~~~~~~~~~~~~~~~~~~~

By default, yaca checks for a stable release on the first launch each
day. **Help > Software updates** shows the installed version and source.
Opening this page retrieves recent releases from GitHub. Previews have
a separate label. You can turn off the daily check or use **Check now**
to refresh the list. Local models still work when GitHub is unavailable.

.. image:: docs/images/en/updates.png
   :alt: Software updates with automatic checks disabled
   :align: center

yaca only checks for new versions and notifies you. It never downloads,
installs or replaces files automatically. To update, click **Open GitHub**
and download ``yaca.exe`` in your browser. Check its SHA-256 against
the release notes, close yaca, back up ``__yaca__`` and manually
replace ``yaca.exe``.


3. Connecting a model
---------------------

3.1 Connection details
~~~~~~~~~~~~~~~~~~~~~~

Click **Connect model** or press ``Ctrl+,``. If you try to send a
message before configuring a model, yaca asks whether to open settings.
Your draft remains in the editor. Send it after configuring the model.

1. Choose a preset for DeepSeek, MiMo, GPT, Claude, Gemini, Grok,
   MiniMax, GLM, Qwen or Kimi. For a local model or another compatible
   service, choose **Custom**.
2. Check the protocol, endpoint and model. You can change the example
   model to one available to your account. Enter the full API path
   for a custom service.
3. Enter your API key if required. Switching presets keeps keys separate.
4. Click **Test connection**. Check the green light and time, then
   return to the chat and send your message.

For DeepSeek, use ``https://api.deepseek.com/chat/completions``.
If you enter only its official host, yaca fills in the API path.
For a custom gateway, use the endpoint supplied by its operator.

=========================  =================================================
Protocol                   Example endpoint
=========================  =================================================
OpenAI Chat Completions    ``https://api.openai.com/v1/chat/completions``
Anthropic Messages         ``https://api.anthropic.com/v1/messages``
=========================  =================================================

.. image:: docs/images/en/connection.png
   :alt: A successful connection test using the example local service
   :align: center

The address ``127.0.0.1`` in the example refers to the computer running
yaca. If your model runs elsewhere, enter the other computer's host name
or IP address and check its port and API path. ``local-chat`` is an
example model name.

A test sends one short message. A green light indicates a reply.
The number is the round-trip time in milliseconds. Slower replies
appear in orange. A failed test shows an error. You can also test
from the connection list or beside the model name in a chat. To check
tool support, try reading the sample log in section 4.

   **Caution**  The model service receives conversation text, system
   information, project instructions and tool results. Check the endpoint
   and the contents of the files before working with customer records
   or credentials.

3.2 Switching between connections
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Choose **Tools > Model connections** from the menu. Each connection
has its own model name, endpoint, key, token limits, timeout and proxy.

1. Click **Add**, or select a row and click **Edit**. Enter the details
   in its tab. Return to **Model connections** to see the updated row.
2. Drag the preferred connection to the top. You can also use **Move up**
   and **Move down**.
3. Start a chat and check the model name next to **Send**.

.. image:: docs/images/en/connections.png
   :alt: The second row is selected while local-chat remains first
   :align: center

Here ``lab-chat`` is selected. This order keeps ``local-chat``
as the default for new conversations. To change the model in just one
chat, use the list beside **Send**. A connection failure does not
forward your conversation to another service.

   **Caution**  A running task keeps its original connection. If you
   continue a chat after switching services, the new service receives
   the history needed for your next request. Open a new Start tab for
   an empty conversation.

3.3 Connection options
~~~~~~~~~~~~~~~~~~~~~~

===============  ===========================================================
Setting          Description
===============  ===========================================================
Context length   The number of tokens the model can process at once.
                 Set this to the model's capacity. The default is 128000.
Max output       Token limit for a single reply. With 0, the OpenAI
                 protocol uses the server default and the Anthropic
                 protocol uses 8192.
Timeout          Seconds to wait for a response. The default is 300.
HTTP proxy       For example, ``127.0.0.1:7890``. Leave blank to connect
                 directly.
===============  ===========================================================


4. Checking a backup log
------------------------

4.1 Choose a workspace
~~~~~~~~~~~~~~~~~~~~~~

Create a file named ``backup.log`` in an empty folder. Use Notepad to
save these three lines. The archive path is part of the sample text.
You need not create the archive or its folder.

.. code:: text

   08:30:00  INFO   Backup started
   08:30:04  ERROR  Access denied: D:\Archive\orders.zip
   08:30:05  INFO   Backup stopped

Click **Workspace**. Expand the folders in the tree, or enter the
full path and click **Go**. Check the list on the right, then click
**Use this folder**. While a folder loads, you can switch tabs or
choose another path. This example uses ``C:\YacaSample``.

.. image:: docs/images/en/workspace.png
   :alt: Workspace tree and the sample log
   :align: center

You can also drop a folder onto ``yaca.exe`` or supply its path
on the command line.

.. code:: bat

   yaca.exe "C:\YacaSample"

With no folder specified, yaca uses the last workspace, or your profile
folder if that workspace is unavailable. Changing the workspace after
exchanging messages starts a new conversation.

4.2 Read the log
~~~~~~~~~~~~~~~~

Click **R** below the editor. When the button expands to **Readonly**,
enter the following request and click **Send**.

   Read backup.log. Why did the backup fail?

The answer appears as it arrives. Lines beginning with ``»`` identify
tool calls. Find ``read``, check the file name and examine the lines
underneath. The main window in section 1 shows this step.

Line 2 tells you when access was denied and names the file. Line 3
shows that the job stopped a second later. The log does not identify
the account running the backup. You can ask about that distinction
before checking the system settings.

4.3 Ask a side question
~~~~~~~~~~~~~~~~~~~~~~~

In the main editor, type ``.ask``, a space and your question, then
press ``Enter``. You can also press ``Ctrl+J`` to ask in a separate
window.

.. code:: text

   .ask I can create files in that folder. Why did the backup fail?

.. image:: docs/images/en/question.png
   :alt: A side question about account and file permissions
   :align: center

A side question uses recent conversation text and excerpts from tool
results. It can run alongside the main task without calling tools or
redirecting that task. Each question stands alone. The model service
still receives the question and its context.

Stopping a side question or closing its window affects only that question.
The exchange is not saved to the conversation file. To keep an answer,
click **Copy reply** before closing the window or asking again.

4.4 Review a file change
~~~~~~~~~~~~~~~~~~~~~~~~

Wait for the current task to finish. Click **S** to switch to **STD**,
then send the following request in the main window.

   Save the diagnosis as summary.txt in this folder.

.. image:: docs/images/en/approval.png
   :alt: The proposed file name, workspace and full text of summary.txt
   :align: center

Check the workspace, file name and proposed contents. Click **Deny** if
you only want to try the approval process. To keep the report, click
**Allow** and open ``summary.txt`` in Notepad to verify the result.
You can then select **Readonly** again.


5. Permissions and approval
---------------------------

5.1 Choose a mode
~~~~~~~~~~~~~~~~~

The active mode appears in full below the editor. The other three
buttons show their initials. Click a button or send its command as
a separate message.

========  ============  =============  =====================================
Button    Mode          Command        Tool access
========  ============  =============  =====================================
**S**     **Std**       ``.std``       Read the workspace. Ask before making
                                       changes, running commands or
                                       accessing files outside it.
**R**     **Readonly**  ``.readonly``  List, read and search only within
                                       the workspace.
**Y**     **Yolo**      ``.yolo``      Allow all tools, including deletion,
                                       commands and outside access. Asks for
                                       confirmation by default.
**U**     **User**      ``.user``      Apply your rules and instructions
                                       from section 5.2.
========  ============  =============  =====================================

You can switch modes during a task. The new rules immediately apply to
actions that have yet to start. The next model request includes the
updated instructions and tools. An action in progress may still finish.

Click **Settings** on the tab strip and use **Mode order** to arrange
the buttons. **Default for new chats** is a separate setting, initially
**Std**. It applies both when you start a chat and when you reopen one.

**Confirm before switching to Yolo** is on by default in **Settings**.
Turning it off allows all tools as soon as you switch to Yolo. Choose
the Windows account carefully.

Choose **Chat > Permissions** to see the workspace and active rules.
These rules govern tool use. yaca still connects to the model and writes
settings and chats to ``__yaca__``. The shield on the tab strip shows
Windows privileges for the whole program.

5.2 Configure User mode
~~~~~~~~~~~~~~~~~~~~~~~

.. image:: docs/images/en/settings.png
   :alt: Default mode, PowerShell tools and User rules
   :align: center

Click **Settings** on the tab strip. Under **User mode**, set each rule
to **Allowed**, **Ask each time** or **Blocked**. For log analysis, you
might use the settings shown above. They allow reads, ask before writes
and block deletion, commands, Lua and access outside the workspace.

A rename needs both write and delete permission. Paths through links
inside the workspace also require outside access. The stricter rule
applies in each case. The example above therefore blocks renames.

Use **Additional instructions** for preferences such as “Explain each
change before making it.” These instructions apply only in **User** mode
and cannot grant tools. Return to the chat and click **U**. Choose
**Chat > Permissions** to review the active rules.

In an approval dialog, **Allow** covers only the displayed action.
**Deny** or closing the dialog skips it. Repeating an action three or
more times in succession requires individual confirmation.

5.3 Windows account permissions
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

A shield appears on the right of the tab strip only when yaca is
running as administrator. Windows checks file and service access even
when you approve a tool.

To elevate, wait for all tasks to finish. Choose **Tools > Request
administrator privileges** and follow the Windows prompt. The command
is disabled if yaca is already elevated. Cancelling leaves the original
window open. A restart reopens the selected workspace and saved chat.
It does not replay commands. Other tabs, drafts, side questions and
incomplete settings close.

   **Warning**  The workspace is the starting point for relative paths.
   Commands and Lua scripts can reach other locations accessible to your
   account. Lua scripts can run system commands. When working as an
   administrator, review and approve actions individually.


6. Files and commands
---------------------

6.1 File tools
~~~~~~~~~~~~~~

You can refer to files by name and specify line numbers in your request.
Relative paths refer to the workspace.

===========================  ===============================================
Tool                         Purpose
===========================  ===============================================
``list``                     List names, sizes and modification times.
``read``                     Read numbered lines of text. You can specify
                             the starting line for a large file.
``search``                   Find files by name or search their contents.
                             Content searches skip files over 2 MiB.
``write``, ``edit``          Create or overwrite files, or replace text.
``rename``, ``delete``       Rename, move or delete files and empty folders.
===========================  ===============================================

If a search misses a large log, name the file and ask yaca to read it
from a particular line. Back up the original before approving a change
you may need to undo.

6.2 Command Prompt and PowerShell
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

``exec`` runs a command through the Windows command interpreter, usually
``cmd.exe``. For example, you can ask yaca to run ``ver`` to check the
Windows version. Commands run in the background without interactive
input. Avoid programs that wait for a password or a response to a prompt.

In **Settings**, **Offer and prefer PowerShell or pwsh when available**
is on by default. yaca offers the installed tools, preferring
``pwsh.exe``, then ``powershell.exe``. The regular ``cmd.exe`` tool is
still available. Turning the option off hides the dedicated tools.
Installed programs can still be called explicitly from a command.

On systems with ``where``, ask yaca to run these commands separately to
find the two executables.

.. code:: bat

   where powershell.exe
   where pwsh.exe

Use the command that matches the available program to check its version.
The first runs Windows PowerShell. The second runs PowerShell 7 or
another version that provides ``pwsh.exe``.

.. code:: bat

   powershell.exe -NoProfile -NonInteractive -Command "(Get-Host).Version"
   pwsh.exe -NoProfile -NonInteractive -Command "(Get-Host).Version"

If ``where`` is unavailable or the program is outside ``PATH``, you can
specify its full path. Both programs use the command approval category.
Older releases may support a different set of commands and parameters.

6.3 Built-in Lua
~~~~~~~~~~~~~~~~

The ``lua`` tool uses the built-in Lua 5.5 interpreter for calculations,
text processing and file operations. Lua shares the Shell permission
with commands. In **Std** mode, review the full script in the approval
dialog before it runs.

6.4 Built-in SSH
~~~~~~~~~~~~~~~~

Choose **Tools > SSH connection** from the menu. Enter the address, port and
user name for one host. Give the host a short alias such as
``backup-01``. Use letters, digits, periods, hyphens or underscores.

Verify the host key fingerprint with the server administrator and enter
the full value beginning with ``SHA256:``. If the key differs, yaca
disconnects before sending authentication material.

For password authentication, leave the key path blank. For RSA, enter
the absolute path to the PEM private key. Passwords and passphrases
last only until exit. Enter them again after changing the target or
user. Clear the host to disable SSH.

.. image:: docs/images/en/ssh.png
   :alt: SSH host, fingerprint, private key and temporary password fields
   :align: center

Once configured, you can ask the ``ssh`` tool to run a noninteractive
command. For example, if the host provides ``hostname``, you can check
the destination with this request.

   Run hostname on backup-01 and report the host name it returns.

The tool accepts only the configured alias. SSH, PowerShell and Lua
share the **Shell and Lua** rule. None is available in **Readonly**.
You do not need a separate ``ssh.exe``.

   **Caution**  Remote output is sent to the model and saved in the
   conversation. A remote command may keep running after disconnection.


7. Conversations and tasks
--------------------------

7.1 Sending messages during a task
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Tasks can run in separate tabs at the same time. Switching tabs lets
the reply continue. When a background task needs your approval, its
tab shows **Approval needed**. Select that tab to review the action.
**Stop** affects only the current chat.

Sending a message while idle starts a task. During a task the send
action determines when the model receives the message.

===============  ========  =================================================
Default key      Action    Effect
===============  ========  =================================================
``Enter``        Guide     Add the instruction to the next request without
                           interrupting the current step.
``Ctrl+Enter``   Insert    Interrupt the request or a cancellable tool and
                           send the new message immediately.
``Alt+Enter``    Queue     Send after the current task, in arrival order.
===============  ========  =================================================

While yaca is checking several logs, use **Guide** for “Check only
today’s entries”, **Insert** for “Stop searching and inspect that error
first”, or **Queue** for “Write a summary when the checks are done”.

Click **Settings** on the tab strip, then **Send priority**. Drag the
rows or use ``Ctrl+Up`` and ``Ctrl+Down``.

.. image:: docs/images/en/priorities.png
   :alt: Send action order and Enter behavior
   :align: center

**Send** always uses the first action. Select **Swap Enter and
Shift+Enter** to use ``Enter`` for a line break and ``Shift+Enter``
for the first action. The second and third actions keep ``Ctrl+Enter``
and ``Alt+Enter`` respectively.

The status line shows the number of pending messages. Once a message
enters the conversation, the action appears beside **You**. For a
separate question, see section 4.3.

Click **Stop** or press ``Esc`` to stop the task. Pending messages
return to the editor. Completed changes remain in effect. On older
systems, other processes started by a command may still be running.

7.2 Find and resume a conversation
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Choose **All chats** or press ``Ctrl+O`` to search by part of a title
or path, or by a complete reference number. Each row shows the title,
time, XML file size and workspace. Select the conversation and click
**Open**. If it is already open, yaca switches to its existing tab,
preserving your draft and reading position.

.. image:: docs/images/en/history.png
   :alt: Finding the earlier log investigation by searching for backup
   :align: center

When two titles look alike, select a row and check the full reference
and workspace below the list. Moving or renaming the XML file changes
its reference.

After an interruption or a step limit, choose **Chat > Resume task** if
the last item is your message or a tool result. The model continues
from the saved history without replaying old commands. Check the mode
and workspace before resuming. If an action has no recorded result,
check whether it took effect first.

On another computer, yaca asks before using the current folder in
place of an unavailable workspace. Even when the drive letter and path
match, check that the folder contains the intended files.

7.3 Mark and manage conversations
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Open a chat you need to follow up and press ``Ctrl+D``. Its title
appears under **Marked chats**. Press the keys again to remove the
mark. Marking does not duplicate the XML. In **Tools > Settings**,
set **Recent chats** to a number between 1 and 100. The default is 12.
This limit affects only the list. Older chats remain available.

Each row shows task status, last update time, XML size and backup
status. If a task is waiting for approval, open it, check the action
and allow or deny it. “Paused” means the last record can be sent back
to the model for a decision.

Right-click a row to copy the title, last reply, reference, XML path
or workspace path. **Open XML** displays the source file in Notepad.
**Show XML in Explorer** selects the file in its folder. Avoid editing
a conversation file while it is open in yaca.

7.4 Copy, compact or delete
~~~~~~~~~~~~~~~~~~~~~~~~~~~

**Chat > Copy last reply** copies the last reply in its original Markdown
form. To copy just part of the displayed text, select it and press
``Ctrl+C``.

For long conversations, yaca sends a summary of earlier messages to
the model. Choose **Chat > Compact context** to create one manually.
The original messages remain in the XML file.

To delete a saved conversation, select its title in **All chats**,
click **Delete** and confirm. Changes to files and the system remain in
effect.

7.5 Reading Markdown
~~~~~~~~~~~~~~~~~~~~

Choose **Chat > View last reply** to read the reply in a separate
tab. To open a local document, choose **File > Open Markdown file**
or press ``Ctrl+M``. You can also drop a ``.md`` file onto ``yaca.exe``
or supply its path at startup. Use a UTF-8 or local ANSI text file up
to 2 MiB.

.. code:: bat

   yaca.exe "C:\YacaSample\backup.md"

.. image:: docs/images/en/markdown.png
   :alt: A monochrome Markdown document with a table, tasks and a quote
   :align: center

The viewer uses monochrome typography. Use **Show source** to inspect
the markup or **Copy source** to copy the entire text. Documents stay
local. Images are represented by descriptions and addresses, without
fetching external content.


8. Appearance and keyboard shortcuts
------------------------------------

8.1 Colors and animation
~~~~~~~~~~~~~~~~~~~~~~~~

Choose **View > Appearance**. By default, yaca switches to light
colors at ``07:15`` and dark colors at ``18:45``, using the local clock.
You can change both times. The light interval can span midnight.
Choose **Light** or **Dark** for a fixed appearance. The change takes
effect immediately.

.. image:: docs/images/en/appearance.png
   :alt: Color mode, switching times and icon animation
   :align: center

The satellite orbits once at startup. The icon responds to typing
and incoming replies. Its usual blue briefly changes to orange for
approval, red for errors or gray for a missing connection. On older
systems or remote desktops, you can clear **Animate the yaca icon**.
Windows high contrast takes precedence. Window frames, menus and
scroll bars follow Windows settings.

In a conversation, tools appear in purple, paths in blue and timestamps
in dark gold. Success, warning and error labels use green, orange and
red. Pending items use a yellow highlight. Text labels remain visible.

.. image:: docs/images/en/dark.png
   :alt: Task, log severity labels and tool outcome in the dark theme
   :align: center

8.2 Keyboard shortcuts
~~~~~~~~~~~~~~~~~~~~~~

Press ``F1`` to search **Getting started** by chapter or text.
``Ctrl+F1`` opens the shortcut list with your current send priorities.

===================  =======================================================
``Ctrl+N``           Open a new Start tab, also available with ``Ctrl+T``
``Ctrl+W``           Close the current tab
``Ctrl+Tab``         Next tab
``Ctrl+Shift+Tab``   Previous tab
``Ctrl+1`` to ``8``  Select tabs 1 through 8
``Ctrl+9``           Select the last tab
``Ctrl+O``           Find and open a conversation
``Ctrl+Shift+O``     Choose a workspace
``Ctrl+,``           Open model and connection settings
``Ctrl+L``           Focus the task editor
``Ctrl+J``           Open a side question
``Ctrl+M``           Open a Markdown file
``Enter``            First send priority by default, see section 7
``Ctrl+Enter``       Second send priority
``Alt+Enter``        Third send priority
``Shift+Enter``      Line break by default, first action when swapped
``Esc``              Stop the current task or close a utility tab
``Ctrl+Shift+C``     Copy the last reply
``Ctrl+D``           Mark or unmark a chat
``Ctrl+F``           Find text. Press ``F3`` for the next match
``Ctrl+B``           Show or hide the navigation pane
``F1``               Open Getting started
``Ctrl+F1``          Show keyboard shortcuts
===================  =======================================================


8.3 Entering commands
~~~~~~~~~~~~~~~~~~~~~

Type ``.`` at the start of the editor. Keep typing to narrow the list.
Select a command with the arrow keys, press ``Tab`` to complete it or
``Esc`` to dismiss the list. In **Settings**, **Command prefix** also
accepts ``/``, ``?``, ``:``, ``!`` and ``#``. The examples use the
default period.

==========================  ==============================================
``.ask``                    Add a space and a question. ``/btw`` also works.
``.std``, ``.readonly``     Switch to standard or read-only mode
``.yolo``, ``.user``        Switch to Yolo or User mode
``.new``, ``.recent``       Start a chat or open the chat list
``.workspace``              Choose a workspace
``.settings``, ``.model``   Open settings or the model connection list
``.help``, ``.keys``        Open Getting started or keyboard shortcuts
``.compact``                Compact the current conversation
``.resume``, ``.stop``      Resume or stop a task
==========================  ==============================================


9. Portable data and project instructions
-----------------------------------------

9.1 The data folder
~~~~~~~~~~~~~~~~~~~

Choose **File > Open data folder** to see the files in ``__yaca__``.

=========================  =================================================
``__yaca__\config.ini``    Connection, permission level, language,
                           appearance and last workspace
``__yaca__\CONTEXT``       One XML file per chat, organized by workspace
``__yaca__\Archive``       Older files archived with your confirmation
``__yaca__\LOG``           Activity logs grouped by time or size
``__yaca__\AGENTS.md``     Optional instructions for all workspaces
=========================  =================================================

For a workspace at ``C:\Logs``, the XML files are in
``__yaca__\CONTEXT\C\Logs``. A share at ``\\server\share`` maps to
``CONTEXT\UNC\server\share``. Preserve the filenames and folder structure.
yaca can read the main messages and tool results of a ``0.1.0`` chat.
Continuing it creates a new file. Each XML file is limited to 32 MiB.
Start a new conversation as you approach the limit. Compacting the
model context preserves the original messages.

The instructions in ``__yaca__\AGENTS.md`` apply to every workspace.
In the current workspace, yaca also looks for ``AGENTS.md``, ``CLAUDE.md``
and ``YACA.md`` in that order. It reads the first available project file.
Review these files before working on an unfamiliar project.

9.2 Archiving and moving data
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

If yaca reports an incompatible format at startup, review the listed
items before choosing how to proceed.

- **Yes** moves the listed items into a separate folder under
  ``Archive`` and recreates the required files. Archived data is not
  imported automatically.
- **No** exits without changing the files. You can back up the data
  and move the conflicting items before starting again.

To transfer settings and chats to another computer, copy ``__yaca__``
alongside the executable. To uninstall, exit and delete the program.
Back up any data you need before removing the data folder.

   **Warning**  Both ``config.ini`` and archived settings may contain
   plain-text API keys. Chats can include command output and file
   contents. Remove private data before handing the drive to anyone else.


9.3 Backing up conversations
~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Before moving the program to another computer, you can make a separate
copy of the conversations. Backups are off by default.

1. Choose **Tools > Backup and logs**. Enter a full **Backup folder**
   path or click **Browse** to select a folder. The default destination
   is ``C:\YACABAK``.
2. Select **Back up conversation XML when a task ends**. yaca first
   checks existing copies. On first use, most rows will show
   “Not backed up”.
3. Click **Back up all**. To copy just one conversation, select it and
   click **Back up selected**. You can work in other tabs during a copy.
4. Click **Check status**. When the required rows show “Synced”, click
   **Open backup folder** to inspect the files. Wait for copying to
   finish before disconnecting removable media.

.. image:: docs/images/en/storage.png
   :alt: Backup and logs with automatic backups still off
   :align: center

================  =========================================================
Untracked         Backups are off. Previous copies remain in place.
Not backed up     No copy was found at this destination.
Working           A check or copy is in progress.
Synced            The files matched byte for byte at the last check.
Outdated          The source changed or the copy differs. Check the files
                  before backing up again.
Failed            Check the folder, permissions, free space and drive.
================  =========================================================

Windows running the same copy on one computer share a backup folder.
Different program folders and computers have separate subfolders at the
destination. Use the instance path shown on this page. The backup holds
the latest XML in its original ``CONTEXT`` hierarchy. A new copy replaces
the previous one. Deleting a chat leaves its backup intact.

To restore a conversation, exit all windows using this data folder.
Copy the XML from the backup's ``CONTEXT`` folder to the same relative
location under ``__yaca__\CONTEXT``. Move any existing file with the
same name to a safe location first. Restart yaca, press ``Ctrl+O``
and check the conversation.

   **Caution**  The backup excludes model settings, activity logs and
   workspace files. A conversation can contain code, logs and tool
   results. Limit access to the backup folder accordingly.

9.4 Activity logs
~~~~~~~~~~~~~~~~~

Logging is on by default. yaca appends records to text files in
``__yaca__\LOG``. Choose **Tools > Backup and logs**, click
**Open log folder** and open the relevant ``.txt`` file in Notepad.

Each line gives the local time, event name and conversation reference.
A dash means there is no associated chat. Copy the reference from the
chat's shortcut menu to find related events. Logs omit message text,
credentials and command contents.

A new file starts daily by default. Choose **Hourly** under **Rotation**
to start a file each hour. **By size** lets you specify a file size
limit, initially 4 MB. Old files remain on disk. Check free space
periodically.


10. Troubleshooting
-------------------

============================  ==============================================
Symptom                       What to check
============================  ==============================================
Model required                Enter the endpoint, model and any required key.
                              Return to the chat and send the message again.
``HTTP 401``                  Check that the key is valid for this service.
``HTTP 404``                  Check the full API path against section 3.
``cannot resolve``            Check the host name, DNS and proxy settings.
``cannot connect``            Check the port, the service and any proxy.
                              For a remote model, check the host address.
``certificate check failed``  Check the system clock and server certificate.
Unable to change files        Check that the model supports tool calls,
                              the mode permits writing and your Windows
                              account can write to the folder.
PowerShell not found          Try both names in section 6. If neither is
                              available, use existing Windows commands
                              or the built-in Lua interpreter.
Model did not change          Use the list beside **Send**. An active task
                              keeps the model it started with.
SSH tool unavailable          Check the mode, alias and fingerprint. If
                              using a password, enter it after each launch.
Settings or chats not saved   Check write access, free space and XML size.
                              If another window changed the file, keep a
                              copy of your draft before reopening it.
============================  ==============================================


11. Building from source
------------------------

On Windows, install Git for Windows, the MSYS2 packages
``mingw-w64-i686-gcc`` and ``mingw-w64-i686-binutils``, and a Lua 5.5
interpreter. Run the following commands in the repository root.

.. code:: bat

   lua55 tools\build.lua
   build\host\lua.exe test\run.lua

The first command produces ``build\out\yaca.exe``. The second runs
the unit tests. Run ``lua55 tools\build.lua dist``
to check the version and stage ``build\release\v1.0.0\yaca.exe``.
See ``.develope-docs\BUILD.md`` in the source tree for details.


12. License
-----------

yaca is free software distributed under the GNU General Public License
version 3. See `LICENSE <LICENSE>`__ for the full text and
`THIRD_PARTY_NOTICES <THIRD_PARTY_NOTICES.rst>`__ for third-party
components.

Project home: https://github.com/Water-Run/yaca
