# yaca 仓库工作约束

修改前阅读并执行 [编码规范与注释约束](.develope-docs/CODING-STANDARD.md)，架构见
[ARCHITECTURE.md](.develope-docs/ARCHITECTURE.md)，构建与验证见
[BUILD.md](.develope-docs/BUILD.md)。

- 文件头固定包含 Author: WaterRun、Date、File、Description，顺序按规范，使用所在语言
  合法的注释语法。
- 所有具名、局部、嵌套和匿名函数、回调、方法、元方法及元表、结构体、函数原型必须完整注释。
  参数和返回值逐项标明，测试、脚本和辅助代码同样适用，不允许遗漏或占位注释。
- 注释覆盖检查（`lua55 tools/build.lua audit` 后运行 `build/host/comments.exe`）与人工语义 Review 都是验收要求；
  尚未完成时在 `.develope-docs/STATUS.md` 如实记录。
- 改动后至少运行构建（`lua55 tools/build.lua`）、单元测试（`build/host/lua.exe test/run.lua`）
  和注释检查。涉及界面或原生层时，在目标系统上跑对应的 `--selftest-*`。
- 界面、交互、启动默认值或打包改动，提交前在目标机运行
  [桌面回归](.develope-docs/DESKTOP-REGRESSION.md) 的完整入口。报告须对应交付文件。
  单项重跑、跳过、不可见桌面、旧构建或仅单元通过都不能算整体验收通过。
  用户反馈的直观缺陷应先补可失败的检查，再修复并记下复现、结果和未覆盖的部分。

# 兼容性底线

- 产物是一个 32 位 `yaca.exe`，从 Windows XP SP3 到 Windows 11 都要能运行。
- 最终的 `yaca.exe` 必须小于 10 MB（10,000,000 字节）。构建和发行打包
  均按文件实际字节数检查，达到上限即失败。README 只注明当前版本的
  实际体积，不写体积上限、构建检查或其他项目内部约束。
- 只用 XP 已有的 API；更新的 API 必须运行时探测。构建脚本的 PE 审计必须通过。
- Windows XP SP3 和 Windows 7 SP1 只做逻辑验证。旧系统实机验证使用 Windows
  Server 2008，通过 `ssh jump` 后执行 `ssh win2008` 登录。
- 不引入需要安装的运行库，不改成运行时解包。原生代码进静态 Lua 库，不做成 DLL。
- 数据默认写在 exe 旁边的 `__yaca__`。用户可在常规设置中改为本机
  （`%LOCALAPPDATA%\yaca`）或自定义文件夹（exe 旁的 `yaca-data.txt` 记录路径），
  `--data` 只对单次运行有效。除这一指针文件、用户选定的备份目录和工作文件外，
  不在数据文件夹之外写入。

# 打包

yaca 是 LuaInstaller 的模范项目，程序只用 LuaInstaller 打包。

- 常规构建、`candidate`、`preview` 和 `dist` 都由 `tools/build.lua` 调用 LuaInstaller
  的 `luai -b --file`，生成 `yaca.exe`。不另写启动器，不手工链接最终程序，也不换用
  其他打包工具。GCC 只用来编译静态库和测试宿主。
- 只用公开选项，不修改 LuaInstaller 的源码，也不打补丁。缺少的功能先在
  LuaInstaller 中实现并发布，再更新这里锁定的版本。
- 版本、标签和提交锁定在 `tools/deps.lua`。升级时同步 `THIRD_PARTY_NOTICES.rst` 和
  `src/yaca/credits.lua`。README 和手册只写名称，不写它的版本。
- 打包后的 strip、PE 审计和体积检查只处理或核对 LuaInstaller 的产物，
  不替代其中的打包步骤。
- 两份 README 和手册的第 12 章先说明用 LuaInstaller 打包，再写构建命令。

# 文档风格

行文风格是第一要求。用户文档是 `README.rst`、`README-zh.rst` 和
`THIRD_PARTY_NOTICES.rst`，以及编进程序的手册 `docs/manual/zh.rst` 和
`docs/manual/en.rst`，用 reStructuredText 编写并在 GitHub 上渲染。
不用 Markdown，也不用 AsciiDoc（luainstaller 已在用）。语气按传统软件随附文档
的写法：严肃、简洁、概要，行文流畅自然。

- UTF-8。英文源文本每行不超过 78 列。中文正文每段、每个列表项各占一行，段内不换行：
  GitHub 把换行显示成空格，汉字之间会多出空隙。表格仍不超过 78 列，单元格里
  优先在原有的空格处换行，其次在全角标点之后，不在词中间断开。
  GitHub 不处理 `include` 和 `raw`，不要用。
- 名称是 Yet Another Coding Agent 的缩写，在标题下的说明行和“简介”首句写出；
  GitHub 仓库简介以 “Yaca -- Yet Another Coding Agent” 开头。
