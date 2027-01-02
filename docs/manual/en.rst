yaca Manual
===========

The manual inside the program. Press ``F1`` to open it.

English | `简体中文 <zh.rst>`__

.. contents:: Contents
   :depth: 1
   :local:


1. About
--------

yaca is short for Yet Another Coding Agent. It's a portable coding agent
with a graphical interface for older versions of Windows. There's no
shortage of coding agents. Most of them, though, have that little line
in the system requirements about "Windows 10, version 1809 or later."
Once you've got used to telling an agent what to do in plain English,
it's a nuisance to go back to doing things by hand every time an old
Windows machine needs attention.

That's what yaca is for. As befits a program with a name like Yet
Another Coding Agent, it's designed to run on versions of Windows
going all the way back to Windows 2000. Everything fits in a single
7.2 MB executable, down to the TLS library and root certificates for
HTTPS, so a freshly reinstalled old system needn't struggle to reach
the modern network. Double-click ``yaca.exe``, set up a model and
you're ready to go. You can easily carry a copy on a USB drive.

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

There's still room in those 7.2 MB for a full Markdown renderer, a
workspace tree, an archive extractor, a Git repository viewer, side
questions (``/btw``), animation, notification sounds and even an illustrated
manual.

One real case was a freshly reset Windows 8 tablet, which had an Atom
Z2760 without out-of-order execution, 2 GB of RAM and eMMC, and
network components that could not reach modern sites. Started from a
USB stick, ``yaca.exe`` first used its bundled TLS and root
certificates to get web access and downloads working, then looked
things up and ran commands, and finished the basic environment setup
well and smoothly. Hopefully yaca proves just as helpful to you in
other older environments too.

.. _LuaInstaller: https://github.com/Water-Run/luainstaller

.. image:: ../motion/en/task.png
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

2.1 System requirements
~~~~~~~~~~~~~~~~~~~~~~~

=============  =============================================================
Windows        Windows 2000 through Windows 11, x86 or x64. Windows Me
               and Windows CE are not supported.
Processor      An i686 processor (Pentium Pro or later) or x64.
Storage        A writable folder with room for settings and conversations.
               By default it sits beside the program (section 9.1).
Model          An OpenAI-compatible or Anthropic Messages service with
               streaming and tool calls.
Connection     Access to the service, directly or through an HTTP proxy.
               The proxy settings of Windows apply by default.
=============  =============================================================

For recovery work in Windows PE, use an image that can run 32-bit x86
desktop programs. A standard 64-bit Windows PE image cannot run yaca.
If RichEdit is absent, yaca displays conversations as plain text. File
pickers require the Windows common dialogs. Check the drive letters and
the network connection. Keep the data folder on writable storage that
survives a restart. Use password protection for a portable API key.

yaca obviously can't come with a model, and it doesn't give away API
keys either. You need a model connection of your own. Common providers
have presets, so it's enough to select a model and enter your API key.

There are three ways to store the key. For use on one computer, choose
Windows protection. For a USB drive used on several computers, choose
password encryption. As for plain text, unless you're wealthy enough not
to mind other people using your API key too, better not. Section 3.2
describes the differences.

The clock on an old machine is often wrong. With a dead motherboard
battery, it may well be the year 2000 again after every boot. As far as
that machine can tell, today's certificates aren't valid yet, and the
checks will fail. Set the clock before you connect.

2.2 Starting yaca
~~~~~~~~~~~~~~~~~

Put ``yaca.exe`` in a writable folder, such as ``D:\yaca``, and
double-click it. There's nothing to install.

On the first run, yaca creates a ``__yaca__`` folder beside the program
for its settings and conversations. If the program folder isn't
writable, it uses the local application data folder of the current
Windows user. You can also choose a location yourself (section 9.1). If
yaca reports data it doesn't recognize at startup, see section 9.2.

If you copied ``yaca.exe`` from a USB stick, you can also run it right
from the stick, with settings and conversations kept on the stick as
well. See sections 9.1 and 9.2.

2.3 First run
~~~~~~~~~~~~~

Click **Connect model** and set up a model as described in chapter 3.
Then choose a workspace and enter a task.

.. image:: ../images/en/start.png
   :alt: New chat tab with the workspace, examples and task editor
   :align: center

You can also drop a folder on ``yaca.exe`` in Explorer to open it as the
workspace. The equivalent command is as follows.

.. code:: bat

   yaca.exe "C:\Logs"

The workspace is where the agent works on files. It's separate from
yaca's own data folder. In this example the agent works in ``C:\Logs``,
while settings and conversations stay in ``__yaca__``.

2.4 Quitting and restarting
~~~~~~~~~~~~~~~~~~~~~~~~~~~

By default, the **×** at the top right minimizes yaca to the
notification area. Running tasks continue.

If you double-click ``yaca.exe`` while a copy is using the same data
folder, a dialog shows its version, start time, program path and the
number of conversations in progress. **OK** dismisses the dialog.
**Bring to front** restores the existing window. **Close running yaca**
has the same effect as **File > Exit**.

To quit, choose **File > Exit**. **File > Restart application** reopens
the current saved chat after the restart. The tray icon and the close
button are configured in **Settings > General**.

If you log off or shut down while a task is running or a draft is unsent,
Windows lists yaca with the reason and lets you decide whether to go on.
Windows XP cancels the request instead, and yaca then shows the reason.


3. Connecting a model
---------------------

3.1 Connection details
~~~~~~~~~~~~~~~~~~~~~~

Click **Connect model** in a **New chat**, or choose
**Settings > Model connections** (``Ctrl+,``). Click **Add** and select
the service that issued your API key.

.. image:: ../images/en/providers.png
   :alt: Choose a provider by its icon or select Custom
   :align: center

Take **DeepSeek** as an example. The preset supplies the protocol and
endpoint, so you only select a model and enter the API key. If the model
isn't listed, choose **Other model** and enter its name.

.. image:: ../images/en/connection.png
   :alt: Choose a DeepSeek model with Windows protection selected
   :align: center

Click **Test connection**. The time taken is shown when a reply arrives.
Then click **Save** or press ``Ctrl+S``. The test only sends ``ping``.
That proves somebody is there, not that they can do the work. To find
out whether the model can use tools, try the example in chapter 4.

3.2 Three ways to store an API key
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

**Key storage** is set separately for each connection.

================================  ==========================================
Method                            When to use it
================================  ==========================================
**Windows protection**            One computer, one Windows account.
**Password encryption**           A USB drive, several PCs or more than
                                  one Windows account.
