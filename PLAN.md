# Simp 自举计划

目标：用 Simp 编写一个自举编译器 `simpc`，使其能够编译自身并达到固定点，然后逐步替代/扩展宿主 Go 工具链的一部分功能。

## 现状

- 宿主编译器目前用 Go 编写，负责词法、解析、检查、Lua 降级和构建。
- Simp 已具备编写编译器所需的核心能力：函数、递归、多子句模式匹配、闭包、List、Map、Tuple、记录类型、字符串处理、文件读写、命令行参数、Result/Option、`?`、`match` 表达式、循环表达式、`typedef` 和默认参数。
- 运行时和 Prelude 以纯 Lua 实现，自举编译器生成的 Lua 程序不依赖外部二进制执行库。

## 阶段 1：自举编译器最小可用版本

目录：

```text
selfhost/
  simp.toml               自举编译器的 Simp 项目清单
  src/
    main.simp             命令行入口、项目编译、包命令与构建缓存
    Lexer.simp            词法分析（含行列定位、字符串/注释检查）
    Parser.simp           递归下降 / Pratt 解析与诊断定位
    Codegen.simp          Lua 代码生成、模式匹配、装饰器与默认参数包装
    Types.simp            类型标注规范化、别名展开与运行期类型描述
    Macros.simp           模板宏预处理
    Modules.simp          use 模块依赖解析与加载
    Project.simp          项目清单、工作区/替换依赖、锁文件与 vendor
    Runtime.simp          内嵌 Lua 运行时与 Prelude
  runtime.lua             Lua 引导运行时源（生成 Runtime.simp）
  gen_runtime_bundle.py   重新内嵌 runtime.lua
  verify.sh               固定点与示例/项目/包管理回归
  verify_seed.sh          冻结 bootstrap seed 校验
  bootstrap-version.txt   最低 bootstrap 版本（当前 1）
  bootstrap_seed.sha256   冻结 seed 的 SHA-256
  README.md               构建与固定点验证说明
```

第一阶段支持的语言子集：

- `fun` 函数（简单参数，单子句）
- 局部变量 `:=`、赋值 `=`、`return`
- `if` / `elif` / `else`、`while`、`for in`、`break`
- 数值、字符串、布尔、`None`、List 字面量
- 索引、属性、函数/模块调用、常用一元/二元运算符
- `Lua.string.*` 模块调用
- 足够编译自举编译器自身
- 多文件项目、宏、完整诊断、LSP、包管理、C 桥接暂不纳入第一阶段

验证标准：

1. 现有 Go 版 `simp build --bundle -o bootstrap/simpc_stage1.lua selfhost` 编译自举项目得到 stage1。
2. 用 LuaJIT 运行 stage1，编译 `selfhost/src/main.simp` 得到 stage2。
3. 用 stage2 再编译 `selfhost/src/main.simp` 得到 stage3。
4. `stage2` 与 `stage3` 内容一致（固定点），且与冻结 seed 一致。
5. stage2 能编译并正确运行基础、模式、类型、宏、并发与项目示例。

### 阶段 1 进展

- [x] `selfhost/simpc.simp` 自举编译器源码（词法、Pratt 解析、Lua 代码生成）
- [x] 生成 `selfhost/runtime.lua` 引导运行时包
- [x] Go 编译器支持顶层函数前向引用（用于自举编译器和普通互相递归函数）
- [x] stage1 -> stage2 -> stage3 固定点验证：stage2 与 stage3 字节一致
- [x] stage2 编译并运行 `bootstrap/hello.simp`
- [x] 把 `selfhost/runtime.lua` 内嵌进自举编译器源码，脱离仓库路径独立运行
- [x] 自举编译器已验证可编译并运行 `hello_world`、`loops_and_branches` 基础示例
- [x] 添加 `selfhost/verify.sh` 一键固定点验证脚本
- [x] 支持多子句函数与基础模式匹配（字面量、Atom、变量、通配符、标签、列表、元组、守卫）
- [x] 支持单表达式闭包及外层变量捕获
- [x] 支持默认参数 `\\`、列表尾模式 `[head | tail]`、Map 字面量与 Map/记录模式
- [x] 支持基础 `use` 模块加载（同目录单层模块、命名空间调用与 `{...}` 具名导入）
- [x] 自举编译器拆分为 `selfhost/simp.toml` + `selfhost/src/` 项目模块（Lexer、Parser、Codegen、Modules、Runtime、main）
- [x] Go 项目模块加载支持模块体内函数前向引用，stage1 使用 `simp build --bundle` 构建
- [x] `if` / `match` / 循环表达式、元组表达式、多变量 `for`/`efor`、带值 `break`
- [x] 字符串插值、转义、原始字符串与数值小数词法
- [x] 块体闭包（`|x|{ return ... }`、多语句分号分隔、隐式返回）与标准库链式方法调用
- [x] 局部变量遮蔽内建名称的作用域感知代码生成
- [x] Pin 模式 `^name` / `$name`、字符串前缀模式、列表/元组/记录解构 `:=`、`?` 提前返回
- [x] 顶层变量预声明与函数 `R.fn` 包装（支持递归、Pin 和 `?` 传播）
- [x] 标签块与带标签 `break`
- [x] 类型标注解析、泛型参数、`typedef` 别名展开、运行期 `R.typed`/`R.patternTyped` 检查（`Types` 模块）
- [x] 带类型变量声明与记录字面量简写 `u:User = {...}`
- [x] 嵌套 `mod` 模块、私有模块/变量 `$name`、`use` 多级路径、`use Module.{...}`、多文件模块表与模块间依赖
- [x] 项目目录构建（`simp.toml`、`src/main.simp`/`src/lib.simp`、`[workspace]`、`[replace]`、本地工作表包）、`build`/`check` 自举 CLI
- [x] 诊断信息：词法/解析错误携带 `文件:行:列`，检查未终止字符串/注释；完整错误恢复与 LSP 仍由宿主 Go 工具链负责

