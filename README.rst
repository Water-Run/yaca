yaca 1.0
========

.. image:: logo.svg
   :alt: yaca logo, a Lua-blue planet and its satellite looking at each other
   :width: 171
   :align: right

**Yet Another Coding Agent**, a self-contained Windows AI agent under 10 MB.

:Status:    Development version, not yet released.
            Target qualification pending.
:Platforms: Windows 2000 through Windows 11 (design target), one x86 program
:License:   GNU General Public License v3.0
:Copyright: © 2026 WaterRun

English | `简体中文 <README-zh.rst>`__

.. contents:: Contents
   :depth: 1
   :local:


1. About
--------

yaca, short for Yet Another Coding Agent, is a general-purpose AI agent
with a traditional Windows interface. A single self-contained
``yaca.exe`` under 10 MB can read and edit files, run commands, delegate
tasks, request approval and save conversations. It includes Lua 5.5.1
and an illustrated guide. You choose the model service, which can run
on your local network.

The same 32-bit program targets Windows XP SP3 through Windows 11.
Copy it to a USB drive and run it without installation or a separate
runtime. Windows 2000 is also a compatibility target. Section 2.1
describes the systems tested.

yaca can handle long development tasks and is especially useful for
on-site troubleshooting. If a backup stops halfway, one subagent can
inspect the log while another checks the configuration. The main agent
compares the evidence, proposes a repair, makes the permitted changes
and checks the result. The built-in tools also work on older computers
without an installed scripting environment.

Permissions apply at each step. You can inspect targets, approve or
reject operations, add instructions during a run or stop it. Long chats
can use a shorter model context while retaining the original record
locally. Reopen a conversation to continue from saved progress.

.. image:: docs/motion/en/task.png
   :alt: One task: the step that reads the log, then the streamed reply
   :align: center

The recording shows one complete task. Each step names its action and
target, and its colored dot reports the outcome. The answer arrives as
it is written.

To try yaca, connect a model as described in section 3 and follow the
backup example in section 4. Stop after section 4.2 for a read-only
trial. The screenshots and recordings show Windows Server 2008 SP2.
The paths, connections and conversations are examples. A local test
service supplied the replies.


2. Requirements and installation
--------------------------------

2.1 What you need
~~~~~~~~~~~~~~~~~

=============  =============================================================
Windows        One program targets 32-bit and 64-bit Windows, from
               Windows 2000 through Windows 11. Legacy system tests use
               Windows Server 2008 SP2. Windows 2000, XP SP3 and Windows
               7 SP1 have not been tested on hardware.
Storage        A writable data folder with room for settings and
               conversations, beside the program by default (section 9.1).
Model          An OpenAI-compatible service or an Anthropic Messages
               service that supports streaming and tool calls.
Connection     Direct access to the service or an HTTP proxy. HTTPS
               support and root certificates are built in.
=============  =============================================================

yaca does not include a model. When working on an older computer, you
can run the model on another machine in the local network. If that
machine runs inference itself, no internet connection is needed.

Older Windows versions need no separate HTTPS component, because yaca
brings its own TLS implementation and root certificates. Check the
system clock before connecting. On a small display, press ``Ctrl+B``
to hide the navigation pane. Settings pages scroll when they do not fit.

2.2 Starting yaca
~~~~~~~~~~~~~~~~~

Put ``yaca.exe`` in a writable folder such as ``D:\yaca`` and
double-click it. Lua, Python and .NET are not required.

On first start, yaca creates the data folder ``__yaca__`` beside the
program, with ``config.ini`` inside. If the program folder is not
writable, yaca uses the local application data folder of the current
Windows user instead (section 9.1). Later starts read the settings and
add any missing defaults. If yaca reports an incompatible format, see
section 9.2.

2.3 Working with tabs
~~~~~~~~~~~~~~~~~~~~~

The **New chat** page opens first. A blue line along the top marks the
selected tab. Type a task, or click an example and edit it. The tab
shows the conversation title after you send the first message.

Long drafts wrap. The editor grows upwards to show up to six lines
where space allows. For longer text, use the wheel over the editor or
drag its vertical scroll bar. The **Send** button stays in place.

.. image:: docs/images/en/start.png
   :alt: New chat tab with the workspace, examples and task editor
   :align: center

Click **+** or press ``Ctrl+T`` for another conversation. The arrow
beside **+** lists **New chat**, **Workspaces**, **Add workspace**,
**About** and **Check for updates**, with the other pages under
**More**. Each chat keeps its own workspace, draft, mode, model and
reasoning level.

To refer to files, click **+** below the editor and choose **Insert
file path**, drop files on the editor, or copy them in Explorer and
press ``Ctrl+V``. yaca inserts quoted paths at the caret. The model
reads a file only through a tool, under the current permissions.

Choose **Attach image** from the same menu to add a PNG or JPEG file,
or press ``Ctrl+V`` to paste a screenshot. Click a thumbnail to
enlarge it and the cross beside it to remove it. A message can hold up
to four pictures of at most 4 MiB each, and 8 MiB in total including
queued pictures. Choose a model that accepts pictures. Side questions
accept text only.

   **Caution**  Pictures go to the selected service and are stored in
   the conversation XML and its backups. Later requests may include
   them. Check the picture and its file details before sending.

Replies keep arriving while you read earlier messages. Scroll up to
pause automatic scrolling. Click the down arrow to return to the end.
Clicking a short chat that fits on one screen keeps automatic scrolling
on. Read a wide table with the horizontal
scroll bar, or hold ``Shift`` and turn the mouse wheel.

Click **+** and the new chat appears in navigation immediately. Closing
an empty chat leaves no history file. The tree shows status and elapsed
time below the title.

**Recent and marked** lists each chat once, marked chats first, then
the rest by recent activity. Each entry shows its title, status, time
and workspace. Point to an entry to mark it with the bookmark icon or
open its menu with the three dots, without switching chats. Drag marked
entries, or press ``Ctrl+Up`` and ``Ctrl+Down``, to set their order.
The order is saved as you move them.

The workspace tree groups chats by drive and folder. Follow a dotted
line up to find the parent folder. Point to an item for its full path.
Only folders with chats of their own carry a dot. A running chat, its
parent folders and the drive pulse together. With animations off the
highlight stays steady. Amber signals a pending decision and red a
failure.
Point to a folder or drive and click the plus to start a chat there.
Click a heading to fold its section, or the arrow in a square to open
the full list in a tab. Drag a divider to change the pane width or the
height of the recent list. Release the mouse button to apply the new
size or press ``Esc`` to cancel. Press
``Ctrl+B`` to hide or show the pane. Settings and narrow windows hide
the pane and disable its button and shortcut. Your previous choice
returns when you leave Settings or make room for the pane.

Drag a tab by its title and release it in the gap between two other
tabs. ``Esc`` cancels the move. ``Ctrl+Shift+PgUp`` and
``Ctrl+Shift+PgDn`` move the current tab. Click **×** or press
``Ctrl+W`` to close a tab. Saved conversations remain available. Stop a
running task before closing its tab. Closing the last tab opens a new
chat.

When yaca reads a large collection at startup, the welcome page counts
the conversations checked. You can type during the scan.

On first use, the tray icon is enabled and closing the window minimizes
yaca to the notification area. **Settings > General** controls this
behavior, exit confirmation and automatic update checks. Starting yaca
again with the same data folder brings the existing window forward.
Click the tray icon to restore the window, or right-click it to open a
chat, a workspace, the connections or the settings. Tasks continue
while the window is hidden and wait for any approval.

Choose **File > Exit** to quit. yaca asks first when drafts or tasks
are pending, and always when **Ask before exiting** is selected.
**File > Restart application** checks pending work the same way and
reopens the current saved chat.

2.4 Finding your way around
~~~~~~~~~~~~~~~~~~~~~~~~~~~

Press ``F1`` for **Getting started**. Its contents are divided into
**Basics** and **Advanced**. The search covers both. Basics includes
the chapters of this guide and 20 illustrations. Advanced has twenty
topics covering on-site troubleshooting, older Windows, task progress,
long chats, settings, keys, prompts, data storage, tools, permissions,
``config.ini``, command-line options and common messages. Click a figure
to enlarge it. Click **Zoom out** or press ``Esc`` to return to your
place. **Previous** and **Next** follow the list on the left.

**Scroll across pages** is selected by default. Scroll past the bottom
of the text to open the next topic, or past the top to return to the
previous one. Clear the box to keep scrolling within the current topic.
yaca remembers your choice.

Before sending a task, check the workspace below the title, the mode
below the editor and the model beside **Send**. Relative paths start
in the workspace. A task keeps running when you switch tabs.

========  =================================================================
File      Start, open or close a chat, choose a workspace, open the data
          folder, restart or exit.
Edit      Undo, cut, copy, paste, delete, select all or find text.
View      Show the navigation pane, focus the editor or switch tabs.
Chat      Ask a side question, mark a chat, stop or resume a task, inspect
          permissions or copy a reply.
