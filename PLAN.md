# Simp 自举计划

目标：用 Simp 编写一个自举编译器 `simpc`，使其能够编译自身并达到固定点，然后逐步替代/扩展宿主 Go 工具链的一部分功能。

## 现状

- 自举编译器现已成为唯一实现：`selfhost/src/` 用 Simp 编写词法、解析、语义检查、可达性分析、Lua 生成与构建工具链，运行时为纯 Lua `selfhost/runtime.lua`。
- Go 编译器与 Go 语言服务器已移除。使用 Simp 版 LSP、TypeScript 扩展，并通过外部 clx 编译器支持 `--native` 原生构建。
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
    Parser.simp           递归下降 / Pratt 解析、诊断定位与错误恢复
    Check.simp            语义检查、穷尽性/不可达警告与错误节点映射
    Reach.simp            函数可达性分析（--stub-unused）
    Codegen.simp          Lua 代码生成、模式匹配、装饰器、Actor 与代数效应
    Types.simp            类型标注规范化、别名展开与运行期类型描述
    Frontend.simp         统一源码入口：收集宏、词法与语法解析、展开 AST 宏
    Macros.simp           卫生 AST 宏：AST 参数、模板求值、自动重命名与错误诊断
    Modules.simp          use 模块依赖解析与加载
    Project.simp          项目清单、工作区/替换依赖、锁文件与 vendor
    Native.simp           clx 原生构建、C 桥接生成与临时构建目录
    Runtime.simp          使用 Simp 文件 IO 加载 runtime.lua
  runtime.lua             Lua 引导运行时与 Prelude 源（独立 .lua 文件，可高亮）
  verify.sh               固定点与示例/项目/包管理回归
  verify_seed.sh          冻结 bootstrap seed 校验
  bootstrap-version.txt   最低 bootstrap 版本（当前 28）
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
- [x] 把 `selfhost/runtime.lua` 内嵌进自举编译器源码，脱离仓库路径独立运行（后续改为通过 Simp 文件 IO 从独立 `.lua` 文件加载，便于编辑器高亮）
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
- [x] 诊断信息：词法/解析错误携带 `文件:行:列`，检查未终止字符串/注释；完整错误恢复现已由自举编译器承载

## 阶段 2：完整表达式与模式

- 闭包、匿名函数、多子句与模式匹配
- 默认参数、`*args` / `**kwargs`
- `if` / `match` / 循环表达式
- 泛型、类型标注与运行期检查
- 类型别名 `typedef`
- [x] 宏展开（逐步替换 Go 的宏解析逻辑）
- [x] 更完整的诊断与错误恢复（自举定位、词法检查、语句级错误恢复）

### 阶段 2 进展

- [x] 块体/表达式闭包、参数解构、隐式返回
- [x] 默认参数、列表尾模式、Pin、字符串前缀、解构与守卫
- [x] `if` / `match` / 循环表达式与带值/带标签 `break`
- [x] 泛型参数、类型标注、`typedef` 展开与运行期类型检查
- [x] `*args` / `**kwargs`、命名参数、参数展开、装饰器与函数元数据（名字/文档/包装链）
- [x] 字符串模板宏展开（`macro`、`{{...}}`、`{% if %}`/`{% else %}`/`{% for %}`、可变参数）
- [x] 通道、`send`/`recv`/`select`/`go`/`spawn`/`join`、生成器与 `yield`
- [x] 运算符重载 `op`、三引号多行字符串、字段/索引链赋值、C FFI 常用函数声明
- [x] 诊断定位（`file:line:column`、未终止字符串/注释检查、词法/解析错误消息）、语句级错误恢复与多诊断收集：解析器在错误后跳过损坏语句/缩进块并继续收集后续错误
- [x] `simpc check` 递归扫描项目 `src/`、工作区成员与替换包源码，汇总报告所有文件的词法/语法诊断；通过后再执行模块解析与代码生成检查

## 阶段 3：构建工具链

- 多文件 `use` / 模块/项目编译
- 包管理与锁定文件
- `simp check`
- 增量/缓存
- LSP 复用自举编译器，通过 stdio 和 VS Code 扩展宿主测试验证。

### 阶段 3 进展

