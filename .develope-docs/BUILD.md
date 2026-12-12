# 构建与验证

## 工具链

在 Windows 上构建：

| 需要 | 用途 |
|---|---|
| MSYS2 的 `mingw-w64-i686-gcc`、`mingw-w64-i686-binutils` | 32 位 msvcrt 编译器、windres、objdump、strip |
| Git for Windows | `git`、`patch`、`curl`，以及 Git Bash |
| 任意 Lua 5.5 解释器（如 `lua55`） | 启动构建脚本 |
| Python 3 | 发行打包使用标准库；注释检查需安装 `tools/comment_check_requirements.txt`，生成图标需 Pillow |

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

1. 下载并按 `tools/deps.lua` 的 SHA-256 校验 Lua、Mbed TLS、CA 证书；按标签和提交
   克隆 luainstaller。缓存在 `build/cache/`。
2. 解压，对 Mbed TLS 应用 `third_party/patches/mbedtls-3.6.7-winxp.patch`（校验摘要）。
   归档或补丁摘要改变时重新解压。依赖对象缓存同时核对编译器路径、版本及编译选项。
3. 编译 Lua（去掉 `lua.c`、`luac.c`），保留原版初始化代码，生成
   `build/prefix/lib/liblua.a`。原生模块、Mbed TLS 和生成的 CA 证书源文件
   单独归档为 `build/prefix/lib/libyaca.a`。
4. 用这两个静态库和 `tools/preload.c` 链接 32 位控制台解释器 `build/host/lua.exe`。
5. 编译资源，生成编译器包装，用 luainstaller 打包 `src/main.lua`（`--file-mode no-extract`）。
6. 在 `build/obj/package/` 内 strip 并审计 PE。审计通过后安装到 `build/out/`，
   写入 `imports.txt`。打包或审计失败时可以继续使用之前的 exe。

## luainstaller 1.9 联调

常规构建和 `dist` 只使用锁定的 1.8.5。要验证本地的 1.9 源码，单独运行：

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

该命令先构建并审计本次的可执行文件，再用 Python 3 标准库生成
`build/out/yaca-1.0.0-win32.zip`。ZIP 根目录包含 `yaca.exe`、`README.txt`、
`README-zh.txt`、`LICENSE` 和 `THIRD_PARTY_NOTICES.txt`。三份 `.txt` 由仓库中
同名的 `.rst` 改名而来，文档之间的互链改写为包内文件名；这三份文档和 `LICENSE`
统一转为 CRLF，旧版记事本才能正常分行。`yaca.exe` 原样放入。包名取自两份 README
首行 `yaca x.y.z` 中的版本，两者不一致时不打包。普通构建和打包都保留输出目录里的 `__yaca__`。
`clean` 在输出目录中只移除 `yaca.exe`、`imports.txt` 和当前版本的发行 ZIP。

## 测试

```sh
build/host/lua.exe test/run.lua
python test/http_transport.py build/out/yaca.exe
python test/agent_transport.py build/out/yaca.exe
python tools/check_code_comments.py --summary-only
```

`test/run.lua` 覆盖 JSON、路径、INI、URL、SSE、两种协议的流式解析和请求构造、
权限、Markdown、压缩触发、文件工具和会话存储。它在 `build/host/lua.exe` 下运行，
文件相关测试用的是真实原生函数，临时文件在 `build/test-scratch/`。其中
`test/agent_loop.lua` 用预设的模型回复驱动真实的调度、工具执行和会话读写，
覆盖审批、停止、补充指示、继续任务、重复调用、重试和单轮长任务压缩。
`test/http_transport.py` 在回环地址上用发行程序核对分块响应、传输中断、无正文状态、
普通 HTTP 代理和连接失败。`test/agent_transport.py` 在本机回环接口模拟两种协议，
核对 503 重试时工具不重放、401 不重试和不完整的流不执行工具。两个脚本均可用
Server 2008 上的 Python 2.7 运行，最后一个参数也可以指向联调产物。

## 自检模式

`yaca.exe` 内置几个自检，用于在目标机上无人值守验证。都写纯文本报告，成功返回 0。

| 命令 | 检查 |
|---|---|
| `yaca.exe --selftest-core <目录> <报告>` | 在临时目录里运行全部工具：中文路径、编辑、搜索、`cmd` 输出、超时终止、Lua |
| `yaca.exe --selftest-net <URL> <报告> [代理]` | 内置 HTTPS 客户端完成一次 GET |
| `yaca.exe --selftest-ui <目录>` | 渲染主窗口、设置和确认对话框，保存为 BMP |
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

先运行 `ssh jump`，再运行 `ssh win2008`。在独立测试目录解压发行 ZIP，
核对 ZIP 和 exe 的 SHA-256。核心、HTTPS 以及两个协议的模拟服务测试均使用解压出的 exe。
界面自检另在交互桌面运行，核对三张 BMP 的可见内容及报告。

通过 SSH 运行时进程在 Session 0，没有可见桌面，截图是全黑的。界面自检要放到已登录
用户的交互会话里，例如：

```bat
schtasks /Create /TN yacaui /TR "C:\yaca-test\yaca.exe --selftest-ui C:\yaca-test\ui" /SC ONCE /ST 23:59 /RU Administrator /IT /F
schtasks /Run /TN yacaui
schtasks /Delete /TN yacaui /F
```

`--selftest-core` 和 `--selftest-net` 在 SSH 会话里直接运行即可。

## 真实模型回合

将同一份便携包解压到独立目录，在主窗口选择一个空工作目录，设置协议、完整接口地址、
模型 ID 和标准权限。两种协议分别创建新对话，执行以下两轮：

1. 要求模型用 `write` 创建 `proof.txt`，内容为 `YACA_OK`。核对确认框里的文件名和
   内容，允许一次。模型答复后，检查文件恰为 7 字节。
2. 在工作目录的 `input.txt` 写入随机标记。消息中只给文件名，要求模型用 `read`
   读取并回答标记。核对最终回复，退出后检查 `__yaca__/sessions/` 中的会话，
   确认两次工具结果的 ID 都与相应调用匹配。

记录客户端系统、exe 摘要、服务端、模型 ID、流式响应和确认次数。最近一次实机结果见
[STATUS.md](STATUS.md#真实模型回合2026-12-10)。

## 更新图标

改根目录的 `logo.svg` 后运行 `python tools/make_icon.py [预览.png]`，重新生成
`native/yaca.ico`。图标只含 BMP 编码的条目（16–128 px），XP 读不了 PNG 压缩的图标。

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