Tools     Read Markdown, view code or text, or open the command shells,
          Lua, the archive tool, the Git repository viewer or the
          temporary SSH server.
Settings  Open each settings category or the configuration file, or
          restart as administrator.
Help      Read Getting started, review commands and shortcuts or check for
          updates.
========  =================================================================

The buttons at the ends of the tab strip depend on the current page.
Point to a button to see its destination.

===============  ==============  =======================  ===============
Current page     Navigation      Multi-agent panel        Settings
===============  ==============  =======================  ===============
Chats            Toggle pane     Toggle this chat's pane  Open Settings
Tools and help   Toggle pane     Open in last chat        Open Settings
Settings         Disabled        Open in last chat        Return to tab
===============  ==============  =======================  ===============

Tools and help include workspaces, chat lists, file viewers, Git,
Getting started, About and update checks. Command shells, Lua and the
temporary SSH server are in Settings. Separate windows such as side
questions and temporary chats have no tab strip.

The multi-agent button appears beside Settings after you enable
subagents and restart (section 5.6). The last chat is the most
recently viewed chat still open. With no
chat open, the multi-agent button is disabled. The settings icon opens
**General** on first use and returns to the current category on later
visits. Click it again to return to the last other tab still open,
keeping Settings and unfinished edits in place. With only Settings
open, the return button is disabled.

Choose **Settings > General** to go directly to General. The twelve
categories are General, Model connections,
Permission modes, Prompts, Subagents, Appearance, Sounds, Input and
sending, Remote connections, Command shells, Lua, and Backup and logs.
Select a category at the top of the page. As the window narrows, the
names shorten and then give way to a drop-down list. Options appear in
columns where space permits. Starred changes take effect after a
restart. Other values apply when complete and valid.

Click the track to choose a value or drag the handle to preview it.
Release to save, or press ``Esc`` while dragging to cancel. Use the arrow
keys for small adjustments. Double-click to restore the default.

.. image:: docs/images/en/general.png
   :alt: General settings: language, dates, window, navigation, data location
   :align: center

For **Language**, choose **Windows language**, **简体中文** or
**English**. An asterisk marks a change that needs a restart. Choose a
24-hour clock or a 12-hour clock with AM and PM, and a date order.
Conversations use the same clock and date order. Stored times do not
change.

The arrows beside a number adjust it, and the curved arrow restores
the default. Invalid input shows the allowed range and keeps the last
valid value.

**Settings > Open configuration file** opens ``config.ini`` in the
Windows text editor, usually Notepad. For half an hour after opening,
the running program takes over each valid change you save; if the
content is invalid, yaca names the problem and keeps the previous
settings. For a longer edit, exit yaca first. Keep the keys in the file
private.

2.5 Checking for updates
~~~~~~~~~~~~~~~~~~~~~~~~

By default yaca looks for a stable release at startup. **Help > About
yaca** and **Check for updates** show the package time in
the current Windows time zone with its UTC offset. Release dates also
use local time, with previews labelled. Click **luainstaller** beside
the package time in About to open its module page on LuaRocks.
You can turn off the startup check or click **Check now**. Local
models keep working when GitHub cannot be reached. The **Help** menu
also links to the repository and the issue tracker.

.. image:: docs/images/en/updates.png
   :alt: Available updates with automatic checks disabled
   :align: center

yaca only checks and notifies. It never downloads, installs or replaces
files. To update, click **Open GitHub Releases** and download
``yaca.exe`` in your browser. Compare its SHA-256 with the release
notes, exit yaca, back up the data folder and replace ``yaca.exe`` by
hand.


3. Connecting a model
---------------------

3.1 Connection details
~~~~~~~~~~~~~~~~~~~~~~

Choose **Settings > Model connections** or press ``Ctrl+,``. The list
shows your connections. Click **Add** to choose a service. On first
use, **Connect model** on the new chat page opens the same list. If you
send a message before any connection exists, yaca offers to open it
and keeps your draft in the editor.

.. image:: docs/images/en/providers.png
   :alt: Choose a provider by its icon or select Custom
   :align: center

Each card shows a representative model. **Poe** and **Alibaba Cloud
Bailian** offer models from several providers, and **Qwen** lists the
Qwen family. Choose the **Service region** that issued your key. For
Qwen and Bailian, use the original Beijing address, or select a region
and enter your **Workspace ID**. MiniMax, GLM and Kimi offer mainland
China and international endpoints. Kimi K2.8 Preview uses a Kimi Code
key and the model ID ``kimi-for-coding``. Enter the key again after
changing hosts. Available models depend on your region and account.

In a long list, type a publisher or part of a name in **Filter models**.
Filtering keeps your selection. The Poe preset follows Poe's public
model list. **Check access** means that Poe lists tools for a model
but no compatible endpoint. Verify the connection and tool support
before starting a task.

1. Click the provider icon, for example **DeepSeek**.
2. Select a **Model name**. If yours is missing, choose **Other model**
   and enter the name given by the provider.
3. Set **Default reasoning** and **Key storage**, then enter the API
   key. A preset supplies the protocol and endpoint. For a local server
   or your organization's gateway, choose **Custom**.
4. Click **Test connection** below the API key. A green light means
   the service replied, and the time taken appears beside it; on
   failure, the reason is shown. To check tool support, try the sample
   log in section 4.
5. Click **Save**. The back button at the top right returns to the list
   when editing, or to the services when adding. Switching tabs hides
   any key or password you revealed.

.. image:: docs/images/en/connection.png
   :alt: Choose a DeepSeek model with Windows protection selected
   :align: center

**On one computer**, use **Windows protection**, the default when your
account supports it. Under another account or on another computer,
enter the key again.

**On a USB drive**, use **Password encryption**, the default where
Windows protection is unavailable. Enter a key of up to 8192 bytes.
Type a password of 3 to 36 characters twice, add an optional hint and
click **Save**. The eye button reveals one password field. After a
restart, yaca asks for the password the first time the connection is
used. You can retry or cancel without sending a model request.

   **Caution**  Hints are stored in plain text, so keep passwords and
   keys out of them. The password itself is not saved. If you forget
   it, obtain a key from the provider and choose **Replace key**.

Select a row in the connection list, and the **Selected connection**
group shows how its key is stored. A password-encrypted connection has
an **Unlock key** button for entering the password before a long task;
once unlocked, it becomes **Lock key**, which discards the key opened
in this run, for example before you leave the computer. A wrong
password and damaged key data give different messages. For damaged
data, choose **Edit** and **Replace key** and enter the key again.

**Plain text (not recommended)** stores the key as is in
``config.ini``, for carrying or editing it directly. Anyone who can
read the file can use the key. Existing plain-text connections stay as
they are until you choose **Edit** and change the protection. Check
older backups and archives for unprotected copies too.

A **Connection alias** for a custom service changes only the name on
screen. The model name sent to the service stays unchanged.
**Complete endpoint URL** is on by default. For a host or a path ending
in ``/v1``, yaca adds the path for the selected protocol and shows
the request URL. Turn this off for
a nonstandard service. A complete endpoint can be used as entered.

Enter **Reasoning levels** as a comma-separated list of values accepted
by the service, such as ``low,medium,high,max``. **Default** omits the
level.

Click **Temporary chat** under **Selected connection** to open a separate
window. It uses the same timestamps, Markdown formatting and send key
as the main chat. Point to a message to copy its source or inspect its
details. Press ``Esc`` to stop a reply or close the window when idle.

Temporary chats have no workspace access or tools. Each request includes
up to eight complete exchanges, dropping the oldest as needed. Stopped
or truncated replies remain visible but are left out of later requests.
A question too long to send stays in the editor. Click **Clear** or close
the window to clear the chat. The selected service may charge for these
requests.

Leave the key blank for a local service that does not require one.
``127.0.0.1`` means the
computer running yaca. For a server elsewhere, enter its host name or
IP address and check the port and API path.

=========================  =================================================
Protocol                   Example endpoint
=========================  =================================================
OpenAI Chat Completions    ``https://api.openai.com/v1/chat/completions``
Anthropic Messages         ``https://api.anthropic.com/v1/messages``
=========================  =================================================

   **Caution**  The model service receives the conversation, system
   information, project instructions and tool results. Check the
   endpoint and the files involved before working with customer records
   or credentials.

3.2 Switching between connections
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Each connection in **Settings > Model connections** has its own model
name, endpoint, key, token limits, timeout and proxy.

1. Click **Add**, or select a row and click **Edit**. Enter the details
   and click **Save** or press ``Ctrl+S``. A test does not save edits.
2. Drag the preferred connection to the top, or use **Move up** and
   **Move down**.
3. Start a chat and check the model and reasoning level before sending.

.. image:: docs/images/en/connections.png
   :alt: The second row is selected while local-chat remains first
   :align: center

