# Simp

过程式动态语言编译器原型。前端是自研的 Go 词法器和递归下降/Pratt 解析器（`internal/syntax`、`internal/parse`），生成带完整行列位置的 AST；语义检查、按需查询引擎、错误恢复桩和 Lua 生成都共享这一棵语法树。编译器输出包含运行时的单个 Lua 文件，无需单独复制 `.lua` 库。

编译器链路不依赖 tree-sitter。依赖 `github.com/odvcencio/gotreesitter` 的实验性缩进语法单独隔离在 `internal/gotreesitter/grammar`，只作为可选的语法定义/导出参考，不被 `cmd/simp`、解析器、检查器或构建流程导入。

## 运行

```sh
go build -o simp ./cmd/simp
./simp examples/basics/hello_world.simp
luajit target/luajit/debug/single/examples/basics/hello_world.lua

# -o 指定输出位置，-o - 输出到标准输出
./simp -o pipeline.lua examples/showcase/decorated_pipeline.simp
luajit pipeline.lua
```

[示例索引与测试方法](examples/README.md) 包含从基础语法到跨语言项目的完整示例。

传入项目目录时入口为 `src/main.simp`，可选的 `src/lib.simp` 在入口前加载；`simp build` 是同一个入口。`use Foo.bar` 从入口目录的 `Foo.simp` 或 `Foo/mod.simp` 加载 `Foo`，文件内不必再包同名 `mod`，也可以在同一文件中定义嵌套模块。需要 Git 依赖的项目参见 [包管理与跨语言构建](PACKAGES.md)。

```sh
# 静态检查：普通输出用 lipgloss 渲染源码行、波浪线和关联位置；--json 输出协议诊断
./simp check examples/basics/hello_world.simp
./simp check --json examples/projects/trail_report

# 常驻语言服务器（stdio JSON-RPC，LSP）
./simp serve
```

## 代码结构

| 目录                            | 内容                                                                  |
| ------------------------------- | --------------------------------------------------------------------- |
| `cmd/simp`                      | 命令行入口，分发 build/check/serve 和包管理命令                       |
| `internal/syntax`               | 纯 Go 词法器：字面量/注释屏蔽、位置 Token、缩进、文档注释、宏展开     |
| `internal/ast`                  | 带源码 span 的语法树节点                                              |
| `internal/parse`                | 递归下降 + Pratt 解析器，单文件多错误恢复，产出 `ast.File`            |
| `internal/check`                | 链式作用域、变量/函数/模块符号、语义诊断、接口与可达性分析            |
| `internal/diag`                 | 与 `go.lsp.dev/protocol` 兼容的 Diagnostic、源码索引、lipgloss 渲染器 |
| `internal/db`                   | Salsa 风格红绿增量查询引擎（按需计算、依赖追踪、early cutoff）        |
| `internal/analyze`              | 常驻查询会话：parse / interface / diagnostics / lower 查询            |
| `internal/lower`                | AST 降级为 Lua，生成器、装饰器、多子句匹配和错误桩                    |
| `internal/pipeline`             | 单单元编译流水线：严格模式、带错误运行、未调用函数打桩                |
| `internal/serve`                | 常驻 LSP：增量编辑、诊断、语义高亮、导航/hover/补全/签名帮助/重命名   |
| `internal/luaruntime`           | 嵌入每个产物的 Lua 运行时源文件                                       |
| `internal/compiler`             | 旧版解析+生成参考实现与运行时装配 `WithRuntime`                       |
| `internal/cinter`               | C 签名扫描、Lua C API 桥接、C 源码包编译                              |
| `internal/packages`             | 清单、版本解析、缓存、vendor、Lua 包加载                              |
| `internal/build`                | 源文件加载、多包链接、输出布局、build/check 命令                      |
| `internal/gotreesitter/grammar` | 可选的 gotreesitter 缩进语法实验，不进入编译器链路                    |
| `internal/testutil`             | 测试共用的临时目录和工具检查                                          |
| `examples`                      | 可运行案例与预期输出                                                  |
| `vscode-extension`              | VS Code 扩展（pnpm + TypeScript + vscode-languageclient）             |

依赖方向是单向的：syntax → parse → check/lower → pipeline → build；parse/check/lower 也被 analyze → serve 复用。tree-sitter 依赖只存在于可选的 `internal/gotreesitter/grammar`。

## 构建输出

构建产物统一放在项目的 `target/` 下，两条轴线分别对应两类产物：

```text
target/
├── luajit/                    # Lua 产物按 Lua 版本分：--target > simp.toml 的 target > luajit
│   ├── debug/
│   │   ├── single/examples/basics/hello_world.lua   # 单文件：保留相对路径
│   │   ├── split/main.lua     # 项目：同目录还有 simpdep*.lua、Lua 库目录、C 库的 .so
│   │   └── bundle/main.lua    # --bundle：单个 Lua 文件
│   └── release/
└── linux-amd64/               # clx 原生产物按操作系统-架构分
    ├── debug/<项目名>
    └── release/<项目名>
```

