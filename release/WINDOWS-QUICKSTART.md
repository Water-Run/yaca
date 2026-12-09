# yaca quickstart

For Windows XP SP3 through Windows 11. 32-bit and 64-bit systems use the same
`yaca.exe`. yaca 2.0 is still in development; target qualification is pending.

yaca needs no installation. HTTPS and certificates are built into `yaca.exe`,
so the machine needs no .NET, Python or runtime libraries.

## 1. Put it somewhere and open it

1. Put `yaca.exe` somewhere you can write to, such as `D:\yaca\` or a USB stick.
2. Double-click it. yaca creates a `__yaca__` folder next to it for settings
   and conversations.

> Don't put it in a folder like `C:\Program Files` that needs administrator
> rights to write to.

## 2. Connect a model

The first start opens "Model and connection":

| Field | What to enter |
|---|---|
| Protocol | `OpenAI Chat Completions` for most providers; `Anthropic Messages` for Anthropic's own API |
| Endpoint | Full URL including the API path, e.g. `https://api.example.com/v1/chat/completions` |
| Model name | The provider's model ID; the model must support tool calling |
| API key | Your provider's key; leave it empty for a local server without one |
| Context length | What the model really supports; keep `128000` if unsure |
| Max output | Usually `0`, the server default |
| HTTP proxy | If you need one, e.g. `127.0.0.1:7890` |

Click Test. When it says "Connected", click Save. Change it later from
Settings > Model and connection.

## 3. Start talking

The workspace is shown at the top of the window; relative paths start there.
Click "Change..." to pick another folder.

Type a task in the box at the bottom. Enter sends, Shift+Enter adds a line:

- "Why does this PC boot so slowly?"
- "What is filling up drive D?"
- "Why won't this service start?"

Replies appear as they arrive. Grey `»` lines are the tools yaca calls and their
results. To interrupt, press Stop or Esc.

## 4. Approving actions

Before it writes a file, deletes something, runs a command or touches anything
outside the workspace, yaca shows a dialog with the exact command or change:

- **Allow**: just this once.
- **Allow for this session**: don't ask again for this kind of action in this conversation.
- **Deny**: don't do it; yaca finds another way or asks you.

If you only want it to look, choose Read-only in the Settings menu.

## 5. Conversations and data

- Conversations are saved automatically. Get them back with File > Open conversation.
- File > New conversation starts an empty one.
- Everything is in `__yaca__`; File > Open data folder opens it.

> `__yaca__\config.ini` stores the API key in plain text. Clear it before you
> lend the USB stick to someone.

## When something goes wrong

| What you see | What to do |
|---|---|
| Test says `HTTP 401` | The API key is wrong or expired |
| Test says `HTTP 404` | The endpoint is missing the API path; check that it ends in `/chat/completions` or `/messages` |
| `cannot resolve` or `cannot connect` | This machine can't reach the provider; check the network or set an HTTP proxy |
| `certificate check failed` | Often a wrong system clock; fix the date and time first |
| The model only chats and never uses tools | Use a model that supports tool calling |
