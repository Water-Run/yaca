yaca 1.0.0
==========

.. image:: logo.svg
   :alt: yaca logo
   :width: 144
   :align: right

**Yet Another Coding Agent**, a portable AI agent for Windows.

:Status:    Development version, not yet released.
            Target qualification pending.
:Platforms: Windows XP SP3 through Windows 11 (design target), x86 and x64
:License:   GNU General Public License v3.0
:Copyright: © 2026 WaterRun

English | `简体中文 <README-zh.rst>`__

.. contents:: Contents
   :depth: 1
   :local:


1. About
--------

yaca, short for Yet Another Coding Agent, is a general-purpose AI agent
with a traditional Windows interface. Like Lua, yaca is designed to be
simple and lightweight. A single file of about 13 MB contains the
program, Lua 5.5.1 and the illustrated guide. Put ``yaca.exe`` on a PC
or a USB drive and double-click it to run. No installation is required.

The design spans Windows XP SP3 through Windows 11. On an older computer,
the built-in file tools and Lua let you examine logs without installing
a separate scripting environment.

You can use yaca for extended software development, but its most common
use is on-site troubleshooting and repair. Carry it on a USB drive to
the computer you need to check. If a backup stops halfway through, for
example, you can ask yaca to find the affected file in the log, check
the task account and permissions, and verify the repair in the same chat.

The model proposes actions. The active permission mode determines
which ones yaca can carry out, which require your approval and which
are blocked. yaca returns the results to the model.

.. image:: docs/images/en/main.png
   :alt: Checking a backup log in read-only mode on Windows 11
   :align: center

To try yaca, connect a model as described in section 3, then follow
the backup example in section 4. Stop after section 4.2 for a read-only
test. The screenshots show Windows 11 with a local test service.


2. Requirements and installation
--------------------------------

2.1 What you need
~~~~~~~~~~~~~~~~~

=============  =============================================================
Windows        One program for 32-bit and 64-bit Windows. Windows XP SP3
               and Windows 7 SP1 have not been tested on hardware.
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

Older Windows versions need no separate HTTPS component. yaca uses its
own TLS implementation and root certificates. Check the system clock
before connecting. On a small display, press ``Ctrl+B`` to hide navigation.
Scroll through the settings if a page does not fit.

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

On the **New chat** page, type a task or click an example and edit it.
When you send the first message, this tab becomes the conversation.

.. image:: docs/images/en/start.png
   :alt: New chat tab with the workspace, examples and task editor
   :align: center

Click **+** or press ``Ctrl+T`` to start a new conversation. The arrow
beside **+** opens **All chats**, **Workspaces**, **Settings** and other
pages. Each chat keeps its own workspace, draft, mode, model choice
and reasoning level.

Click **+** below the editor and choose **Insert file path**.
You can also drop files into the editor or copy files in
Explorer and press ``Ctrl+V``. Only quoted paths are inserted at the caret.
To read a file the model must use a tool under the current permissions.

Choose **Attach image** from the same **+** menu to select a
PNG or JPEG file. Press ``Ctrl+V`` to paste a screenshot. Click a thumbnail
to enlarge it or the adjacent cross to remove it. Send pictures alone or
with a question. Select a model that accepts pictures. You can attach up
to four pictures of at most 4 MiB each, with an 8 MiB total including
queued pictures. Side questions accept text only.

   **Caution**  Pictures go to the selected service and are stored in the
   conversation XML and its backups. Later requests may include them.
   Review the picture and any file metadata before sending.

Use the horizontal scroll bar or hold ``Shift`` and turn the mouse wheel
to read a wide table. Replies continue to arrive while you read earlier
messages. Click the down arrow to return to the end.

Point to a conversation to mark or unmark it with the bookmark icon.
The three dots open its menu without switching conversations.
Each entry shows the workspace on a separate line. To reorder marked
chats, drag an entry or press ``Ctrl+Up`` or ``Ctrl+Down``.
In a filtered list, hidden entries keep their positions. The order
is saved when you move an entry.

