# Simp 自举编译器

自举编译器是仓库唯一的 Simp 编译器实现，完全使用 Simp 编写，运行时与 Prelude 是纯 Lua（`selfhost/runtime.lua`）。编译器本身可编译为单个纯 Lua 文件，由冻结的 Lua seed（`bootstrap/simpc_seed.lua`）或自举固定点产物运行；也可通过 `selfhost/build_native.sh` 使用 clx 编译为单个原生可执行文件 `simpc`，内嵌目标运行时源码，脱离仓库目录也能独立编译程序。不依赖 Go 或外部二进制编译器（构建原生 `simpc` 时需要本机 clx）。

```text
selfhost/
  simp.toml
  src/
    main.simp       入口：命令行、默认输出布局、构建缓存、check/JSON 和包命令
    Frontend.simp   统一源码入口：收集宏、词法/语法解析并展开 AST 宏
    Lexer.simp      词法分析（行列定位、字符串/注释检查）
    Parser.simp     递归下降 / Pratt 解析器、错误恢复、节点位置 side-table
    Check.simp      语义检查、穷举/不可达模式警告、错误节点映射
    Reach.simp      函数可达性分析（--stub-unused）
    Codegen.simp    Lua 代码生成、模式匹配、装饰器、Actor、代数效应、错误桩
    Types.simp      类型标注规范化、别名展开与运行期类型描述编码
    Macros.simp     卫生 AST 宏：模板求值、AST 参数插入、自动重命名、符号表/钩子与宏诊断
    Server.simp     stdio LSP、文档同步、索引和导航
    Infer.simp      编辑器 AST 类型推断和模式绑定
    Highlight.simp  语义分类、注释和字符串插值
    Catalog.simp    内置函数、Lua 与 C 的签名和说明
    Diagnostic.simp CLI 与 LSP 共用的诊断范围、源码提示和拼写匹配
    Modules.simp    use 模块依赖解析与加载
    Project.simp    清单校验、工作区/依赖/锁文件、Lua 源码/原生 C 模块/宿主表、C 依赖与 vendor
    Native.simp     clx 原生构建、C 桥接生成与临时工作目录管理
    Runtime.simp    使用 Simp 文件 IO 加载 runtime.lua
  runtime.lua       Lua 运行时和 Prelude 源（独立 .lua 文件，可高亮）
  build_native.sh   使用 clx 构建内嵌目标运行时的单个原生编译器 simpc
  verify.sh         固定点与完整示例/项目/CLI/包管理回归
  verify_seed.sh    冻结 bootstrap seed 校验
  bootstrap-version.txt
  bootstrap_seed.sha256
```

## 语言与工具链支持

