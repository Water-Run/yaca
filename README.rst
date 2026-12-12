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

You can use yaca for extended software development work. Its more common
use is diagnosis and repair on site. Take it to the computer on a USB
drive to examine logs, check settings, run commands and verify the
results, all from the same window.

The model proposes actions. yaca carries them out on the computer
where it is running and returns the results to the model. You decide
which actions may proceed and which need your approval.

.. image:: docs/images/en/main.png
   :alt: Checking a backup log in read-only mode on Windows Server 2008
   :align: center

This guide follows a failed backup. The screenshots show yaca on
Windows Server 2008 with a sample log and a local test service. The
answers you receive will depend on your model and your files.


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

On first use, yaca creates ``__yaca__`` beside the program and writes
the default settings. It fills in missing entries in an existing
configuration. If the folder has an unexpected format, see section 9.

The header shows the conversation title, workspace and Windows rights.
Choose **Settings** at the lower left to manage connections, permissions,
input, appearance and updates. You can write a task before connecting a
model. Your draft stays in the editor until you send it.

2.3 Checking for updates
~~~~~~~~~~~~~~~~~~~~~~~~

By default, yaca checks GitHub Releases for a stable version in the
background on the first launch each day. Choose **Help > Software
updates** to turn this off or click **Check now**. Local models work
without internet access.

.. image:: docs/images/en/updates.png
   :alt: Software updates with automatic checks disabled
   :align: center

When an update is available, click **Open releases** and download
``yaca.exe``. Check its SHA-256 against the release notes. Close yaca,
back up ``__yaca__`` and replace the executable. Updates are never
installed automatically.


3. Connecting a model
---------------------

3.1 Connection details
~~~~~~~~~~~~~~~~~~~~~~

Click **Connect model** or choose **Settings > Model and connection**.
Once you have configured a model, you can also click its name below
the editor.

1. Select the protocol supported by your service. For a compatible
   service, check the provider's instructions.
2. Enter the full endpoint, including the scheme, host, port if needed
   and API path.
3. Enter the model name listed by the service. If the service requires
   authentication, enter your API key.
4. Click **Test connection**. When you receive a reply, click **Save**.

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

The connection test sends a short message. To check that the model can
also use tools, try reading the sample log in section 4.

   **Caution**  The model service receives conversation text, system
   information, project instructions and tool results. Check the endpoint
   and the contents of the files before working with customer records
   or credentials.

For multiple models, choose **Settings > Model connections**. Add or
edit each connection, then drag to reorder the list or use **Move up**
and **Move down**. Save the list to use the first connection. If it
fails, yaca reports the error without forwarding the conversation to
another service.

3.2 Other settings
~~~~~~~~~~~~~~~~~~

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
Language         Follow Windows, Chinese or English. Restart yaca for a
                 change to take effect.
===============  ===========================================================


4. First task: checking a backup log
------------------------------------

4.1 Choose a workspace
~~~~~~~~~~~~~~~~~~~~~~

Create a file named ``backup.log`` in an empty folder. Use Notepad to
save these three lines. The archive path is part of the sample text.
You need not create the archive or its folder.

.. code:: text

   08:30:00  INFO   Backup started
   08:30:04  ERROR  Access denied: D:\Archive\orders.zip
   08:30:05  INFO   Backup stopped

Click **Workspace** and select the folder containing the log. This
example uses ``C:\YacaSample``. You can also drop a folder onto
``yaca.exe`` or supply the workspace on the command line.

.. code:: bat

   yaca.exe "C:\YacaSample"

With no folder specified, yaca uses the last workspace, or your profile
folder if that workspace is unavailable. Changing the workspace after
exchanging messages starts a new conversation.

4.2 Read the log
~~~~~~~~~~~~~~~~

Select **Readonly** below the editor. Type the following request and
press ``Enter``.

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

In the main editor, type ``/btw``, a space and your question, then
press ``Enter``. You can also click **/btw** or press ``Ctrl+J`` to ask
in a separate window.

.. code:: text

   /btw I can create files in that folder. Why did the backup fail?

.. image:: docs/images/en/question.png
   :alt: A side question about account and file permissions
   :align: center

A side question uses recent conversation text and excerpts from tool
results. It can run alongside the main task without calling tools or
redirecting that task. Each question stands alone. The model service
still receives the question and its context.

**Stop** and **Close** in the side window affect only that question.
The exchange is not saved to the conversation file. To keep an answer,
click **Copy reply** before closing the window or asking again.

4.4 Review a file change
~~~~~~~~~~~~~~~~~~~~~~~~

Wait for the current task to finish. Select **STD** and send the
following request in the main window.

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

The selected mode appears in full below the editor. The other three
buttons show their initials. Under **Settings**, use **Mode order** to
arrange the buttons. **Default for new chats** is independent of the
order and initially set to **Std**.

