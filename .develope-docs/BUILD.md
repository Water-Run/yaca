# 构建与验证

## 工具链

在 Windows 上构建：

| 需要 | 用途 |
|---|---|
| MSYS2 的 `mingw-w64-i686-gcc`、`mingw-w64-i686-binutils` | 32 位 msvcrt 编译器、windres、objdump、strip |
| Git for Windows | `git`、`patch`、`curl`，以及 Git Bash |
| 任意 Lua 5.5 解释器（如 `lua55`） | 启动构建脚本 |
| Python 3 与 `tools/comment_check_requirements.txt`、Pillow | 注释检查；重新生成图标时用 |

```sh
pacman -S --needed mingw-w64-i686-gcc mingw-w64-i686-binutils
```

编译器默认位置是 `C:/SoftWare/msys2/mingw32/bin`，其他位置用环境变量
`YACA_MINGW32` 指定。必须是 `i686-w64-mingw32` 目标、msvcrt 运行库。

## 构建

在仓库根目录：

```sh
lua55 tools/build.lua          # 产物 build/out/yaca.exe
lua55 tools/build.lua clean    # 清理输出，保留下载缓存
```

构建脚本依次：

1. 下载并按 `tools/deps.lua` 的 SHA-256 校验 Lua、Mbed TLS、CA 证书；按标签和提交
   克隆 luainstaller。缓存在 `build/cache/`。
2. 解压，对 Mbed TLS 应用 `third_party/patches/mbedtls-3.6.7-winxp.patch`（校验摘要）。
3. 编译 Lua（去掉 `lua.c`、`luac.c`、`linit.c`）、Mbed TLS、`native/*.c` 和生成的
   CA 证书源文件，归档为 `build/prefix/lib/liblua.a`。
4. 用同一个库链接 32 位控制台解释器 `build/host/lua.exe`。
5. 编译资源，生成编译器包装，用 luainstaller 打包 `src/main.lua`（`--file-mode no-extract`）。
6. strip，并审计 PE（见 [ARCHITECTURE.md](ARCHITECTURE.md#兼容性约束)），
   导入表写到 `build/out/imports.txt`。

## 测试

```sh
build/host/lua.exe test/run.lua
python tools/check_code_comments.py --summary-only
```

`test/run.lua` 覆盖 JSON、路径、INI、URL、SSE、两种协议的流式解析和请求构造、
权限、Markdown、压缩触发、文件工具和会话存储。它在 `build/host/lua.exe` 下运行，
文件相关测试用的是真实原生函数，临时文件在 `build/test-scratch/`。

## 自检模式

`yaca.exe` 内置几个自检，用于在目标机上无人值守验证。都写纯文本报告，成功返回 0。

| 命令 | 检查 |
|---|---|
| `yaca.exe --selftest-core <目录> <报告>` | 在临时目录里运行全部工具：中文路径、编辑、搜索、`cmd` 输出、超时终止、Lua |
| `yaca.exe --selftest-net <URL> <报告> [代理]` | 内置 HTTPS 客户端完成一次 GET |
| `yaca.exe --selftest-ui <目录>` | 渲染主窗口、设置和确认对话框，保存为 BMP |
| `yaca.exe --selftest-agent <接口> <openai\|anthropic> <目录> <报告>` | 对一个模型接口跑完整一轮：流式、工具调用、确认、回传结果 |

`--selftest-agent` 会自动批准所有操作，只能指向测试服务。

## 在目标机上验证

通过 SSH 运行时进程在 Session 0，没有可见桌面，截图是全黑的。界面自检要放到已登录
用户的交互会话里，例如：

```bat
schtasks /Create /TN yacaui /TR "C:\yaca-test\yaca.exe --selftest-ui C:\yaca-test\ui" /SC ONCE /ST 23:59 /RU Administrator /IT /F
schtasks /Run /TN yacaui
schtasks /Delete /TN yacaui /F
```

`--selftest-core` 和 `--selftest-net` 在 SSH 会话里直接运行即可。

## 更新图标

改 `assets/logo.svg` 后运行 `python tools/make_icon.py [预览.png]`，重新生成
`native/yaca.ico`。图标只含 BMP 编码的条目（16–128 px），XP 读不了 PNG 压缩的图标。