- 多子句函数、完整模式匹配（字面量/Atom/变量/通配符/标签/列表与列表尾/元组/Map 与记录/Pin/字符串前缀/守卫）、默认参数、解构、`if`/`match`/循环表达式、标签与带值 `break`、`loop:`、闭包、模块与 `use`（含 `...` 通配和具名导入）；不齐长嵌套列表支持动态边界检查、Python 风格单维切片和多维 NumPy 风格切片；整数 range 表达式与 `range(...)` 返回 `List`；Decimal 使用任意长度十进制字符串运算，乘法和可终止小数除法保持精确（非终止循环小数除法仅保留 34 位有效数字）；标准库数学函数支持超长 Int/Decimal。
- 泛型 `'T`、类型标注、`typedef`、运行期类型检查、卫生 AST 宏（调用方参数、模板自由标识符卫生解析、命名/默认宏参数、编译期闭包与高阶辅助、声明符号表与 `finished` 钩子、卫生模块导入、缩进式 `{% if %}`/`{% for %}`/`{% let %}`）、装饰器、运算符重载、生成器 `yield`、字符串插值与原始/多行字符串。
- 无共享 Actor：`actor`/`state`/`on`/`spawn ... as`/`pid <- msg`/`ask`/`whereis`/`monitor`/`@down`/`stop`/`crash`/`upgrade`；消息与回复按值复制并禁止发送函数。
- Live 热更新三层：`State` 版本化不可变 schema 与显式迁移/原子回滚；`Live.deploy` 将 Lua 源码/语义哈希候选策略经 Contract 包装、Veri 检验、影子流量、状态迁移后原子绑定 `Semantic` 别名，支持 `Live.call` 自动回滚、显式 `Live.rollback` 与历史记录。
- 内容寻址语义库 `Semantic`（函数内容哈希节点、别名绑定/切换、`publish` Lua 动态加载、`verify` 门禁）、能力令牌 `Cap`；契约集中在 `Contract:` 缩进块，参考 CrossHair 的动态类型有限域穷举/反例/覆盖/等价检验集中在 `Veri:` 缩进块（`where/ensure/cover/same_as/example/fuzz/raises` + `is_int`/`one_of` 等谓词），并与 `Semantic.verify`/`bind` 门禁集成；分布式 Actor VM（节点配置、文件邮箱、`VM.spawn` 远程 Pid、与本地一致的 `<-`/`ask`）。
- AgentArea 多 agent 协作：`AgentArea ["name"]:` / `AgentArea Name:` 块内支持 `shared name := expr` 共享声明与 `observe target |change|{...}` 观察语句；`CodeDoc` 实体级代码 CRDT 支持副本、delta 同步、显式并发冲突与解决，`SharedMap` 支持 LWW 合并；共享句柄跨 Actor 按引用传递。
- 代数效应：`effect`、`handle Effect:`、`handle A, B:`（子句用 `Effect.op(...)` 限定）、具名可复用 `handler Name:` 与 `handle Name do:`、`<...>` 效应标注、`abort(value)`；`?`/Result/Option 统一到内置 `Fail` 效应。
- 语义检查：作用域、模块私有与成员、大小写、控制流、类型参数、排序回调阻塞检查、C 字面量函数名、Actor/effect/handler 规则、重复定义；`match` 与多子句函数的穷尽性/不可达模式警告。
- CLI：`simp [options] INPUT [OUTPUT]`、`build`、`check [--json]`、`init`、`run`、`add [--cdef]`、`sync [--locked]`、`tidy`、`vendor`；支持默认 `target/<target>/<profile>/...` 输出、`-o -`、`--bundle`、`--profile`/`--release`、`--target`、`--strict`、`--defer-errors`、`--stub-unused`、`--locked`、`-n/--native`（clx 原生构建）。
- 项目：清单/锁文件 SHA-256 校验、本地工作表与替换、远端 Git 依赖缓存、`kind = "lua"`（自动入口、静态 `require` 打包、宿主 require 回退、原生 C 模块编译与 `host` 宿主表绑定）与 `"c"`（共享库 FFI）依赖、vendor 快照、`.simp/cache/build.json` 增量缓存。
- Lua 互操作：保留导出表元表和动态字段，适配 Simp 精确数值/集合/闭包参数；`examples/raylib` 直接使用上游 raylib-lua 源码和宿主解释器。

## 构建与固定点验证

```bash
# 一键运行固定点、全部示例、项目和 CLI 回归
./selfhost/verify.sh

# 校验冻结 seed 哈希、自编译固定点与基础示例
./selfhost/verify_seed.sh

# 直接使用仓库根目录的启动脚本
./simp build --bundle -o /tmp/selfhost.lua selfhost
./simp check selfhost
./simp check --json examples/projects/trail_report

# 使用 clx 构建单个原生编译器二进制（默认输出到仓库根目录 simpc）
CLX=/path/to/clx ./selfhost/build_native.sh
./simpc check selfhost
```

`verify.sh` 使用 `bootstrap/simpc_seed.lua` 生成 stage1，再生成 stage2/stage3 并比较 stage2 与 stage3；同时验证全部示例、项目、诊断、错误恢复、Lua 依赖打包和锁文件行为。

## 冻结 bootstrap seed 与维护规则

- `bootstrap/simpc_seed.lua` 是冻结的自举编译器 seed；`selfhost/bootstrap_seed.sha256` 记录其 SHA-256。
- `selfhost/bootstrap-version.txt` 记录最低 bootstrap 版本（当前 `29`）。每次修改自举编译器语法、语义或运行时接口后，需要重新生成 stage2，更新 seed、哈希和版本号。
- `./selfhost/verify_seed.sh` 校验 seed 哈希，并验证 seed 能编译当前 `selfhost/src/main.simp` 得到与 seed 字节一致的下一阶段，以及运行基础示例。
- CI 工作流 `.github/workflows/bootstrap.yml` 安装 LuaJIT 后执行 `./selfhost/verify.sh` 与 `./selfhost/verify_seed.sh`。

## 能力边界

- 默认输出纯 Lua，也可通过 `-n/--native` 使用 clx 输出原生可执行文件；`selfhost/build_native.sh` 用 clx 将编译器自身编译为单个原生二进制 `simpc`，并支持 `--debug`/`--size`/`--fast` 优化模式与自定义输出路径。`serve --stdio` 与 `check` 共用前端和语义检查；`verify.sh` 使用 Python 3 驱动 LSP 协议测试。
- C 调用使用运行时预声明的常用 C 标准库函数或手工 `cdef`，不做 clang 头文件扫描；LuaJIT 构建用 `cc` 编译共享库并走 FFI，clx 原生构建生成 Lua C API 桥接归档并通过 `--modules` 链接。
- 自举编译器默认生成包含运行时的单文件 Lua；`split/` 与 `bundle/` 只影响输出目录布局。