=============  =============================================================
Mode           Effect
=============  =============================================================
**Std**        Read the workspace. Ask before changing files, running
               commands or scripts, or accessing files outside it.
**Readonly**   List, read and search within the workspace only.
**Yolo**       Allow all tools, including deletion, commands and outside
               access. Confirm when switching to this mode. Repeated
               actions may still require confirmation.
**User**       Use your own five rules and additional instructions.
=============  =============================================================

You can switch modes while a task runs. New rules apply immediately to
actions that have yet to start. The next model request includes the new
instructions and available tools. An action already in progress can
still finish. You can also switch by entering ``.std``, ``.readonly``,
``.yolo`` or ``.user`` as a message.

Choose **Settings > Permissions** or click the shield to see the Windows
account, workspace and active rules. These rules govern model tools.
yaca still connects to the model and writes settings and conversations
to ``__yaca__``.

5.2 Configure User mode
~~~~~~~~~~~~~~~~~~~~~~~

.. image:: docs/images/en/settings.png
   :alt: Default mode, PowerShell tools and User rules
   :align: center

In **Settings**, choose **Allowed**, **Ask each time** or **Blocked**
for reading, writing, deleting, running commands and Lua, and access
outside the workspace. A rename needs write and delete permission.
Outside access is also checked for paths through links in the workspace.
The stricter rule applies when more than one rule is relevant.

Use **Additional instructions** to describe your working preferences.
These instructions apply in **User** mode and cannot grant tools.
Click **Save**, then choose **User** below the editor.

In an approval dialog, **Allow** covers only the displayed action.
**Deny** or closing the dialog skips it. Repeating an action three or
more times in succession requires individual confirmation.

5.3 Windows account permissions
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

The shield shows **Not elevated**, **Admin** or **Unknown**. Windows
checks access to files and services even when you approve a tool.

When elevation is necessary, wait for the task to finish, click the
shield and choose **Restart as administrator**. Follow the Windows
prompt. Cancelling leaves the current window open. The new window
reopens the workspace and saved chat without replaying commands.
Unsent drafts and side questions are lost.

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

Choose **Settings > SSH**. Enter a target alias, host, port and user
name. Use letters, digits, periods, hyphens or underscores in the alias.
Check the server host key fingerprint with the administrator and enter
the full ``SHA256:`` value. If the key differs, yaca disconnects before
sending any authentication material.

For password authentication, leave the key path blank. For RSA, enter
the absolute path to the PEM private key. Passwords and passphrases
last only until exit. Enter them again after changing the target or
user. Clear the host and save to disable SSH.

Once configured, the ``ssh`` tool can run a noninteractive command on
the named target. The model can use only the configured alias. SSH
requires Shell permission and is unavailable in **Readonly**. The
program does not require a separate ``ssh.exe``.

   **Caution**  Remote output is sent to the model and saved in the
   conversation. A remote command may keep running after disconnection.

7. Conversations and tasks
--------------------------

7.1 Sending messages during a task
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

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

Choose **Settings > Send priority**. Drag the rows or use ``Ctrl+Up``
and ``Ctrl+Down``. **Send** uses the first action. Select **Swap Enter
and Shift+Enter** to use ``Enter`` for a line break and ``Shift+Enter``
for the first action. The second and third shortcuts stay fixed.

.. image:: docs/images/en/priorities.png
   :alt: Send action order and Enter behavior
   :align: center

The status line shows pending counts. Messages sent during a task
carry their action label in the chat. For a separate question, see
section 4.

Click **Stop** or press ``Esc`` to stop the task. Pending messages
return to the editor. Completed changes remain in effect. On older
systems, other processes started by a command may still be running.

7.2 Find and resume a conversation
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

**New chat** starts a conversation in the current workspace. Sent
messages are saved automatically. The sidebar shows the time, XML size
and folder below the title. Switching conversations preserves
unsent drafts until you exit yaca.

Click a title under **Recent chats** or choose **All chats**. You can
also press ``Ctrl+O``, type part of a title or path, or the complete
reference number, then select a conversation and click **Open**.

.. image:: docs/images/en/history.png
   :alt: Finding the earlier log investigation by searching for backup
   :align: center

After an interruption or a step limit, choose **Chat > Resume task** if
the last item is your message or a tool result. The model continues
from the saved history. If an action has no recorded result, check
whether it took effect before continuing.

On another computer, yaca asks before using the current folder in
place of an unavailable workspace. Even when the drive letter and path
match, check that the folder contains the intended files.

7.3 Copy, compact or delete
~~~~~~~~~~~~~~~~~~~~~~~~~~~

**Chat > Copy last reply** copies the last reply in its original Markdown
form. To copy just part of the displayed text, select it and press
``Ctrl+C``.