**Plain text (not recommended)**  A short test where you need to edit the
                                  key directly in ``config.ini``.
================================  ==========================================

**Windows protection** uses the Windows Data Protection API (DPAPI) and
needs no extra password. It's the default for new connections if the
current account supports it. The key is tied to your Windows account on
this computer. It can't be unlocked under another account, or on another
computer after copying ``__yaca__``. Not even by you.

.. image:: ../screens/en/keys.png
   :alt: Password encryption with the key and both password fields masked
   :align: center

**Password encryption** doesn't have this restriction. You enter the
password the first time a connection is used in each run of yaca. You
can also click **Unlock key** in advance and **Lock key** when you're
done. This is the default if Windows protection is unavailable.
Passwords take 3 to 36 characters, API keys up to 8,192 bytes.

   **Caution**  yaca doesn't save the password. If you forget it, the
   only option is **Replace key**. The password hint is saved in plain
   text. Don't put the password or API key in it.

**Plain text (not recommended)** writes the API key directly to
``config.ini``. The good news is that you can edit it in Notepad. The
bad news is that anyone else can read it in Notepad. After a switch to
encryption, older copies of ``config.ini`` still contain the plain text.
Encryption isn't retroactive.

   **Caution**  Only the API key is encrypted. Conversations, pictures,
   tool output and their backups are not. Don't unlock a key on a
   computer you don't trust.

3.3 Custom endpoints
~~~~~~~~~~~~~~~~~~~~

For a service without a preset, choose **Custom**, enter the endpoint
and model name, and check the port and path. If the service doesn't
require a key, leave **API key** blank.

=========================  =================================================
Protocol                   Example endpoint
=========================  =================================================
OpenAI Chat Completions    ``https://api.openai.com/v1/chat/completions``
Anthropic Messages         ``https://api.anthropic.com/v1/messages``
=========================  =================================================

**Complete endpoint URL** is on by default. The host name or a URL
ending in ``/v1`` is usually enough, and the full request URL appears
underneath. If your gateway uses an unusual path, turn this off and
enter the full URL. After changing the host, you need to enter the key
again.

.. image:: ../screens/en/custom.png
   :alt: The complete request URL below a custom endpoint ending in /v1
   :align: center

The **Connection alias** only identifies the connection within yaca. The
service receives the model name. You can also define the
**Reasoning levels**. List the values the service accepts in order, e.g.
``low,medium,high,max``. With **Default**, the parameter isn't sent.

   **Caution**  The model service receives the conversation, system
   information, project instructions and tool results. Check the
   endpoint and the files involved before working with customer records
   or credentials.

3.4 Switching between connections
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

You can set up several connections for the same model, for instance one
for everyday work and one for testing. Each keeps its own model name,
endpoint, key and the options in section 3.5. The proxy is not stored
per connection: configure it once under **Settings > Network**, where
model requests, web tools and Lua ``http`` requests all share it.

.. image:: ../images/en/connections.png
   :alt: The second row is selected while local-chat remains first
   :align: center

New chats use the first connection in the list, whichever row is
selected. Here the default is ``local-chat``. Drag the rows to change
the order. To change the model for the current chat only, use the list
beside **Send**. A model chosen during a task is used from the next
message on, and the status bar names the one at work. When a reply comes
from another model than before, its name appears next to **yaca**.

   **Caution**  A running task keeps the connection it started with. If a
   connection fails, yaca doesn't switch to another one. If you change
   providers and continue the chat, the new provider receives the
   history needed for the next request.

3.5 Connection options
~~~~~~~~~~~~~~~~~~~~~~

===============  ===========================================================
Setting          Description
===============  ===========================================================
Context length   Tokens the model can take at once. Set it to the model's
                 capacity. The default is 128,000.
Max output       Token limit for one reply, including reasoning. With 0,
                 the OpenAI protocol uses the server default. The
                 Anthropic protocol uses 64,000 for Claude 4.5 and later
                 and 8,192 for other models.
Timeout          Seconds to wait for a response. The default is 300.
===============  ===========================================================

.. image:: ../screens/en/options.png
   :alt: Context length, maximum output and timeout settings
   :align: center

Set the shared proxy under **Settings > Network**. Choose the **System
default**, **HTTP**, **HTTPS** or **SOCKS5** template and the
editor receives a sample address of that kind; replace the host and port
with your own values and click **Apply**. Leave it empty to follow the
proxy settings of Windows, enter ``direct`` to connect without a proxy,
or enter just ``host:port`` for an HTTP proxy. With credentials, write
``scheme://user:password@host:port`` for HTTP, HTTPS or SOCKS5. The account and password are
stored as plain text in the configuration file.

The proxy settings of Windows may include an automatic configuration
script. Addresses on this computer and in the local network are always
reached directly. If the proxy named in those settings does not answer,
yaca connects without it; a proxy you entered yourself never falls back
to a direct connection. A company proxy that accepts the Windows account
needs no further entry. An HTTPS proxy uses TLS to the proxy itself and
is verified against the root certificates bundled with yaca. SOCKS5
user name and password authentication is supported.

**Default reasoning** applies to new chats. A level selected in a chat
is saved with that chat. If you change the model, yaca picks a
comparable level.

3.6 Temporary chats
~~~~~~~~~~~~~~~~~~~

Temporary chats are useful for putting the same question to several
models. Select a connection in the list and click **Temporary chat**. It
isn't added to your conversations.

.. image:: ../screens/en/trial.png
   :alt: A temporary chat about Windows error 5
   :align: center

A temporary chat uses no tools, doesn't read the workspace and sends up
to eight previous exchanges. **Clear** or closing the window discards
the content. The chat is temporary. The token bill is not.


4. Checking a backup log
------------------------

4.1 Choose a workspace
~~~~~~~~~~~~~~~~~~~~~~

This chapter uses the example from chapter 1 to show the basics of yaca.
Create an empty folder and save these three lines in it as
``backup.log``.

.. code:: text

   08:30:00  INFO   Backup started
   08:30:04  ERROR  Access denied: D:\Archive\orders.zip
   08:30:05  INFO   Backup stopped

The folder used here is ``C:\YacaSample``. Drop it on ``yaca.exe``,
press ``Ctrl+Shift+O`` in yaca to choose it, or run this command.

.. code:: bat

   yaca.exe "C:\YacaSample"

.. image:: ../images/en/workspace.png
   :alt: The registered YacaSample workspace, with no chats yet
   :align: center