Here ``lab-chat`` is selected, while ``local-chat`` stays first and
remains the default for new conversations. To change the model of one
chat only, use the list beside **Send**. A failed connection never
hands your conversation to another service.

   **Caution**  A running task keeps the connection it started with. If
   you continue a chat on another service, that service receives the
   history needed for the next request. Open a new chat for an empty
   context.

3.3 Connection options
~~~~~~~~~~~~~~~~~~~~~~

**Default reasoning** applies to new chats. The list beside the model
name changes it for one chat, and the choice is saved with the
conversation from the first message on. When you switch models, yaca
selects a comparable level. Where a service sets its own level, only
**Default** is offered.

===============  ===========================================================
Setting          Description
===============  ===========================================================
Context length   Tokens the model can take at once. Set it to the model's
                 capacity. The default is 128000.
Max output       Token limit for one reply. With 0, the OpenAI protocol
                 uses the server default and the Anthropic protocol 8192.
Timeout          Seconds to wait for a response. The default is 300.
HTTP proxy       For example ``127.0.0.1:7890``. Leave blank to connect
                 directly.
===============  ===========================================================


4. Checking a backup log
------------------------

4.1 Choose a workspace
~~~~~~~~~~~~~~~~~~~~~~

In an empty folder, use Notepad to save these three lines as
``backup.log``. The archive path is only text in the log. You need not
create it.

.. code:: text

   08:30:00  INFO   Backup started
   08:30:04  ERROR  Access denied: D:\Archive\orders.zip
   08:30:05  INFO   Backup stopped

Press ``Ctrl+Shift+O`` for the registered workspaces, or click the plus
beside the workspace tree to add one. The picker works much like
Explorer: the left pane has three groups, **Drives**, **Places** and
**Workspaces**; the right pane lists the folders at the current
location, where a click chooses a folder and a double-click opens it;
**Back**, **Forward** and **Up** sit above. You can also paste a full
path and press ``Enter``. Confirm the destination and click **Add and
use**. For a folder that does not exist yet, check the path and click
**Create and use**. The example uses ``C:\YacaSample``.

.. image:: docs/images/en/workspace.png
   :alt: The registered YacaSample workspace, with no chats yet
   :align: center

The tree follows ``CONTEXT`` in the data folder and shows each
workspace with its conversations. A fixed dot marks a folder with chats
of its own. Drive and chat icons have no dot. The icon and text colors
indicate activity. The shortcut menu starts with **New chat**.
Click **+** to add a local or shared folder. Select a workspace and
click **Use this folder** to work there.

If a folder was moved or renamed, right-click its old entry and choose
**Relocate**. Select the new location and check the chat count. Only
the chats and marks of that workspace move. Project files, nested
workspaces and external backups stay where they are. For a drive that
is not connected, cancel and try again later.

   **Caution**  Check the path and chat count before confirming
   **Remove workspace**. It deletes the conversation XML files of that
   workspace. Project files, chats in separately registered subfolders
   and external backups remain.

You can also drop a folder on ``yaca.exe`` or give its path on the
command line.

.. code:: bat

   yaca.exe "C:\YacaSample"

Without a folder, yaca uses the last workspace, or your profile folder
if that one is unavailable. Changing the workspace after messages have
been exchanged starts a new conversation.

4.2 Read the log
~~~~~~~~~~~~~~~~

Click **R** below the editor. When it expands to **Readonly**, enter
this request and click **Send**.

   Read backup.log. Why did the backup fail?

Your message carries a blue rule in the margin. yaca's steps follow
under its name: the dot shows the outcome, then the action, the target
and how long it took. The first lines of each result appear beneath.
Here the step reads ``backup.log``, then the answer follows, as the
recording in section 1 shows.

Line 2 tells you when access was denied and to which file. Line 3
shows that the job stopped a second later. The log does not name the
account that ran the backup. You can ask about that before checking
the system settings.

4.3 Ask a side question
~~~~~~~~~~~~~~~~~~~~~~~

In the main editor, type ``/ask``, a space and your question, then
press ``Enter``. ``Ctrl+J`` opens the same separate window.

.. code:: text

   /ask I can create files in that folder. Why did the backup fail?

.. image:: docs/images/en/question.png
   :alt: A side question about account and file permissions
   :align: center

A side question draws on recent conversation text and excerpts of tool
results. It runs alongside the main task without calling tools or
changing that task. Each question stands alone, and the model service
still receives it with its context.

You can draft the next question while a reply arrives. ``Esc`` stops
the answer and keeps what has arrived. The arrow buttons recall the
last eight questions, and **Edit again** puts a question back in an
empty editor. **Copy reply** keeps an answer. This history stays out of
the conversation file and is cleared when the window closes.

4.4 Review a file change
~~~~~~~~~~~~~~~~~~~~~~~~

When the task has finished, click **S** to switch to **Std** and send
this request.

   Save the diagnosis as summary.txt in this folder.

.. image:: docs/images/en/approval.png
   :alt: Proposed write to summary.txt with a countdown in the chat
   :align: center

The proposed write appears above the editor with a countdown. You can
allow or deny it during the countdown, and it proceeds as soon as the
model approves. To practise manual confirmation, first set writes to
**Ask each time** under **User** and switch to that mode. If you keep
the report, check it in Notepad. Return to **Readonly** afterwards.


5. Permissions and approval
---------------------------

5.1 Choose a mode
~~~~~~~~~~~~~~~~~

Below the editor, the active mode shows its full name with a colored
underline. The other three show their initials. Click a button or send
its command as a message of its own.

========  ============  =============  =====================================
Button    Mode          Command        Tool access
========  ============  =============  =====================================
**S**     **Std**       ``/std``       Read the workspace. Confirm deletion.
                                       The model reviews writes, commands,
                                       Lua and outside access.
**R**     **Readonly**  ``/readonly``  List, read and search only inside
                                       the workspace.
**Y**     **Yolo**      ``/yolo``      Allow every tool, including deletion,
                                       commands and outside access. Asks
                                       before switching by default.
**U**     **User**      ``/user``      Apply your own rules and
                                       instructions from section 5.2.
========  ============  =============  =====================================

You can switch modes during a task. Actions that have not started
follow the new rules at once, and the next model request carries the
new instructions and tools. An action already running may finish.

**Settings > Permission modes > Mode order** arranges the buttons.
**Default for new chats**, initially **Std**, applies when you start a
chat and when you reopen one.

**Confirm before switching to Yolo** is on by default. Without it,
switching to Yolo allows every tool at once. Choose the Windows account
with care.

**Chat > Permissions** shows the workspace and the active rules. They
govern tools only. yaca still connects to the model and writes settings
and chats to the data folder.

5.2 Configure User mode
~~~~~~~~~~~~~~~~~~~~~~~

.. image:: docs/images/en/settings.png
   :alt: Default mode, mode order and User rules on the Permission modes page
   :align: center

In **Settings > Permission modes**, set each **User mode** rule to
**Allowed**, **Model review**, **Ask each time** or **Blocked**. The
settings shown are the initial ones: reads are allowed, deletion asks
each time and the model reviews everything else.

A rename needs both write and delete permission. A path through a link
inside the workspace also counts as outside access. Where several rules
apply, the strictest wins, so a rename asks each time as well.

**User** starts with the rules of **Std**, and rules you have set are
kept.

**Additional instructions for User mode** hold preferences such as
“Explain each change before making it.” They apply only in **User**
mode and cannot grant tools. Click **U** in the chat to use them, and
check the result in **Chat > Permissions**. Like the prompt settings in
section 5.5, a change to them takes effect after a restart.

**Model review** sends the task, folder, tool and arguments to the same
model in a separate request without tools. This may incur a charge.
The remaining time appears in the chat. If the answer is unclear or
time runs out, you decide. **Review timeout** accepts 3 to 120 seconds,
36 by default, and a change applies to the next review.

The pending action appears above the editor in monospace, as the model
wrote it. **Details** shows the folder, the targets and the full
arguments, and stops any automatic review. Close it and choose
**Allow** to run the action once or **Deny** to skip it. The third
consecutive request for the same action or the third repetition of a
pair of alternating actions requires confirmation, as do subsequent
repetitions. Prohibited actions remain blocked.

5.3 Windows account permissions
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

A shield appears at the right of the tab strip only when yaca runs as
administrator; click it for an explanation. Windows still checks file
and service access after you approve a tool.

To elevate, let all tasks finish and choose **Settings > Restart as
administrator**, then follow the Windows prompt. The command is
unavailable when yaca is already elevated. yaca lists running tasks,
side questions, scripts and backups before restarting, and cancelling
leaves the window open. The restart reopens the workspace and the saved
chat without replaying commands. Other tabs, drafts, side questions and
unfinished settings close.

   **Warning**  The workspace is only where relative paths start.
   Commands and Lua scripts can reach any location your account can,
   and Lua can run system commands. As administrator, review and
   approve each action individually.

5.4 Letting the model operate yaca
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

**Yaca tool access** in **Settings > General** applies to all chats.
Each chat's own permissions still apply.