- 开头依次是：标题 `yaca`（不写版本号）、右浮动的 Logo、
  说明行、字段表（平台、许可、版权）、语言切换链接、`contents` 目录
  （`:local:`、`:depth: 1`）。
- 章节标题手写编号（`1. About`），一级用 `-`、二级用 `~` 作下划线。
  参考数据用简单表格（`====` 边框），首列放不下时改写内容而不是换成网格表格。
  菜单和按钮用粗体（`**Settings > Model and connection**`），按键、路径、
  命令用行内代码。风险说明写成缩进的块引用，以粗体标签开头（Note、Caution、
  Warning；提示、注意、警告），不用 `note` 等指令：GitHub 不给它们样式，标题
  也不随语言变化。不要滥用。
- 反斜杠是转义符，Windows 路径一律放进行内代码。`__yaca__` 也必须放进行内
  代码，否则会被当作链接。
- 中文里行内标记前后要有空格或标点（全角标点可以），紧挨汉字不会被识别。
  结束标记后也不能直接跟“（”，遇到时改写句子，不要为此留空格。
- 中文用全角标点，英文用半角标点和直引号。汉字与字母、数字之间留一个空格，
  全角标点两侧不留空格。
- 外部链接较长时用命名引用，目标集中写在段落之后。
- 手册和第三方声明的离线副本由 `tools/package_release.lua --manual` 生成，改名、
  换行符和互链都由它处理。仓库里只维护 `.rst`。
- 改完用 docutils 渲染检查，不得有警告，方法见 BUILD.md。
- Logo 是根目录的 `logo.svg`，只用圆。不做深色模式等变体，软件本身没有。
- 只写当前版本。不写变更记录、开发过程和未来计划。日志在 git 里。
- 只写用户需要的内容：是什么、要求、安装、配置、使用、文件、排错、构建、许可。
  不写实现细节，不穷举边界情况。
- 用陈述句，语气平静克制。不用感叹、口语、营销用语和绝对化措辞。
- 正文可以有少量冷面的技术小幽默，以作者写的开场和 API Key 明文存储一段为准：
  用一本正经的陈述说一个技术上属实的事实，点到为止，每节最多一处。先把该说的
  说清楚，笑话不能代替说明。警告、注意、表格、操作步骤和许可信息里不写。
- 定位写在“简介”开头：通用 AI Agent；传统 Windows 程序；单个 exe，XP SP3 到 Windows 11
  无需安装；便携，U 盘即用；能承担长时间开发，但更常用于现场排障修复。
  名称虽是 Coding Agent，内容不要写成“又一个编程 Agent”。
- README 与程序手册是两套独立的源文件。README 面向 GitHub 上的读者，可以自由增删章节
  和图片，不影响程序。手册不提 README，README 也不承诺与手册内容相同。同一项行为变化时
  两处都要核对。
- 三份文档和手册都不写 yaca 的版本号，`test/desktop.lua` 会检查。
- 两种语言的 README 章节编号与内容一一对应，手册同样如此。
- 上手导引的“入门”由 `docs/manual/` 构建：须恰有 20 幅插图（`docs/images` 下 19 幅，
  加上以 `main` 代替的 `task` 录像），`:alt:` 只占一行。进阶主题按编号和标题引用
  第 3、5、6、9 章及 3.1、3.2、4.1、5.1、5.2、5.4、6.4、7.1 至 7.5 节，改动时同步
  `src/yaca/ui/` 下的 `advanced.lua` 和 `*_book.lua`。
- 手册第 11 章介绍手册自身。额外的界面示例放在 `docs/screens/<语言>/`，
  中英文按相同的顺序配图，不另占内置插图名额。
- 发布状态：目标资格验证已于 2026-12-30 经使用者确认完成。用户文档不写
  有时效性的状态字段：字段表只保留平台、（体积、）许可、版权，不加
  “Status / 状态”字段，也不写开发中、正式版、未发布或资格待完成等字样。是否正式
  发布仍由使用者决定。
- 验收记录、资格证据、构建细节放 `.develope-docs/`（开发文档用 Markdown，中文）。
- 只给机器看的说明留在这里，不进用户文档。

# 版本

程序版本号采用 x.y，当前为 1.0。发行标签为 `vx.y`。Windows 资源中的数字版本
和清单的程序版本补齐为 `x.y.0.0`，显示字符串仍为 `x.y`。
修改版本时同步 `src/yaca/app.lua`、`native/yaca.rc`、
`native/yaca.manifest` 和 `src/yaca/http.lua` 的 User-Agent。版本以 `app.lua` 为准，
打包脚本从那里读取并核对其余各处。用户文档不写版本号。
`src/yaca/context.lua` 的 `VERSION` 是对话目录的格式版本，不随程序版本改动。