If you don't specify a workspace, yaca uses the last one. If that folder
no longer exists, it uses your profile folder. Changing the workspace
after a chat has begun starts a new chat.

A shared folder such as ``\\server\web`` can also be the workspace.
Commands that run there see it under a temporary drive letter, which yaca
removes when it exits. If the connection fails during a task, yaca waits
up to about 30 minutes for it and then goes on.

4.2 Read the log
~~~~~~~~~~~~~~~~

Click **R** to switch to **Readonly**, then send this message.

   Read ``backup.log``. Why did the backup fail?

.. image:: ../screens/en/read.png
   :alt: The read step, the three log entries and the reply in Readonly mode
   :align: center

You could have read a three-line log yourself. The point here is to see
whether the agent actually did. The original log lines appear below the
read step, so you can compare them with the reply. Line 2 says that
access to ``D:\Archive\orders.zip`` was denied. The backup stopped one
second later.

**Replied, no tool evidence** means that no tool succeeded in this turn.
To check a file, compare the reply with the original lines in the read
step. General questions may need no tools.

4.3 Ask a side question
~~~~~~~~~~~~~~~~~~~~~~~

A side question lets you ask something in passing during a task, without
interrupting the agent. Enter ``/btw`` followed by the question.
``/ask`` and ``Ctrl+J`` do the same.

.. code:: text

   /btw I can create files in that folder. Why did the backup fail?

.. image:: ../images/en/question.png
   :alt: A side question about account and file permissions
   :align: center

Recent text and some tool results from the main chat go with the
question, so you can simply say "that folder". A side question uses no
tools and can only draw on what's already there. The log doesn't say
which account runs the backup, so the reply above can only suggest
checking the account and the file permissions.

Each side question is answered on its own. The window keeps the last
eight answers until you close it. They aren't written to the chat file.
The question and the quoted content are still sent to the model.

4.4 Review a file change
~~~~~~~~~~~~~~~~~~~~~~~~

**Readonly** can't write files. Click **S** to switch to **Std**, then
send this message.

   Save the diagnosis as ``summary.txt`` in this folder.

.. image:: ../images/en/approval.png
   :alt: Proposed write to summary.txt with a countdown in the chat
   :align: center

In **Std**, the model reviews a write first. The picture shows the
countdown for the review. The model can allow or deny the write. If it
can't decide, the decision is yours. You can also click **Allow** or
**Deny** during the countdown. To approve every write yourself, see
section 5.2.


5. Permissions and approval
---------------------------

5.1 Choose a mode
~~~~~~~~~~~~~~~~~

The **S**, **R**, **Y** and **U** buttons below the editor select one of
four permission modes. The current mode shows its full name.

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

You can switch modes during a task. The new rules apply to actions that
haven't started. Actions already carried out are not undone.
**Readonly** is not an undo button.

Under **Settings > Permission modes** you can change the default mode,
the order of the buttons and whether switching to **Yolo** needs
confirmation. New and reopened chats start in the default mode. To see
the rules in effect for the current chat, choose **Chat > Permissions**.

.. image:: ../screens/en/permissions.png
   :alt: The workspace and the five rules in effect for this chat in Std mode
   :align: center

5.2 Configure User mode
~~~~~~~~~~~~~~~~~~~~~~~

You define the rules for **User**. Initially they're the same as for
**Std**. To approve every write yourself, for example, set **Write** for
**User** to **Ask each time** in **Settings > Permission modes**, then
click **U**.

.. image:: ../images/en/settings.png
   :alt: Default mode, mode order and User rules on the Permission modes page
   :align: center

There are five rules, for reading, writing, deleting, running commands
and Lua, and working outside the workspace. Each can be set to
**Allowed**, **Model review**, **Ask each time** or **Blocked**. If an
action involves several rules, the strictest one applies. A rename, for
example, involves both writing and deleting. Access through a link in
the workspace is also checked against the rule for working outside it.

**Model review** sends your requests in the conversation, the workspace, the
tool and the arguments to the current model in a separate request and asks
whether to allow the action. This costs one more model request. The time
limit is 36 seconds by default and can be set from 3 to 120. If the answer
is unclear, the decision is yours. If time runs out or the model service
fails, yaca calls you and goes on waiting or asking for up to about half an
hour. Until you decide, a later answer of the model still counts. The review
also goes on in another tab or a minimized window, so the task does not wait
for you to come back. If you change the permission mode while an action
waits for approval, the new mode decides about it.

**Details** shows the full arguments and stops the review. **Allow**
applies to this one action. yaca also asks for confirmation when the
same action comes up three times in a row, or when two actions alternate
for three rounds.

**Additional instructions for User mode** are sent to the model only in
**User**, for example "Explain each change before making it." Changes
take effect after a restart.

5.3 Windows account permissions
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

A permission mode can't go beyond the permissions of your Windows
account. If the account can't write to a folder, neither can **Yolo**.
Windows doesn't care which button you clicked. When you need
administrator rights, choose **Settings > Restart as administrator**. A
shield at the right of the tab strip shows that yaca is running as
administrator.

.. image:: ../screens/en/admin.png
   :alt: The notice shown when yaca is running as administrator
   :align: center

The restart restores the current workspace and saved chat without
running commands again. Drafts, side questions and unsaved settings are
lost, so deal with them first.

   **Warning**  The workspace only determines where relative paths start.
   Commands and Lua scripts can reach any location available to the
   current account, and Lua can run system commands. When working as
   administrator, check each operation before allowing it.

5.4 Letting the model operate yaca
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

The agent can operate the program itself through the built-in ``yaca``
tool, for example to move the third tab to the far left.
**Yaca tool access** in **Settings > General** determines what it can
do.

- **Off** doesn't offer the tool.
- **Read only** allows queries about the version, models, settings,
  tabs, workspaces, commands and so on.
- **Control** (the default) also allows switching and moving tabs,
  selecting models, changing the appearance, consulting the guide,
  marking and renaming the current chat, and so on.

.. image:: ../screens/en/access.png
   :alt: Yaca tool access set to Control, with mode switching turned off
   :align: center

The tool is subject to the permission mode as well. Moving a tab counts
as a write and isn't possible in **Readonly**. The tool can't read keys,
approve actions or grant permissions.

**Allow the model to switch permission modes (S, R, Y, U)** is a
separate option. It's off by default and available only with
**Control**. Whether a switch to **Yolo** needs confirmation still
depends on your setting.

Queries and pages are also available from the command line.

