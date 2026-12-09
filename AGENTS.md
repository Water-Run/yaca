# yaca 仓库工作约束

修改前阅读并执行 [编码规范与注释约束](.develope-docs/CODING-STANDARD.md)，架构见
[ARCHITECTURE.md](.develope-docs/ARCHITECTURE.md)，构建与验证见
[BUILD.md](.develope-docs/BUILD.md)。

- 文件头固定包含 Author: WaterRun、Date、File、Description，顺序按规范，使用所在语言
  合法的注释语法。
- 所有具名、局部、嵌套和匿名函数、回调、方法、元方法及元表、结构体、函数原型必须完整注释。
  参数和返回值逐项标明，测试、脚本和辅助代码同样适用，不允许遗漏或占位注释。
- 注释覆盖检查（`tools/check_code_comments.py`）与人工语义 Review 都是验收要求；
  尚未完成时在 `.develope-docs/STATUS.md` 如实记录。
- 改动后至少运行构建（`lua55 tools/build.lua`）、单元测试（`build/host/lua.exe test/run.lua`）
  和注释检查。涉及界面或原生层时，在目标系统上跑对应的 `--selftest-*`。

# 兼容性底线

- 产物是一个 32 位 `yaca.exe`，从 Windows XP SP3 到 Windows 11 都要能运行。
- 只用 XP 已有的 API；更新的 API 必须运行时探测。构建脚本的 PE 审计必须通过。
- 不引入需要安装的运行库，不改成运行时解包。原生代码进静态 Lua 库，不做成 DLL。
- 配置、会话等数据只写在 exe 旁边的 `__yaca__`。

# 文档风格

用户文档（`README.md`、`README-zh.md`、`release/*-QUICKSTART*.md`）是写给人看的，
不是写给 agent 的。修改时保持这样：

- 只写当前版本。不写变更记录、发布背书，也不写“自 vX.Y 起”这类历史。日志在 git 里。
- 说到用户需要的地方就停。砍掉边界情况穷举、参数语义铺陈和实现内部细节。只有出错才用得上的
  细节不进 README（quickstart 的排错表可以有）。
- 用人会说的短句。不写规格书腔，不写层层限定，不写对冲链。
- 语气平静，陈述事实。用 “doesn't” / “不会”，不用 “never” / “绝不”；行为上的绝对说法用
  “by design” / “设计上” 放软。描述程序做什么，不说教。
- 有意识地用 GitHub Markdown：参考数据用表格，长列表放进 `<details>`，注意事项用引用块。
  标题下面只放语言切换链接，不放徽章，也不放导航行。`README.md` 和 `README-zh.md` 结构对齐，
  中英文 quickstart 也对齐。
- 定位写在开头：通用 Agent；传统 Windows 图形程序；单个 exe，XP SP3 到 Windows 11 双击即用；
  单文件便携、开箱即用（U 盘插上就用）；能长程开发，但更常用于排障修复。
  不要写成“又一个编程 Agent”。
- 验收记录、资格证据、构建复现步骤放 `.develope-docs/`，不进 README 或 quickstart。
- 发布状态标记：未发布时 README 须含 “target qualification pending”，README-zh 须含
  “目标资格验证待完成”，quickstart 须写明资格验证“待”完成。目前靠人工检查。
- 只给机器看的说明留在这里，不进用户文档。
