# 当前状态

更新日期：2026-12-13。版本 `1.0.0`（正式版未发布）。

## 2026-12-13 夜间联调

本次目标的分阶段证据见[夜间回归](OVERNIGHT-20261213.md)。首个节点 `067226cb`
完成长文本、滚动及固定操作栏的独立程序复测。检查器覆盖 124 文件、1708 声明，
0 违规。后续交互和 Agent 验收进行中，独立人工复核待完成。

第二个节点为 `6c1122b8`。80 项单元测试及 14 组窗口用例在 Windows 11 和
Server 2008 SP2 通过，130 个文件、1762 个声明的注释检查 0 违规。
首次长时间重复切页出现关闭超时，追加 32 轮未复现，继续观察。

## 2026-12-13 开发预览 d6d2e994

见 [本轮清单及复测](ITERATION-20261213.md) 与 [语义复核](REVIEW-1.0.0.md)。
PE32 GUI 5.0，12,224,000 字节，SHA-256 为
`d6d2e9949ca37aa6300db7e67aa781605137bc455646834941529ab0765d40a6`。
Windows 11 192 DPI 和 Server 2008 SP2 96 DPI。早期候选 `eb2e0e49` 在
2008 断开的桌面上漏掉全部标签。已修正，最终以清单中的复测结果为准。
两端均通过 79 项单元检查和 15 组程序回归。
`v1.0.0-preview.20261213` 已发布，指向 `844a0d3`。下载附件通过摘要及启动核对。
实测 DeepSeek 连续五轮、随问、五次工具调用组成的中文任务和独立审批。
补入实测后注释检查 120 个文件，1671 项声明，0 处违规。独立人工复核待完成。

## 2026-12-12 连接和导航复测

保存后重新编辑、返回列表、密码保护、远程连接和标签窗口操作已在独立宿主通过。
后续发行验证见上方 12 月 13 日记录。

## 2026-12-12 晚间候选 73e03c35

未发布，仍为 1.0.0。产物为 `build/release/v1.0.0/yaca.exe`，
11,689,984 字节，SHA-256 为
`73e03c35106c06032544209b92f410a5d05b6c0f580ae5239b89f591e543418b`。
LuaInstaller 1.9.0、Lua 5.5.1、PE32 GUI 5.0、无运行时解包。系统导入审计通过。
按需导出的静态库与构建库逐字节一致。对照包 `e53396aa` 为 11,652,608 字节，
加入 ZIP 与相应导引的增量为 37,376 字节。重构前的阶段包保留在
`build/candidates/1.0.0-cd763ee7/yaca.exe`。

本机独立试用目录为 `build/candidates/1.0.0-73e03c35`。2008 上为
`C:\Users\Administrator\yaca-1.0.0-73e03c35`，两个目录均使用全新便携数据。
测试目录为本机 `build/tabs/check-711660` 和远端 `yaca-qa-73e03c35`。
不覆盖旧测试目录，不沿用旧密钥。新配置使用格式 2。

| 检查 | Windows 11 192 DPI | Server 2008 SP2 96 DPI |
|---|---|---|
| 单元测试 | 79 通过 | 79 通过 |
| core、ui、net | 通过，lua.org 返回 200 | 通过，lua.org 返回 200 |
| 手册 | 12 章 × 2，40 幅插图解码通过 | 同左，已登录会话报告 `visual-night73e03.txt` |
| 密钥 | Windows 保护和密码 | SSH 服务会话使用密码，交互账号两种方式均通过 |
| 解释器 | pwsh 7.7.0、PowerShell 5.1 | 未安装 pwsh，PowerShell 1.0 |
| 嵌套命令停止提示 | 47 ms | 219 ms |
| 192 次拖动 | 中位 1.46 ms，P95 2.61 ms | 中位 0.15 ms，P95 0.18 ms |
| 32 次页切换 | GDI 117 → 117 | GDI 100 → 100 |
| 连续 48 次缩放中位耗时，新对话 / 设置 / 对话 | 547 / 594 / 531 ms | 47 / 31 / 47 ms |
| 12,188,778 字节 XML 写入 / 读取 | 406 / 94 ms | 1700 / 234 ms |

独立程序回归在两端均通过。覆盖窗口、标签、应用控制、密码、ZIP、Lua、
编辑器、Git、拖动、滚动跟随、审批、任务停止、多会话和传输。
测试先确认自动保存已完成，再核对远程连接及滑块值。早期按固定延迟读取的用例
在慢机器上有两次误判，已在同一程序及最终程序上复验。模型流量仅使用回环模拟服务。
性能样本为测试桌面上的消息处理及绘制耗时，不转换为屏幕刷新率。

双语 README 和第三方声明通过 docutils、78 列、CRLF 和本地链接检查。
注释结构检查覆盖 114 个文件、1602 项声明，零违规。变更语义核对见
[REVIEW-1.0.0.md](REVIEW-1.0.0.md)。尚无独立人工逐项签核。

远程桌面断开时，2008 的窗口捕获仅有标题图标，不能代替目视检查。
XP SP3 和 Windows 7 SP1 仅做逻辑检查，Windows 2000 只列为设计目标。
真机跨显示器 DPI、真实模型计费请求、SSH 与 RDP 实际登录和发布资格仍未验收。

## 2026-12-12 17:57 暂停交接

当前程序源码 `967aca2`，未发布。候选文件 `build/release/v1.0.0/yaca.exe`，
6,273,024 字节，SHA-256 为
`1d55a82f698fd933202d89abafe7140e0663eb609f85bb48b0bf8c25c83037c7`。
原桌面测试版仍为 `36601888`，未覆盖使用中的配置和程序。

- 这一轮合并连续尺寸事件、减少重复绘制、复用行星轨道和主体。流式显示按 40 ms
  合并，加入计时、跟随与返回底部。新对话、工作树祖先、当前项、检查更新动效、
  更多菜单、审批预览与模型思考等级已接入。上手导引逐章转换成 Markdown，
  RichEdit 内嵌静态位图。保持独立阅读器不请求外部图片。
- LuaInstaller 1.9.0 构建副本使用 zlib 无损压缩重链接材料，正常启动不解包。
  在 D 盘验证目录导出失败，用户临时目录导出成功，解出的 module-1.a 与
  libyaca.a 哈希相同。36 幅原 PNG 共 577171 字节，此轮未重新编码图片。
