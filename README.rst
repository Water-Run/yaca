yaca 1.0
========

.. image:: logo.svg
   :alt: yaca logo, a Lua-blue planet and its satellite looking at each other
   :width: 171
   :align: right

**Yet Another Coding Agent**, a portable AI agent for Windows.

:Status:    In development. Target qualification pending.
:Platforms: Windows 2000 through Windows 11, one 32-bit executable
:Size:      About 6.8 MB
:License:   GNU General Public License v3.0 (GPL-3.0)
:Copyright: © 2026 WaterRun

English | `简体中文 <README-zh.rst>`__

.. contents:: Contents
   :depth: 1
   :local:


1. About
--------

yaca is short for Yet Another Coding Agent. It's a portable coding agent
with a graphical interface for older versions of Windows. There's no
shortage of coding agents. Quite a few, though, have that little line
in the system requirements about “Windows 10, version 1809 or later.”
Once you've got used to telling an agent what to do in plain English,
it's a nuisance to go back to doing things by hand every time an old
Windows machine needs attention.

That's what yaca is for. As befits a program with a name like Yet
Another Coding Agent, it's designed to run on versions of Windows
going all the way back to Windows 2000. Everything fits in a single
6.8 MB executable, down to the TLS library and root certificates for
HTTPS. Double-click ``yaca.exe``, set up a model and you're ready to
go. You can easily carry a copy on a USB drive.

Simplicity had a lot to do with the choice of tools, too. yaca is
written in C and Lua and packaged with `LuaInstaller`_. It includes a
complete Lua interpreter, if only to spare the agent the mental
gymnastics of writing batch files on a machine that doesn't even have
PowerShell.

As a general-purpose agent, yaca can take on a lengthy development
job. In practice you're more likely to use it for maintenance, say,
getting SSH working on an old PC. In the interest of simplicity, yaca
does without subagents. There's no sandbox either. You have four
permission modes to choose from. **Std** is the default, with automatic
approval much like Auto. In theory, it's the one you'll use most.
Then there's **Readonly**, **Yolo** (in practice, probably the one
you'll use most, at your own risk) and **User**, where you set the rules
yourself.

There's still room in those 6.8 MB for a full Markdown renderer, a
workspace tree, an archive extractor, a Git repository viewer, side
questions (``/btw``), animation, notification sounds and even an illustrated
manual.

.. _LuaInstaller: https://github.com/Water-Run/luainstaller

.. image:: docs/motion/en/task.png
   :alt: One task: the step that reads the log, then the streamed reply
   :align: center

In the example above, I asked yaca why a backup failed. The log is all
of three lines long. To try it yourself, set up a model (chapter 3) and
follow chapter 4 as far as section 4.2.

The screenshots and recordings are from Windows Server 2008 SP2. The
paths, connections and conversations are examples. A local test service
supplied the replies.


2. Requirements and installation
--------------------------------

2.1 What you need
~~~~~~~~~~~~~~~~~

=============  =============================================================
Windows        Windows 2000 through Windows 11 (x86 or x64). That's the
               Windows NT family. Windows Me and Windows CE don't qualify.
Storage        A writable folder with room for settings and conversations.
               By default it sits beside the program (section 9.1).
Model          An OpenAI-compatible or Anthropic Messages service with
               streaming and tool calls.
Connection     Access to the service, directly or through an HTTP proxy.
=============  =============================================================

As you might have guessed, the 6.8 MB doesn't include a model or an API
key. You'll have to supply your own connection. Take your pick of
providers. For those with a preset, select a model, fill in your API key
and that's about it.

Where possible, yaca lets Windows look after the key. If you carry yaca
on a USB drive and would rather avoid typing in an API key on every PC
you visit, use password encryption. There's also plain text, if you're
feeling generous enough to pay for somebody else's API calls. Section 3.2
covers all three.

Do check the clock on an old PC. You can have all the right root
certificates and still fail a certificate check if the date is wrong.

2.2 Starting yaca
~~~~~~~~~~~~~~~~~

Put ``yaca.exe`` in a writable folder, say ``D:\yaca``, and double-click it.

On the first run, yaca normally creates a folder called ``__yaca__``
beside the executable. That's where you'll find ``config.ini``. If the
program folder is read-only, yaca uses your local application data
folder. You can also pick a folder of your own (section 9.1). See
section 9.2 if yaca reports an incompatible format.

2.3 First run
~~~~~~~~~~~~~

Click **Connect model**, set up the connection and choose a workspace.
From here on it's much like using any other coding agent.

.. image:: docs/images/en/start.png
   :alt: New chat tab with the workspace, examples and task editor
   :align: center

If you usually find the project in Explorer first, just drop the folder
on ``yaca.exe``. You can do the same from a command prompt.

.. code:: bat

   yaca.exe "C:\Logs"

The agent now works in ``C:\Logs``. Your settings and conversations are
still in ``__yaca__``. To use a different set of those for one run,
specify a data folder with ``--data`` (section 9.1).

2.4 Quitting and restarting
~~~~~~~~~~~~~~~~~~~~~~~~~~~

By default the **×** in the top right sends yaca to the notification
area. The agent carries on working. Run ``yaca.exe`` again with the same
data folder and you'll get the same window back.

To quit, choose **File > Exit**. **File > Restart application** reopens
the current saved chat. You can change what happens when you close the
window, and whether you get a tray icon, in **Settings > General**.


3. Connecting a model
---------------------

3.1 Connection details
~~~~~~~~~~~~~~~~~~~~~~

Click **Connect model** in a **New chat**, or choose **Settings > Model
connections** (``Ctrl+,``). Click **Add** and select the service that
issued your API key.