**Recent and marked** lists each chat once, with marked entries first.
Other entries follow in order of recent activity. The workspace tree
below it shows drive letters and folder names. Point to a node for
the full path and details. Click a heading to fold its section.
Click the arrow in a square to open a full list. Drag a divider to
adjust the width or recent list height. Press ``Ctrl+B`` to hide or
show the pane. It folds away on narrow windows.

Drag a tab by its title. Release it in the gap between the other tabs.
Press ``Esc`` to cancel.
You can also move the current tab with ``Ctrl+Shift+PgUp`` or
``Ctrl+Shift+PgDn``. Click **×** or press ``Ctrl+W`` to close a tab.
Saved conversations remain available. Stop a running task before
closing its tab. Closing the last tab opens a new chat.

While yaca reads a large collection, the welcome page shows the number
of conversations checked. You can start typing during the scan.

Minimizing keeps the window on the taskbar. By default the tray icon
is off and closing the window exits yaca. To work in the background,
open **Settings > General**. Select **Show yaca in the notification
area**, then **Minimize to the notification area** under **On close**.
Click the icon to restore the window. Right-click it to open a marked
or recent chat, workspaces, connections or settings. If the tray is
unavailable, the window stays on the taskbar. Tasks continue and wait
for any approval.
Choose **File > Exit** to quit. **Ask before exiting** adds a prompt
even when there are no drafts or running tasks. **File > Restart
application** checks pending work and reopens the current saved chat.

2.4 Finding your way around
~~~~~~~~~~~~~~~~~~~~~~~~~~~

Press ``F1`` to open **Getting started**. The contents continue from
**Basics** to **Advanced**. Scroll at the end of a chapter to continue.
Search covers both sections. Basics includes illustrated instructions
and exercises. Advanced describes settings, conversations, tools and
models. Instructions and figures
appear on the right. Click a figure to enlarge it. Click **Zoom out**
or press ``Esc`` to return to your reading position. **Previous** and
**Next** at the bottom follow the order of the list on the left.

In the main window, check the workspace below the tab strip. Relative
paths start in this folder. Below the editor, check the mode on the
left and the model on the right. When you submit a task, tool requests
and results appear in the conversation. You can switch to another tab
while the task runs.

========  =================================================================
File      Start or open a chat, choose a workspace, restart or exit.
Edit      Undo, cut, copy, paste, delete, select all or find text.
View      Show the navigation pane, focus the editor or switch tabs.
Chat      Ask a side question, mark a chat, stop or resume a task, inspect
          permissions or copy a reply.
Tools     Open Markdown, the editor, Lua, ZIP, Git or remote connections.
Settings  Configure models, appearance, permissions, input, SSH and backups.
Help      Read Getting started, review shortcuts or check for updates.
========  =================================================================

Choose **Settings > General** or click the settings icon at the right
of the tab strip. Choose a category at the top of the page. A narrow
window offers a drop-down list. Changes take effect immediately.
Addresses and times apply once they are complete and valid.

.. image:: docs/images/en/general.png
   :alt: General preferences for language, time, date and navigation
   :align: center

For **Language**, choose **Windows language**, **简体中文** or
**English**. An asterisk indicates that a restart is required.
Choose a 24-hour clock or a 12-hour clock with AM and PM. Check
the sample date and time. Display changes leave stored times intact.

Use the arrows beside a number to adjust it. The curved arrow restores
its default. Invalid input shows the range and keeps the last valid
value. Choose **Settings > Open configuration file** to view
``__yaca__\config.ini`` in its own built-in editor tab. Other drafts
stay open. The editor checks the format before saving. If the file has
changed elsewhere, compare the changes before reloading. Keep keys private.

2.5 Checking for updates
~~~~~~~~~~~~~~~~~~~~~~~~

By default, yaca checks for a stable release at startup.
**Help > Check for available updates** shows the packaging time and
recent releases. Dates are local. The page compares the newest publication
with your build and labels previews separately. Turn off the startup
check or use **Check now** to refresh the list. Local models still work
when GitHub is unavailable. The **Help** menu also provides links to
the repository and the issue tracker.

.. image:: docs/images/en/updates.png
   :alt: Available updates with automatic checks disabled
   :align: center

yaca only checks for new versions and notifies you. It never downloads,
installs or replaces files automatically. Click **Open GitHub Releases**
and download ``yaca.exe`` in your browser. Check its SHA-256 against
the release notes, close yaca, back up ``__yaca__`` and manually
replace ``yaca.exe``.


