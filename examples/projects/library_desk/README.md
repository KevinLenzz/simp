# library_desk — 项目与诊断示例

这是一个完整、可构建、可运行的纯 Lua 自举示例项目。`src/` 下的源码通过 `simp check`、`simp build --locked` 和 LuaJIT 运行测试；`sandbox/diagnostics.simp` 故意包含语义错误，不在 `src/` 下，不影响构建，可单独用 `simp check` 查看诊断。

## 文件

| 路径                       | 用途                                                                                                                          |
| -------------------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| `src/Library.simp`         | `Library.Catalog`（含私有变量与私有子模块 `$shelf`）和 `Library.Loans`；演示文档注释、typed map、多子句参数解构与 `when` 守卫 |
| `src/Stats.simp`           | 统计与展示；演示泛型 `'a`、闭包、`enumerate`、Option/Result 多子句、`?` 错误传播                                              |
| `src/main.simp`            | 入口；演示 `use` 通配/具名导入、模块路径调用、元组解构、`match` 和跨文件调用                                                  |
| `sandbox/diagnostics.simp` | **故意含语义错误**，不在 `src/` 下，不影响构建；用于测试诊断                                                                  |

## 命令行验证

在仓库根目录执行：

```sh
./simp check examples/projects/library_desk
./simp build --locked -o /tmp/library_desk examples/projects/library_desk
luajit /tmp/library_desk/main.lua

# 查看故意出错文件的诊断
./simp check examples/projects/library_desk/sandbox/diagnostics.simp
```

`expected.stdout` 是 `src/main.simp` 的确定性预期输出；`simp.lock` 由 `simp sync` 生成，已固定根清单哈希。
