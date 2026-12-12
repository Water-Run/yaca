# yaca 1.0.0 源码语义复核

本页由 Codex 按声明和调用方复核。当前构建和实机核对结果见 [STATUS.md](STATUS.md)。

## 2026-12-12 晚间候选 73e03c35

复核以原生入口、Lua 调用点和对应测试为单位。以下记录本轮检查范围。

| 范围 | 核对结果 |
|---|---|
| 交互与绘制 | 标签移动按按钮身份定位，关闭区不发起拖动。插入线随捕获释放。列表移动期间保留原选择，松手只提交一次。原生步进框沿用统一取值范围。联动时间轴不允许相同起止值。 |
| 编辑与阅读 | 行号来自 RichEdit 可见行的实际坐标。源码按原编码往返检查，INI 保存核对原字节、格式和独占锁。导引预览保留原控件，缩小及 Esc 恢复原阅读位置。 |
| 任务与连接 | 审批复查最新规则，删除和改名不能用自动判断替代必要的人工确认。应用控制按读写能力二次检查，入口不提供审批和提权。跨标签测试核对来源、移动后的顺序和禁止动作。 |
| 密钥与提示 | 密码按 UTF-8 字符数计，校验两次输入，处理后台任务回调和提示中的明文泄漏。连接备注与附加提示分别处理，RDP 不向模型公开。 |
| 文件与脚本 | 脚本进程用短输入或临时文件，按设置提供六个附加模块。ZIP 按本地头和中央目录核对路径与大小，逐项校验 CRC，失败按已创建清单回收。 |
| 兼容性 | 检查 PE32 系统导入及 DPI、富文本、任务栏、中文代码页的回退路径。Windows 11 和 Server 2008 SP2 均使用同一候选文件。 |

结构检查另见 STATUS。以上为本轮变更的语义复核，尚无独立人工逐项签核。
断开的远程桌面不能确认实机画面质感。尚未对真实计费模型、实际 RDP 登录或跨屏拖动进行资格验收。

## 2026-12-12 界面与压缩阶段检查

核对了相邻尺寸消息的合并边界、句柄复用校验、行星缓存释放、RichEdit 插图与
临时 COM 引用的所有权、流式内容和最终正文顺序、配置和会话覆盖值、压缩导出
前后的字节一致性。测试中只批准固定的本地等待命令。结构清单 1332 项。
尚待逐项复核长回复期间手动选区、跨标签计时器退出、工作目录改名与模型切换时的
推理数据边界。本次为阶段检查，未完成全部语义验收。

## 2026-12-12 密钥保护、工作树、单页设置和新工具链

本轮核对了下列入口、持久化边界和失败路径。声明清单为
`build/tabs/coverage-lua.txt`，覆盖 91 份自有文件、1308 个声明。测试使用合成数据。