3. Connecting a model
---------------------

3.1 Connection details
~~~~~~~~~~~~~~~~~~~~~~

Choose **Settings > Model connections** or press ``Ctrl+,``. The list
shows your existing connections. Click **Add** beside the plus sign to
choose a service. On first use, **Connect model** opens the same list.
If you send a message before setting up a connection, yaca asks whether
to open the list. Your draft stays in the editor until you send it again.

.. image:: docs/images/en/providers.png
   :alt: Choose a provider by its icon or select Custom
   :align: center

Each card shows a representative model. **Poe** and **Alibaba Cloud
Bailian** offer models from several providers. **Qwen** lists the
Qwen family. Choose the **Service region** that issued your key.
For Qwen and Bailian, use the original Beijing address or select a region
and enter your **Workspace ID**. MiniMax, GLM and Kimi offer mainland
China and international endpoints. Kimi K2.8 Preview uses a Kimi Code
key and the model ID ``kimi-for-coding``. Enter a new key after changing
hosts. Model availability depends on your region and account.

In longer lists, enter a publisher or part of a name in **Filter models**.
Filtering keeps your selection until you choose another model. The Poe
preset uses its public model inventory. **Check access** means that Poe
lists tools but does not specify the compatible endpoint. Verify the
connection and tool support before starting a task.

1. Click the provider icon. For example, click **DeepSeek**.
2. Select an available **Model name**. If your model is missing,
   choose **Other model** and enter the name supplied by the provider.
3. Set **Default reasoning** and **Key storage**. Enter the API key.
   A preset supplies the protocol and endpoint. For a local server
   or a gateway provided by your organization, choose **Custom**.
4. Click **Test connection**. Green indicates a reply.
   Point to the button to see the round-trip time. To check tool
   support, try reading the sample log in section 4.

5. Click **Save**. The back button at the top right returns to the list
   when editing a connection, or to service selection when adding one.
   Switching tabs hides any key or password you revealed.

.. image:: docs/images/en/connection.png
   :alt: Choose a DeepSeek model with Windows protection selected
   :align: center

**For one computer**, use **Windows protection**. This is the default
when available to your Windows account. On another computer or under
a different account, you may need to enter the API key again.

**For a USB drive**, use **Password encryption**. Enter the key and
type a password of 3 to 36 characters twice on the same page. Supply
an optional hint and click **Save** to encrypt the key. Use the eye
button to check one password field.
After restarting yaca, enter the password the first time you use this
connection. You can retry or cancel without sending a model request.
This is the default when Windows protection is unavailable.

   **Caution**  Hints are stored in plain text. Omit passwords and API
   keys. The password is not saved. If you forget it, obtain a usable
   key from the provider and choose **Replace key**.

**Plain text (not recommended)** allows you to carry or edit a key
directly in ``__yaca__\config.ini``. Anyone who can read that file
can use the key. Existing plain-text connections remain unchanged.
Choose **Edit** in **Model connections** to change protection. Check
older backups and archives for unprotected copies as well.

Custom services require the complete endpoint. Leave the key blank
for local services that do not require one. ``127.0.0.1`` refers to
the computer running yaca. To use a server on another computer, enter
its host name or IP address and check its port and API path.

=========================  =================================================
Protocol                   Example endpoint
=========================  =================================================
OpenAI Chat Completions    ``https://api.openai.com/v1/chat/completions``
Anthropic Messages         ``https://api.anthropic.com/v1/messages``
=========================  =================================================

   **Caution**  The model service receives conversation text, system
   information, project instructions and tool results. Check the endpoint
   and the contents of the files before working with customer records
   or credentials.

3.2 Switching between connections
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Choose **Settings > Model connections**. Each connection
has its own model name, endpoint, key, token limits, timeout and proxy.

1. Click **Add**, or select a row and click **Edit**. Enter the details
   and click **Save** or press ``Ctrl+S``. Testing does not save edits.
2. Drag the preferred connection to the top. You can also use **Move up**
   and **Move down**.
3. Start a chat. Check the model and reasoning level before sending.