.. image:: docs/images/en/providers.png
   :alt: Choose a provider by its icon or select Custom
   :align: center

Take **DeepSeek**, for instance. The preset fills in the protocol and
endpoint. Choose a model, enter the API key and click **Test connection**.
The light turns green when the model replies. If the model isn't listed,
choose **Other model** and enter its name.

.. image:: docs/images/en/connection.png
   :alt: Choose a DeepSeek model with Windows protection selected
   :align: center

Remember to click **Save** or press ``Ctrl+S``. All the connection test
sends is ``ping``. To find out whether it can use tools, have it read
the log in chapter 4.

3.2 Three ways to store an API key
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Each connection has its own **Key storage** setting. The key you use
at your desk and the one you take on site can be kept quite differently.

================================  ==========================================
Method                            When to use it
================================  ==========================================
**Windows protection**            One computer, one Windows account.
**Password encryption**           A USB drive, several PCs or more than
                                  one Windows account.
**Plain text (not recommended)**  A short test where you need to edit the
                                  key directly in ``config.ini``.
================================  ==========================================

**Windows protection** uses the Windows Data Protection API (DPAPI).
It's the default for new connections if your account supports it.
There's no extra password to remember. The catch is that even if you
copy the whole ``__yaca__`` folder to another PC, you won't be able to
unlock the key there. The same goes for another account on this PC.

.. image:: docs/screens/en/keys.png
   :alt: Password encryption with the key and both password fields masked
   :align: center

With **Password encryption**, set a password before you leave and enter
it the first time you use that connection on site. You can also click
**Unlock key** in advance and **Lock key** when you're done. You'll need
the password again the next time you run yaca. This is the default if
Windows protection is unavailable. Passwords take 3 to 36 characters,
API keys up to 8,192 bytes.

   **Caution**  yaca saves the hint in plain text. Keep the password
   and API key out of it. yaca doesn't save the password. If you forget
   it, choose **Replace key**.

The advantage of **Plain text (not recommended)** is that you can open
``config.ini`` in Notepad and edit your key. The disadvantage is that
anyone else can open it in Notepad and read your key. Switching to
encryption won't do anything about older copies of ``config.ini``.

   **Caution**  Encryption covers the API key. Conversations, pictures,
   tool output and their backups remain readable. Take care where you
   unlock a key, too. Use a computer you trust.

3.3 Custom endpoints
~~~~~~~~~~~~~~~~~~~~

You can, of course, fill in the details yourself. Choose **Custom**,
enter the endpoint and model name, and check the port and path. If the
service doesn't require a key, leave **API key** blank.

=========================  =================================================
Protocol                   Example endpoint
=========================  =================================================
OpenAI Chat Completions    ``https://api.openai.com/v1/chat/completions``
Anthropic Messages         ``https://api.anthropic.com/v1/messages``
=========================  =================================================

With **Complete endpoint URL** on, the host name or a URL ending in
``/v1`` is usually enough. The full request URL appears underneath. If
your gateway has its own ideas about paths, turn this off and enter
the full URL. If you change hosts, enter your key again.

.. image:: docs/screens/en/custom.png
   :alt: The complete request URL below a custom endpoint ending in /v1
   :align: center

The **Connection alias** is for your benefit. The service gets the
model name. **Reasoning levels** accepts a comma-separated list in the
order the service expects, e.g. ``low,medium,high,max``. **Default** leaves
the setting out of the request.

   **Caution**  The model service receives the conversation, system
   information, project instructions and tool results. Check the
   endpoint and the files involved before working with customer records
   or credentials.

3.4 Switching between connections
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Same model, direct connection at home, HTTP proxy at work? Set up two
connections. Each keeps its own model name, endpoint, key, proxy and
the options in section 3.5.

.. image:: docs/images/en/connections.png
   :alt: The second row is selected while local-chat remains first
   :align: center

Here ``lab-chat`` is selected, but a new chat will use ``local-chat``.
It's first in the list. Drag another connection to the top to change
the default. For this chat alone, use the list beside **Send**.

   **Caution**  A running task keeps its original connection. If it
   fails, yaca won't try another provider on its own. If you change
   providers and continue the chat, the new one will receive the
   history needed for the next request.

3.5 Connection options
~~~~~~~~~~~~~~~~~~~~~~

===============  ===========================================================
Setting          Description
===============  ===========================================================
Context length   Tokens the model can take at once. Set it to the model's
                 capacity. The default is 128,000.
Max output       Token limit for one reply. With 0, the OpenAI protocol
                 uses the server default and the Anthropic protocol 8,192.
Timeout          Seconds to wait for a response. The default is 300.
HTTP proxy       For example ``127.0.0.1:7890``. Leave blank to connect
                 directly.
===============  ===========================================================

.. image:: docs/screens/en/options.png
   :alt: Context length, maximum output, timeout and HTTP proxy settings
   :align: center

**Default reasoning** applies to new chats. A level you choose for a
particular chat stays with it. If you switch models, yaca picks a
comparable level.

3.6 Temporary chats
~~~~~~~~~~~~~~~~~~~

To put the same question to several models without collecting a chat
for each one, select a connection and click **Temporary chat**.

.. image:: docs/screens/en/trial.png
   :alt: A temporary chat about Windows error 5
   :align: center

A temporary chat uses no tools, reads no workspace files and remembers
up to eight complete exchanges. Click **Clear** or close the window
to discard them. The history is temporary. The tokens still count.


4. Checking a backup log
------------------------

4.1 Choose a workspace
~~~~~~~~~~~~~~~~~~~~~~