| 选项                                      | 含义                                                                              |
| ----------------------------------------- | --------------------------------------------------------------------------------- |
| `--profile debug\|release` 或 `--release` | 构建配置，默认 `debug`                                                            |
| `--target luajit\|lua5.4\|lua5.5`         | Lua 产物的目标版本，同时用于依赖兼容性检查                                        |
| `--target <os>-<arch>`                    | 仅用于 `--native`，必须等于宿主平台                                               |
| `-o <路径>` 或 `-o -`                     | 覆盖默认位置；`-o -` 只用于 Lua 产物                                              |
| `--strict`                                | 默认模式：出现任何 error 级诊断就拒绝生成产物                                     |
| `--defer-errors`                          | 带错误运行：把出错子句/语句替换为运行时 `error("simp: ...")` 桩，其余代码照常生成 |
| `--stub-unused`                           | 用运行时 panic 桩替换 `check.Reachable` 判定的不可达函数子句                      |

配置对产物的影响：原生 `debug` 向 clx 传 `--debug`、C 代码用 `-O0 -g`，`release` 传 `--fast`、C 代码用 `-O2`。Lua 产物在两种配置下内容相同，配置只用于隔离目录。

没有 `simp.toml` 的单文件从当前目录写 `target/`（保留相对路径）；文件不在当前目录之下时写在源文件旁边。clx 只能为宿主平台生成程序，请求其他平台的原生目标会报错，不会把宿主二进制放进别的平台目录。

## 检查、诊断与 LSP

诊断对象就是 `protocol.Diagnostic`（`go.lsp.dev/protocol`），包含 UTF-16 `Range`、`Severity`、`Code`、`Message`、`Source` 和可选的 `RelatedInformation`。命令行 `simp check`、`simp build` 的报错渲染和 `simp serve` 的 `textDocument/publishDiagnostics` 使用同一套诊断值。

- `simp check [--json] [file|project]`：解析并检查单文件、项目 `src/` 下所有 `.simp` 文件；普通输出显示源码行、波浪线和关联声明位置；`--json` 输出按文件组织的协议诊断数组；有 error 时退出码为 1。
- 解析器、词法器和检查器都不在第一个错误处停下：一次运行收集尽可能多的诊断，并用 `ast.ErrorStmt` / `ast.ErrorExpr` 占位继续遍历。
- `simp serve` 实现 `initialize`、`textDocument/didOpen`、`textDocument/didChange`（支持 UTF-16 增量和全文修改）、`textDocument/didClose`、`shutdown`/`exit`，以及：
  - **持久化诊断存储**：项目的诊断缓存在 `.simp/cache/diagnostics.json`（按源文件相对路径记录 `protocol.Diagnostic` 列表，干净文件也有空诊断条目）。收到 `initialized` 后扫描项目 `src/` 下全部 `.simp`：有缓存的文件立即发布上次诊断，不重新分析，等文件被重新打开时再刷新；没有缓存的文件在后台用独立查询会话诊断并写回磁盘缓存，不会阻塞编辑器初始化。打开、修改、保存上下文更新、关闭项目文件时同步更新缓存并发布诊断；即使只打开单个文件，也会加载同项目其他模块用于解析与后台诊断。
  - `textDocument/definition`、`textDocument/declaration`、`textDocument/references`、`textDocument/documentHighlight`、`textDocument/rename` + `prepareRename`（含跨打开文件符号解析和 `use` 导入）；
  - `textDocument/hover`（函数头、泛型、多子句、`(* ... *)` 文档注释、变量/参数类型）；
  - `textDocument/completion`（作用域符号、内置、关键字、`模块.` 成员补全和 `b.f()` 首参函数回退）；
  - `textDocument/signatureHelp`（函数子句签名、参数标签、文档和当前参数）；
  - `textDocument/documentSymbol`、`workspace/symbol`；
  - `textDocument/semanticTokens/full`。