- Windows 11 和 Server 2008 SP2 各通过 68 项单测、核心和界面自检、36 张配图解码、
  密钥、窗口、并行标签、随问和模拟传输回归。2008 内置 HTTPS 返回 200。
  本机报告在 `build/tabs/check-09f98a`，2008 为 `yaca-ui-1212-1d55a82f/visual-ui415.txt`。
  本机旧测试目录累计文件导致列表截断，改为每次运行独立目录，复验通过。
  注释覆盖 92 文件、1332 声明，无结构遗漏。三份 RST 渲染无警告。
- 2008 旧版现场任务经只读核对，命令时限 600 秒，17:45:45 启动，17:52:19
  记录为用户停止，后续请求完成。旧日志缺少点击时刻。在临时测试进程运行
  `build/host/lua.exe test/stop.lua build/out/yaca.exe`，等待子 PowerShell
  写出启动标记后点击停止，至提示本机 188 ms、2008 为 78 ms，均验证了落盘结果。

### 重启后继续

1. 优先对照 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)
   的提示词、流式工具循环、停止及跨轮推理字段。保留 Yaca 的便携和旧系统语义。
2. 实现并验证模型自主判断。Std 读取允许，写入、命令和 Lua、工作区外自主判断，
   删除逐次确认。User 逐项可选。弹窗显示判断中和 15 秒倒计时。失败或超时转
   逐次确认。拒绝、取消和过期响应不得放行。当前版本仍逐次确认。
3. 继续核对真实长命令停止与管道阻塞，记录点击到进程退出的时间。实测滚动脱离、
   紧凑窗口和高 DPI，完善工作目录改名、消失后的重新定位。统一设置页和原生控件，
   减少重排，补做截图压缩、重链接导出路径兼容性及真实模型等级验证。

## 先前窗口版（2026-12-12，密钥保护与独立工作树）

程序源码提交 `e024a21`。候选目录 `build/release/v1.0.0/` 只有 `yaca.exe`，
13,155,840 字节。构建输出、发行候选文件、本机自检副本和两端桌面副本的 SHA-256 一致。

`3660188808c44162ccf02352151cc891d10c7d06a6a4c360b7aebc4bb561b104`

| 验证对象 | 结果 |
|---|---|
| 构建 | LuaInstaller 1.9.0，内置 Lua 5.5.1。PE32 i686，操作系统与 GUI 子系统版本 5.0，10 个系统 DLL、383 个具名导入。静态链接，运行时不解包 |
| 两端回归 | Windows 11 x64 和 Windows Server 2008 SP2 x64 各通过 66 项单元测试、核心自检、22 张界面截图和 36 幅内置图解码。192 DPI 与 96 DPI 下均通过。分别核对启动恢复、工作树、七类设置、草稿、多标签、后台审批、随问、两种协议及 HTTP 测试 |
| 密钥 | 两端交互登录均通过 Windows 保护和密码加密的保存、重启与模拟发送。2008 的 SSH 登录环境无法完成 DPAPI 往返，自动选择密码加密。实测拒绝明文、密码提示检查、取消、错误重试和一次发送。密文或服务来源被改动时解锁失败。核对合成密钥未留在加密配置或日志中 |
| 工作树 | 登记后添加子目录，空父目录仍可见。删除父目录保留子目录对话，删除子目录保留父目录登记。目录中新增未确认对话时中止移除。项目原文件未改动 |
| 环境 | 2008 通过内置 HTTPS 访问 Lua 官网返回 200，Windows PowerShell 1.0 可用。Windows 11 实测 Windows PowerShell 5.1 和 pwsh 7.7，SSH 回环测试验证指纹、口令、临时密钥、输出及退出码。2008 提权菜单禁用，非交互会话无托盘时回退至任务栏。Windows 11 还原托盘窗口成功 |
| XML | 12,188,761 字节。Windows 11 保存 875 ms、读取 172 ms，2008 保存 1857 ms、读取 218 ms。单次计时，不含窗口排版 |
| 文档 | 双语手册各 12 章和 18 幅 Server 2008 插图。三份 RST 经 docutils 渲染无警告，行宽通过。核对离线副本互链、图片及 CRLF。GitHub 按上述提交返回两份各 19 张图片（含 Logo）和 13 个表格的 HTML，未发现渲染错误 |
| 源码 | 仓库中无 Python 源文件。新旧检查器切换时逐项比对 1196 个保留声明的位置与种类。当前 Lua 和 C 检查器覆盖 91 份文件、1308 个声明，0 项遗漏。语义复核见 [REVIEW-1.0.0.md](REVIEW-1.0.0.md) |

本机自检目录 `build/tabs/check-ad59e7`。2008 专用验证目录
`yaca-final-1212-36601888`，交互桌面验证报告 `visual-ui413.txt`。
两端均已从桌面独立目录 `yaca-1.0.0-36601888` 启动，无旧配置或密钥迁入。
未使用真实模型密钥或执行付费推理。Windows 2000 为兼容设计目标，未做实机验证。
XP SP3 和 Windows 7 SP1 只做逻辑核对。未发布正式版。

## 先前窗口版（2026-12-12）

程序源码提交 `bcf1170`。候选目录 `build/release/v1.0.0/` 中只有 `yaca.exe`，
8,818,176 字节。构建输出、候选文件及两个桌面副本逐一核对过 SHA-256。

`9e014c7eabd58cd152974b7795c32e3849e29eb8d51c72601be90078cb93ab3e`

