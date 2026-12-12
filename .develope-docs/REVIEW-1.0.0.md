# yaca 1.0.0 源码语义复核

本页记录 2026-12-10 的源码快照，复核者为 Codex。负责人接受本次由 Codex 逐项完成语义复核，1.0.0 保持未发布。后续改动的复核范围和结果见 [STATUS.md](STATUS.md)。

## 范围和结论

共核对 42 个自有文件、554 个声明。清单包括 510 个函数或局部、匿名函数，34 个 C 原型或函数指针声明，6 个结构体、1 个枚举、2 个元表和 1 个测试类。无函数的文件核对文件头、数据和使用位置。第三方原始源码按依赖锁识别。

按声明定位相邻注释和实现，逐项比对形参、直接及透传返回值、调用方、副作用、失败分支和资源归属。下表归纳各文件的核对内容。发现的不一致已在本次工作树中修正。运行结果另见[验收记录](STATUS.md)。

验收包 SHA-256 为 `525d830ca2861e951d57d4522505ff4c5a8efe605015b5aebe83d84e80093146`，包内 exe SHA-256 为 `d8a1a05568c25e32b1ac58c327b9cc95da893e448f174dec26ed6b2964d4be92`。

## 逐文件记录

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

## 对照同一份源码

运行 `python tools/check_code_comments.py --inventory build/comment-inventory.json`。清单按文件和行号定位每个声明，含类型、可解析的名称、参数、字段和文件完整摘要。此次清单保存在 `build/yaca-qa-20261210-d8a1/comment-inventory.json`。同目录的 `review-contracts.json` 提供逐项定位、声明说明、返回值标记及直接返回语句摘录。

将文件按正斜杠相对路径升序排列，每项以 UTF-8 写入“路径、一个空格、小写文件 SHA-256、LF”。所得字节串的 SHA-256 为 `eb9fd3dea1e7b24453fbef06d724948155cf201b4bc1975e9fc43918792eeaf7`。文件变更后，可据此确定需要重查的范围。
