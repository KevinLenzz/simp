# Simp Language — VS Code 扩展

TypeScript 客户端通过标准输入输出运行 `simpc serve --stdio`。服务器入口是 `selfhost/src/Server.simp`；`simpc` 是使用 clx 编译的自举编译器可执行文件。

## 配置

将 `simp.executablePath` 设为仓库根目录 `simpc` 可执行文件的绝对路径。在受信任的 Simp 仓库中也可以设为 `./simpc`。默认值 `simpc` 从 PATH 查找。

用命令面板中的 `Simp: Restart Language Server` 重启，`Simp: Show Language Server Log` 查看日志，`Simp: Check Workspace` 立即检查工作区。`simp.trace.server` 可选 `off`、`messages`、`verbose`。

### 诊断和快速修复

- 光标放在报错的名称上，按 `Ctrl+.`（macOS：`Cmd+.`）查看可用修复。支持替换疑似拼错的变量或模块成员，以及把未声明变量的赋值 `=` 改成声明 `:=`。应用前请确认确实需要新建变量。
- 状态栏显示当前文档的 Simp 错误数和警告数。点击计数打开问题面板。修复会绑定到文档版本，避免编辑后误用旧位置。
- `simp.workspaceDiagnostics` 控制自动检查未打开的源码和 `simp.toml`；关闭后仍检查当前打开的 Simp 文件。`simp.diagnosticDelay` 控制后台检查延迟，默认 750 毫秒，范围 100–10000 毫秒。
- 清单检查覆盖模块名、目标平台和依赖别名。编辑过程中清单暂时不合法时仍能获得源码诊断。构建时编译器会执行完整的清单校验。

## 功能

- 打开、修改和保存文档时运行编译器前端与语义检查。编辑变更使用 UTF-16 位置，关闭文件后依赖方重新读取磁盘版本。编辑器只读取清单中的外部依赖别名，不下载依赖。
- 支持定义、声明、引用、文档高亮、悬停、补全、签名帮助、文档和工作区符号、重命名及语义高亮。扩展监听 `.simp` 和清单变化，另有 TextMate 高亮。
- 悬停与补全利用语法树推断泛型调用、容器、模式绑定和分支返回类型。内置函数、Lua 和 C 提供签名与说明。语义高亮区分参数、类型、注释、字符串分隔符、转义和插值表达式。
- 插件发现工作区内含 `simp.toml` 的项目，按文件发送 `simp/checkFile` 请求检查未打开的文档。缓存位于 VS Code 工作区存储，以项目清单和源码内容校验。有未保存的 Simp 文件时跳过缓存。独立 stdio 客户端需自行调度后台请求。
- 导航依赖源码索引，引用和重命名会扫描工作区。复杂宏生成的引用可能无法定位，重命名前请预览更改。类型推断有递归深度与调用次数限制；完整检查请运行 `./simpc check 项目目录`。

## 开发与验证

在 `vscode-extension/` 中使用 `pnpm install --frozen-lockfile` 准备依赖，然后运行 `pnpm run check`、`pnpm run bundle`。按 F5 启动扩展开发宿主，打开 `examples/projects/library_desk` 验证跨文件功能。`pnpm run package` 可生成 VSIX。

在仓库根目录运行 `selfhost/build_native.sh` 可生成原生的 `simpc` 可执行文件；`python3 selfhost/test_lsp.py bootstrap/simpc_seed.lua` 可单独验证 stdio 协议。

打包后在仓库根目录运行扩展宿主回归。需要本机的 `code` 命令和图形会话；缺少 `simpc` 时脚本会先调用 `selfhost/build_native.sh`。脚本使用临时配置和项目副本，验证跳转、重启、嵌套项目、缓存、无效清单和快速修复：

```sh
bash vscode-extension/test/run-host.sh
```