.. code:: bat

   yaca.exe --help
   yaca.exe --status --json
   yaca.exe --commands rename
   yaca.exe --page models

These commands show help, print a settings summary as JSON, look up the
rename command and open the model connection list, in that order.
Queries need **Read only** or **Control**, opening a page needs
**Control**. Query output can be redirected. Queries don't create a data
folder or change the settings.

5.5 Prompts
~~~~~~~~~~~

The same model works somewhat differently with different prompts. yaca
offers five styles in **Settings > Prompts**. The default is
**Codewhale**. Each is named after the project it's modeled on. The
prompts themselves were written for yaca.

.. image:: ../images/en/prompts.png
   :alt: Prompt styles, standing rules, compression and local environment
   :align: center

==============  ============================================================
Style           Approach
==============  ============================================================
**Codewhale**   List a numbered plan, report each finished step and
                close with changes, checks and remaining risks.
**DSH**         After DeepSeek Harness. Check at most two things at a
                time, explain each result and cite the evidence.
**OpenCode**    Read the project notes and a neighbouring file, make small
                edits and list the changed lines and the check.
**Pi**          Take the fewest steps, without remarks on the way, and
                answer in one to three sentences.
**CodeX**       After OpenAI Codex. Reproduce the problem, fix it, test
                edge cases and report cause, change and verification.
==============  ============================================================

**Standing rules** apply to all chats, for example
**Back up before editing configuration**. Point to a rule to see the
text sent to the model. Check whether the model followed the rule.
The permission mode determines whether an action can run.

With **Mask keys and passwords** enabled, yaca masks recognized
passwords, keys and tokens in new tool results before saving or sending
them. This check can miss sensitive information. Earlier records, user
input and operation arguments remain unchanged.

yaca tells the model about the Windows version, the available command
shells, the memory and the code page. You don't need to keep saying
"This is XP, there's no PowerShell, stop trying." The text is shown
under **About this computer**.

Changes to the style and standing rules take effect after a restart,
which lets the model service reuse its prompt cache.
**Context compaction** on the same page takes effect immediately
(section 7.4).


6. Files and commands
---------------------

6.1 File tools
~~~~~~~~~~~~~~

Just say what you want done. The agent chooses the tools.

===========================  ===============================================
Tool                         Purpose
===========================  ===============================================
``list``                     List names, sizes and modification times.
``read``                     Read text by line, from a given line or
                             counted from the end of the file.
``search``                   Find files by name or content, with regular
                             expressions if needed. Content searches in a
                             folder skip files over 2 MiB.
``write``, ``edit``          Create or overwrite files, or replace text.
``rename``, ``delete``       Rename, move or delete files and empty folders.
===========================  ===============================================

Two points matter on older machines.

The first is encoding. These machines went into service long before
UTF-8 took over the world. An old log without a byte order mark may come
out garbled. If so, name the encoding in your request, for example "Read
it as GBK." Edits keep the original encoding, and replacing part of a
file leaves the line endings elsewhere unchanged. If the new text can't
be represented in the original encoding, yaca refuses to write it.
Existing files can be edited or overwritten up to 32 MiB.

The second is file size. When ``search`` looks through a folder, it skips
files over 2 MiB and names them in the result. A single file can be of any
size, and the first and the last 150 matches are listed. A log cut short
by a power failure can still be read; the zero bytes left in it are
skipped and counted. Consecutive identical lines are combined before they
go to the model, with the line numbers and count. The chat still keeps
every line.

6.2 Command Prompt and PowerShell
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

yaca uses the command shells already on the computer. The default order
is ``pwsh``, Windows PowerShell, then CMD. You can change it in
**Settings > Command shells**. If CMD is all the computer has, of
course, there isn't much to sort.

.. image:: ../images/en/shells.png
   :alt: Displaying backup.log with the type command in CMD
   :align: center

You can also run commands yourself on this page. When you switch between
shells, each keeps its own working directory, variables, command history
and unfinished input.

``powershell.exe`` and ``pwsh.exe`` are separate programs, and older
versions of PowerShell may not support newer parameters. If you're not
sure of the version, have the agent run ``(Get-Host).Version``.

The agent's commands run in the background and take no input, so they
don't suit programs that ask for a password along the way. To stop the
agent from running commands, switch to **Readonly**, or set
**Shell and Lua** to **Blocked** in **User**.

6.3 Built-in Lua
~~~~~~~~~~~~~~~~

yaca includes Lua 5.5.1 and doesn't depend on the scripting tools on the
computer. For counting, parsing and batch processing, the agent can
write a script and run it locally. To count the failed backups for each
day of a month, for example, only the result needs to go to the model.
There's no need to pay it by the token to count.

.. image:: ../images/en/lua.png
   :alt: Checking a Lua script that reads the backup log
   :align: center

The script in the picture reads the first 64 KiB of ``backup.log`` and
prints the lines containing ``ERROR``. You can also run your own scripts
in **Settings > Lua**. **Check syntax** checks a script without running
it.

The extension libraries include SQLite, PCRE2 and LPeg, along with
libraries for CSV, JSON, XML and INI. Others query the registry,
services, processes, startup entries, event logs and the battery, add
up the size of folders, or check DNS and TCP ports. The ``http``
library opens web pages and downloads files through the TLS in yaca, so
it also works where the TLS of Windows is too old. Scripts use the
libraries by name or load them with ``require``. Point to **Enable
extension libraries** for the full list.

Lua shares one permission with commands. It can also be turned off for
the model alone. The extension library switch applies both to scripts
you run and to the agent. SQLite is read-only by default.

   **Caution**  Scripts you run yourself have the permissions of the
   current account and aren't reviewed by the model. Read the code first
   and run only scripts you trust.

6.4 View code/text
~~~~~~~~~~~~~~~~~~

To check a file yourself, drop it on ``yaca.exe`` or choose
**Tools > View code/text...**. The viewer provides line numbers and
syntax highlighting, and the status bar shows the encoding. Large files
are read in pages of up to 128 KiB. The viewer is read-only. To make
changes, click **Open in Notepad**.

.. image:: ../screens/en/viewer.png
   :alt: The log viewer showing line numbers, encoding and file size
   :align: center

6.5 Git repository
~~~~~~~~~~~~~~~~~~

**Tools > Git repository viewer** shows the branch and commit history of
a local repository. Git doesn't need to be installed. The history
follows the first parent for up to 100 commits. SHA-1 repositories are
supported, for viewing only.

.. image:: ../screens/en/git.png
   :alt: The main branch, its recent commits and the selected commit message
   :align: center

