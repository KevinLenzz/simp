# Simp + raylib-lua

这个项目演示 Simp 如何通过包管理器和一个真实 Lua 库协作：

- `vendor/raylib-lua/`：上游 [tsnake41/raylib-lua](https://github.com/tsnake41/raylib-lua) 仓库及其子模块源码，保持源码原样，不加入兼容适配层。
- `src/main.simp`：Simp 代码，通过 `use Raylib` 调用窗口、绘制、FFI 和辅助函数。
- `simp.toml`：声明 `kind = "lua", host = "rl"` 依赖并锁定本地 vendor 快照；宿主运行时为上游 `raylua_s` 提供的全局 `rl` 表。
- `test.sh`：在系统临时目录的副本里按上游 `makefile` 构建 `raylua_s`，再编译并运行 Simp 项目，测试结束自动清理。

```sh
bash examples/raylib/test.sh
```

需要能构建上游 raylib-lua 的本机 C 工具链、X11/Wayland 开发库和图形会话。测试脚本只比对 `expected.stdout` 中的 Simp 输出，上游构建和运行过程都放在系统临时目录并在结束后清理。编译器本身不包含任何 raylib 专用桥接代码。