| 范围 | 语义核对 |
|---|---|
| `native/secret.c`、`secret.lua` | 在系统目录按需加载 DPAPI。检测使用无敏感数据的往返验证，并区分登录会话。校验密码、密文和随机输入长度。工作线程完成派生和认证，不进入 Lua。失败不交付明文，退出前清除派生密钥和私有缓冲区 |
| `config.lua`、`ui/keys.lua`、`ui/dialogs.lua` | 明文降级须确认，取消恢复保护选项。新连接和旧配置分开处理。加密项不同时写入明文，密码提示参与认证。校验更换主机、重排、密钥替换、密码重试和失效记录。保护只覆盖模型密钥，提示和原有归档仍可读 |
| `app.lua`、`probe.lua`、`agent/btw.lua` | 连接测试、主请求和随问先取得相应连接的授权。核对延后执行、保留原草稿、取消与多次提交路径。缓存按来源及密文区分，宿主退出后不复用 |
| `sessions.lua`、`ui/navigation.lua` | 仅在 Context 内登记。空父目录与有对话的子目录分别显示，原有空叶目录仍可读。移除仅处理对应层已确认的 XML 和验证过的登记标记。排除链接、外部项目、子目录和备份，复查文件大小及时间戳，移动失败逆序恢复 |
| `ui/preferences.lua`、`ui/window.lua`、`ui/tabs.lua`、`native/ui.c` | 设置只占一个标签。通用选项、外观、发送顺序、模式顺序和服务列表分别绑定。检查窗口缩放、悬停、编辑框选择、按需菜单图标、指示灯和管理员状态。导引图保持点击入口，核对切换、解码及销毁 |
| `agent/prompt.lua`、`providers/catalog.lua`、`updates.lua` | 提示词以实际工具、系统位数、权限和 Lua 版本为准。新增与编辑分别处理预设和自定义地址。启动检查只向固定来源读取版本，结果不持久化 |
| `tools/build.lua`、`tools/package_release.lua`、`native/net.c` | 检查打包版本、提交、临时副本的兼容调整、运行时可选接口、IPv4 回退、资源和 PE 导入。手册转换和测试依赖独立于桌面程序 |
| `tools/check_code_comments.lua`、`tools/syntax.c`、`tools/driver.c`、`test/` | 复查语法树生命周期、声明归属、测试进程句柄、环回监听、超时及临时目录清理。区分 SSH 服务登录和交互桌面。重试只允许原始测试消息送达一次，测试结束核对日志和 INI |

本次为源码语义复核和功能验证，未进行独立密码学审计。Lua 字符串由垃圾回收器管理，
不能保证进程内所有临时明文均立即抹除。Windows 2000 尚无实机结果。

## 2026-12-12 导航、即时设置、上手导引与便携存储

本轮按入口、状态所有者和结束路径逐项核对以下变更。结构检查清单为
`build/tabs/coverage.txt`，覆盖 85 份自有文件、1169 个声明。实测另见状态页。

| 范围 | 语义核对 |
|---|---|
| `app.lua`、`ui/tabs.lua`、`ui/window.lua` | 新建、关闭和重新选择标签时的焦点、各自的草稿、模型选择、任务与工具请求。重用工作树时重新绑定来源页，关闭来源页解除引用。后台审批只回到发起它的对话 |
| `native/ui.c`、`ui/navigation.lua`、`native/navigation.c` | 列表和树按右击位置确定对象，XML 操作先检查地址。原生菜单、密码框复制限制、查找、托盘注册失败回退、Explorer 重建、拖动分隔线和折叠位图。目录查询仅一层，按请求号和节点对象丢弃迟到结果，后台线程不进入 Lua |
| `config.lua`、`ui/kit.lua`、`ui/dialogs.lua` | 下拉与勾选即时应用，文本延时合并并在离开或退出前检查。配置版本冲突不替换运行状态。按对象识别同名模型，排序或删除不会把密钥转移至其他记录 |
| `providers/catalog.lua`、`providers/openai.lua`、`model.lua`、`agent/history.lua` | 只补全列明的 HTTPS 主机与协议组合。模型特有的上限字段、工具签名与跨轮字段仅发送到对应服务。后续推理文本只保存在内存 |
| `probe.lua`、`updates.lua`、`commands.lua`、`agent/loop.lua` | 测试独立于工具和对话数据，耗时状态与具体连接关联。固定 GitHub 版本源，预览列表独立于稳定版判定。命令完整匹配，权限矩阵和提示词在下一次模型请求前刷新 |
| `sessions.lua`、`context.lua`、`backup.lua`、`native/backup.c` | 对话标记沿用路径摘要，旧 XML 可无状态字段。备份默认关闭。检查每级路径和源、目标普通文件，写入临时副本后逐字节回读，再替换对应 XML。相同源实例按目标锁协作。取消、离线、权限不足和源消失时保留已有副本 |
| `log.lua`、`ui/storage.lua` | 事件名白名单、时间轮转、容量边界、并发追加、配置启停和异常提示。对话地址仅写摘要。日志不接收正文、命令行、错误原文或口令 |
| `native/picture.c`、`native/mark.c`、`ui/motion.lua`、`ui/help.lua`、`ui/reader.lua`、`ui/question.lua` | 按需解码可信内嵌 PNG，释放位图、流和模块。图标动作及临时色在离页和最小化时暂停。导引与快捷键独立，Markdown 查看保留单色。随问不写入主对话 |
| 构建、资源及测试 | 核对 `tools/package_release.lua` 的版本、PE、发布目录及复制后校验。资源编号与双语插图对应。测试仅操作临时安装，覆盖实际窗口、两种语言的导引资源、连接排序、备份状态与日志轮转。未对用户现有模型发送计费请求 |