- [x] 多文件 `use` / 模块/项目编译（嵌套模块、模块表、工作区/替换依赖解析）
- [x] `simpc build` 项目入口与 `simpc check` 基础检查
- [x] 包管理命令（`init`/`add`/`sync --locked`/`tidy`/`vendor`）与 `simp.lock` 生成/校验
- [x] 远端 git 依赖同步：缓存到 `SIMP_CACHE`/`~/.cache/simp/mod`，支持 `file:///` 与 `https://`/`github.com` 仓库、标签拉取、树哈希校验、损坏缓存检测与离线复用
- [x] 锁文件与 Go 版兼容：规范化清单 SHA-256 根哈希、每个依赖版本的 SHA-256 树哈希、`--locked` 精确比对，篡改/缺项/缓存损坏均会失败
- [x] Lua/C 外部依赖：`kind = "lua"` 嵌入 Lua 入口并导出模块表，自动探测入口、`require` 回退宿主模块、保留元表/动态字段并适配 Simp 数值集合闭包参数；新增原生 Lua C 模块（`module`/`native`/`pkg_config`）和 `host` 宿主表绑定；`kind = "c"` 自动解析简单 C 签名、编译共享库并通过 LuaJIT FFI 封装调用（`signal_meter` 与 `raylib` 示例）
- [x] `vendor` 流程：按仓库 SHA-256 目录复制依赖快照，生成含目录、版本与逐文件 SHA-256 的 `vendor/index.toml`，拒绝覆盖已有 vendor
- [x] 增量/缓存：项目 `.simp/cache/build.json` 以合法 JSON 记录源码/运行时摘要与输出路径，未变化时跳过重复生成
- [x] 引导运行时拆回独立 `selfhost/runtime.lua`，自举编译器使用 Simp `read_file`/`path_exists`/`env`/`cwd` 文件 IO 在编译期加载，不再嵌入 Simp 字符串
- [x] 无共享 Actor 并发语法：`actor`/`state`/`on` 定义、`@tag(...)` 消息、`spawn Actor(...) as @name`、`pid <- msg`、`ask`、`whereis`、`monitor`/`@down` 监督、`stop`/`crash` 生命周期与 `upgrade` 热升级；Go 版与自举编译器同步支持，消息/参数/回复按值复制并禁止发送函数/通道
- [x] 删除旧 goroutine/通道语法（`go`/`select`/`chan`/`channel`/`<-ch` 接收/`send`/`recv`/`close`/`spawn(fn)`/`join(task)`），保留 `pid <- msg` 作为 Actor 消息发送
- [x] 代数效应语法：`effect` 操作声明、Koka 风格 `<...>` 效应标注、`handle Effect: ... do: ...` 隐式恢复（子句返回值即恢复值）与 `abort(value)`；handler 可嵌套在表达式、函数、模块和 Actor handler 中
- [x] `Result`/`Option`/`?` 统一为内置 `Fail` 效应：`?` 执行 `Fail.fail(失败值)`，函数隐式处理为提前返回，显式 `handle Fail` 可恢复或以 `abort` 重构失败值；Go 版与自举编译器同步支持

## 阶段 4：固定点维护

- 保留冻结的 bootstrap seed 作为兜底（Go 编译器已删除）
- 每次语法升级记录最低 bootstrap 版本
- CI 执行 stage2/stage3 固定点与示例回归
- 自举编译器作为唯一默认入口，包含 `serve --stdio`。

### 阶段 4 进展

- [x] 冻结 bootstrap seed：`bootstrap/simpc_seed.lua`，SHA-256 记录于 `selfhost/bootstrap_seed.sha256`，`selfhost/verify_seed.sh` 校验 seed 自编译固定点与示例
- [x] 最低 bootstrap 版本记录在 `selfhost/bootstrap-version.txt`（当前 level 28）；升级语法时需同步更新 seed、哈希与版本
- [x] CI 固定点与回归工作流：`.github/workflows/bootstrap.yml` 安装 LuaJIT 后执行 `selfhost/verify.sh` 与 `selfhost/verify_seed.sh`
- [x] 默认发行入口切换为纯 Lua 自举 seed 与根目录 `simp` 启动脚本
- [x] 自举编译器成为唯一编译器入口；Go 宿主编译器已删除，目标程序原生构建通过 `Native.simp` 调用外部 clx，编译器自身由 `selfhost/build_native.sh` 用 clx 编译为内嵌目标运行时的单个 `simpc` 原生二进制
- [x] 迁移 LSP 类型推断、模式作用域、语义高亮及工作区诊断，保留 TypeScript 插件。旧实现和原始测试可从 `605a332` 的 `internal/serve` 查阅。

