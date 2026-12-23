**简体中文** | [English](README.en.md)

# Simp

Simp 是一门过程式、动态类型、采用缩进语法的编程语言。编译器完全自举：源码位于 [`selfhost/`](selfhost/)，使用 Simp 编写；运行时与标准库位于 [`selfhost/runtime.lua`](selfhost/runtime.lua)，使用纯 Lua 实现。Simp 程序会编译为内嵌运行时的单个 Lua 文件，不需要 Go 工具链。

仓库根目录的 [`./simp`](simp) 脚本通过 LuaJIT 运行冻结的自举 seed [`bootstrap/simpc_seed.lua`](bootstrap/simpc_seed.lua)。也可以使用 [clx](https://github.com/samyeyo/clx) 将编译器自身编译为原生二进制 `./simpc`，它内嵌目标运行时，可脱离仓库独立运行。

## 教程

- [中文教程（在线）](https://kevinlenzz.github.io/simp/)
- [English Tutorial (online)](https://kevinlenzz.github.io/simp/en/)
- [教程源文件](tutorial/)

教程面向两类读者严格分层：第 0 章供完全零基础读者入门，不假设写过代码或使用过终端；第 1 章起面向已有一般编程与工具链概念的读者，覆盖类型模型、内存模型、函数与模式匹配、模块项目、契约与 Veri、宏、Actor、代数效应、多 Agent CRDT、分布式 VM 与热更新。教程页面右上角可切换中文 / EN、主题配色与版心宽度。

教程站点使用 pnpm + Astro Starlight 构建，是纯前端静态站点，支持 Pagefind 中英文搜索，并通过 GitHub Actions 部署到 GitHub Pages。

## 快速开始

运行 Simp 需要 [LuaJIT](https://luajit.org/)。原生构建额外需要 [clx](https://github.com/samyeyo/clx)、C 工具链（`cc`、`ar`）以及 C++ 工具链。

```sh
# 编译并运行单个文件
./simp examples/basics/hello_world.simp

# 生成 Lua 文件
./simp -o /tmp/hello.lua examples/basics/hello_world.simp
luajit /tmp/hello.lua

# 静态检查
./simp check examples/basics/hello_world.simp
./simp check --json examples/projects/trail_report
```

一个最小的 Simp 程序：

```simp
fun greet(name)=
    return "Hello, {name}"

print(greet("Simp"))
```

构建原生编译器 `./simpc`：

```sh
CLX=/path/to/clx ./selfhost/build_native.sh
./simpc --help
```

## 常用命令

以下命令均在仓库根目录执行：

| 命令 | 作用 |
| ---- | ---- |
| `./simp file.simp` | 使用冻结 seed 编译并运行单个 Simp 文件 |
| `./simp -o out.lua file.simp` | 仅生成 Lua 文件；`-o -` 输出到标准输出 |
| `./simp build --bundle -o app.lua project/` | 构建项目为单文件 Lua |
| `./simp build --native --release project/` | 通过 clx 构建原生可执行文件 |
| `./simp check [--json] file-or-project` | 静态检查；有 error 时退出码非 0 |
| `./simpc serve --stdio` | 启动 Simp 语言服务器，配合 [VS Code 扩展](vscode-extension/README.md) 使用 |
| `./simp init` / `add` / `tidy` / `sync` / `vendor` | 初始化项目、管理依赖、锁定版本与导出快照 |
| `./selfhost/verify.sh` | 自举固定点与完整回归验证 |
| `./selfhost/verify_seed.sh` | 校验冻结 bootstrap seed |

## 项目与依赖

- 项目入口为 `src/main.simp`，可选的 `src/lib.simp` 会在入口前加载。
- `simp.toml` 声明模块名、目标 Lua 版本、依赖、`[workspace]` 与 `[replace]`。
- `simp.lock` 锁定依赖版本与源码树 SHA-256；`--locked` 用于 CI 和可复现构建。
- `packages/` 用于手写本地包联调，`vendor/` 用于导出依赖冻结快照，`.simp/cache/build.json` 记录构建缓存。
- 依赖支持纯 Simp 源码、Lua 包（`kind = "lua"`，支持入口、宿主表、原生 Lua C 模块）与 C 源码包（`kind = "c"`）。
- `use Module`、`use Module.member`、`use Module.{a, b}` 等模块导入语法，以及模块私有成员规则，详见教程与 [包管理文档](PACKAGES.md)。

## 语言能力

- **基础语法**：`:=` 声明、`=` 赋值、缩进作用域、字符串插值、任意精度十进制 `Int`/`Decimal`、`List`/`Map`/`Tuple`/`Atom`、`range` 与 Python/NumPy 风格切片。
- **函数与模式匹配**：默认参数、`*args`/`**kwargs`、闭包、多子句函数、解构、`when` 守卫、Pin 模式、`match`、装饰器与运算符重载。
- **类型模型与内存模型**：动态运行时类型、可选运行时类型标注、泛型 `'T`、`typedef`、联合类型、开放命名 Map 记录；值语义与引用语义、别名、词法作用域、闭包捕获与 GC。
- **错误处理**：Rust 风格 `Option`/`Result`、`?` 传播与内置 `Fail` 代数效应；`parse_int`、文件 API 等标准库返回显式结果。
- **标准库**：纯 Lua Prelude 提供字符串、集合、Map、Option/Result、数学、文件和路径函数，支持 `value.method(...)` 链式调用。
- **Actor 与代数效应**：隔离状态、FIFO 邮箱、按值深拷贝、`spawn`/`<-`/`ask`、监视与行为升级；`effect`/`handle`、多效应与具名 handler。
- **契约、验证与语义发布**：`Contract:` 前置/后置条件与能力令牌、`Veri:` 有限域穷举证明（`proved`）或无界域搜索（`tested`）、内容寻址 `Semantic` 节点。
- **多 Agent 与热更新**：`AgentArea:`、`CodeDoc`/`SharedMap` CRDT、`State` schema 迁移、`Live.deploy` 影子流量、原子切换与自动回滚；文件邮箱型分布式 Actor `VM`。
- **宏与互操作**：卫生 AST 宏、编译期求值与声明符号表、`finished` 钩子；`Lua.*` 桥接、C FFI（`C.*`、`cdef`）与原生构建。

## 目录结构

| 路径 | 内容 |
| ---- | ---- |
| [`simp`](simp) / `simpc` | LuaJIT seed 启动脚本 / 可选的原生编译器二进制 |
| [`selfhost/src/`](selfhost/src/) | 自举编译器源码（词法、语法、检查、代码生成、宏、模块、项目、LSP 等） |
| [`selfhost/runtime.lua`](selfhost/runtime.lua) | 纯 Lua 运行时与 Prelude |
| [`bootstrap/`](bootstrap/) | 冻结的自举 seed 与固定点脚本 |
| [`examples/`](examples/) | 可运行示例、项目和预期输出 |
| [`tutorial/`](tutorial/) | 中英文 Astro Starlight 教程站点源码 |
| [`vscode-extension/`](vscode-extension/README.md) | VS Code 扩展与 LSP 客户端 |
| [`PACKAGES.md`](PACKAGES.md) | 包管理与跨语言构建说明 |
| [`simp语言语法.txt`](simp语言语法.txt) | 语言语法与实现要点速查 |

## 示例与文档

- [教程（中文）](https://kevinlenzz.github.io/simp/) · [教程（English）](https://kevinlenzz.github.io/simp/en/) · [教程源码](tutorial/)
- [示例索引与运行方法](examples/README.md)
- [包管理与跨语言构建](PACKAGES.md)
- [VS Code 扩展](vscode-extension/README.md)
- [语言语法与实现要点](simp语言语法.txt)

## 本地验证

```sh
# 自举固定点、示例、项目、LSP 与 CLI 回归
./selfhost/verify.sh
./selfhost/verify_seed.sh

# 构建教程静态站点
cd tutorial
pnpm install
pnpm build
```

## 说明与边界

- 单进程 Actor 与代数效应由单线程协作式调度器驱动，不提供多核并行；跨节点并行由多个独立进程的分布式 VM 提供。
- `Veri:` 的 `proved` 仅对有限的完整输入域成立；`tested` 是边界样本与确定性搜索，不等同于数学证明。
- Actor 消息按值复制并禁止函数/闭包/线程；`Pid`、`RemotePid`、`CodeDoc`、`SharedMap`、`StateCell` 等显式句柄按引用传递。分布式 VM 序列化不支持函数、CRDT 句柄与循环引用。
- `simp.lock` 用于发现依赖漂移，不是签名；首次获取依赖仍需信任来源。原生 C 桥接只支持部分签名，不自动扫描任意系统头文件。
