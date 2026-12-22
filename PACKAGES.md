# Simp 包管理与跨语言构建

直接使用 Git 仓库，不需要中央注册表。以下地址、版本与函数名为格式示例，使用时替换为真实仓库和其导出接口。`simp build` 读取项目目录的 `simp.toml`；直接运行 `simp file.simp` 仍是单文件编译模式。编译器与运行时完全自举为纯 Lua，由仓库根目录 `./simp` 包装冻结 seed 运行。

无需联网即可运行的项目：[多文件与工作区](examples/projects/trail_report/) 和 [混合 Lua、C 依赖](examples/projects/signal_meter/)。运行方式见 [示例索引](examples/README.md)。

## 项目与命令

```sh
simp init                         # 从当前目录名推断 module
simp init github.com/acme/app       # 显式指定 module
mkdir -p src
simp add Tools github.com/acme/tools@v1.2.0
simp add --kind lua --entry lib.lua LuaKit https://gitlab.com/acme/kit.git@v1.0.0
simp add --kind lua --module sample --native native/sample.c --entry bridge.lua Sample github.com/acme/sample@v1.0.0
simp add --kind lua --host rl Raylib github.com/tsnake41/raylib-lua@v6.2.0
simp add --kind c --entry math.c Native github.com/acme/math@v2.0.0
simp sync
simp build --locked
luajit target/luajit/debug/split/main.lua
```

`src/main.simp`：

```simp
use Tools.twice
use LuaKit
use Native.add
print(LuaKit.scale(twice(3)))
print(add(20,22))
```

| 命令                                    | 行为                                                                                               |
| --------------------------------------- | -------------------------------------------------------------------------------------------------- |
| `init [MODULE]`                         | 在当前目录创建项目：写入 `simp.toml`，缺失时生成 `src/main.simp` 和 `.gitignore`；省略 `MODULE` 时从目录名推断为 `github.com/example/<目录名>` |
| `add [选项] [Alias] REPO@vX.Y.Z`        | 修改直接依赖，随后显式 `sync`。别名首字母大写                                                      |
| `tidy`                                  | 根据 `.simp` 中的 `use` 删除未使用声明，不推断缺失的 Git 地址。宏生成的使用需人工检查              |
| `sync`                                  | 解析依赖图，验证缓存，原子更新锁文件                                                               |
| `sync --locked`                         | 缺锁、清单变化、图或哈希不一致即失败，不改锁。缓存未命中仍可能联网                                 |
| `build [--locked] [--release] [--target T] [项目目录]` | 输出到 `target/<Lua 版本>/<配置>/split/main.lua`；`--locked` 要求锁文件与解析结果一致 |
| `build --bundle [-o app.lua]`           | 输出到 `target/<Lua 版本>/<配置>/bundle/main.lua`（当前自举编译器统一生成单文件 Lua） |
| `build --native [-r] [-o app]`          | 通过 clx 输出 `target/<os>-<arch>/<配置>/<项目名>` 原生程序；需要 clx 和其相邻的 Lua C API 头文件 |
| `run [选项] [项目或文件]`               | 先构建再运行；Lua 目标调用对应的 `luajit`/`lua5.4`/`lua5.5`，`--native` 直接执行生成的原生程序 |
| `vendor`                                | 要求冻结解析，导出所选版本到 `vendor/` 和 `index.toml`，不覆盖已有目录。当前仅导出，构建仍读取缓存 |

CI 提交 `simp.toml` 和 `simp.lock`，运行 `simp sync --locked`、`simp build --locked`。Git 需要可用的 `git` 命令，C 包需要 `cc`（当前不自动扫描任意 C 头文件，可在清单中提供 `cdef`）；运行编译器需要 LuaJIT。原生构建需要 PATH 中的 `clx` 或 `CLX=/path/to/clx`、C++ 工具链、`cc` 和 `ar`。未实现 `fmt` 子命令。默认配置是 `debug`，`--release` 切换到 `release`；`--target` 选择输出目录对应的 Lua 版本。

## 清单与锁文件

```toml
module = "github.com/acme/app"
target = "luajit"                  # 也接受 lua5.4、lua5.5
targets = ["luajit", "lua5.5"]    # 被其他项目引用时的兼容目标，省略表示不限制

[dependencies]
Tools = { git="github.com/acme/tools", version="v1.2.0" }
LuaKit = { git="https://gitlab.com/acme/kit", version="v1.0.0", kind="lua", entry="lib.lua" }
Sample = { git="github.com/acme/sample", version="v1.0.0", kind="lua", module="sample", native="native/sample.c", entry="bridge.lua" }
Raylib = { git="github.com/tsnake41/raylib-lua", version="v6.2.0", kind="lua", host="rl" }
Native = { git="github.com/acme/math", version="v2.0.0", kind="c", entry="math.c" }

# 下列配置均可选。只使用根项目的本地覆盖。
[workspace]
members = ["../tools"]           # 成员必须有 simp.toml，按 module 匹配
[replace]
"github.com/acme/math" = "../math" # 显式替换优先于 workspace
# 上面两项指向的是手写的本地源码，例如示例项目里的 packages/ 目录。
# 包管理器导出的依赖副本在 vendor/，由 simp vendor 生成。
[external]
Love = "love"                     # 宿主必须提供对应全局表；通过 use Love 导入
```