* **Off** disables the ``yaca`` tool.
* **Read only** answers questions about versions, models, preferences,
  page positions, commands and workspaces, and finds chats by title.
* **Control**, the default, also lets the model switch and move tabs,
  adjust appearance and navigation, reorder priorities, choose a model
  and reasoning level, filter lists, open a guide topic, mark the
  current chat or rename it when the task finishes.

Try “Move the third tab to the left end.” This counts as a write, so a
chat in **Readonly** can only query. The tool cannot read keys, approve
actions or grant permissions. File, command and Lua tools keep their
own rules from section 5.2. When the model inspects the current page,
it also sees open dialogs and message boxes, whether the transcript is
painting normally, controls with clipped captions and recent interface
errors.

**Allow the model to switch permission modes (S, R, Y, U)**, in the
same group, is clear initially and available only with **Control**.
When selected, the model can switch the permission mode of the current
chat at your request, effective from the next request; switching to
Yolo still asks according to **Confirm before switching to Yolo**. The
temporary SSH server has a switch of its own, described in section 6.4.

On the command line, ``yaca.exe --help`` lists the pages. With read or
control access, ``yaca.exe --status`` summarizes the saved settings,
and ``yaca.exe --status --json`` adds the default mode and available
actions for scripts. ``yaca.exe --commands`` lists local commands, and
``yaca.exe --commands rename`` filters them. Queries read existing
settings without creating folders or writing defaults. Place ``--data``
and the folder name before or after the query. With control access,
``yaca.exe --page models`` opens the connection list. Text output can
be redirected to a file.

5.5 Prompts
~~~~~~~~~~~

**Settings > Prompts** controls the adjustable parts of the system
prompt. Changes to the style and rules take effect after a restart: the
prompt stays the same throughout a run, so the service can reuse its
cache. When the service reports cache hits, the **Info** of a message
lists the cached tokens.

**Prompt style** governs how the model organizes its work and reports
results, and changes no permission. The default is **Codewhale**. Each
style is named after the coding agent whose approach it follows. yaca
writes the prompts and has no affiliation with these projects.

.. image:: docs/screens/en/prompts.png
   :alt: Prompt styles, standing rules, compression and local environment
   :align: center

==============  ==========================================================
Style           Approach
==============  ==========================================================
**Codewhale**   Sets a short plan with checkpoints, keeps independent
                investigations apart and closes with a record of changes,
                tests and remaining risks.
**DSH**         Follows DeepSeek Harness. Keeps a stable objective,
                gathers evidence in small batches and interprets each
                result before choosing the next step.
**OpenCode**    Reads the immediate context, follows project conventions,
                makes focused edits and runs the closest checks.
**Pi**          Starts a clear request with the smallest useful action,
                answers briefly and widens the investigation only when
                the evidence calls for it.
**CodeX**       Follows OpenAI Codex. Reproduces the problem or defines an
                acceptance check, fixes the cause and reviews all changes
                at the end.
==============  ==========================================================

**Standing rules** are included in every request and apply to all
chats and modes. **Protect the user folder**, **Protect system
folders**, **PowerShell safety checks** and **Back up
before editing configuration** are on by default. **Do not download
and run programs**, **Mask keys and passwords**, **Use Lua more
actively**, **Brief replies** and **Always reply in Chinese** are off.
Point to a check box for the text sent to the model. The rules govern
how the model works but are not permissions: a rule cannot allow a
blocked operation, and yaca does not block operations because of one.

**About this computer** shows, read-only, the notes yaca adds to the
prompt for this computer. An older release such as Windows XP, a
system without PowerShell, 1 GB of memory or less, or an ANSI code page
such as GBK or Big5 each add a note, for example to read large files
in pages or to parse and count with the built-in Lua. Without such
conditions the box reads "This computer needs no extra environment
notes."

**Context compaction** on the same page is described in section 7.4.


5.6 Subagents
~~~~~~~~~~~~~

**Subagents** are off by default. To delegate independent tasks, select
**Enable subagents** in **Settings > Subagents** and restart. Turning
them off also requires a restart. The default limit is
three at a time, adjustable from one to five. Each task uses the parent
connection and adds to model usage. If the service is busy, subagents
in the same chat stagger their pending retries. You can still stop a
task while it waits.

Type ``/sub Check the backup log for failures`` to dispatch one subagent
directly. ``/subagent`` works the same way. The command takes text only.
If the chat is busy, the task waits in the queue. The subagent's reply
appears under its step in the main chat. The main model receives
the assignment and its result, then reports back with tools disabled
for that reply.

You can specify a role. For example, ``/sub --role=review Check the diff``
assigns a read-only reviewer. The default role is ``general``.

=============  =============================================================
Role           Scope
=============  =============================================================
``general``    Complete the assignment and identify remaining uncertainty.
``explore``    Inspect files, dependencies and sources of evidence. Read only.
``implement``  Make permitted changes and report affected files and checks.
``review``     Look for counterexamples, regressions and gaps. Read only.
=============  =============================================================

The style in **Settings > Prompts** affects planning, child tasks and
reports. Codewhale checks milestones, DSH compares sources of evidence,
OpenCode divides work by module, Pi focuses on a single question and
CodeX emphasizes reproduction, repair and regression checks. Changing
styles requires a restart. Permissions and initiative stay in effect.

Drag the **Initiative** slider or use the arrow keys to change one
level at a time. The current level appears above the slider. Double-click
to return to **Default** in the middle.

.. image:: docs/screens/en/subagents.png
   :alt: Concurrency, initiative and permissions with subagents enabled
   :align: center

**Manual dispatch only** accepts these commands and assignments from
the panel. With **Only on explicit request**, you can also ask the
main model to use subagents.
For example, “Use two subagents to check the logs. Do not edit any files.”
The other choices are **Default**, **More often** and **Very often**.
To keep the work in the main chat, say “Do not use subagents.”

When the main model delegates, it normally chooses permissions. You
can instead inherit the parent mode or fix the mode at ``Std``,
``Readonly``, ``Yolo`` or ``User``. The parent chat limits all modes.
Changing permissions invalidates affected approvals. The next action
uses the new rules. Changes already made remain in place.

Click **Multi-agent panel** beside the settings icon. The list on the
right shows the primary agent and the subagents in this chat. Select an
agent to display its conversation and editor in the center. Each agent
keeps a separate draft. In narrow windows the panel closes on selection.

Choose **New subagent**, select a role in the center and type a task.
Check **Access** before clicking **Assign**. For example, select
**Review** and ask whether ``backup.log`` identifies the account that
failed to write. A reviewer has read-only access.

.. image:: docs/screens/en/roles.png
   :alt: Checking the Review role and read-only access before assignment
   :align: center

While the task runs, use **Guide** to send instructions before the
next model request. Once it finishes, **Follow up** continues the
same conversation. If the log has no account name, for example, ask
which details to check next. Results return to the main chat.

.. image:: docs/screens/en/team.png
   :alt: A reviewer's reply and a follow-up in the selected agent's chat
   :align: center

Point to a message and click **Info** to check the agent number and
task title. Choose **Primary agent** to return to the main chat.
Hiding the panel or switching tabs leaves tasks running.

**Access limit** can further restrict the selected agent. Click **Access**
to check its five effective rules. Both the parent and global policy
remain in force. Approvals appear in the main chat. Model requests may
run concurrently. Local actions and approvals run one at a time.
**Stop** in a subagent stops only that task. Stopping the primary task
also stops its children. Within a batch, once one subagent attempts
a change with a file tool, another cannot change that path, its parent
directories or its contents. This check does not cover commands or
scripts. Give each task a separate area of work.

Type ``/sub --resume=1 Reread the log and compare the results`` to
guide or follow up with agent 1 in this chat, even in manual-only mode.
An invalid number or a closed agent leaves the draft in place without
contacting a model.

When automatic delegation is allowed, the main model can follow up by
number with a finished subagent still open in the same chat. The role
and access limit stay in effect. Follow-ups use that agent's own
conversation. New agents do not receive a full copy of the main chat.
Point to the status below the subagent title to see its role, active
prompt style and cumulative usage.

Parallel results are reported in assignment order. While other agents
are still working, completed results are saved with the main chat.
After an unexpected exit, reopen the chat to inspect these results.
Unfinished tasks are marked as interrupted. Check any changes already
made before assigning more work.

Click **×** beside a subagent to close it. If it is running, confirm
before stopping it. Select a closed agent in **History** to reopen it
without replaying actions. After disabling subagents and restarting,
open the original chat and use **Settings > Subagents > Multi-agent
panel** to read past conversations.

After changing the master switch or prompt style, click **Restart
application**. The program checks for unfinished work and asks for
confirmation before restarting.

6. Files and commands
---------------------

6.1 File tools
~~~~~~~~~~~~~~

Name files and line numbers in your request as you would to a
colleague. Relative paths start in the workspace. In long read results,
yaca can show the model a range of identical lines once, with the line
numbers and count. The saved result retains each line.

