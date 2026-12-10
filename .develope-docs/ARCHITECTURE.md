# 架构

## 定位

一个 32 位 `yaca.exe`，Windows XP SP3 到 Windows 11 双击即用；配置与对话放在
exe 旁边的 `__yaca__`。Agent 结构参照 Claude Code、Codex 这类现有 Harness：
单 Agent 循环、工具注册表、权限审批、上下文压缩、项目说明文件、会话持久化。

## 分层

```
┌────────────────────────────── yaca.exe ──────────────────────────────┐
│ Lua 应用（src/）                                                       │
│   app.lua ─ 控制器：设置、工作目录、会话、菜单、对话框                   │
│   ui/      window（主窗口与对话渲染）· dialogs · markdown · kit         │
│   agent/   loop（回合循环）· tools · permission · prompt · compact     │
│   model.lua + providers/openai · anthropic ─ 流式协议适配               │
│   http.lua（请求、SSE）· sched.lua（协程调度）· config · sessions      │
│   json · ini · util · fsx · i18n                                       │
├──────────────────────────────────────────────────────────────────────┤
│ 原生层（native/，编进静态 Lua 库，由 linit_yaca.c 预载为 yaca.native）  │
│   core.c  事件队列、UTF-8/UTF-16、定时器、随机数、代码页转换            │
│   ui.c    Win32 窗口、控件、RichEdit、菜单、对话框、截图                │
│   fs.c    宽字符文件 API、系统信息                                      │
│   proc.c  无窗口子进程、合并输出、作业对象结束进程树                    │
│   net.c   Winsock + Mbed TLS 的 HTTP/1.1 客户端（工作线程）             │
├──────────────────────────────────────────────────────────────────────┤
│ Lua 5.5.1 · Mbed TLS 3.6.7（XP 补丁）· Mozilla CA 证书 · MinGW 运行时   │
└──────────────────────────────────────────────────────────────────────┘
```

## 线程与事件

Lua 只在 UI 线程运行。`ui_run()` 是唯一的消息循环。

- 网络请求和子进程输出在原生工作线程里完成，结果通过 `yaca_event_push`
  放进线程安全队列，再向隐藏的通知窗口投递一条唤醒消息。
- 消息循环收到唤醒后调用 Lua 注册的事件处理函数，逐条交付事件表
  `{source, type, id, number, data}`。交付期间不会重入；`MessageBox` 等模态循环里
  到达的事件留在队列里，等外层交付结束后继续。
- 窗口消息（点击、菜单、尺寸、关闭、输入框回车）也走同一个队列，
  由 `ui/kit.lua` 按句柄分发。销毁窗口时清除其回调和待交付的旧控件通知。

一轮对话在 `sched.spawn` 启动的协程里运行。需要等待时调用 `sched.wait(key)`：
HTTP 结束、进程退出、用户回答确认框、定时器到期都会 `sched.wake(key)`。
长时间的文件遍历用 `sched.tick()` 让出一次消息循环，界面保持响应。

## Agent 回合

`agent/loop.lua`：

1. 估算请求大小，超过上下文长度的 75% 时先压缩（`compact.lua`：请模型总结较早
   的历史，保留最新一次用户请求及其后的内容）。
2. `model.complete` 发送系统提示词、消息和工具定义，流式接收；文本增量实时显示。
3. 没有工具调用就结束本轮。否则逐个处理：`permission.decide` 给出 allow / ask / deny，
   ask 时弹确认框并等待；执行工具，结果写回会话。
4. 每一步后保存会话；达到 `MaxSteps` 或用户停止时结束。

停止会取消正在进行的 HTTP 请求，并拒绝待回答的确认。运行中的命令按作业对象
终止进程树；旧系统不允许分配子作业时终止直接子进程。递归搜索跳过重解析点。
显式操作工作目录下的链接路径需要单次确认。

会话内部消息格式与协议无关：`user` / `assistant`（含 `tool_calls`，参数是 JSON
文本）/ `tool`（`tool_call_id`、内容、`is_error`）。两个协议适配器负责与线上格式
互相转换；Anthropic 要求的角色交替在适配器里合并。

## 单文件打包

luainstaller 的单文件模式只有在“纯 Lua + 已验证的静态 Lua 库”时才直接启动，
带原生模块会改成解包到临时目录。因此：

- 原生层、Mbed TLS 和 CA 证书都编进 `liblua.a`；`linit_yaca.c` 替换 Lua 的
  `linit.c`，在 `package.preload` 里注册 `yaca.native`。在 luainstaller 看来这仍是
  纯 Lua 程序，使用 `--file-mode no-extract`。
- `src/yaca/native.lua` 通过 `package.preload` 取得模块，不出现字面 `require`，
  依赖扫描不会把它当成缺失的文件。
- luainstaller 只认一小组系统 DLL 导入（kernel32、user32、advapi32、shell32、
  ole32、ws2_32、msvcrt）。gdi32 和 comctl32 的函数在 `ui.c` 里运行时加载。
- 构建脚本生成编译器包装 `build/tools/yaca-gcc.cmd`（`LUAI_CC`）：链接可执行文件时
  追加资源对象（图标、清单、版本信息）、`-mwindows` 和所需库。
- luainstaller 用构建出的 32 位 `build/host/lua.exe` 运行，它的探测程序才能加载。

清单启用 Common Controls 6、系统 DPI 感知和 `asInvoker`。界面按 DPI 缩放；
XP 不认识的清单元素会被忽略。

## 兼容性约束

- 只用 XP SP3 已有的 API；构建时 `_WIN32_WINNT=0x0501`，编译选项 `-march=i686`
  （不要求 SSE2）。版本查询和 WOW64 检测通过 `GetProcAddress` 取得
  `RtlGetVersion` 和 `IsWow64Process`。获取版本失败时退回 `GetVersionExW`。
- C 运行库是 msvcrt，不用 UCRT。构建最后审计 PE：32 位、GUI 子系统 5.1、
  导入 DLL 白名单、禁用的 Vista+ 符号。
- 系统 TLS 不可用（XP 只有 TLS 1.0），HTTPS 全部走 Mbed TLS；熵源补丁改用 CryptoAPI。
- 路径全部用 UTF-8 ↔ UTF-16 的宽字符 API，中文路径可用。启动器给的 `arg` 是 ANSI，
  程序改用 `native.sys_args()`（`GetCommandLineW`）取参数。命令输出不是 UTF-8 时按
  OEM 代码页转换。
- 旧版 RichEdit（Server 2008 上观察到）会丢弃只含段落符的插入，`window.append`
  会把单独的换行合并到下一段文字里。

## 目录

| 路径 | 内容 |
|---|---|
| `src/` | Lua 应用，入口 `main.lua` |
| `native/` | 原生层、资源脚本、清单、图标 |
| `logo.svg` | 矢量 Logo（只用圆，内含深色配色），`tools/make_icon.py` 由它生成 `native/yaca.ico` |
| `tools/` | 构建、依赖锁、注释检查、图标生成 |
| `third_party/patches/` | 第三方源码补丁 |
| `test/run.lua` | 单元测试 |
| `README.adoc`、`README-zh.adoc`、`THIRD_PARTY_NOTICES.adoc` | 用户文档（AsciiDoc），发行包内改名为 `.txt` 随附 |
