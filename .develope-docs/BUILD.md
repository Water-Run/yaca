# 构建与验证

## 工具链

在 Windows 上构建：

| 需要 | 用途 |
|---|---|
| MSYS2 的 `mingw-w64-i686-gcc`、`mingw-w64-i686-binutils` | 32 位 msvcrt 编译器、windres、objdump、strip |
| Git for Windows | `git`、`patch`、`curl`，以及 Git Bash |
| 任意 Lua 5.5 解释器（如 `lua55`） | 启动构建脚本 |
| docutils 命令行工具 | 仅用于校验 RST、生成可选的离线阅读副本 |

```sh
pacman -S --needed mingw-w64-i686-gcc mingw-w64-i686-binutils
```

编译器默认位置是 `C:/SoftWare/msys2/mingw32/bin`，其他位置用环境变量
`YACA_MINGW32` 指定。必须是 `i686-w64-mingw32` 目标、msvcrt 运行库。
各源文件并行编译，默认占用一半逻辑处理器，最多 8 个。环境变量 `YACA_JOBS` 可改为 1 至 64。

## 构建

在仓库根目录：

```sh
lua55 tools/build.lua          # 产物 build/out/yaca.exe
lua55 tools/build.lua candidate # 原程序运行时，另存为 build/candidate/yaca.exe
lua55 tools/build.lua clean    # 清理构建产物，保留下载缓存和便携数据
```

构建脚本依次：

1. 下载并按 `tools/deps.lua` 的 SHA-256 校验 Lua、Mbed TLS、CA 证书、Expat、MD4C、libarchive、
   SQLite 3.53.4、LPeg 1.1.0、PCRE2 10.50、libyaml 0.2.7、zlib、stb_image 和 MinGW-w64 CRT 源码。按标签和提交克隆 luainstaller。
   缓存在 `build/cache/`。SQLite 停在 3.53.4：3.54 起导入 `GetTickCount64`，XP 没有；
   3.53.5 至 3.53.7 只有源码库标签，没有发布合并源码。
2. 解压并校验 `third_party/patches/` 中的 Mbed TLS 兼容补丁和 PCRE2 行首匹配补丁。
   归档或补丁摘要改变时重新解压。依赖对象缓存同时核对编译器路径、版本及编译选项。
3. 编译 Lua（去掉 `lua.c`、`luac.c`），保留原版初始化代码，生成
   `build/prefix/lib/liblua.a`。Lua 用 `-O2` 编译：程序几乎全在解释器里运行，
   在 Atom 平板上快 10% 至 20%，体积增加约 50 KB。zlib 也用 `-O2`，在 Server 2008 上压缩快 24%，
   解压快 11% 至 16%，校验快三分之一，体积增加 15 KB，并避开下文所述的误报。其余代码用 `-Os`，
   改用 `-O2` 没有可测的收益。原生模块、Mbed TLS、Expat、MD4C、libarchive 读取模块、SQLite、
   LPeg、PCRE2（8 位解释器，不编译 JIT、DFA 等单元）、libyaml 和 CA 证书单独归档为
   `build/prefix/lib/libyaca.a`。LPeg 的 `re.lua` 在构建时从校验过的归档嵌入。
4. 用这两个静态库和 `tools/preload.c` 链接 32 位控制台解释器 `build/host/lua.exe`。
5. 用 LuaInstaller 打包 `src/main.lua`，这是生成 `yaca.exe` 的唯一方式，命令见下节。
6. 在 `build/obj/package/` 内 strip 并审计 PE。单个 exe 须小于 10,000,000 字节。
   两项通过后安装到 `build/out/`，
   写入 `imports.txt`。打包或审计失败时可以继续使用之前的 exe。

Lua 的 `loslib.c` 单独使用 `_TIME_BITS=64`，通过编译参数包含 `native/clock64.h`。
`native/clock64.c` 以 FILETIME 实现 UTC 秒数和日期转换，并由 Mbed TLS 的平台时间接口复用。
系统时区转换接口在运行时查找。静态 Lua 库也带有这份代码，使注释宿主和重链接检查
都能使用同一个时钟。没有改动 LuaInstaller。更新时钟后须重建两个静态库再验证。

## 在 macOS 或 Linux 上交叉编译

改动原生代码后要尽快验证，或 Windows 构建机正忙时，可以在别的系统上编译测试用的解释器：

```sh
brew install mingw-w64               # 或发行版自带的 i686 MinGW-w64，GCC 14 起
lua5.5 tools/cross.lua host          # build/host/lua.exe
lua5.5 tools/cross.lua display       # build/host/display.exe
lua5.5 tools/cross.lua audit         # build/host/comments.exe
```

`tools/cross.lua` 直接运行 `tools/build.lua`，只翻译其中的 `cmd.exe` 命令，源码校验、补丁和编译选项
都相同。编译器前缀用环境变量 `YACA_CROSS` 指定。这些工具链默认链接通用 CRT，脚本改用
`msvcrt.dll`。把仓库文件连同 `build/host` 复制到任意一台 Windows，即可运行 `test/run.lua`。

最终程序仍在 Windows 上打包：LuaInstaller 只为所在的系统生成程序。没有打包好的 `yaca.exe` 时，
启动脚本进程的测试会失败。桌面回归和发行使用 Windows 上构建的文件。

## 用 LuaInstaller 打包

yaca 是 LuaInstaller 的模范项目，只使用它的公开选项，不修改打包器和启动器。
构建脚本用第 4 步的 32 位解释器运行 LuaInstaller，`LUAI_CC` 指向 i686 GCC，
并清空 `LUA_PATH` 和 `LUA_CPATH`。实际命令如下，路径从略：

```text
luai -b --file --file-mode no-extract --lua-prefix build/prefix --max-deps 200
     --static-module yaca.native=build/prefix/lib/libyaca.a
     --windows-subsystem gui --windows-utf8-args --windows-version 5.0
     --gc-sections --compression zlib --windows-resource native/yaca.rc
     --link-library ws2_32 --link-library ole32 --link-library uuid
     --link-library gdi32 --link-library comctl32
     --link-library z -o build/obj/package/yaca build/obj/package/src/main.lua
```

| 选项 | 在 yaca 中的作用 |
|---|---|
| `--file --file-mode no-extract` | 生成单个 exe，运行时不解包 |
| `--static-module` | 把 `libyaca.a` 注册为 `yaca.native`，不附带 DLL |
| `--windows-subsystem gui`、`--windows-utf8-args` | 窗口程序，命令行参数以 UTF-8 传入 |
| `--windows-version 5.0` | PE 的系统与子系统版本，对应 Windows 2000 |
| `--windows-resource` | 图标、清单、版本信息、说明书和插图 |
| `--gc-sections`、`--compression zlib` | 去掉未引用的代码，压缩引导程序和重链接材料 |

