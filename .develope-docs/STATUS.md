# 当前状态

更新日期：2026-12-09。版本 `1.0.0`（未发布），阶段：重启后的首个可运行版本。版本号采用 x.y.z。

## 已完成

- 仓库按新定义重构：单个 32 位 Windows 图形程序，Lua 5.5 + luainstaller 1.8.3 打包，
  原生层直接调用 Win32 API，HTTPS 由静态链接的 Mbed TLS 提供。
- Agent：OpenAI Chat Completions 与 Anthropic Messages 流式协议；九个工具；
  标准 / 只读权限与确认框；自动与手动上下文压缩；`AGENTS.md` / `CLAUDE.md` / `YACA.md`；
  会话保存与打开。
- 界面：主窗口（工作目录栏、RichEdit 对话、输入框、状态栏、菜单）、模型设置（含连接测试）、
  操作确认、打开对话；中英文界面；按 DPI 缩放；Common Controls 6 视觉样式。
- Logo：根目录 `logo.svg`，由 Lua Logo 去掉文字、两个圆改成对视微笑的智能体（眼睛与月牙形的嘴都由圆构成），只用圆；
  已生成图标并嵌入 exe。
- 用户文档改为传统软件风格的纯文本：`README.txt`、`README-zh.txt`、`THIRD_PARTY_NOTICES.txt`；
  上手内容并入 README，随发行包分发。
- 命令行参数改从 `GetCommandLineW` 读取（`native.sys_args`），中文路径作为参数或拖放到 exe 上可用；
  luainstaller 启动器传入的 `arg` 是 ANSI 编码。
- 旧终端版保留在标签 `legacy-tui`。

## 验证记录（2026-12-09）

| 项目 | 环境 | 结果 |
|---|---|---|
| 构建与 PE 审计 | Windows 11 主机，MSYS2 GCC 16.2.0 i686 | 通过：PE32、GUI 5.1、导入仅 kernel32/user32/advapi32/shell32/ole32/ws2_32/msvcrt |
| 单元测试 `test/run.lua` | 同上，`build/host/lua.exe` | 14/14 |
| 注释结构检查 | 同上 | 0 缺项 |
| `--selftest-core` | Windows 11 x64；Windows Server 2008 SP2 x64（WOW64） | 均通过 |
| `--selftest-net`（HTTPS GET） | 同上 | 均为 HTTP 200 |
| `--selftest-ui`（截图人工检查） | Windows 11（192 DPI）；Server 2008 SP2 交互会话（96 DPI） | 渲染正确；修复了 Server 2008 上 RichEdit 丢失单独换行的问题 |
| `--selftest-agent` | Windows 11，本地模拟服务，两种协议 | 均通过：流式、分片的工具参数、确认、结果回传 |

## 待办

- **目标资格验证待完成**：Windows XP SP3 实机、Windows 7 SP1 尚未运行；Server 2008 SP2
  只代表 Vista 内核。XP 需重点看 RichEdit 4.1、字体回退（无 Consolas / 微软雅黑）、
  Mbed TLS 握手、作业对象。
- 真实模型服务的端到端使用（只用本地模拟服务验证过协议）。
- 发行流程：打包 `yaca.exe`、`README.txt`、`README-zh.txt`、`LICENSE`、`THIRD_PARTY_NOTICES.txt`，发布前更新 README 的发布状态。
- 注释的全仓人工语义 Review 只覆盖了本次编写时的自查，尚未单独复核。
- 已知限制：一次只能有一个模型请求；HTTP 代理只支持 HTTP CONNECT；不支持 gzip 响应；
  `read` 一次最多读 512 KB；API Key 明文存放。
- 可考虑：多模型配置切换、导出对话为 Markdown、附带工具包（7-Zip、curl 等）。
- luainstaller 1.9.0 计划解决本项目打包时遇到的阻碍（luainstaller 仓库 `dev/PLAN-1.9.0.adoc`，
  B1–B13）。发布后改用其公开选项，去掉自写 `linit.c`、编译器包装、GDI 运行时加载、
  专用解释器和 `native.sys_args`。
