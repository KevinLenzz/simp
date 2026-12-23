# Simp 教程（Astro Starlight）规划

## 目标

在仓库根目录的 `tutorial/` 下，使用 pnpm + Astro Starlight 构建一套可本地开发、纯静态构建、中英文切换、双语搜索可用的教程站点：

- 清晰直白、内容细致，面向两类读者严格分层：
  - 第 0 章：完全零基础，从“程序是什么”讲到能独立运行并修改一个小项目，附常见问题与自测清单。
  - 第 1 章起：面向具备一般编程和工具链概念的读者，覆盖 Simp 的语言、类型模型、内存模型、工具链、运行时与工程实践。
- 章节、小节结构完整，每章都有 Mermaid 概念图与小结/练习；必要时加入交互式前端组件。
- **Mermaid 图**使用换行式布局与正常字号（16px），不靠整体缩小 SVG 压小字体；拖动与缩放统一使用 `@panzoom/panzoom`（滚轮/双指缩放、拖动平移、双击复位），不添加自建缩放按钮。
- 基本主题同时提供亮色与暗色；页面 nav 右上角提供“主题编辑器”按钮（`ThemeEditor.astro` 覆盖 `ThemeSelect`，内部保留 Starlight 默认 `ThemeSelect` 的 `starlight-theme` 本地存储与 `auto / light / dark` 逻辑），点击打开自动/浅色/深色面板，与中英文 toggle 并排。
- **中英文切换**：在页面导航右上角提供“中文 / EN” toggle；默认语言 `zh-CN`，英文内容位于 `src/content/docs/en/`，页面结构一一对应。
- Pagefind 搜索中英文都可用：配置 `locales.root.lang: 'zh-CN'` 与 `en`，正文遵循中英文之间一个空格的写作规范，并保留关键英文术语。
- 使用标准术语并标明渊源，不生造概念；参考 `ch01/04-terminology-lineage.mdx`。
- 纯前端静态站点，可部署到 GitHub Pages（含子路径 `BASE_PATH` 支持）。
- 维护约束写入 `tutorial/AGENTS.md`，规划与进度写入 `tutorial/PLAN.md`。

## 技术方案

- 框架：Astro `^7.5.3` + `@astrojs/starlight` `^0.43.4`，使用 pnpm 管理依赖。
- 内容：`src/content/docs/`（中文默认 locale）与 `src/content/docs/en/`（英文镜像）按章节组织 MDX 页面。
- 导航与双语：`astro.config.mjs` 显式维护侧边栏章节树，每个 label 带 `translations: { en: ... }`；`locales` 配置 `root: zh-CN` 与 `en`；用 `src/components/LanguageToggle.astro` 覆盖 Starlight `LanguageSelect`，在页面 nav 右上角（与主题选择器同组）渲染“中文 / EN”分段按钮。
- 搜索：Starlight 默认 Pagefind；`locales.root.lang: 'zh-CN'` 与 `en` 双语索引；配置 Pagefind `index.includeCharacters`；构建后检查 `dist/pagefind/`、中文页 `<html lang="zh-CN">` 与英文页 `<html lang="en">`。
- 主题：`src/components/ThemeEditor.astro` 覆盖 Starlight `ThemeSelect`，在 nav 右上角显示“主题编辑器”按钮与弹出面板（auto / light / dark）；内部嵌入并复用 Starlight 默认 `ThemeSelect` 逻辑与 `starlight-theme` 本地存储；`src/styles/tweakcn-themes.css` 集中维护多套 tweakcn 配色（含浅色/暗色 token 对，html[data-theme-palette] + data-theme 切换），再经 `src/styles/custom.css` 的桥接映射到 Starlight `--sl-color-*` 与自定义 `--simp-*` 变量；ThemeEditor 面板同时提供配色方案与显示模式选择。
- Mermaid：`src/components/Mermaid.astro` 输出 `.mermaid-figure` + `.mermaid-viewport[data-mermaid-viewport]` + `.mermaid`；`Footer.astro` 客户端本地加载 `mermaid` 与 `@panzoom/panzoom`，配置 `useMaxWidth: false`、`htmlLabels: true`、`wrappingWidth: 200`、`flowchart TD/TB` + `<br/>` 换行排版，CSS 统一 16px 字号；Panzoom 使用 `canvas: true` 实现拖动、滚轮/双指缩放（50%–400%）、双击复位与键盘 `+/-/0`，不添加自建按钮；在 `astro:page-load` 与 `data-theme` 变化时重绘并复用 Panzoom 实例。
- 交互组件（全部为零依赖纯客户端实现，不引入 React/shadcn/tldraw 等重型依赖；组件内 UI 文案按 `Astro.currentLocale` 中英文切换）：
  - `src/components/Quiz.astro`：选择题即时反馈（第 0 章、第 4 章、第 5 章、第 12 章）。
  - `src/components/TraceRunner.astro`：逐步运行/输出演示（第 0 章）。
  - `src/components/MemoryBoxes.astro`：变量盒子、`:=`/`=` 与作用域遮蔽可视化（第 0 章、第 2 章、第 5 章）。
  - `src/components/PipelineExplorer.astro`：编译流水线阶段点击探索（第 1 章）。
  - `src/components/SliceLab.astro`：切片起点、终点、步长交互实验（第 3 章）。
  - `src/components/AliasLab.astro`：变量绑定、别名与浅拷贝可视化（第 5 章）。
