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
built as a traditional Windows program. It is a single file,
``yaca.exe``, and runs without installation on every version of Windows
from XP SP3 to Windows 11.

Carry it on a USB stick, plug it into the machine that needs attention
and double-click it. Within the permissions you grant, yaca reads files,
runs commands and changes the system on your behalf. It can see a long
development task through, though its everyday work is diagnosing and
repairing problems on site.

- **One file.** HTTPS and root certificates are built in. No .NET,
  Python or runtime library is needed.
- **Portable.** Settings and conversations stay in a folder next to
  ``yaca.exe``. Nothing is written to the registry or the user profile.
- **Any suitable model.** OpenAI-compatible services, local model
  servers and Anthropic are supported.
- **Under your control.** Writes and commands are approved one at a
  time or for the whole session.


2. System requirements
----------------------

================  =====================================================
Operating system  Windows XP SP3, Windows Server 2003 or later, 32-bit
                  or 64-bit. The same ``yaca.exe`` runs on both.
Network           Access to a model service, directly or through an
                  HTTP proxy.
Model             A model that supports tool calling.
================  =====================================================


3. Installation
---------------

yaca needs no installation. Copy ``yaca.exe`` to any folder you can
write to, such as ``D:\yaca`` or a USB stick, and run it there.

   **Note:** Avoid folders that need administrator rights to write, such
   as ``C:\Program Files``. yaca keeps its data beside the program and
   must be able to create it there.

To upgrade, quit yaca and replace ``yaca.exe``. To remove it, delete
``yaca.exe`` and the ``__yaca__`` folder next to it.


4. Connecting a model
---------------------

On the first start yaca opens **Settings > Model and connection**. The
same dialog is available from the menu at any time.

==============  =======================================================
Setting         Meaning
==============  =======================================================
Protocol        *OpenAI Chat Completions* for most services and local
                model servers; *Anthropic Messages* for Anthropic.
Endpoint        The full URL, including the API path, for example
                ``https://api.openai.com/v1/chat/completions``.
Model name      The model ID published by the service.
API key         Leave empty for a local server that needs no key.
Context length  The number of tokens the model accepts. Default 128000.
Max output      The reply limit in tokens. With 0, OpenAI services use
                their own default and Anthropic uses 8192.
HTTP proxy      Optional, for example ``127.0.0.1:7890``.
Timeout         Seconds to wait for the service. Default 300.
Language        Follow Windows, Chinese or English. Takes effect at the
                next start.
==============  =======================================================

Click **Test** to check the connection, then **Save**.


5. Using yaca
-------------

5.1 Workspace
~~~~~~~~~~~~~

The working folder appears at the top of the window, and relative paths
are resolved against it. To switch, click **Change...** or choose
**File > Choose workspace**. A folder can also be given on the command
line or dropped onto ``yaca.exe``.

5.2 Conversation
~~~~~~~~~~~~~~~~

Type a task into the box at the bottom of the window.

===============  ======================================================
``Enter``        Send the message
``Shift+Enter``  Start a new line
``Esc``          Stop the current task
===============  ======================================================

To give further instructions during a task, type a message and click
**Steer** or press ``Enter``. The current tool finishes first. The remaining
actions in that batch are skipped. To interrupt a running command,
press ``Esc`` first.

Replies appear as they arrive. Grey lines that begin with ``»`` show
each tool yaca uses and what it returned. The agent has these tools:

==============================  =======================================
``list``, ``read``, ``search``  Look at folders and files
``write``, ``edit``             Create and change files
``rename``, ``delete``          Move and remove files
``exec``                        Run a command through ``cmd.exe``
``lua``                         Run Lua 5.5 code
==============================  =======================================

5.3 Saved conversations
~~~~~~~~~~~~~~~~~~~~~~~

Conversations are saved automatically. **File > Open conversation**
continues an earlier one, and **File > New conversation** starts afresh.
When a conversation grows long, its older part is replaced by a summary;
**Chat > Compact context** does the same on request.

After an interruption, choose **Chat > Resume task** if the last item is
your message or a tool result. The model continues from the saved
conversation. If an action's result was not saved before exit, check the
actual state of the files or system first.

5.4 Project instructions
~~~~~~~~~~~~~~~~~~~~~~~~

If the workspace contains ``AGENTS.md``, ``CLAUDE.md`` or ``YACA.md``,
yaca reads the first one found, in that order, as instructions for the
project. ``__yaca__\AGENTS.md`` applies to every workspace.


6. Permissions
--------------

The permission level is chosen in the **Settings** menu.

=========  ============================================================
Standard   Reads inside the workspace freely. Asks before writing,
           deleting, running commands or touching anything outside the
           workspace. This is the default.
Read-only  Only reads. Writing, deleting and commands are refused.
=========  ============================================================

Choose **Allow** or **Deny** for a single action. **Allow for this
session** covers actions of the same kind. Operations outside the
workspace or through links require individual approval. If the model
requests the same action in succession, yaca asks for approval from the
third request onwards.

   **Caution:** Commands and Lua code run with your own user rights,
   like any program you start yourself. yaca asks first but does not
   sandbox them. Read each request before you approve it.


7. Files
--------

=========================  ============================================
``yaca.exe``               The program.
``__yaca__\config.ini``    Settings. May be edited by hand.
``__yaca__\sessions\``     Saved conversations, one file each.
``__yaca__\AGENTS.md``     Optional instructions for every workspace.
=========================  ============================================

**File > Open data folder** opens ``__yaca__`` in Explorer.

   **Warning:** ``config.ini`` holds the API key in plain text. Clear it
   before you lend the USB stick to anyone.


8. Troubleshooting
------------------

============================  =========================================
Message or symptom            Cause and remedy
============================  =========================================
``HTTP 401``                  The API key is wrong or has expired.
``HTTP 404``                  The endpoint lacks its API path. It
                              usually ends in ``/chat/completions`` or
                              ``/messages``.
``cannot resolve``            The host name cannot be resolved. Check
                              the network and DNS, or set an HTTP proxy.
``cannot connect``            The service cannot be reached. Check the
                              network, or set an HTTP proxy.
``certificate check failed``  Most often the system clock is wrong.
The model never uses tools    The model does not support tool calling.
============================  =========================================


9. Building from source
-----------------------

Building requires Windows, Git for Windows, the MSYS2 packages
``mingw-w64-i686-gcc`` and ``mingw-w64-i686-binutils``, and a Lua 5.5
interpreter to start the build.

.. code:: bat

   lua55 tools\build.lua
   build\host\lua.exe test\run.lua

The first command produces ``build\out\yaca.exe``; the second runs the
unit tests. Developer documentation, in Chinese, is in the
``.develope-docs`` folder.


10. License
-----------

yaca is free software, released under the GNU General Public License
v3.0. See `LICENSE <LICENSE>`__. Third-party components are listed in
`THIRD_PARTY_NOTICES <THIRD_PARTY_NOTICES.rst>`__.

Project page: https://github.com/Water-Run/yaca
