# yaca 1.0.0 功能分支与验收

2026-12-15 从 `375c8e1` 开始。按用户要完成的工作划分 8 组、52 条分支。
菜单、命令、快捷键和模型操作进入同一功能时合并列出。先清点入口，再核对
正常操作、限制、取消、失败与重开。右列为检查位置或用例，不能据此认定通过。
运行记录按节点写在表后，环境和程序摘要见 [STATUS.md](STATUS.md)。

## 一、启动、桌面和输入

| 编号 | 功能及检查点 | 入口和用例 |
| --- | --- | --- |
| 01 | 单实例、重复启动转交目录、文件、设置页，前台恢复 | app、surface |
| 02 | 托盘、最小化、关闭、退出询问、管理员重启、忙时和未保存保护 | app、guards、window |
| 03 | 多标签选择、移动、关闭、溢出、键盘切换，切页时各自保存草稿 | tabs、tasks、workflow |
| 04 | 最近、标记与工作树，新增和移动工作目录、折叠、排序、分隔条 | navigation、bookmarks、surface |
| 05 | 复制、粘贴、剪切、撤销、查找、选择、命令符、别名、补全、转义 | commands、typing、desktop |
| 06 | 输入优先级、换行、发送、运行中引导、插入、排队和退回草稿 | window、tasks、checkpoints |
| 07 | 图片选择、拖入、粘贴、预览、移除、协议转换、失败重发 | images、attachments、pictures、clipboard |
| 08 | 设置页切换、布局、滚动、数字范围、重置、延迟保存和重启提示 | preferences、dialogs、inputs、roundtrip |

## 二、模型和网络

| 编号 | 功能及检查点 | 入口和用例 |
| --- | --- | --- |
| 09 | 渠道预设、地区与自定义名称、模型目录筛选、排序、默认与会话选择 | catalog、providers、geometry |
| 10 | 协议与 URL 补全、超时、代理、上下文、输出上限、思考等级 | config、probe、providers |
| 11 | 密钥显示、当前用户保护、密码加密、取消解锁、拒绝泄露 | secret、protected、gateways |
| 12 | 连接测试、所选连接详情和临时对话，关闭后不污染正式会话 | probe、trial |
| 13 | HTTP 与 TLS、SSE 分包、整包 JSON、网络中断、退避、停止 | http、net.c、transport、gateways |
| 14 | Chat Completions 和 Messages、流式推理、工具参数、完成原因和用量 | model、providers、protocol_cases |

## 三、Agent 回合和协作

| 编号 | 功能及检查点 | 入口和用例 |
| --- | --- | --- |
| 15 | 首次提交、工具循环、步数上限、输出截断、暂停、重试、继续 | loop、agent_loop、gateways |
| 16 | 同批工具的顺序、配对、占位、重复调用、取消和失败保存 | history、agent_loop、checkpoints |
| 17 | 自动和手动压缩、首条任务、原始事实、摘要预算和长程回忆 | compact、large_context、scenarios |
| 18 | 五种提示词风格、常驻规则、全局及项目指令、User 补充说明 | prompt、desktop、scenarios |
| 19 | 随问、打开与取消、独立历史、上下文范围、主任务并发 | btw、question、sideview、tasks |
| 20 | 子代理总开关、五档积极性、手动命令与模型委派、并发数 | delegate、subagents、scenarios |
| 21 | 子任务权限、动态收紧、单停和全停、右侧详情、主对话汇报和恢复 | loop、subagents、agent_loop |

## 四、权限和应用控制

| 编号 | 功能及检查点 | 入口和用例 |
| --- | --- | --- |
| 22 | Std、Readonly、Yolo、User，默认和排序、五项能力、工作目录和链接 | permission、run、agent_loop |
| 23 | 独立审批、倒计时、拒绝、人工确认、目标改变和指令失效 | approval、review、inline |
| 24 | 应用控制的关闭、只读和控制三档，状态、命令、标签、导航和页面 | control、operations、control_targets |
| 25 | 模型调整配置、切换权限、连接、远程服务和读取限制 | control、control_targets、desktop |
| 26 | 命令行帮助、版本、状态、JSON、命令筛选、指定页面和数据位置 | main、cli、datadir |