- [x] 语义检查、穷尽性/不可达模式警告、错误节点映射、可达性 `--stub-unused`、`--defer-errors` 迁移到自举编译器；解析器补齐 `loop:`、`typedef`/参数/模式校验、未知关键字与类型标注诊断
- [x] CLI 补齐默认 `target/<lua>/<profile>/{single,split,bundle}` 输出、`-o -`、`--profile`/`--release`/`--target`、`--strict`、`--defer-errors`、`--stub-unused`、`--locked`、`check --json`、`help` 与 `add --cdef`
- [x] 项目清单严格校验、Lua 依赖静态 `require` 打包、C 依赖与锁文件校验对齐；`selfhost/runtime.lua` 内置常用 C 声明
- [x] 高扩展代数效应语法：一次 `handle A, B:`（`Effect.op(...)` 限定子句）与具名可复用 `handler Name:` / `handle Name do:`

- [x] 卫生宏核心：词法前收集/移除宏定义、解析后 AST 展开、AST 参数哨兵替换、模板绑定自动 alpha 重命名、定义处自由标识符解析、无关闭卫生的语法
- [x] 宏模板接近 Crystal 体验：`{% if/elif/else/for/let/raise %}`、编译期表达式/闭包/高阶辅助、AST 属性检查、宏生成声明/表达式/语句、调用处诊断，并新增卫生绑定与编译期辅助示例回归

- [x] 宏期声明符号表与 `finished` 钩子：`decls`/`declare_names`/`find_decl`/`module_members`/`effect_ops`/`actor_states`，符号属性与卫生符号引用，宏展开完成后自动运行钩子
- [x] 宏参数体验：默认参数、命名实参、字符串字面量插值；卫生模块导入 `use Module.member` / `use Module.{a,b}` 改写为局部绑定，`use ...` 仍要求显式成员
- [x] 整数 range 表达式（`-1..2`、`7..<100`、`8<..100`、`2<..<7`、递减形式）与返回 `List` 的 `range(...)`（正整数步长、自动升降方向）；禁止 `..` 用于字符串拼接或前缀模式
- [x] Decimal 任意精度审计与加固：整数×小数、小数×小数全程使用十进制字符串精确乘法；去掉终止小数除法的长度启发式上限；Lua 浮点转换改为最短可往返 14–17 位表示并修复数值元表 `__mul`；新增长精度小数回归
- [x] 标准库数学函数任意精度支持：`sqrt` 改为十进制整数开方并支持超长完全平方数精确结果与非完全平方 34 位有效数字；`random_int`/`random_seed` 支持超长整数区间与种子；`abs`/`min`/`max`/`clamp`/`floor`/`ceil`/`round`/`gcd`/`divmod`/`parse_int`/`parse_decimal`/`pow` 超长 Int/Decimal 回归

- [x] AgentArea 原生多 agent 协作块：块内 `shared` 共享 CRDT 声明与 `observe` 观察语句；新增纯 Lua `CodeDoc` 实体级代码 CRDT（副本、delta 同步、显式冲突与解决）、`SharedMap` LWW 合并及 Actor 共享句柄传递

- [x] 分布式语言原型：内容寻址语义节点 `Semantic`（哈希/别名/热替换/Lua load 动态发布）、`contract:`/`verify:`/`Cap`/`Gen`/`property` 契约与验证、文件邮箱分布式 Actor VM（多进程 RemotePid、位置透明 `<-`/`ask`、共享句柄跨 Actor 传递）

- [x] `Veri:` 缩进形式化检验块：参考 CrossHair 的动态类型合约检验，支持 `where/ensure/cover/same_as/example/fuzz/raises` 与动态谓词 `is_int/is_bool/is_str/is_list/is_map/one_of`，有限域穷举证明与无界域确定性搜索、反例报告、规格哈希缓存及 `Semantic.verify/bind` 集成；`Contract:` 契约与 `Veri:` 检验迁移为首字母大写缩进块

- [x] 热更新三层：`State` 不可变版本化 schema / 显式迁移链与失败原子恢复；`Live.deploy` 将候选策略经 Contract、Veri、影子流量比较、状态迁移后原子切换 `Semantic` 别名，支持 `auto_rollback`、显式 `rollback` 和审计历史

## 工程约束

- 运行时不引入额外二进制库或 FFI 依赖
- 保持 `simp` 输出纯 Lua
- 自举代码不使用 `try` / `catch`
- 优先保证正确性和可验证固定点，再优化编译速度
