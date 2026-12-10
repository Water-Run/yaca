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
- Windows XP SP3 和 Windows 7 SP1 只做逻辑验证。旧系统实机验证使用 Windows
  Server 2008，通过 `ssh jump` 后执行 `ssh win2008` 登录。
- 不引入需要安装的运行库，不改成运行时解包。原生代码进静态 Lua 库，不做成 DLL。
- 配置、会话等数据只写在 exe 旁边的 `__yaca__`。

# 文档风格

行文风格是第一要求。用户文档是 `README.adoc`、`README-zh.adoc` 和
`THIRD_PARTY_NOTICES.adoc`，用 AsciiDoc 编写并在 GitHub 上渲染。语气按传统软件
随附文档的写法：严肃、简洁、概要，行文流畅自然。

- AsciiDoc，UTF-8，不用 Markdown。源文本每行不超过 78 列（中文约 38 字），
  在记事本里也要读得通：不用 HTML 透传块和 `include::`。
- 头部属性沿用现有三份文件：`:toc: macro`、`:sectnums:`、`:sectanchors:`、
  `:experimental:`，以及 `env-github` 下的提示框图标。
- 开头依次是：标题 `= yaca x.y.z`（打包脚本从首行读版本）、Logo、一句话说明、
  版权与许可、发布状态、语言切换链接，然后是 `toc::[]`。
- 章节编号由 `:sectnums:` 生成，每节有显式锚点。参考数据用表格；菜单、按钮、
  按键用 `menu:`、`btn:`、`kbd:`；提示框只用于风险和状态，不要滥用。
- 中文里行内格式紧挨汉字时用非受限写法（`**粗体**`）；行内代码、宏和网址前后
  留空格、标点或换行，否则不会被识别。
- 发行包内三份文档改名为 `.txt`、换成 CRLF，互链随之改写，由
  `tools/package_release.py` 完成。仓库里只维护 `.adoc`。
- 改完用 Asciidoctor 渲染检查，不得有警告，方法见 BUILD.md。
- Logo 是根目录的 `logo.svg`，只用圆。深色配色写在 SVG 内的 `<style>` 里，
  图标生成器只读属性，ICO 不受影响。
- 只写当前版本。不写变更记录、开发过程和未来计划。日志在 git 里。
- 只写用户需要的内容：是什么、要求、安装、配置、使用、文件、排错、构建、许可。
  不写实现细节，不穷举边界情况。
- 用陈述句，语气平静克制。不用感叹、口语、营销用语和绝对化措辞。
- 定位写在“简介”开头：通用 AI Agent；传统 Windows 程序；单个 exe，XP SP3 到 Windows 11
  无需安装；便携，U 盘即用；能承担长时间开发，但更常用于现场排障修复。
  不要写成“又一个编程 Agent”。
- 两种语言的 README 章节编号与内容一一对应。
- 发布状态：未发布时 README.adoc 与 THIRD_PARTY_NOTICES.adoc 须含
  “Target qualification pending”，README-zh.adoc 须含“目标资格验证待完成”，
  都放在 IMPORTANT 提示框中。目前靠人工检查。
- 验收记录、资格证据、构建细节放 `.develope-docs/`（开发文档用 Markdown，中文）。
- 只给机器看的说明留在这里，不进用户文档。

# 版本

版本号采用 x.y.z，当前为 1.0.0。修改版本时同步 `src/yaca/app.lua`、`native/yaca.rc`、
`native/yaca.manifest`、`src/yaca/http.lua` 的 User-Agent，以及三份用户文档的标题。
