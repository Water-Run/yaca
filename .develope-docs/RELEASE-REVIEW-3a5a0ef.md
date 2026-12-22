<!--
Author: WaterRun
Date: 2026-12-22
File: RELEASE-REVIEW-3a5a0ef.md
Description: 记录 yaca 1.0 候选程序和独立复建程序的发布阻塞项、复现条件与验收证据。
-->

# yaca 1.0 发布前审查

本文记录修复前的基线。修复和新候选的验收结果见[当前状态](STATUS.md)。

2026-12-22，审查提交 `3a5a0ef9ab6ce4d7634a847249d67845c5f6805e`。**建议暂缓发布。**
整组移除可能误删替换后的对话，手动备份可能把未选中的对话写入备份目录。
两项操作的成功日志都可能记错编号。另有数据目录切换和空白标签两项问题。
本轮只做审查和记录，使用隔离目录、合成对话及回环接口，未改产品或发布程序。

## 1. P1　移除工作目录会误删同名替换件，重新定位也会移错

在成品 **Workspaces** 中选择仅有一段已保存对话的目录，点击 **Remove workspace**。
确认框打开后，测试宿主把原 XML 移出镜像，在原处通过会话接口新建相同标题的另一段对话。
两份 XML 均为 449 字节，文件身份和对话编号不同。将新文件的最后写入时间设为原值，再确认。

| 候选程序上的操作 | 确认后的实际结果 |
| --- | --- |
| 对照，未换文件 | 删除所选 XML，日志编号正确 |
| 整组移除，替换后时间不同 | 提示工作目录变化，新 XML 保留，没有删除日志 |
| 单条删除，替换后时间相同 | 提示版本冲突，新 XML 保留，没有删除日志 |
| 整组移除，替换后时间相同 | 新对话 `80826BBF4B3A671C` 被删，`deleted` 记录原编号 `344B6BAC0174A2AD` |
| 重新定位，替换后时间相同 | 宿主调用 `sessions.relocate` 返回成功，移到新目录的是替换件 |