===========================  ===============================================
Tool                         Purpose
===========================  ===============================================
``list``                     List names, sizes and modification times.
``read``                     Read numbered lines. Page size depends on
                             the remaining context. The next line number
                             indicates where to continue.
``search``                   Find files by name or content. Content
                             searches skip files over 2 MiB.
``write``, ``edit``          Create or overwrite files, or replace text.
``rename``, ``delete``       Rename, move or delete files and empty folders.
===========================  ===============================================

Content searches report the large, binary and unreadable files they
skip. For a large log, name it and say where to start reading. A byte
order mark identifies UTF-8 or UTF-16. For an unmarked Chinese file,
name GBK or Big5 in your request.

The text tools keep the original encoding, and an edit keeps the line
endings outside the replaced text. A change that the original encoding
cannot represent is refused. Edits and overwrites of existing files are
limited to 32 MiB. Back up the original before approving a change you
may need to undo.

6.2 Command Prompt and PowerShell
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

``exec`` runs a command through the Windows command interpreter,
usually ``cmd.exe``. Ask yaca to run ``ver``, for example, to see the
Windows version. Commands run in the background without input, so avoid
programs that wait for a password or an answer.

**Settings > Command shells** sets the order, by default pwsh, Windows
PowerShell, then CMD. Click **Preference order** to drag entries or
use the move buttons. The model can use only installed shells. To keep the
model from running commands, set **Shell and Lua** to **Blocked** in
**User** mode, or use **Readonly**.

Select a shell at the top. Type a command at ``cmd>>``, ``pwsh>>``
or ``powershell>>`` and press ``Enter``. Up and Down recall commands.
Scroll up to read earlier output and return to the bottom to follow
new output. Each shell keeps its own directory, variables and draft.
**Clear** empties the display. **Stop** ends the process. The terminal
runs under your Windows account. Colors distinguish prompts, commands,
options, quoted text and variables. The terminal also highlights common
error, warning and success messages.

.. image:: docs/images/en/shells.png
   :alt: Displaying backup.log with the type command in CMD
   :align: center

Where ``where`` is available, ask yaca to run these commands separately
to find the two programs.

.. code:: bat

   where powershell.exe
   where pwsh.exe

Then check the version with the matching command. The first runs
Windows PowerShell, the second PowerShell 7 or another version that
provides ``pwsh.exe``.

.. code:: bat

   powershell.exe -NoProfile -NonInteractive -Command "(Get-Host).Version"
   pwsh.exe -NoProfile -NonInteractive -Command "(Get-Host).Version"

Without ``where``, or for a program outside ``PATH``, give the full
path. Both shells fall under the command rule. Older versions may lack
some commands and parameters.

6.3 Built-in Lua
~~~~~~~~~~~~~~~~

The ``lua`` tool runs the built-in Lua 5.5.1 for calculations, text
processing and file work. It shares the Shell permission with commands
and can be disabled for the model on its own. It works on machines
without PowerShell.

**Enable extension libraries**, on by default, applies to your scripts
and to model calls. Point to the option for the full list of names.
Use ``require`` to load the bundled libraries, including SQLite
databases, PCRE2 regular expressions and LPeg; CSV, JSON, XML, YAML,
TOML and INI parsing; dates, differences and file matching; ZIP and
other archives and EXE or DLL details; read-only queries of the
registry, processes, services and event logs; and DNS lookups and TCP
port checks. For example, ``require("hash").sha256("abc")`` returns a
SHA-256 digest. SQLite databases open read-only by default. Without the
extensions, the base functions, strings, tables, math and ``fs``
remain.

In **Settings > Lua**, open a script or type code and check its syntax.
Confirm the working folder and click **Run**. The output appears to
the right of the editor in wide windows and below it in narrow ones.
Time and instruction limits apply. **Stop** ends the script process.

.. image:: docs/images/en/lua.png
   :alt: Checking a Lua script that reads the backup log
   :align: center

The example reads the first 64 KB of ``backup.log`` and prints the
lines containing ``ERROR``. A syntax check alone does not run the
script.

   **Caution**  Scripts you run yourself have your account's rights and
   need no model approval. Review the code and run only scripts you
   trust.

6.4 Remote connections
~~~~~~~~~~~~~~~~~~~~~~

Choose **Settings > Remote connections**, click **Add** and select SSH
or RDP. Each entry can carry a note. For SSH, enter the host, port and
user name, and a short alias such as ``backup-01`` made of letters,
digits, periods, hyphens or underscores.

Confirm the host key fingerprint with the server's administrator and
enter the full value beginning with ``SHA256:``. If the key differs,
yaca disconnects before sending any credentials.

For password sign-in, leave the key path blank. For RSA, give the
absolute path of the PEM private key. Passwords and passphrases last
until yaca exits, and must be entered again after the host or user
changes. Removing an entry does not touch the remote computer.

Use **Additional connection instructions** below the profile list to
describe a host. On first use of an SSH alias, yaca sends these
instructions to the model before it asks for the command again. The
model also receives them before starting Remote Desktop. Notes stay
local. Keep passwords and keys out of both.

.. image:: docs/images/en/ssh.png
   :alt: A new SSH profile: alias, host, fingerprint, key path, password
   :align: center

The ``ssh`` tool then runs noninteractive commands. If the host has
``hostname``, this request checks which machine answers.

   Run hostname on backup-01 and report the host name it returns.

The tool accepts only configured aliases, and needs no ``ssh.exe``.
SSH, PowerShell and Lua share the **Shell and Lua** rule, and none is
available in **Readonly**.

   **Caution**  Remote output goes to the model and is saved in the
   conversation. A remote command may keep running after a disconnect.

For RDP, enter the alias, host and port and click **Save**. Then click
**Remote Desktop**, or ask the model to call ``rdp`` with the alias.
The Shell rule applies. Windows opens ``mstsc.exe`` for you to sign in
and operate the desktop. Opening the client neither shares an image
nor confirms that sign-in succeeded.

After signing in, display the page you want to discuss and hide any
sensitive content. Select the saved connection and click **Preview**
and **Get view**. Check the picture and click **Add to draft**. You
can remove it from the last active chat before sending. Keep the
client opened by yaca visible. If it cannot provide a view, click
**Choose image** and select a local PNG or JPEG file.

The main model can request one frame with the ``view`` action of ``rdp``.
By default, review the picture and click **Send image** or cancel.
For direct access, select the saved RDP connection, check **Allow
on-demand images for this RDP profile** and save. The model can then
request a current frame of that remote window, one at a time. Clear the
box and save to revoke access. Changing the alias, host or port clears
the grant. With a grant, ``Std`` allows the primary model to request a
frame directly in the active chat. ``Readonly`` blocks the request and
``User`` still applies the Shell rule.

    **Caution**  Images go to the current model and are saved in the
    chat. Hide sensitive content and check that the model supports
    images before enabling access. The grant does not include keyboard
    input, mouse control or continuous sharing.

The second tab of the same page is the **Temporary SSH server**, also
opened by **Tools > Temporary SSH server**. It lets another computer
sign in to this one over SSH for a while and work at a command prompt,
which suits remote assistance on a local network. You can also use yaca
on the other computer as the SSH client. Add a connection there and
check the host fingerprint before running a command.

1. Check the **Port** (2222 by default) and the **User name** (the
   current Windows account by default). Click **Generate** for a random
   12-character password, or enter your own; if the field is empty, a
   password is generated at start.
2. Click **Start**. The status light shows the port in use and, once
   someone signs in, the number of sessions.
3. Give the other person one of the **Addresses** with the port, user
   name, password and **Host fingerprint**, and have them check the
   fingerprint on the first connection.

Port and user name are saved when the server starts; the password is
kept in memory only. These fields cannot be changed while the server
runs, and the server stops when yaca exits. A signed-in user gets a
``cmd.exe`` command prompt, or can append one command to the ``ssh``
command line. At most two sessions run at a time. The server accepts
password sign-in only, offers no file transfer or port forwarding, and
full-screen programs do not work.

**Current connections** lists client addresses, ports and sign-in states.
Select a row and click **Disconnect**, or click **Disconnect all**.
Confirmation ends the listed connections and their running commands.
The server keeps listening and clients can reconnect.

**Check availability** connects to the server from this computer to
confirm that it answers. If this computer can connect but others
cannot, see the **Windows Firewall** line. It checks the local port
listed in the rule. If the query times out after 30 seconds, click
**Check availability** again. **Allow** and **Remove rule** need
administrator rights, and Windows asks for confirmation.

**Allow model control of the SSH server** is selected
by default. While it is selected, the model can use the ``yaca`` tool
to read the state, change the port and user name, and start or stop
the server; starting also requires that the **Shell and Lua** rule of
the current chat is not blocked. A password generated when the model starts
the server appears in the chat and is saved with the conversation file.

   **Warning**  Anyone who knows the password can run any command over
   the network as the account running yaca; when yaca runs as
   administrator, SSH sessions have administrator rights too. Start the
   server only when needed, stop it as soon as you are done, and never
   open the port on an untrusted network.