`selfhost/src/Project.simp` 定义并校验清单。仓库支持 GitHub 简写、公开 HTTPS Git URL 和测试用绝对 `file:///` URL。使用精确的 `v` 前缀 SemVer 标签，不解析默认分支、任意提交或版本范围。依赖别名必须为首字母大写的标识符；本地 `[workspace]`/`[replace]` 只能使用相对目录。按仓库选取依赖图中最高要求的版本，不主动升级到远端最新版本。

`simp.lock` 采用固定顺序 JSON。下面仅展示一个依赖的结构，摘要为示意值，不能直接当作锁文件：

```json
{
  "format": 1,
  "root": "<规范化根清单的 SHA-256>",
  "selected": { "github.com/acme/tools": "v1.2.0" },
  "hashes": { "github.com/acme/tools": { "v1.2.0": "<源码树的 SHA-256>" } }
}
```

模块树哈希按相对路径排序，对每个文件依次写入路径、NUL 和内容 SHA-256，再计算整个序列的 SHA-256。忽略 `.git`、`vendor`、`dist`、`target`、`simp.lock`。首次获取依赖仍须信任来源；锁文件用于发现后续内容变化，不是签名。

```text
用户缓存目录/simp/mod/        # SIMP_CACHE 可覆盖
  <SHA256(URL + NUL + version)>.lock
  <同一缓存键>/sha256
  <同一缓存键>/src/           # 只读源文件
项目/target/luajit/debug/split/main.lua     # Lua 版本/配置；release 同级
```

## 加载与边界

自举编译器按依赖顺序加载 Simp 包，入口是 `src/lib.simp`；`use Tools.twice` 绑定到对应模块表成员，不从系统 LuaRocks 搜索。循环导入会报告诊断。第三方包支持模块名和具名导入，未知导出需要通过显式导入名访问。

`selfhost/src/Project.simp` 将 Lua 依赖入口和静态 `require` 可达的 `.lua` 文件一起嵌入生成产物，并为每个依赖提供隔离环境和模块缓存。`require("a.b")` 从仓库根查找 `a/b.lua` 或 `a/b/init.lua`；找不到本地文件时交由宿主 Lua 的 `require` 解析（可用于 `ffi`、标准模块和原生 C 模块）。省略 `entry` 时依次自动探测 `init.lua`、`src/init.lua`、`index.lua`、`src/index.lua`、`lib.lua`、`src/lib.lua`、别名小写名的 `.lua` 与 `src/` 下同名文件。入口返回表或函数（函数映射到 `default`）。循环 `require` 会明确报错。

调用 Lua 模块时保留导出表的元表和动态 `__index` 字段（因此 `rl` 等带元表的绑定可以直接使用），并把 Simp 的精确数值、列表、元组、Map 和闭包适配为普通 Lua 值。Lua 包的 `kind = "lua"` 还可以：

- 指定 `module` 与 `native` 相对 `.c` 源文件，由编译器通过 `cc` 编译为 LuaJIT C 模块并载入 `package.loaded`；支持 `pkg_config`、`cflags`、`ldflags`。C 头文件默认自动探测 LuaJIT，找不到时可设置 `LUA_CFLAGS` 或把 `luajit` 加到 `pkg_config`。
- 使用 `host = "全局表名"`（支持点分路径）绑定宿主 Lua 运行时提供的全局表，同时仍由包管理器锁定和校验源码仓库；适用于自带宿主解释器的 Lua 项目。

C 依赖直接编译一个 `.c` 翻译单元，不运行仓库脚本。自举编译器读取入口文件中简单的 C 函数定义签名，也可以通过清单 `cdef` 显式提供或覆盖声明；`add --kind c --entry math.c --cdef "int add(int, int);" ...` 可写入清单。支持数值标量、`void` 返回和 `const char *` 入参，不自动处理指针返回、结构体、多个编译单元、CMake 或外部链接依赖。LuaJIT 构建依赖缓存中的 `.so` 并通过 LuaJIT FFI 调用；clx 原生构建则把 C 依赖和桥接代码编译为 `--modules` 静态归档。普通 Lua 5.4/5.5 不提供 FFI。包隔离不等于安全沙箱，只构建和运行可信仓库。

`--native` 原生构建使用 clx 的 Lua 5.5 运行时；带 Lua 源码依赖的项目自动附加 clx `--dynamic`。C 调用桥接由编译器按常用声明或 `cdef` 生成，脚本无需手写桥接。暂不支持原生构建 `kind = "lua"` 的 LuaJIT `.so` 原生模块包，也不支持需要外部宿主表的 `examples/raylib`/`examples/tetris` 图形示例。

[examples/raylib](examples/raylib/) 用一个无需桥接代码的完整项目演示：从 `vendor/raylib-lua` 上游源码用其自带 makefile 构建 `raylua_s` 宿主，Simp 项目通过 `kind = "lua", host = "rl"` 依赖和 `sync --locked` 管理源码，再用 `use Raylib` 调用窗口、绘制和 FFI 函数。