6.6 Extracting an archive
~~~~~~~~~~~~~~~~~~~~~~~~~

Drop a single-volume ZIP, RAR, RAR5, TAR, TGZ or CAB file on
``yaca.exe``, or choose **Tools > Archive tool**, then specify a new
local folder for the files. If Chinese file names in an old ZIP come out
garbled, change the encoding to **GBK** or **Big5**.

.. image:: ../screens/en/archive.png
   :alt: The three files in backup.zip and the proposed destination folder
   :align: center

An archive can be up to 64 MiB with up to 4,096 entries. The extracted
files can be up to 32 MiB each and 256 MiB in total. Encrypted and split
archives, ZIP64, links and some compression methods are not supported.

6.7 Web search and page fetch
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

The agent can search the web and read pages when the answer isn't on the
computer. Both tools are on by default and can be switched off separately
in **Settings > Web**. They follow the **Read** permission like the file
reading tools, so they remain available in Readonly mode and are blocked
when the **Read** rule is **Blocked**. Search returns a title, link,
snippet and, when the service provides one, a date. Fetched pages are
converted to Markdown, plain text or HTML.

Local fetching handles static HTTP and HTTPS pages, including redirects
and the encoding declared by the server or page, up to 2 MiB. Pages whose
content depends on scripts may look empty locally. Configure a remote
extractor in **Settings > Web** to render such pages when the local text
is too short or the request fails. Remote extraction sends the address to
a third party; leave the remote mode at **Off** for pages that must not
leave the machine.

Search uses AnySearch, which accepts an API key or a limited anonymous
quota, or Tavily, which needs an API key. **Auto** selects AnySearch when
both are configured. Remote extraction can use Jina Reader (optional
key), AnySearch Extract or Tavily Extract (both need a key). In **Auto**,
when local fetching fails or a scripted page has almost no readable
text, remote extraction prefers AnySearch or Tavily when a key is
configured and otherwise tries the keyless Jina Reader; choosing a named
service sends pages straight to that service. API keys are set in the
key dialog under **Settings > Web**. Each key may be stored as plain
text or protected with the current Windows account or a password; a
protected key is not used when locked or under another account, and
never falls back to plain text. A password-protected web key opens an
unlock dialog the first time a tool needs it in the current run;
cancelling the dialog sends no request.

Model requests, web search, web fetch, their remote extraction requests
and ``http`` requests from Lua scripts all use the shared proxy under
**Settings > Network**; when it is empty they follow the Windows proxy
settings. That page offers **System default**, **HTTP**, **HTTPS**,
**SOCKS5** and **Direct** templates; replace the sample address and click
**Apply**. A Lua script can still pass ``proxy=false`` to ``http.get``
or ``http.get_all`` for a direct connection, or ``proxy="host:port"``,
``proxy="socks5://host:port"`` and similar forms for another proxy. Raw
sockets in Lua (``net.tcp``, ``net.resolve``) and programs run through
the shell tools do not use this proxy.


7. Conversations and tasks
--------------------------

7.1 Sending messages during a task
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

You can keep sending messages while a task is running. There are three
ways to do so.

===============  ========  =================================================
Default key      Action    Effect
===============  ========  =================================================
``Enter``        Guide     Add the instruction to the next request without
                           interrupting the current step.
``Ctrl+Enter``   Insert    Interrupt the request or a cancellable tool and
                           send the message at once.
``Alt+Enter``    Queue     Send after the current task, in arrival order.
===============  ========  =================================================

Use **Guide** to add a requirement, such as "Only check today's logs."
Use **Insert** for an immediate correction, such as "That was the wrong
folder." Use **Queue** for follow-up work, such as "Write a report when
you're done." Until a guide or queue message is sent, a line above the
editor shows the latest one.

.. image:: ../images/en/priorities.png
   :alt: Send action order and Enter behavior
   :align: center

Drag the actions into a different order in
**Settings > Input and sending**. The **Send** button uses the first
one. If you prefer ``Enter`` to start a new line, select
**Swap Enter and Shift+Enter**.

Tasks in different tabs can run at the same time. Pressing ``Esc`` twice
or **Stop** stops only the current task. Unsent messages return to the
editor, and changes already made remain. On older systems, a child
process may still be running. If yaca asks you to check child processes,
inspect the processes and files before deciding whether to try again.

7.2 Find and resume a conversation
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Press ``Ctrl+O`` to find an earlier conversation by title, workspace or
full conversation ID.

Long conversations open with the most recent messages. Scroll up to the
beginning and click **Load more** to add earlier messages above. Your
reading position stays where it is, and you can do this while a task is
running. The draft, saved conversation and model context are unchanged.

.. image:: ../images/en/history.png
   :alt: Finding the earlier log investigation by searching for backup
   :align: center

When the connection breaks or the service is temporarily unavailable, yaca
first retries by itself, and the status bar shows the wait. If a connection
that has worked before loses the network, a server in between cannot reach
the model, or the computer that runs the model is short of memory, yaca
waits for about 30 minutes at most and goes on once it is back. If that
doesn't help, or the task reaches the step limit for one turn, the task
stops. Choose **Chat > Resume task** to go on. When a reply reaches the
output limit, the model continues it by itself. If it is still unfinished
after a few times, the status is **Cut short**, and the same command
continues it.

When a task resumes, yaca gives the saved conversation to the model.
Earlier commands are not run again. If the power failed while a file was
being written, the file may have changed even though the chat has no
result for it. Check before you resume.

7.3 Mark and manage conversations
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Press ``Ctrl+D`` to mark the current chat and again to unmark it. Marked
chats come first under **Recent and marked**. The list shows 12 recent
chats by default, which you can change in **Settings > General**. Use
``Ctrl+O`` to find older ones.

You can archive a chat you have finished with. Right-click it in a list,
or choose **Chat > Archive chat**. Archived chats no longer appear in the
navigation pane or on the start page. Their files, marks and backups stay
as they are. Press ``Ctrl+O`` and click **Archived** to view, open or
restore them. An archived chat is read-only until you click
**Unarchive**. A chat with a running task cannot be archived.

To the right of the title, yaca shows the start time and task duration,
last reply and elapsed time, context use and compactions, steps and
messages, and tokens and file size. **Duration** covers the latest task.
**Elapsed** starts at the first message and includes the time between
tasks. In a narrow window, columns are left out from the right.

