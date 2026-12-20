# Simp 包管理与跨语言构建

直接使用 Git 仓库，不需要中央注册表。以下地址、版本与函数名为格式示例，使用时替换为真实仓库和其导出接口。`simp build` 读取项目目录的 `simp.toml`；直接运行 `simp file.simp` 仍是单文件编译模式。

无需联网即可运行的项目：[多文件与工作区](examples/projects/trail_report/) 和 [混合 Lua、C 依赖](examples/projects/signal_meter/)。运行方式见 [示例索引](examples/README.md)。

## 项目与命令

```sh
simp init github.com/acme/app
mkdir -p src
simp add Tools github.com/acme/tools@v1.2.0
simp add --kind lua --entry lib.lua LuaKit https://gitlab.com/acme/kit.git@v1.0.0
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
| `init MODULE`                           | 新建清单，不覆盖现有文件，不生成源码                                                               |
| `add [选项] [Alias] REPO@vX.Y.Z`        | 修改直接依赖，随后显式 `sync`。别名首字母大写                                                      |
| `tidy`                                  | 根据 `.simp` 中的 `use` 删除未使用声明，不推断缺失的 Git 地址。宏生成的使用需人工检查              |
| `sync`                                  | 解析依赖图，验证缓存，原子更新锁文件                                                               |
| `sync --locked`                         | 缺锁、清单变化、图或哈希不一致即失败，不改锁。缓存未命中仍可能联网                                 |
| `build [--locked] [--release] [--target T] [项目目录]` | 分文件输出到 `target/<Lua 版本>/<配置>/split/`；不加 `--locked` 时会重新解析并写锁 |
| `build --bundle [-o app.lua]`           | 内嵌 Simp 和纯 Lua 依赖到 `target/<Lua 版本>/<配置>/bundle/main.lua`；有 C 源码包时拒绝生成假单文件 |
| `build --native [-o app]`               | 用 clx 编译到 `target/<os>-<arch>/<配置>/<项目名>`，C 源码包静态链接进程序                         |
| `vendor`                                | 要求冻结解析，导出所选版本到 `vendor/` 和 `index.toml`，不覆盖已有目录。当前仅导出，构建仍读取缓存 |

CI 提交 `simp.toml` 和 `simp.lock`，运行 `simp sync --locked`、`simp build --locked`。Git 需要可用的 `git` 命令，C 包需要 `cc` 和 `clang`（读取签名），原生构建另需 `ar` 和 `clx`；无需预装 Lua 来运行编译器。未实现 `fmt` 子命令。默认配置是 `debug`，`--release` 切换到 `release`；`--target` 选择 Lua 版本，或在 `--native` 时确认宿主平台。

## 清单与锁文件

```toml
module = "github.com/acme/app"
target = "luajit"                  # 也接受 lua5.4、lua5.5
targets = ["luajit", "lua5.5"]    # 被其他项目引用时的兼容目标，省略表示不限制

[dependencies]
Tools = { git="github.com/acme/tools", version="v1.2.0" }
LuaKit = { git="https://gitlab.com/acme/kit", version="v1.0.0", kind="lua", entry="lib.lua" }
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

`internal/packages/manifest.go` 定义清单。仓库支持 GitHub 简写、公开 HTTPS Git URL 和测试用绝对 `file:///` URL。使用精确的 `v` 前缀 SemVer 标签，不解析默认分支、任意提交或版本范围。远程包不能引用本机 `file:` 仓库。`internal/packages/resolve.go` 每批最多 8 个下载任务，遍历每个可达的仓库与版本组合，包括最终没被选中的低版本的依赖；按仓库选取所有最低要求中的最高版本，不主动升级到远端最新版本。目标约束依据清单声明检查，不能保证第三方源码实际兼容。

`simp.lock` 采用固定顺序 JSON。下面仅展示一个依赖的结构，摘要为示意值，不能直接当作锁文件：

```json
{
  "format": 1,
  "root": "<规范化根清单的 SHA-256>",
  "selected": { "github.com/acme/tools": "v1.2.0" },
  "hashes": { "github.com/acme/tools": { "v1.2.0": "<源码树的 SHA-256>" } }
}
```

`internal/packages/cache.go` 按相对路径排序，对每个文件依次写入路径、NUL 和内容 SHA-256，再计算整个序列的 SHA-256。忽略 `.git`、`vendor`、`dist`、`target`、`simp.lock`，拒绝符号链接及子模块。跨进程文件锁保护临时目录和原子重命名。首次获取依赖仍须信任来源；锁文件用于发现后续内容变化，不是签名。

```text
用户缓存目录/simp/mod/        # SIMP_CACHE 可覆盖
  <SHA256(URL + NUL + version)>.lock
  <同一缓存键>/sha256
  <同一缓存键>/src/           # 只读源文件
项目/target/luajit/debug/split/     # Lua 版本/配置；release 同级
  main.lua
  simpdep1.lua                # Simp 库
  simpdep2/library.lua        # Lua 仓库及其本地 require
  simpdep3.so                 # LuaJIT 加载的 C 库
项目/target/linux-amd64/debug/<项目名>   # clx 原生程序
```

## 加载与边界

`internal/build/project.go` 按依赖顺序生成私有注册表 `D`，每个 Simp 包独立编译，只把自身直接依赖绑定到其作用域。`use Tools.twice` 绑定到类似 `D["simpdep1"]["twice"]` 的表达式，不从系统 LuaRocks 搜索。Simp 包入口是 `src/lib.simp`；不允许循环导入。第三方包支持模块名和具名导入，不支持 `...` 枚举未知导出。

`internal/packages/foreignlua.go` 的 `luaRepository` 是单文件加载器模板。它将入口和静态 `require` 可达的 `.lua` 文件编成闭包表，给每个仓库分配自己的环境、模块缓存和 `require`。`require("a.b")` 从仓库根查找 `a/b.lua` 或 `a/b/init.lua`。入口返回表或函数（函数映射到 `default`）。动态构造的路径仅在模块已被发现时可用，不支持自动解析 LuaRocks。分文件模式相对入口文件定位，不改全局 `package.path` 或 `package.cpath`。

`internal/cinter/foreignc.go` 直接编译一个 `.c` 翻译单元，不运行仓库脚本。签名默认用 clang 从该文件里具有外部链接的函数定义读取，`cdef` 变为可选，只在函数定义不在入口文件或需要覆盖签名时使用；写了 `cdef` 就以它为准。两种来源都只接受数值标量、`void` 返回和 `const char *` 入参，不自动处理指针返回、结构体、多个编译单元、CMake 或外部链接依赖。LuaJIT 构建依赖同目录 `.so`，clx 使用 Lua C API 桥接和静态归档。普通 Lua 5.4/5.5 不提供 LuaJIT FFI。当前实际验证平台为 Linux、LuaJIT 和 clx，不承诺 Lua 5.1 兼容。包隔离不等于安全沙箱，只构建和运行可信仓库。