Here's the whole of ``backup.log`` from the opening example. Save these
three lines in an empty folder.

.. code:: text

   08:30:00  INFO   Backup started
   08:30:04  ERROR  Access denied: D:\Archive\orders.zip
   08:30:05  INFO   Backup stopped

I used ``C:\YacaSample``. Drop the folder on ``yaca.exe``, press
``Ctrl+Shift+O`` in yaca to choose it, or start yaca like this.

.. code:: bat

   yaca.exe "C:\YacaSample"

.. image:: docs/images/en/workspace.png
   :alt: The registered YacaSample workspace, with no chats yet
   :align: center

Left to itself, yaca uses the last workspace, or your profile folder
if that workspace is gone. Changing folders after the first message
starts a new chat.

4.2 Read the log
~~~~~~~~~~~~~~~~

Click **R** for **Readonly** and ask the agent a question.

   Read ``backup.log``. Why did the backup fail?

.. image:: docs/screens/en/read.png
   :alt: The read step, the three log entries and the reply in Readonly mode
   :align: center

You could, of course, read three lines yourself. The point of this
exercise is to see whether the agent actually reads the file. The
original lines appear just below the read step. Line 2 says access to
``D:\Archive\orders.zip`` was denied. One second later the backup stopped.

4.3 Ask a side question
~~~~~~~~~~~~~~~~~~~~~~~

For a question in passing, without interrupting the agent, use ``/btw``.
``/ask`` and ``Ctrl+J`` work too.

.. code:: text

   /btw I can create files in that folder. Why did the backup fail?

.. image:: docs/images/en/question.png
   :alt: A side question about account and file permissions
   :align: center

The side question includes recent text and some tool results from the
main chat, so “that folder” makes sense. The log doesn't say which
account runs the backup. Being able to create a file under your own
account tells you very little about the scheduled task's ability to
replace an existing ``orders.zip``.

Each side question stands on its own and uses no tools. The window keeps
the last eight answers until you close it. They stay out of the chat
file. The model still receives the question and the quoted material.

4.4 Review a file change
~~~~~~~~~~~~~~~~~~~~~~~~

Writing a report in read-only mode would rather defeat the purpose.
Click **S** to return to **Std** and ask for a short report.

   Save the diagnosis as ``summary.txt`` in this folder.

.. image:: docs/images/en/approval.png
   :alt: Proposed write to summary.txt with a countdown in the chat
   :align: center

The model is reviewing the proposed write. You can allow or deny it
during the countdown. If the model approves, the write goes ahead.
If it can't decide, yaca asks you. To have the last word on
every write, see section 5.2.


5. Permissions and approval
---------------------------

5.1 Choose a mode
~~~~~~~~~~~~~~~~~

The **S**, **R**, **Y** and **U** below the editor are the four modes
mentioned earlier. The one in use spells out its name.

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

You can change modes in the middle of a task. The new rules apply to
actions that haven't started yet. Switching back to **Readonly** won't
undo a command that's already run.

Under **Settings > Permission modes** you can set the default, rearrange
the buttons and decide whether yaca should ask before switching to
**Yolo**. New and reopened chats start in the default mode. To see the
rules in force for this chat, choose **Chat > Permissions**.

.. image:: docs/screens/en/permissions.png
   :alt: The workspace and the five rules in effect for this chat in Std mode
   :align: center

5.2 Configure User mode
~~~~~~~~~~~~~~~~~~~~~~~

Suppose **Std** suits you fine, except that you'd like a say every time
the agent writes a file. Go to **Settings > Permission modes**, set
**Write** under **User mode** to **Ask each time**, then click **U**.
The rules for **User** start out exactly the same as those for **Std**.

.. image:: docs/images/en/settings.png
   :alt: Default mode, mode order and User rules on the Permission modes page
   :align: center

There are separate rules for reading, writing, deleting, running commands
and Lua, and working outside the workspace. For each, choose **Allowed**,
**Model review**, **Ask each time** or **Blocked**. Where several rules
apply, the strictest wins. A rename, for instance, takes both write and
delete permission. With the settings shown, yaca will ask you. Going
through a link in the workspace also calls for an outside access check.

For **Model review**, yaca sends the task, workspace, tool and arguments
to the current model in a separate request and asks whether the action
should go ahead. Allow for the extra model usage. The default time limit
is 36 seconds, adjustable from 3 to 120. If time runs out or the answer
is inconclusive, it's your decision.

**Details** shows the full arguments and stops the review. **Allow**
applies just this once. On the third attempt at the same action, or
the third time round the same pair of actions, yaca will ask you too.

**Additional instructions for User mode** apply only in **User**.
“Explain each change before making it” would go here. Changes take
effect after a restart.

5.3 Windows account permissions
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Even **Yolo** answers to Windows. If your account can't write to a
folder, neither can the agent in **Yolo**. If you do need administrator
rights, choose **Settings > Restart as administrator**. A shield at the
right of the tab strip means yaca already has them.

.. image:: docs/screens/en/admin.png
   :alt: The notice shown when yaca is running as administrator
   :align: center

Save your work first. A restart restores the workspace and the current
saved chat without replaying commands. Drafts, side questions and
unfinished settings won't survive it.

   **Warning**  The workspace is where relative paths start. Commands
   and Lua scripts can go anywhere your Windows account can go, and
   Lua can run system commands. When running as administrator, check
   each operation before allowing it.

5.4 Letting the model operate yaca
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

“Move the third tab to the far left” is a perfectly reasonable thing
to ask the agent. It has a tool called ``yaca`` for the purpose. In
**Settings > General**, **Yaca tool access** has three settings.

