# yaca 开发文档

yaca 1.0.0 起是单文件的 Windows 图形程序，由早先的终端程序重启而来。旧的终端版本
完整保留在 Git 标签 `legacy-tui`（提交 `a7e5d5e`）里，需要时用
`git show legacy-tui:路径` 或 `git checkout legacy-tui` 查看。

| 文档 | 内容 |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | 分层、模块、线程与事件模型、单文件打包原理 |
| [BUILD.md](BUILD.md) | 工具链准备、构建、测试、在目标机上验证 |
| [CODING-STANDARD.md](CODING-STANDARD.md) | 文件头与注释约束（验收要求） |
| [STATUS.md](STATUS.md) | 当前状态、已做的验证、待办 |
| [REVIEW-1.0.0.md](REVIEW-1.0.0.md) | 1.0.0 逐文件语义复核、范围和源码摘要 |
| [coding-style.txt](coding-style.txt) | 通用代码风格参考 |
