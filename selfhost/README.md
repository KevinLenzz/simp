# Simp 自举编译器

自举编译器现在是一个标准 Simp 项目，使用 `simp.toml` 和 `src/` 下的模块管理：

```text
selfhost/
  simp.toml
  src/
    main.simp       入口：命令行和编译流程
    Lexer.simp      词法分析
    Parser.simp     递归下降 / Pratt 解析器
    Codegen.simp    Lua 代码生成、模式匹配和默认参数包装
    Types.simp      类型标注规范化、别名展开与运行期类型描述编码
    Macros.simp     模板宏预处理（占位符、if/for、可变参数）
    Modules.simp    use 模块依赖解析与加载
    Project.simp    项目清单、工作区与本地依赖解析
    Runtime.simp    使用 Simp 文件 IO 加载 runtime.lua
  runtime.lua       Lua 运行时和 Prelude 源（独立 .lua 文件，可高亮）
```

支持的核心子集：多子句函数、基础模式匹配（字面量/Atom/变量/通配符/标签/@tag(...)/列表/列表尾 `[head | tail]`/元组/Map 与记录/Pin/字符串前缀/守卫）、解构、默认参数 `\\`、Map 字面量、块体/表达式闭包、`if`/`match`/循环表达式、元组表达式、多变量 `for`/`efor`、带值/带标签 `break`、标签块、`?` 提前返回、字符串插值与转义、标准库链式方法调用、字段与索引访问、函数互相递归、Actor（`actor`/`state`/`on`/`spawn`/`<-`/`ask`/`stop`/`crash`/`monitor`/`upgrade`）、代数效应（`effect`/`handle`/`abort`、`<...>` 效应标注、`Fail` 与 `?` 兼容）、同目录模块加载。旧的 goroutine/通道语法已删除。

## 构建与固定点验证

在仓库根目录执行：

```bash
# 1. 用现有 Go 工具链构建项目入口，生成 stage1
go build -o simp ./cmd/simp
./simp build --bundle -o bootstrap/simpc_stage1.lua selfhost

# 2. 用 stage1 编译自举项目入口，得到 stage2
luajit bootstrap/simpc_stage1.lua selfhost/src/main.simp bootstrap/simpc_stage2.lua

# 3. 用 stage2 再编译一次，得到 stage3
luajit bootstrap/simpc_stage2.lua selfhost/src/main.simp bootstrap/simpc_stage3.lua

# 4. 验证固定点
cmp bootstrap/simpc_stage2.lua bootstrap/simpc_stage3.lua

# 项目模式构建与检查
luajit bootstrap/simpc_stage2.lua build --bundle -o /tmp/selfhost.lua selfhost
luajit bootstrap/simpc_stage2.lua check selfhost

# 或一键执行全部验证
./selfhost/verify.sh
```

自举 CLI 支持：

- `simpc INPUT.simp OUTPUT.lua`：单文件/同目录模块编译
- `simpc build [--bundle] [-o OUTPUT] [项目目录|文件]`：项目或文件编译；支持 `simp.toml`、`src/main.simp`、`src/lib.simp`、`[workspace]`、`[replace]`、本地工作表包与远端 git 依赖
- `simpc check [项目目录|文件]`：递归收集 `src/`、工作区成员和替换包中的全部 `.simp` 文件，汇总报告词法/语法诊断，再执行模块解析与代码生成检查
- `simpc init MODULE`、`simpc add [--kind KIND] [--entry FILE] [Alias] REPO@v1.2.3`、`simpc sync [--locked]`、`simpc tidy`、`simpc vendor`：清单维护、远端依赖拉取缓存、SHA-256 锁文件校验与 vendor 快照（含逐文件哈希）
- 远端依赖默认缓存在 `$SIMP_CACHE` 或 `$HOME/.cache/simp/mod`；支持 `file:///` 本地仓库与 `https://`/`github.com` 仓库标签，缓存命中会校验树哈希并检测损坏
- `kind = "lua"` 依赖会嵌入 Lua 入口并导出模块表；`kind = "c"` 依赖会解析 C 签名、用 `cc` 编译共享库并通过 LuaJIT FFI 封装
- 项目构建会写入合法 JSON 格式的 `.simp/cache/build.json`，源码、运行时、模块与外部依赖摘要未变化时复用已有输出
- 错误诊断包含 `文件:行:列`；Parser 支持语句级错误恢复与同一文件多诊断收集；词法器检查未终止字符串、原始字符串、多行字符串和注释

`selfhost/runtime.lua` 是独立的引导运行时与 Prelude 源文件，编辑器可以直接按 Lua 高亮。`selfhost/src/Runtime.simp` 使用 Simp 文件 IO（`read_file`、`path_exists`、`env`、`cwd` 等）在编译期读取它，并把内容写到生成 Lua 文件开头；自举编译器源码中不再嵌入长 Lua 字符串。

运行时查找顺序：

1. 环境变量 `SIMP_RUNTIME` 指定的文件
2. 从输入文件/项目目录向上查找 `runtime.lua` 与 `selfhost/runtime.lua`
3. 当前工作目录下的 `runtime.lua` 与 `selfhost/runtime.lua`

生成出的程序仍是自包含纯 Lua 文件；只有编译阶段需要读取 `runtime.lua`。修改运行时源码后直接运行 `verify.sh` 即可。

## 冻结 bootstrap seed 与维护规则

- `bootstrap/simpc_seed.lua` 是冻结的自举编译器 seed；`selfhost/bootstrap_seed.sha256` 记录其 SHA-256。
- `selfhost/bootstrap-version.txt` 记录最低 bootstrap 版本（当前 `6`）。每次升级自举编译器语法或运行时接口时，需要重新生成 stage2、更新 seed、哈希和版本号。
- `./selfhost/verify_seed.sh` 校验 seed 哈希，并验证 seed 能编译当前 `selfhost/src/main.simp` 得到与 seed 字节一致的下一阶段，以及运行基础示例。
- CI 工作流 `.github/workflows/bootstrap.yml` 执行 Go 测试、`selfhost/verify.sh` 与 `selfhost/verify_seed.sh`。
- 默认发行入口仍是 Go 版 `simp`，负责完整检查/LSP/原生 clx/C 外部依赖；自举 `simpc` 是纯 Lua 辅助工具链入口。