6.5 View code/text
~~~~~~~~~~~~~~~~~~

Choose **Tools > View code/text...** and select a source file, log or
other text file. The tab shows the original text with line numbers and
is read-only. Large files are read on demand in pages of up to 128 KiB.
Use the arrows at the bottom right to turn pages. Reading progress
appears beside the page number. The status line shows the line range,
encoding, size and path. Binary files cannot be opened.

Set **Highlight** to **Automatic**, **Off** or a language. Automatic
highlighting follows the file type. Changing it keeps your place. Very
long lines or pages stay plain. **Auto-highlight code and text** in
**Settings > Appearance** sets the initial choice. To edit the file,
click **Open in Notepad**. For Markdown files, **Markdown preview**
shows the formatted document as described in section 7.5.

A file dropped on ``yaca.exe`` or named on the command line also opens
here.

6.6 Git repository
~~~~~~~~~~~~~~~~~~

**Tools > Git repository viewer** shows the branch, commit IDs and up
to 100 first-parent commits of a local SHA-1 repository without Git
installed. Check the path and click **Refresh**. The view is read-only.
It does not commit, push or synchronize.

6.7 Extracting an archive
~~~~~~~~~~~~~~~~~~~~~~~~~

Choose **Tools > Archive tool** and click **Open archive**. Single-
volume ZIP, RAR, RAR5, TAR, TGZ and CAB files are accepted. An archive
dropped on ``yaca.exe`` opens here too. For older Chinese ZIP names,
select **GBK** or **Big5**. Check the list, name a new local folder and
click **Extract**. Existing folders are never overwritten.

An archive may be up to 64 MB with 4096 entries, 32 MB per extracted
file and 256 MB in total. Encrypted and split archives, ZIP64, links
and some compression methods are not supported.


7. Conversations and tasks
--------------------------

7.1 Sending messages during a task
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Tasks in different tabs run at the same time, and replies continue
when you switch tabs. A background task that needs approval shows
**Approval needed** on its tab. **Stop** affects only the current chat.

A message sent while idle starts a task. During a task, the send
action decides when the model receives it.

===============  ========  =================================================
Default key      Action    Effect
===============  ========  =================================================
``Enter``        Guide     Add the instruction to the next request without
                           interrupting the current step.
``Ctrl+Enter``   Insert    Interrupt the request or a cancellable tool and
                           send the message at once.
``Alt+Enter``    Queue     Send after the current task, in arrival order.
===============  ========  =================================================

While yaca checks several logs, **Guide** adds “Check only today's
entries”, **Insert** asks “Stop searching and look at that error
first”, and **Queue** keeps “Write a summary when you are done” for
later.

**Settings > Input and sending** orders the actions. Drag the rows or
use ``Ctrl+Up`` and ``Ctrl+Down``.

.. image:: docs/images/en/priorities.png
   :alt: Send action order and Enter behavior
   :align: center

**Send** always uses the first action. **Swap Enter and Shift+Enter**
makes ``Enter`` a line break and ``Shift+Enter`` the first action.
``Ctrl+Enter`` and ``Alt+Enter`` keep the second and third.

The status line counts pending messages. Once a message enters the
conversation, its action appears beside **You**. For a question on the
side, see section 4.3.

Click **Stop** or press ``Esc`` to stop the task. Messages not yet sent
return to the editor after a stop or a failed request. The chat list
keeps the outcome for the next start. Completed changes remain. On
older systems, child processes may still be running.

7.2 Find and resume a conversation
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

**All chats**, or ``Ctrl+O``, searches by part of a title or path, or
by a complete reference number. Each row shows the title, status,
time, XML size and workspace. Select a conversation and click **Open**.
If it is already open, yaca switches to its tab with your draft and
reading position intact.

.. image:: docs/images/en/history.png
   :alt: Finding the earlier log investigation by searching for backup
   :align: center

When titles look alike, select a row and compare the reference and
workspace below the list. ``F2`` or **Rename conversation** in the
shortcut menu renames a chat. The title also names the XML file, with
a number added on a clash, and the preview shows how characters
reserved by Windows are replaced.

A running task finishes its turn before the rename. The reference and
mark stay with the chat, and the log records the rename by reference.
Rename inside yaca so that title and file name stay together.

After an interruption or a step limit, choose **Chat > Resume task**
when the last item is your message or a tool result. The model
continues from the saved history without replaying commands. Check the
mode and workspace first. If an action has no recorded result, find
out whether it took effect.

A reply that reaches its length limit is kept and listed as **Cut
short**. **Resume task** then asks the model to continue it. A pending
message stays in the editor.

On another computer, yaca asks before using the current folder in place
of a workspace it cannot reach. Even if the drive and path match, check
that the folder holds the files you expect.

7.3 Mark and manage conversations
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Press ``Ctrl+D`` in a chat you need to follow up. It moves to the top
of **Recent and marked**, and the same keys remove the mark. Marks do
not copy the XML. **Recent chats** in **Settings > General** sets how
many entries the list shows, from 1 to 100, 12 by default. Older chats
remain available.

Message times include seconds. In **Settings > Appearance**, choose a
full date, the time alone or a shortened date. The short form omits
today’s date, adds the day within this month and the month within this
year, and uses a full date for other years. As space permits, the
header shows start, duration, last reply, XML size, steps, context use,
tokens and message count. Point to a value for details. Point anywhere
in a message and **Copy** and **Info** appear after its time, while a
light rule in the margin marks the message they belong to. **Info**
opens exact times, the model, timing and token use. Provider reasoning
folds when the answer begins, and you can expand it.

The footer shows elapsed time, token totals, the time to first output
(TTFT) and the output rate. While a reply streams, the rate is
estimated from the text received and marked with ≈; the reported token
count replaces it when the request ends. A dash marks missing data,
such as times absent from older records.

An entry waiting for approval says so. Open it, check the action and
allow or deny it. “Paused” means the saved history can be sent back to
the model. Backup status appears in the list when backups are on.

Right-click an entry to copy the title, last reply, reference, XML path
or workspace path. **Open XML** shows the file in Notepad, and **Show
XML in Explorer** selects it in its folder. Do not edit a conversation
file while it is open in yaca.

7.4 Copy, compact or delete
~~~~~~~~~~~~~~~~~~~~~~~~~~~

**Chat > Copy last reply** copies the last reply as Markdown. To copy
part of the displayed text, select it and press ``Ctrl+C``. Point to a
code block in a reply and **Copy code** appears, which copies the
source of that block.

When a request is estimated to exceed 75% of the context window, yaca
first summarizes the earlier conversation before handing it to the
model, and the chat shows the approximate token count before and after.
**Context compaction** in **Settings > Prompts** sets this share from
50% to 95%, effective at once. **Chat > Compact context** makes a
summary at any time. The original messages stay in the XML file.
The summary includes a short excerpt of the first request for
reference. The chat total includes the usage reported for each saved
summary.

If the latest batch of tool results is too large, yaca keeps short
results intact and marks omitted bytes in the longer ones sent to
the model. Saved results stay unchanged. To find the same field across
many logs, give a file pattern and a search term. Ask for the file
name, line number and original value of each match.

Before sending a request, yaca includes new instructions in the estimate
and limits the reply to the space available. If no room appears to
remain for a reply, the task stops. Compact the context or start a new
conversation.

To delete a conversation, select it in **All chats**, click **Delete**
and confirm. Changes made to files and the system remain.

7.5 Reading Markdown
~~~~~~~~~~~~~~~~~~~~

**Chat > View last reply** opens the reply in its own tab. Choose
**Tools > Markdown viewer** or press ``Ctrl+M`` to open a file directly.
Both the formatted view and the source are read-only. You can zoom
and copy text in either view.
**View code/text...** opens the source first. **Markdown preview** uses
the same tab. Click **Back to source** or press ``Esc`` to return.
Dropping a ``.md`` file on ``yaca.exe`` or naming it at startup opens the
formatted document directly. The reader supports UTF-8 and local ANSI
files up to 2 MiB.

.. code:: bat

   yaca.exe "C:\YacaSample\backup.md"

.. image:: docs/images/en/markdown.png
   :alt: The Markdown viewer with a heading, table, tasks, quote and log block
   :align: center

The viewer sets the body text in one color. **Show source** reveals
the markup and **Copy source** copies the whole text. Documents stay
local. Images appear as descriptions and addresses, and nothing is
fetched.


8. Appearance and keyboard shortcuts
------------------------------------

8.1 Colors and animation
~~~~~~~~~~~~~~~~~~~~~~~~

In **Settings > Appearance**, yaca follows the local clock by default:
light from ``07:15``, dark from ``18:45``. With **Time**, drag either
handle to set the light interval, or press Space to switch handles and
the arrow keys to move by a minute. The interval may span midnight.
**Light** and **Dark** fix the colors and disable the time bar.
Double-click the time bar or the text size slider to restore it.