- **Off** leaves the tool out altogether.
- **Read only** lets the model look up the version, models, settings,
  tabs, workspaces, commands and so on.
- **Control** (the default) also lets it switch and move tabs, select
  models, change the appearance, consult the guide, mark and rename
  the current chat, and so on.

.. image:: docs/screens/en/access.png
   :alt: Yaca tool access set to Control, with mode switching turned off
   :align: center

Moving a tab counts as a write. Even with **Control** selected, the
agent can't move it in **Readonly**. This tool can't read keys, approve
requests or grant permissions.

**Allow the model to switch permission modes (S, R, Y, U)** is a
separate switch. It's off by default and available only with **Control**.
Your choice of whether to confirm a switch to **Yolo** still applies.

A few things are handy from the command line as well.

.. code:: bat

   yaca.exe --help
   yaca.exe --status --json
   yaca.exe --commands rename
   yaca.exe --page models

These display help, print a settings summary as JSON, look up the rename
command and open the model list, respectively. Queries need **Read only**
or **Control**. Opening a page needs **Control**. You can redirect query
output. Queries neither create a data folder nor fill in missing settings.

5.5 Prompts
~~~~~~~~~~~

Give two coding agents the same model and they'll still go about a job
rather differently. Under **Settings > Prompts**, pick the approach you
prefer. The default is **Codewhale**. The five styles take their names
from the projects that inspired them. The prompts are yaca's own.

.. image:: docs/images/en/prompts.png
   :alt: Prompt styles, standing rules, compression and local environment
   :align: center

==============  ============================================================
Style           Approach
==============  ============================================================
**Codewhale**   Make a short plan, check each point and report changes,
                tests and outstanding risks.
**DSH**         After DeepSeek Harness. Check a few things at a time and
                look at the results before deciding what to do next.
**OpenCode**    Read the relevant code, follow local conventions and run
                the tests that cover the change.
**Pi**          If one check will settle the question, try it first. Look
                further if necessary.
**CodeX**       After OpenAI Codex. Reproduce the problem or decide how to
                test the fix, address the cause and review the changes.
==============  ============================================================

**Standing rules** apply to all chats. Point to a rule to see the text
that goes to the model. Select **Back up before editing configuration**
and the model will get that instruction every time. It's still worth
checking that it actually made the backup. Whether it can write one
depends on the permission mode.

You needn't keep explaining that the machine runs Windows XP, has no
PowerShell, has all of 1 GB of RAM and uses GBK. yaca adds the relevant
details itself. You can read them under **About this computer**.

Changes to the style and standing rules take effect after a restart.
That way the service can reuse its prompt cache. **Context compaction**
on the same page takes effect immediately (section 7.4).


6. Files and commands
---------------------

6.1 File tools
~~~~~~~~~~~~~~

Usually you can just say what you want done. The agent will pick the
tool.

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

Two things are particularly handy on older machines.

First, character encodings. If an old log has no byte order mark and
comes out as gibberish, try “Read it as GBK.” The same goes for Big5
and other encodings. Edits keep the original encoding and leave line
endings elsewhere in the file alone. If a change can't be represented
in that encoding, yaca refuses the write. The limit for editing or
overwriting an existing file is 32 MiB.

Second, file sizes. A content search with ``search`` skips files over
2 MiB. If the one you want happens to be a 50 MB log, give the agent
its name and have it read the file in sections, or write a Lua script
to look through it. For hundreds of identical errors in a row, yaca can
send the model one copy with the line range and count. The chat still
keeps the individual lines.

6.2 Command Prompt and PowerShell
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

The default order is ``pwsh``, Windows PowerShell, then CMD. You can
change it under **Settings > Command shells**. If all you have is CMD,
there isn't much to rearrange.

.. image:: docs/images/en/shells.png
   :alt: Displaying backup.log with the type command in CMD
   :align: center

There's a command prompt here for your own use, too. Switch back and
forth between shells and each keeps its working directory, variables,
command history and even the half-typed command you left there.

The agent uses the shells on the machine. ``powershell.exe`` and
``pwsh.exe`` are separate programs. Older versions may have no idea
what to do with a newer parameter. If in doubt, have each PowerShell
run ``(Get-Host).Version``.

The agent's commands run in the background. A program that stops halfway
through to ask for a password is a poor fit. To block commands, use
**Readonly** or set **Shell and Lua** to **Blocked** in **User** mode.

6.3 Built-in Lua
~~~~~~~~~~~~~~~~

One nice thing about carrying a Lua interpreter around with you is that
wherever you go, it's Lua 5.5.1 and the libraries are the same. Say you
want a daily count of failed backups for the month. Have the agent write
a short script to go through the logs. There's little point in sending
a month's worth of logs to a model to do the counting.

.. image:: docs/images/en/lua.png
   :alt: Checking a Lua script that reads the backup log
   :align: center

The example reads the first 64 KiB of ``backup.log`` and prints the
lines containing ``ERROR``. You can run your own scripts under
**Settings > Lua**. **Check syntax** won't run it.

SQLite, PCRE2 and LPeg come with yaca, along with libraries for CSV,
JSON, XML and INI files, among others. There are also libraries for
querying the registry, services, processes and event logs, looking up
DNS records and checking TCP ports. Point to **Enable extension
libraries** for the full list. Load them with ``require`` as usual.

Lua shares the shell permission with commands. You can also turn it off
for the model alone. The extension library switch applies to both of
you. SQLite opens databases read-only by default.

   **Caution**  Scripts you run yourself have your Windows account's
   permissions and go through no model review. Read the code first
   and run only scripts you trust.