- VS Code 扩展位于 `vscode-extension/`，使用 **pnpm**：先 `go build -o simp ./cmd/simp`，再在 `vscode-extension/` 下 `pnpm install && pnpm run compile`，通过 F5 启动 Extension Development Host；设置 `simp.executablePath` 可指定服务器路径。详见 [vscode-extension/README.md](vscode-extension/README.md)。
- 语义高亮由自家 AST、类型标注和词法扫描直接产生，不依赖 tree-sitter highlight query。细粒度 token 类型包括：`keywordDeclaration` / `keywordControl` / `keywordOperator`、`boolean`、`builtinConstant`、`namespace`、`type`、`typeParameter`、`function` / `method` / `builtinFunction`、`parameter` / `namedArgument`、`variable`、`property` / `mapKey`、`atom` / `tag`、`decorator`、`label`、`wildcard`、`operator`、`punctuationBracket` / `punctuationDelimiter`、`integer` / `decimal`、`string` / `stringRaw` / `stringMultiline` / `stringDelimiter` / `stringEscape`、`formatStringBrace` / `formatStringPrefix`、`commentLine` / `commentBlock` / `commentDoc` / `commentDelimiter`；声明带 `declaration` 修饰符，`$` 私有名字带 `private` 修饰符。格式化字符串 `"...{expr}..."` 中的 `{}` 及可选 `$`/`#` 前缀有独立 token 类型，`{}` 内的表达式按字符串外相同的规则递归分类。VS Code 扩展在 `package.json` 中声明了这些自定义 token type/modifier 及 `semanticTokenScopes` 映射，可在 Inspect Editor Tokens and Scopes 中逐词检查。
- 查询层以文件为输入，`parse`、`interface`、`diagnostics`、`lua` 为按需查询；只改函数体且不改变导出接口时，导入方不会重新检查（红绿算法的 early cutoff）。
- 语义错误示例：未定义变量/未声明赋值（`undefined-variable`、`undeclared-assignment`）、模块与函数大小写（`name-case`）、未知模块/成员与私有访问（`unknown-module`、`unknown-member`、`private-access`）、循环/标签错误、函数外 `return/yield/?`、未声明类型参数、排序回调里的阻塞通道操作、C 调用字面量函数名检查。

`simp build` 和 `simp check` 的诊断使用原始 `.simp` 文件路径、行号和列号。导入模块时自动添加的模块头和缩进不计入位置。宏生成的代码报错时定位到调用处。括号未闭合时标记左括号并提示缺少的符号；括号错配时标记右括号并附上对应左括号的位置。

### Prelude 集合库

`filter`、`map`、`size`、`sort` 等集合函数由 [collections.simp](internal/prelude/collections.simp) 自动引入。可以用 `filter(books, predicate)` 或 `books.filter(predicate)`，局部同名函数优先。悬停、补全详情、签名帮助和运行时的 `filter[@doc]` 共用函数上方的英文 `(* ... *)` 注释。

Prelude 中的 `Lua.filter` 等名称是内部转发约定，指向 [runtime.lua](internal/luaruntime/runtime.lua) 中的纯 Lua 函数。用户代码直接调用 `filter` 或 `items.filter(...)`。编译器把 Lua 实现和带文档的函数一起写入生成的 `.lua`，集合库无需额外的二进制库或 FFI。`Iterable'T` 描述可遍历的输入，`Fn` 表示回调；这些库签名供编辑器推导和展示，不对运行时集合做额外遍历。

## 字符串和 Lua 标准库

```simp
print("Hello, " + "Simp")
print("Count: " + str(3))
print(Lua.string.upper("simp"))
print(Lua.math.sqrt(2.25))
print(Lua.table.concat(["a", "b"], "-"))
```

`+` 可以拼接两个字符串。混合类型可用 `str` 或字符串插值。`Lua.` 提供 `math`、`string`、`table`、`os` 的常用函数，完整列表见 [stdlib.go](internal/luaruntime/stdlib.go)。`Lua.string.sub` 使用 Lua 从 1 开始的字节下标；传给 Lua 的高精度数值会转为机器数值，可能损失精度。

Simp 语言服务器内置 Lua 和常用 C 函数的补全、悬停和参数提示，无需配置 LuaLS 或 clangd。C 的补全列表仅供参考，实际可调用的函数由目标平台、头文件和桥接支持的签名决定。

### 标准库与链式调用

Prelude 还提供纯 Lua 实现的字符串、Option/Result、Map、函数式集合、高精度数值和文件/路径函数。所有函数都支持点号方法调用，例如 `" a,b ".trim().split(",")`、`[1,2,3].filter(|x|{x > 1}).map(|x|{x * 2})`、`user.entries()` 等。

参考 Rust 的 Option/Result 方法可以通过模式匹配或 `?` 解包，也可以链式调用：

```simp
value := Ok(2).and_then(|x|{Ok(x + 3)}).map(|x|{x * 2})
fallback := None.unwrap_or(7)
parsed := parse_int("42").unwrap_or(0)
```

可用方法包括 `is_some`、`is_none`、`is_ok`、`is_err`、`ok`、`err`、`unwrap`、`unwrap_err`、`unwrap_or`、`unwrap_or_else`、`expect`、`expect_err`、`map_err`、`and_then`、`or`、`or_else`、`ok_or`、`ok_or_else`、`map_or`、`map_or_else`、`flatten`、`zip`、`inspect`、`is_some_and`、`is_ok_and`。`Option` 的 `.map()`、`.filter()` 以及 `Option`/`Result` 的 `.and_then()` 都保持对应类型；`?` 和点号方法可以混用。

