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
│   agent/   loop · history · tools · permission · prompt · compact     │
│   model.lua + providers/openai · anthropic ─ 流式协议适配               │
│   http.lua（请求、SSE）· sched.lua（协程调度）· config · sessions      │
│   json · ini · util · fsx · i18n                                       │
├──────────────────────────────────────────────────────────────────────┤
│ 原生层（native/，静态模块 yaca.native，由启动器预载）                  │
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

一个会话只有一个活动协程。普通回合和手动压缩共用启动、停止和返回空闲状态的路径。
`agent/loop.lua` 在一次普通回合中按以下顺序处理。

1. 估算历史、系统提示和工具声明所占的上下文，参考服务端上次报告的输入 token 数。
   超过窗口的 75% 时，`compact.lua` 优先摘要较早的对话。单次请求本身很长时，
   可以按完整的工具批次压缩，保留原始用户请求及最近一批调用与结果。若只有摘要和
   保留部分，不再重复压缩。中断、截断或空摘要均不改动原会话。
2. `model.complete` 发送请求并交付流式增量。暂时性 HTTP 错误最多重试两次，
   等待 1、2 秒，服务端要求更长时采用其整数秒数，超过 30 秒或无法解析就报错。
   鉴权失败、已开始的流中断和工具执行均不自动重试。
3. `history.lua` 检查本批调用 ID，保存助手回复，为每个调用预留一条结果。
   逐个按工具定义校验参数，执行 `permission.decide`，需要时等用户确认。
   同一轮中连续第三次及以后请求相同工具和参数时，已有会话授权也需要单次确认。
   只读拒绝优先，目录外操作和链接仍需逐次确认。
4. 每完成一个操作就替换对应结果并保存。模型收到完整的一批结果后再决定下一步。
   无工具调用、出错、达到 `MaxSteps` 或用户停止时返回空闲。

补充指示立即存入会话。请求或重试等待会中断，已经运行的工具先结束，同批余下调用标为
跳过。下一次请求包含新指示，迟到的旧回复不执行。手动压缩和模态审批期间不接收补充。
最后一条记录为用户消息或工具结果时，可以从菜单继续。重开会话时按 ID 核对相邻结果，
缺项标为中断、执行结果未知，重复或无法配对的记录报错。继续任务直接请求模型，
不会重新调度历史调用。

停止会取消正在进行的 HTTP 请求，并拒绝待回答的确认。运行中的命令按作业对象
终止进程树；旧系统不允许分配子作业时终止直接子进程。递归搜索跳过重解析点。
显式操作工作目录下的链接路径需要单次确认。

会话内部消息格式与协议无关：`user` / `assistant`（含 `tool_calls`，参数是 JSON
文本）/ `tool`（`tool_call_id`、内容、`is_error`）。两个协议适配器负责与线上格式
互相转换；Anthropic 要求的角色交替在适配器里合并。

实现参考了 [Codex 的工具结果配对](https://github.com/openai/codex/blob/main/codex-rs/core/src/context_manager/normalize.rs)、
[Claude Code 的可中断回合](https://code.claude.com/docs/en/how-claude-code-works)、
[OpenCode 的重复调用检查](https://github.com/anomalyco/opencode/blob/dev/packages/opencode/src/session/processor.ts)
和 [Pi 的继续任务、补充指示与参数校验](https://github.com/badlogic/pi-mono/blob/main/packages/agent/src/agent-loop.ts)。
yaca 的调度由 Win32 事件和 Lua 协程完成。

## 单文件打包

- `liblua.a` 保留 Lua 原版 `linit.c`。原生模块、Mbed TLS 和 CA 证书归档为
  `libyaca.a`。两者静态链接到单个 exe，不需要随附 DLL。GDI 和公共控件直接链接。
- `build/host/lua.exe` 是运行打包工具和单元测试的 32 位解释器。
  `tools/preload.c` 调用原版库初始化函数后，向 `package.preload` 注册 `yaca.native`。
- 常规构建锁定 luainstaller 1.8.5。编译器包装脚本为启动器加入预载入口、资源对象、
  GUI 子系统和所需静态库。依赖扫描使用 `src/yaca/native.lua`，运行时由预载项提供模块。
- 联调构建使用 luainstaller 1.9 的 `--static-module`、`--windows-subsystem`、
  `--windows-resource`、`--windows-utf8-args` 和有序的 `--link-library`。
  启动器自行注册模块，不使用上述包装脚本、预载入口和 Lua 垫片。
  两种方式都强制 `--file-mode no-extract`，最终产物独立执行相同的 PE 审计。

清单启用 Common Controls 6、系统 DPI 感知和 `asInvoker`。界面按 DPI 缩放；
XP 不认识的清单元素会被忽略。

## 兼容性约束

- 只用 XP SP3 已有的 API；构建时 `_WIN32_WINNT=0x0501`，编译选项 `-march=i686`
  （不要求 SSE2）。版本查询和 WOW64 检测通过 `GetProcAddress` 取得
  `RtlGetVersion` 和 `IsWow64Process`。获取版本失败时退回 `GetVersionExW`。
- C 运行库是 msvcrt，不用 UCRT。构建最后审计 PE：32 位、GUI 子系统 5.1、
  导入 DLL 白名单、禁用的 Vista+ 符号。
- 系统 TLS 不可用（XP 只有 TLS 1.0），HTTPS 全部走 Mbed TLS；熵源补丁改用 CryptoAPI。
- 路径使用宽字符 API。1.9 启动器提供标准 UTF-8 参数，1.8 的预载入口另提供
  `native.sys_args()` 从宽命令行取参数。命令输出不是 UTF-8 时按 OEM 代码页转换。
- `read` 通过 `_wfopen` 打开 Unicode 路径，在 Lua 中用 64 KiB 块扫描至指定行。
  只保留单行预览和一页结果，跨块合并 CRLF 和多字节字符。使用 Lua 的文件关闭机制，
  失败、取消和提前返回都会关闭文件。
- 旧版 RichEdit（Server 2008 上观察到）会丢弃只含段落符的插入，`window.append`
  会把单独的换行合并到下一段文字里。

## 目录

| 路径 | 内容 |
|---|---|
| `src/` | Lua 应用，入口 `main.lua` |
| `native/` | 原生层、资源脚本、清单、图标 |
| `logo.svg` | 矢量 Logo（只用圆），`tools/make_icon.py` 由它生成 `native/yaca.ico` |
| `tools/` | 构建、依赖锁、注释检查、图标生成 |
| `third_party/patches/` | 第三方源码补丁 |
| `test/run.lua` | 单元测试 |
| `README.rst`、`README-zh.rst`、`THIRD_PARTY_NOTICES.rst` | 用户文档（reStructuredText），发行包内改名为 `.txt` 随附 |