## 五、文件和执行环境

| 编号 | 功能及检查点 | 入口和用例 |
| --- | --- | --- |
| 27 | 列目录、通配符、文本搜索、Lua 模式、二进制跳过和上限 | tools、fsx、run |
| 28 | 分页读取、行号、编码、跨块换行、重复行与多文件预算 | tools、document_tools、scenarios |
| 29 | 新建、覆盖、精确编辑、批量替换、保留编码和换行，失败不覆盖 | documents、document_tools、scenarios |
| 30 | 文件与目录移动、重命名、删除、覆盖保护及数据目录隔离 | tools、permission、selftest-core |
| 31 | CMD、PowerShell、pwsh 探测、排序、参数、输出、停止、超时 | tools、proc.c、shells、stop |
| 32 | 手动终端的持久会话、工作目录、编码、解释器切换、关闭 | runtime、terminal |
| 33 | Lua 编辑、语法检查、执行、预算、扩展库开关和独立子进程 | runtime、studio、scriptlib |
| 34 | Lua 文本、路径、编码、压缩、哈希、格式化、差异、匹配和解析库 | scriptlib、desktop、run |
| 35 | Lua 数据库、归档、PE、系统信息、网络、日期等辅助能力 | scriptlib、scriptlib_sys.c、run |
| 36 | SSH 客户端、别名、主机指纹、密钥和会话口令，RDP 启动与登录边界 | ssh、remote、workflow |
| 37 | 临时 SSH 服务、监听、停止、可用性与防火墙状态 | sshd、sshserver |

## 六、阅读器和辅助工具

| 编号 | 功能及检查点 | 入口和用例 |
| --- | --- | --- |
| 38 | 对话正文、Markdown 格式、思考折叠、代码复制、长回复跟随和选区 | window、markdown、scroll、codecopy |
| 39 | 时间轴、日历与时钟、最后回复、XML 大小、令牌和速度统计 | timeline、surface |
| 40 | Markdown 文件、原文切换、缩放、答复预览、文本查看器和分页 | reader、viewer、reader 测试 |
| 41 | 本地 Git 仓库、分支、提交历史及不可读仓库 | git、studio |
| 42 | 压缩包浏览、格式识别、成员限制、只向新目录提取及取消 | archive、extract、codecs |

## 七、持久化和恢复

| 编号 | 功能及检查点 | 入口和用例 |
| --- | --- | --- |
| 43 | 便携、本机、自定义、单次数据目录、迁移、归档和恢复出厂 | datadir、config、window |
| 44 | INI 解析、合法值、重复项、重载、注释保留和写入冲突 | ini、config、desktop |
| 45 | XML 结构、任务和工具结果、子代理、代次、原子保存、损坏处理 | context、parameters、sessions、recovery |
| 46 | 历史索引、筛选、标记、重命名、重开、删除及工作目录登记 | sessions、workflow、bookmarks |
| 47 | 手动与自动备份、状态核对、批量筛选和恢复、路径冲突 | backup、storage、catalog |
| 48 | 运行日志、轮换、隐私、故障诊断和修复草稿 | log、recovery、desktop |

## 八、外观、帮助与交付

| 编号 | 功能及检查点 | 入口和用例 |
| --- | --- | --- |
| 49 | 明暗主题、定时切换、高对比、缩放、字体、拖动重绘、DPI 和 GDI | appearance、display、interaction、soak |
| 50 | 主任务与随问卫星、提示音、音量、试听和事件开关 | motion、orbits、sounds、surface |
| 51 | 双语导引、参考、快捷键、许可与致谢、版本和更新检查 | handbook、advanced、updates、selftest-ui |
| 52 | 32 位单文件、体积、系统导入、免解包、重链接材料、发行文档 | build、relink、package_release |

## 验收记录

各项以实际运行的版本和环境为准。真实模型只接收隔离数据；判断完成要核对
工具结果、文件与会话，不能把一次 HTTP 成功计为任务通过。外部服务、真实硬件
或交互登录等条件不具备时，注明替代检查及其范围。