.. image:: docs/images/en/appearance.png
   :alt: Colors, time interval, display, conversation and viewer options
   :align: center

**High contrast** strengthens text and borders. **Text size** ranges
from 80% to 150%. yaca prefers sans-serif text and monospace code and
falls back to the fonts available. A star marks a font or size change
until yaca restarts or the choice is restored. **Auto-highlight code and
text** is selected by default. See section 6.5.

Under **Conversation**, **Message time** places the time beside the
sender's name or at the right end of that line. **Reasoning** folds the
provider's reasoning when the answer begins, or keeps it expanded. Idle
chats follow a change at once.

.. image:: docs/motion/en/welcome.png
   :alt: A new chat opens and the satellite circles the planet once
   :align: center

In a new chat, the satellite circles the planet once. It orbits while
you wait for a reply or while yaca compacts the context. As text
arrives, the planet speaks in the main chat and a larger satellite
speaks in the side question window. Each shows its own task's status.
On the **About** page, the satellite orbits slowly. The eyes of the
planet and its satellite follow the pointer.

The satellite stops for approval. The icon pauses while you drag a tab
or a divider or resize the window. Clear **Enable animations** to stop
the motion of the icon, tabs, fields, navigation and scrolling.
Remote Desktop uses this switch at a lower frame rate. Local desktops
also follow the Windows setting for window animations. High contrast
turns animations off.
Window frames, menus and scroll bars follow Windows.

In a conversation, your own messages carry a blue rule in the margin.
A step's dot is blue while it runs, then green when it succeeded, red
when it failed and orange when it was refused. Quotations and expanded
reasoning have a gray rule. Log lines mark success, warnings and errors
in green, orange and red, and pending items with a yellow highlight.
The words stay visible in every case.

.. image:: docs/images/en/dark.png
   :alt: Task, log severity labels and tool outcome in the dark theme
   :align: center

8.2 Notification sounds
~~~~~~~~~~~~~~~~~~~~~~~

**Settings > Sounds** assigns a short tone to each of 24 events in four
groups. **Play notification sounds** takes effect after a restart.
Volume and individual event settings apply at once. Five events are
off by default. They are message sent, reply started, side answer,
context compacted and copied.

.. image:: docs/screens/en/sounds.png
   :alt: Volume, preview buttons and SSH alerts in the Program group
   :align: center

==============  ==========================================================
Group           Events
==============  ==========================================================
Tasks           Task finished, background chat finished, task failed,
                task stopped, reply cut short
Actions         Approval needed, action allowed, action denied, step
                failed
Conversation    Message sent, reply started, side answer, context
                compacted
Application     Information, confirmation, warning or error, update
                available, connection test passed or failed, copied,
                backup finished, SSH connected, SSH refused,
                SSH disconnected
==============  ==========================================================

The first three application events sound when an information,
confirmation or warning message box appears, in place of the Windows
sound; with these tones off, Windows plays its own. Approval needed
sounds only when you decide; model review stays silent. Point to an
event for a description. Press **Play** to hear the tone at the current
volume, even while the event is switched off. Pressing another preview
interrupts the previous one. The program generates the tones without
using sound files.

Where supported, point to **Play** again to see the time from the
button press until the audio engine starts reading the sound. Remote
Desktop transport and playback hardware can add further delay.

Tasks use ringing chimes, actions use short knocks, conversations use
light pitch slides and the application uses steady tones. Two short
electronic pulses introduce each SSH cue. A rising tone signals a
connection, two low notes a refusal and a falling tone a disconnection.

The temporary SSH server uses the information tone for starting and
stopping and the warning tone for faults. The connection cue plays
when the client identifies itself, before login. A failed login or a
full server triggers the refusal cue. The disconnect cue plays only
when a signed-in client leaves.
Checking availability does not trigger a connection tone. Closing
Settings leaves cues active.

8.3 Keyboard shortcuts
~~~~~~~~~~~~~~~~~~~~~~

``F1`` searches **Getting started** by chapter or text. ``Ctrl+F1``
lists the shortcuts with your current send actions.

===================  =======================================================
``Ctrl+N``           Open a new chat tab, also ``Ctrl+T``
``Ctrl+S``           Save the connection being edited
``F2``               Rename the current conversation
``Ctrl+W``           Close the current tab
``Ctrl+Tab``         Next tab
``Ctrl+Shift+Tab``   Previous tab
``Ctrl+Shift+PgUp``  Move the tab left
``Ctrl+Shift+PgDn``  Move the tab right
``Ctrl+1`` to ``8``  Select tabs 1 through 8
``Ctrl+9``           Select the last tab
``Ctrl+O``           Find and open a conversation
``Ctrl+Shift+O``     Choose a workspace
``Ctrl+,``           Open the model connection list
``Ctrl+L``           Focus the task editor
``Ctrl+J``           Open a side question
``Ctrl+M``           Open the Markdown viewer
``Enter``            First send action by default, see section 7
``Ctrl+Enter``       Second send action
``Alt+Enter``        Third send action
``Shift+Enter``      Line break by default, first action when swapped
``Esc``              Stop the current task or close a utility tab
``Ctrl+Shift+C``     Copy the last reply
``Ctrl+D``           Mark or unmark a chat
``Ctrl+F``           Find text. ``F3`` finds the next match
``Ctrl+B``           Show or hide the navigation pane
``F1``               Open Getting started
``Ctrl+F1``          Show keyboard shortcuts
===================  =======================================================

8.4 Entering commands
~~~~~~~~~~~~~~~~~~~~~

Type ``/`` in the editor to list commands. Choose with the arrow keys,
complete with ``Tab`` and dismiss with ``Esc``. ``/commands`` shows the
full reference and ``/commands tab`` filters it. **Input and sending**
also offers a period, question mark, colon, exclamation mark or hash as
the prefix. The examples use the default slash.

After ``/model``, ``/tab``, ``/move``, ``/recent``, ``/theme`` or
``/effort``, type a space to see the choices and part of a name to
filter them. An unrecognized command stays in the editor. To send a
command as plain text, start it with two slashes, as in ``//model 2``.

==========================  ==============================================
``/ask``                    Add a space and a question. ``/btw`` also works.
``/subagent``, ``/sub``      Dispatch a subagent. Add a space and a task.
``/std``, ``/readonly``     Switch to standard or read-only mode
``/yolo``, ``/user``        Switch to Yolo or User mode
``/new``, ``/recent``       Start a chat or open the chat list
``/history log``            Find chats matching ``log``
``/marked log``             Search marked chats for ``log``
``/workspace``              Choose a workspace
``/settings``, ``/model``   Open settings or the model connection list
``/help``, ``/keys``        Open Getting started or keyboard shortcuts
``/compact``                Compact the current conversation
``/resume``, ``/stop``      Resume or stop a task
``/model 2``                Use the second connection in this chat
``/effort high``            Set this chat to high reasoning
``/rename Check log``       Rename this conversation
``/tab 2``, ``/move 1``     Choose tab two or move this tab to the start
``/theme dark``             Use dark colors
``/view``, ``/editor``      Switch to the View code/text tab
``/markdown``                Open the Markdown viewer
``/shells``, ``/lua``       Open the command shells or Lua page
``/zip``, ``/git``          Open the archive reader or Git history
==========================  ==============================================


9. Portable data and project instructions
-----------------------------------------

9.1 The data folder
~~~~~~~~~~~~~~~~~~~

yaca keeps its settings, conversations, logs and archives in one data
folder. **Data location** under **Settings > General** shows the folder
in use and can change it, and **File > Open data folder** opens it in
Explorer.

- **Beside the program**: ``__yaca__`` next to ``yaca.exe``, the
  default. Program and data can be copied together or carried on a USB
  drive.
- **For this Windows user**: ``yaca`` in the local application data
  folder of the current user, such as ``%LOCALAPPDATA%\yaca``. It stays
  with the current account on this computer. Suitable when the program
  sits in a read-only place.
- **Chosen folder**: any full path, recorded in ``yaca-data.txt`` beside
  the program. Suitable for keeping the data on another disk.

At startup, yaca looks in turn for a folder given with ``--data`` on
the command line, ``__yaca__`` beside the program, the folder named in
``yaca-data.txt`` and the folder of the current user. ``--data``
applies to that run only. If none is found, the start is treated as the
first one (section 2.2).

To change the location, select it under **Data location**, enter the
full path for a chosen folder and click **Switch and restart**. yaca
copies the data to the new place, or uses the yaca data already there.
The old ``__yaca__`` or user folder is renamed "name.moved-date-time"
and kept as a backup, a chosen folder is left as it is, and yaca
restarts. Once the new location is verified, you may delete the
backup.

**Restore defaults…** renames ``config.ini`` to
"config.ini.reset-date-time" and restarts. All settings, including
model connections and keys, return to their initial values; chats, logs
and archives remain. Both actions wait until tasks, side questions and
backups have finished.

