# 构建与验证

## 工具链

在 Windows 上构建：

| 需要 | 用途 |
|---|---|
| MSYS2 的 `mingw-w64-i686-gcc`、`mingw-w64-i686-binutils` | 32 位 msvcrt 编译器、windres、objdump、strip |
| Git for Windows | `git`、`patch`、`curl`，以及 Git Bash |
| 任意 Lua 5.5 解释器（如 `lua55`） | 启动构建脚本 |
| Python 3（辅助工具） | 用于独立窗口及网络回归、docutils、Pillow 和注释检查。构建与生成发行程序使用 Lua |

```sh
pacman -S --needed mingw-w64-i686-gcc mingw-w64-i686-binutils
```

编译器默认位置是 `C:/SoftWare/msys2/mingw32/bin`，其他位置用环境变量
`YACA_MINGW32` 指定。必须是 `i686-w64-mingw32` 目标、msvcrt 运行库。

## 构建

在仓库根目录：

```sh
lua55 tools/build.lua          # 产物 build/out/yaca.exe
lua55 tools/build.lua clean    # 清理构建产物，保留下载缓存和便携数据
```

构建脚本依次：

1. 下载并按 `tools/deps.lua` 的 SHA-256 校验 Lua、Mbed TLS、CA 证书、Expat、MD4C 和 libssh2。按标签和提交
   克隆 luainstaller。缓存在 `build/cache/`。
2. 解压并校验 `third_party/patches/` 中的 Mbed TLS 兼容补丁和 libssh2 公钥编码补丁。
   归档或补丁摘要改变时重新解压。依赖对象缓存同时核对编译器路径、版本及编译选项。
3. 编译 Lua（去掉 `lua.c`、`luac.c`），保留原版初始化代码，生成
   `build/prefix/lib/liblua.a`。原生模块、Mbed TLS、libssh2、Expat、MD4C 和 CA 证书
   单独归档为 `build/prefix/lib/libyaca.a`。
4. 用这两个静态库和 `tools/preload.c` 链接 32 位控制台解释器 `build/host/lua.exe`。
5. 通过 LuaInstaller 的静态模块、GUI、UTF-8 参数、资源和系统库接口打包 `src/main.lua`（`--file-mode no-extract`）。
6. 在 `build/obj/package/` 内 strip 并审计 PE。审计通过后安装到 `build/out/`，
   写入 `imports.txt`。打包或审计失败时可以继续使用之前的 exe。

## luainstaller 1.9 联调

常规构建和 `dist` 以最新正式版 1.9.0 为基线。每次构建核对 GitHub 最新正式标签，发现新版本先验证来源，再同步依赖锁和第三方声明。离线沿用已验证的缓存。要验证本地检出，单独运行下列命令。

```sh
lua55 tools/build.lua preview D:/Coding/luainstaller
```

`preview` 使用显式指定的源码目录，直接调用 GCC，通过公开选项注册静态模块，
编译 `native/yaca.rc`，选择 GUI、UTF-8 参数和有序链接库。产物写入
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
`build/release/v1.0.0/yaca.exe` 是唯一上传附件。目录外的
`build/release/v1.0.0.md` 是包含字节数和 SHA-256 的发布说明草稿。
发布前的核对流程见 [发行约定](RELEASE.md)。`clean` 只清理对应版本的指定产物，
不递归清理发行目录和便携数据。

离线阅读副本由 `python tools/package_release.py --manual` 生成，依赖 docutils 和 Pillow。
`build/manual/Manual/` 包含相互链接的 HTML、本地配图、CRLF 文本和许可证。
这份阅读副本与程序分开，单独复制 exe 即可运行。

## 测试

```sh
build/host/lua.exe test/run.lua
python test/http_transport.py build/out/yaca.exe
python test/agent_transport.py build/out/yaca.exe
python test/window.py build/out/yaca.exe
python test/tabs.py build/out/yaca.exe
python test/startup.py build/out/yaca.exe
python test/btw.py build/out/yaca.exe
build/host/lua.exe test/large_context.lua
build/host/lua.exe test/shells.lua
python test/ssh_loopback.py  # 仅开发机的模拟服务器需要 Paramiko
python tools/check_code_comments.py --summary-only
```

`test/startup.py` 使用临时目录验证取消、归档重建、上下文重新打开及管理员重启入口。
`test/large_context.lua` 记录磁盘字节数和目录、读取、保存的耗时，不把它当作窗口渲染时间。
`test/shells.lua` 实际运行本机安装的 PowerShell 版本。`test/ssh_loopback.py` 只测试
回环地址上的临时服务器，校验主机指纹、密码和本轮生成的 RSA PEM 密钥。

`test/run.lua` 覆盖接口报文、XML、路径、INI、URL、SSE、两种协议的流式解析和请求构造、
权限、Markdown、压缩触发、文件工具和会话存储。它在 `build/host/lua.exe` 下运行，
文件相关测试用的是真实原生函数，临时文件在 `build/test-scratch/`。其中
`test/agent_loop.lua` 用预设的模型回复驱动真实的调度、工具执行和会话读写，
覆盖审批、停止、补充指示、继续任务、重复调用、重试和单轮长任务压缩。
`test/http_transport.py` 在回环地址上用发行程序核对分块响应、传输中断、无正文状态、
普通 HTTP 代理和连接失败。`test/agent_transport.py` 在本机回环接口模拟两种协议，
核对 503 重试时工具不重放、401 不重试和不完整的流不执行工具。两个脚本均可用
Server 2008 上的 Python 2.7 运行，最后一个参数也可以指向联调产物。