字符串方法包括 `split`、`join`、`lower`、`upper`、`trim`、`trim_start`、`trim_end`、`starts_with`、`ends_with`、`replace`、`utf8_len`、`utf8_chars`、`utf8_slice`、`slice` 和 `contains`。Map 方法包括 `entries`、`has_key`、`get_or`、`merge`、`map_values`、`put`、`update`。集合新增 `flat_map`、`filter_map`、`partition`、`group_by`、`unique`、`take`、`skip`、`take_while`、`skip_while`、`min_by`、`max_by`、`sort_by`、`index_of`、`sum_by`。数值库包含 `abs`、`min`、`max`、`clamp`、`floor`、`ceil`、`round`、`gcd`、`divmod`、`parse_int`、`parse_decimal`、`sqrt`、`pow`、`random`、`random_int`、`random_seed`。文件和路径库包含 `read_file`、`write_file`、`read_stdin`、`env`、`cli_args`、`exit`、`path_join`、`path_dirname`、`path_basename`、`path_ext`。完整示例见 [examples/collections/library_stdlib.simp](examples/collections/library_stdlib.simp)。

`Lua.` 内置接口也扩展到 `Lua.string.find/match/gmatch/gsub/byte`、`Lua.math.fmod/modf/random/randomseed`、`Lua.table.insert/remove/sort/pack` 和 `Lua.os.date`。

### 语言服务器类型推导

`simp serve` 在悬停、补全详情和签名帮助中显示推导结果。显式标注优先。例如：

```simp
fun identity'T(x:'T):'T=
    return x
numbers := identity([1,2,3])
doubled := numbers.map(|x|{x * 2})
first, count := (doubled[0], doubled.size())
```

`numbers` 和 `doubled` 显示 `List'Int`，`first` 和 `count` 显示 `Int`。单子句函数的未标注参数可从工作区内的位置实参推导；每次调用独立绑定泛型。推导仅用于编辑器提示，不增加编译错误。变量主要按初始化表达式推导，后续赋值、容器原地修改和复杂守卫可能改变实际类型。无法判断时省略提示，容器中的未知类型显示为 `Any`。

同一分析版本复用符号索引、类型和显示文本。源码变化后，下次请求重建工作区索引，未改动文件复用解析结果。用 `go test ./internal/serve -run '^$' -bench BenchmarkInference -benchmem` 分别测量缓存查询、悬停文本生成和复用语法树时的索引重建；这些基准不包含 JSON-RPC 通信。

## clx 原生构建