`src/` 先复制到 `build/obj/package/src/`，并在入口写入打包时刻。
打包后在保留符号时检查指令，再执行 strip、PE 审计和体积检查。

## LuaInstaller 1.9 联调

常规构建和 `dist` 以已核对的正式版 1.9.2 为基线。每次构建核对 GitHub 最新正式标签，发现新版本先验证来源，再同步依赖锁和第三方声明。离线沿用已验证的缓存。要验证本地检出，单独运行下列命令。

```sh
lua55 tools/build.lua preview D:/Coding/luainstaller
```

`preview` 改用显式指定的 LuaInstaller 源码目录，打包选项与常规构建相同。产物写入
`build/preview/yaca.exe` 和 `build/preview/imports.txt`，不生成发行包，
也不改动 `build/out/`。它与常规构建共用中间目录，须先后运行。
`clean` 同时移除这两个联调产物。更换打包工具时应记录实际提交及 exe 摘要。

## 发行打包

在仓库根目录运行：

```sh
lua55 tools/build.lua dist
```

命令先构建并审计，再用同一 32 位 Lua 宿主运行 `tools/package_release.lua`，
核对版本、架构、GUI 子系统、输出目录及逐字节一致性。
正式暂存和候选暂存都从 PE 资源读取文件版本、产品版本的数字和显示字符串，
与 `src/yaca/app.lua` 的 `VERSION`、User-Agent、资源源文件和清单核对。用户文档不写版本号。版本不符时先重新构建。
`build/release/v1.0/yaca.exe` 是唯一上传附件。目录外的
`build/release/v1.0.md` 是包含字节数和 SHA-256 的发布说明草稿。
程序版本与正式标签分别使用 `x.y` 和 `vx.y`。Windows 数字资源和清单
补齐为四段，XML 对话格式及第三方组件各用自己的版本。
若标准输出仍由用户运行，先执行 `lua55 tools/build.lua candidate`，
再执行 `build/host/lua.exe tools/package_release.lua --candidate`。
候选件单独写入 `build/packages/v1.0-<SHA-256 前 12 位>/yaca.exe`。
若已运行过正式暂存目录的程序，目录内可能有便携数据。候选打包不
触碰该目录，正式打包仍要求 `build/release/v1.0` 内没有附加文件。
发布前的核对流程见 [发行约定](RELEASE.md)。`clean` 只清理对应版本的指定产物，
不递归清理发行目录和便携数据。

离线阅读副本由 `build/host/lua.exe tools/package_release.lua --manual` 生成。
`DOCUTILS` 可指定 docutils 命令行程序的位置。
`build/manual/Manual/` 包含相互链接的 HTML、本地配图、CRLF 文本和许可证。
这份阅读副本与程序分开，单独复制 exe 即可运行。

## 杀毒软件误报

程序没有代码签名，静态链接的 MinGW 程序又常被通用特征命中，所以每个准备交付的 `yaca.exe`
都要在开着 Microsoft Defender、病毒定义为当天版本的 Windows 10 或 11 上扫描并实际启动一次：

```powershell
$mp = (Get-ChildItem "$env:ProgramData\Microsoft\Windows Defender\Platform" -Directory -Filter '4.*' |
  Sort-Object Name | Select-Object -Last 1).FullName + '\MpCmdRun.exe'
& $mp -Scan -ScanType 3 -File D:\yaca-test\yaca.exe -DisableRemediation
```

不要为测试关闭防护、添加排除或恢复隔离文件，那样看不到用户会遇到的情况。

2026-12-27，病毒定义 1.467.176.0 把当时的成品、两种工具链编译的测试宿主都报成
`Trojan:Win32/Tedy.F!MTB`，程序不能启动。把宿主的各部分依次清零后扫描，确定触发需要两处同时存在：
zlib 的 `crc32_z` 经 GCC 16.2 以 `-Os` 生成的代码，以及 zlib 和 MinGW 运行库自带的提示文字。
两者都是公开库的原样代码，和 yaca 的功能无关。zlib 改用 `-O2` 后不再命中。
定位时把各个变体放进同一个 zip 只扫描一次，测试机上就只有一条告警。

