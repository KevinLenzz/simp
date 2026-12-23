# Simp

过程式动态语言。编译器完全自举：源码位于 `selfhost/`，使用 Simp 编写；运行时与 Prelude 位于 `selfhost/runtime.lua`，使用纯 Lua 实现；生成的程序是包含运行时的单个 Lua 文件，不依赖 Go 编译器或外部分发二进制库。

自举编译器通过冻结的纯 Lua seed 引导，仓库根目录的 `./simp` 包装脚本直接使用 LuaJIT 运行该 seed。也可以使用 `selfhost/build_native.sh` 调用 [clx](https://github.com/samyeyo/clx) 将编译器自身编译为单个原生二进制 `./simpc`（内嵌目标运行时源码，脱离仓库目录也可独立运行）；`./simpc serve --stdio` 启动 Simp 编写的语言服务器，配合 [TypeScript VS Code 扩展](vscode-extension/README.md) 使用。编译器和语言服务器均无需 Go 工具链。

```sh
CLX=/path/to/clx ./selfhost/build_native.sh        # 生成仓库根目录 ./simpc
./simpc --help
./simpc check examples/basics/hello_world.simp
```

## 运行

```sh
./simp examples/basics/hello_world.simp
luajit target/luajit/debug/single/examples/basics/hello_world.lua

# -o 指定输出位置，-o - 输出到标准输出
./simp -o pipeline.lua examples/showcase/decorated_pipeline.simp
luajit pipeline.lua

# 直接用冻结 seed 运行
luajit bootstrap/simpc_seed.lua -o pipeline.lua examples/showcase/decorated_pipeline.simp
```

[示例索引与测试方法](examples/README.md) 包含从基础语法到跨语言项目的完整示例。

传入项目目录时入口为 `src/main.simp`，可选的 `src/lib.simp` 在入口前加载；`simp build` 是同一个入口。`use Foo.bar` 从入口目录的 `Foo.simp` 或 `Foo/mod.simp` 加载 `Foo`，文件内不必再包同名 `mod`，也可以在同一文件中定义嵌套模块。需要 Git 依赖的项目参见 [包管理与跨语言构建](PACKAGES.md)。

```sh
# 静态检查：
./simp check examples/basics/hello_world.simp
./simp check --json examples/projects/trail_report

# 构建与检查自举编译器自身
./simp build --bundle -o /tmp/selfhost.lua selfhost
./simp check selfhost
```

## 代码结构

| 目录 / 文件 | 内容 |
| ----------- | ---- |
| `selfhost/src/main.simp` | 命令行入口，分发 build/check 和包管理命令，输出布局与构建缓存 |
| `selfhost/src/Lexer.simp` | 词法器：字面量/注释、缩进、文档注释与位置 Token |
| `selfhost/src/Parser.simp` | 递归下降 + Pratt 解析器，单文件多错误恢复与源码位置 side-table |
| `selfhost/src/Check.simp` | 语义检查：作用域、模块/私有、控制流、Actor/效应、穷尽性警告、错误节点收集 |
| `selfhost/src/Reach.simp` | 函数可达性分析，用于 `--stub-unused` |
| `selfhost/src/Codegen.simp` | Lua 代码生成、模式匹配、装饰器、Actor、代数效应与错误桩 |
| `selfhost/src/Types.simp` | 类型标注解析、别名展开与运行期类型描述编码 |
| `selfhost/src/Macros.simp` | 卫生 AST 宏：定义收集、模板求值、卫生重命名与错误诊断 |
| `selfhost/src/Frontend.simp` | 统一源码入口：收集宏、词法/语法解析并展开宏 |
| `selfhost/src/Modules.simp` | `use` 模块加载与诊断 |
| `selfhost/src/Project.simp` | 清单校验、工作区/替换依赖、锁文件、Lua/C 依赖、原生 Lua C 模块、宿主表与 vendor |
| `selfhost/src/Runtime.simp` | 通过 Simp 文件 IO 在编译期读取 `runtime.lua` |
| `selfhost/runtime.lua` | 纯 Lua 运行时与 Prelude（Actor、代数效应、集合库、C FFI 辅助） |
| `selfhost/verify.sh` | 固定点与完整示例/项目/CLI/包管理回归 |
| `selfhost/verify_seed.sh` | 冻结 bootstrap seed 校验 |
| `selfhost/build_native.sh` | 使用 clx 构建内嵌目标运行时的单个原生编译器 `simpc` |
| `bootstrap/simpc_seed.lua` | 冻结的纯 Lua 自举编译器 seed |
| `simp` | 仓库根目录的 LuaJIT seed 启动包装脚本 |
| `examples` | 可运行案例与预期输出 |

## 构建输出

构建产物放在项目的 `target/` 下：

```text
target/
└── luajit/                    # --target > simp.toml 的 target > luajit
    ├── debug/
    │   ├── single/examples/basics/hello_world.lua   # 单文件：保留相对路径
    │   ├── split/main.lua     # 项目默认输出
    │   └── bundle/main.lua    # --bundle
    └── release/
```

| 选项 | 含义 |
| ---- | ---- |
| `--profile debug\|release` 或 `--release` | 构建配置，默认 `debug` |
| `--target luajit\|lua5.4\|lua5.5` | Lua 目标版本（用于输出目录和依赖检查） |
| `-o <路径>` 或 `-o -` | 覆盖默认位置；`-o -` 输出到标准输出 |
| `--bundle` / `-b` | 选择项目 `bundle/` 输出路径 |
| `--strict` | 默认模式：出现任何 error 级诊断就拒绝生成产物 |
| `--defer-errors` | 带错误运行：把出错子句/语句替换为运行时 `error("simp: 代码: 消息")` 桩 |
| `--stub-unused` | 用运行时错误桩替换可达性分析判定的不可达函数 |
| `--locked` | 仅 `build`：先以冻结模式校验 `simp.lock` |

自举编译器统一生成包含运行时的单文件 Lua；`split/` 与 `bundle/` 目前只是默认输出布局的差别。没有 `simp.toml` 的单文件默认写到当前目录的 `target/`（保留相对路径）；文件不在当前目录之下时写在源文件旁边的 `target/`。项目非 `--bundle` 且显式 `-o 目录` 时写入 `目录/main.lua`。

## 检查、诊断

`simp check [--json] [file|project]` 解析并检查单文件或项目 `src/` 下的全部 `.simp` 文件（包含工作区成员与本地替换包）；有 error 时退出码为 1，只有 warning 时仍返回 0。

- 诊断包含 `文件:行:列`、严重级别、稳定的错误码和消息。错误码包括 `undefined-variable`、`undeclared-assignment`、`unknown-module`、`unknown-member`、`private-access`、`name-case`、`break-outside-loop`、`unknown-label`、`outside-function`、`undeclared-type-parameter`、`blocking-callback`、`duplicate-definition`、`unreachable-pattern`、`non-exhaustive-match`、`unsupported-keyword`、`syntax` 等。
- 词法器、解析器和检查器都不在第一个错误处停止：一次运行收集尽可能多的诊断，并在恢复后继续遍历；`--defer-errors` 生成可运行的错误桩。
- 语义检查涵盖链式作用域、模块导出/私有成员、`use` 通配与具名导入、函数/模块大小写、循环与标签、函数外 `return/yield/?`、类型参数、排序回调里的阻塞操作、`C(...)` 字面量函数名、Actor state/handler、effect/handler 子句和重复定义。
- `check` 对 `match` 分支和多子句函数给出穷尽性警告；`--stub-unused` 使用函数可达性分析为不可达函数生成运行时错误桩。
- 终端显示出错源码、下划线和错误码。文件位置使用从 1 开始的行号和字节列。变量或模块成员拼写接近已有名称时，检查器会尝试给出建议。
- `--json` 输出按文件组织的数组，每项包含 `file` 与 `diagnostics`；诊断字段包括零基 `range`（`start`/`end` 的 `line`/`character`）、`severity`（1 error / 2 warning）、`code`、`source: "simp"` 和 `message`。与 LSP 一致，`character` 使用 UTF-16 码元，结束位置不包含在范围内。

例如，已有变量 `total` 时，`print(toatl)` 的诊断如下：

```text
simpc: main.simp:2:7: undefined variable "toatl"; did you mean "total"?
  | print(toatl)
  |       ^~~~~ [undefined-variable]
```

### Prelude 集合库

`filter`、`map`、`size`、`sort` 等集合函数由纯 Lua 运行时自动提供，可用 `filter(books, predicate)` 或 `books.filter(predicate)` 调用，局部同名函数优先。`selfhost/runtime.lua` 内嵌了完整的 Prelude，无需额外的二进制库或 FFI。

## 字符串和 Lua 标准库

```simp
print("Hello, " + "Simp")
print("Count: " + str(3))
print(Lua.string.upper("simp"))
print(Lua.math.sqrt(2.25))
print(Lua.table.concat(["a", "b"], "-"))
```

`+` 可以拼接两个字符串。混合类型可用 `str` 或字符串插值。`Lua.` 提供 `math`、`string`、`table`、`os` 的常用函数，完整列表见 `selfhost/runtime.lua` 中的 `R.Lua` 定义。`Lua.string.sub` 使用 Lua 从 1 开始的字节下标；传给 Lua 的高精度数值会转为机器数值，可能损失精度。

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

## 调用 C 函数

直接写 `C.函数名(参数)` 或 `C("函数名", 参数)`，函数名必须是字面量：

```simp
print(C.abs(-12))
print(C.sqrt(16), C.pow(2, 10))
print(C.strlen("hello, simp"))
```

当前 Lua 运行时预声明了常用 C 标准库函数（`abs`/`labs`/`fabs`、`sqrt`/`pow`/`floor`/`ceil`/`round`、`exp`/`log`、三角函数、`strlen`/`strcmp`/`strncmp`/`strcpy`/`strcat`、`atoi`/`atol`、`toupper`/`tolower`、`is*` 等），LuaJIT 构建通过 FFI 调用；clx 原生构建生成 C 桥接归档。其他函数可用 `cdef("int foo(int);")` 手工声明后通过 `C.foo(...)` 调用；不自动扫描任意系统头文件。

## clx 原生构建

自举编译器支持通过 `--native` / `-n` 调用 [clx](https://github.com/samyeyo/clx) 生成原生可执行文件：

```sh
CLX=/path/to/clx ./simp --native -o hello examples/basics/hello_world.simp
./simp build --native --release examples/projects/signal_meter
```

也可以把 `clx` 加入 `PATH`。`--debug`（默认）对应用 clx `--debug`，`--release` 对应 `--fast`。原生默认输出到 `target/<os>-<arch>/<profile>/single/...`（项目为 `target/<os>-<arch>/<profile>/<项目名>`），不支持跨平台 `--target` 或 `-o -`。编译器自动定位 clx 相邻的 `include/lua.h` 并生成 C 桥接归档；C 调用、`cdef`、C 源码依赖和纯 Lua 依赖（使用 clx `--dynamic`）均有测试覆盖。原生构建暂不支持 `kind = "lua"` 的 LuaJIT `.so` 原生模块包和 `host` 宿主表示例。需要本机 `cc`、`ar` 和可用的 clx 构建。

- 支持数值标量、`void` 返回和 `const char *` 入参；Simp 数值在边界转换为机器数值，64 位整数返回值转换回 Simp 数值。
- 不支持可变参数（如 `printf`）、指针返回、结构体和函数指针。
- C 源码依赖包（`kind = "c"`）由 `cc` 编译为共享库，通过 LuaJIT FFI 封装；Lua 包支持自动入口、`require` 宿主回退、原生 C 模块（`module`/`native`/`pkg_config`）以及宿主全局表绑定（`host`）。[raylib-lua 示例](examples/raylib/) 演示直接使用上游源码和原生宿主，详情见 [包管理文档](PACKAGES.md)。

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

编译器会对 `match` 分支和多子句函数给出 `unreachable-pattern`（被前面的无守卫分支完全覆盖）和 `non-exhaustive-match`（缺少 `None`、`Some(_)`、`Ok(_)`、`Err(_)`、`true`/`false`、`[]`、`[ _ | _ ]` 等分支）警告。警告不会阻止生成代码，但会在 `simp check` 输出中显示。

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

`[head | tail]` 要求至少一个元素，`tail` 是剩余元素组成的新列表；`[first, second | rest]` 保留前两项，也可嵌套记录或其它模式。字符串前缀模式要求左侧是不含插值的字符串字面量，右侧可以是任意模式；`<>` 和 `+` 均可表示前缀拆分，剩余字符串绑定到右侧。`..` 不再用于字符串拼接或前缀拆分，而是保留给 range 语法。完整示例见 [examples/patterns/function_heads.simp](examples/patterns/function_heads.simp)。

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

`User%{name:"Ada"}` 是带类型名的 Map，`{[expr]:value}` 支持计算键。List 从零开始，`slice` 和范围 `erase` 的右边界不包含在内。支持不齐长的嵌套列表，索引越界会在运行时检查并报错；下标支持 Python 风格的 `a[1:3:1]`、`a[:2]`、`a[::-1]` 等单维切片，以及 NumPy 风格的多维切片 `a[:2, 1:3]`、`a[:, 0]` 和 `a[i, j]`（0 基、左闭右开，切片边界按每一维的实际长度动态处理，步长为 0 或维度不足时报错）。

Range 表达式和 `range(...)` 都返回整数 `List`，不再返回生成器；`..` 不再用于字符串拼接（字符串拼接仍用 `+`）。单步长整数区间支持闭区间 `-1..2`、右开 `7..<100`、左开 `8<..100`、双开 `2<..<7`，以及递减形式 `2..-1`、`2..>-1`、`2>..-1`、`2>..>-1`（`<`/`>` 标记严格端点，因此 `2..>-1` 得到 `[2, 1, 0]`）。`range(1, 100, 2)` 生成 `[1, 3, ..., 99]`，`range(100, 2, 5)` 根据起止大小自动递减生成 `[100, 95, ..., 5]`；第三个参数默认 `1`，必须是正整数，`range` 的 stop 不包含在结果中。负号优先级高于 `..`，因此 `-1..2` 的两个端点分别是 `-1` 和 `2`。

常用操作见 `selfhost/runtime.lua`。模块首字母大写，函数首字母小写；模块内 `$` 开头的变量和 `mod $internal:` 不导出。`use A...` 和 `use A.{B,C...,f}` 可批量引入。

## 泛型、Actor 与代数效应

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

`Book%{@aa,"str_key",'T}` 要求一张名为 `Book` 的 Map 同时包含原子键 `@aa`、字符串键 `"str_key"`，以及至少一个类型与 `'T` 匹配的其他键。可以写多个泛型键约束，例如 `Book%{@aa,"str_key",'K,'V}`。类型别名使用 `typedef`，支持非泛型别名、泛型别名和联合类型，并在声明后自动展开到类型标注中：

```simp
typedef UserId = Int
typedef Names = List'Str
typedef Box'T = List'T
typedef Number = Int | Decimal

fun make(id:UserId, names:Names):Box'UserId=
    return [id, names.len()]
```

同一次子句匹配时，同名泛型参数绑定相同的动态类型，显式返回也会检查。`same(1,"abc")` 不匹配该子句；下一次调用重新绑定。`List'a` 检查各元素，`Option'a` 遇到 `None` 时暂不绑定。整数值和带小数部分的值、单字符和多字符按值区分。Map 类型名不固定字段集合。

## Actor 并发

并发只保留 Actor 模型。每个 Actor 拥有隔离的状态和 FIFO 邮箱，消息在边界按值复制，Actor 之间通过 Pid 和消息通信。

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

counter := spawn Counter(10) as @counter
counter <- @add(5)          // 异步发送，按值复制
print(counter.ask(@get))    // Ok(15)
print(whereis(@counter))
counter.ask(@stop)
```

- `actor Name(params):` 声明行为；构造参数只用于初始化 `state`。
- `state name [: Type] = expr` 写在所有 `on` 之前；后续 state 可以引用参数和前面的 state。
- `on pattern [when guard]:` 复用完整模式匹配，按顺序选择第一个匹配分支；`@get` 是 Atom，`@add(n)` 是带载荷的标签值。
- handler 没有匹配消息时 Actor 崩溃；`stop([reason])` 正常停止，`crash(reason)` 显式失败。
- `spawn Actor(args...) [as @name]` 创建 Actor；`whereis(@name)` 返回 `Option'Pid`，`is_pid(v)` 检查 Pid。
- `pid <- msg` 异步发送；`ask(pid, msg)` 或 `pid.ask(msg)` 同步请求并返回 `Result`：成功为 `Ok(handler 返回值)`，失败为 `Err(原因)`。
- `monitor(pid)` / `demonitor(pid)` 在 handler 内使用；被监视 Actor 停止或崩溃时收到 `@down(pid, reason)`。
- `upgrade(pid, NewActor)` 替换行为并保留 state 表。
- 构造参数、入站消息和 `ask` 返回值都会拷贝可变数据；闭包、函数、通道、任务和普通共享状态不能作为消息发送，但 `CodeDoc`/`SharedMap` 句柄和远程 `Pid` 可按引用传递。单进程调度是单线程协作式；跨节点通过分布式 VM 文件邮箱运行多个独立进程。

完整示例：[actor_counter.simp](examples/concurrency/actor_counter.simp)、[actor_isolation.simp](examples/concurrency/actor_isolation.simp)、[actor_supervisor.simp](examples/concurrency/actor_supervisor.simp)、[actor_upgrade.simp](examples/concurrency/actor_upgrade.simp)。

### AgentArea 与多 agent 协作代码

`AgentArea` 是专门承载多 agent 无锁协作语法的代码块。块内支持两种特殊语句：`shared` 声明共享 CRDT 句柄并将其导出为 AgentArea 字段；`observe` 注册共享句柄的观察回调。块内仍可书写普通 Simp 语句，整个代码块求值为一个 `AgentArea` 记录（字段通过 `area.name` 访问）。

```simp
area := AgentArea "workspace":
    shared code := CodeDoc.new("project")
    shared tasks := SharedMap.new("tasks")

    observe code |change|{
        if change.cause == "put":
            print("changed", change.id)
    }

    tasks["t1"] = "parse"
    code["fn:entry"] = "fun entry()= None"
```

也可写作 `AgentArea:`（标签为 `"agent-area"`）或 `AgentArea Workspace:`（标签为 `"Workspace"`）。

- `shared name := expr` 只在 `AgentArea` 块内有效：它把 `expr` 存入返回的 AgentArea，并绑定局部变量 `name` 供后续语句使用；不覆盖外部变量。
- `observe target |change|{ ... }` 也只在 `AgentArea` 内有效；`target` 必须是 `CodeDoc` 或 `SharedMap` 句柄。共享句柄发生本地修改、合并或导入时，观察者同步收到 `CrdtChange` 记录，包含 `kind`、`cause`、`id`/`key`、`source`/`value`、`conflict`、`deleted` 字段，返回的订阅可用 `.cancel()` 取消。
- `CodeDoc` 是实体级代码 CRDT，按稳定实体 ID 保存源码：`put(id, source)` / `code[id] = source`、`get`/`source`、`delete`、`snapshot`、`entity(id)`、`conflicts()`。不同实体的并发修改自动合并；同一实体的并发不同写入会成为显式冲突实体，`conflicts()` 返回各候选版本，之后基于已合并状态再次 `put` 即可解决冲突。
- `CodeDoc.replica(name)` / `.fork(name)` 创建独立副本，副本通过 `.sync(other)` 双向合并，或 `.merge(other)`、`.export()`、`.import(update)` 单向同步；相同规则适用于 `SharedMap`（LWW Map，支持 `set`/`get`/`delete`/`keys`/`values`/`entries`/`to_map`/`size`）。
- `CodeDoc`、`SharedMap`、订阅和更新对象在 Actor 消息边界保持共享句柄身份，不会被深拷贝；因此多个 Actor 可以安全持有同一个 `CodeDoc` 句柄并发提交实体补丁，而普通 `List`/`Map` 仍按值复制。
- 当前调度仍是单线程协作式；无锁并发语义来自 CRDT 合并模型，多个副本可在独立进程/运行时中通过 update 同步。完整示例见 [agent_area.simp](examples/concurrency/agent_area.simp)。

### 内容寻址语义节点、契约、能力与 verify

Simp 顶层 `fun` 在保留人类可读源码的同时，会自动把编译后的函数节点注册到内容寻址语义库 `Semantic`：节点以函数内容哈希（如 `#1f8d...`）标识，名字只是可切换的别名指针。

```simp
fun parse_v1(text)=
    return "v1:" + text
fun parse_v2(text)=
    return "v2:" + text

print(Semantic.hash("parse_v1") != Semantic.hash("parse_v2"))
Semantic.bind("parse", Semantic.hash("parse_v1"))  // Ok(hash)
print(Semantic.call("parse", "x"))                // v1:x
Semantic.bind("parse", Semantic.hash("parse_v2"))  // 切换别名，不覆盖旧节点
print(Semantic.call("parse", "x"))                 // v2:x
print(Semantic.call(Semantic.hash("parse_v1"), "x"))

// 利用 Lua loadstring/load 在运行期插入并即时解释新节点
Semantic.publish("twice", "return function(x) return x * 2 end") // Ok(hash)
print(Semantic.call("twice", 21))                              // 42
```

`Semantic.publish(alias, lua_source, verify_source)` 会动态加载 Lua 函数、按源码计算哈希、运行可选验证函数，只有验证通过才保存节点并移动别名；`Semantic.bind` 也会拒绝验证失败的节点，旧版本节点始终保留。

契约和形式化检验语法分别集中在首字母大写的 `Contract:` 与 `Veri:` 缩进代码块中，块内语句必须对齐缩进，不再使用函数后的 `contract:`/`verify:` 顶格块。

`Contract:` 用动态谓词表达能力契约、前置/后置条件和能力要求，无类型标注：

```simp
fun add(a, b)=
    return a + b

Contract:
    add(x, y):
        require x >= 0 && y >= 0
        ensure result == x + y
    write_with(cap, text):
        requires @fs_write
```

- `require ...` 是调用前必须成立的前置条件，`ensure ...` 可引用 `result` 和参数名检查返回值。
- `requires @cap_name` 要求调用参数中显式传入对应能力令牌；`Cap.issue(name, handler)` 创建可调用能力，`Cap.file_read(path)` / `Cap.file_write(path)` 创建 `fs_read`/`fs_write` 能力。
- `Contract:` 语句执行后会把函数包装成契约版本并更新 `Semantic` 的内容哈希节点。

`Veri:` 是参考 CrossHair 思路实现的动态类型、内容寻址形式化检验块。所有检验语法规格都集中在 `Veri:` 缩进代码块中：

```simp
Veri:
    check add(x, y):
        where is_int(x) && x >= 0 && x <= 20 && is_int(y) && y >= 0 && y <= 20
        ensure result == x + y
        example 2, 3
        cover result == 40

    check bad(x):
        where is_int(x) && x >= 0 && x <= 3
        ensure result > x
```

检验语义：

- `check name(args):` 绑定目标函数和符号参数名，不使用任何类型标注。
- `where <expr>` 动态约束输入；支持 `is_int`/`is_bool`/`is_str`/`is_list`/`is_map`、`one_of(x, [...])`、比较和布尔组合。
- `ensure <expr>` 可引用 `result` 和参数名；`cover <expr>` 寻找覆盖见证；`same_as other` 验证两个实现行为等价；`example v1, v2` 加入具体回归用例；`fuzz n` 设置随机探索次数（默认 200）；`raises` 断言目标必须抛出错误。
- 对有限完整输入域（例如 `is_int(x) && x >= 0 && x <= 20`、布尔值、等式析取、`one_of` 列表）做**穷举证明**，报告 `proved`；无界或非有限域做确定性种子驱动的边界/随机搜索，报告 `tested`；失败时返回带反例参数、结果和原因的 `VeriCounterexample`。
- `Veri.verify(name)` 返回 `Result`；`Veri.specs()` 列出已注册规格；`Veri:` 规格本身拥有内容哈希并注册到 `Semantic` 节点。`Semantic.verify` / `Semantic.bind` 会执行绑定到该函数别名的 `Veri:` 检验，失败则拒绝挂载新版本。
- 检验是纯函数式、无共享状态且按内容哈希缓存的，因此可把不同规格或分片分发到不同 worker/VM 节点并行执行；结果以规范哈希为键合并。
- 示例：[semantic_contract.simp](examples/concurrency/semantic_contract.simp)、[veri_formal.simp](examples/concurrency/veri_formal.simp)。

### 不停机热更新：State 状态迁移与 Live 策略切换

为了支持 AI 即时改代码即时运行，同时避免大型项目中的状态错乱和不可控爆炸半径，运行时提供三层机制：

1. **稳定数据契约层 `State`**：
   - `State.kernel(name, version, validator)` / `State.evolve_kernel(...)` 声明版本化数据契约，校验器是无类型标注的动态谓词；同一版本不可篡改，内核 schema 变更必须显式 evolve。
   - `State.migration(schema, from, to, fn)` 注册显式状态迁移函数；`State.cell(name, schema, version, initial)` 创建状态容器。
   - `cell.get()` / `set` / `update` 都经过 schema 校验；`State.migrate(cell, target)` 按迁移链转换版本，任何一步失败都会原子恢复旧值和旧版本。
2. **策略层 `Live`**：`Live.deploy(alias, target, options)` 发布策略或函数的新版本：
   - `target` 可以是已有 `Semantic` 内容哈希，也可以是 Lua 源码字符串（由 Lua `loadstring/load` 即时生成解释）；
   - 先执行 `Contract` 契约包装与 `Veri` 形式化检验，失败直接拒绝；
   - `options.shadow` 传入影子流量样本 `[[args...], ...]`，比较旧/新策略结果并报告差异；`strict_shadow: true` 时存在差异即拒绝；
   - `options.migrate` 执行显式状态迁移；失败会恢复状态检查点；
   - 全部通过后原子切换 `Semantic` 别名指针，旧版本节点和函数始终保留；`Live.history(alias)` 记录每次发布与回滚。
3. **自动回滚与故障隔离**：`options.auto_rollback: true` 开启后，`Live.call(alias, args...)` 在活动策略抛错时自动原子回滚到上一版本并重试；也可显式 `Live.rollback(alias)`。`Live.active(alias)` 查看当前哈希版本。

```simp
State.kernel("User", 1, |u|{ u.has_key(@name) })
State.evolve_kernel("User", 2, |u|{ u.has_key(@name) && u.has_key(@age) })
State.migration("User", 1, 2, |u|{ return u.put(@age, 0) })
user := State.cell("current", "User", 1, User%{name: "Ada"})
State.migrate(user, 2)          // Ok(2)，值为 {name:"Ada", age:0}

Live.deploy("policy", new_source, {
    shadow: [[1], [2]],
    strict_shadow: false,
    migrate: ||{ State.migrate(user, 2) },
    auto_rollback: true
})
print(Live.call("policy", 2))
print(Live.rollback("policy"))
```

这样，持久化和内存状态有不可篡改的 schema 版本与显式迁移；策略/行为层可以交由 AI 热改；每次热改都要经过契约、Veri、影子流量和状态迁移门禁；切换是单别名原子指针；失败自动回滚，避免一次错误更新污染现场。示例：[live_update.simp](examples/concurrency/live_update.simp)。

### 分布式 Actor 虚拟机

运行时内置文件邮箱型分布式 VM，无需 BEAM：`VM.configure(node, root)` 指定节点 ID 和共享邮箱目录，节点之间通过原子写入的序列化消息文件通信；`VM.spawn(node, "ActorName", args...)` 返回本地 `Pid` 或跨节点 `RemotePid`，之后 `pid <- msg`、`ask(pid, msg)`、`is_pid(pid)` 的写法与普通本地 Actor 完全一致。

```simp
// 节点 beta：
VM.configure("beta", "/shared/vm")
VM.serve("/shared/vm/STOP_beta")

// 节点 alpha：
VM.configure("alpha", "/shared/vm")
remote := VM.spawn("beta", "Echo", "remote")
print(remote.ask(@ping(42)))   // Ok(remote:42)
remote <- @stop
```

每个操作系统进程是一个独立 VM 节点；消息通过 Lua 代码生成/即时解释的序列化格式传输，支持嵌套 List/Tuple/Map/Atom/Pid 等值。`VM.poll()` 处理当前收件箱，`VM.serve(stop_path)` 持续轮询并驱动本地 Actor。节点程序需注册同名 `actor` 定义（编译器会自动生成 `R.vm_register_actor` 注册）。当前传输是共享文件系统邮箱，适合本地多进程与共享卷部署；跨主机可用同一共享目录、挂载卷或后续替换传输层。

完整示例：[agent_area.simp](examples/concurrency/agent_area.simp)、[semantic_contract.simp](examples/concurrency/semantic_contract.simp)、[veri_formal.simp](examples/concurrency/veri_formal.simp)。

## 代数效应

代数效应用于按“任意代码片段”替换和扩展行为，语法保持轻量：`effect` 声明操作，函数用 Koka 风格的 `<...>` 标注使用的效应（标注是松散契约，不做严格检查），`handle` 就地接管效应。

```simp
effect Ask:
    ask(): Int

fun answer(): <Ask> Int =
    return ask() + 1

n := handle Ask:
    ask() => 40
do:
    answer()
print(n) // 41
```

- `effect Name:` 下的操作写成 `op(params) [: ReturnType]`；操作可以当作普通函数调用，也可以写成 `Ask.ask()`。
- `handle Effect:` 后跟若干 `op(params) => ...` 子句，`do:` 后是要处理的表达式或语句块。
- **不需要写 `resume`**：子句最后的表达式就是操作的返回值，处理自动继续；子句块可以修改外部变量，适合实现状态、日志、依赖注入等。
- 调用 `abort(value)` 会立即退出最近一层 `handle`，并以 `value` 作为该 `handle` 表达式的结果。
- handler 可以嵌套在任意表达式、语句块、函数、模块初始化或 Actor 的单个消息处理中；内层处理不了的效应会自动传给外层 handler。
- `fun f(...): <A, B> T` 用尖括号标注效应名；`<...>` 可包含多个效应，或用 `|` 写开放行，例如 `<Ask | e>`，但运行期只按实际 handler 动态分派，不要求精确匹配。

```simp
effect State:
    get(): Int
    put(value: Int): None

count := 0
result := handle State:
    get() => count
    put(value) =>
        count = value
do:
    put(10)
    get() + 1
print(result, count) // 11 10
```

一次 `handle` 可以处理多个效应；多效应子句使用 `Effect.op(...)` 限定所属效应，书写顺序即嵌套顺序（靠前的效应在外层）：

```simp
effect Ask:
    ask(): Int
effect Log:
    log(message: Str): None

result := handle Ask, Log:
    Ask.ask() => 41
    Log.log(message) => print(message)
do:
    log("asking")
    ask() + 1
```

具名 `handler` 将一组 `Effect.op(...)` 子句保存为可复用的 handler，通过 `handle Name do: ...` 应用：

```simp
handler Standard:
    Ask.ask() => 40
    Log.log(message) => print(message)

print(handle Standard do: ask() + 2) // 42
```

具名 handler 可以声明在模块中并通过 `use Mod.Handler` 导入；`handle Named do:` 的 body 是一个函数作用域，允许 `return` 与 `?`。

### Result、Option 与 `?` 就是 Fail 效应

`?` 不再是一套独立的错误机制：它等价于调用内置的 `Fail.fail(失败值)`，其中失败值是 `Err(e)` 或 `None`。每个函数自身隐式处理 `Fail` 为提前返回，所以原有 Result/Option 写法保持完全兼容：

```simp
fun checked(flag): Result'Int'Atom =
    if flag:
        return Ok(2)
    return Err(@missing)

fun use(flag): Result'Int'Atom =
    x := checked(flag)?
    return Ok(x + 1)
```

同时可以显式 `handle Fail` 接管或恢复失败：

```simp
// 恢复：子句返回值作为 ? 表达式的值，计算继续
recovered := handle Fail:
    fail(err) => 100
do:
    x := checked(false)?
    x + 1             // 101

// 中止：把原来的失败值作为整个 handle 的结果
aborted := handle Fail:
    fail(err) => abort(err)
do:
    checked(false)?   // Err(@missing)
```

完整示例：[algebraic_effects.simp](examples/effects/algebraic_effects.simp)、[fail_as_effect.simp](examples/effects/fail_as_effect.simp)、[actor_extensions.simp](examples/effects/actor_extensions.simp)、[multi_effect_handler.simp](examples/effects/multi_effect_handler.simp)、[named_handler.simp](examples/effects/named_handler.simp)。

旧的 `go`、`select`、`chan`/`channel`、`<-ch` 接收、`send`/`recv`/`close`、`spawn(fn, ...)`/`join(task)` 等 goroutine/通道语法已删除；`yield` 生成器保留。

## 卫生宏

宏在词法分析前从源码中收集定义并移除定义本身，在源码解析成 AST 后展开；宏调用既可用于表达式，也可在语句位置生成多条声明或语句。**所有宏都是卫生宏，语言不提供关闭卫生检查的语法。**

```simp
macro make_adder(x)=
    |y|{tmp := {{x}}; tmp + y}

tmp := 100
add1 := make_adder(1)
print(add1(10), tmp) // 11 100
```

- 宏参数是解析后的 AST 节点，通过 `{{ expr }}` 插入到模板中；参数中的调用方变量保持调用方绑定。
- 模板自身引入的绑定（局部变量、参数、闭包变量、内部函数、模块、effect、handler、类型别名、标签等）会自动 alpha 重命名，既不会捕获调用方同名变量，也不会在多次展开间冲突。
- 模板中的自由标识符在定义处解析（内建、顶层函数/变量/模块/effect/handler 等），会忽略调用方局部变量遮蔽。需要让宏操作调用方名字时，把它作为宏参数传入，例如 `define_fun(greeting, "hi")` 中的 `greeting`。
- 参数支持默认值和命名实参：`macro greet(name, greeting = "hi", *rest)=` 可用 `greet("Ada")`、`greet("Ada", greeting="hello")` 或 `greet(name="Lin")` 调用；默认表达式可引用前面的参数。
- 模板支持缩进式指令 `{% if ... %}`, `{% elif ... %}`, `{% else %}`, `{% for x in list %}`, `{% let name = expr %}`, `{% raise expr %}`；块由缩进结束，不使用 `end` 关键字。字符串字面量内也可以使用 `{{ expr }}` 插值宏期文本。
- 宏表达式在编译期求值，支持字面量、数值/字符串运算、比较与逻辑运算、列表、闭包 `|x|{...}`、`if` 表达式；提供 `len`、`str`、`quote`、`name`、`kind`、`is_var`/`is_call`/`is_number` 等内建和 `.name`/`.kind`/`.args`/`.line`/`.stringify` 等 AST 属性，以及 `range`、`map`、`filter`、`fold`、`any`、`all` 等高阶辅助。
- **宏期声明符号表**：`decls(kind?)`、`decl_names(kind?)`、`has_decl(name, kind?)`、`find_decl(name, kind?)`、`module_members(name)`、`effect_ops(name)`、`actor_states(name)`、`actor_handlers(name)` 查询当前文件声明；符号值提供 `.name`、`.kind`、`.module`、`.members`、`.ops`、`.states`、`.handlers`、`.arity`、`.result_type`、`.effect_row`、`.line` 等属性。`{{ symbol }}` 会生成定义处解析的卫生引用。
- **`finished` 钩子**：`macro finished()=` 在普通宏展开完成后自动执行一次，可读取已生成声明并追加顶层声明或语句；生成的新绑定仍遵循卫生重命名。
- **卫生模块导入**：宏模板内可以用 `use Module.member`、`use A.B.member` 或 `use Module.{a,b}`；导入被改写成带卫生局部名的模块字段绑定，不污染调用方命名空间。`use Module...` 需要显式成员名，在宏模板内不支持。
- 宏错误定位到调用处并报告 `macro` 诊断。

完整示例：[examples/macros/hygienic_bindings.simp](examples/macros/hygienic_bindings.simp)、[examples/macros/comptime_helpers.simp](examples/macros/comptime_helpers.simp)、[examples/macros/reflection_hook.simp](examples/macros/reflection_hook.simp)、[examples/macros/debug_fields.simp](examples/macros/debug_fields.simp)。

## 自举编译器与固定点

`selfhost/` 是一个标准 Simp 项目，使用 `simp.toml` 和 `src/` 模块管理自举编译器（Frontend、Lexer、Parser、Check、Reach、Codegen、Types、Macros、Modules、Project、Runtime、main）。Lua 运行时保存在独立的 `selfhost/runtime.lua` 中以便高亮，自举编译器通过 Simp 文件 IO 在编译期读取它。构建与固定点验证：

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

自举 CLI 支持 `INPUT.simp OUTPUT.lua`、`build`、`check`、`init`、`run`、`add`、`sync [--locked]`、`tidy` 和 `vendor`，项目构建支持本地 `[workspace]`/`[replace]` 依赖、远端 git 依赖缓存同步、SHA-256 锁文件校验、`kind = "lua"`/`"c"` 外部依赖（Lua 自动入口与静态 `require` 打包、宿主 `require` 回退、原生 Lua C 模块、宿主表绑定）、vendor 快照与 `.simp/cache/build.json` 增量缓存。语义检查、错误恢复、可达性打桩和固定点验证都在纯 Lua 自举工具链内完成。

## 能力边界

- 类型标注用于运行时匹配与检查；命名 Map 按类型名区分，允许动态扩展。Char 使用单个 UTF-8 字符的字符串表示，字符串下标仍按字节。复合 Map 键按对象身份检索。
- Int 和 Decimal 以十进制字符串进行大数计算，解析、加减和乘法均不设固定有效位数上限（仅受可用内存限制），整数×小数与小数×小数结果保持精确；能整除的小数除法也会输出完整小数。标准库数学函数（`abs`/`min`/`max`/`clamp`/`floor`/`ceil`/`round`/`gcd`/`divmod`/`parse_int`/`parse_decimal`/`sqrt`/`pow`/`random`/`random_int`/`random_seed`）均支持超长 Int 与 Decimal：`sqrt` 对完全平方数返回完整精确结果，对非完全平方数保留 34 位有效数字；`pow` 支持超长底数和小指数精确幂。只有非终止循环小数的除法因无法用有限小数表示而截取 34 位有效数字；`Lua.math`/C 等宿主互操作仍会将数值转为机器数。`?` 通过函数边界捕获实现提前返回；`yield` 与 `?` 混用时依赖目标 Lua 的跨 `pcall` 让出能力。
- 宏是卫生 AST 模板宏：支持编译期闭包/高阶辅助、声明符号表查询与 `finished` 钩子；尚不具备 Crystal 式完整编译期类型/方法解析、继承钩子（语言无继承）或宏模板内的 `use Module...` 通配导入。示例见 [examples/macros/reflection_hook.simp](examples/macros/reflection_hook.simp)。
- Actor 与代数效应都运行在单线程协作式调度器上，不提供多核并行；Actor 消息按值复制并禁止发送函数/通道。`handle` 的续体是一次性的，不支持多次恢复；`abort` 退出最近一层 handler。生成器由 `yield` 构造，单次消费。
- C 调用使用运行时内置的常用声明或手工 `cdef` 声明，C 源码包用 `cc` 编译共享库；不再自动扫描任意系统头文件。只运行可信源码，手工 `cdef` 必须与实际 ABI 相符。