## 2026-12-12 标签栏和并行对话

复核范围为本次改动和新增的标签模块、测试及调用处。结构检查覆盖 72 份文件中的
975 个声明，结果见 `build/tabs/coverage.txt`。以下为 Codex 的代码复核记录。

| 范围 | 已核对的行为 |
|---|---|
| `native/ui.c` | 外框、页面、表单的父子关系。分页按钮和关闭按钮的绘图状态、实际字体测宽、DPI、键盘组合、焦点、表单滚动条、窗口销毁和句柄回收 |
| `ui/tabs.lua`、`ui/window.lua`、`ui/layout.lua` | 当前页和后台页的区域分配、按标题长度分配宽度、空白页编号、溢出按钮、关闭时的返回目标与最后一页重建 |
| `app.lua` | 每个标签独立的设置快照、Agent 和输入输出回调。权限实时判定、后台审批的延迟展示、退出确认、切换时的焦点和动画、删除已打开会话的保护及管理员重启的目标 |
| `ui/kit.lua`、`ui/dialogs.lua`、`ui/reader.lua`、`i18n.lua` | 内嵌表单与临时模态编辑器的归属、设置未保存检测、关闭时取消异步任务、只读查看页、权限页按当前选择刷新、便携更新说明 |
| `selftest.lua` 和 `test/` | 使用实际菜单命令进入各页。测试只查找本进程的可见子控件。核对两个独立请求的工具清单、审批与落盘记录，检查重开同一文件、跨页草稿和十页循环。人工检查实机截图与手册描述是否相符 |

## 2026-12-12 单文件候选版复核

按新版代码及调用方复核新增声明与原注释的行为描述。本轮清单在
`build/manual/coverage-final.txt`，70 份自有文件、920 个声明。下表只列本轮复核内容。
外部依赖源码按锁定档案和补丁的摘要校验。