特征会更新，以后仍可能误报。再次遇到时先用同样的办法确认命中的是哪一部分。属于公开库或运行库的，
优先换用正常的编译选项或版本，并向
[Microsoft](https://www.microsoft.com/wdsi/filesubmission) 提交误报。不加壳、不混淆，也不为躲避扫描改写功能。

## 测试

界面、启动默认值与打包先走[桌面回归](DESKTOP-REGRESSION.md)。
在已登录的目标机测试会话中，从测试副本的根目录运行：

```text
build\host\lua.exe test/regression.lua build/out/yaca.exe
```

常规构建和 `candidate` 都会生成两个宿主和程序旁的 `regression.sha256`。
测试副本使用同一次构建的三份二进制、摘要文件和对应的源码。
通过 Windows 上的 Cygwin 解压测试副本时，先检查三个程序的可执行权限。
若压缩包未保留执行位，只为本次测试目录中的三个程序恢复当前用户的执行权限，并重新核对输入清单。
先运行 `build/host/lua.exe -v` 确认宿主可执行。输出目录是
`build/regression/<编号>/`，进程出错、证据缺失、超时或跳过均以非零码退出。
下方命令供专项复查，完整入口已包含单元测试。注释检查和独立自检另行运行。

先构建程序，再依次运行下列命令。前两行生成独立的注释检查程序并导出声明清单。

```sh
lua55 tools/build.lua audit
build/host/comments.exe --summary-only --inventory build/coverage.txt
build/host/lua.exe test/run.lua
build/host/lua.exe test/protected.lua build/out/yaca.exe
build/host/lua.exe test/review.lua build/out/yaca.exe
build/host/lua.exe test/inline.lua build/out/yaca.exe
build/host/lua.exe test/sideview.lua build/out/yaca.exe
build/host/lua.exe test/illustration.lua build/out/yaca.exe
build/host/lua.exe test/control_targets.lua build/out/yaca.exe
build/host/lua.exe test/cli.lua build/out/yaca.exe
build/host/lua.exe test/stop.lua build/out/yaca.exe
build/host/lua.exe test/stop_job.lua build/out/yaca.exe
build/host/lua.exe -E -e "require('yaca.test').isolate('.',true)" test/agent_contract.lua build/out/yaca.exe
build/host/lua.exe -E -e "require('yaca.test').isolate('.',true)" test/data_ui.lua build/out/yaca.exe
build/host/lua.exe test/window.lua build/out/yaca.exe
build/host/lua.exe -E -e "require('yaca.test').isolate('.',true)" test/recovery.lua build/out/yaca.exe
build/host/lua.exe test/timeline.lua build/out/yaca.exe
build/host/lua.exe test/terminal.lua build/out/yaca.exe
build/host/lua.exe test/session_end.lua build/out/yaca.exe
build/host/lua.exe test/tasks.lua build/out/yaca.exe
build/host/lua.exe test/transport.lua build/out/yaca.exe
build/host/lua.exe test/large_context.lua
build/host/lua.exe test/shells.lua
```

`test/sounds.lua` 由单元入口调用。开发宿主直接读取播放前的 WAVE，
检查 21 种提示音的静音、音量、峰值和音色，无需声卡。

`test/sound_preview.lua` 在下述私有显示宿主运行。默认截获试听请求，
第三参数 `audio` 会按程序最低非零音量提交实际试听，不改系统音量。
按住鼠标检查松开前的播放计数，另测双击、连续按下和换页返回。
第三参数 `render` 要求共享音频引擎实际取走第一段样本。测试按住、
连续切换、切页返回和空闲 12 秒后再点，并检查按钮的计时提示。
计时不含远程传输和扬声器延迟。同一测试按中英文核对 Lua 提示
与每个库的实际加载。
`test/gaze.lua` 传入语言、主题和可选的 `shots`（静帧）或 `record`
（关于页卫星一圈的 APNG）。在私有窗口发送鼠标
消息，测量瞳孔位移、卫星公转、切页恢复和高对比度。测试宿主用内存增强型图元文件
记录外观预览、关于页和欢迎页各 24 帧的 GDI 绘制步骤。每帧只允许一次完整位图传输，
另查缩放后宽高差一个像素及超大控件的绘制。另用策略函数
模拟远程会话关闭系统窗口动画的组合，不修改系统设置。
`test/tree_lines.lua` 分别用带清单与不带清单的测试宿主运行，
对比系统公共控件两种缩进及对话、文件夹、盘符之间的状态传递。

`test/document_tools.lua` 由单元入口调用，覆盖中文目录、UTF-16 跨块分页、混合行尾、
查询结果范围、取消和失败后原件不变。真实模型检查可给 `test/live.lua` 传入
第二参数 `encoding`，读取、改写和复读合成文件，最后按字节比较。传入 `recall`
时会从临时文件读取两个随机值，压缩上下文，重启程序，检查恢复后能否在无工具
调用的情况下复述这两个值。
参数 `repair` 用有意漏算一项的临时 Lua 程序检查修复流程。限定两次
`test.cmd` 和一次结果可按字节预判的局部编辑，核对非零退出码、成功值及随机标记。

`test/protocol_cases.lua` 由单元入口检查分包、异常终止、凭据回显和非流式响应。
`build/host/lua.exe test/gateways.lua build/out/yaca.exe` 在隔离目录测试两种
协议中止后的重开、继续、工具结果配对和出错时尚未发送的草稿。服务仅使用本地回环。
另用 `test/typing.lua` 验证按键补全、本地命令、未识别输入的保留及原文发送。
在可抓图的本机给 `test/replay.lua` 的 exe 参数后追加
`3200 build/night/colors`，可核对长会话的换色、只读状态、选区和六张实窗截图。

`test/run.lua` 覆盖接口报文、XML、路径、INI、URL、SSE、模型请求与流式解析、
权限、Markdown、文件工具、保护密钥、备份和会话存储。程序在真实原生模块上运行。
`test/agent_loop.lua` 用预设回复检查审批、停止、补充指示、继续任务、重复调用、
重试和单轮长任务压缩。

独立进程测试通过开发宿主中的 `yaca.test` 操作专用目录和测试窗口。测试使用虚构
凭据和回环接口。开发宿主的窗口驱动、网络测试服务和图像编码器均不链接进发行程序。

| 脚本 | 核对范围 |
|---|---|
| `test/review.lua` | 模型判断的允许、拒绝、歧义、过期、半截回复、工具调用、停止、查看详情和删除回退 |
| `test/inline.lua` | 双语审批栏的命中、设置、时限、缩放和标签切换。断开显示的 2008 跨进程取图失败时明确记为跳过，另核对程序内 `review line pixels` 与实时时间文字 |
| `test/stop.lua` | 嵌套 PowerShell 的停止延迟、停止日志和 XML 结果 |
| `test/protected.lua` | 当前用户保护、拒绝明文、提示泄露检查、重启后取消、错误密码和重试。解锁成功后原消息只发送一次，核对配置及日志 |
| `test/window.lua` | 归档重建、远程设置、提权、工作树、服务预设、九类设置、数值越界、时间轴、草稿和托盘 |
| `test/control.lua` | 应用工具的关闭、只读和控制三档，启动参数及跨页动作，拒绝越权设置 |
| `test/tabs.lua` | 标签拖动与草稿隔离、导引翻页、查看代码/文本时取消选取、Markdown 预览返回、大文件分页与切换高亮时保留阅读位置 |
| `test/tree_lines.lua` | 用下方的私有显示宿主逐像素核对工作树，覆盖多级目录、双行对话、末项、收起和滚动。逐帧比对普通图标与叠加呼吸圆的文件夹和磁盘，检查轮廓、圆点范围和亮度。参数依次为语言、主题和 DPI，如 `zh light 192` |
| `test/styles.lua` | 用真实模型量五种提示词风格的行为差别，不开界面，不属于回归。参数依次为输出目录、本机回环的 OpenAI 兼容端点、模型名、风格、任务（`fix`、`cause`、`parts`、`ask`）和轮次，如 `build/host/lua.exe test/styles.lua out http://127.0.0.1:18081/v1/chat/completions name Pi fix 1`。每次输出一行 JSON：计划条数、调用前有说明的步骤占比、每批调用数、改前改后的运行次数、答复长度和对错。模型每次表现不同，一种组合至少跑两三次再比较 |
| `test/interaction.lua` | 192 次拖动和 32 次页面切换，输出中位数、95 分位和 GDI 对象数 |
| `test/drawing.lua` | 三种页面缩放、CPU 与 GDI 计数、流式阅读位置和恢复跟随 |
| `test/orbits.lua` | 不带 exe 参数，在私有窗口站用 GDI 输出 `build/orbits.png`。上下两行分别为主对话和随问，前三列为等待，后两列为说话、审批。系统关闭动画时只输出静态姿态 |
| `test/studio.lua` | Lua 子进程、短脚本、临时文件长脚本、扩展库、停止、编辑器和 Git 历史 |
| `test/archive.lua` | ZIP 预览、GBK 路径、校验失败、目录约束、取消和拒绝覆盖 |
| `test/codecs.lua` | 使用构建缓存中 libarchive 的 uu 样本测 RAR、RAR5、CAB 和链接拒绝，另测 TAR、TGZ |
| `test/catalog.lua` | 在临时目录生成 1000 份真实 XML，检查备份页筛选、多选、清除及恢复 |
| `test/geometry.lua` | 中英文、两套配色及多组尺寸，逐级检查祖先裁剪及同级遮挡后点击连接页。可传第二参数收集截图 |
| `test/providers.lua` | 遍历渠道并按厂商、型号及特殊字符筛选。核对手动上下文长度、默认值、保存和重开，不访问模型服务 |
| `test/scroll.lua`、`test/reader.lua`、`test/replay.lua` | 长回复、许可加载、选区、长文档、滚轮、缩放、换肤以及多轮对话恢复 |
| `test/startup.lua` | 相同路径下测首次启动、再次启动、已有大量 XML 时的窗口与首项可用时间 |
| `test/pictures.lua` | 隔离程序中通过系统文件选择框插入带空格的中文路径，附加、预览、移除图片，核对两种本机回环请求、拒绝后继续和重开 XML |
| `test/clipboard.lua` | 独立窗口站内粘贴生成的 DIB，校验 PNG 各行颜色并核对模型收到的内容。仅在允许建立非交互窗口站的测试系统运行，先调用 `require("yaca.test").isolate(".", true)` |
| `test/typography.lua` | 独立联调宿主和私有桌面内检查七列表格、Shift 滚轮、缩放、暂停跟随和延迟追加 |
| `test/bookmarks.lua` | 侧栏和标记页拖动、筛选、取消、草稿保护和关闭后保序 |
| `test/soak.lua` | 设置和阅读文档反复开关。第二参数为循环次数，默认 4，上限 120 |
| `test/roundtrip.lua` | 按固定种子打乱设置访问顺序和窗口尺寸。第二参数为轮数，第三参数为种子。失败时打印可重放的操作序列 |
| `test/inputs.lua` | 在滚动区域验证上下步进按钮、关闭下拉框上的滚轮、数字范围及恢复默认值 |
| `test/guards.lua` | 对 Lua 和代码编辑器分别验证快速关闭、刚输入、刚撤回和普通重启提示。后台忙时只确认提示，不执行重启 |
| `test/display.lua` | 仅限独立联调宿主和私有桌面。向宿主自身投递 DPI 消息，在十个设置页检查同级控件交叠及 GDI 数量。不得在复用的用户配置中运行 |
| `test/drafts.lua` | 用下述私有桌面宿主，传 `zh light 192` 等语言、配色、DPI。核对 INI 修复草稿、软换行、空行、精细滚轮、末尾回填、随问和临时对话，以及列表在点击前后、按住鼠标时重排仍认得原来那一行 |
| `test/symbols.lua` | 同一类宿主，六档 DPI 下核对按钮中图标的绘制边界和对比度 |
| `test/console.lua` | 私有桌面宿主，本地 CMD 连续输出、受保护提示符、延迟输出、历史位置和解释器切换。传 `zh light shots` 或 `en dark shots` 检查终端配色 |
| `test/settings_layout.lua` | 使用同样的私有桌面和全新 `build/display-<十六进制编号>/lua.exe`。传入 `zh light 790x620x96` 等语言、主题和窗口尺寸，检查十类设置、编辑连接和选择渠道。检查同级控件重叠、被截短的文字（下拉框逐项检查，不只看当前选项）和整页横向滚动，客户区达到 774 × 564 逻辑像素时另检整页纵向滚动。第四参数 `shots` 可选，仅使用离线示例，截图可能含测试机路径与地址，不纳入发行包。 |
| `test/workflow.lua` | 悬浮标记、分隔条、命令、快捷键、致谢、备份和运行中改名 |
| `test/live.lua` | 仅明确授权实测时设置 `YACA_LIVE_PROFILE` 指向本机使用 Windows 保护的 DeepSeek 配置。第一参数为 exe 路径，第二参数留空验证五轮及随问，传 `review` 验证独立审批和中文多工具任务，传 `manage` 验证真实模型控制程序。使用独立工作目录和临时配置，产生 API 费用，未配置时跳过 |
| `test/tasks.lua` | 多标签并行、后台审批、XML、历史、溢出和两种协议下随问的取消与隔离 |
| `test/sideview.lua` | 随问的双语、窄窗、键盘、草稿、取消、历史上限、重新编辑及关闭后清空 |
| `test/illustration.lua` | 双语导引插图放大与返回、首行和选区保持，自动换页的默认值、开关与重启保存、正反滚轮和细粒度滚轮、手动翻页与独立快捷键页 |
| `test/strip.lua` | 使用与设置页相同的独立联调宿主和私有桌面。核对导航栏与设置的点击目标，模拟时间换算变化并核对两处时间。拦截浏览器调用检查 LuaRocks 选择器。传 `zh light shots` 或 `en dark shots` 保存使用示例版本和时间的截图 |
| `test/sliders.lua` | 使用私有显示宿主，传语言、主题和 DPI，如 `zh light 192`。直接向三个设置滑块和浅色时段发送按下、移动、松开及取消消息，检查焦点框四边的像素交替、抓取偏移、端点、键盘、复位和配置提交时机 |
| `test/control_targets.lua` | 在对话批准已打开文档的操作。等待期间改变位置时拒绝关闭错位的标签 |
| `test/cli.lua` | 重定向三种访问级别下的状态、JSON 和过滤后命令，检查敏感字段缺席 |
| `test/transport.lua` | HTTP 分块、断流、空正文、代理、连接失败，以及两种模型协议的 503 重试、401 和不完整响应 |
| `test/surface.lua` | 重复启动、文件转交、时钟、声音末项、空白草稿与 Markdown 返回 |
| `test/instance.lua` | 在同一独立桌面实际启动第二个进程，验证原进程的版本、时间、程序路径和实时任务数。核对收起、前置与标准退出，确认拒绝退出能保留草稿 |
| `test/trial.lua` | 临时对话、连接别名、URL 补全、自定义思考等级、消息与代码排版、清空、流式停止和历史隔离。第二参数为协议 |
| `test/large_context.lua` | 记录 XML 大小、目录扫描、读取及保存耗时，不含排版 |
| `test/compacting.lua` | 换到窗口较小的模型后的提示、压缩进度、停止、服务只返回空摘要，以及任务进行中改选模型的说明 |
| `test/menus.lua` | 在空白、进行中和已完成的对话里，按菜单顺序和打乱的顺序执行全部菜单命令。要求没有内部错误，窗口始终可用，对话内容不变 |
| `test/controls.lua` | 在设置、列表和工具各页面上逐个操作可见的按钮、选项、下拉框、列表及其右键菜单和输入框。要求没有内部错误，配置可读，对话不丢。不点会打开资源管理器、浏览器或播放声音的按钮 |
| `test/features.lua` | 打包过的 Git 仓库、压缩包解压与拒绝、起始页示例和最近对话、复制答复，核对产生的内容 |
| `test/stall.lua` | 答复中途不再有数据而连接没有关闭。按实际时限等待两分钟，核对重新请求的时刻和界面提示 |
| `test/relocate.lua` | 由程序自己重新启动，并在新进程中继续：带着打开的对话、数据文件夹迁到自定义位置再迁回、恢复默认设置。逐份核对对话和旧文件夹 |
| `test/outage.lua` | 对成品断网、断流、网关失去模型、占用对话文件再恢复，在工作目录的服务器离线时启动，核对任务自动接续、命令不重复、停止及时、记录完整 |
| `test/crash.lua` | 压缩、答复、命令和连续保存中强制结束成品，再打开核对记录、续做和遗留文件。Windows 8 之前作业不能嵌套，回归里不核对命令是否残留，须由任务计划另外直接运行一次 |
| `test/long_chat.lua` | 成品打开、连续加载更早的消息、草稿、回环请求和完成后的全文核对。程序路径后可指定轮数和每条答复的重复行数，如 `3000 64` |
| `test/earlier.lua` | 由 `test/run.lua` 载入。用隐藏控件核对分批加载与一次排完的正文、发送者、代码块和位置完全相同，答复进行中加载不丢不重。另按实测字宽核对标题栏各列，覆盖双语、两种时钟和五种宽度。对测量、设置文字、列表、提示和分组各调用 2,000 次，核对已提交内存不随之增长 |
| `test/archived_chats.lua` | 对话的归档、查找提示、发送后恢复、菜单操作和移除工作目录。程序路径后可指定截图目录 |
| `test/checkpoints.lua` | 验证解析器跨协程暂停、恢复和取消。测量大会话分段编码和后台提交时的计时器响应，验证过期版本、插入和停止时序 |
| `test/shells.lua` | 运行本机可用的 Windows PowerShell 和 pwsh |
| `test/codecopy.lua` | 对话中代码块的“复制代码”按钮：初始隐藏，指针停在代码块上时出现，移开后隐藏，不触碰剪贴板 |

### 盘符断开与重插

在专用桌面串行执行。以下命令临时映射空闲的 X、Y 盘符，检查结束后核对 `subst` 输出。
脚本先检查现有盘符，再用本次随机标记确认归属，只撤销本轮创建且标记仍匹配的映射。
使用合成数据和回环接口，不传入个人数据目录。

```text
build\host\lua.exe -E -e "require('yaca.test').isolate('.')" test/unplug.lua build/out/yaca.exe swap openai
```

最后两项为场景和协议，协议可换成 `anthropic`。所有场景用相同成品和对应宿主。

| 场景 | 检查 |
| --- | --- |
| `before`、`firstswap` | 首次发送前掉线或换盘，拒绝发送，保持草稿，接回后可主动发送 |
| `swap`、`bare`、`workspace` | 审批期间替换介质，覆盖有无同名数据目录，以及仅工作盘被换 |
| `same`、`cycle` | 接回相同目录后允许一次合法操作，连续 20 次重连后核对 40 条消息 |
| `late`、`changed`、`manual` | 掉线期间收到答复，原盘原号或换号重插后退出，或手动重试保存 |
| `cancel` | 取消关闭标签、退出及重启，随后仅重试写盘 |
| `startup` | 在宿主模拟可移动标志，核对换号后的新对话、历史和最近目录 |
| `transfer` | 模拟两块可移动盘上都有同名工作目录，仅迁移数据。核对迁移后新对话、最近目录、原对话及再次读入配置的工作目录仍属于源盘 |

这些场景补充完整桌面入口。映射盘符不能验证物理断电、闪存写缓存或 FAT32/exFAT。

### 隔离的真实模型验收

`test/scenarios.lua` 仅在获得授权的目标机上运行。未配置中继时跳过。
在独立测试目录准备打包程序、开发宿主、源码和测试。启动专用中继，
只转发指定模型的流式请求，限制请求大小、数量、时限和工具定义。
使用 SSH 将中继映射至目标机的 IPv4 回环地址。上游凭据留在中继端，
本地测试配置只使用可撤销的临时令牌。不要把真实服务密钥放入该文件。

环境变量 `YACA_SCENARIO_RELAY` 指向测试目录中的两行文本。首行是本次
回环端口，次行是中继生成的 48 位十六进制临时令牌。模型参数使用中继
允许的名称。下例在目标机的独立窗口站运行，`model-a` 为示例名称。

```bat
set YACA_SCENARIO_RELAY=relay.ini
build\host\lua.exe -e "require('yaca.test').isolate('.',true)" ^
  test/scenarios.lua build/out/yaca.exe openai model-a long
```

协议可用 `openai` 或 `anthropic`。每次选择一个用例。用例只在新建的
便携副本中工作，关闭程序控制、命令、Lua、删除和工作区外访问。
写入只允许 `develop` 中参数逐项相符的一次编辑。审批不符或超时会
终止该用例。缺少证据时，只有 `supervised` 可发起限定次数的复读。
退出时清理副本，验收后关闭中继并撤销令牌。

| 参数 | 判据 |
| --- | --- |
| `Codewhale`、`DSH`、`OpenCode`、`Pi`、`CodeX` | 核对全局、项目、用户指令和文件内容，下一轮无工具回忆 |
| `rules`、`vision` | 中文答复、合成密码脱敏、项目文件回退。视觉模型另验私有剪贴板生成的双色图 |
| `chain` | 单轮八次依赖读取，后一个文件名由前一个文件给出 |
| `long` | 使用 8192 上下文连续核对十二份逐行变化的日志和随机值，再回忆首轮编号，要求至少两次压缩 |
| `logs` | 按相同流程读取含重复行的日志，对照 XML 的逐行记录和发给模型的行号范围 |
| `batch` | 一次限定文件名的搜索核对 12 份日志，逐行对照文件名、行号和独立随机值 |
| `supervised` | 重复日志任务缺失证据时，由测试程序标记偏差，请求定点复读。每份文件最多一次，全程最多两次。单独记录纠正次数 |
| `paged` | 读取超过窗口容量的日志，核对首行随机值和续读位置 |
| `develop` | 修正边界判断，保留原有注释和 CRLF。核对全部字节后在空环境验证三个边界输入 |
| `portable` | 关闭后迁移程序和数据目录，保留原工作目录，核对会话标识和中文文件内容 |
| `recover`、`stop` | 在未批准编辑时强制结束私有进程，重开后手动恢复。另验停止生成、保存状态和再次提问 |

区分进程检查、服务返回和任务结果。HTTP 成功只说明请求收到响应。
核对 XML 中的工具参数、结果和文件，再与答复比较。保留失败次数，
复测使用新的随机值。不要记录密钥、原始报文、模型思考内容或真实用户文件。

## 自检模式

`yaca.exe` 内置几个自检，用于在目标机上无人值守验证。都写纯文本报告，成功返回 0。

| 命令 | 检查 |
|---|---|
| `yaca.exe --selftest-core <目录> <报告>` | 在临时目录里检查本地基础工具：中文路径、编辑、搜索、`cmd` 输出、超时终止、Lua |
| `yaca.exe --selftest-net <URL> <报告> [代理]` | 内置 HTTPS 客户端完成一次 GET |
| `yaca.exe --selftest-ui <目录>` | 默认在输出目录下新建随机命名的临时配置。捕获主窗口、各设置页、文本查看器等窗口及标签页 BMP 并逐张做布局审计，核对导引“入门 13 章 + 进阶 19 个主题”、解码 40 幅配图，报告写出 `guide chapters`、`layout issues` 和 `result=` 行 |
| `yaca.exe --lua-stdio <指令上限> [extended]` | Lua 工具的子进程入口：从标准输入读取脚本，`extended` 时开放扩展库。可直接用于在目标机上验证 sqlite、re、csv、date 等模块 |
| `yaca.exe --selftest-agent <接口> <openai\|anthropic> <目录> <报告>` | 对一个模型接口跑完整一轮：流式、工具调用、确认、回传结果 |

`--selftest-agent` 会自动批准所有操作，只能指向测试服务。

## Windows 2000 兼容设计与 XP SP3、Windows 7 SP1 逻辑验证

Windows 2000 是设计目标。GUI 和操作系统版本均设为 5.0，新增入口需运行时探测。
PE 检查不能替代系统实测。对要交付的同一份 `yaca.exe` 核对以下项目，并把结果与包摘要记入 [STATUS.md](STATUS.md)。

- MSYS2 i686 GCC 16.2.0 和 CRT 14.0.0.r777.g38da246f8 默认允许 SSE2。只给自有代码传
  `-march=i686` 仍会在启动时进入向量化的格式转换。构建从上游源码重编所用的数字、时间函数，
  在 `build/obj/nt5` 创建私有静态库和 GCC specs，仅对 LuaInstaller 子进程设置搜索路径。
  zlib 1.4 同样从源码编译。工具链升级须核对 CRT 成员、编译选项和运行库源码版本。
- `tools/nt5.lua` 用带符号的反汇编检查向量指令。例外限于运行时探测后调用的 Mbed TLS
  AES-NI 函数，以及 MinGW 自身检测 SSE 和条件恢复 MXCSR 的两条指令。
  去符号后通过 `tools/check_nt5.lua` 解析实际导入。
  `tools/nt5-imports.txt` 只列出逐项对照过的 DLL 与导出名。增加名称须先核对
  [XP SP3 导出表](https://xpdll.nirsoft.net/)和签名有效的 Windows 2000 SP4 x86
  系统文件，包括转发目标。不可从未验证的新程序直接覆盖清单。
  `tools/build.lua` 编译完自有代码就用 `nm` 按同一清单预查系统函数和 C 运行库函数，交叉编译时也一样，
  不必等到打包才发现新名称。工具链自带实现的几个 C 函数列在 `SUPPLIED`。清单外的函数用
  `GetProcAddress` 在运行时查找。
- 执行 `build/host/lua.exe test/run.lua` 和完整桌面入口。后者自动核对配套成品的导入、
  核心自检、图文界面、非便携脚本和本地模型协议。公网 HTTPS 另测，记录目标地址和状态。

- 审计最终 PE 的架构、GUI 子系统版本、导入 DLL 及符号；复核本次新增的静态和动态 API。
  构建使用 i686、msvcrt、`WINVER=0x0501` 和 `_WIN32_WINNT=0x0501`。
- 检查版本探测、RichEdit 和字体的回退路径。XP 大小的 `NONCLIENTMETRICSW`
  以消息字体字段结尾。系统消息字体查询失败时，程序再查询系统图标标题字体。
  参考 [Microsoft 的结构说明](https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-nonclientmetricsw)
  和 [RichEdit 版本表](https://learn.microsoft.com/en-us/windows/win32/controls/about-rich-edit-controls)。
- 检查 TLS 的 CryptoAPI 熵源、内置 CA 及作业对象的异常分支。XP 和 Windows 7
  每个进程只允许加入一个作业。用 `test/stop_job.lua` 验证已在作业内的
  进程停止后，嵌套的 PowerShell 没有再写入延迟标记。
  参考 [Microsoft 的作业对象说明](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects)。

## Windows PE 维护环境

程序仍为 32 位。参考 [Windows PE 的体系结构限制](https://learn.microsoft.com/windows-hardware/manufacture/desktop/winpe-intro)。
仅考虑具备 x86 执行环境、基本 Windows 图形组件和可写数据位置的映像。
`test/legacy_package.lua` 检查通用对话框、RichEdit 和 Windows 密钥保护组件不在静态导入表。
`winpe-text` 用宿主强制选择系统 EDIT，测多轮对话、中文、截断和 XML 读回。
这两项无法证明任何特定 PE 映像的驱动、网络或组件完整性。实机需单独确认启动、盘符、
手册与对话、网络、数据持久化和缺少 PowerShell 时的操作。

## Windows Server 2008 实机验证

先运行 `ssh jump`，再运行 `ssh win2008`。在独立测试目录放入发行候选程序，
核对 exe 的 SHA-256。核心、HTTPS 和两个协议的模拟服务测试使用同一份 exe。
界面自检另在交互桌面运行，核对各窗口的 BMP 的可见内容及报告。使用专用目录，
避免把已有对话标题、工作目录和连接信息带入测试截图。

通过 SSH 运行时进程在 Session 0，没有可见桌面，截图是全黑的。界面自检要放到已登录
用户的交互会话里，例如：

```bat
schtasks /Create /TN yacaui /TR "C:\yaca-test\yaca.exe --selftest-ui C:\yaca-test\ui" /SC ONCE /ST 23:59 /RU Administrator /IT /F
schtasks /Run /TN yacaui
schtasks /Delete /TN yacaui /F
```

等到 `report.txt` 写出后再删除本次创建的计划任务。检查 `welcome.bmp`、
`main.bmp`、`shells.bmp`、`approval.bmp`、`history.bmp`、`guide.bmp`、
`appearance.bmp`、`permissions.bmp`、`btw.bmp`、`options.bmp`、`priorities.bmp`、
`updates.bmp`、`about.bmp`、`connections.bmp`、
`prompts.bmp`、`viewer.bmp`、`sounds.bmp`、`lua.bmp`、`credits.bmp`、`notices.bmp`、
`markdown.bmp`、`modes.bmp`、`shortcuts.bmp`、`storage.bmp`、`marked.bmp`、
`workspace.bmp` 和 `add-workspace.bmp`，并确认报告中 `layout issues 0`。
断开桌面后，系统有时会返回有标题和边框但缺少 RichEdit 正文的图片。
自检单独检查当前页内非空只读文本的客户区，对话页避开由 yaca 绘制的左侧竖线、
引用竖线和右端时间，只看两者之间的正文。若为单色，使用该控件的
[EM_FORMATRANGE](https://learn.microsoft.com/en-us/windows/win32/controls/em-formatrange)
绘制同一可见范围并在报告中写明次数，仍为空时返回错误。含此标注的图片
可以核对文字与格式，不能据此证明显示器上的帧率或窗口遮挡情况。
在中英文界面和不同 DPI 下确认按钮文字完整、输入框可见、长路径省略正确。
`--selftest-core` 和 `--selftest-net` 在 SSH 会话里直接运行即可。

断开远程桌面后，SSH 服务账户的 RichEdit 可能仅有 10 像素的可用区域。
`test/interactive.lua` 在登录会话的独立桌面内另外运行 `test/timeline.lua`，
按显示位置展开和收起思考栏，再从消息栏打开详情。修复提示词的复制粘贴
和位图粘贴均要求非交互窗口站。具名窗口站创建被拒绝时，测试宿主向系统申请当前登录会话的
非交互窗口站，再在其上创建唯一桌面。宿主核对站名、可见标志和绑定结果。
此路径会串行化本套测试并拒绝已有内容、已有所有者或正在使用的剪贴板。
同一登录会话的非交互窗口站可由多个桌面共享，不在其上进行个人操作。普通桌面禁止访问剪贴板。

## 真实模型回合

把同一个 32 位 exe 复制到独立目录，在主窗口选择一个空工作目录，从服务预设中选择模型，或在自定义连接中填写协议、
接口地址和模型 ID。设置 Std 权限。两种协议分别创建新对话，执行以下两轮：

1. 要求模型用 `write` 创建 `proof.txt`，内容为 `YACA_OK`。在对话内选择详情，
   核对文件名和内容，返回对话后允许一次。检查文件恰为 7 字节。
2. 在工作目录的 `input.txt` 写入随机标记。消息中只给文件名，要求模型用 `read`
   读取并回答标记。核对最终回复，退出后检查 `__yaca__/CONTEXT/` 中的 XML 会话，
   确认两次工具结果的 ID 都与相应调用匹配。

记录客户端系统、exe 摘要、服务端、模型 ID、流式响应和确认次数。最近一次实机结果见
[夜间回归](OVERNIGHT-20261213.md)。

## 更新图标

改根目录的 `logo.svg` 后运行
`build/host/lua.exe tools/make_icon.lua [图标.ico [预览.png [动效.gif]]]`，
重新生成 `native/yaca.ico`。图标只含 BMP 编码的条目（16–128 px），XP 读不了 PNG
压缩的图标。两个嘴部图层由圆心不变的纵向缩放得到。图层名与几何参数同时用于图标
生成器和构建脚本生成的 `build/gen/mark.inc`。运行时直接绘制，无需 GIF 文件。

`logo.svg` 的九个圆保持自闭合标签和原有顺序，两个解析器只读这些圆。动效写在
包裹圆的 `g` 元素上，用 CSS 关键帧重现欢迎页的一圈公转、视线和两次错开的眨眼，
静止时各组都不带变换，`prefers-reduced-motion` 下停止。画布为
`viewBox="-24 -24 304 304"`：卫星中心距圆心 120、半径 28，公转外沿到 148，四边
各留 24 才不会在 GitHub 上被裁切。README 以 `:width: 171` 显示，与原先 144 的
256 画布等大。

## 文档截图与录像

验证动画时，在已登录的测试会话里创建单独的桌面，每轮使用全新的
显示宿主目录。示例中的解释器由下文的 `display` 命令生成。

```text
build\display-a1\lua.exe -e "require('yaca.test').isolate('.')" test/transitions.lua zh light 96
build\display-a2\lua.exe -e "require('yaca.test').isolate('.')" test/transitions.lua en dark 144 795
```

最后一项可指定窗口宽度。检查会移动测试窗口内的指针，测量标签选中线、
四个模式的字形和按钮宽度，并检查快速反向选择、切到后台、折叠导航和
中途关闭动画。此处不用第二个参数 `true`，独立剪贴板的窗口站在
Server 2008 上会令 `IsWindowVisible` 返回假，动画直接到达终点。
涉及剪贴板的测试仍使用自己的窗口站。

设置页也可以在 Server 2008 的隔离桌面内单独重拍。开发机执行
`lua55 tools/build.lua display`，生成带相同窗口清单、图标和资源的
`build/host/display.exe`。该解释器只作联调，发行包保持单个 GUI 程序。
目标机每轮把它复制到全新的 `build/display-<十六进制编号>/lua.exe`。
从仓库根目录启动，例子中的目录须为本轮专用。

```text
build\display-01\lua.exe -e "require('yaca.test').isolate('.',true)" test/settings_layout.lua zh light 1070x675x96 guide
build\display-02\lua.exe -e "require('yaca.test').isolate('.',true)" test/settings_layout.lua en light 1070x675x96 guide
```

`guide` 取设置区域，保留实际控件、文字和图标。断开显示后 RichEdit
若为空白，测试宿主通过控件本身的打印接口再取文字。每种语言输出十张
PNG 到各自的测试目录。检查不含私人路径和凭据、示例脚本和检查结果
可读，再复制到对应的 `docs/images` 语言目录。更新后重新构建，
运行界面自检核对导引插图。将最后一项换为 `actions` 可检查自定义
数据目录的切换、输入留存及压缩滑块连续变化后的保存，不会搬移数据。

完整图集在已登录的测试会话内生成。下面三条命令依次运行，输出目录须为空缺。
README 第 1 章写明图取自 Windows Server 2008 SP2，整套都在该机拍摄，不与其他系统的图混用。
用管理员账号的计划任务运行，`admin.png` 可以一并生成。界面或工具输出有可见变化时整套重拍。
显示缩放不是 100% 时，先执行 `set __COMPAT_LAYER=DPIUNAWARE`，让程序按 96 DPI 绘制。直接缩小高 DPI
画面会产生大量过渡色，20 幅插图因此多占约 400 KB，全部编进 `yaca.exe`。

```text
build\host\lua.exe -e "require('yaca.test').isolate('.')" test/manual_screens.lua build/out/yaca.exe stills
build\host\lua.exe -e "require('yaca.test').isolate('.')" test/manual_motion.lua build/out/yaca.exe movies
build\host\lua.exe -e "require('yaca.test').isolate('.')" test/manual_details.lua build/out/yaca.exe details
```

每种语言的 `stills` 中，`sounds.png` 放在 `docs/screens/<语言>/`，
其余 20 张放在 `docs/images/<语言>/`，由手册 `docs/manual/` 引用，编进上手导引。README 引用同一批图片。
`details` 中的 20 张补图也放到 `docs/screens/<语言>/`，供仓库和离线 HTML 阅读。
补图脚本的第三个参数是全新的示例目录，第四个参数可以单独选择
`files`、`pages`、`chat`、`actions` 或 `guide`。管理员标记截图只在测试账户
已经提升权限时生成。手册页须在最终程序上重拍，核对中英文目录与查找结果。
若输入法辅助进程占用临时目录，核对原窗口已退出后，按第四个参数分组
重拍，分别使用新输出目录。抓图使用隔离桌面，不给 `isolate` 传第二个参数。
资料页和正文插图的语言、文件和顺序由 `test/desktop.lua` 核对。
导引以 `main` 代替 `task` 录像。高 DPI 抓图按整数倍缩至 96 DPI，
收敛到 256 色后保存，控制程序体积。

测试程序使用独立副本和回环模型。常规页用示例路径替代随机临时目录的
只读标签，实际数据仍在测试副本内。静态图遇到黑块重拍整帧。提交前
检查中英文标题、正文、权限和附图，确认图中没有真实密钥和私人路径。

## 体积与自包含

C 代码以 `-fno-asynchronous-unwind-tables -fno-unwind-tables` 编译，程序为纯 C，
不需要展开表。使用 LuaInstaller 原生的 Windows 5.0 目标、节回收与 zlib 压缩，
`luai_load_bootstrap` 解压后交给 `luaL_loadbufferx` 并立即释放副本。导出的
`launcher.c` 即实际编译的源码，重链接时同样链接 `-lz`。PE 审计除禁用名单外，
拒绝任何 `_s` 结尾的导入：Windows 2000 与 XP 的 `msvcrt.dll` 不提供安全 CRT。

LuaInstaller 从引导数组和程序资源节复用重链接材料。构建脚本直接使用
已核验提交导出的源码，无需对打包器或启动器打补丁。

在目标机创建新的本地目录，执行 `yaca.exe --luainstaller-extract 目录`。
进入输出的标识目录，记录每份材料的相对路径、字节数和 SHA-256。
把材料完整带回构建机，重链接后用第二个空目录再导出，并逐文件核对。下面的 PowerShell 命令从仓库根目录
执行，`$root` 是标识目录的绝对路径，PATH 以 i686 工具链目录开头。

```powershell
$src = Join-Path $root '.luai/build'
lua55 "$src/generate-onefile-payload.lua" $root "$src/payload.inc"
gcc -Os -std=gnu11 -march=i686 -static -static-libgcc -mwindows `
  '-Wl,--major-os-version,5,--minor-os-version,0,--major-subsystem-version,5,--minor-subsystem-version,0,--gc-sections' `
  "$src/no-extract.c" "$src/application.o" "$src/module-1.a" `
  build/prefix/lib/liblua.a -lws2_32 -lole32 -luuid -lgdi32 -lcomctl32 `
  -lz -s -o "$root/yaca.exe"
```

对重链接的程序再运行核心自检、导出和清单核对。此复核产物使用完整数组，
大小不代表发行程序。常规构建不会自动导出材料。

`test/manual_motion.lua` 录制
`welcome.png` 和 `task.png` 两段 APNG，复制到 `docs/motion/<语言>/`。录像只用于
GitHub 和离线 HTML，导引解析器只收 `docs/images/` 下的图。`tools/png.lua` 的
录制器只保留上一帧，后续帧只存变化的矩形，未变的像素透明并以 OVER 叠加。
三个脚本都临时占用 `C:\YacaSample`，结束时删除，须在可抓图的桌面上依次运行。

## 检查用户文档

用户文档是 reStructuredText。改完后用 docutils 渲染一遍，不得有警告。下列选项
接近 GitHub 的处理方式：html4 输出，不处理 `include` 和 `raw`。将 docutils 命令加入
开发机的 PATH 后运行：

```sh
for f in README README-zh THIRD_PARTY_NOTICES docs/manual/zh docs/manual/en; do
    docutils --writer=html4 --halt=warning \
        --no-file-insertion --no-raw --syntax-highlight=none \
        $f.rst <临时目录>/$(basename $f).html
done
```

再打开生成的 HTML，核对 Logo、目录、表格，以及中文里的粗体、行内代码和链接
是否都被识别。推送后可用
`gh api repos/Water-Run/yaca/contents/<文件> -H "Accept: application/vnd.github.html"`
取回 GitHub 实际渲染的结果。
