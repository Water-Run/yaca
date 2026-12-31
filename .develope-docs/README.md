# yaca 开发文档

项目目标是在单个 exe 严格小于 10 MB（10,000,000 字节）的约束下，提供功能完善的通用 AI Agent。

当前版本为 1.0。程序以一个 32 位 Windows GUI 可执行文件交付。
程序手册见[中文版](../docs/manual/zh.rst)和[英文版](../docs/manual/en.rst)，
组件版本与许可见[第三方说明](../THIRD_PARTY_NOTICES.rst)。

修改前阅读编码规范和架构说明。构建、打包及目标机自检的命令集中在构建文档中。
验收时以状态页开头列出的文件摘要为准，旧记录对应各自的版本快照。

| 文档 | 内容 |
|---|---|
| [HANDOVER.md](HANDOVER.md) | 接手说明：现状、没做完的事、待使用者决定的事项 |
| [CONVERSATION-REVIEW.md](CONVERSATION-REVIEW.md) | 前期需求、修复与验收快照，以状态页为准 |
| [FUNCTIONS-20261215.md](FUNCTIONS-20261215.md) | 按 52 条功能分支整理的操作入口、检查点和验收记录 |
| [CAPABILITIES.md](CAPABILITIES.md) | 现场排障流程、功能与权限对照、可供取舍的扩展 |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 分层、窗口与交互、Agent 回合、线程与事件、单文件打包 |
| [BUILD.md](BUILD.md) | 工具链准备、构建、测试、在目标机上验证 |
| [CODING-STANDARD.md](CODING-STANDARD.md) | 文件头与注释约束（验收要求） |
| [RELEASE.md](RELEASE.md) | GitHub Release 命名、附件、旧版兼容与回退 |
| [STATUS.md](STATUS.md) | 当前状态、已做的验证、待办 |
| [IMPLEMENTATION-20261214.md](IMPLEMENTATION-20261214.md) | Win2008 拖动与性能实测、Logo 提示、单文件体积、AgentLoop 实现与缺口 |
| [REVIEW-1.0.0.md](REVIEW-1.0.0.md) | 窗口重构复核范围、早期快照及源码摘要 |
| [coding-style.txt](coding-style.txt) | 通用代码风格参考 |

终端程序的旧版本保存在标签 `legacy-tui`（提交 `a7e5d5e`）中，
可用 `git show legacy-tui:路径` 查阅。