| 验证对象 | 本次结果 |
|---|---|
| 构建 | 普通构建和 dist 均已运行。Lua 宿主完成版本、架构和打包检查。PE32 i686，GUI 5.1，10 个系统 DLL、380 个具名导入。直接运行，不解包。程序内报告 Lua 5.5.1。清单、版本、11 组图标、两份手册、32 幅插图、许可和声明均已核对 |
| Windows 11 x64 与 Server 2008 SP2 x64 | 每端通过 62 项 Lua 测试、核心和窗口自检、6 项 HTTP 及 6 项双协议请求测试。启动恢复、标签并发、窗口互动、随问均通过。窗口自检分别使用 192 和 96 DPI，逐幅解码了两种语言的 32 张内置 PNG |
| 权限和托盘 | Windows 11 非管理员状态不占用盾牌位置，在提权确认框取消后原进程继续运行。2008 管理员状态仅有盾牌，提权菜单禁用。两端交互桌面实测最小化到托盘、还原、草稿保持及正常退出。2008 的 SSH 会话没有通知区域，退回任务栏 |
| 目录与模型 | 测试目录不存在后转回有效目录，验证可切换页面。测试未配置模型时取消与确认、草稿保留、预设隔离、同名连接调整顺序、两套模拟协议和无工具随问。真实模型账号未用于联网计费测试 |
| 备份和日志 | 在临时目录测试关闭、缺少、同步、过期、源消失及保留副本，检查副本不带配置。验证默认日轮转、按小时、容量边界、只追加及停用。未修改原有用户安装或令其启用备份 |
| 脚本和传输 | 2008 自带 Windows PowerShell 1.0，可通过内置 HTTPS 访问 Lua 官网并收到 200。Windows 11 验证 Windows PowerShell 5.1、pwsh 7.7 和临时 SSH 服务的主机指纹、工具过滤、认证与退出码 |
| XML | 12,188,761 字节实测，2008 保存 1732 ms、读取 234 ms，Windows 11 保存 1000 ms、读取 203 ms。重复目录查询为 0 ms，表示低于计时分辨率。单次测量不含排版 |
| 手册 | 双语各 12 章、43 个编号标题、16 幅 Server 2008 配图。截图来源包 SHA-256 为 `c90983284e43d5d9c51e8f6b58b6699bbe3bc28b4a36082b72fab8cd8839d25c`。三份 RST 经 docutils 校验无警告，行宽通过。另检查本地 HTML 图片和互链、CRLF 文本及可选阅读副本 |
| 注释 | 清单 `build/tabs/coverage.txt` 覆盖 85 份自有文件、1169 个声明，0 项遗漏。改动的语义复核见 [REVIEW-1.0.0.md](REVIEW-1.0.0.md) |

XP SP3 和 Windows 7 SP1 只做导入及逻辑审查。没有执行实际 UAC 提升，也没有
上传正式发行附件。以下历史记录中的文件摘要仅对应各自的构建。

## 原标签页候选版（2026-12-12）

唯一程序附件 `build/release/v1.0.0/yaca.exe`，6,161,920 字节。
SHA-256 为 `d38b53973aa1e94e735e6e471ca5b2cccd2d2f8bf3634647c2234772e0fd708e`。
常规构建和 dist 均通过 PE 审计。最终构建输出、候选目录和 2008 交互桌面使用的文件
摘要一致。程序直接运行，只在程序旁的 `__yaca__` 保存配置和对话。未发布正式版。