The title is also the name of the XML file. Rename a chat in yaca with
``F2``. Its ID and mark stay the same. A rename during a task takes
effect at the end of the turn. The context menu can copy the
conversation ID, XML path or workspace, or open the XML. Don't edit the
XML while the chat is open.

Point to a message and click **Info** to see how many tokens the reply
used. The bottom of the window shows the time to first token (TTFT) and
the output speed. A figure marked ≈ is an estimate and is updated when
the service reports its usage.

.. image:: ../screens/en/info.png
   :alt: Conversation details showing the model, timings, usage and workspace
   :align: center

7.4 Copy, compact or delete
~~~~~~~~~~~~~~~~~~~~~~~~~~~

**Chat > Copy last reply** or ``Ctrl+Shift+C`` copies the Markdown
source of the reply. For a single piece of code, point to the block and
click **Copy code**.

.. image:: ../screens/en/copy.png
   :alt: Copy code appears when the pointer is over a command
   :align: center

In a long conversation, yaca summarizes the earlier part to stay within
the model's context length. By default this happens when the next
request is expected to take up 75% of the context window. You can set
this to between 50% and 95% in **Settings > Prompts**, or choose
**Chat > Compact context** to compact it yourself. After a change to a
model with a smaller context window, the next message often starts with a
summary. yaca tells you so when you choose the model.

A summary can take minutes. The status bar shows how many tokens are being
read, how many characters have been written and the time taken. You can
stop at any time, which leaves the conversation as it was.

Compaction costs one more model request and only changes what is sent to
the model. The XML still holds the whole conversation, so the file
doesn't get smaller. This won't free up any space on your USB drive.

Delete conversations in **All chats**. Deleting the record doesn't mean
it never happened. Files the agent has changed stay changed.

7.5 Reading Markdown
~~~~~~~~~~~~~~~~~~~~

yaca can also open local Markdown files. Press ``Ctrl+M`` to choose one,
or drop the ``.md`` file on ``yaca.exe``.

.. image:: ../images/en/markdown.png
   :alt: The Markdown viewer with a heading, table, tasks, quote and log block
   :align: center

**Show source** switches to the source and **Copy source** copies all of
it. **Chat > View last reply** uses the same viewer. If you open the
file with **View code/text...**, the source comes first. Click
**Markdown preview** to switch and press ``Esc`` to go back.

The viewer accepts UTF-8 and local ANSI text up to 2 MiB. For images in
the document, it shows only the description and address and doesn't
download anything.


8. The interface and keyboard shortcuts
---------------------------------------

8.1 Tabs, files and pictures
~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Tabs work much as they do in a browser. ``Ctrl+T`` opens one, ``Ctrl+W``
closes it, and you can drag them into a different order. Each chat has
its own workspace, model, reasoning level, permission mode and draft. A
chat with no messages leaves no history when closed. If nothing has been
typed in it either, it closes by itself when you switch to another chat.
When there are too many tabs, idle chats that you haven't looked at for
longest close first. Open them again from the list.

The tree on the left lists chats by folder. Folders in between that hold
nothing else share a row with the next one, for example
``Desktop\Work\Tool``. A folder with a dot has chats of its own. While a
task is running, the path from the folder up to the drive is highlighted.
Amber means it's waiting for approval, red means it failed. On a small
screen, press ``Ctrl+B`` to hide the navigation pane.

Add files and pictures with the **+** below the editor or paste them
with ``Ctrl+V``. A file copied in Explorer is pasted as a path, and the
agent reads it under the current permissions. A pasted screenshot is
sent as a picture.

Right-click a file path in the editor, or the thumbnail of a picture
that came from a file, to **Open file**, **Open folder in Explorer**,
**Copy file** or **Copy path**. A pasted screenshot offers only
**Copy**, which puts the picture back on the clipboard.

.. image:: ../screens/en/attachment.png
   :alt: A screenshot attached to a draft question
   :align: center

The model has to support pictures. Use PNG or JPEG, up to 4 MiB each and
four per message. The total, including pictures waiting to be sent,
can't exceed 8 MiB. In a chat with many pictures, each request includes
only the most recent ones, up to 20 pictures and 16 MiB in total.

   **Caution**  Pictures are sent to the selected service and saved in
   the chat XML and its backups. Later requests may include them again.
   Check the picture and any information attached to the file before
   sending it.

8.2 Menus and general settings
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

The settings button at the top right opens Settings. Click it again to
return to the previous tab. The **Settings** menu opens a particular
page directly. Options marked with an asterisk take effect after a
restart, most others immediately.

.. image:: ../images/en/general.png
   :alt: General settings: language, dates, window, navigation, data location
   :align: center

You can also choose **Settings > Open configuration file** and edit
``config.ini`` in Notepad. For the next half hour, saved changes are
loaded automatically. If the file contains an error, the previous
settings remain in effect. If you need longer, exit yaca before editing.

8.3 Colors and animation
~~~~~~~~~~~~~~~~~~~~~~~~

By default yaca switches to light colors at ``07:15`` and to dark colors
at ``18:45``, local time. This doesn't depend on whether Windows
supports dark mode. Windows 2000 has never heard of it.

.. image:: ../images/en/appearance.png
   :alt: Colors, time interval, display, conversation and viewer options
   :align: center

The light hours, a fixed theme, high contrast, text size (80% to 150%),
fonts, message times and the display of reasoning are all set in
**Settings > Appearance**. Double-click a slider to restore its default.

.. image:: ../motion/en/welcome.png
   :alt: A new chat opens and the satellite circles the planet once
   :align: center

The animated logo shows the current state. While yaca waits for the
model, the satellite orbits the planet. Once the reply begins, the
planet speaks in the main chat and the satellite in side questions.
While an action is waiting for approval, the satellite stops.

Clear **Enable animations** to turn these effects off. The frame rate is
lower over Remote Desktop, and animation is disabled in high contrast.

.. image:: ../images/en/dark.png
   :alt: Task, log severity labels and tool outcome in the dark theme
   :align: center

8.4 Notification sounds
~~~~~~~~~~~~~~~~~~~~~~~

You probably won't sit and watch the agent work. Sounds can tell you
when a task is done, an action is waiting for approval and so on.

.. image:: ../screens/en/sounds.png
   :alt: Four groups of sounds, volume control and preview buttons
   :align: center

There are 21 sounds in four groups, all synthesized by yaca. You can
preview each one and turn it on or off in **Settings > Sounds**. The
master switch takes effect after a restart, the volume and individual
switches immediately. **Approval needed** plays only when the decision
is yours. While you use another program, the yaca button on the taskbar
flashes as well.