.. image:: docs/images/en/connections.png
   :alt: The second row is selected while local-chat remains first
   :align: center

Here ``lab-chat`` is selected. This order keeps ``local-chat``
as the default for new conversations. To change the model in just one
chat, use the list beside **Send**. A connection failure does not
forward your conversation to another service.

   **Caution**  A running task keeps its original connection. If you
   continue a chat after switching services, the new service receives
   the history needed for your next request. Open a new chat tab for
   an empty conversation.

3.3 Connection options
~~~~~~~~~~~~~~~~~~~~~~

**Default reasoning** applies to new chats. To make a different choice
for one chat, use the list beside the model name. The level is saved
with the conversation from the first message onwards. Switching models
selects a comparable level where possible. If a service manages its
own reasoning level, only **Default** is available.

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

Press ``Ctrl+Shift+O`` to see registered workspaces, or click the plus
beside the workspace tree. Paste a full path and press ``Enter`` to use
it directly. You can also click a subfolder and choose **Add and use**.
Double-click to browse inside. For a missing folder, check its path
and click **Create and use**. This example uses ``C:\YacaSample``.

.. image:: docs/images/en/workspace.png
   :alt: A registered workspace and the list of its conversations
   :align: center

The tree shows workspaces and conversations under ``__yaca__\CONTEXT``.
Click **+** to add a local or shared folder. Select an existing
workspace and click **Use this folder** to start work there.

If you moved or renamed the folder, right-click the original workspace
and choose **Relocate**. Select its new location and check the chat count.
Only the direct chats and marks move. Project files, nested workspaces
and external backups stay in place. For a disconnected drive, cancel
and try again when it is available.

   **Caution**  Check the path and chat count before confirming
   **Remove workspace**. This deletes the conversation XML files for
   that workspace. Project files, conversations in separately registered
   subfolders and external backups remain intact.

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

In the main editor, type ``/ask``, a space and your question, then
press ``Enter``. You can also press ``Ctrl+J`` to ask in a separate
window.

.. code:: text

   /ask I can create files in that folder. Why did the backup fail?

.. image:: docs/images/en/question.png
   :alt: A side question about account and file permissions
   :align: center

A side question uses recent conversation text and excerpts from tool
results. It can run alongside the main task without calling tools or
redirecting that task. Each question stands alone. The model service
still receives the question and its context.

You can draft a new question while the reply arrives. Press ``Esc`` to
stop the current answer and keep the part already received. The arrow
buttons recall the last eight questions. **Edit again** places a
question in an empty editor. To keep an answer, click **Copy reply**.
This history stays out of the conversation file and is cleared when
you close the side window.

4.4 Review a file change
~~~~~~~~~~~~~~~~~~~~~~~~

Wait for the current task to finish. Click **S** to switch to **Std**,
then send the following request in the main window.

   Save the diagnosis as summary.txt in this folder.

.. image:: docs/images/en/approval.png
   :alt: Proposed write to summary.txt with a countdown in the chat
   :align: center

You can allow or deny the write during the countdown. It proceeds as
soon as the model approves. To practise manual confirmation, first set
writes to **Ask each time** under **User** and switch to that mode.
If you keep the report, verify it in Notepad. Return to **Readonly**
when finished.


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
**S**     **Std**       ``/std``       Read the workspace. Confirm deletion.
                                       Review writes, commands, Lua and
                                       outside access using the model.
**R**     **Readonly**  ``/readonly``  List, read and search only within
                                       the workspace.
**Y**     **Yolo**      ``/yolo``      Allow all tools, including deletion,
                                       commands and outside access. Asks for
                                       confirmation by default.
**U**     **User**      ``/user``      Apply your rules and instructions
                                       from section 5.2.
========  ============  =============  =====================================

You can switch modes during a task. The new rules immediately apply to
actions that have yet to start. The next model request includes the
updated instructions and tools. An action in progress may still finish.

Use **Settings > Permission modes > Mode order** to arrange the buttons.
**Default for new chats** is a separate setting, initially
**Std**. It applies both when you start a chat and when you reopen one.

**Confirm before switching to Yolo** is on by default.
Turning it off allows all tools as soon as you switch to Yolo. Choose
the Windows account carefully.

