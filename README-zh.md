# yaca

[English](README.md)

yaca 是一个通用 AI Agent，做成了传统的 Windows 图形程序。它只有一个
`yaca.exe`，从 Windows XP SP3 到 Windows 11 都能直接运行，32 位、64 位系统都行。

把它放进 U 盘，插到出问题的机器上，双击就能开问，什么都不用装。它也能陪你
长时间写代码，但更常用来做日常那种事：走到一台机器前，把问题修好。

> [!NOTE]
> yaca 2.0 正在开发中，还没有发行版。目标资格验证待完成。

## 为什么是 yaca

**适合老机器。** 不需要 .NET、Python 或 Node.js。HTTPS 和证书列表都在
`yaca.exe` 里，老系统自带的 TLS 太旧也没关系。

**便携。** 设置、对话记录都放在 `yaca.exe` 旁边的 `__yaca__` 文件夹里，
整套东西跟着 U 盘走。

**看得见。** 普通的窗口、菜单和对话框。写文件、删除、运行命令之前，
yaca 会弹窗告诉你它要做什么，等你点头。

| 系统 | 支持 |
|---|---|
| Windows XP SP3、Server 2003 | 是 |
| Windows Vista、7、8、8.1、Server 2008 / 2012 | 是 |
| Windows 10、11、Server 2016 及以后 | 是 |

同一个 32 位 `yaca.exe` 在 64 位 Windows 上也能运行。

## 开始使用

发布前请先从源码构建，见[开发](#开发)。之后：

1. 把 `yaca.exe` 放到任何能写入的地方，比如 `D:\yaca\` 或 U 盘。
2. 双击运行。第一次会打开“模型与连接”设置。
3. 填好下面几项，点“测试连接”，再点“保存”。

| 项目 | 填什么 |
|---|---|
| 协议 | `OpenAI Chat Completions` 或 `Anthropic Messages`，大多数服务商和本地模型服务用前者 |
| 接口地址 | 完整地址，包含 API 路径，比如 `https://api.openai.com/v1/chat/completions` |
| 模型名称 | 服务商给的模型 ID，需要支持工具调用 |
| API Key | 服务商要求的话 |
| 上下文长度 | 模型能接受的 token 数，用于自动压缩 |
| HTTP 代理 | 需要时填，比如 `127.0.0.1:7890` |

然后在窗口底部输入任务，比如“这台电脑为什么开机很慢？”或者“帮我看看 D 盘被什么占满了”。
Enter 发送，Shift+Enter 换行，Esc 停止。

也可以用“文件 → 选择工作目录”换一个文件夹，或者把文件夹拖到 `yaca.exe` 上打开。
详细步骤见[上手指南](release/WINDOWS-QUICKSTART-zh.md)。

## Agent 能做什么

它有九个工具：`list`、`read`、`search`、`write`、`edit`、`rename`、`delete`、
`exec`（用 cmd.exe 运行命令）和 `lua`（运行 Lua 5.5 代码）。

哪些操作不用问你，由“设置”菜单里的权限决定：

| 权限 | 工作目录内读取 | 写入 / 删除 | 运行命令 | 工作目录以外 |
|---|---|---|---|---|
| **标准**（默认） | 允许 | 先问 | 先问 | 先问 |
| **只读** | 允许 | 不允许 | 不允许 | 读取先问，其他不允许 |

确认框里可以选“本次会话都允许”，之后同类操作不再询问。

> [!IMPORTANT]
> 命令和 Lua 代码以你自己的用户权限运行，和你亲手启动的程序一样。
> yaca 会先问你，但不会把它们关进沙箱。批准之前请看清内容。

如果工作目录里有 `AGENTS.md`、`CLAUDE.md` 或 `YACA.md`，yaca 会把它当作项目说明读进去。
放在 `__yaca__\AGENTS.md` 的说明对所有工作目录生效。

## 对话和设置

每个对话都会自动保存，可以从“文件 → 打开对话”找回来。对话太长时，yaca 会
自动请模型写一份摘要，替换掉较早的记录；也可以用“对话 → 压缩上下文”手动压缩。

所有数据都在 `yaca.exe` 旁边的 `__yaca__` 里：

| 位置 | 内容 |
|---|---|
| `config.ini` | 模型、权限、网络和界面设置，可以直接编辑 |
| `sessions\` | 对话记录，每个对话一个文件 |
| `AGENTS.md` | 可选，对所有工作目录生效的说明 |

> [!WARNING]
> `config.ini` 以明文保存 API Key。把 U 盘借给别人之前，先删掉它或清空 Key。

升级时先退出 yaca，再替换 `yaca.exe`。`__yaca__` 不受影响。

## 不包含的功能

设计上 yaca 保持小巧：没有图片或语音输入、MCP、插件、子 Agent、遥测和自动更新。

## 开发

开发文档（中文）在 [.develope-docs/](.develope-docs/README.md)。构建需要 Windows、
Git for Windows 和 MSYS2 的 32 位 GCC：

```bat
lua55 tools\build.lua
build\host\lua.exe test\run.lua
```

产物是 `build\out\yaca.exe`。

## 许可

GPL-3.0。第三方组件见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