For long conversations, yaca sends a summary of earlier messages to
the model. Choose **Chat > Compact context** to create one manually.
The original messages remain in the XML file.

To delete a saved conversation, select its title in **Open conversation**,
click **Delete** and confirm. Changes to files and the system remain in
effect.

7.4 Reading Markdown
~~~~~~~~~~~~~~~~~~~~

Choose **Chat > View last reply** to read the reply in a separate
window. To open a local document, choose **File > Open Markdown file**
or press ``Ctrl+M``. Use a UTF-8 or local ANSI text file up to 2 MiB.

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
You can change both times. The light interval can span midnight.
Choose **Light** or **Dark** for a fixed appearance. Changes take effect
when you save.

.. image:: docs/images/en/appearance.png
   :alt: Color mode, switching times and icon animation
   :align: center

The satellite makes one orbit at startup. During a conversation, the
icon beside the title moves as the reply arrives. On slower systems or
remote desktops, you can clear **Animate the yaca icon**. Windows high
contrast takes precedence. Windows controls the appearance of window
frames, menus and scroll bars.

In a conversation, tools appear in purple, paths in blue and timestamps
in dark gold. Success, warning and error labels use green, orange and
red. Pending items use a yellow highlight. Text labels remain visible.

.. image:: docs/images/en/dark.png
   :alt: Task, log severity labels and tool outcome in the dark theme
   :align: center

8.2 Keyboard shortcuts
~~~~~~~~~~~~~~~~~~~~~~

===================  =======================================================
``Ctrl+N``           Start a new conversation
``Ctrl+O``           Find and open a conversation
``Ctrl+Shift+O``     Choose a workspace
``Ctrl+,``           Open model and connection settings
``Ctrl+L``           Focus the task editor
``Ctrl+J``           Open a side question
``Ctrl+M``           Open a Markdown file
``Ctrl+B``           Show or hide the sidebar. It closes in narrow windows.
``Enter``            First send priority by default, see section 7
``Ctrl+Enter``       Second send priority
``Alt+Enter``        Third send priority
``Shift+Enter``      Insert a line break
``Esc``              Stop the task or close the current dialog
``Ctrl+Shift+C``     Copy the last reply
``F1``               Open the quick guide
===================  =======================================================


9. Portable data and project instructions
-----------------------------------------

Choose **File > Open data folder** to see the files in ``__yaca__``.

=========================  =================================================
``__yaca__\config.ini``    Connection, permission level, language,
                           appearance and last workspace
``__yaca__\CONTEXT``       One XML file per chat, organized by workspace
``__yaca__\Archive``       Older files archived with your confirmation
``__yaca__\AGENTS.md``     Optional instructions for all workspaces
=========================  =================================================

For a workspace at ``C:\Logs``, the XML files are in
``__yaca__\CONTEXT\C\Logs``. A share at ``\\server\share`` maps to
``CONTEXT\UNC\server\share``. Preserve the filenames and folder structure.
yaca can read the main messages and tool results of a ``0.1.0`` chat.
Continuing it creates a new file. Each XML file is limited to 32 MiB.
Start a new conversation as you approach the limit. Compacting the
model context preserves the original messages.

If yaca reports an incompatible layout, review the listed entries.
Choose **Yes** to move them to a separate folder under ``Archive`` and
recreate the required files. **No** exits without changing the files.
You can also back up and move or remove the conflicting entries before
starting again. Archived settings may still contain keys.

In the workspace, yaca looks for ``AGENTS.md``, ``CLAUDE.md`` and
``YACA.md`` in that order. It reads the first available project file.
Review these files before working in an unfamiliar project.

To transfer settings and chats to another computer, copy ``__yaca__``
alongside the executable.
To uninstall, exit and delete the program. Back up any data you need
before removing the data folder.

   **Warning**  The API key is stored in plain text in ``config.ini``.
   Conversation files may contain command output and file contents.
   Remove this data before handing the USB drive to another person.


10. Troubleshooting
-------------------

============================  ==============================================
Symptom                       What to check
============================  ==============================================
Send opens settings           Enter the endpoint and model name, save the
                              settings and send the message again.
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
Settings or chats not saved   Check the program folder for write access
                              and free space.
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
the unit tests. With Python 3 installed, run ``lua55 tools\build.lua dist``
to check the version and stage ``build\release\v1.0.0\yaca.exe``.
See ``.develope-docs\BUILD.md`` in the source tree for details.


12. License
-----------

yaca is free software distributed under the GNU General Public License
version 3. See `LICENSE <LICENSE>`__ for the full text and
`THIRD_PARTY_NOTICES <THIRD_PARTY_NOTICES.rst>`__ for third-party
components.

Project home: https://github.com/Water-Run/yaca