8.5 Keyboard shortcuts
~~~~~~~~~~~~~~~~~~~~~~

The common shortcuts are listed below. Press ``Ctrl+F1`` to see them in
the program.

.. image:: ../screens/en/shortcuts.png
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
``Esc``                   Twice: stop the task. Once: close a utility tab
``Ctrl+Shift+C``          Copy the last reply
``Ctrl+D``                Mark or unmark a chat
``Ctrl+F``                Find text. ``F3`` finds the next match
``Ctrl+B``                Show or hide the navigation pane
``F1``                    Open Getting started
``Ctrl+F1``               Show keyboard shortcuts
========================  ==================================================

8.6 Entering commands
~~~~~~~~~~~~~~~~~~~~~

Type ``/`` in the editor to list the commands and press ``Tab`` to
complete one. Some commands take an argument. Type ``/model`` and a
space, for example, to choose a model. ``/commands`` lists all commands
and accepts a word to filter by. To send the command itself to the
agent, add another slash, as in ``//model 2``.

You can change the command prefix in **Settings > Input and sending**.
The default slash is used below.

.. image:: ../screens/en/commands.png
   :alt: The local command reference for chats, models and permissions
   :align: center

==========================  ==============================================
``/ask``                    Add a space and a question. ``/btw`` also works.
``/std``, ``/readonly``     Switch to standard or read-only mode
``/yolo``, ``/user``        Switch to Yolo or User mode
``/new``, ``/recent``       Start a chat or open the chat list
``/history log``            Find chats matching ``log``
``/marked log``             Search marked chats for ``log``
``/archived log``           Search archived chats for ``log``
``/archive``                Archive or restore the current chat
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

By default yaca checks GitHub for stable releases at startup. The check
is unrelated to the model connection and can be turned off where
internet access is limited.

.. image:: ../images/en/updates.png
   :alt: Available updates with automatic checks disabled
   :align: center

yaca only checks for updates. It doesn't install them, and it certainly
won't pick your busiest moment to restart. To update, click
**Open GitHub Releases**, download the new ``yaca.exe`` and check its
SHA-256 digest. Then exit yaca, back up the data folder and replace the
old ``yaca.exe``.


9. Portable data and project instructions
-----------------------------------------

9.1 The data folder
~~~~~~~~~~~~~~~~~~~

By default, copying ``yaca.exe`` together with the ``__yaca__`` folder
beside it takes all settings and conversations along. Whether the keys
work on another computer depends on the storage method in section 3.2.

============================  ==============================================
``__yaca__\config.ini``       Connections, permission level, language,
                              appearance and last workspace
``__yaca__\config.last.ini``  The settings as last saved, used when the
                              configuration is damaged
``__yaca__\CONTEXT``          One XML file per chat, organized by workspace
``__yaca__\Archive``          Older files archived with your confirmation
``__yaca__\LOG``              Activity logs, split by time or size
``__yaca__\AGENTS.md``        Optional instructions for all workspaces
============================  ==============================================

There are three choices under **Settings > General > Data location**.

- **Beside the program** uses the ``__yaca__`` folder above.
- **For this Windows user** uses ``%LOCALAPPDATA%\yaca``, which suits a
  program kept on read-only media.
- **Chosen folder** records the path in ``yaca-data.txt`` beside the
  program.

.. image:: ../screens/en/data.png
   :alt: The three data locations and the Switch and restart button
   :align: center

At startup yaca looks in turn for the folder given with ``--data``,
``__yaca__``, the folder named in ``yaca-data.txt`` and the local user
folder. Choose **File > Open data folder** to see which one is in use.

If the folder named in ``yaca-data.txt`` cannot be used at startup, for
example because the network is not connected yet, yaca asks whether to check
again, to use the local user folder this time or to exit.

``--data`` applies to a single run.

.. code:: bat

   yaca.exe --data "D:\YacaTest"

Conversations are stored by workspace, one XML file each, up to 32 MiB.
Those for ``C:\Logs``, for example, are in ``__yaca__\CONTEXT\C\Logs``.
The result of each operation is saved before the next one begins.

Put standing instructions for the agent in ``__yaca__\AGENTS.md``. They
apply to all workspaces. Instructions for a single project belong in the
project folder. In the current workspace, yaca looks for ``AGENTS.md``,
``CLAUDE.md`` and ``YACA.md`` in that order and reads only the first one
it finds. Before working on somebody else's project, check what the file
says.

With a short context, yaca shortens the tool descriptions. If an
instruction file could not be loaded in full, the chat lists its name.
Check what was omitted. If necessary, shorten the file or choose a model
with a longer context.

9.2 Archiving and moving data
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

The USB drive that was ``E:`` at home may be ``F:`` on site, and that's
fine. If the data folder and workspace are on the same removable drive,
yaca records the workspace by its position on that drive, and the
conversations can still be found.

Exit yaca before removing the drive. If it disconnects, reconnect the
original drive. When a conversation is marked **Conversation not saved**,
choose **Retry save**. This saves the conversation without contacting the
model or running commands again. If the drive letter changed, exit after
saving and reopen yaca from its new location.

If yaca cannot match an old drive letter to a workspace, it asks you to
choose the folder when you open the conversation. Check its contents
first. A folder with the same name may be on another drive.

If a project has moved, right-click the original folder in the tree and
choose **Relocate**. yaca moves only the conversations and marker. Move
the project files yourself.

   **Caution**  Check the path and chat count before confirming
   **Remove workspace**. This deletes the XML files for that folder's
   chats. Project files, chats in separately registered subfolders and
   external backups remain.

To change the data folder, make your choice under **Data location** and
click **Switch and restart**. An existing yaca profile is used directly.
The two folders are never merged. To copy the current profile, choose a
new or empty folder. The previous folder beside the program or for the
local user is renamed and kept as a backup. A custom folder stays in place.

If you cannot switch after starting with ``--data``, exit and start normally
before choosing the data folder. When copying from a USB drive to local
storage, workspaces on that drive keep its current letter. Use **Relocate**
if the letter changes.

**Restore defaults…** renames ``config.ini`` and creates a new one with
the default settings. Model connections have to be set up again.
Conversations, logs and archives are not affected.

If yaca finds data it doesn't recognize at startup, it asks first.
**Yes** moves the listed items to ``Archive`` and creates the files it
needs. **No** exits without making changes.

