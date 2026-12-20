# Simp 示例索引

从 [Hello World](basics/hello_world.simp) 开始，或直接看 [订单金额与错误传播](effects/order_total.simp)、[动态 Map](collections/dynamic_maps.simp)、[协程交接](concurrency/rendezvous.simp)。示例文件名用小写下划线，项目内部的模块文件与模块名一致，首字母大写。

## 运行与验证

以下命令都从仓库根目录执行。单文件示例旁的同名 `.stdout` 是预期标准输出，项目的预期输出在项目根目录的 `expected.stdout`。

```sh
# 不带 -o 时产物写到当前目录的 target/<Lua 版本>/<配置>/single/ 下
go run ./cmd/simp examples/basics/hello_world.simp
luajit target/luajit/debug/single/examples/basics/hello_world.lua

go run ./cmd/simp -o /tmp/simp_hello.lua examples/basics/hello_world.simp
luajit /tmp/simp_hello.lua

# 使用本地依赖和已有锁文件，不需要访问 Git 服务
go run ./cmd/simp build --locked -o /tmp/simp_meter examples/projects/signal_meter
luajit /tmp/simp_meter/main.lua

# 所有示例：编译为 Lua、运行、逐字节比较输出
go test -run '^TestExamples$' -count=1 -v

# 只看某个分类或示例
go test -run '^TestExamples$/^patterns$' -count=1 -v
go test -run '^TestExamples$/^collections$/^dynamic_maps$' -count=1 -v

# 额外逐个构建并运行原生程序。clx 安装方式见上级 README
CLX=/tmp/simp-clx/build/clx go test -run '^TestExamples$' -count=1 -parallel 4 -timeout 15m
```

完整测试需要 LuaJIT、`cc` 和 `clang`（读取 C 函数签名）；原生构建还需要 clx、C++ 编译器和 `ar`。测试只在临时目录写构建产物。新增单文件案例时请提交 `.simp` 与 `.stdout`；完整项目放在 `projects/<项目名>/`，包含 `simp.toml`、`simp.lock`、`src/main.simp` 和 `expected.stdout`。`TestExamples` 会自动发现它们。

## 基础与数据

| 目录          | 示例                                                                                                                                                                                                                                                                                    |
| ------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `basics`      | [问候](basics/hello_world.simp) · [字符串与缩进](basics/multiline_and_raw_strings.simp) · [路径与注释](basics/paths_and_comments.simp) · [作用域与遮蔽](basics/scope_shadowing.simp) · [循环与分支](basics/loops_and_branches.simp) · [控制流表达式](basics/control_values.simp) · [循环返回值](basics/loop_values.simp) · [match 表达式](basics/match_values.simp) · [带标签的跳出](basics/labeled_break.simp)         |
| `numbers`     | [大整数](numbers/big_integers.simp) · [精确小数](numbers/exact_decimals.simp)                                                                                                                                                                                                           |
| `collections` | [动态 Map](collections/dynamic_maps.simp) · [二维列表](collections/nested_lists.simp) · [播放列表编辑](collections/edit_playlist.simp) · [库存配对与编号](collections/number_inventory.simp) · [分数汇总](collections/score_summary.simp) · [词频统计](collections/word_frequency.simp) · [标准库与链式调用](collections/library_stdlib.simp) |
| `algorithms`  | [二分查找](algorithms/binary_search.simp) · [按成绩排序](algorithms/sort_finish_times.simp) · [筛选并汇总加班时长](algorithms/total_overtime.simp)                                                                                                                                      |

## 函数与类型

| 目录        | 示例                                                                                                                                                                                                                  |
| ----------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `functions` | [调用日志](functions/log_calls.simp) · [默认参数](functions/default_arguments.simp) · [闭包装饰器与元信息](functions/wrapper_metadata.simp) · [装饰器叠加](functions/stacked_decorators.simp) · [运算符重载](functions/operator_overload.simp)                       |
| `patterns`  | [嵌套解构](patterns/destructuring.simp) · [重复绑定与守卫](patterns/check_transfer.simp) · [Pin 与重新绑定](patterns/pin_and_rebind.simp) · [具名 Map 事件](patterns/route_inventory_events.simp) · [多子句运费计算](patterns/shipping_fee.simp)                       |
| `generics`  | [恒等函数](generics/identity.simp) · [同型分派](generics/type_dispatch.simp) · [子句绑定](generics/clause_bindings.simp) · [嵌套容器](generics/nested_containers.simp) · [联合类型回退](generics/union_fallback.simp) · [类型别名与 Map 键](generics/type_alias_and_map_keys.simp) |
| `effects`   | [可选地址](effects/optional_address.simp) · [订单错误传播](effects/order_total.simp) · [表达式传播](effects/expression_propagation.simp) · [惰性分页生成器](effects/lazy_page_preview.simp) |
| `macros`    | [编译期条件与遍历](macros/debug_fields.simp)                                                                                                                                                                          |

## 协作、模块与项目

| 目录          | 示例                                                                                                                                                                                                                                          |
| ------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `concurrency` | [Actor 计数器](concurrency/actor_counter.simp) · [Actor 隔离复制](concurrency/actor_isolation.simp) · [Actor 监督重启](concurrency/actor_supervisor.simp) · [Actor 热升级](concurrency/actor_upgrade.simp) · [无缓冲通道](concurrency/rendezvous.simp) · [启动时求值](concurrency/eager_arguments.simp) · [接收与关闭](concurrency/receive_and_close.simp) · [select 分支](concurrency/select_cases.simp) |
| `modules`     | [模块私有计数器与具名导入](modules/private_counter.simp)                                                                                                                                                                                      |
| `interop`     | [调用 abs](interop/libc_abs.simp) · [数学库](interop/libc_math.simp) · [字符串与字符函数](interop/libc_strings.simp)，签名自动读取                                                                                                            |
| `showcase`    | [阶乘、成绩与嵌套匹配](showcase/factorial_and_scores.simp) · [装饰器、宏、生成器与并发](showcase/decorated_pipeline.simp)                                                                                                                     |
| `projects`    | [步道里程报告：多文件、嵌套模块与本地工作区](projects/trail_report/src/main.simp) · [信号表：Simp 调用本地 Lua 和 C 包](projects/signal_meter/src/main.simp) · [图书馆前台：VS Code 扩展与 LSP 测试项目](projects/library_desk/src/main.simp) |