6.4 View code/text
~~~~~~~~~~~~~~~~~~

The agent says there's a problem on line 37. To see for yourself, drop
the file on ``yaca.exe`` or choose **Tools > View code/text...**. You get
line numbers, syntax highlighting and the encoding in the status bar.
Large files are read a page at a time, up to 128 KiB per page. The
viewer is read-only. To make changes, click **Open in Notepad**.

.. image:: docs/screens/en/viewer.png
   :alt: The log viewer showing line numbers, encoding and file size
   :align: center

6.5 Git repository
~~~~~~~~~~~~~~~~~~

Even if the machine has no Git installation, **Tools > Git repository
viewer** can show the branch and commit history of a local SHA-1
repository. It follows the first parent for up to 100 commits. The
view is read-only.

.. image:: docs/screens/en/git.png
   :alt: The main branch, its recent commits and the selected commit message
   :align: center

6.6 Extracting an archive
~~~~~~~~~~~~~~~~~~~~~~~~~

There's an archive extractor as well. Drop a single-volume ZIP, RAR,
RAR5, TAR, TGZ or CAB file on ``yaca.exe``. If the Chinese names in an old
ZIP look garbled, try **GBK** or **Big5**. Pick a new local folder for
the extracted files.

.. image:: docs/screens/en/archive.png
   :alt: The three files in backup.zip and the proposed destination folder
   :align: center

The archive can contain up to 4,096 entries and occupy up to 64 MiB.
Once extracted, the limits are 32 MiB per file and 256 MiB in all.
Encrypted or split archives, ZIP64, links and some compression methods
are unsupported.


7. Conversations and tasks
--------------------------

7.1 Sending messages during a task
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Sometimes you remember the one thing you left out just as you press
``Enter``. Depending on how much it matters, you have three ways of
getting the agent's attention.

===============  ========  =================================================
Default key      Action    Effect
===============  ========  =================================================
``Enter``        Guide     Add the instruction to the next request without
                           interrupting the current step.
``Ctrl+Enter``   Insert    Interrupt the request or a cancellable tool and
                           send the message at once.
``Alt+Enter``    Queue     Send after the current task, in arrival order.
===============  ========  =================================================

“Only check today's logs” can wait for **Guide**. “I gave you the wrong
folder” probably calls for **Insert**. As for “Write up the results when
you're done,” put it in the **Queue**.

.. image:: docs/images/en/priorities.png
   :alt: Send action order and Enter behavior
   :align: center

Drag the one you use most to the top under **Settings > Input and
sending**. That's the one **Send** uses. If you like ``Enter`` to start
a new line, select **Swap Enter and Shift+Enter**.

Tasks in different tabs can run at the same time. ``Esc`` or **Stop**
stops the current one. Unsent messages go back into the editor. Changes
already made remain in place. On older systems a child process may
still be running.

7.2 Find and resume a conversation
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Press ``Ctrl+O`` to search by title, workspace or full conversation ID.
If all I remember is that I was looking into a backup, I search for
``backup``.

.. image:: docs/images/en/history.png
   :alt: Finding the earlier log investigation by searching for backup
   :align: center

If you lost the connection or the agent used up its steps for the
turn, choose **Chat > Resume task**. This works when the last item on
record is your message or a tool result. If a reply was **Cut short**,
the same command asks the model to carry on writing.

yaca gives the model the saved conversation. It won't run all the
commands again. One thing to bear in mind if the power went out during
a write is that a missing result in the chat tells you very little
about what made it to disk. Check before you resume.

7.3 Mark and manage conversations
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Coming back to a chat in a few days? Press ``Ctrl+D`` to put it at the
top of **Recent and marked**. Press it again to unmark it. The list
shows 12 recent chats by default. Change this in **Settings > General**.
Older chats are still there under ``Ctrl+O``.

The title doubles as the XML file name. Rename the conversation with
``F2`` in yaca and it keeps its ID and mark. A rename during a task waits
for the end of the turn. Right-click to copy the ID, XML path or workspace
path, or to open the XML. Leave the file alone while the chat is open.

To see how many tokens a reply took, point to the message and click
**Info**. The bottom of the window also shows time to first token (TTFT)
and output speed. A figure marked ≈ is an estimate until the service
reports its usage.

.. image:: docs/screens/en/info.png
   :alt: Conversation details showing the model, timings, usage and workspace
   :align: center

7.4 Copy, compact or delete
~~~~~~~~~~~~~~~~~~~~~~~~~~~

**Chat > Copy last reply** or ``Ctrl+Shift+C`` copies the Markdown source.
If all you want is a piece of code, point to the block and click
**Copy code**.

.. image:: docs/screens/en/copy.png
   :alt: Copy code appears when the pointer is over a command
   :align: center

As the chat grows, yaca has the model summarize the earlier part. By
default this happens when the next request looks likely to fill 75% of
the context window. Set the threshold anywhere from 50% to 95% under
**Settings > Prompts**, or choose **Chat > Compact context** yourself.

Compaction costs a model request too. Every word of the conversation
is still in the XML file, so it won't free up any space on the USB drive.

Delete a conversation in **All chats**. Deleting the chat won't put
the files the agent edited back the way they were.

7.5 Reading Markdown
~~~~~~~~~~~~~~~~~~~~

Since yaca can already typeset the agent's replies, it might as well
read an ordinary Markdown file. Press ``Ctrl+M`` or drop the ``.md`` file
on ``yaca.exe``.

.. image:: docs/images/en/markdown.png
   :alt: The Markdown viewer with a heading, table, tasks, quote and log block
   :align: center