## 阶段 2：完整表达式与模式

- 闭包、匿名函数、多子句与模式匹配
- 默认参数、`*args` / `**kwargs`
- `if` / `match` / 循环表达式
- 泛型、类型标注与运行期检查
- 类型别名 `typedef`
- [x] 宏展开（逐步替换 Go 的宏解析逻辑）
- [x] 更完整的诊断与错误恢复（自举定位与词法检查；完整恢复保留在宿主）

### 阶段 2 进展

- [x] 块体/表达式闭包、参数解构、隐式返回
- [x] 默认参数、列表尾模式、Pin、字符串前缀、解构与守卫
- [x] `if` / `match` / 循环表达式与带值/带标签 `break`
- [x] 泛型参数、类型标注、`typedef` 展开与运行期类型检查
- [x] `*args` / `**kwargs`、命名参数、参数展开、装饰器与函数元数据（名字/文档/包装链）
- [x] 字符串模板宏展开（`macro`、`{{...}}`、`{% if %}`/`{% else %}`/`{% for %}`、可变参数）
- [x] 通道、`send`/`recv`/`select`/`go`/`spawn`/`join`、生成器与 `yield`
- [x] 运算符重载 `op`、三引号多行字符串、字段/索引链赋值、C FFI 常用函数声明
- [x] 诊断定位（`file:line:column`、未终止字符串/注释检查、词法/解析错误消息）与 `simpc check`；完整错误恢复仍由宿主 Go 工具链提供

## 阶段 3：构建工具链

- 多文件 `use` / 模块/项目编译
- 包管理与锁定文件
- `simp check`
- 增量/缓存
- 可选：LSP 继续由宿主工具负责，不强制自举

### 阶段 3 进展

- [x] 多文件 `use` / 模块/项目编译（嵌套模块、模块表、工作区/替换依赖解析）
- [x] `simpc build` 项目入口与 `simpc check` 基础检查
- [x] 包管理命令（`init`/`add`/`sync --locked`/`tidy`/`vendor`）与 `simp.lock` 生成/校验
- [x] 增量/缓存：项目 `.simp/cache/build.json` 记录源码摘要与输出路径，未变化时跳过重复生成

## 阶段 4：固定点维护

- 保留旧版 Go 编译器或已冻结的 bootstrap seed 作为兜底
- 每次语法升级记录最低 bootstrap 版本
- CI 执行 stage2/stage3 固定点与示例回归
- 评估是否将自举编译器作为默认发行入口；原生 clx 构建、LSP 等工具链可继续保留在 Go 实现中

### 阶段 4 进展

- [x] 冻结 bootstrap seed：`bootstrap/simpc_seed.lua`，SHA-256 记录于 `selfhost/bootstrap_seed.sha256`，`selfhost/verify_seed.sh` 校验 seed 自编译固定点与示例
- [x] 最低 bootstrap 版本记录在 `selfhost/bootstrap-version.txt`（当前 level 1）；升级语法时需同步更新 seed、哈希与版本
- [x] CI 固定点与回归工作流：`.github/workflows/bootstrap.yml` 执行 Go 测试、`selfhost/verify.sh` 与 `selfhost/verify_seed.sh`
- [x] 默认发行入口评估：保留 Go 版 `simp` 作为默认发行/构建入口（`simp check`、LSP、原生 clx、C/外部依赖与完整错误恢复）；自举编译器通过冻结 seed 或自举构建产物作为可独立运行的纯 Lua 辅助入口
- [x] 能力边界记录：自举项目构建支持本地 `[workspace]`/`[replace]` 依赖；远端 git 拉取、`kind = "lua"`/`"c"` 外部依赖、原生 clx 与完整 LSP 仍由 Go 宿主处理

## 工程约束

- 运行时不引入额外二进制库或 FFI 依赖
- 保持 `simp` 输出纯 Lua
- 自举代码不使用 `try` / `catch`
- 优先保证正确性和可验证固定点，再优化编译速度