| 检查 | 结果 |
|---|---|
| Windows 11 x64 和 Windows Server 2008 SP2 x64 | 两端各 55 项单元测试，核心自检、6 项 HTTP、6 项双协议回环、随问、窗口、启动和多任务标签测试均通过。主窗口、引导、关于、连接、SSH、更新、工具审批等 16 张自检图正常生成 |
| 标签与多任务 | 独立草稿、两项并发任务、后台写入等待确认、拒绝后没有创建目标文件、切回权限页时刷新规则、两个 XML 的消息与答复配对、十个标签溢出滚动和逐个关闭均已实测。窗口缩小后历史与 Markdown 使用完整页面。关闭未保存设置时验证取消能保留编辑 |
| 程序与兼容性 | PE32 i686、GUI 5.1、10 个系统 DLL、354 个具名导入。清单、版本、六组图标、许可证和第三方声明按字节核对。XP SP3 和 Windows 7 SP1 仅做逻辑验证。本轮新增 GetScrollPos、MapWindowPoints、SetScrollInfo、SetScrollPos 均在 [XP USER32 导出表](https://xpdll.nirsoft.net/user32_dll.html) |
| 更新与网络 | 2008 通过内置 HTTPS 访问 Lua 官网返回 200，GitHub 最新正式版接口返回 404。检查只报告版本，不自动下载或安装。SSH 临时回环服务在 Windows 11 上验证指纹、认证和退出码。Server 2008 运行 Windows PowerShell 1.0，Windows 11 运行 Windows PowerShell 5.1 与 pwsh 7.7 |
| 手册 | 每种语言 38 个编号标题、13 张实机示例图。截图归档 SHA-256 为 `d27ebfdefa69f58d9f2c55e74255c9b1892a589024a3652a36dea5f99fb85ff8`。三份 RST 经 docutils 渲染无警告，无超宽行。另核对了离线 HTML 配图和互链及文本换行 |
| 注释 | 72 份自有文件、975 个声明、0 项遗漏。清单在 `build/tabs/coverage.txt`，变更的语义复核见 [REVIEW-1.0.0.md](REVIEW-1.0.0.md) |

两种语言的界面示例由本地回环服务生成。未在本轮执行真实模型计费调用或同意系统提权。
底层标题栏、系统菜单和部分滚动条采用系统外观。首次 SSH 桌面测试发现非模态表单
不再禁用主窗口，测试改为等待表单完成保存并关闭后再读取配置。最终版本在两端通过。

## 标签页改造前的单文件候选版（2026-12-12）

程序仍未发布。唯一候选附件为 `build/release/v1.0.0/yaca.exe`，实际大小
5,897,216 字节。构建输出、候选目录和 Server 2008 交互桌面的程序已分别校验。
SHA-256 为 `966a358c6c4a5ac15aa2d657d6d8f0514d712e2cb6e9a3a51e547d3291d150e3`。
发行正文草稿在 `build/release/v1.0.0.md`，规范见 [RELEASE.md](RELEASE.md)。
本节以下的历史摘要只对应当时的程序，旧版 ZIP 不再作为交付物。

| 项目 | 本次实测 |
|---|---|
| 构建 | 普通构建及 dist 通过。Lua 5.5.1、luainstaller 1.8.5、Mbed TLS 3.6.7、Expat 2.11.0、MD4C 0.6.0、libssh2 1.11.1。PE32 i686，GUI 5.1，10 个系统 DLL，350 个具名导入。版本、清单、6 个图标、许可证和第三方声明与源文件一致 |
| Windows 11 x64 和 Server 2008 SP2 x64 | 各通过 54 项单测、核心自检、6 项 HTTP、6 项 OpenAI / Anthropic 回环用例、两种协议的并行随问、窗口和启动恢复测试。界面自检分别使用 192 和 96 DPI，各捕获 13 个窗口或状态 |
| 文件与恢复 | 校验旧版最小 XML、驱动器盘符大小写、UNC、长目录、并发写入、旧文件归档和取消、配置注释与默认值、损坏的 XML 和字节载体。未对现有用户数据做迁移 |
| 权限与任务 | 覆盖四模式、五项能力、实时切换后阻止未开始的写入、下一轮收紧工具与提示词、单次批准、插入、引导、排队及其 XML 标识。验证模式排序、拖动输入优先级、反转设置、模型列表新增与上移 |
| 账号 | Windows 11 验证取消提升后保留窗口，2008 验证已有管理员权限时按钮禁用。重新打开工作目录与 XML 已测。未实际接受 UAC 切换身份 |
| 命令和 SSH | Windows 11 实际运行 PowerShell 5.1 和 pwsh 7.7，2008 实际运行 Windows PowerShell 1.0，未发现 pwsh。两端验证密码未写入 INI。Windows 11 以 32 位测试宿主连接临时回环 SSH 服务，核对错误指纹先于认证拒绝、密码和 RSA PEM 两种方式、命令、输出及退出码。未对真实业务主机执行 SSH 任务 |
| HTTPS 与更新 | Server 2008 使用内置证书访问 Lua 官网返回 200。GitHub 最新正式版接口返回 404，未查到公开正式版。升级、无效附件、预发行、每日检查及无模型密钥的请求使用模拟返回验证 |
| 大会话 | 400 条消息，12,188,742 字节。2008 保存 1685 ms，读取并校验 234 ms。Windows 11 保存 484 ms，读取 125 ms。两端重复列目录低于计时分辨率。单次本地测量不包括排版，单个 XML 上限 32 MiB |
| 手册 | 双语各 12 章、37 个编号标题、12 张插图。在隔离交互桌面复拍模型列表和 User 规则。第二条连接仅用于演示排序，答复由本机回环服务产生。本轮截图归档 SHA-256 为 `7418df9b601870b99c065584887563c94d94a556b4bbeffe091f87ca525f4a6b`。三份 RST 的 docutils 警告及超宽行均为 0，离线 HTML、图片、互链和 CRLF 文本均经检查 |
| 注释 | 70 份自有文件、920 个声明、0 项遗漏。清单在 `build/manual/coverage-final.txt`。本次变更的语义复核见 [REVIEW-1.0.0.md](REVIEW-1.0.0.md) |

XP SP3 和 Windows 7 SP1 只做逻辑验证。相对上一版共有 19 个新增导入，
核对了 XP 的 [COMDLG32](https://xpdll.nirsoft.net/comdlg32_dll.html)、
[GDI32](https://xpdll.nirsoft.net/gdi32_dll.html)、
[KERNEL32](https://xpdll.nirsoft.net/kernel32_dll.html)、
[msvcrt](https://xpdll.nirsoft.net/msvcrt_dll.html)、
[SHELL32](https://xpdll.nirsoft.net/shell32_dll.html)、
[USER32](https://xpdll.nirsoft.net/user32_dll.html) 和
[WS2_32](https://xpdll.nirsoft.net/ws2_32_dll.html) 导出表。系统盾牌按需加载。
菜单、外边框和滚动条仍可能保留 Windows 颜色。当前版本没有进行真实付费模型验证。

打包过程中 luainstaller 1.8.5 有一次完成 ABI 探针后清理失败。已向
LuaInstaller 对话同步该错误，保持依赖锁不变，重试后通过。未创建标签或在线发行版。

## 早期窗口与现场功能验收（2026-12-12）

功能、权限矩阵与尚未提供的能力见[功能与权限清单](CAPABILITIES.md)。
以下为本轮窗口外观、双圆动效、随问、权限分离和网络并发改动后的最终产物。
常规打包器仍为锁定的 luainstaller 1.8.5。

| 文件 | SHA-256 |
|---|---|
| `build/out/yaca-1.0.0-win32.zip` | `bdbb970298f825bc575657428320e299ff4c0fc4b8ff97d91cf7175e581d2910` |
| 包内及 `build/out/yaca.exe` | `51c40e91cbbbf4d5264b61f9dd7604d75dcb3176685ff2ac00c4eb18bbd039af` |

| 项目 | 结果 |
|---|---|
| 构建和打包 | 普通构建和 dist 均通过 PE 审计。ZIP 五个文件的 CRC、CRLF、互链和内容一致。应用版本、清单、六个 BMP 图标与输入一致 |
| Windows 11 x64 与 Windows Server 2008 SP2 x64 | 两端 ZIP 和 exe 摘要相同。各通过 45 项单测、12 项核心工具、6 项 HTTP、6 项双协议回环和窗口操作测试。旧系统 HTTPS 访问返回 200 |
| 随问 | 两端均以 OpenAI 和 Anthropic 回环服务保持主回复未结束，独立发起并取消随问、拒绝随问工具调用、完成后续随问。主回复正常结束，会话仍只有原问题与主回复 |
| 权限 | 两端真实窗口均通过。仅给予命令会话授权后，Lua 仍弹出独立确认。权限窗口显示一项会话授权和两项逐次确认，撤销后再次请求相同命令，重新弹出确认框。旧机与本机的管理员组状态分别为启用和未启用 |
| 窗口和动效 | Windows 11（192 DPI）核对中英文及浅深色；Server 2008（96 DPI）在交互桌面生成两套各九张窗口截图。两端通过窄窗口、设置保存及跨午夜时段校验。Windows 11 实际启动采样 20 帧中有 19 帧不同，流式回复采样 27 帧均不同 |
| 定时换色 | Windows 11 专用配置在 09:56 从浅色切换为深色。进程未重启，切换前后的 RichEdit 对话文字一致。单测对默认时段和跨午夜时段各检查全天 1440 个分钟值 |
| 文档与注释 | 三份 rst 经 docutils HTML4 渲染，0 警告，行宽检查通过。两份手册均为 11 章、10 个二级小节、9 个简单表格。注释覆盖 53 个文件、711 个声明，0 缺项。[语义复核范围](REVIEW-1.0.0.md) |

XP SP3 和 Windows 7 SP1 只做逻辑验证。最终程序为 PE32、GUI 5.1、msvcrt 和
9 个系统 DLL，共 331 个具名导入。与下方 324 项的窗口包相比，删除 5 项、新增
12 项。逐项复核了 XP 的 [ADVAPI32](https://xpdll.nirsoft.net/advapi32_dll.html)、
[GDI32](https://xpdll.nirsoft.net/gdi32_dll.html)、
[KERNEL32](https://xpdll.nirsoft.net/kernel32_dll.html) 和
[USER32](https://xpdll.nirsoft.net/user32_dll.html) 导出表，同时核对既有的
`CheckTokenMembership`。标题栏深色属性按运行时能力请求，缺少 DWM 时保留系统外框。
未安装字体或额外运行库。原生菜单、滚动条及部分标题栏仍由 Windows 决定颜色。

证据在 `build/carbon/`，包括 `final-local.txt`、`final-remote.txt`、
`motion-and-clock.txt`、`grants.txt`、`grants-server.txt`、`inventory.json`
及 `resources-and-package.txt`。实机目录为测试账号下的
`yaca-qa-20261212-51c4`，两次交互桌面任务均已删除。本轮验证使用回环模型服务，
未重新连接真实模型。并发流程使用 HTTP 回环，另以独立 HTTPS 请求核对 TLS。

## 上一轮窗口验收（2026-12-12）

以 `fb64755` 为基准，重构主窗口、模型设置、操作确认、对话检索与内置使用指南。
中英文手册按同一顺序说明安装、首次连接、任务、权限和恢复对话。
常规构建使用锁定的 luainstaller 1.8.5。以下结果只适用于表中产物。

| 文件 | SHA-256 |
|---|---|
| `build/out/yaca-1.0.0-win32.zip` | `a95874dcd103d713156b6bd129fa805bacd8d278d68563a6a399787df2ff4407` |
| 包内及 `build/out/yaca.exe` | `c157d87fc5a0947a696edb75a7b6e5b2deea5a8ab1d61625bd53045426900437` |

| 项目 | 结果 |
|---|---|
| 构建、打包 | 普通构建与 `dist` 均通过。ZIP 根目录五个文件、CRC、三份文档互链和 CRLF 核对通过。清单、版本、六个图标与源文件一致 |
| Windows 11 x64 与 Server 2008 SP2 x64 | ZIP 和 exe 两端摘要相同。分别通过 40 项单测、12 项核心工具检查、6 项 HTTP 传输和 6 项双协议回环测试。Server 2008 内置 HTTPS 返回 200 |
| 正常窗口 | 两端验证首次启动、任务示例、草稿切换、配置校验及密钥显隐、只读开关、历史筛选、删除当前对话后退出、窄窗口和使用指南。回环服务驱动中途补充、菜单继续和重复拒绝，均为 5 次请求、12 条会话消息 |
| 显示 | 核对 Windows 11 的中英文窗口及 Server 2008 交互桌面的中文窗口，分别为 192 和 96 DPI。欢迎页、对话、设置、审批、历史、指南六张 BMP 均生成。修正了高 DPI 分隔线位置与旧字体的审批标题分隔符 |
| 侧栏与复制 | 在 Server 2008 的独立 SSH 会话中选择侧栏历史，核对剪贴板中的 Markdown 原文、中文和 CRLF。测试只使用空的 Session 0 剪贴板 |
| 文档与注释 | 三份 rst 在 docutils 0.23.1 的 HTML4 模式下零警告，行宽不超过 78 列。两份 README 各 11 章，含 8 个二级小节和 8 个简单表格。注释检查覆盖 47 个文件、636 个声明，0 缺项。[语义复核记录](REVIEW-1.0.0.md)列出改动文件及核对范围 |

XP SP3 和 Windows 7 SP1 只做逻辑验证。PE32、GUI 5.1、i686、msvcrt 和 9 个系统
DLL 保持不变。与上轮常规包相比，保留 287 个导入，新增 37 个，共 324 个。
已逐名核对 XP 的 [GDI32](https://xpdll.nirsoft.net/gdi32_dll.html)（15）、
[USER32](https://xpdll.nirsoft.net/user32_dll.html)（16）、
[KERNEL32](https://xpdll.nirsoft.net/kernel32_dll.html)（5）和
[msvcrt](https://xpdll.nirsoft.net/msvcrt_dll.html)（1）导出表。未增加运行库或
运行时解包步骤。系统版本、字体、RichEdit 和作业对象的旧系统回退仍保留。

本地证据目录为 `build/ui-20261212/`。最终报告见 `final-local.txt`、
`final-remote.txt`、`final-resources.txt`、`xp-new-imports.json` 和
`verified.json`。截图在 `final-ui/`、`en/ui/` 和 `final-server/ui-stable/`。
实机目录为测试账号主目录下的 `yaca-ui-20261212-c157`。交互桌面自检任务已删除。
本次使用模拟模型服务，未以真实模型、XP 或 Windows 7 实机重新验收。

## Agent 回合与单文件打包（2026-12-12，窗口重构前）

本次常规构建锁定 luainstaller 1.8.5。1.9 联调构建使用独立目录中解出的
[`cb1d6898709eb22d0ede8710dc9dbfd79575a084`](https://github.com/Water-Run/luainstaller/commit/cb1d6898709eb22d0ede8710dc9dbfd79575a084)，
通过 `lua55 tools/build.lua preview <源码目录>` 生成，不进入发行 ZIP。
两套程序都是免解包的 32 位 Windows GUI 程序。下方 12 月 10 日的记录针对当时的文件。

| 本轮产物 | SHA-256 |
|---|---|
| `build/out/yaca-1.0.0-win32.zip` | `bd4e6d8f8f5bfa0f852da89bf0f7321ba3fdd1cfed47f4981e0b6192bb528746` |
| 包内及 `build/out/yaca.exe` | `72fcd724cea75083052c0ef3da64056f8609a790d3179989af8af32a4607fe71` |
| `build/preview/yaca.exe` | `3991a52687e8711e953cbedc4ddddbe7ebea78f253e0aede0f4ab673e3567073` |

| 验证项目 | 结果 |
|---|---|
| 构建、打包 | 常规、dist、路径含空格的 preview 均通过。ZIP 五个成员、CRC、文档互链及 CRLF 核对通过。两个 exe 内的版本、清单和六个 BMP 图标均与项目输入一致 |
| Windows 11 x64 和 Windows Server 2008 SP2 x64 | 两端三份产物摘要一致，各通过 36 项单元测试。两个 exe 在两端都通过 12 项核心检查、6 项 HTTP 传输及 6 项 Agent 回环测试。Server 2008 内置 HTTPS 均返回 200 |
| 协议与重试 | OpenAI 和 Anthropic 各核对工具参数分片、一次写入确认、读回和按 ID 回传。503 后重发的请求体内容相同，没有重复执行工具。401 及流中断只发送一次请求，没有写入 |
| 正常窗口 | 两端以回环服务驱动两个程序，流式输出中补充指示，随后达到单步上限，用菜单继续并拒绝第三次重复操作。各 5 个请求，12 条会话记录 |
| 界面及便携性 | 核对 Windows 11 的 192 DPI 和 Server 2008 交互桌面的 96 DPI 主窗口、设置及确认框。同一系统两套程序的三张 BMP 逐字节一致。Windows 11 在无可用 TEMP、TMP 且目录及报告名含非 BMP 字符时均通过核心自检 |
| 文档与注释 | 三份 rst 经 docutils 0.23.1 转 HTML4，零警告，行宽符合要求。注释结构检查覆盖 45 个文件、599 个声明，0 缺项 |

XP SP3 与 Windows 7 SP1 仅做逻辑验证。两个程序均为 PE32、GUI 5.1，使用
i686 和 msvcrt，共 9 个系统 DLL。保留上次核对的 275 个导入。常规版共 287 项，
新增 [GDI32](https://xpdll.nirsoft.net/gdi32_dll.html) 中原先动态解析的 10 个函数、
[COMCTL32 的 InitCommonControlsEx](https://xpdll.nirsoft.net/comctl32_dll.html)
和 [msvcrt 的 _wfopen](https://xpdll.nirsoft.net/msvcrt_dll.html)。
联调版共 288 项，另有 [KERNEL32 的 GetStdHandle](https://xpdll.nirsoft.net/kernel32_dll.html)。
这些符号均见 XP 导出表。版本和 WOW64 查询仍动态探测，RichEdit、字体、TLS 熵源和
不可嵌套作业的回退路径未变。XP 和 Windows 7 版本识别用例通过。

本轮由 Codex 对改动声明及其调用方完成语义复核。核对了参数与返回值、两种协议的终止
条件、工具审批顺序、结果与 ID 配对、中止及重试的回调生命周期、会话落盘时机、
压缩保留边界、Unicode 文件句柄关闭和分页上限。另核对了预载函数栈平衡、UI 控件
状态及资源释放、静态库链接次序、两种输出目录和测试夹具的清理。结构清单、摘要、
回环报告和截图在 `build/yaca-qa-20261212-72fc/`，实机目录位于测试账号主目录下，
同名。此次没有重新连接真实推理服务，12 月 10 日的真实模型记录不作为新包验证结果。

## 2026-12-10 验收快照

本次实现及验收已完成，版本保持未发布。按负责人确认的方式，Codex 已完成 42 个
自有文件、554 个声明的逐项语义复核；结构检查为 0 缺项。[逐文件复核记录](REVIEW-1.0.0.md)
列出了文件摘要、复核范围和重建声明清单的方法。

| 验收产物 | SHA-256 |
|---|---|
| `build/out/yaca-1.0.0-win32.zip` | `525d830ca2861e951d57d4522505ff4c5a8efe605015b5aebe83d84e80093146` |
| 包内及 `build/out/yaca.exe` | `d8a1a05568c25e32b1ac58c327b9cc95da893e448f174dec26ed6b2964d4be92` |

| 项目 | 最终结果 |
|---|---|
| 构建及打包 | 独立目录从锁定依赖全量构建，24 项单元测试通过。单文件 no-extract；PE32、GUI 5.1、七个系统 DLL、275 个具名导入。ZIP 根目录五个文件均与输入逐字节一致 |
| 兼容性逻辑验证 | XP SP3 的七份 DLL 导出清单逐名匹配，275/275。对比上一包，唯一新增项为 msvcrt 的 `_stricmp`，Win7 SP1 的 CRT 对照表亦有该项；XP 和 Win7 的版本识别用例通过 |
| Windows 11 与 Server 2008 SP2 x64 | 各通过 24 项单元测试、6 项 HTTP 传输测试、包内核心和界面自检；Server 2008 内置 HTTPS 访问返回 200 |
| Server 2008 正常界面与真实模型 | Mac Studio 上的 oMLX 使用 `Qwen3.8-Flash-Next-oQ8e-mtp`，OpenAI 和 Anthropic 各完成写入确认、回读及两轮对话，各保存 8 条消息；重开会话后的手动和自动压缩均通过 |
| 停止和权限 | 在正常窗口停止传输中的请求，已提交的用户消息仍可恢复。拒绝写入及切换只读后的工具拒绝均回传给测试服务，目标文件未产生 |
| 设置及资源清理 | 首次启动打开设置，连接测试、保存、重开及取消通过。Server 2008 连续 200 轮菜单构建失败及子进程启动失败，测试进程的内核、GDI、USER 句柄数前后均为 79、8、7 |
| 图形与便携性 | 已核对 Server 2008 交互桌面的主窗、设置、确认框。嵌入清单与源文件相同，六种尺寸的 BMP 图标与仓库 ICO 相同；按 SVG 重绘可复现。TEMP/TMP 指向不存在的路径时，包内程序仍通过核心自检 |
| 构建失败和清理 | 带空格的独立工作目录中，故意拒绝 PE 审计后，旧 exe、导入表、ZIP 和用户文件保持原样。恢复后重试成功；clean 只清理指定产物，缓存、会话及相邻文件保留 |

XP 和 Win7 SP1 按约定做逻辑验证。XP 的逐 DLL 匹配、版本号及来源见证据目录内
`xp-exports.json`，参考 [XP SP3 系统 DLL 导出表](https://xpdll.nirsoft.net/msvcrt_dll.html)
和 [MinGW 的 CRT 版本对照表，第 23 页](https://ftp.iij.ad.jp/pub/sourceforge.jp/mingw/69865/msvcrt-xref.pdf#page=23)。
实机结果来自 Windows Server 2008 SP2（6.0.6003）。包摘要、原始报告、三张截图、
真实模型会话核对及构建日志位于 `build/yaca-qa-20261210-d8a1/`。
本轮首次打包时，luainstaller 1.8.3 曾因未能删除已运行的 ABI 探测程序而退出。
旧产物当时仍完整，随后重试及独立目录中的全量构建均成功。

## 用户文档改版（2026-12-10）

用户文档由纯文本改为 reStructuredText：`README.rst`、`README-zh.rst`、
`THIRD_PARTY_NOTICES.rst`，在 GitHub 上以 Logo、字段表、目录、表格和块引用式的风险提示呈现，
行文重写。标题下的说明行和“简介”首句写出名称 Yet Another Coding Agent；GitHub
仓库简介改为以 “Yaca -- Yet Another Coding Agent” 开头。新增界面语言、新对话、
打开数据文件夹三项说明，并写明项目说明只读取找到的第一个文件。`logo.svg` 与
图标保持不变。发行包内三份文档改名为 `.txt`，互链随之改写，连同 `LICENSE`
转为 CRLF；`build.lua clean` 改从 `README.rst` 标题读版本。

| 项目 | 结果 |
|---|---|
| 构建、打包及 PE 审计 | `lua55 tools/build.lua dist` 通过；PE32、GUI 5.1，导入仅限 XP 已有的系统 DLL |
| 单元测试 | 24/24 |
| 注释结构检查 | 42 个文件、556 个声明，0 缺项 |
| 语义复核 | 已逐项核对 `package_release.py` 新增的 `document_bytes`、`readme_version` 及改写后的 `package_release`，以及 `build.lua` 的 clean 分支 |
| 核心自检 | Windows 11 上 `build/out/yaca.exe --selftest-core` 为 PASS |
| ZIP 内容 | 五个成员齐全；四份文档全部为 CRLF，没有残留的 `.rst` 互链 |
| 文档渲染 | docutils 0.23.1 以 html4 输出、警告即失败的方式渲染三份文档，通过；推送后取回 GitHub 的渲染结果，核对了 Logo、字段表、目录链接、表格、块引用、中文粗体、行内代码及链接 |

[逐文件复核记录](REVIEW-1.0.0.md) 中 `tools/build.lua`、`tools/package_release.py`
的摘要对应改版之前的内容。

本轮重新构建覆盖了 `build/out` 中通过最终验收的 exe 和 ZIP（摘要见上文）。
参与编译的源码均未改动，但新 exe 与验收时的 exe 不是同一字节，SHA-256 为
`b5e22a17b3fc03fd5f70639345ac9a7e44c9288cdbbf1d78104ac3f7ceb6a711`，新 ZIP 为
`ce134371b12f1fa6d804f50095337b449d4ac22bb946fc389833e7e5bd6cc8a8`。
发布前需要用最终产物重新执行 Server 2008 上的核对。

## 已完成

- 仓库按新定义重构：单个 32 位 Windows 图形程序，Lua 5.5 + luainstaller 1.8.5 打包，
  原生层直接调用 Win32 API，HTTPS 由静态链接的 Mbed TLS 提供。
- Agent：OpenAI Chat Completions 与 Anthropic Messages 流式协议；九个工具；
  标准 / 只读权限与确认框；自动与手动上下文压缩；`AGENTS.md` / `CLAUDE.md` / `YACA.md`；
  会话保存与打开、补充指示、继续任务、工具批次恢复及重复操作确认。
- 界面：工作目录、最近对话侧栏、可检索的对话列表、RichEdit、任务编辑与补充、
  模型设置及连接测试、操作审批、快捷键指南。中英文界面，按 DPI 缩放。
- Logo：根目录 `logo.svg`，由 Lua Logo 去掉文字、两个圆改成对视微笑的智能体（眼睛与月牙形的嘴都由圆构成），只用圆；
  已生成图标并嵌入 exe。
- 用户文档使用 reStructuredText：`README.rst`、`README-zh.rst`、`THIRD_PARTY_NOTICES.rst`，
  上手内容并入 README；发行包内改名为 CRLF 的 `.txt` 随附。
- 中文路径作为参数或拖放到 exe 上可用。1.8.5 用预载入口读取宽命令行，
  1.9 联调使用启动器的 UTF-8 `arg`。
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

## 首次便携包验证（2026-12-10）

- Windows 11 x64 上，普通构建和 `lua55 tools/build.lua dist` 均通过 PE 审计。
  核对 ZIP 的五个文件名、CRC 和解压内容，逐项与构建产物和仓库文档一致。
  从独立目录运行解压出的 `yaca.exe --selftest-core`，结果为 `PASS`。
- 此次 `yaca-1.0.0-win32.zip` 的 SHA-256 为
  `816464fe683d92218c031c518478c8a13f14db2080be0944a092be23e4ca3c53`。
- 单元测试 14/14。全仓注释结构检查覆盖 38 个文件、512 个声明，0 缺项。
  本轮已核对改动涉及的函数注释、参数、返回值及文件写入行为。
- 验证了重复打包会更新包内程序，缺少随附文件或两份 README 版本不一致时保留原 ZIP。
  重建时输出目录中额外放置的测试文件完整保留。

## Windows XP SP3、Windows 7 SP1 逻辑验证（2026-12-10）

- 构建使用 i686 和 0x0501 头文件。已核对 PE32、GUI 子系统 5.1、七个系统 DLL
  的 272 个具名导入及构建脚本列出的禁用符号。单测覆盖 XP 5.1.2600 与 Windows 7
  6.1.7601 的识别。同编译选项的探针确认指针宽 4 字节，`NONCLIENTMETRICSW` 大小及
  消息字体字段的结束偏移均为 500 字节，编译器未启用 SSE2 基线。
- 核对了 `RtlGetVersion` 和 `IsWow64Process` 的动态探测、RichEdit 的两级加载、
  系统消息字体及等宽字体回退。修正了字体查询失败时对 XP 版结构大小再次减四的问题。
- HTTPS 走静态 Mbed TLS、内置 CA 与 CryptoAPI 熵源。作业对象不可嵌套时，
  `proc_kill` 只能终止直接子进程。以上为逻辑验证；旧系统运行证据取自 Server 2008。

## 首轮 Server 2008 实机验证（2026-12-10）

Windows Server 2008 Enterprise SP2 x64（6.0.6003）通过 `jump` → `win2008` 验证。
在独立目录解压 ZIP，Cygwin 解压后可直接运行 exe。两端 SHA-256 一致。

| 文件 | SHA-256 |
|---|---|
| `yaca-1.0.0-win32.zip` | `ddc8a7b8fa5772dec73b8495ce23355e65d2b388876238c5228d3f16b0825b87` |
| `yaca.exe` | `fd460701210f83f0997330952ae008f473c5650772f1513fc159625fd0bf44c9` |

| 项目 | 结果 |
|---|---|
| 核心工具 | 12 项通过，覆盖中文路径、命令超时、Lua 读取所选工作目录中的文件 |
| HTTPS | 内置客户端访问 `https://www.lua.org/`，HTTP 200，正文 2036 字节 |
| 交互界面 | 96 DPI，主窗口、设置和确认框截图可辨，主窗口正文 527 字符 |
| OpenAI / Anthropic 模拟服务 | 各完成两次请求、一次写入确认、两次成功工具调用；服务核对结果 ID 及回读内容，最终各有 5 条消息 |
| 失败分支 | 阻止截图写入时报告列出失败文件；报告目录缺失时核心自检也以 1 退出 |

原始报告和三张 BMP 保存在构建机 `build/yaca-qa-20261210-fd46/`；远端同名目录
位于测试账号的主目录。Windows 11 x64 上普通构建和发行打包均通过 PE 审计，
同一 ZIP 解压后的核心和界面自检通过。单元测试 16/16，包含 Lua 工作目录及
两种协议的流式中断、输出截断回归。注释结构检查覆盖 38 个文件、517 个声明，
0 缺项。本轮已核对改动函数的参数、返回值和失败行为。

## 真实模型回合（2026-12-10）

Windows Server 2008 SP2 运行上表中相同摘要的 `yaca.exe`，从主窗口提交两轮请求。
推理由 `macstudiom5` 上的 oMLX 0.8.3 提供，鉴权后的模型列表返回
`Qwen3.8-Flash-Next-oQ8e-mtp`。模型服务的推理密钥仅在 Mac 本机使用。

| 协议 | 请求及流式响应 | 工具、确认与存盘 |
|---|---|---|
| OpenAI Chat Completions | 4 次 HTTP 200，38 个 SSE data 事件 | 写入、读取各一次，批准写入一次，8 条消息 |
| Anthropic Messages | 4 次 HTTP 200，59 个 SSE data 事件 | 写入、读取各一次，批准写入一次，8 条消息 |

第一轮通过确认框后，工作目录中的 `proof.txt` 恰为指定的 7 字节。第二轮的用户请求
只给出文件名，两个会话的最终回复均包含各自文件里的随机标记。程序退出后复读了
会话 JSON，核对了工具参数、调用 ID、回传结果和最终回复。重新启动程序，从
“打开对话”分别恢复两次会话，主窗口显示原文件名与标记，原有 8 条消息均完整保留。
核对结果保存在 `build/yaca-qa-20261210-fd46/` 的 `real-model.json` 和
`real-model-reopen.txt`。另在独立目录全量重编译，PE 审计和 16 项单元测试通过。

## 源码契约第一轮复核（2026-12-10）

本轮由 Codex 对照函数、调用方及错误分支做语义复核。下表记录发现的问题、
修正后的行为和已执行的验证。结构检查覆盖 38 个源码文件及 3 个资源文件头，
共 536 个声明，0 缺项。可用检查器的 `--inventory` 参数导出逐项清单。

| 范围 | 复核与回归验证 |
|---|---|
| JSON、协议及 HTTP | 非法数字、字符串和无效工具参数返回错误；补全 HTTP 部分响应、系统信息的第二返回值等契约；User-Agent 与 1.0.0 对齐 |
| 会话、压缩及文本预算 | 损坏的会话消息返回可显示的错误；重新命名的会话以所选文件名保存；压缩保留本轮完整的工具调用与结果，裁剪标记计入总字节数 |
| 文件及配置 | 原子写入独占创建同目录临时文件；同名普通文件不能作为目录；配置保存失败时保留原 INI 文档。六进程竞争写同一文件，90 次中 75 次成功、15 次返回写入错误，最终内容完整，邻接文件保留，停止竞争后重试成功 |
| 调度及界面 | 批处理让出消息循环后可交付 Win32 定时器；对话框销毁后释放回调，关闭设置会取消连接测试；核对 C 与 Lua 的句柄所有权及成功、失败返回值 |
| 用户文档及检查器 | 两份 README 与界面的输出上限说明一致；三份随附文本均为 UTF-8，每行不超过 78 列；检查器校验 Lua 显式返回项数及资源文件头 |

该轮验证包的 SHA-256 为
`020d7339300c3088c20f4c5e3a380bccbfbd7abcffa9b832dac5c635634e8380`，
包内 exe 的 SHA-256 为
`1167498cf2751a33419ddeea262f8952015828169f2e5c0aebba1841dd89bce2`。
XP SP3 与 Windows 7 SP1 逻辑验证复核了本次新增的三个导入，最低支持版本均在 XP SP3
及以前。PE 审计仍为 32 位、GUI 5.1、七个系统 DLL，共 275 个具名导入。
见 [GetCurrentProcessId](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-getcurrentprocessid)、
[lstrcmpiW](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-lstrcmpiw)
及 [wsprintfW](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-wsprintfw)。

Windows 11 和 Server 2008 SP2 均通过 22 项单元测试、包内核心及界面自检。
Server 2008 上的 HTTPS 返回 200。交互桌面三张截图已核对。模拟服务和 Mac 上的
Qwen 模型均跑通两种协议，真实回合各有 8 条持久化消息。以真实会话的独立副本
复验压缩，手动压缩后保留最新的 4 条原始消息；增大旧历史后，自动压缩完成且
新请求获得最终回复。报告在 `build/yaca-qa-20261210-1167/`。

## 已知限制与后续选项

- 已知限制：主任务和随问可以并发请求，服务端可能串行处理。支持 HTTP 代理，
  HTTPS 走 CONNECT，不支持 gzip 响应；
  `read` 可按行读取大文件，每行预览上限 2000 字节，深处的页从文件开头扫描；
  API Key 明文存放。
- 可供取舍的范围见[功能与权限清单](CAPABILITIES.md)。
- luainstaller 1.9 的公开选项已通过联调。正式切换依赖时应锁定发布标签及提交，
  移除 1.8 专用的编译器包装、依赖扫描垫片及参数回退。保留 32 位测试解释器。