**Chat > View last reply** uses the same viewer. **Show source** shows
the markup and **Copy source** copies the lot. **View code/text...**
opens the source first. Click **Markdown preview** to see the formatted
document and press ``Esc`` to go back.

The viewer accepts UTF-8 and local ANSI text up to 2 MiB. Documents
stay on the computer. For images it shows the description and address
without downloading anything.


8. The interface and keyboard shortcuts
---------------------------------------

8.1 Tabs, files and pictures
~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Tabs work much as they do in a browser. ``Ctrl+T`` opens one,
``Ctrl+W`` closes it and you can drag tabs into whatever order you
like. Each chat keeps its own workspace, model, reasoning level,
permission mode and draft. Closing an empty chat leaves no history.

If all you remember about a job is the folder you were working in,
look in the tree on the left. A dot on a folder means it has chats
of its own. While the agent is working, the path lights up all the
way to the drive. Amber means it's waiting for approval, red means
something failed. On a small screen, ``Ctrl+B`` puts the tree away.

Use the **+** below the editor or press ``Ctrl+V`` to add files and
pictures. Copy a file in Explorer and what you paste is its path.
The agent needs permission to read it. Take a screenshot and paste
that, and what you send is the picture itself.

.. image:: docs/screens/en/attachment.png
   :alt: A screenshot attached to a draft question
   :align: center

Use PNG or JPEG, up to 4 MiB each and four pictures per message.
The total, including pictures waiting to be sent, is limited to 8 MiB.
You'll need a model that accepts pictures.

   **Caution**  Pictures go to the selected service, stay in the chat
   XML and go into its backups. Later requests may include them again.
   Check both the picture and any metadata before sending it.

8.2 Menus and general settings
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Click the settings button at the top right to open Settings. Click
again to go back to the tab you were on. The **Settings** menu takes
you straight to a particular page. An asterisk means a restart is
needed. Most other changes take effect as you make them.

.. image:: docs/images/en/general.png
   :alt: General settings: language, dates, window, navigation, data location
   :align: center

If you prefer editing INI files, choose **Settings > Open configuration
file**. For the next half hour, yaca rereads ``config.ini`` whenever
you save it in Notepad. If there's an error, the old settings remain
in effect. For a leisurely look through the file, exit yaca first.

8.3 Colors and animation
~~~~~~~~~~~~~~~~~~~~~~~~

By default yaca turns light at ``07:15`` and dark again at ``18:45``,
by the computer's clock. It makes no difference whether your version
of Windows has ever heard of dark mode.

.. image:: docs/images/en/appearance.png
   :alt: Colors, time interval, display, conversation and viewer options
   :align: center

Under **Settings > Appearance** you can set the light hours or stick
to one theme, turn on high contrast, choose a text size from 80% to
150%, adjust fonts and decide how to show timestamps and reasoning.
Double-click a slider to reset it.

.. image:: docs/motion/en/welcome.png
   :alt: A new chat opens and the satellite circles the planet once
   :align: center

While you wait for the model, the satellite orbits the planet. When
the reply comes in, the planet does the talking in the main chat and
the satellite answers side questions. When it's your turn to approve
something, the satellite stops.

Clear **Enable animations** to turn these effects off. Animation runs
at a lower frame rate over Remote Desktop and stops in high contrast.

.. image:: docs/images/en/dark.png
   :alt: Task, log severity labels and tool outcome in the dark theme
   :align: center

8.4 Notification sounds
~~~~~~~~~~~~~~~~~~~~~~~

Presumably you have better things to do than watch the agent work.
You can tell by ear whether it's finished or waiting for your approval.

.. image:: docs/screens/en/sounds.png
   :alt: Four groups of sounds, volume control and preview buttons
   :align: center

yaca synthesizes all 21 sounds, in four groups. Under **Settings >
Sounds**, listen to each one and keep the ones you want. The master
switch takes effect after a restart. The volume and individual switches
take effect immediately. **Approval needed** sounds only when the
decision is yours.

8.5 Keyboard shortcuts
~~~~~~~~~~~~~~~~~~~~~~

Here are the usual ones. You can also look them up with ``Ctrl+F1``.

.. image:: docs/screens/en/shortcuts.png
   :alt: The keyboard reference grouped by task
   :align: center

========================  ==================================================
``Ctrl+N``                Open a new chat tab, also ``Ctrl+T``
``Ctrl+S``                Save the connection being edited
``F2``                    Rename the current conversation
``Ctrl+W``                Close the current tab
``Ctrl+Tab``              Next tab
``Ctrl+Shift+Tab``        Previous tab
``Ctrl+Shift+PgUp``       Move the tab left
``Ctrl+Shift+PgDn``       Move the tab right
``Ctrl+1`` to ``Ctrl+8``  Select tabs 1 through 8
``Ctrl+9``                Select the last tab
``Ctrl+O``                Find and open a conversation
``Ctrl+Shift+O``          Choose a workspace
``Ctrl+,``                Open the model connection list
``Ctrl+L``                Focus the task editor
``Ctrl+J``                Open a side question
``Ctrl+M``                Open the Markdown viewer
``Enter``                 First send action by default, see section 7.1
``Ctrl+Enter``            Second send action
``Alt+Enter``             Third send action
``Shift+Enter``           Line break by default, first action when swapped
``Esc``                   Stop the current task or close a utility tab
``Ctrl+Shift+C``          Copy the last reply
``Ctrl+D``                Mark or unmark a chat
``Ctrl+F``                Find text. ``F3`` finds the next match
``Ctrl+B``                Show or hide the navigation pane
``F1``                    Open Getting started
``Ctrl+F1``               Show keyboard shortcuts
========================  ==================================================

