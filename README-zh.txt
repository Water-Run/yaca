yaca 1.0.0
Windows 便携 AI Agent

版权所有 (C) 2026 WaterRun
依据 GNU 通用公共许可证第 3 版（GPL-3.0）发布

开发版本，尚未发布。目标资格验证待完成。
English version: README.txt


目录

  1. 简介
  2. 系统要求
  3. 安装
  4. 连接模型
  5. 使用
  6. 权限
  7. 文件
  8. 故障排除
  9. 从源码构建
  10. 许可


1. 简介

yaca 是一个通用 AI Agent，形式为传统 Windows 程序。程序只有一个
yaca.exe，从 Windows XP SP3 到 Windows 11 均可直接运行，无需安装。

将其复制到 U 盘，插到需要处理的机器上，双击即可使用。yaca 可以读取
文件、运行命令、修改系统，操作受所选权限约束。它能承担长时间的开发
工作，但更常用于现场排障修复。

特点：

  - 单文件。内置 HTTPS 与根证书，不需要 .NET、Python 或运行库。
  - 设置与对话保存在 yaca.exe 旁边的文件夹中。
  - 支持 OpenAI 兼容服务与 Anthropic 服务。
  - 写入和运行命令可逐次确认，也可按会话授权。


2. 系统要求

  操作系统    Windows XP SP3、Server 2003 或更高版本，32 位或 64 位，
              使用同一个 yaca.exe。
  网络        能直接或经 HTTP 代理访问模型服务。
  模型        支持工具调用（tool calling）的模型。


3. 安装

yaca 无需安装。将 yaca.exe 复制到任意可写入的文件夹，如 D:\yaca 或
U 盘，直接运行。不要放在 C:\Program Files 等需要管理员权限才能写入的
位置。

升级：退出 yaca，替换 yaca.exe。
卸载：删除 yaca.exe 及其旁边的 __yaca__ 文件夹。


4. 连接模型

首次运行会打开“设置 > 模型与连接”。

  协议          大多数服务和本地模型服务选 OpenAI Chat Completions；
                Anthropic 服务选 Anthropic Messages。
  接口地址      完整地址，包含 API 路径，例如
                https://api.openai.com/v1/chat/completions
  模型名称      服务商提供的模型 ID。
  API Key       本地服务没有 key 时留空。
  上下文长度    模型可接受的 token 数，默认 128000。
  最大输出      设为 0 时，OpenAI 使用服务端默认值，Anthropic 使用
                8192 个 token。
  HTTP 代理     可选，例如 127.0.0.1:7890
  超时          等待服务响应的秒数，默认 300。

点击“测试连接”，再点击“保存”。


5. 使用

窗口顶部显示工作目录，相对路径以此为准。点击“更改...”或使用
“文件 > 选择工作目录”切换。也可以在命令行中传入文件夹，或将文件夹
拖到 yaca.exe 上。

在窗口底部的输入框中输入任务。

  Enter          发送
  Shift+Enter    换行
  Esc            停止当前任务

回复实时显示。以 » 开头的灰色行是 yaca 使用的工具及其结果。

Agent 可用的工具：

  list、read、search    查看文件夹和文件
  write、edit           新建、修改文件
  rename、delete        移动、删除文件
  exec                  用 cmd.exe 运行命令
  lua                   运行 Lua 5.5 代码

对话自动保存，可通过“文件 > 打开对话”继续。对话过长时，较早的部分
会被摘要替换；“对话 > 压缩上下文”可手动执行。

工作目录中如有 AGENTS.md、CLAUDE.md 或 YACA.md，yaca 会将其作为项目
说明读入。__yaca__\AGENTS.md 对所有工作目录生效。


6. 权限

在“设置”菜单中选择权限级别。

  标准    在工作目录内可直接读取。写入、删除、运行命令以及涉及工作
          目录以外的操作，均先征求同意。默认级别。
  只读    只能读取，拒绝写入、删除和运行命令。

确认对话框提供“允许”“本次会话都允许”“拒绝”三个选项。

命令与 Lua 代码以当前用户权限运行，与用户自行启动的程序相同。yaca
会先征求同意，但不提供沙箱。批准前请看清内容。


7. 文件

  yaca.exe                程序本体。
  __yaca__\config.ini     设置，可手动编辑。
  __yaca__\sessions\      已保存的对话，每个对话一个文件。
  __yaca__\AGENTS.md      可选，对所有工作目录生效的说明。

config.ini 以明文保存 API Key。将 U 盘交给他人前请先清除。


8. 故障排除

  HTTP 401                    API Key 错误或已过期。
  HTTP 404                    接口地址缺少 API 路径，通常应以
                              /chat/completions 或 /messages 结尾。
  cannot resolve、            本机无法访问服务。检查网络，或设置
  cannot connect              HTTP 代理。
  certificate check failed    常见原因是系统时间不正确。
  模型从不使用工具            该模型不支持工具调用。


9. 从源码构建

需要：Windows、Git for Windows、MSYS2 的 mingw-w64-i686-gcc 与
mingw-w64-i686-binutils，以及一个用于启动构建的 Lua 5.5 解释器。

  lua55 tools\build.lua
  build\host\lua.exe test\run.lua

产物为 build\out\yaca.exe。开发文档位于 .develope-docs 文件夹。


10. 许可

yaca 是自由软件，依据 GNU 通用公共许可证第 3 版发布，见 LICENSE。
第三方组件见 THIRD_PARTY_NOTICES.txt。

项目主页：https://github.com/Water-Run/yaca
