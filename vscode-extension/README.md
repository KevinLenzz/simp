# Simp Language — VS Code 扩展

TypeScript 客户端通过标准输入输出运行 `simp serve --stdio`。服务器入口是 `selfhost/src/Server.simp`，由仓库的 LuaJIT 启动脚本加载自举 seed。

## 配置

将 `simp.executablePath` 设为仓库根目录 `simp` 脚本的绝对路径。在受信任的 Simp 仓库中也可以设为 `./simp`。默认值 `simp` 从 PATH 查找。旧的 Go 可执行文件可能不认识新语法。

用命令面板中的 `Simp: Restart Language Server` 重启，`Simp: Show Language Server Log` 查看日志，`Simp: Check Workspace` 立即检查工作区。`simp.trace.server` 可选 `off`、`messages`、`verbose`。

## 功能

- 打开、修改和保存文档时运行编译器前端与语义检查。编辑变更使用 UTF-16 位置，关闭文件后依赖方重新读取磁盘版本。编辑器只读取清单中的外部依赖别名，不下载依赖。
- 支持定义、声明、引用、文档高亮、悬停、补全、签名帮助、文档和工作区符号、重命名及语义高亮。扩展监听 `.simp` 和清单变化，另有 TextMate 高亮。
- 悬停与补全利用语法树推断泛型调用、容器、模式绑定和分支返回类型。内置函数、Lua 和 C 提供签名与说明。语义高亮区分参数、类型、注释、字符串分隔符、转义和插值表达式。
- 插件发现工作区内含 `simp.toml` 的项目，按文件发送 `simp/checkFile` 请求检查未打开的文档。缓存位于 VS Code 工作区存储，以项目清单和源码内容校验。有未保存的 Simp 文件时跳过缓存。独立 stdio 客户端需自行调度后台请求。
- 导航依赖源码索引，引用和重命名会扫描工作区。复杂宏生成的引用可能无法定位，重命名前请预览更改。类型推断有递归深度与调用次数限制；完整检查请运行 `./simp check 项目目录`。

## 开发与验证

在 `vscode-extension/` 中使用 `pnpm install --frozen-lockfile` 准备依赖，然后运行 `pnpm run check`、`pnpm run bundle`。按 F5 启动扩展开发宿主，打开 `examples/projects/library_desk` 验证跨文件功能。`pnpm run package` 可生成 VSIX。

仓库根目录运行 `python3 selfhost/test_lsp.py bootstrap/simpc_seed.lua` 可单独验证 stdio 协议。

打包后在仓库根目录运行扩展宿主回归（要求 PATH 中的 `simp` 指向本仓库的 seed）：

```sh
code --disable-extensions --extensionDevelopmentPath="$PWD/vscode-extension" \
  --extensionTestsPath="$PWD/vscode-extension/test/host.cjs" "$PWD/examples/projects/library_desk"
```