8.6 Entering commands
~~~~~~~~~~~~~~~~~~~~~

Type ``/`` to see the commands and use ``Tab`` to complete one. Try
``/model`` followed by a space to choose a model. ``/commands`` lists
everything. Add a word to narrow the list. To send the command itself
to the agent, type another slash in front, as in ``//model 2``.

You can change the prefix in **Settings > Input and sending**.
The examples below use the default slash.

.. image:: docs/screens/en/commands.png
   :alt: The local command reference for chats, models and permissions
   :align: center

==========================  ==============================================
``/ask``                    Add a space and a question. ``/btw`` also works.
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

8.7 Checking for updates
~~~~~~~~~~~~~~~~~~~~~~~~

By default yaca checks GitHub for stable releases at startup. Turn
this off if getting to GitHub is awkward on site. It has no bearing
on your model connection.

.. image:: docs/images/en/updates.png
   :alt: Available updates with automatic checks disabled
   :align: center

yaca only checks for updates. To install one, click **Open GitHub
Releases**, download the new ``yaca.exe`` and check its SHA-256 digest.
Exit yaca, back up the data folder and replace the old executable.


9. Portable data and project instructions
-----------------------------------------

9.1 The data folder
~~~~~~~~~~~~~~~~~~~

A copy of ``yaca.exe`` is enough to run the program. To take your settings
and conversations along too, normally you just copy the ``__yaca__``
folder beside it. Whether the key will work on the other PC depends on
the choice you made in section 3.2.

============================  ==============================================
``__yaca__\config.ini``       Connections, permission level, language,
                              appearance and last workspace
``__yaca__\CONTEXT``          One XML file per chat, organized by workspace
``__yaca__\Archive``          Older files archived with your confirmation
``__yaca__\LOG``              Activity logs, split by time or size
``__yaca__\AGENTS.md``        Optional instructions for all workspaces
============================  ==============================================

There are three choices under **Settings > General > Data location**.

- **Beside the program** uses the ``__yaca__`` folder above.
- **For this Windows user** uses ``%LOCALAPPDATA%\yaca``. If you run
  yaca from read-only media, for instance, the data can stay on the PC.
- **Chosen folder** records the path in ``yaca-data.txt`` beside the
  executable.

.. image:: docs/screens/en/data.png
   :alt: The three data locations and the Switch and restart button
   :align: center

At startup yaca looks first in the folder given with ``--data``, then
in ``__yaca__``, the folder named in ``yaca-data.txt`` and finally the
local user folder. When in doubt, choose **File > Open data folder**.

For a one-off change of data folder, start yaca like this.

.. code:: bat

   yaca.exe --data "D:\YacaTest"

Conversations are filed by workspace. If you were looking through
``C:\Logs``, you'll find the chats in ``__yaca__\CONTEXT\C\Logs``.
Each gets one XML file, up to 32 MiB. After each operation yaca saves
the result before going on to the next.

Put anything you find yourself telling the agent on a regular basis
in ``__yaca__\AGENTS.md``. Instructions for just one project belong
in the project folder. In the current workspace yaca looks for
``AGENTS.md``, ``CLAUDE.md`` and ``YACA.md``, in that order, and reads the
first one it finds. When taking over somebody else's project, it's
worth finding out what they've put in there.

9.2 Archiving and moving data
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

In ``config.ini`` the ``[Yaca]`` section uses ``Format=1``. Each model
connection gets a section of its own, numbered consecutively from
``[Connection.1]``, with its own proxy and timeout.

Your USB drive is ``E:`` at home and ``F:`` on site. No harm done. When
the data folder and workspace are on the same removable drive, yaca
records the workspace relative to that drive. The chats follow it.

If the project itself has moved, right-click the original workspace
in the tree and choose **Relocate**. yaca moves the associated chats
and marker. Moving the project files is up to you.

   **Caution**  Check the path and chat count before confirming
   **Remove workspace**. This deletes the XML files for that folder's
   chats. Project files, chats in separately registered subfolders
   and external backups stay where they are.

To move the data folder, make your choice under **Data location** and
click **Switch and restart**. If the destination already holds a set
of yaca data, yaca uses it. Otherwise it copies the current data there.
It renames the original program-side or local user folder as a backup.
A custom folder is left alone.

**Restore defaults…** renames ``config.ini`` and starts over with the
defaults. You'll have to set up your connections again. Conversations,
logs and archives are still there.

If yaca finds data it doesn't recognize at startup, it asks you first.
**Yes** moves the listed items into ``Archive`` and creates the files it
needs. **No** exits without changing anything. For a damaged configuration
file or unreadable chat XML, yaca also offers a repair prompt. Read it,
including the paths, before sending it to a model.

To uninstall yaca, exit and delete ``yaca.exe``. Keep or discard the data
folder, ``yaca-data.txt`` and any separate backups as you see fit.

   **Warning**  Both ``config.ini`` and archived settings may contain
   plain-text keys. Chats can contain command output and file contents.
   Move these off the USB drive before handing it to somebody else.

9.3 Backing up conversations
~~~~~~~~~~~~~~~~~~~~~~~~~~~~

If your chats travel with you on a USB drive, you might as well leave a
backup on the PC. Under **Settings > Backup and logs**, choose a folder
(the default is ``C:\YACABAK``) and select **Back up conversation XML
when a task ends**. This is off by default. You can also pick individual
chats to back up by hand.

.. image:: docs/images/en/storage.png
   :alt: Backup and logs with automatic backups still off
   :align: center

