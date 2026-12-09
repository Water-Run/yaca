# yaca

[简体中文](README-zh.md)

yaca is a general-purpose AI agent built as a classic Windows desktop program.
It is a single `yaca.exe` that runs as is on everything from Windows XP SP3 to
Windows 11, 32-bit or 64-bit.

Put it on a USB stick, plug it into the machine that has a problem, double-click,
and start asking. Nothing to install. It can keep you company through long coding
sessions, but it is mostly for the everyday job: walk up to a machine and fix it.

> [!NOTE]
> yaca 2.0 is in development and has no release yet. Target qualification pending.

## Why yaca

**Made for old machines.** No .NET, Python or Node.js needed. HTTPS and the
certificate list are built into `yaca.exe`, so an outdated system TLS stack
doesn't matter.

**Portable.** Settings and conversations live in the `__yaca__` folder next to
`yaca.exe`, so everything travels with the USB stick.

**Visible.** Plain windows, menus and dialogs. Before it writes a file, deletes
anything or runs a command, yaca shows you what it wants to do and waits for
your OK.

| System | Supported |
|---|---|
| Windows XP SP3, Server 2003 | Yes |
| Windows Vista, 7, 8, 8.1, Server 2008 / 2012 | Yes |
| Windows 10, 11, Server 2016 and later | Yes |

The same 32-bit `yaca.exe` also runs on 64-bit Windows.

## Getting started

Until the first release, build from source; see [Development](#development). Then:

1. Put `yaca.exe` anywhere you can write to, such as `D:\yaca\` or a USB stick.
2. Double-click it. The first start opens the "Model and connection" settings.
3. Fill in the fields below, click Test, then Save.

| Field | What to enter |
|---|---|
| Protocol | `OpenAI Chat Completions` or `Anthropic Messages`; most providers and local model servers use the first |
| Endpoint | Full URL including the API path, e.g. `https://api.openai.com/v1/chat/completions` |
| Model name | The provider's model ID; the model must support tool calling |
| API key | If your provider needs one |
| Context length | How many tokens the model accepts; used for automatic compaction |
| HTTP proxy | If you need one, e.g. `127.0.0.1:7890` |

Then type a task at the bottom of the window, such as "Why does this PC boot so
slowly?" or "What is filling up drive D?". Enter sends, Shift+Enter adds a line,
Esc stops.

Use File > Choose workspace to work in another folder, or drop a folder onto
`yaca.exe`. Step by step: [quickstart](release/WINDOWS-QUICKSTART.md).

## What the agent can do

It has nine tools: `list`, `read`, `search`, `write`, `edit`, `rename`, `delete`,
`exec` (runs a command with cmd.exe) and `lua` (runs Lua 5.5 code).

The permission setting in the Settings menu decides what runs without asking:

| Permission | Read in workspace | Write / delete | Run commands | Outside the workspace |
|---|---|---|---|---|
| **Standard** (default) | Allowed | Asks | Asks | Asks |
| **Read-only** | Allowed | Not allowed | Not allowed | Reading asks, the rest is not allowed |

The approval dialog has "Allow for this session" so the same kind of action
doesn't ask again.

> [!IMPORTANT]
> Commands and Lua code run with your own user rights, like any program you
> start yourself. yaca asks first, but it doesn't sandbox them. Read what you
> approve.

If the workspace has an `AGENTS.md`, `CLAUDE.md` or `YACA.md`, yaca reads it as
project instructions. Instructions in `__yaca__\AGENTS.md` apply to every workspace.

## Conversations and settings

Every conversation is saved as you go. Get it back with File > Open conversation.
When a conversation gets long, yaca asks the model for a summary and replaces the
older part with it. Chat > Compact context does the same on demand.

Everything lives in `__yaca__` next to `yaca.exe`:

| Path | Contents |
|---|---|
| `config.ini` | Model, permission, network and interface settings; safe to edit by hand |
| `sessions\` | Conversations, one file each |
| `AGENTS.md` | Optional instructions for every workspace |

> [!WARNING]
> `config.ini` stores the API key in plain text. Delete it or clear the key
> before you lend the USB stick to someone.

To upgrade, quit yaca and replace `yaca.exe`. `__yaca__` stays as it is.

## Not included

By design yaca stays small: no image or voice input, MCP, plugins, sub-agents,
telemetry or auto-update.

## Development

Developer documentation (Chinese) is in [.develope-docs/](.develope-docs/README.md).
Building needs Windows, Git for Windows and the 32-bit GCC from MSYS2:

```bat
lua55 tools\build.lua
build\host\lua.exe test\run.lua
```

The result is `build\out\yaca.exe`.

## License

GPL-3.0. Third-party components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