Choose **Chat > Permissions** to see the workspace and active rules.
These rules govern tool use. yaca still connects to the model and writes
settings and chats to ``__yaca__``. The shield on the tab strip shows
Windows privileges for the whole program.

5.2 Configure User mode
~~~~~~~~~~~~~~~~~~~~~~~

.. image:: docs/images/en/settings.png
   :alt: Default mode, prompt style and User rules
   :align: center

In **Settings > Permission modes**, set each **User mode** rule
to **Allowed**, **Model review**, **Ask each time** or **Blocked**. You
might use the settings shown above. They allow reads, ask before writes
and block deletion, commands, Lua and access outside the workspace.

A rename needs both write and delete permission. Paths through links
inside the workspace also require outside access. The stricter rule
applies in each case. The example above therefore blocks renames.

**Prompt style** defaults to **Codewhale** for planning and checking
results. **DSH** emphasizes gathering evidence step by step. **OpenCode**
follows project conventions. **Pi** handles clear requests directly and
replies briefly. **CodeX** emphasizes reproduction, impact, testing and
review. Permissions stay the same when you switch styles. **User** starts
with the same rules as **Std**. Existing custom rules are preserved.

Use **Additional instructions for User mode** for preferences such
as “Explain each change before making it.” They apply only in **User** mode
and cannot grant tools. Return to the chat and click **U**. Choose
**Chat > Permissions** to review the active rules.

**Model review** sends the task, folder, tool and arguments to the same
model in a separate request. This may incur a charge. The review cannot
call tools. The remaining time appears in the chat. If the answer is
unclear or the time expires, you decide. Under **Settings > Permission
modes**, set **Review timeout** to 3 through 120 seconds. The default
is 15 seconds. A change applies to the next review.

The action appears above the input area. **Details** shows the folder,
targets and full arguments. Opening it stops automatic review. Close
the details and choose **Allow** to run the action once or **Deny** to
skip it. Repeating an action three or more times in succession requires
individual confirmation.

5.3 Windows account permissions
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

A shield appears on the right of the tab strip only when yaca is
running as administrator. Windows checks file and service access even
when you approve a tool.

To elevate, wait for all tasks to finish. Choose **Settings > Request
administrator privileges** and follow the Windows prompt. The command
is disabled if yaca is already elevated. Check the list of active
tasks, side questions, scripts and backups before restarting.
Cancelling leaves the original
window open. A restart reopens the selected workspace and saved chat.
It does not replay commands. Other tabs, drafts, side questions and
incomplete settings close.

   **Warning**  The workspace is the starting point for relative paths.
   Commands and Lua scripts can reach other locations accessible to your
   account. Lua scripts can run system commands. When working as an
   administrator, review and approve actions individually.


5.4 Letting the model operate yaca
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Choose **Settings > General** and find **Yaca tool access**. The choice
applies to all chats. Each chat's own permissions still apply.

* **Off** disables the ``yaca`` tool.
* **Read only** allows queries about versions, models, preferences,
  page positions, commands and workspaces. It can find chats by title.
* **Control** is the default. The model can also switch and move tabs,
  adjust appearance and navigation, reorder priorities, select a model
  and reasoning level, filter lists, open a guide topic, mark the
  current chat or rename it when the task finishes.

Try “Move the third tab to the left end.” The write rule applies. A chat
in **Readonly** mode can only query the program. This tool cannot
read keys, approve actions or grant permissions. File, command and Lua
tools have their own rules as described in section 5.2.

On the command line, ``yaca.exe --help`` lists the available pages.
With read or control access, ``yaca.exe --status`` prints a summary of
the saved settings. For scripts, ``yaca.exe --status --json`` includes
the default mode and available actions. ``yaca.exe --commands`` lists
local commands. To filter them, use ``yaca.exe --commands rename``.

With control access, ``yaca.exe --page models`` opens the connection
list in a new window. You can redirect text output to a file.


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

Content searches report skipped large, binary or unreadable files.
To examine a large log, name it and ask yaca to start at a particular
line. A byte order mark identifies UTF-8 or UTF-16. For an unsigned
Chinese file, you can specify GBK or Big5 in the request.

