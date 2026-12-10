yaca 1.0.0
Portable AI agent for Windows

Copyright (C) 2026 WaterRun
Licensed under the GNU General Public License v3.0

Development version. Not yet released. Target qualification pending.
Chinese version: README-zh.txt


CONTENTS

  1. About
  2. System requirements
  3. Installation
  4. Connecting a model
  5. Using yaca
  6. Permissions
  7. Files
  8. Troubleshooting
  9. Building from source
  10. License


1. ABOUT

yaca is a general-purpose AI agent in the form of a classic Windows
program. It is a single executable, yaca.exe, that runs on Windows XP SP3
through Windows 11 without installation.

Copy it to a USB stick, plug it into a machine that needs attention, and
double-click it. yaca reads files, runs commands and changes the system
on your behalf, subject to the selected permissions. It can handle long
development projects, but is mostly used to diagnose and fix problems
on the spot.

Features:

  - One file. HTTPS and root certificates are built in; no .NET, Python
    or runtime libraries are required.
  - Settings and conversations stay in a folder next to yaca.exe.
  - Works with OpenAI-compatible and Anthropic model services.
  - Supports one-time and session approvals for writes and commands.


2. SYSTEM REQUIREMENTS

  Operating system   Windows XP SP3, Server 2003 or later, 32-bit or
                     64-bit. The same yaca.exe is used on both.
  Network            Access to a model service, directly or through an
                     HTTP proxy.
  Model              A model that supports tool calling.


3. INSTALLATION

yaca is not installed. Copy yaca.exe to any folder you can write to, such
as D:\yaca or a USB stick, and run it. Do not use folders that need
administrator rights to write, such as C:\Program Files.

To upgrade, quit yaca and replace yaca.exe. To remove it, delete yaca.exe
and the __yaca__ folder next to it.


4. CONNECTING A MODEL

The first start opens Settings > Model and connection.

  Protocol         OpenAI Chat Completions for most services and local
                   model servers; Anthropic Messages for Anthropic.
  Endpoint         Full URL including the API path, for example
                   https://api.openai.com/v1/chat/completions
  Model name       The model ID given by the service.
  API key          Leave empty for a local server without a key.
  Context length   Tokens the model accepts. Default 128000.
  Max output       With 0, OpenAI uses the service default and Anthropic
                   uses 8192 tokens.
  HTTP proxy       Optional, for example 127.0.0.1:7890
  Timeout          Seconds to wait for the service. Default 300.

Click Test, then Save.


5. USING YACA

The working folder is shown at the top of the window. Relative paths are
resolved there. Click Change... or use File > Choose workspace to switch.
A folder can also be passed on the command line or dropped onto yaca.exe.

Type a task in the box at the bottom.

  Enter          Send
  Shift+Enter    New line
  Esc            Stop the current task

Replies appear as they arrive. Grey lines marked with » show the tools
yaca uses and their results.

Tools available to the agent:

  list, read, search    Look at folders and files
  write, edit           Create and change files
  rename, delete        Move and remove files
  exec                  Run a command with cmd.exe
  lua                   Run Lua 5.5 code

Conversations are saved automatically. Use File > Open conversation to
continue an earlier one. When a conversation grows long, older parts are
replaced by a summary. Chat > Compact context does this on request.

If the working folder contains AGENTS.md, CLAUDE.md or YACA.md, yaca reads
it as project instructions. __yaca__\AGENTS.md applies to every folder.


6. PERMISSIONS

Choose the permission level in the Settings menu.

  Standard    Reads inside the working folder freely. Asks before
              writing, deleting, running commands, or touching anything
              outside the working folder. This is the default.
  Read-only   Reads only. Writing, deleting and commands are refused.

The approval dialog offers Allow, Allow for this session and Deny.

Commands and Lua code run with your own user rights, like any program you
start yourself. yaca asks first but does not sandbox them. Read what you
approve.


7. FILES

  yaca.exe                The program.
  __yaca__\config.ini     Settings. May be edited by hand.
  __yaca__\sessions\      Saved conversations, one file each.
  __yaca__\AGENTS.md      Optional instructions for every folder.

config.ini stores the API key in plain text. Clear it before lending the
USB stick to others.


8. TROUBLESHOOTING

  HTTP 401                  The API key is wrong or expired.
  HTTP 404                  The endpoint lacks the API path. It usually
                            ends in /chat/completions or /messages.
  cannot resolve,           The machine cannot reach the service. Check
  cannot connect            the network or set an HTTP proxy.
  certificate check failed  Often caused by a wrong system clock.
  The model never uses      The model does not support tool calling.
  tools


9. BUILDING FROM SOURCE

Requirements: Windows, Git for Windows, the MSYS2 packages
mingw-w64-i686-gcc and mingw-w64-i686-binutils, and a Lua 5.5
interpreter to start the build.

  lua55 tools\build.lua
  build\host\lua.exe test\run.lua

The result is build\out\yaca.exe. Developer documentation, in Chinese, is
in the .develope-docs folder.


10. LICENSE

yaca is free software under the GNU General Public License v3.0. See
LICENSE. Third-party components are listed in THIRD_PARTY_NOTICES.txt.

Project page: https://github.com/Water-Run/yaca
