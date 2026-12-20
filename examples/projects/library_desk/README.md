# library_desk — VS Code 扩展测试项目

这是一个完整、可构建、可运行的 Simp 项目，专门用来验证 `vscode-extension/` 中的
语言客户端与 `simp serve` 的 LSP 功能。项目本身没有外部依赖，`src/` 下的源码
通过 `simp check`、`simp build --locked` 和 LuaJIT 运行测试。

## 文件

| 路径                       | 用途                                                                                                                          |
| -------------------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| `src/Library.simp`         | `Library.Catalog`（含私有变量与私有子模块 `$shelf`）和 `Library.Loans`；演示文档注释、typed map、多子句参数解构与 `when` 守卫 |
| `src/Stats.simp`           | 统计与展示；演示泛型 `'a`、闭包、`enumerate`、Option/Result 多子句、`?` 错误传播                                              |
| `src/main.simp`            | 入口；演示 `use` 通配/具名导入、模块路径调用、元组解构、`match` 和跨文件调用                                                  |
| `sandbox/diagnostics.simp` | **故意含语义错误**，不在 `src/` 下，不影响构建；用于测试诊断与波浪线                                                          |

## 在 VS Code 中测试

1. 先在仓库根目录构建语言服务器：`go build -o simp ./cmd/simp`，把该路径配置到
   `simp.executablePath`，或把 `simp` 放到 `PATH`。
2. 在 VS Code 中打开本目录 `examples/projects/library_desk`。服务器会从工作区根目录
   或当前打开文件向上查找最近的 `simp.toml`，自动加载 `src/` 下的全部模块；即使
   只打开 `src/main.simp`，跨文件导入也能正确解析并给出零诊断。
   项目诊断缓存保存在 `.simp/cache/diagnostics.json`：首次打开时后台诊断 `src/` 的所有
   文件并写入缓存，再次打开时先立即显示上次缓存，打开某个文件后再刷新该文件的
   诊断（当前项目 `src/` 全为干净文件，打开 `sandbox/diagnostics.simp` 可测试报错）。
3. 按 `F5` 启动扩展开发宿主（见 `vscode-extension/README.md`），或安装打包后的 VSIX。

建议逐项验证：

- **诊断 / Lint**：打开 `sandbox/diagnostics.simp`，应看到多处错误（函数名大小写、未知成员/模块、未定义变量、未声明类型参数、未声明赋值、循环外 `break`、函数外 `return`/`yield`），带错误码、波浪线与关联位置；`src/` 下文件应零诊断。
- **跳转到定义**：在 `src/main.simp` 中 `Catalog.make_book`、`checkout`、`find_book`、`summarize` 上按 `F12`（或 Ctrl+点击），应跳到 `src/Library.simp` / `src/Stats.simp` 的对应函数。
- **跳转到声明**：在 `use Library.{Catalog, Loans}` 的 `Catalog`、`Loans` 上调用声明跳转。
- **查找所有引用**：在 `src/Library.simp` 的 `fun checkout` 或 `fun make_book` 上按 `Shift+F12`，应同时列出 `Stats.simp`、`main.simp` 中的导入与调用。
- **Hover**：悬停 `make_book`、`checkout`（多子句）、`describe_status`（多子句 atom）、`describe_loan`（`Ok`/`Err` 解构）、`identity`（泛型 `'a`），应显示函数头与 `(* ... *)` 文档注释。
- **补全**：在 `src/main.simp` 中输入 `Catalog.`、`Library.`、`Stats.` 触发成员补全；作用域内输入前缀可看到变量、模块、函数、内置函数和关键字。
- **签名帮助**：在 `summarize(books)`、`checkout(books[0], 14)`、`make_book("...", "A1")` 的括号/逗号处查看签名与当前参数。
- **文档/工作区符号**：在 `src/Library.simp` 按 `Ctrl+Shift+O` 查看 `Catalog`、`Loans` 及嵌套函数；按 `Ctrl+T` 搜索 `make_book`、`describe_status`。
- **重命名**：在 `src/main.simp` 或 `src/Library.simp` 的 `find_book`、`make_book`、变量 `books` 上按 `F2`，确认跨打开文件同步修改；`sandbox/` 中的符号也可用于测试非法重命名提示。
- **语义高亮**：打开任意源码，确认关键字、模块/命名空间、函数、方法、参数、变量、mapKey、atom、类型参数、字符串各部件、数字、注释、括号/分隔符、装饰器使用不同语义颜色；在 `src/main.simp` 的 `"查找: {book[@slot]} -> {book[@title]} [{describe_status(book[@status])}]"` 上使用 **Developer: Inspect Editor Tokens and Scopes** 检查 `formatStringBrace`、`formatStringPrefix`，以及 `{}` 内表达式拥有与字符串外相同的 `variable`、`property`、`function` 等语义 token type。
- **文档高亮**：光标停在局部变量或函数名上，确认当前文件内引用被高亮。

## 命令行验证

在仓库根目录执行：

```sh
go run ./cmd/simp check examples/projects/library_desk
go run ./cmd/simp build --locked -o /tmp/library_desk examples/projects/library_desk
luajit /tmp/library_desk/main.lua

# 查看故意出错文件的诊断
go run ./cmd/simp check examples/projects/library_desk/sandbox/diagnostics.simp

# 运行包含本项目的示例测试
go test ./internal/build -run '^TestExamples$/^projects$' -count=1 -v
```

`expected.stdout` 是 `src/main.simp` 的确定性预期输出；`simp.lock` 由
`simp sync` 生成，已固定根清单哈希。
