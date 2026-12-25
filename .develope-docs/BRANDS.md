# 模型服务图标

关于和更新入口使用 [GitHub 官方 SVG](https://github.githubassets.com/favicons/favicon.svg)。
原件为 `third_party/brands/github.svg`。构建脚本将单条闭合三次曲线转成紧凑坐标表，
GDI 按当前 DPI 绘制。PNG 仅用于手册中的完整实机截图。

2026-12-12 核对。图标取自各服务的官网、应用或文档站，只用于辨认连接。
保留原配色。ICO 包含 16、24、32 和 48 像素的 32 位 DIB，前十项另含 20 像素。
下表按预设顺序列出原图地址和打包后 ICO 的 SHA-256。商标归属见第三方声明。

| 资源 | 来源 | ICO 校验值 |
|---|---|---|
| 201 | [deepseek](https://www.deepseek.com/favicon.ico) | `d9d7e8d4176ace86875c99bbdc76eaae2212bf5f126d141060bc71f69c488cef` |
| 202 | [mimo](https://mimo.mi.com/platform/favicon.png) | `66d2abb8bac43c7e421b25af8cd823ad464820902258a90ed138d22d52fc4baa` |
| 203 | [gpt](https://chatgpt.com/cdn/assets/startup-v2/optimized/assets/favicon-180x180.9e0103ce69.png) | `e4532aa4a53de97d16c8a954238f16296a838e378e949bd1fe50c95b2eecc80d` |
| 204 | [claude](https://claude.com/icon.png) | `fd17f57599b5adc5ee0d5a6591a90e99f7f639476d431a17b779aa02496255ee` |
| 205 | [gemini](https://www.gstatic.com/lamda/images/gemini_sparkle_4g_512_lt_f94943af3be039176192d.png) | `c11d995f3d4815c1a931c6e32894e700f234ac0790e0ab0337804be5fce112f3` |
| 206 | [grok](https://docs.grok.com/_next/static/media/apple-icon.1s206x1rxqscq.png?dpl=377a465846ff7957e54386e8d971a43542d66586) | `991f28cf1849df91dcb71c5192819cc89b6c5339f774a6d993130c21f981530a` |
| 207 | [minimax](https://platform.minimax.cn/docs/mintlify-assets/_mintlify/favicons/minimax-zh/DMz0Zpj7JInghPSs/_generated/favicon/android-chrome-192x192.png) | `3665b5d5880b409f5df7a5bd159f74548946477a4da31a5092345a41b91563ed` |
| 208 | [glm](https://bigmodel.cn/static/images/favicon.png) | `1a858be78145ed92d8af23f0b7f64a6ece8351403104d833501d3ffcf5db8221` |
| 209 | [qwen](https://qwen.ai/favicon.ico) | `17d928793ae7fa1be30497e0c1327c0acd18cd274a4ba4830823598b9b72e6ec` |
| 210 | [kimi](https://www.kimi.com/favicon-light.ico) | `05a32734f8c1d77df4dfce03345b8528d340de85b33b0abf4b0fa2454c53981d` |
| 211 | [Poe](https://psc2.cf2.poecdn.net/assets/favicon.svg) | `a93401185d3a9f055f0ae5de8a32b5ad40d0888fe9c9c39cb445032de1a6276c` |
| 212 | [阿里云百炼](https://img.alicdn.com/imgextra/i1/O1CN01Es0c28049TL083Vo_!!6000000002263-2-tps-64-64.png) | `fef431b532255d48f5af8d730ce3bfbe32612a062dfabe672af2c93f6bb03d3e` |

## 致谢标志

2026-12-13 逐项核对致谢项目的官方标志及其使用条款。只有条款明确允许展示的
两项放入 `docs/credits/`，编为资源 601、602，用于项目致谢页和 README 第 13 章。
两者均未改动图形：Lua 为官方 GIF 的无损 PNG；MinGW-w64 按官方 SVG 的八个方块
几何光栅化为 256 像素 PNG。署名写在致谢页、README 和第三方声明中。

| 资源 | 原件 | 条款 | 原件 SHA-256 |
|---|---|---|---|
| 601 | [lua-logo.gif](https://www.lua.org/images/lua-logo.gif) | [Lua 标志条款](https://www.lua.org/images/)，不得修改，须注明 © 1998 Lua.org 与设计者 | `9c3a3208ef05e12110f9b7b491cef676e650e4ebf3d36c4414268666bcc95d8a` |
| 602 | [logo.svg](https://www.mingw-w64.org/logo.svg) | [CC BY-SA 4.0](https://github.com/mingw-w64/mingw-w64.github.io/blob/HEAD/LICENSE.md)，作者 Dave Gauer | `35a34070d258d7f89702a59968f84daa6dc1815a263223c6c74adad6c0bfa328` |

其余项目以文字致谢：LuaInstaller、Mbed TLS、Expat、MD4C、libarchive 没有官方标志；
Claude Code、OpenAI Codex、IBM Carbon 与 Windows 标志须事先授权；zlib、
DeepSeek Harness 和 Mozilla 未给出适用于致谢列表的条款；Codewhale、OpenCode、Pi
未明确授权致谢用途。条款变化后再评估。

## 模型预设核对

新增渠道卡片使用小写代表型号。发往服务端的标识取自相应连接。
以下是 2026-12-25 核对时的参考页。列表供手工选取，账号及地域可用性以服务商为准。

| 渠道 | 默认请求标识与参考页 |
|---|---|
| DeepSeek | [deepseek-flash](https://api-docs.deepseek.com/)，代表型号显示为 deepseek-v4.1-flash |
| MiMo | [mimo-v2.6-pro](https://mimo.mi.com/docs/quick-start/model) |
| GPT | [gpt-6.3-astra](https://developers.openai.com/api/docs/models/gpt-6.3-astra) |
| Claude | [claude-opus-5-6](https://platform.claude.com/docs/en/models/opus-5-6/overview)，要求服务端保留数据 30 天 |
| Gemini | [gemini-4-neon](https://docs.cloud.google.com/gemini/platform/models/gemini/4-neon) |
| Grok | [grok-4.7](https://docs.x.ai/developers/models/grok-4.7) |
| MiniMax | [MiniMax-M4](https://www.minimax.io/blog/m4) |
| GLM | [glm-5.4](https://docs.bigmodel.cn/cn/guide/start/model-overview) |
| Qwen | [qwen4-max](https://help.aliyun.com/zh/model-studio/models) |
| Kimi | [kimi-k3.1-pro](https://huggingface.co/moonshotai/Kimi-K3.1-Pro) |
| Poe | [claude-sonnet-5.5](https://api.poe.com/v1/models)，核对每个机器人的工具支持、[接口和参数](https://creator.poe.com/docs/external-applications/openai-compatible-api) |
| 阿里云百炼 | [deepseek-v4.1-flash-1214](https://help.aliyun.com/zh/model-studio/deepseek-api)，使用[北京地域接口](https://help.aliyun.com/zh/model-studio/base-url) |

Kimi 的开放平台与 Kimi Code 是两套服务，密钥和地址都不通用，型号标识也不同。`catalog.coding` 列出 Kimi Code 的
七个标识，选中后改用 `api.kimi.com/coding/v1` 或 `api.kimi.ai/coding/v1`。
[K3.2 Flash](https://www.kimi.com/code/docs/) 目前只在 Kimi Code 中以 `k3.2-flash` 提供，开放平台的
[文档](https://platform.kimi.com/docs/)注明 `kimi-k3.2-flash` 暂未上线，所以没有放进开放平台的列表。

思考参数按各家文档核对。以下型号不能关闭思考，发送关闭开关会被拒绝，因此默认档位不带任何思考字段：

| 型号 | 可选档位 | 参考页 |
|---|---|---|
| GLM 5.3 及以上 | low、high、max | [思考模式](https://docs.bigmodel.cn/cn/guide/capabilities/thinking-mode) |
| MiniMax M3.1、M4 | low、medium、high、xhigh、max | [OpenAI 兼容接口](https://platform.minimax.io/docs/api-reference/text-openai-api) |
| Kimi K3 系列 | low、high、max | [模型配置](https://www.kimi.com/code/docs/) |

Poe 的离线列表用 `tools/poe_catalog.lua` 从公开的 `/v1/models` 生成，核对日期写在 `poe.lua` 文件头。