The text tools preserve the original encoding. An edit keeps line
endings outside the replacement. If the new text cannot be represented
in the original encoding, the change is refused. In-memory edits and
overwrites of existing files are limited to 32 MiB. Back up the original
before approving a change you may need to undo.

6.2 Command Prompt and PowerShell
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

``exec`` runs a command through the Windows command interpreter, usually
``cmd.exe``. For example, you can ask yaca to run ``ver`` to check the
Windows version. Commands run in the background without interactive
input. Avoid programs that wait for a password or a response to a prompt.

Choose **Settings > Command shells**. The default order is pwsh,
Windows PowerShell, then CMD. Drag entries or select one and use the
move buttons. Only available shells are offered. Turning off the two
PowerShell tools does not restrict programs launched through CMD.

Use the **Interactive terminal** below the list for manual commands.
Select an interpreter, enter a command and press ``Enter``. The process
retains its directory and variables. Up and Down recall commands.
**Clear** clears the display. **Stop** ends the selected process.
This terminal accepts line input under the current Windows account.

.. image:: docs/images/en/shells.png
   :alt: Shell priority, availability and executable location
   :align: center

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

The ``lua`` tool uses the built-in Lua 5.5.1 interpreter for calculations,
text processing and file operations. Lua shares the Shell permission
with commands. You can disable the Lua tool for the model separately.
The interpreter works on machines without PowerShell.

**Enable extension libraries** applies to both manual scripts and model
calls. It is on by default. Use ``require`` to load ``path``, ``text``,
``ini``, ``json``, ``hash`` or ``zlib``. For example,
``require("hash").sha256("abc")`` returns a SHA-256 digest. Basic Lua
functions, strings, tables, math and ``fs`` remain available when
extensions are off.

Choose **Settings > Lua**. Open a script or type code and check its
syntax. Verify the working folder and click **Run**. Output appears
below the editor. You can set time and instruction limits and click
**Stop** to interrupt the separate script process.

.. image:: docs/images/en/lua.png
   :alt: Checking a Lua script that reads the backup log
   :align: center

The example reads the first 64 KB of ``backup.log`` and prints lines
containing ``ERROR``. A syntax check alone does not run the script.

   **Caution**  Manual scripts run with your Windows account rights
   without model approval. Review the code and run only trusted scripts.

6.4 Remote connections
~~~~~~~~~~~~~~~~~~~~~~

Choose **Settings > Remote connections**. Click **Add** and select SSH
or RDP. Each entry can have a note. For SSH, enter the host, port and
user name. Give the connection a short alias such as
``backup-01``. Use letters, digits, periods, hyphens or underscores.

Verify the host key fingerprint with the server administrator and enter
the full value beginning with ``SHA256:``. If the key differs, yaca
disconnects before sending authentication material.

For password authentication, leave the key path blank. For RSA, enter
the absolute path to the PEM private key. Passwords and passphrases
last only until exit. Enter them again after changing the target or
user. Removing a profile does not change the remote computer.

Use **Additional connection instructions** for details specific to one
host. On first use of an SSH alias, yaca gives those instructions to
the model before it requests the command again. The model also receives
the matching instructions before launching Remote Desktop. Local
notes stay private. Keep passwords and private keys out of instructions.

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

For RDP, enter the alias, host and port. Click **Save**, then **Remote
Desktop**, or ask the model to call ``rdp`` with the saved alias. The
Shell rule applies. Windows opens ``mstsc.exe`` for you to sign in. The
model cannot see credentials, the remote screen or the login result.

6.5 Code editor
~~~~~~~~~~~~~~~

Choose **Tools > Code editor**. Enter code or open a text file of up to
2 MB. The editor shows line numbers and basic syntax highlighting for
common scripts and source files. Large files use less highlighting.

The editor recognizes UTF-8, UTF-16 with a byte order mark and the
local Windows code page. For Chinese files, use **Reopen with encoding**
to select GBK or Big5 if necessary. Press ``Ctrl+S`` to preserve the
original encoding. Use **Save as** to keep new characters in UTF-8.
If another program has changed the file, use **Save as** and compare
the two copies.

6.6 Git repository
~~~~~~~~~~~~~~~~~~