- 代码高亮：Starlight 自带 Expressive Code，代码块语言使用 `simp`、`sh`、`lua` 等（`simp` 别名到 Lua 词法高亮）。
- 版心与目录：`LayoutToggle.astro` 位于 nav 右上角，与主题、语言按钮并排；切换 45rem 舒适窄版心（默认）与自动充满中部；右侧目录列收窄为 `clamp(16rem, 20vw, 20rem)` 并靠右，中间版心居中，减少右侧空白。
- 纯静态部署：不引入 SSR/服务端运行时；站内链接使用相对路径；`astro.config.mjs` 支持 `SITE_URL`/`BASE_PATH` 环境变量，`.github/workflows/deploy-tutorial.yml` 自动构建并发布 `tutorial/dist` 到 GitHub Pages。

## 章节规划

### 第 0 章 · 完全零基础入门（不假设编程或工具链经验）
- [x] 0.0 本章导读：为什么可以学会编程、如何使用本教程
- [x] 0.1 程序、工具与计算机：把“写代码”讲清楚
- [x] 0.2 终端、路径与文件：第一次和命令行打交道
- [x] 0.3 第一次运行 Simp：复制、运行、读懂输出
- [x] 0.4 变量、文字、数字与选择：让程序记住信息并做判断
- [x] 0.5 重复、函数与错误：批量做事、复用逻辑、看懂报错
- [x] 0.6 小项目：成绩记录器，从零到可运行
- [x] 0.7 常见问题与自测清单：终端、缩进、报错与进入第 1 章前的自测

### 第 1 章 · 全景与工具链（面向有编程/工具链基础的读者）
- [x] 1.0 本章导读
- [x] 1.1 Simp 的设计与编译流水线
- [x] 1.2 CLI、构建产物与项目结构
- [x] 1.3 LSP、诊断与学习路径
- [x] 1.4 术语、渊源与概念对照：用标准术语替代生造词

### 第 2 章 · 基础语法
- [x] 2.0 本章导读
- [x] 2.1 值、变量与运算符
- [x] 2.2 字符串、数字与 range
- [x] 2.3 分支、循环与循环表达式（含本章小结与练习）

### 第 3 章 · 集合与标准库
- [x] 3.0 本章导读
- [x] 3.1 List、Map、Tuple 与 Atom
- [x] 3.2 切片与不齐长嵌套列表（含 SliceLab 与边界表）
- [x] 3.3 Option、Result 与标准库（含本章小结与练习）

### 第 4 章 · 类型模型（新增）
- [x] 4.0 本章导读：动态类型、可选运行时标注、ADT、设计契约等标准术语
- [x] 4.1 值的分类与运行时表示：Int/Decimal、Str/Char、Bool/None/Atom、List/Tuple/Map/命名 Map、Tagged、函数与能力句柄
- [x] 4.2 可选类型标注与运行时检查：检查时机、支持类型、限制与与静态类型的区别
- [x] 4.3 泛型、类型别名与记录类型：`'T` 绑定表、typedef、联合类型、开放命名 Map 记录
- [x] 4.4 类型、模式匹配与契约的分层：类型/模式/Contract/Veri/State 的职责边界

### 第 5 章 · 内存模型（新增）
- [x] 5.0 本章导读：值语义/引用语义、别名、call-by-sharing、词法作用域、GC、Actor、CRDT 等标准术语
- [x] 5.1 变量、值与引用：别名、浅拷贝、可变/不可变、结构相等、参数传递与 AliasLab
- [x] 5.2 作用域、闭包与生命周期：遮蔽、闭包捕获绑定、顶层/模块状态、GC 与长生命周期闭包
- [x] 5.3 Actor 隔离与消息复制：深拷贝算法、循环引用、能力句柄、禁止值、生命周期
- [x] 5.4 共享句柄、分布式边界与内存规则：CodeDoc/SharedMap/StateCell、VM 序列化限制、完整规则表

### 第 6 章 · 函数与模式匹配
- [x] 6.0 本章导读
- [x] 6.1 函数、默认参数与闭包
- [x] 6.2 多子句与模式匹配（含穷尽性/不可达诊断与练习）
- [x] 6.3 装饰器与运算符重载（含本章小结与练习）

### 第 7 章 · 模块、项目与包管理
- [x] 7.0 本章导读
- [x] 7.1 模块与 use（嵌套模块、私有成员、诊断）
- [x] 7.2 项目清单、锁文件与工作区
- [x] 7.3 packages、vendor 与缓存（含常见误区、本章小结与练习）

