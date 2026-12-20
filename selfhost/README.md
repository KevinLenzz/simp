# Simp 自举编译器（阶段 1）

`simpc.simp` 是用 Simp 编写的最小自举编译器，支持 PLAN.md 中阶段 1 定义的核心子集，用于验证自举固定点。目前已支持多子句函数、基础模式匹配（字面量/Atom/变量/通配符/标签/列表/列表尾 `[head | tail]`/元组/Map 与记录/守卫）、默认参数 `\\`、Map 字面量、单表达式闭包、字段与索引访问、函数互相递归。

## 构建与固定点验证

在仓库根目录执行：

```bash
# 1. 用现有 Go 编译器生成 stage1
go build -o simp ./cmd/simp
./simp -o bootstrap/simpc_stage1.lua selfhost/simpc.simp

# 2. 用 stage1 编译自身得到 stage2
luajit bootstrap/simpc_stage1.lua selfhost/simpc.simp bootstrap/simpc_stage2.lua

# 3. 用 stage2 再编译一次得到 stage3
luajit bootstrap/simpc_stage2.lua selfhost/simpc.simp bootstrap/simpc_stage3.lua

# 4. 验证固定点
cmp bootstrap/simpc_stage2.lua bootstrap/simpc_stage3.lua

# 5. 用自举编译器编译并运行示例
luajit bootstrap/simpc_stage2.lua bootstrap/hello.simp bootstrap/hello.lua
luajit bootstrap/hello.lua

# 或一键执行全部验证
./selfhost/verify.sh
```

`selfhost/runtime.lua` 是 Go 版 `compiler.WithRuntime("", "")` 生成的引导运行时包，包含 `runtime.lua`、`numbers.lua`、`calls.lua`、`stdlib.lua`、模式匹配辅助函数以及 Prelude 的 Lua 转发定义。它已通过 `selfhost/gen_runtime_bundle.py` 内嵌到 `selfhost/simpc.simp` 的 `runtime_bundle` 常量中，因此生成的 `simpc.lua` 可脱离仓库路径独立运行。

修改运行时源码后重新生成内嵌数据：

```bash
python3 selfhost/gen_runtime_bundle.py
```