**Check status** compares the two copies. **Synced** means they matched
byte for byte the last time you checked. Each PC keeps a separate copy
for each program folder. Click **Open backup folder** to
see where it went.

Only the latest backup of each chat is kept. Deleting the chat leaves
its backup intact. To restore one, exit all instances of yaca using that
data folder. Move any file with the same name out of the way and copy
the XML back to the same place under ``CONTEXT``.

   **Caution**  Backups omit model settings, activity logs and workspace
   files. The chats themselves may contain code, logs and tool results.
   Restrict access to the backup folder accordingly.

9.4 Activity logs
~~~~~~~~~~~~~~~~~

Right-click a chat, copy its ID and look for that ID in ``LOG`` to find
out when the task started and stopped. yaca leaves message text, keys
and command contents out of the activity log.

The default is one text file a day. You can also start a new file every
hour or at a given size. Old logs stay on disk.

.. image:: docs/screens/en/logging.png
   :alt: Activity log settings and file rotation options
   :align: center


10. Troubleshooting
-------------------

============================  ==============================================
Symptom                       What to check
============================  ==============================================
Model required                Enter the endpoint, model and any required key,
                              then send the message again.
``HTTP 401``                  Check that the key belongs to this service.
``HTTP 404``                  Compare the full API path with section 3.3.
``cannot resolve``            Check the host name, DNS and proxy settings.
``cannot connect``            Check the port, the service and any proxy.
                              For a remote model, check the host address.
``certificate check failed``  Check the system clock and the certificate.
Saved key reported damaged    Choose **Edit** and **Replace key**, then enter
                              the API key again.
Unable to change files        Check that the model supports tool calls, the
                              mode allows writing and your Windows account
                              can write to the folder.
PowerShell not found          Try both names in section 6.2. Otherwise use
                              Windows commands or the built-in Lua.
Model did not change          Use the list beside **Send**. A running task
                              keeps the model it started with.
Settings or chats not saved   Check write access, free space and XML size.
                              If another window changed the file, keep a
                              copy of your draft before reopening it.
============================  ==============================================

The manual also lists common messages word for word. If yaca says
“The chat could not be opened”, paste that into the search box to find
out which files you still have and what you can do next.

.. image:: docs/screens/en/troubleshooting.png
   :alt: Looking up the message about a chat that could not be opened
   :align: center


11. The built-in manual
-----------------------

If you're about to put a copy of this README on your USB drive, you can
save yourself the trouble. Press ``F1`` or choose **Help > Getting
started**. The manual is part of ``yaca.exe``. You can read it offline,
even before you've set up a model.

**Basics** contains all 13 chapters of this README and 20 illustrations.
A still takes the place of the task recording. Click a picture to
enlarge it and press ``Esc`` to go back.

**Advanced** has another 19 topics. For instance, on the very same
64-bit PC, the ``System32`` folder you see in Explorer and the one a
32-bit program like yaca sees may be two different folders. For an
explanation and a way to get the agent to the right file, see
**Advanced > Working on older Windows**.

.. image:: docs/screens/en/guide.png
   :alt: Working on older Windows in the Advanced part of the built-in guide
   :align: center

There's also a routine for on-site troubleshooting, an account of what
happens during a task, a discussion of long chats, the list of preset
models, instructions for storing and unlocking keys, prompts, tools and
permissions, a ``config.ini`` reference and the command-line options.
The last four topics deal with error messages.

The search box on the left looks through titles and text in both
parts. Try ``Sysnative`` for the example above, or paste in a message
you've just seen. **Previous** and **Next** follow the filtered list.
By default you can keep scrolling at either end of a page to turn it.
Clear **Scroll across pages** if you prefer to stay on the same page.


12. Building from source
------------------------

On Windows you'll need Git for Windows, Lua 5.5 and the MSYS2 i686
toolchain. The packages are ``mingw-w64-i686-gcc``,
``mingw-w64-i686-binutils`` and ``mingw-w64-i686-zlib``.

Run these two commands in the repository root.

.. code:: bat

   lua55 tools\build.lua
   build\host\lua.exe test\run.lua

The first builds ``build\out\yaca.exe`` and the second runs the unit
tests. For a release build, ``lua55 tools\build.lua dist`` produces
``build\release\v1.0\yaca.exe``.


13. License and credits
-----------------------

.. image:: docs/credits/lua.png
   :alt: Lua logo
   :height: 56
   :align: left

.. image:: docs/credits/mingw-w64.png
   :alt: MinGW-w64 logo
   :height: 56
   :align: left

yaca uses Lua, LuaInstaller, MinGW-w64, Mbed TLS, Mozilla CA, Expat,
MD4C, libarchive, zlib, SQLite, LPeg, PCRE2 and libyaml.

The Lua logo is copyright © 1998 Lua.org, graphic design by Alexandre
Nakonechnyj. The MinGW-w64 logo by Dave Gauer is licensed under
CC BY-SA 4.0. Other projects either have no logo or ask for permission
to use it, so they're credited by name.

The prompts and agent loop draw on Codewhale, DeepSeek Harness,
OpenCode, Pi, Claude Code and OpenAI Codex. The interface owes much to
Windows Common Controls and IBM Carbon. The service marks and GitHub
logo belong to their respective owners. **Help > Credits** has the
notices offline.

yaca is free software under the GNU General Public License version 3.
See `LICENSE <LICENSE>`__ for the full text and
`THIRD_PARTY_NOTICES <THIRD_PARTY_NOTICES.rst>`__ for third-party notices.

`Project home <https://github.com/Water-Run/yaca>`__

One last thing. If you find you can't reach GitHub once you're on site,
the manual is still a press of ``F1`` away.