### 第 8 章 · 类型、契约与形式化验证
- [x] 8.0 本章导读
- [x] 8.1 类型标注与泛型（进阶速览，链接第 4 章完整模型）
- [x] 8.2 Contract 与能力安全
- [x] 8.3 Veri 形式化检验（含本章小结与练习）

### 第 9 章 · 宏与元编程
- [x] 9.0 本章导读
- [x] 9.1 卫生 AST 宏
- [x] 9.2 Lua 互操作与 C FFI（含本章小结与练习）

### 第 10 章 · Actor 与代数效应
- [x] 10.0 本章导读
- [x] 10.1 Actor 模型（链接第 5 章内存模型）
- [x] 10.2 代数效应与 Fail（含本章小结与练习）

### 第 11 章 · 多 Agent、分布式 VM 与热更新
- [x] 11.0 本章导读（标准术语与设计来源）
- [x] 11.1 AgentArea 与代码 CRDT（链接第 5 章共享边界）
- [x] 11.2 Semantic 与分布式 VM
- [x] 11.3 State 迁移与 Live 热更新（含本章小结与练习）

### 第 12 章 · 综合实战与继续深入
- [x] 12.0 本章导读
- [x] 12.1 测试、检查与调试
- [x] 12.2 自举编译器与源码地图
- [x] 12.3 下一步怎么学（含结业练习）

## 双语内容规划

- 中文默认 locale：`src/content/docs/`（`index.mdx`、`ch00`–`ch12`）。
- 英文 locale：`src/content/docs/en/` 镜像相同目录结构与相对链接，页面完整翻译，不依赖回退页。
- 侧边栏：`astro.config.mjs` 中每个 label 提供 `translations: { en: ... }`。
- 切换组件：`LanguageToggle.astro` 位于页面 nav 右上角，保留当前页面路径与 `BASE_PATH`。
- 组件文案：`Quiz`、`TraceRunner`、`MemoryBoxes`、`AliasLab`、`PipelineExplorer`、`SliceLab`、`Mermaid` 按 `Astro.currentLocale` 自动输出中/英文 UI。

## 纯静态与 GitHub Pages 部署

- 构建输出 `tutorial/dist/` 是纯静态 HTML、CSS、JS 与 Pagefind 索引，可直接托管在 GitHub Pages。
- 仓库根目录的 `.github/workflows/deploy-tutorial.yml` 在推送到 `main` 且改动 `tutorial/` 时运行：
  1. 使用 pnpm 安装 `tutorial/` 依赖；
  2. 设置 `SITE_URL=https://<owner>.github.io` 与 `BASE_PATH=/<repo>` 后执行 `pnpm build`；
  3. 上传 `tutorial/dist` 并通过 GitHub Pages 部署。
- 首次使用需在 GitHub 仓库 Settings → Pages 将 Source 设为 **GitHub Actions**。
- 本地验证子路径部署可执行：

```sh
cd tutorial
SITE_URL=https://kevinlenzz.github.io BASE_PATH=/simp pnpm build
pnpm preview
```

## 验收检查清单

- [x] `tutorial/AGENTS.md` 包含读者分层、内容结构、中英文空格、双语切换、Search、主题、Mermaid 排版/缩放、纯静态与技术准确性规则。
- [x] `tutorial/PLAN.md` 记录架构、完整章节规划（含类型模型/内存模型）与进度。
- [x] 中文页面与 `src/content/docs/en/` 英文页面一一对应，均能静态构建。
- [x] `pnpm build` 在 `tutorial/` 下成功，默认构建与 `BASE_PATH=/simp` 子路径构建都通过。
- [x] 中文页 `dist/index.html` 含 `<html lang="zh-CN">`，英文页 `dist/en/index.html` 含 `<html lang="en">`。
- [x] 导航右上角存在“中文 / EN”toggle 与“主题编辑器”按钮；主题按钮打开自动/浅色/深色面板，切换后主题与 Mermaid 图正常更新，中英文切换正常。
- [x] `dist/pagefind/` 存在并包含中英文索引，中文和英文关键词都能搜索命中。
- [x] 每章至少一张 Mermaid 图；Mermaid 字体为正常 16px 字号，长流程使用换行/纵向布局；使用 `@panzoom/panzoom` 实现拖动与滚轮/双指缩放、双击复位，无自建缩放按钮，亮暗主题切换后可重绘。
- [x] 使用了 `Quiz`、`TraceRunner`、`MemoryBoxes`、`PipelineExplorer`、`SliceLab`、`AliasLab` 等交互组件。
- [x] 主题配色由 `tweakcn-themes.css` 中的多套 tweakcn tokens 统一管理并桥接到 Starlight，每套主题均含完整浅色/暗色令牌，右上角主题编辑器可独立选择配色方案与显示模式，Mermaid 随配色重绘。
- [x] nav 右上角“版心”按钮可在较窄合适版心与自动充满中部之间切换；右侧快速导航左边界右移、宽度收窄，右侧空白明显减少。
- [x] 根仓库运行 `./selfhost/verify.sh` 和 `./selfhost/verify_seed.sh` 无回归。