| 文件或模块 | 语义复核范围 |
|---|---|
| `config.lua`、`ini.lua` | 默认项补全、注释及未知键、旧目录拒绝与确认归档、原子提交与编辑冲突、默认模式和三个顺序、连接间密钥隔离。持久化字段不含 SSH 密码 |
| `native/fs.c`、`native/xml.c`、`xml.lua`、`sessions.lua`、`context.lua`、`agent/parameters.lua` | 目录与文件名校验、重解析点、路径摘要、索引失效、文件大小、短锁、流式摘要、长度与深度上限、XML 资源释放、字节字段、旧版只读导入、压缩后完整历史和模型引用。复现并修复小写盘符造成多次另存 |
| `agent/loop.lua`、`agent/permission.lua`、`agent/prompt.lua`、`agent/tools.lua`、`agent/compact.lua` | 五项权限合并、每次工具执行检查、请求快照失效、Shell 可用性、单次确认、重试、引导与排队边界、插入和停止、保存失败时中断、结果预留与历史引用 |
| `native/net.c`、`agent/ssh.lua`、`updates.lua`、`http.lua` | 非阻塞握手、指纹先于认证、独立工作线程与任务 id、网络等待释放密码库锁、命令输出上限、取消与释放、内存字段和错误报告、固定更新地址与稳定标签检查。libssh2 的补丁修正 RSA 公钥分量的偏移、符号填充和成功返回值 |
| `native/ui.c`、`native/markdown.c`、`ui/reader.lua`、`ui/ink.lua`、`ui/markdown.lua` | 颜色对及高对比度、切换主题时的选区与字符范围、GDI 资源、拖动捕获、键盘优先级和输入法、标准 Markdown 解析回调、只读查看器的单色排版、文件选择器、分批渲染和关闭后取消 |
| `app.lua`、`ui/window.lua`、`ui/layout.lua`、`ui/dialogs.lua`、`ui/kit.lua`、`i18n.lua`、`selftest.lua` | 动态按钮顺序、当前/默认模式、对话标注、连接列表、快捷键、窗口销毁、权限状态与重启参数。实机截图复查并修正流式答复标题粘连、图标偏位及英文选项截断 |
| `tools/build.lua`、`tools/deps.lua`、`tools/package_release.py` 与资源 | 静态库组成、依赖锁和补丁、无解包启动方式、PE 版本字段、唯一程序附件、发布草稿、离线阅读副本及互链 |
| `test/` | 确认独立数据目录、回环服务、临时 RSA 密钥和合成凭据。GUI 测试只操作本次创建的进程。核对测试结束路径、截图内容和双语手册示例。`manual_screens.py` 在隔离配置中逐项核对 User 的五项权限，第二个模型只编辑草稿并取消，不发送请求 |

仍需由实际操作者确认接受系统提权后的桌面行为、所用模型服务和实际 SSH 服务器的协商范围。
以上复核由 Codex 完成，未声称独立人工签署。

## 2026-12-12 外观、动效、随问与权限

在下方窗口重构的基础上复核本次改动。完整清单位于 `build/carbon/inventory.json`，
按 53 个自有文件、711 个声明进行结构检查。下表列出后续新增或再修改的代码，
以及本次对照实现、调用方、错误返回和资源归属检查的内容。