[确认框](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/app.lua#L2172)直接使用目录列表。
[存储层](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/sessions.lua#L325)只比对路径、最后写入时间、大小和数量。
`selected` 中的编号用于清理改名暂存文件，普通 XML 在[文件锁内](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/sessions.lua#L357)
直接改名，未核对所选对象。随后[日志](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/app.lua#L2190)仍取原列表项。
这个场景在用户确认前完成了替换，与旧系统最后一步按路径删除的时间窗口无关。

建议对整组移除和重新定位共用一份只含已保存记录的确认清单，绑定文件身份、编号、代次及内容摘要。
在移动或清理任何文件前核对整个集合，在文件锁内复核实际操作对象。发生冲突时保留原件、标记和替换件，
刷新列表并禁止写成功日志。回归再覆盖多文件中最后一项变化、原地等长改写和损坏 XML。
证据见 `group.log` 和 `rebuild-group.log`。

## 2. P1　手动备份队列会复制未选中的新对话

关闭自动备份，在 **Backup and logs** 选中当时仅有的两段对话，点击 **Back up selected**。
用临时锁文件让第一份备份短暂等待。第二份还在队列里时，通过测试宿主把它改名，再以原名创建内容不同的第三段对话。
移除测试锁后，读回两个备份文件，逐字节核对并检查 `synced` 日志。没有还原写入时间。

| 对象 | 选中及日志里的编号 | 实际写入的编号 | 字节数 |
| --- | --- | --- | --- |
| 候选，不换文件 | `90B248A9CF500DFB` | `90B248A9CF500DFB` | 455 |
| 候选，排队中换文件 | `CCDA3D4231169A4B` | **`54C91E101E3A5E8B`** | 480 |
| 独立复建，排队中换文件 | `FA0F82C01F9856BF` | **`58E8B10980FD1B1E`** | 480 |

两次替换后，副本内容都与新对话完全相同。用户选中的原对话仍在改名后的位置。
如果用户指定了共享备份目录，目录的其他读者可能因此看到未选中的内容。本次只写了本地隔离目录。

[备份页](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/ui/storage.lua#L261)在入队前刷新列表。
[队列](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/backup.lua#L103)出队时根据旧路径启动工作线程，未传入预期编号。
[原生复制](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/native/backup.c#L214)核对的是执行时的源文件和暂存副本。
[保留旧备份](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/native/backup.c#L140)仅比较传入文件和已有副本的编号，无法验证最初的选择。
[完成事件](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/backup.lua#L123)继续使用旧记录写日志。

建议把所选编号传入工作线程，在同一源句柄读取并核对，重新打开源文件时再次核对。
无法可靠读取编号时应核对所选文件的身份和摘要，无法确认就停止该项。回归需让第一项正常完成，
第二项报告冲突，原备份保持不变，新对话未被复制，也没有错误的已同步状态。
证据见 `queued.log` 和 `rebuild-queued.log`。

## 3. P2　切到便携目录的子目录后，冷启动选错位置

从本机用户目录启动，程序旁起初没有 `__yaca__`。将数据位置改为自定义文件夹
`__yaca__\profile` 或 `__yaca__\CONTEXT`，均返回 `copied`。
`yaca-data.txt` 指向目标，原本机目录已改名保留，目标配置和原对话仍可读。
重新加载目录选择模块，不传 `--data`，两次都选中父目录 `__yaca__`。
配置探测把新复制的子目录列为待归档冲突，可见对话数从 1 变为 0。
以程序旁的普通同级目录或 `__yaca__` 本身为目标均正常。

此项在两份宿主中只替换程序目录和本机目录的候选路径，使用真实配置、迁移和启动查找流程。
未确认归档，也未模拟用户数据丢失。[启动查找](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/datadir.lua#L56)优先选择便携目录。
[迁移预检](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/datadir.lua#L128)只检查它在复制前是否存在，
[创建目标](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/migration.lua#L160)时可能同时建出它。
[启动控制器](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/app.lua#L1905)遇到冲突会询问是否归档。

建议在复制前拒绝把自定义位置设在便携目录内部，保留选择便携目录本身的能力。
提交切换前检查下一次普通启动将选中的目录身份。测试应包含空目标、已有配置和失败后再次启动。
证据见 `switch.log` 和 `rebuild-switch.log`。

## 4. P2　空白新标签使工作目录无法移除

目录只有一份已保存的 XML。用 **New chat** 新建一个标签，保持输入框为空，打开 **Workspaces** 并移除该目录。
确认框显示 2 段对话，确认后提示工作目录已变化。磁盘无外部变更，原 XML 保留。
未新建空白标签的对照可正常移除。两份程序均复现。

[导航投影](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/ui/navigation.lua#L185)把 `transient` 项加进 `group.items`。
[操作入口](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/app.lua#L2172)使用该列表计数和提交，
[存储层](https://github.com/Water-Run/yaca/blob/3a5a0ef9ab6ce4d7634a847249d67845c5f6805e/src/yaca/sessions.lua#L333)要求这个数量等于实际 XML 数量。
建议保留有未发送文字、附件和未保存回复时的保护，另从持久化记录生成确认清单。
验证空白标签、已有输入的标签和只有登记标记的空目录，并覆盖共用入口的重新定位。
证据见 `draft.log` 和 `rebuild-draft.log`。

## 5. 构建和验收

| 对象 | 字节数 | SHA-256 |
| --- | ---: | --- |
| 既有候选 `build/out/yaca.exe` | 6,802,432 | `f5b46f8b8a0c352d02cecc257661568b3f670aab61cb3b29e487cf2311946bc4` |
| 独立复建 `repo/build/release/v1.0/yaca.exe` | 6,802,944 | `0200c941e1e97032684bebcc07723a4c5fac0c12e2b5d688ad8872dd65044756` |

既有候选与 `build/final-470/verified/build/release/v1.0/yaca.exe` 一致。
原工作区标准发行目录仍有便携数据，本轮未覆盖。独立检出同一提交，只复制下载缓存，
执行 `lua55 tools/build.lua dist`。发行目录仅有 `yaca.exe`，与该次构建输出逐字节一致。
两份输入的源码、测试、工具、资源和三份用户文档共核对 327 份，内容相同。
入口记录的打包时刻不同。两份 PE 的 `.rdata` 落盘大小相差 512 字节，未对全部二进制差异逐项归因。

| 项目 | 结果 |
| --- | --- |
| 打包与兼容 | LuaInstaller 1.9.1，`no-extract`。两份均为 PE32 x86 GUI 5.0，导入检查各 529 项。复建检查 541,126 条 i686 基线指令，保留已有 `SetFilePointerEx` 提醒 |
| 单元和注释 | 两份宿主各 163/163。复建执行 `lua55 tools/build.lua audit` 和 `build/host/comments.exe`，222 个文件、3,021 项声明、0 违规。四份复现脚本另连同检查脚本核对，0 违规 |
| Windows 11 x64 10.0.26340 | 候选完整入口 `ee884739ccdd0e8f`，无筛选，退出 1，24/34。其余 10 项均在创建私有窗口站时返回错误 5，尚未进入场景 |
| 补测 | 改在交互窗口站的独立桌面运行上述 10 项，均退出 0。未覆盖私有剪贴板，不计为整套通过。另跑手动备份、大目录、模型请求、协议中断、命令行、密钥保护、停止、审批 8 组，均退出 0 |
| 断盘与重插 | 候选配套宿主 24/24，使用 SUBST 和回环服务，结束后未遗留映射 |
| 核心和图文自检 | 两份成品的 `--selftest-core`、`--selftest-ui` 均通过。布局问题 0，双语各 13 章及 19 个进阶主题，共 40 幅插图解码成功。复建的桌面入口只执行了 `legacy-package`，报告 `21ab83c1de3b0da6` |
| 文档 | 三份 RST 通过 docutils 严格渲染，未发现缺失的本地引用或章节锚点。未发布状态标记齐全 |
| Windows Server 2008 SP2 x64 | 复核既有 `build/final-470/qa470.zip` 的摘要、334 份输入及日志。首轮 `b7443258df5e4062` 为 33/34，`data-ui` 失败，后续 `f8814a62c562f00b` 无筛选 34/34，整套及各项退出 0。对应既有候选，本轮未重新登录旧机 |

人工核对集中于会话存储、删除和重新定位、备份队列、数据迁移、启动选择及相关界面，
未逐项人工复核全库声明。XP SP3 和 Windows 7 SP1 仅逻辑核对。未测真实模型、实物热拔插、
断电、FAT32、exFAT 或满盘。执行策略拒绝启动访问 `https://www.lua.org/` 的 `--selftest-net`，
本轮无公网 HTTPS 结果。

## 6. 复测入口

本机证据目录为 `build/review-3a5a0ef/`。`gate/` 使用既有候选和对应宿主，`repo/` 为独立复建。
`evidence-3a5a0ef.zip` 包含四份脚本、两轮复现日志、构建及验收摘要、桌面报告与各项日志。
压缩包 SHA-256 为 `0febaa66641789edea70f0aa848195d6efb3b4427e5adea798f628d5f05468dc`。
在任一副本根目录运行以下命令。脚本按当前缺陷返回非零，单个观察场景的 `PASS` 只表示流程执行完成，
应查看末行的异常计数和退出码。修复后还需把预期行为写进正式测试。

```text
build\host\lua.exe -E -e "require('yaca.test').isolate('.')" ../group.lua build/out/yaca.exe
build\host\lua.exe -E -e "require('yaca.test').isolate('.')" ../queued.lua build/out/yaca.exe
build\host\lua.exe -E -e "require('yaca.test').isolate('.')" ../draft.lua build/out/yaca.exe
build\host\lua.exe -E ../switch.lua
```

修复后重新打包，核对交付件与两份宿主的摘要。在目标机用同一份交付件执行
`build/host/lua.exe test/regression.lua build/out/yaca.exe`，保留未筛选、无跳过的报告和退出码。