本次验证使用 Linux amd64、LuaJIT、Go 1.27.5 和 [clx](https://github.com/samyeyo/clx) 的 `f2c0c8b19c860bcad14d2cf364777f26730a0e6a`。从源码构建 clx 时，本机需要预包含 `climits`：

```sh
git clone https://github.com/samyeyo/clx /tmp/simp-clx
git -C /tmp/simp-clx checkout f2c0c8b19c860bcad14d2cf364777f26730a0e6a
cmake -S /tmp/simp-clx -B /tmp/simp-clx/build -DCMAKE_BUILD_TYPE=Release '-DCMAKE_CXX_FLAGS=-include climits'
cmake --build /tmp/simp-clx/build -j6
export CLX=/tmp/simp-clx/build/clx
./simp --native examples/showcase/factorial_and_scores.simp
./target/linux-amd64/debug/factorial_and_scores
go test ./... -count=1
```

CLI 默认从 PATH 找 `clx`。测试需要 `luajit`，未设置 `CLX` 时跳过原生测试。`internal/build/examples_test.go` 自动发现 `examples/` 下的独立程序和项目，比较 LuaJIT 和原生程序的 stdout 与预期值。

## 调用 C 函数

直接写 `C.函数名(参数)`，不需要先声明签名：

```simp
print(C.abs(-12))
print(C.sqrt(16), C.pow(2, 10))
print(C.strlen("hello, simp"))
```

编译器用 clang 读取系统头文件中被调用函数的签名，生成调用所需的声明；`CLANG` 环境变量可以指定 clang 路径。LuaJIT 产物通过 FFI 调用，原生产物通过 Lua C API 桥接并静态链接。其他 Lua 版本没有 FFI，使用 C 调用的程序在构建时报错。

- 两种写法：`C.abs(x)` 和 `C("abs", x)`，函数名必须是字面量。
- 仍可使用 `cdef("int abs(int);")` 手工声明，用于头文件里没有定义或需要覆盖签名的函数；已声明的函数不再扫描。
- 支持数值标量、`void` 返回和 `const char *` 入参。参数中的 Simp 数值在边界转换为机器数值，超出 double 精度的整数会丢失精度；返回的 64 位整数转换回 Simp 数值。
- 不支持可变参数（如 `printf`）、指针返回、结构体和函数指针。未知函数名或不支持的签名在编译时报错，不会猜测 ABI。
- C 函数直接写 C 标准输出时，原生程序中的输出顺序可能与 Lua 的 `print` 不同，因为两者缓冲刷新时机不同。

C 源码包不需要在 `simp.toml` 里写 `cdef`，签名从 `.c` 文件读取，见 [包管理文档](PACKAGES.md)。

## 函数元信息

`value.name` 是 `value[@name]` 的简写，适用于函数元信息和动态 Map，区别于字符串键 `value["name"]`。Map 支持 `user.profile.name = "Ada"` 并可动态添加字段。调用 `value.f(x)` 时，模块先查导出函数，Map 或函数优先查 `@f` 字段并按 `value[@f](x)` 调用（不插入接收者）；不存在该键才按 `f(value,x)` 调用。字段与同名函数冲突时可显式调用 `f(value,x)`。

顶层 `fun` 名称可以在声明前被其他顶层函数引用，因此支持互相递归；自举编译器也依赖这一行为。

函数使用 Atom 键，不使用 Python 双下划线属性。`[@name]` 是名称，`[@doc]` 是声明前的 `(* 文档 *)`，`[@wrapped]` 是被包装的原函数。缺省文档和原函数为 `None`。

```simp
use FunTools.wraps

fun log_calls(func)=
    @wraps(func)
    fun wrapper(*args, **kwargs)=
        print("calling {func.name}")
        return func(*args, **kwargs)
    return wrapper

(* 两数相加 *)
@log_calls
fun addTwo(x,y:Int):Int=
    return x+y

print(addTwo.doc)
print(addTwo(1,y=2))
```

闭包可以写为 `|x|{y:=x*x; y+1}`，末尾表达式隐式返回，不加分号。普通函数只有 `return` 显式返回，否则返回 `None`。同名函数的模式子句应相邻，按顺序匹配，可用 `when` 守卫。`match` 未命中时跳过。`?` 对 `Ok` / `Some` 解包，对 `Err` / `None` 提前返回。

`if` 也可以作为表达式出现在赋值、`return` 和函数参数中，返回分支最后求值的表达式；没有命中分支且没有 `else` 时返回 `None`。分支既可以是缩进块，也可以是冒号后的单行表达式，并支持 `elif`。

```simp
sign := if n > 0:
    1
elif n < 0:
    -1
else:
    0

label := if n == 0: "zero" else: "other"
print(if ready: "ok" else: "wait")
```

`efor i, item in xs:` 是 `for i, item in enumerate(xs):` 的简写：索引从 0 开始，循环变量按 `(索引, 元素)` 元组匹配，因此同样支持记录和列表模式，例如 `efor i, User%{name:name} in users:`。完整示例见 [examples/basics/control_values.simp](examples/basics/control_values.simp)。

`while`、`loop`、`for`、`efor` 也可以作为表达式并返回值，`break value` 提供循环结果；条件自然结束或迭代器耗尽时返回 `None`。

```simp
fun first_factor(n)=
    result := for candidate in range(2, n):
        if n % candidate == 0:
            break candidate
    return result

doubled := loop:
    break 21 * 2
```

完整示例见 [examples/basics/loop_values.simp](examples/basics/loop_values.simp)。

`match` 也可以作为表达式返回首个命中分支的最后一个表达式；无匹配时返回 `None`。块分支可以包含声明和多条语句。

```simp
fun parse_result(value)=
    return match value:
        Ok(v) => v
        Err(@missing) => 0
        Err(_) => -1
```

编译器会对 `match` 分支和多子句函数给出 `unreachable-pattern`（被前面的无守卫分支完全覆盖）和 `non-exhaustive-match`（缺少 `None`、`Some(_)`、`Ok(_)`、`Err(_)`、`true`/`false`、`[]`、`[ _ | _ ]` 等分支）警告。警告不会阻止生成代码，但会在 CLI 和编辑器中显示。

`?` 现在是完整的表达式操作符：可用于 `&&`/`||` 的短路操作数、函数参数、`if`/`match` 分支和闭包中。遇到 `Err` 或 `None` 时直接让所在函数返回该值；`Ok`/`Some` 解包出内部值。完整示例见 [examples/effects/expression_propagation.simp](examples/effects/expression_propagation.simp)。

函数头模式也可以解构记录、拆分列表和匹配字符串前缀；同样的模式也能用于 `match`、`for` 和解构声明。Atom 字面量写 `@admin`，冒号后的普通名称绑定字段，例如 `name:name` 把字段 `name` 绑定为变量 `name`。

```simp
fun welcome(User%{role:@admin, name:name})=
    return "管理员 {name}，你好"
fun welcome(user)=
    return "未知用户"

fun sum([])=
    return 0
fun sum([head | tail])=
    return head + sum(tail)

fun handle("/api/v2/" <> rest)=
    return (@v2, rest)
fun handle("/api/" + rest)=
    return (@v1, rest)
fun handle(path)=
    return (@other, path)
```

`[head | tail]` 要求至少一个元素，`tail` 是剩余元素组成的新列表；`[first, second | rest]` 保留前两项，也可嵌套记录或其它模式。字符串前缀模式要求左侧是不含插值的字符串字面量，右侧可以是任意模式；`<>`、`+`、`..` 均可表示前缀拆分，剩余字符串绑定到右侧。完整示例见 [examples/patterns/function_heads.simp](examples/patterns/function_heads.simp)。

模式中的普通变量总是建立新绑定，即使外层已有同名变量。`^name` 是 Pin 操作符，表示匹配外层已有变量的当前值，而不是重新绑定；在 `match`、函数头参数和记录字段中都可以使用。同一模式内重复出现的裸变量表示相等约束，例如 `fun same(x, x)` 匹配两个相等的参数；用 `^x` 指向同一模式刚绑定的变量会报语法诊断。完整示例见 [examples/patterns/pin_and_rebind.simp](examples/patterns/pin_and_rebind.simp)。

```simp
target := "Ada"
fun is_target(^target)=
    return true
fun is_target(_)=
    return false
```

函数默认参数使用 `\\`，默认参数必须是末尾的简单变量，在调用时求值，并可以引用前面的参数或默认值；带默认参数的函数也支持模式前缀子句。

```simp
fun greet(name, greeting: Str \\ "Hello")=
    return "{greeting}, {name}"

fun ladder(a, b \\ 2, c \\ b + 1)=
    return a + b + c

print(greet("Ada"))       // Hello, Ada
print(greet("Ada", "Hi")) // Hi, Ada
print(ladder(10))         // 15
```

默认参数不能与 `*args` / `**kwargs` 组合，匿名闭包也不支持默认参数。完整示例见 [examples/functions/default_arguments.simp](examples/functions/default_arguments.simp)。

```simp
name := "Ada"
u:User = {@name, scores:[1,2,3]}
a,b := (u[@name], u[@scores])
b.push_back(4)
print(a, b.map(|x|{x*x}).sum())
```

`User%{name:"Ada"}` 是带类型名的 Map，`{[expr]:value}` 支持计算键。List 从零开始，`slice` 和范围 `erase` 的右边界不包含在内。常用操作见 `internal/luaruntime/runtime.lua`。模块首字母大写，函数首字母小写；模块内 `$` 开头的变量和 `mod $internal:` 不导出。`use A...` 和 `use A.{B,C...,f}` 可批量引入。

## 泛型与 Actor 并发

类型实参使用单引号：`List'Book`、`Map'Str'Int`、`List'List'Book`。多参数中嵌套的复合类型用括号分组，例如 `Tuple'Int'(List'Book)`。函数头声明的 `'T` 在 `List'T` 中表示类型变量；`List'Book` 中未声明为泛型的 `Book` 表示具体类型。旧的方括号类型标注需要迁移；列表字面量和下标仍用方括号。

```simp
fun accepts'T(book:Book%{@aa,"str_key",'T}, key:'T)=
    return true
fun accepts(book,key)=
    return false

book := Book%{aa:false, "str_key":1, [3]:"extra"}
print(accepts(book, 7)) // true
print(accepts(book, "text")) // false
```

`Book%{@aa,"str_key",'T}` 要求一张名为 `Book` 的 Map 同时包含原子键 `@aa`、字符串键 `"str_key"`，以及至少一个类型与 `'T` 匹配的其他键。可以写多个泛型键约束，例如 `Book%{@aa,"str_key",'K,'V}`：除必需键外，每个泛型键都需要一个互不相同的额外键，其键类型匹配对应泛型；其余额外键允许存在。只检查键类型，不限制对应值。可以省略泛型键，或只写 `Book` 来匹配任意字段的同名记录。

类型别名使用 `typedef`，支持非泛型别名、泛型别名和联合类型，并在声明后自动展开到类型标注中：

```simp
typedef UserId = Int
typedef Names = List'Str
typedef Box'T = List'T
typedef Number = Int | Decimal

fun make(id:UserId, names:Names):Box'UserId=
    return [id, names.len()]
```

别名是文件内的语法声明，不参与运行时类型身份；完整示例见 [examples/generics/type_alias_and_map_keys.simp](examples/generics/type_alias_and_map_keys.simp)。

```simp
fun same'a(x,y:'a):'a=
    return x

fun put(ch, v)=
    ch <- v

ch := chan()
go put(ch, same(10,20))
select:
    case n := <-ch:
        print(n)
```

同一次子句匹配时，同名泛型参数绑定相同的动态类型，显式返回也会检查。`same(1,"abc")` 不匹配该子句；下一次调用重新绑定。`List'a` 检查各元素，`Option'a` 遇到 `None` 时暂不绑定。整数值和带小数部分的值、单字符和多字符按值区分。Map 类型名不固定字段集合。

## Actor 并发模型（推荐）

Simp 的并发以无共享（shared-nothing）Actor 模型为默认推荐：每个 Actor 拥有隔离的状态和 FIFO 邮箱，消息在边界按值复制，Actor 之间只通过 Pid 和消息通信。`actor` 定义、`spawn` 与 `@tag(...)` 消息语法在 Go 版和自举编译器中都可用。

### 定义 Actor：`state` + `on` 模式处理

```simp
actor Counter(initial):
    state count: Int = initial

    on @add(n) when n > 0:
        count = count + n
        return count

    on @get:
        return count

    on @stop:
        stop()

    on _:
        return None
```

- `actor Name(params):` 声明行为定义；构造参数在 Actor 启动时求值并深拷贝，只用于初始化 `state`（handler 看不到构造参数，需要保留的值请写进 state）。
- `state name [: Type] = expr` 必须写在所有 `on` 之前；后续 state 初始化可以引用参数和前面的 state，类型标注仍走运行期 `R.typed` 检查。
- `on pattern [when guard]:` 复用完整的模式匹配（Atom、标签、List、Tuple、Map、Pin、守卫等），按源码顺序选择第一个匹配的处理分支；`_` 是兜底。
- `@get` 是 Atom 消息，`@add(n)` 是带载荷的标签值（通用语法 `@name(args...)`，也可用于 `match` 和普通数据）。handler 的 `return v` 在 `ask` 时作为回复值返回；异步 `<-` 发送会忽略返回值。
- 没有处理分支匹配消息时 Actor 以 `unhandled actor message for Name: ...` 崩溃；可以用 `crash(reason)` 显式失败，用 `stop(reason)` 正常停止（默认原因 `@normal`）。
- 状态只能由 Actor 自己的 handler 读写；其他 Actor 和创建者拿不到内部 state 表。

### 创建、发送、请求与监督

```simp
counter := spawn Counter(10) as @counter
counter <- @add(5)          // 异步发送，按值复制
print(counter.ask(@get))    // Ok(15)
print(is_pid(counter), is_some(whereis(@counter)))
counter.ask(@stop)          // 正常停止并注销名字
print(whereis(@counter))    // None
```

- `pid := spawn Actor(args...)` 创建 Actor 并返回 Pid；可选 `as @name` 注册名字（重名会报错，停止后释放）。`whereis(@name)` 返回 `Option'Pid`，`is_pid(v)` 检查 Pid 能力。
- `pid <- msg` 或 `send(pid, msg)` 异步发送；`ask(pid, msg)` 或 `pid.ask(msg)` 同步请求并返回 `Result`：成功为 `Ok(handler 返回值)`，Actor 已停止或 handler 崩溃为 `Err(原因)`。`ask` 会阻塞当前协程并推动协作式调度器，也支持在 handler 中嵌套请求其它 Actor。
- `stop()` / `stop(reason)` 在 handler 内请求正常停止；`crash(reason)` 让 handler 抛出错误。停止时会为邮箱中尚未处理的请求回复 `Err(reason)`。
- `monitor(pid)` / `demonitor(pid)` 在 handler 内使用：被监视 Actor 停止或崩溃时，监视者邮箱会收到 `@down(pid, reason)` 消息，可据此实现监督者重启子 Actor，见 [actor_supervisor.simp](examples/concurrency/actor_supervisor.simp)。
- `upgrade(pid, NewActor)` 热替换行为定义并保留当前 state 表，用于 BEAM 风格的热代码升级；新旧定义应使用兼容的 state 字段，见 [actor_upgrade.simp](examples/concurrency/actor_upgrade.simp)。

### 无共享边界与调度

- **边界复制**：`spawn` 参数、入站消息和 `ask` 的返回值都会深拷贝 `List`、`Map`、`Tuple`、标签值等可变数据；数字、字符串、Atom 不可变，Pid 作为不透明能力按引用传递。把外部列表交给 Actor 或从 Actor 取回列表后，任一方修改都不会影响另一方，见 [actor_isolation.simp](examples/concurrency/actor_isolation.simp)。
- **禁止共享可执行/同步对象**：闭包/函数、通道、任务、生成器不能作为 Actor 消息发送，运行时会报错；需要协作时发送 Pid 和消息，而不是共享可变内存。
- **调度**：仍运行在单线程协作式调度器上。每个 Actor 按 FIFO 邮箱一次处理一条消息，处理完主动 `yield` 让出，被唤醒的任务回到队尾；阻塞的 `ask`/通道操作会挂起协程。主线程不阻塞、不 `ask` 时后台 Actor 不会自动获得执行，纯计算 handler 也不会被抢占，不提供多核并行。
- **扩展准备**：状态隔离、纯数据消息、Pid 能力、监督消息和热升级构成了 BEAM/Unison 风格扩展的基础；后续可以在不改变语言层消息协议的前提下，把 Actor 迁移到独立 Lua Worker/宿主调度器，或为数据消息增加内容寻址/跨节点传递。

更多完整可运行示例：[actor_counter.simp](examples/concurrency/actor_counter.simp)、[actor_isolation.simp](examples/concurrency/actor_isolation.simp)、[actor_supervisor.simp](examples/concurrency/actor_supervisor.simp)、[actor_upgrade.simp](examples/concurrency/actor_upgrade.simp)。

### 兼容的通道与任务语法

旧的 CSP 风格语法继续保留以兼容已有程序：`go f(x)` 先求值再排队，`chan()` 无缓冲、`chan(n)` 容量为 n、`channel()` 无界，`ch <- v` / `send` / `recv` / `<-ch` / `select` 与 `close` 保持原有行为。`select` 支持 `case ch <- value:`、`case <-ch:` 和 `default:`，多个就绪分支按源码顺序选择；`<-ch` 在关闭并排空后得到 `None`。`spawn(fn, ...)` + `join` 是任务内置函数，和 `spawn Actor(...)` 的 Actor 语法按上下文区分。

通道和 `go` 任务共享同一个 Lua 状态，通道传递的是对象引用而不是共享无共享保证；新并发代码应优先使用 Actor。通道的 `go`/`join`/`yield` 都只在阻塞、主动让出时调度，主程序退出不会自动等待所有任务；编译器检查部分内联排序回调的阻塞操作，未做完整的闭包捕获或跨函数阻塞分析。

## 自举编译器与固定点

`selfhost/` 是一个标准 Simp 项目，使用 `simp.toml` 和 `src/` 模块管理自举编译器（Lexer、Parser、Codegen、Types、Macros、Modules、Project、Runtime、main）。Lua 引导运行时保存在独立的 `selfhost/runtime.lua` 中以便高亮，自举编译器通过 Simp 文件 IO 在编译期读取它。构建与固定点验证：

```bash
./selfhost/verify.sh
./selfhost/verify_seed.sh
```

`bootstrap/simpc_seed.lua` 是冻结的纯 Lua bootstrap seed，可独立运行：

```bash
luajit bootstrap/simpc_seed.lua selfhost/src/main.simp /tmp/simpc.lua
luajit bootstrap/simpc_seed.lua build --bundle -o /tmp/selfhost.lua selfhost
luajit bootstrap/simpc_seed.lua check selfhost
```

自举 CLI 支持 `INPUT.simp OUTPUT.lua`、`build`、`check`、`init`、`add`、`sync [--locked]`、`tidy` 和 `vendor`，项目构建支持本地 `[workspace]`/`[replace]` 依赖、远端 git 依赖缓存同步、SHA-256 锁文件校验、`kind = "lua"`/`"c"` 外部依赖、vendor 快照与 `.simp/cache/build.json` 增量缓存。解析器支持语句级错误恢复与多诊断收集，`simpc check` 会汇总项目所有源码文件的诊断。LSP、原生 clx 与完整语义检查仍由 Go 版 `simp` 提供。

## 能力边界

- 类型标注用于运行时匹配与检查；命名 Map 按类型名区分，允许动态扩展。Char 使用单个 UTF-8 字符的字符串表示，字符串下标仍按字节。复合 Map 键按对象身份检索。
- Int 和 Decimal 以十进制字符串进行大数计算。循环小数除法截取 34 位有效数字，幂仅支持整数指数。`?` 通过函数边界捕获实现提前返回；`yield` 与 `?` 混用时依赖目标 Lua 的跨 `pcall` 让出能力。
- `macro` 是受限的源码模板，支持 `{{x}}` 和缩进式 `{% if ... %}`、`{% for ... %}`，不是完整的编译期 Simp 执行器。示例见 `internal/syntax/macro_test.go`。
- 无共享 Actor 模型与旧的 `go`/`spawn`/`join`/`channel`/`send`/`recv` 都运行在单线程协作式调度器上，不提供多核并行；Actor 消息按值复制并禁止发送函数/通道，旧通道仍共享引用。生成器由 `yield` 构造，单次消费。
- C 调用依赖 clang 读取签名、`cc` 和 `ar` 生成桥接代码，clx 模式下还需要 clx 相邻的 `../include`。只运行可信源码，手工 `cdef` 必须与实际 ABI 相符。