| 文件 | 文件 SHA-256 前 12 位 | 语义复核范围 |
|---|---|---|
| `logo.svg` | `1a4486fabffd` | 圆心、轨道半径、瞳孔与眼球边界、嘴的纵向缩放 |
| `native/mark.c` | `fdadea622d1a` | 位图上限、边缘覆盖率、眼睑开合、坐标系、绘制和释放 |
| `native/yaca.h` | `f2d6b5dd4934` | 姿态字段、绘制原型和参数单位 |
| `native/ui.c` | `738bd5217662` | 主题重绘、DWM 探测、控件子类、焦点与旧系统回退、颜色区间和选区恢复、图标局部重绘 |
| `native/net.c` | `9bfcc01af8b6` | 非阻塞 BIO、握手及收发重试、套接字等待与 TLS 临界区分离、错误退出时的锁和对象释放 |
| `native/fs.c` | `b38f0c8da58e` | 有效令牌查询、组 SID 的生命周期和未知状态 |
| `src/yaca/agent/btw.lua` | `052640c3e3e0` | 命令边界、引用长度、隔离请求、工具拒绝、停止后丢弃旧回调 |
| `src/yaca/agent/permission.lua` | `c69e355205bf` | 未知类别拒绝、三类授权分离及撤销、只读和链接限制 |
| `src/yaca/agent/prompt.lua` | `2c104ae4208d` | 全局及项目说明跳过目录和重解析点 |
| `src/yaca/agent/tools.lua` | `c12910464f83` | Lua 工具类别和只读模式下的声明筛选 |
| `src/yaca/app.lua` | `6a628f7ad5f0` | 随问在补充指示前分流、授权失效时机、退出时释放计时器和请求 |
| `src/yaca/config.lua` | `662c202d2aa7` | 配置默认值、无效时段回退与读写往返 |
| `src/yaca/i18n.lua` | `bce8c833a6e4` | 两种语言的控制项、错误提示、快捷键和权限说明 |
| `src/yaca/ui/appearance.lua` | `38eb7418352c` | 24 小时制输入、半开区间、跨午夜、分钟计时器取消及重建 |
| `src/yaca/ui/motion.lua` | `ed553ae9b520` | 单定时器、时钟回绕、片段间停顿、关闭动效和静止时段 |
| `src/yaca/ui/question.lua` | `4b6d9349d0a5` | 独立输入、重用窗口、流式显示、取消和复制答复 |
| `src/yaca/ui/dialogs.lua` | `bc999779d62a` | 外观验证、身份展示、授权撤销、保存失败与确认范围 |
| `src/yaca/ui/kit.lua` | `7b15bc7735e6` | 非模态附属窗口与审批等模态窗口的禁用和恢复 |
| `src/yaca/ui/layout.lua` | `c8b525f60c3e` | 宽度断点、示例排列、侧栏和编辑框边界 |
| `src/yaca/ui/markdown.lua` | `6cc53759caa0` | Markdown 色值和深浅色映射 |
| `src/yaca/ui/window.lua` | `e2a610c8e1b6` | 模式变化、标题栏图标位置、菜单命令与快捷键、正文和输入控件状态 |
| `src/yaca/selftest.lua` | `83f531811ef1` | 九张截图与附属窗口的关闭顺序 |
| `test/run.lua` | `3a0283ac6324` | 颜色时段、布局、动作、独立授权和随问上下文用例 |
| `test/btw.py` | `40d832316239` | 仅使用专用进程和回环服务、超时清理、双协议并发与落盘断言 |
| `test/window.py` | `fc8bc1e2894b` | 测试窗口筛选、外观切换、错误输入及只读权限展示 |
| `tools/build.lua` | `61bb45c62c98` | SVG 图层顺序与坐标、生成头文件位置及静态链接 |
| `tools/make_icon.py` | `c3c501c7fc59` | 六种尺寸、BMP 编码、椭圆变换及动效预览 |

## 2026-12-12 窗口交互与用户手册

以 `fb64755` 为改动基准，检查本轮新增和变更的自有代码，核对两个平台上的窗口行为。
下表列出涉及的文件。完整清单由注释检查器生成，保存在
`build/ui-20261212/verified.json`，包含 47 个文件、636 个声明，无结构缺项。

| 文件 | 文件 SHA-256 前 12 位 | 复核范围 |
|---|---|---|
| `native/ui.c` | `e5019661daa1` | 句柄回收、父子窗口消息、图形上下文保存及恢复、画笔和剪贴板内存归属、系统配色、DPI、键盘与输入法、RichEdit 选区 |
| `src/yaca/app.lua` | `213dbebb972a` | 当前对话与草稿切换、原路径不可用时的确认、删除后退出、权限保存失败的回退、菜单和按钮状态同步 |
| `src/yaca/config.lua` | `c18486c3b9b8` | 数值输入上下界和 INI 加载边界共用，拒绝非十进制或越界值 |
| `src/yaca/i18n.lua` | `a323dc4f5e18` | 中英文控件文字、提示、快捷键说明和格式化参数 |
| `src/yaca/sessions.lua` | `1164d4d76b43` | 按时间及文件标识排序、限制读取摘要的数量、按标题和路径字面筛选 |
| `src/yaca/agent/loop.lua` | `3ae12145167a` | 审批请求中的工具名、权限原因和实际工作目录 |
| `src/yaca/agent/tools.lua` | `266255216ff8` | 完整文件写入、全局替换和 Lua 文本的审批描述及返回项数 |
| `src/yaca/ui/kit.lua` | `7b097fbf8de7` | 模态窗口对输入事件的限制、坐标换算和列表文本长度 |
| `src/yaca/ui/layout.lua` | `f26228c59bd7` | 侧栏收起、示例数量、阅读区与输入框的边界 |
| `src/yaca/ui/window.lua` | `728e2d3d1400` | 控件回调、操作状态、命令映射、最近列表选中项、示例填入和结果摘要 |
| `src/yaca/ui/dialogs.lua` | `81ca04feed52` | 表单错误定位、连接测试关闭后的回调、单次与会话授权、按文件标识删除、指南关闭路径 |
| `src/yaca/selftest.lua` | `9637fb92d798` | 六张图片与报告的写入、模态窗口的销毁顺序、截图失败处理 |
| `test/run.lua` | `eab723549822` | 完整审批、布局边界、数值校验和历史筛选的断言 |
| `test/window.py` | `b5c7eb29b9ce` | 仅定位测试进程的窗口、消息超时、删除目标校验、测试目录生命周期和异常退出清理 |