When you open a chat whose file is damaged, yaca reads the messages that
are still complete and asks whether to save them as a new chat. The file
itself stays unchanged. Actions without a saved result are marked as
interrupted. If you choose **No**, or nothing can be read, yaca offers a
repair prompt, as it does for a damaged configuration file. Check the
paths and content in it before sending it to a model.

To uninstall yaca, exit it and delete ``yaca.exe``. There's no wizard,
and nobody will ask why you're leaving. Keep or delete the data folder,
``yaca-data.txt`` and any separate backups as needed.

   **Warning**  ``config.ini`` and archived settings may contain
   plain-text keys. Conversations may contain command output and file
   contents. Remove this data from a USB drive before giving it to
   anyone else.

9.3 Backing up conversations
~~~~~~~~~~~~~~~~~~~~~~~~~~~~

To back up automatically, choose a backup folder in
**Settings > Backup and logs** (the default is ``C:\YACABAK``) and
select **Back up conversation XML when a task ends**. This is off by
default. You can also select individual chats and back them up by hand.
If yaca runs from a USB drive, it's best to keep the backup on the
computer. An original and a backup on the same USB drive also get lost
together.

.. image:: ../images/en/storage.png
   :alt: Backup and logs with automatic backups still off
   :align: center

**Check status** compares the originals with the backups. **Synced**
means the two were identical byte for byte at the last check. Each
combination of computer and data folder has its own set of backups.
Click **Open backup folder** to see where it is.

Backing up a conversation again updates its copy. Deleting the original
leaves the backup in place. If a new chat in the same workspace uses the
old title, the earlier copy is kept under ``Retained`` in a folder named
after the original chat ID.

To restore a chat, exit any yaca using this data folder, move aside any
file with the same name and copy the XML from the selected backup's
``CONTEXT`` folder, keeping the same directory structure.

   **Caution**  Backups don't include model settings, activity logs or
   workspace files, but conversations may contain code, logs and tool
   results. Restrict access to the backup folder accordingly.

9.4 Activity logs
~~~~~~~~~~~~~~~~~

Activity logs are kept in the ``LOG`` folder. They record events such as
the start and end of a task, and the HTTP status or system error number
of a failed one, but not message text, keys or command contents.
Right-click a conversation to copy its ID, then search the logs for that
ID to find its entries.

The default is one text file a day. You can also split the logs by hour
or by size. Old logs aren't deleted automatically.

.. image:: ../screens/en/logging.png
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
``memory guard``              The computer that runs the model is short of
                              memory. yaca tries again by itself. If that
                              does not help, run fewer tasks at once.
``certificate check failed``  Check the system clock and the certificate.
                              If your company issues its own, its authority
                              must be trusted in Windows.
Saved key reported damaged    Choose **Edit** and **Replace key**, then enter
                              the API key again.
Unable to change files        Check that the model supports tool calls, the
                              mode allows writing and your Windows account
                              can write to the folder.
PowerShell not found          Try both names in section 6.2. Otherwise use
                              Windows commands or the built-in Lua.
Model did not change          Use the list beside **Send**. A running task
                              keeps the model it started with. To switch
                              now, stop it and choose **Chat > Resume
                              task**.
Damaged settings at startup   Choose **Yes** to restore the settings as
                              they were last saved.
Settings or chats not saved   Check write access, free space and XML size.
                              If another window changed the file, keep a
                              copy of your draft before reopening it.
============================  ==============================================

Other messages can be looked up in the built-in manual. Paste the text
of a message into its search box, for example "The chat could not be
opened", to find an explanation and what to do.

.. image:: ../screens/en/troubleshooting.png
   :alt: Looking up the message about a chat that could not be opened
   :align: center


11. The built-in manual
-----------------------

This offline manual is built into ``yaca.exe``. Press ``F1`` or choose
**Help > Getting started** to open it. It needs neither an internet
connection nor a model.

The manual has two parts. **Basics** covers setup and
everyday use, with pictures. **Advanced** has 19 topics, including a
routine for on-site work, working on older Windows, long conversations,
tool and permission rules, the ``config.ini`` reference, command-line
options and troubleshooting.

.. image:: ../screens/en/guide.png
   :alt: Working on older Windows in the Advanced part of the built-in guide
   :align: center

The search box covers the titles and text of both parts. On 64-bit
Windows, for example, most files that yaca, a 32-bit program, requests
from ``System32`` are redirected to another folder. Search for
``Sysnative`` to find an explanation and a solution.

Click a picture to enlarge it and press ``Esc`` to go back. By default,
scrolling past the end opens the next topic. Clear
**Scroll across pages** to turn this off.


12. Building from source
------------------------

yaca is packaged with `LuaInstaller`_. The C code is compiled into a
static library, and LuaInstaller packages it with the Lua code in
``src`` and the Lua interpreter as a single ``yaca.exe``. Nothing is
unpacked at run time.

On Windows you'll need Git for Windows, Lua 5.5 and the MSYS2 packages
``mingw-w64-i686-gcc`` and ``mingw-w64-i686-binutils``. The build script
downloads and verifies LuaInstaller and the library sources, including
the MinGW-w64 runtime sources used for older processors.

Run these two commands in the repository root.

.. code:: bat

   lua55 tools\build.lua
   build\host\lua.exe test\run.lua

The first compiles and packages ``build\out\yaca.exe``, and the second
runs the unit tests. For a release, ``lua55 tools\build.lua dist``
packages in the same way and puts the result into a folder of
``build\release`` named after the version.


13. License and credits
-----------------------

.. image:: ../credits/lua.png
   :alt: Lua logo
   :height: 56
   :align: left

.. image:: ../credits/mingw-w64.png
   :alt: MinGW-w64 logo
   :height: 56
   :align: left

yaca uses Lua, LuaInstaller, MinGW-w64, Mbed TLS, Mozilla CA, Expat,
MD4C, libarchive, zlib, stb_image, SQLite, LPeg, PCRE2 and libyaml.

The Lua logo is copyright © 1998 Lua.org, graphic design by Alexandre
Nakonechnyj. The MinGW-w64 logo by Dave Gauer is licensed under CC BY-SA
4.0. Other projects are credited by name.

The prompts and agent loop draw on Codewhale, DeepSeek Harness,
OpenCode, Pi, Claude Code and OpenAI Codex. The interface draws on
Windows Common Controls and IBM Carbon. The service marks and GitHub
logo belong to their respective owners. **Help > Credits** has the
notices offline.

yaca is free software under the GNU General Public License version 3.
**Help > Credits** has the notices of third parties. The full license
text and the source code are on the project home page.

Project home: https://github.com/Water-Run/yaca
