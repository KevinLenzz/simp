# Simp Language — VS Code Extension

通过 `simp serve`（stdio LSP）为 Simp 语言提供完整的 VS Code 支持。扩展使用 **pnpm** 管理依赖。

## 功能

- **诊断 / Lint**：解析错误、词法错误、语义检查错误和宏错误，通过 `textDocument/publishDiagnostics` 实时发布；显示严重级别、错误码、源码行、波浪线和关联位置。项目诊断持久化在 `.simp/cache/diagnostics.json`：打开工作区后先发布上次缓存，未缓存的文件在后台诊断；打开或编辑文件后刷新对应缓存。
- **跳转到定义**：`F12` / `editor.action.revealDefinition`，支持局部变量、参数、函数、模块及跨文件 `use` 导入符号。
- **跳转到声明**：`textDocument/declaration`。
- **查找所有引用**：`Shift+F12` / `editor.action.findReferences`，可选包含声明（跨打开文件）。
- **文档/工作区符号**：`Ctrl+Shift+O` 文件大纲（模块、函数、变量）与 `Ctrl+T` 工作区符号搜索。
- **Hover**：悬停变量/参数/函数/模块时显示类型、函数头（包含泛型与多子句）和 `(* ... *)` 文档注释；内置与 atom/数字/字符串等也有提示。
- **代码补全**：作用域内变量、参数、函数、模块、导入成员、内置函数、关键字；输入 `模块.` 或 `对象.` 时补全模块公开成员或可作为首参调用的函数。
- **代码提示 / 签名帮助**：在 `fun(...)` 调用中显示函数签名、参数类型、文档和当前参数高亮。
- **文档高亮**：光标所在符号的当前文档内引用高亮。
- **重命名**：`F2` / `textDocument/rename` + `prepareRename`，重命名符号及跨打开文件的引用。
- **语义高亮**：由语言服务器基于 AST/作用域/词法扫描提供细粒度 token type（关键字按声明/控制/运算符拆分，`namespace`、`type`、`typeParameter`、`function`、`method`、`builtinFunction`、`parameter`、`namedArgument`、`variable`、`property`、`mapKey`、`atom`、`tag`、`decorator`、`label`、`wildcard`、`operator`、`punctuationBracket`、`punctuationDelimiter`、`integer`、`decimal`、`string`、`stringRaw`、`stringMultiline`、`stringDelimiter`、`stringEscape`、`formatStringBrace`、`formatStringPrefix`、`commentLine`、`commentBlock`、`commentDoc`、`commentDelimiter`，以及 `declaration`、`private` 修饰符）。格式化字符串 `{}` 有特殊高亮，`{}` 内表达式与普通代码走同一套分类逻辑。所有自定义类型/修饰符都通过 `contributes.semanticTokenTypes` / `semanticTokenModifiers` 和 `semanticTokenScopes` 注册，可在 VS Code 的 **Inspect Editor Tokens and Scopes** 中查看；并附 TextMate 语法作为回退。
- **状态栏与日志**：语言服务器状态显示、`Simp: Restart Language Server`、`Simp: Show Language Server Log`。

## 构建服务器

扩展需要 `simp` 可执行文件提供 `simp serve`：

```sh
cd ..                       # 仓库根目录
go build -o simp ./cmd/simp
```

把 `simp` 放到 `PATH`，或在 VS Code 设置里配置：

```json
{
  "simp.executablePath": "/absolute/path/to/simp"
}
```

也可以设置为相对工作区路径（如 `./bin/simp`）。

## 开发扩展

```sh
# 在 vscode-extension/ 下
pnpm install
pnpm run compile          # 或 pnpm run check
```

在 VS Code 中打开 `vscode-extension/`，按 `F5` 启动 Extension Development Host（`.vscode/launch.json` 使用 `pnpm run compile` 作为预任务）。可打开仓库根目录的 `examples/` 目录测试 `.simp` 文件；推荐用 `examples/projects/library_desk` 做完整功能验证（含跨文件跳转、引用、hover、补全、签名帮助、重命名、符号与诊断样例，详见该项目下的 `README.md`）。

```sh
# 生成 VSIX（out/extension.js 会先用 esbuild 打包为自包含文件）
pnpm run package
```

产物为 `simp-language-<version>.vsix`，可通过 VS Code 的 “Extensions: Install from VSIX...” 或 `code --install-extension simp-language-<version>.vsix` 安装。

## 设置

| 设置                  | 默认值 | 说明                                           |
| --------------------- | ------ | ---------------------------------------------- |
| `simp.executablePath` | `simp` | `simp` 可执行文件路径；扩展运行 `<path> serve` |
| `simp.trace.server`   | `off`  | LSP 通信跟踪（off/messages/verbose）           |

## 服务器能力

`initialize` 返回的 capabilities 包含：

- `textDocumentSync`：增量同步（UTF-16）
- `completionProvider`（触发字符 `.`）
- `hoverProvider`
- `signatureHelpProvider`（触发字符 `(`、`,`）
- `declarationProvider` / `definitionProvider` / `referencesProvider`
- `documentHighlightProvider` / `documentSymbolProvider` / `workspaceSymbolProvider`
- `renameProvider`（含 `prepareRename`）
- `semanticTokensProvider`（full）

所有诊断使用 `go.lsp.dev/protocol` 的 `Diagnostic`，与 `simp check` 命令行渲染器共享同一套诊断数据。