## 2026-12-10 快照

以下为原始快照的复核范围和文件摘要，后续改动另行记录。

### 范围和结论

共核对 42 个自有文件、554 个声明。清单包括 510 个函数或局部、匿名函数，34 个 C 原型或函数指针声明，6 个结构体、1 个枚举、2 个元表和 1 个测试类。无函数的文件核对文件头、数据和使用位置。第三方原始源码按依赖锁识别。

按声明定位相邻注释和实现，逐项比对形参、直接及透传返回值、调用方、副作用、失败分支和资源归属。下表归纳各文件的核对内容。发现的不一致已在本次工作树中修正。运行结果另见[验收记录](STATUS.md)。

验收包 SHA-256 为 `525d830ca2861e951d57d4522505ff4c5a8efe605015b5aebe83d84e80093146`，包内 exe SHA-256 为 `d8a1a05568c25e32b1ac58c327b9cc95da893e448f174dec26ed6b2964d4be92`。

### 逐文件记录

| 文件 | 声明数 | 文件 SHA-256 前 12 位 | 核对内容 |
|---|---:|---|---|
| [logo.svg](../logo.svg) | 0 | `fc3880380e45` | 核对文件头、画布及圆的层次。按生成器重绘后与仓库 ICO 逐字节相同。 |
| [native/core.c](../native/core.c) | 26 | `12b325af6f76` | 核对 UTF 转换、成对参数的所有权、事件分配与释放、已退役通知清除、定时器及随机数错误返回。 |
| [native/fs.c](../native/fs.c) | 22 | `eaf748a198b4` | 核对字节上限及截断标志、枚举结束、重解析属性、原子替换、移动、删除及系统参数。 |
| `native/linit_yaca.c`（已移除） | 2 | `bc1bbafa1e85` | 核对模块原型、标准库位序、预载项和初始化前后的 Lua 栈高度。 |
| [native/net.c](../native/net.c) | 25 | `510a4eae5143` | 核对地址解析、套接字等待、代理、证书校验、分块解码、取消时机、错误事件和工作线程清理。 |
| [native/proc.c](../native/proc.c) | 6 | `19d8ced0280a` | 核对继承句柄、挂起启动、作业分配、线程恢复、槽位释放及异步退出通知。 |
| [native/ui.c](../native/ui.c) | 57 | `2baa3bbf58f6` | 逐项比对动态 API 原型、控件注册、消息回调、菜单所有权、截图清理、RichEdit 坐标及事件循环退出。 |
| [native/yaca.h](../native/yaca.h) | 20 | `9ccd2da2efca` | 逐个对照定义中的参数、返回和所有权，核实跨文件使用的队列、转换、完整写入及模块注册原型。 |
| [native/yaca.manifest](../native/yaca.manifest) | 0 | `6b34c83a0211` | 核对 x86、版本、Common Controls 6、asInvoker 和 DPI。包内清单与源文件字节一致。 |
| [native/yaca.rc](../native/yaca.rc) | 0 | `d08d3d830c41` | 核对图标和清单的资源号，以及 exe 中的产品版本、文件版本和六个图标尺寸。 |
| [src/main.lua](../src/main.lua) | 2 | `1791137f62eb` | 核对宽字符参数、四种自检分派、普通启动、回溯和进程退出码。 |
| [src/yaca/agent/compact.lua](../src/yaca/agent/compact.lua) | 5 | `58385fba00bc` | 核对触发估算、摘要字节预算及替换时机。最新用户请求和工具往返完整保留。 |
| [src/yaca/agent/loop.lua](../src/yaca/agent/loop.lua) | 19 | `e66b83c155ec` | 核对流式回调、工具参数、授权、取消、使用量、会话保存、步数限制和两种压缩入口。 |
| [src/yaca/agent/permission.lua](../src/yaca/agent/permission.lua) | 1 | `23b2fa4fc482` | 逐分支核对两个返回值，覆盖目录内外、显式链接、只读操作和会话授权。 |
| [src/yaca/agent/prompt.lua](../src/yaca/agent/prompt.lua) | 4 | `672fbc974111` | 核对系统版本及机器信息两个返回值，全局和项目指令的读取顺序、字节上限及系统提示。 |
| [src/yaca/agent/tools.lua](../src/yaca/agent/tools.lua) | 42 | `4eb8b1535fcc` | 逐工具比对参数、路径、确认文本、实际执行及错误返回，覆盖截断、CRLF、遍历、进程和嵌入 Lua。 |
| [src/yaca/app.lua](../src/yaca/app.lua) | 32 | `b04c1d2c9562` | 核对工作目录及会话选择、主窗回调、一次性确认、菜单分派、状态渲染、退出时取消和保存。 |
| [src/yaca/config.lua](../src/yaca/config.lua) | 6 | `5fe514fbc6d8` | 核对旁置数据目录、各项默认值及范围。写入成功后更换正在使用的 INI 文档。 |
| [src/yaca/fsx.lua](../src/yaca/fsx.lua) | 5 | `c488019bd737` | 核对目录创建、stat 简化返回、文本/截断/二进制三项返回、UTF-8 边界和遍历停止条件。 |
| [src/yaca/http.lua](../src/yaca/http.lua) | 8 | `3305d7d77400` | 核对 URL/端口、HTTP 代理请求目标、User-Agent、完整/部分响应和分片 SSE。 |
| [src/yaca/i18n.lua](../src/yaca/i18n.lua) | 2 | `763c394004b2` | 核对中英文选择、缺失键回退、格式参数、链接确认原因及输出上限标签。 |
| [src/yaca/ini.lua](../src/yaca/ini.lua) | 6 | `587b2b1a3991` | 核对节和键的顺序、删除与覆盖的副作用、BOM、注释和 CRLF 序列化。 |
| [src/yaca/json.lua](../src/yaca/json.lua) | 19 | `63617a1e379b` | 核对弱键元表、null 哨兵、对象/数组、编码异常、解码位置、深度及二元错误返回。 |
| [src/yaca/model.lua](../src/yaca/model.lua) | 3 | `9289591b017b` | 核对协议选择、首个 SSE 错误、取消、非成功 HTTP 状态及透传的最终结果。 |
| [src/yaca/native.lua](../src/yaca/native.lua) | 0 | `6883d5e919c0` | 无自有函数。核对 package.loaded、静态预载加载器及模块不可用时的错误。 |
| [src/yaca/providers/anthropic.lua](../src/yaca/providers/anthropic.lua) | 7 | `fc5fbf4b3e6e` | 核对角色合并、工具块和 ID、增量 JSON、用量、截断及普通回复，用真实 Messages 接口复验。 |
| [src/yaca/providers/openai.lua](../src/yaca/providers/openai.lua) | 6 | `4aa6dad028e9` | 核对消息和工具定义、按索引合并增量、终止信号及长度上限，用真实 Chat Completions 接口复验。 |
| [src/yaca/sched.lua](../src/yaca/sched.lua) | 14 | `6cbfcc5b7115` | 核对弱键错误处理表、协程挂起与唤醒、定时器失败清理、取消及让出消息泵。 |
| [src/yaca/selftest.lua](../src/yaca/selftest.lua) | 33 | `6781f83fca8c` | 核对核心、网络、界面和 Agent 各自的参数、回调、计数、写报告及退出条件。 |
| [src/yaca/sessions.lua](../src/yaca/sessions.lua) | 10 | `a9092a5dfec0` | 核对 ID、元数据顺序、保存/删除结果、损坏消息处理及改名会话再保存的目标。 |
| [src/yaca/ui/dialogs.lua](../src/yaca/ui/dialogs.lua) | 24 | `3511708b1223` | 核对编辑值提交、测试请求关闭、删除失败和确认框的两个返回值；结束回调只生效一次。 |
| [src/yaca/ui/kit.lua](../src/yaca/ui/kit.lua) | 8 | `fe38cfb2997f` | 核对窗口与控件的归属、事件表、销毁与重新激活顺序、DPI 换算和表单布局返回值。 |
| [src/yaca/ui/markdown.lua](../src/yaca/ui/markdown.lua) | 3 | `a7fc90d3372e` | 核对行内解析、样式复制、输出表追加、围栏代码、标题和列表渲染。 |
| [src/yaca/ui/window.lua](../src/yaca/ui/window.lua) | 26 | `b052b863f8de` | 核对控件布局、流式文本及最终渲染、RichEdit 位置、延后写入的换行和重开会话。 |
| [src/yaca/util.lua](../src/yaca/util.lua) | 18 | `508086b15690` | 核对字节预算和截断标志、UTF-8、驱动器及 UNC 路径的词法处理、通配符及大小格式。 |
| [test/http_transport.py](../test/http_transport.py) | 4 | `b51a9f17d809` | 核对回环监听、请求目标、截断响应、无正文状态、子进程超时及线程、报告和目录清理。 |
| [test/run.lua](../test/run.lua) | 40 | `7a91b25394b1` | 逐个比对用例、内部回调、断言条件、临时替换的恢复、文件及窗口副作用和汇总退出码。 |
| [tools/build.lua](../tools/build.lua) | 25 | `fc34073c5fab` | 核对锁定输入、缓存失效、子命令与文件错误、编译器包装、暂存审计、安装及 clean 的边界。 |
| [tools/check_code_comments.py](../tools/check_code_comments.py) | 19 | `df1ef77e63dc` | 核对各语法树节点、注释锚点、参数/字段/显式返回项、嵌入脚本、资源文件头、摘要及退出状态。 |
| [tools/deps.lua](../tools/deps.lua) | 0 | `b1602ac98eed` | 无自有函数。核对归档、补丁、证书和打包器的版本、路径、提交及其在构建中的使用位置。 |
| [tools/make_icon.py](../tools/make_icon.py) | 4 | `bfec5be07320` | 核对圆属性和颜色解析、透明图像缩放、BMP 图层及可选预览输出，独立目录内重绘比对。 |
| [tools/package_release.py](../tools/package_release.py) | 1 | `7505e0ff762f` | 核对五个 ZIP 成员、README 版本、执行位、临时目录及成功后替换目标包。 |

### 对照同一份源码

运行 `python tools/check_code_comments.py --inventory build/comment-inventory.json`。清单按文件和行号定位每个声明，含类型、可解析的名称、参数、字段和文件完整摘要。此次清单保存在 `build/yaca-qa-20261210-d8a1/comment-inventory.json`。同目录的 `review-contracts.json` 提供逐项定位、声明说明、返回值标记及直接返回语句摘录。

将文件按正斜杠相对路径升序排列，每项以 UTF-8 写入“路径、一个空格、小写文件 SHA-256、LF”。所得字节串的 SHA-256 为 `eb9fd3dea1e7b24453fbef06d724948155cf201b4bc1975e9fc43918792eeaf7`。文件变更后，可据此确定需要重查的范围。