`test/tabs.py` 使用两条并行回环请求，验证后台审批归属、模式与草稿隔离、权限页重新绑定、
XML 文件、窄窗口中的十个标签和批量关闭。`test/window.py` 在独立临时目录中运行便携程序，生成英文界面和两条测试会话。
它通过实际窗口检查首次启动、示例填入、草稿保留、数字输入校验、密钥显隐、定时外观、
四模式切换、拖动输入优先级、多连接排序、按标题查找、删除当前会话后退出、窄窗口布局和上手导引。只接触测试
进程及其临时文件，不连接模型。可在 Windows 11 和 Server 2008 的 SSH 会话中运行。

`test/btw.py` 分别在两个协议下保持主回复未完成，在同一进程里发起随问。
核对独立停止、工具请求拒绝、查看部分主回复、保留主任务和会话文件隔离。
测试只使用回环服务和临时工作目录。

## 自检模式

`yaca.exe` 内置几个自检，用于在目标机上无人值守验证。都写纯文本报告，成功返回 0。

| 命令 | 检查 |
|---|---|
| `yaca.exe --selftest-core <目录> <报告>` | 在临时目录里检查本地基础工具：中文路径、编辑、搜索、`cmd` 输出、超时终止、Lua |
| `yaca.exe --selftest-net <URL> <报告> [代理]` | 内置 HTTPS 客户端完成一次 GET |
| `yaca.exe --selftest-ui <目录>` | 捕获 16 张原生窗口及标签页 BMP 并写出报告 |
| `yaca.exe --selftest-agent <接口> <openai\|anthropic> <目录> <报告>` | 对一个模型接口跑完整一轮：流式、工具调用、确认、回传结果 |

`--selftest-agent` 会自动批准所有操作，只能指向测试服务。

## XP SP3 和 Windows 7 SP1 逻辑验证

对要交付的同一份 `yaca.exe` 核对以下项目，并把结果与包摘要记入 [STATUS.md](STATUS.md)。

- 审计最终 PE 的架构、GUI 子系统版本、导入 DLL 及符号；复核本次新增的静态和动态 API。
  构建使用 i686、msvcrt、`WINVER=0x0501` 和 `_WIN32_WINNT=0x0501`。
- 检查版本探测、RichEdit 和字体的回退路径。XP 大小的 `NONCLIENTMETRICSW`
  以消息字体字段结尾。系统消息字体查询失败时，程序再查询系统图标标题字体。
  参考 [Microsoft 的结构说明](https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-nonclientmetricsw)
  和 [RichEdit 版本表](https://learn.microsoft.com/en-us/windows/win32/controls/about-rich-edit-controls)。
- 检查 TLS 的 CryptoAPI 熵源、内置 CA 及作业对象的异常分支。XP 和 Windows 7
  每个进程只允许加入一个作业。子进程已属于不可嵌套作业时，取消回退为终止直接子进程。
  参考 [Microsoft 的作业对象说明](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects)。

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
`main.bmp`、`settings.bmp`、`approval.bmp`、`history.bmp`、`guide.bmp`、
`appearance.bmp`、`permissions.bmp`、`btw.bmp`、`options.bmp`、`priorities.bmp`、
`updates.bmp`、`about.bmp`、`connections.bmp`、`ssh.bmp` 和 `markdown.bmp`。
在中英文界面和不同 DPI 下确认按钮文字完整、输入框可见、长路径省略正确。
`--selftest-core` 和 `--selftest-net` 在 SSH 会话里直接运行即可。

## 真实模型回合

把同一个 32 位 exe 复制到独立目录，在主窗口选择一个空工作目录，设置协议、完整接口地址、
模型 ID 和标准权限。两种协议分别创建新对话，执行以下两轮：

1. 要求模型用 `write` 创建 `proof.txt`，内容为 `YACA_OK`。核对确认框里的文件名和
   内容，允许一次。模型答复后，检查文件恰为 7 字节。
2. 在工作目录的 `input.txt` 写入随机标记。消息中只给文件名，要求模型用 `read`
   读取并回答标记。核对最终回复，退出后检查 `__yaca__/CONTEXT/` 中的 XML 会话，
   确认两次工具结果的 ID 都与相应调用匹配。

记录客户端系统、exe 摘要、服务端、模型 ID、流式响应和确认次数。最近一次实机结果见
[STATUS.md](STATUS.md#真实模型回合2026-12-10)。

## 更新图标

改根目录的 `logo.svg` 后运行 `python tools/make_icon.py [预览.png [动效.gif]]`，
重新生成 `native/yaca.ico`。图标只含 BMP 编码的条目（16–128 px），XP 读不了 PNG
压缩的图标。两个嘴部图层由圆心不变的纵向缩放得到。图层名与几何参数同时用于图标
生成器和构建脚本生成的 `build/gen/mark.inc`。运行时直接绘制，无需 GIF 文件。

## 检查用户文档

用户文档是 reStructuredText。改完后用 docutils 渲染一遍，不得有警告。下列选项
接近 GitHub 的处理方式：html4 输出，不处理 `include` 和 `raw`。docutils 装在
仓库外的虚拟环境即可：

```sh
<venv>/Scripts/python -m pip install docutils
for f in README README-zh THIRD_PARTY_NOTICES; do
    <venv>/Scripts/python -m docutils --writer=html4 --halt=warning \
        --no-file-insertion --no-raw --syntax-highlight=none \
        $f.rst <临时目录>/$f.html
done
```

再打开生成的 HTML，核对 Logo、目录、表格，以及中文里的粗体、行内代码和链接
是否都被识别。推送后可用
`gh api repos/Water-Run/yaca/contents/<文件> -H "Accept: application/vnd.github.html"`
取回 GitHub 实际渲染的结果。
