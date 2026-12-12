# 架构

## 定位

一个 32 位 `yaca.exe`，Windows XP SP3 到 Windows 11 双击即用；配置与对话放在
exe 旁边的 `__yaca__`。Agent 结构参照 Claude Code、Codex 这类现有 Harness：
每个对话标签使用独立的 Agent 循环。工具注册、权限、上下文和项目说明由相同模块处理。

## 分层

```
┌────────────────────────────── yaca.exe ──────────────────────────────┐
│ Lua 应用（src/）                                                       │
│   app.lua ─ 控制器：设置、工作目录、会话、菜单、对话框                   │
│   ui/      tabs · window · layout · dialogs · reader · appearance · motion │
│   agent/   loop · history · tools · permission · prompt · compact · btw│
│   model.lua + providers/openai · anthropic ─ 流式协议适配               │
│   http.lua（请求、SSE）· sched.lua（协程调度）· config · sessions      │
│   json · ini · util · fsx · i18n                                       │
├──────────────────────────────────────────────────────────────────────┤
│ 原生层（native/，静态模块 yaca.native，由启动器预载）                  │
│   core.c  事件队列、UTF-8/UTF-16、定时器、随机数、代码页转换            │
│   ui.c · mark.c  Win32 窗口、GDI、RichEdit、剪贴板、截图和图标动画       │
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

## 窗口与交互

外层框架持有菜单、标签栏、便携设置、时钟和只检查版本的更新任务。每个标签有独立
的 Win32 子窗口。引导页在提交第一条消息后原地成为对话页。每段对话持有独立的
工作目录、草稿、权限模式、RichEdit、任务队列、随问和 Agent。切换标签只改变
可见性和焦点，隐藏时暂停图标动画，后台回复仍写回原标签。

通用设置、连接、历史、关于和帮助等页面按名称复用，Markdown 文件按路径复用。
每条模型连接独立成页。选择、勾选和拖动立即生效，文本停顿 260 毫秒后校验，
离页和退出前处理剩余编辑。无效值留在原页。审批由发出请求的 Agent 持有，
后台标签先显示等待标记，切回后再弹出
确认框。运行中的请求沿用开始时的连接，空闲时重新从主配置同步。

| 位置 | 职责 |
|---|---|
| `ui/tabs.lua` | 按原生字体测量标题，处理打开、复用、切换、关闭和溢出。释放页及按钮时同步清理所有事件 |
| `ui/layout.lua` | 按独立像素计算对话正文和引导示例布局。窄窗口优先保留编辑框和操作栏 |
| `ui/kit.lua` | 缩放控件边界、分发事件、管理模态窗口和列表行文本。销毁对话框后回收其子控件事件 |
| `ui/window.lua` | 组织导航、工作目录栏、欢迎页、RichEdit、输入区和状态提示。切换时隐藏不用的控件 |
| `ui/dialogs.lua` | 模型设置、连接测试、审批和对话检索。有效设置原子写入后更新共享状态 |
| `ui/navigation.lua`、`native/navigation.c` | 管理标记、最近对话、可折叠工作树和右键菜单。后台按层枚举目录，陈旧结果按节点和任务编号丢弃 |
| `ui/help.lua`、`native/picture.c` | 按手册章节建立索引，按需从内存资源解码一幅截图。GDI+ 动态探测，不可用时保留文字 |
| `backup.lua`、`native/backup.c` | 自选 XML 镜像。按电脑名和数据源目录区分实例，后台核对字节、加锁、校验、替换。配置、工作文件和日志不进入副本 |
| `log.lua`、`ui/storage.lua` | 只追加固定事件名、时间、编号和数值。按天、小时或容量轮转，写锁竞争时采用独立文件 |
| `ui/appearance.lua` | 按本机墙钟解释浅色时段。自动模式每分钟重读时间，固定模式撤销计时器 |
| `ui/motion.lua`、`native/mark.c` | 以经过时间计算卫星、瞳孔、眼睑和嘴的位置。在目标像素尺寸绘制圆形图层，只刷新图标区域 |
| `ui/question.lua`、`agent/btw.lua` | 非模态随问窗口与独立的一次性请求，不持有主任务的审批或取消句柄 |
| `native/ui.c` | 保留系统窗口、菜单、编辑框和列表框。GDI 绘制按钮、图标、列表行、分隔线和输入框轮廓。字体取自系统，在高对比度下使用系统颜色 |

全部对话按更新时间排列，每行显示 XML 大小和路径。打开已加载的地址只切换标签。
删除时先检查对应标签是否还有任务、草稿或随问。成功删除后释放对应标签，关闭其他
页面不改动数据文件。工作目录不可用时，打开前确认替代目录。

复制整条答复时取会话中的 Markdown 文本，转换为 CRLF 后以 Unicode 写入剪贴板。
审批框显示完整请求，主窗口只显示简短的调用和结果。审批默认焦点在拒绝按钮，
关闭或取消同样拒绝。每次确认只针对当前操作。

### 外观和动效

间距、灰阶和输入焦点参考 [Carbon 的布局网格](https://carbondesignsystem.com/elements/2x-grid/overview/)
和[输入控件规范](https://carbondesignsystem.com/components/text-input/style/)。窗口、菜单和
交互保留 Win32 行为，图标沿用 Lua 深蓝、白色和灰色。深色模式下在深蓝色圆的外缘
增加一条对比线。系统开启高对比度时采用系统颜色。仅在运行时加载系统目录中的
`dwmapi.dll` 并查找 `DwmSetWindowAttribute`，不支持时保留系统标题栏。

切换颜色时，RichEdit 按 UTF-16 颜色区间重新着色并恢复选区和滚动位置。区间记录
随截断一起裁剪，控件销毁时释放。不会为了换色重新载入会话或丢弃尚未保存的文字。

欢迎页启动时按缓动曲线完成一圈公转。进入对话后，同一个控件移到标题旁。
等待时视线移动，文字到达时改变嘴的开合幅度，文字停顿后恢复等待或空闲表情。
两张脸错开眨眼。一个图标最多等待一个计时器。空闲时跳过静止的多秒间隔，系统禁止
动画、启用高对比度或用户关闭动画时显示静态姿态。

### 随问与主任务

主输入框用 `commands.lua` 识别独立命令和补全，默认使用 `.ask` 随问，
另兼容 `/btw`。命令符由用户配置。普通文字再按发送优先级交给对应的对话。
随问最多引用 12 段近期文字，字节上限取 12000 与所设上下文长度的较小值。成功的
工具结果至多摘取 1200 字节，排除工具参数、失败结果和推理增量。不调用主任务的
提示词构建、压缩、授权和会话存储流程。每次只发送一个请求，拒绝服务端返回的工具
调用。取消时先断开视图与请求的关联，再取消对应 HTTP 工作线程。

HTTP 工作线程分别持有非阻塞套接字。Mbed TLS 和 PSA 仍以临界区串行调用，握手和
读写遇到 WANT_READ 或 WANT_WRITE 时在临界区外等待，避免等待中的请求阻塞另一条流。
主任务审批时随问窗口随所有者暂时禁用。切换标签时隐藏随问，关闭对话时取消并销毁。
两种请求的取消和用量互不影响，实际同时推理的能力取决于模型服务。

### 权限

权限依据五项能力矩阵判定。Std、Readonly、Yolo 是预设，User 的规则与提示词来自
主 INI。切换模式后，执行器对每个新操作检查当前规则，下一次请求重建提示词和
工具清单。命令、两种 PowerShell、Lua 和 SSH 共用 Shell 权限。管理员组状态
取自有效令牌。仅管理员窗口显示无文字的盾牌。工具菜单经确认后用 `runas`
请求 Windows 提权，已提升的进程禁用此项。完整的判定顺序、路径和代码执行范围见
[功能与权限清单](CAPABILITIES.md)。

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
   同一轮连续第三次及以后请求相同工具和参数时，需要单次确认。拒绝规则优先。
   工作区外路径和链接叠加 OutsideWorkspace 规则。
4. 每完成一个操作就替换对应结果并保存。模型收到完整的一批结果后再决定下一步。
   无工具调用、出错、达到 `MaxSteps` 或用户停止时返回空闲。

引导在下一次模型决策前加入，保留当前回复和工具结果。插入会中止可取消的请求或工具，
同批余下调用标为跳过。排队在本轮结束后依次开始后续任务。实际提交时将来源写入
`Message.delivery`，停止时尚未提交的文字回到草稿。输入优先级、四个模式按钮的顺序、
模型连接优先级分别保存。切换连接时不跨服务自动重发。手动压缩或模态审批期间不接收输入。

最后一条记录为用户消息或工具结果时，可以从菜单继续。重开会话时按 ID 核对相邻结果，
缺项标为中断、执行结果未知，重复或无法配对的记录报错。继续任务直接请求模型，
不会重新调度历史调用。

停止会取消正在进行的 HTTP 请求，并拒绝待回答的确认。运行中的命令按作业对象
终止进程树；旧系统不允许分配子作业时终止直接子进程。递归搜索跳过重解析点。
显式操作工作目录下的链接路径要额外检查工作区外权限。

消息分为 `user`、`assistant` 与 `tool`。协议适配器处理接口要求的 JSON 和 SSE。
`agent/parameters.lua` 将工具参数映射为有类型的 XML 字段。对话文件中没有接口报文封装。

实现参考了 [Codex 的工具结果配对](https://github.com/openai/codex/blob/main/codex-rs/core/src/context_manager/normalize.rs)、
[Claude Code 的可中断回合](https://code.claude.com/docs/en/how-claude-code-works)、
[OpenCode 的重复调用检查](https://github.com/anomalyco/opencode/blob/dev/packages/opencode/src/session/processor.ts)
和 [Pi 的继续任务、补充指示与参数校验](https://github.com/badlogic/pi-mono/blob/main/packages/agent/src/agent-loop.ts)。
yaca 的调度由 Win32 事件和 Lua 协程完成。

## 便携数据与恢复

程序以自身目录下的 `__yaca__` 为数据根。INI 补全保留原有注释、顺序和未识别字段。
不兼容的条目须经确认才会移入 `Archive` 的独立目录。取消时不删除也不改写原文件。
目录链接、权限不足和 I/O 失败不触发自动重建。

沿用 `legacy-tui` 的 `CONTEXT/C/...` 和 `CONTEXT/UNC/server/share/...` 镜像。
工作目录由父目录决定，编号取逻辑路径 SHA-256 的前 16 位大写十六进制。
列表用目录条目大小及完整 FILETIME 缓存头部，单文件最多读取 8192 字节。
打开时 Expat 按 64 KiB 流式读取，同步计算版本摘要。拒绝 DTD 和处理指令。
单文件上限为 32 MiB。写入时加临时独占锁，比较摘要，再同目录原子替换。
`Facts` 保存原始消息和工具结果，`ModelView` 保存摘要和指向保留消息的引用。
历史版本 0.1.0 仅提取主对话文字和工具证据，继续时另存，旧授权和连接不生效。

## 原生阅读和网络

MD4C 解析 Markdown。主对话及随问使用成对的深浅语义色，独立阅读器使用单色。
Expat 的随机源使用 XP CryptoAPI。libssh2 复用 Mbed TLS，在握手后验证主机公钥
SHA-256，再做口令或 RSA PEM 认证。远程命令绑定已配置别名，命令参数中没有密钥。
更新检查只请求固定 GitHub 端点，独立于模型请求，后台结果只写主 INI。用户手动打开
GitHub 后自行下载。程序不下载或覆盖自身，不写入安装目录之外的更新文件。

## 单文件打包

- `liblua.a` 保留 Lua 原版 `linit.c`。原生模块、Mbed TLS、Expat、MD4C、libssh2 和 CA 证书归档为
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
| `README.rst`、`README-zh.rst`、`THIRD_PARTY_NOTICES.rst` | 用户文档（reStructuredText），可另行生成便携阅读副本 |