Choose **Tools > Git repository**, check the path and click **Refresh**.
You can read the branch, commit IDs and up to 100 first-parent commits
in a local SHA-1 repository without installing Git. This read-only view
does not commit, push or synchronize with remote services.

6.7 Extracting an archive
~~~~~~~~~~~~~~~~~~~~~~~~~~

Choose **Tools > Extract archive** and click **Open archive**. The
reader accepts single-volume ZIP, RAR, RAR5, TAR, TGZ and CAB files.
For an older Chinese ZIP, select **GBK** or **Big5** if needed. Check
the names, specify a new local folder and click **Extract**. Existing
folders are never overwritten.

Limits are 64 MB per archive, 4096 entries, 32 MB per extracted file
and 256 MB in total. Encrypted and split files, ZIP64, links and some
compression methods are unsupported.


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

Choose **Settings > Input and sending**. Drag the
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

Click **Stop** or press ``Esc`` to stop the task. If you stop a task or
the request fails, unsent messages return to the editor. The chat list
retains the outcome when you reopen yaca. Completed changes remain in
effect. On older systems, child processes may still be running.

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
and workspace below the list. Press ``F2`` or choose **Rename conversation**
from the shortcut menu. The XML file uses the conversation title. New
chats with matching names receive a number. Check the preview for any
changes to characters reserved by Windows.

A running task finishes its turn before the rename. The reference and
bookmark stay with the chat. The log records the rename by reference.
Rename in yaca to keep the internal title and the file name together.

After an interruption or a step limit, choose **Chat > Resume task** if
the last item is your message or a tool result. The model continues
from the saved history without replaying old commands. Check the mode
and workspace before resuming. If an action has no recorded result,
check whether it took effect first.

If a reply reaches its length limit, the chat list shows **Cut short**.
The partial reply is kept. **Resume task** sends a short request to
continue that reply. A pending message stays in the editor.

On another computer, yaca asks before using the current folder in
place of an unavailable workspace. Even when the drive letter and path
match, check that the folder contains the intended files.

7.3 Mark and manage conversations
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Open a chat you need to follow up and press ``Ctrl+D``. Its title
appears at the top of **Recent and marked**. Press the keys to remove the
mark. Marking does not duplicate the XML. In **Settings > General**,
set **Recent chats** to a number between 1 and 100. The default is 12.
This limit affects only the list. Older chats remain available.

The header shows the conversation start and the most recent finish.
Point to a completed speaker line to copy its message or open details
in a separate window. Provider reasoning folds when the answer starts.
You can expand it in the current tab.

The footer shows elapsed time, token totals and time to first output
(TTFT). Output rate uses reported token usage and streaming duration.
A dash marks missing data, including times absent from older records.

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
tab. To open a local document, choose **Tools > Open Markdown file**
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

Choose **Settings > Appearance**. By default, yaca switches to light
colors at ``07:15`` and dark colors at ``18:45``, using the local clock.
Choose **Time** to adjust the light interval. Drag either handle, or
press Space to switch handles and use the arrow keys for one-minute
steps. The interval can span midnight. **Light** and **Dark** fix the
appearance and disable the time bar. Double-click the time bar or
the text size slider to restore its default.

.. image:: docs/images/en/appearance.png
   :alt: Light and dark settings, time interval and animation
   :align: center

**High contrast** increases contrast for text and borders. Drag the
**Text size** slider to choose 80% to 150%. By default, yaca prefers
sans-serif fonts for text and monospace fonts for code. It falls back
to available system fonts when needed. Drag the slider to preview text
size. A star marks a changed font or text size preference until you
restart yaca or restore the original choice.

The satellite orbits once at startup. The icon responds to typing
and incoming replies. Its usual blue briefly changes to orange for
approval, red for errors or gray for a missing connection. Clear
**Enable animations** to stop transitions on tabs, fields, navigation
and scrolling as well as the icon. High contrast and Windows settings take
precedence. Window frames, menus and scroll bars follow Windows settings.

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
``Ctrl+N``           Open a new chat tab, also available with ``Ctrl+T``
``Ctrl+S``           Save the connection or document
``F2``               Rename the current conversation
``Ctrl+W``           Close the current tab
``Ctrl+Tab``         Next tab
``Ctrl+Shift+Tab``   Previous tab
``Ctrl+Shift+PgUp``  Move tab left
``Ctrl+Shift+PgDn``  Move tab right
``Ctrl+1`` to ``8``  Select tabs 1 through 8
``Ctrl+9``           Select the last tab
``Ctrl+O``           Find and open a conversation
``Ctrl+Shift+O``     Choose a workspace
``Ctrl+,``           Open the model connection list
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

