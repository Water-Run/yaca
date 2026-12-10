# 编码规范与注释约束

依据负责人明确要求：文件头使用固定格式；任何函数、元表等均须完整注释，使用
`--@param`、`--@return` 这类标记，不得遗漏。本规范适用于全部自有代码，属于实现、
Review 和发行验收的共同约束。

[`coding-style.txt`](coding-style.txt) 保留通用风格参考。文件头、注释覆盖和验收规则以本文为准。

## 覆盖范围

产品源码、原生接口、入口、构建与打包脚本、检查器、测试和测试辅助代码全部适用。
公开、私有、局部、嵌套、匿名、回调、方法、元方法一视同仁；短函数、空函数、单行函数
也必须注明。C 的函数原型和函数指针类型同样需要注释。

第三方原始源码保留其作者与版权，不能改署 WaterRun；构建生成的文件（如 CA 证书源文件）
通过其生成器维护。

## 文件头

Lua 文件开头统一如下，字段及顺序固定：

```lua
--[[
Author: WaterRun
Date: 2026-12-09
File: example.lua
Description: 说明文件负责的行为、边界与主要用途。
]]
```

`Date` 使用实际创建或本次实质更新日期，格式 `YYYY-MM-DD`，不填未来日期。`File` 与文件名一致；
`Description` 必须有具体内容。C 使用 `/* ... */`，Python/Shell 使用 `#`（shebang 可在前），
资源脚本、清单、SVG 使用各自合法的注释语法，字段和顺序不变。

## 每个函数的注释

定义前紧邻放置说明及标记，逐项对应真实签名和行为：

```lua
-- 读取会话；文件缺失或损坏时返回错误。
--@param data_dir string 数据文件夹的绝对路径。
--@param id string 会话 id。
--@return table|nil 会话；失败时为 nil。
--@return string|nil 失败时的错误信息。
local function load(data_dir, id)
end
```

- 每个形参按签名顺序有且只有一个 `@param`，写出名称、类型、含义。
- 变长参数用 `@param ...`；方法说明隐含的 `self`。
- 无形参写 `@param none ...`，无返回值写 `@return nil ...`（C 写 `@return void result ...`）。
- 多返回值逐个写 `@return`。
- 有抛错、写盘、联网、启动子进程、转移所有权或修改调用方对象的行为，用 `@error`、
  `@effect`、`@ownership` 写明。
- 匿名函数与回调：注释放在包含它的语句之前（检查器以同一行开始的语句为锚点）。
  同一语句里有两个匿名函数时，先定义为具名局部函数。
- C 函数定义前不要放 `LUALIB_API` 之类的宏，否则注释和定义之间出现非空白文本，
  检查器找不到注释；头文件里的声明已经带有导出属性。

## 元表与数据结构

元表用 `@metatable` 说明名称、绑定的值和语义，每个元字段用 `@field`。
C 的结构体、枚举用 `@struct`、`@enum`，每个字段一个 `@field`。

## 执行与验收

```sh
python -m venv <venv>
<venv>/Scripts/python -m pip install -r tools/comment_check_requirements.txt
<venv>/Scripts/python tools/check_code_comments.py --summary-only
```

检查范围是 Git 维护的全部自有源码（含未暂存的新文件），任何缺项都以非零退出码失败。
资源脚本、应用清单和 SVG 单独检查文件头。`--inventory <路径>` 可导出声明所在文件、
行号、函数名和参数。对 Lua，检查器取每个函数自身显式 return 的最大表达式数，
与返回值标记数核对。尾调用透传的返回值仍需沿调用链核实。

1. 结构检查通过只证明覆盖，不能代替语义 Review；Review 逐项核对注释与实现。
2. 参数、返回值、生命周期或错误语义变化时同步更新注释。不准确的注释也是缺陷。
3. 结构检查或语义 Review 尚未完成时，在 [STATUS.md](STATUS.md) 如实记录。