The table uses the default ``__yaca__`` as an example.

============================  ==============================================
``__yaca__\config.ini``       Connections, permission level, language,
                              appearance and last workspace
``__yaca__\CONTEXT``          One XML file per chat, organized by workspace
``__yaca__\Archive``          Older files archived with your confirmation
``__yaca__\LOG``              Activity logs, split by time or size
``__yaca__\AGENTS.md``        Optional instructions for all workspaces
``__yaca__\sshd_host_key``    Host key of the temporary SSH server, created
                              on its first start
============================  ==============================================

For a workspace at ``C:\Logs``, the XML files are in
``__yaca__\CONTEXT\C\Logs``, and a share at ``\\server\share`` maps to
``CONTEXT\UNC\server\share``. Keep the file names and folders as they
are, including the ``.yaca-workspace`` markers that keep folders added
by hand in the tree before their first chat. Each XML file may grow to
32 MiB. Start a new conversation as it approaches the limit. Compacting
the model context keeps the original messages.

During a task, yaca checks and saves existing conversations in the
background. It saves each tool result before starting the next action.
If saving fails, the task stops. If another window has changed the
conversation, reopen it and check the outcome of the last action.

The instructions in ``__yaca__\AGENTS.md`` apply to every workspace. In
the current workspace, yaca also looks for ``AGENTS.md``, ``CLAUDE.md``
and ``YACA.md``, in that order, and reads the first it finds. Review
these files before working on an unfamiliar project.

9.2 Archiving and moving data
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

In ``config.ini``, the ``[Yaca]`` section uses ``Format=3``. Model
connections occupy consecutive sections from ``[Connection.1]``, each
with its own proxy and timeout. Number remote connections from
``[Remote.1]``. Do not change the format number by hand.

If yaca reports an incompatible format at startup, review the listed
items before you choose. After archiving the settings, set up the
connections again. Chat XML files are stored separately.

- **Yes** moves them into a separate folder under ``Archive`` and
  recreates the required files. Archived data is not imported.
- **No** exits and changes nothing, so you can back up the data and
  move the conflicting items yourself.

After archiving a damaged configuration, yaca restores the defaults and
offers a repair prompt. Opening an unreadable conversation XML offers
one too. Check the path before you copy it or choose **New chat and
send**. Only the text shown is sent. Without a model connection, the
prompt waits in a new draft.

To move settings and chats to another computer, copy the data folder
with the program. When the data is on a USB drive or another removable
disk, workspaces on the same disk are recorded relative to it, so the
chats stay with their workspaces on another computer even if the drive
letter changes. A key under **Windows protection** opens only for the
original account on the original computer; use **Password encryption**
for a key you carry.

To uninstall, exit yaca and delete ``yaca.exe``, the data folder,
``yaca-data.txt`` and any backups left by a location switch, after
backing up any data you need.

   **Warning**  ``config.ini`` and archived settings may hold plain-text
   API keys, and chats can hold command output and file contents.
   Remove private data before giving the drive to anyone.

9.3 Backing up conversations
~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Before taking the program elsewhere, you can keep a separate copy of
the conversations. Backups are off by default.

1. In **Settings > Backup and logs**, enter a full **Backup folder**
   path or click **Browse**. The default is ``C:\YACABAK``.
2. For automatic copies, select **Back up conversation XML when a task
   ends**. Leave it clear to back up by hand.
3. To copy single chats, filter the list, select rows with ``Ctrl`` or
   ``Shift`` and click **Back up selected**. **Select all** selects the
   matches. **Back up all** copies the full catalog, hidden rows too.
4. Click **Check status**. When the rows you need show “Synced”, click
   **Open backup folder** to inspect the files. Let copying finish
   before removing a drive.

.. image:: docs/images/en/storage.png
   :alt: Backup and logs with automatic backups still off
   :align: center

================  =========================================================
Untracked         Copies are not being checked. Existing files remain.
Not backed up     No copy was found at this destination.
Working           A check or copy is in progress.
Synced            The files matched byte for byte at the last check.
Outdated          The source changed or the copy differs. Check before
                  backing up again.
Failed            Check the folder, permissions, free space and drive.
================  =========================================================

Windows of the same program folder share one backup. Other program
folders and computers get their own subfolders at the destination; the
page shows this instance's path. The backup holds the latest XML in the
``CONTEXT`` layout, a new copy replaces the old one, and deleting a
chat leaves its backup in place.

To restore a conversation, close every window using this data folder.
Copy the XML from the backup's ``CONTEXT`` folder to the same place
under ``CONTEXT`` in the data folder, after moving any file of the same
name aside. Start yaca, press ``Ctrl+O`` and check the conversation.

   **Caution**  Backups exclude model settings, activity logs and
   workspace files, but a conversation can hold code, logs and tool
   results. Restrict access to the backup folder accordingly.

9.4 Activity logs
~~~~~~~~~~~~~~~~~

Logging is on by default. yaca appends records to text files in
``LOG`` in the data folder. In **Settings > Backup and logs**, click
**Open log folder** and open a ``.txt`` file in Notepad.

Each line gives the local time, an event name and the conversation
reference, or a dash when no chat is involved. Copy a reference from a
chat's shortcut menu to find its events. Logs leave out message text,
credentials and command contents.

A new file starts each day. Under **Rotation**, **Hourly** starts one
each hour and **By size** sets a size limit, 4 MB at first. Old files
stay on disk, so check free space from time to time.


10. Troubleshooting
-------------------

============================  ==============================================
Symptom                       What to check
============================  ==============================================
Model required                Enter the endpoint, model and any required key,
                              then send the message again.
``HTTP 401``                  Check that the key belongs to this service.
``HTTP 404``                  Compare the full API path with section 3.
``cannot resolve``            Check the host name, DNS and proxy settings.
``cannot connect``            Check the port, the service and any proxy.
                              For a remote model, check the host address.
``certificate check failed``  Check the system clock and the certificate.
Saved key reported damaged    Choose **Edit** and **Replace key**, then enter
                              the API key again.
Unable to change files        Check that the model supports tool calls, the
                              mode allows writing and your Windows account
                              can write to the folder.
PowerShell not found          Try both names in section 6. Otherwise use
                              Windows commands or the built-in Lua.
Model did not change          Use the list beside **Send**. A running task
                              keeps the model it started with.
SSH tool unavailable          Check the mode, alias and fingerprint. A
                              password is needed again after each start.
SSH server unreachable        Confirm with **Check availability** that this
                              computer can connect, then allow the port on
                              the **Windows Firewall** line.
Settings or chats not saved   Check write access, free space and XML size.
                              If another window changed the file, keep a
                              copy of your draft before reopening it.
============================  ==============================================


11. Building from source
------------------------

On Windows, install Git for Windows, the MSYS2 packages
``mingw-w64-i686-gcc`` and ``mingw-w64-i686-binutils`` and a Lua 5.5
interpreter. In the repository root, run:

.. code:: bat

   lua55 tools\build.lua
   build\host\lua.exe test\run.lua

The first command builds ``build\out\yaca.exe`` and the second runs the
unit tests. ``lua55 tools\build.lua dist`` checks the version and stages
``build\release\v1.0\yaca.exe``. The source tree describes the details
in ``.develope-docs\BUILD.md``.

To relink the program, export the materials to an existing local
directory. For example, create ``C:\YacaBuild`` and run:

.. code:: bat

   yaca.exe --luainstaller-extract C:\YacaBuild

See ``.luai\build\RELINKING.adoc`` in the new subdirectory. For normal
use, ``yaca.exe`` runs on its own without exporting these files.


12. License and credits
-----------------------

.. image:: docs/credits/lua.png
   :alt: Lua logo
   :height: 56
   :align: left

.. image:: docs/credits/mingw-w64.png
   :alt: MinGW-w64 logo
   :height: 56
   :align: left

The program and its build use Lua, LuaInstaller, MinGW-w64, Mbed TLS,
Mozilla CA, libssh2, Expat, MD4C, libarchive, zlib, SQLite, LPeg, PCRE2
and libyaml. The Lua logo is copyright © 1998 Lua.org, graphic design
by Alexandre Nakonechnyj. The MinGW-w64 logo by Dave Gauer is licensed
under CC BY-SA 4.0. Other projects either have no logo or ask for
permission, and are credited by name.

Codewhale, DeepSeek Harness, OpenCode, Pi, Claude Code and OpenAI Codex
informed the prompt styles and the agent loop. Windows Common Controls
and IBM Carbon informed the interface. Service and GitHub marks belong
to their owners. **Help > Credits** shows the notices offline.

yaca is free software under the GNU General Public License version 3.
See `LICENSE <LICENSE>`__ for the full text and
`THIRD_PARTY_NOTICES <THIRD_PARTY_NOTICES.rst>`__ for third-party
components.

Project home: https://github.com/Water-Run/yaca