Type ``/`` in the chat editor to list commands. Use the arrow keys,
``Tab`` to complete and ``Esc`` to dismiss. Type ``/commands`` for the
full reference or ``/commands tab`` to filter it. **Input and sending**
also accepts a period, question mark, colon, exclamation mark or hash.
The examples use the default slash.

Type a space after ``/model``, ``/tab``, ``/move``, ``/recent``, ``/theme`` or
``/effort`` to see the available choices. Type part of a name to filter
them. An unrecognized command stays in the editor. To send a command
as ordinary text, start it with two slashes, as in ``//model 2``.

==========================  ==============================================
``/ask``                    Add a space and a question. ``/btw`` also works.
``/std``, ``/readonly``     Switch to standard or read-only mode
``/yolo``, ``/user``        Switch to Yolo or User mode
``/new``, ``/recent``       Start a chat or open the chat list
``/history log``            Find chats matching ``log``
``/marked log``             Search bookmarked chats for ``log``
``/workspace``              Choose a workspace
``/settings``, ``/model``   Open settings or the model connection list
``/help``, ``/keys``        Open Getting started or keyboard shortcuts
``/compact``                Compact the current conversation
``/resume``, ``/stop``      Resume or stop a task
``/model 2``                Select the second connection for this chat
``/effort high``            Set this chat to high reasoning
``/rename Check log``       Rename this conversation
``/tab 2``, ``/move 1``     Choose tab two or move it to the start
``/theme dark``             Use dark colors
``/lua``                    Open the script page
``/zip``, ``/git``          Open the archive reader or Git history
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
Keep the ``.yaca-workspace`` markers so that folders added by hand
remain visible in the tree even before their first conversation.
Each XML file is limited to 32 MiB.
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

After you approve archiving a damaged configuration, yaca restores
defaults and offers a repair prompt. Opening an unreadable conversation
XML also offers a prompt. Review the path before copying it or choosing
**New chat and send**. Only the displayed text is sent. Without a model
connection, the prompt remains in a new draft.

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

1. Choose **Settings > Backup and logs**. Enter a full **Backup folder**
   path or click **Browse** to select a folder. The default destination
   is ``C:\YACABAK``.
2. For automatic copies, select
   **Back up conversation XML when a task ends**.
   Leave it clear if you prefer to back up by hand.
3. To copy individual chats, filter the list, select rows with ``Ctrl``
   or ``Shift`` and click **Back up selected**. **Select all** selects
   matches. **Back up all** copies the full catalog, including hidden rows.
4. Click **Check status**. When the required rows show “Synced”, click
   **Open backup folder** to inspect the files. Wait for copying to
   finish before disconnecting removable media.

.. image:: docs/images/en/storage.png
   :alt: Backup and logs with automatic backups still off
   :align: center

================  =========================================================
Untracked         Copies are not being monitored. Existing files remain.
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
``__yaca__\LOG``. Choose **Settings > Backup and logs**, click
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


12. License and credits
-----------------------

The application and build use Lua, LuaInstaller, MinGW-w64, Mbed TLS,
Mozilla CA, libssh2, Expat, MD4C, libarchive and zlib.

Codewhale, DeepSeek Harness, OpenCode, Pi, Claude Code and OpenAI Codex
informed the prompt styles and agent loop. Windows Common Controls and
IBM Carbon informed the interface. Service and GitHub marks belong to
their respective owners. Choose **Help > Credits** for offline notices.

yaca is free software distributed under the GNU General Public License
version 3. See `LICENSE <LICENSE>`__ for the full text and
`THIRD_PARTY_NOTICES <THIRD_PARTY_NOTICES.rst>`__ for third-party
components.

Project home: https://github.com/Water-Run/yaca
