# Simp 教程维护规则（AGENTS.md）

本文件约束 `tutorial/` 下所有教程内容的编写、修改与验证。开始编辑前先阅读本文件与 [PLAN.md](./PLAN.md)。

## 1. 读者分层（强制）

- **第 0 章**面向完全零基础的小白：
  - 不假设读者写过代码、用过终端或了解工具链。
  - 第一次出现的编程概念（程序、终端、路径、文件、变量、表达式、函数、列表、错误等）必须先用生活化语言解释，再给术语和示例。
  - 命令要写清在哪个目录执行、会出现什么现象、如果出错先看哪里。
- **第 1 章起**面向已有一般编程概念和工具链概念的读者：
  - 可以直接使用变量、函数、作用域、构建、依赖、CLI、版本控制等术语。
  - 重点放在 Simp 的语义、设计取舍、标准库接口、并发、宏、验证、项目与工具链。
- 不要用第 1 章之后的写法倒灌第 0 章；第 0 章不要提前抛出未解释的术语。

## 2. 内容与结构

- 每章必须有本章导读页（`index.mdx`），说明学习目标、前置知识和阅读路线。
- 每章至少包含一张 Mermaid 图，用于辨析概念、流程或数据关系；每章最后一页应有本章小结与练习。
- 每个页面顶部必须有 frontmatter `title` 与 `description`；标题简洁明确，避免只有“简介”这类模糊标题。
- 小节结构使用 `##` / `###`，每个页面围绕一个主题，不要把整章塞进单页。
- 重要的注意事项使用 Starlight 的 `<Aside type="note|tip|caution|danger">`，操作步骤使用 `<Steps>`，多方案对比使用 `<Tabs>` / `<TabItem>`。
- 需要互动时优先复用已有纯静态组件：
  - `src/components/Quiz.astro`：选择题即时反馈；
  - `src/components/TraceRunner.astro`：逐步运行/输出演示；
  - `src/components/MemoryBoxes.astro`：变量盒子、`:=`/`=` 与作用域遮蔽演示；
  - `src/components/PipelineExplorer.astro`：编译流水线阶段点击探索；
  - `src/components/SliceLab.astro`：切片起点、终点、步长交互实验；
  - `src/components/AliasLab.astro`：别名、引用与切片复制可视化；
  - `src/components/Mermaid.astro`：Mermaid 图容器，使用 `@panzoom/panzoom` 提供拖动、滚轮/双指缩放与双击复位。
- 新增交互组件必须保持**零额外框架依赖、纯客户端、离线可用、亮暗主题都可读**，并监听 `astro:page-load` 以支持页面切换；组件内文案按 `Astro.currentLocale` 做中英文切换。不要为了组件效果引入 React、shadcn、tldraw 等重型依赖；如确需新增外部库，必须先征得用户明确同意并确认仍可纯静态托管。
- 每章最后一页必须有“本章小结”和“练习”；概念首次出现时使用[1.4 术语、渊源与概念对照](src/content/docs/ch01/04-terminology-lineage.mdx)中的标准术语与英文名，不生造名词。

## 3. Mermaid 图与前置组件

- 图示统一用 `src/components/Mermaid.astro`：

```mdx
import Mermaid from '../../../components/Mermaid.astro';

<Mermaid chart={`flowchart TD
  A["写代码"] --> B["检查"]
`} caption="图注：说明这张图要辨析的概念" />
```

- 图必须辅助解释，不要为了凑数堆装饰图；节点标签避免复杂 HTML 和未转义的特殊符号。
- **排版与字号要求（强制）**：
  - Mermaid 使用 `useMaxWidth: false`、`htmlLabels: true`、`wrappingWidth: 200`、`themeVariables.fontSize: '16px'` 渲染，CSS 中 Mermaid 文本字号保持 16px；不要用整体缩小 SVG 代替换行/布局调整。
  - 节点多、标签长的流程图优先使用 `flowchart TD` 或分组/分行布局，并用 `<br/>` 合理换行；避免一条超宽横向长链把字体压小或产生严重横向滚动。
  - **拖动与缩放必须使用 `@panzoom/panzoom`**（`Panzoom(node, { canvas: true, cursor: 'grab', minScale: 0.5, maxScale: 4, step: 0.3 })`），不要自行添加缩放按钮或工具栏；`Mermaid.astro` 只输出 `.mermaid-viewport[data-mermaid-viewport]` + `.mermaid`，`Footer.astro` 负责初始化 Panzoom、绑定滚轮缩放（`{ passive: false }`）、双击复位与键盘 `+`/`-`/`0` 操作。
  - Mermaid 由 `Footer.astro` 在客户端本地 bundle 渲染（不引用 CDN），监听 `astro:page-load` 并在 `data-theme` 变化时按亮/暗主题重新渲染；Panzoom 实例在重绘时复用，保持当前平移与缩放状态。
- 需要动画/交互演示时使用 `TraceRunner` 展示“上一步/下一步/输出/说明”，需要检查理解时使用 `Quiz` 给出即时应答反馈；`MemoryBoxes`、`AliasLab`、`PipelineExplorer`、`SliceLab` 用于对应概念的生动演示。

## 4. 中文写作与中英文空格（强制）

- 默认语言（`root`，`lang: 'zh-CN'`）正文使用简体中文；英文页面（`src/content/docs/en/`）使用清晰自然的英文，两套内容结构一一对应。语言清晰、直白、少堆砌形容词，先讲“是什么/为什么”，再讲“怎么做”。
- **中文与英文单词、数字、行内代码/术语之间保留一个空格**：
  - 正确：`使用 Starlight 部署`、`第 2 章介绍 Match 表达式`、`传入 3 个参数`
  - 错误：`使用Starlight部署`、`第2章介绍Match表达式`、`传入3个参数`
- 技术专名保持统一：Simp、Lua、LuaJIT、Astro、Starlight、Pagefind、Actor、Mermaid、CRDT、CLI、LSP、VM 等；不要在正文里随意换大小写。
- 代码块、命令、路径、错误码使用反引号；命令块标注 `sh`，Simp 代码块标注 `simp`，Lua 代码块标注 `lua`。

## 5. 搜索（Pagefind）与双语切换要求（强制）

- `astro.config.mjs` 的默认语言必须保持 `zh-CN`：当前 Starlight 0.43 使用 `locales.root.lang: 'zh-CN'`，并配置 `en: { label: 'English', lang: 'en' }`；不要把默认语言改成 `en` 或省略 `lang`。
- **语言切换**：使用 `src/components/LanguageToggle.astro` 覆盖 Starlight 的 `LanguageSelect`，在页面导航右上角（与主题编辑器按钮同一组）提供“中文 / EN”分段切换按钮；主题按钮由 `ThemeEditor.astro` 提供。
- 每个中文页面必须在 `src/content/docs/en/` 下有对应的英文页面（`<html lang="en">`），路径镜像，不允许只靠 Starlight 回退显示中文；新增/重命名页面时同步更新两套文件与 `sidebar` 的 `translations`。
- `LanguageToggle` 根据当前路径与 `BASE_PATH` 生成对应语言 URL；内部链接保持相对路径，以便 GitHub Pages 子路径下中英文切换都正确。
- 标题、描述和正文同时提供中文与关键英文术语（例如“形式化验证 Veri”“并发 Actor”“分布式 VM”），确保中英文关键词都能被检索；英文页面保留 Simp 关键字与英文术语。
- 严格遵守中英文空格规则，避免 `使用Starlight部署` 这类粘连文本降低 Pagefind 分词质量。
- 不要关闭或绕过 Starlight 自带搜索；修改 `pagefind` 配置时至少执行一次 `pnpm build`，确认 `dist/pagefind/` 正常生成，并检查中文页 `<html lang="zh-CN">`、英文页 `<html lang="en">`。
- 新增或重命名页面后同步更新 `astro.config.mjs` 的 `sidebar` 及其中英文 `label`/`translations`。

## 6. 主题要求（强制）

- 站点使用 `src/components/ThemeEditor.astro` 覆盖 Starlight `ThemeSelect`：内部保留 Starlight 默认 `ThemeSelect` 及其 `starlight-theme` 本地存储与 `data-theme` 切换逻辑，外观改为 nav 右上角的“主题”按钮 + 主题编辑器弹出面板（自动 / 浅色 / 深色），不要删除默认选择器逻辑或让按钮消失。
- 主题按钮与中英文 toggle 并排放在页面 nav 右上角（桌面 header right-group 与移动菜单 footer 都会渲染），弹出面板支持键盘 Escape 与点击外部关闭；切换主题时 Mermaid 图必须重绘。
- **tweakcn 多配色主题系统**：所有配色主题集中定义在 `src/styles/tweakcn-themes.css`。默认主题 `indigo` 使用 `:root, :root[data-theme='light']` 与 `.dark, :root[data-theme='dark']`；其他主题使用 `:root[data-theme-palette='<id>'][data-theme='light']` 与 `:root[data-theme-palette='<id>'][data-theme='dark']`。每个主题必须同时提供完整浅色与暗色令牌；`src/styles/custom.css` 的桥接区只负责把这些令牌映射到 Starlight `--sl-color-*` 和自定义 `--simp-*` 变量。
- 新增 tweakcn 配色时：在 `tweakcn-themes.css` 添加浅/暗两块令牌与 `[data-palette-chip='<id>']` 预览色块变量，在 `ThemeEditor.astro` 的 `palettes` 列表中加入 id 与中英文名称；如果导出的是不含 `hsl()` 的 HSL 三元组，必须写成 `hsl(var(--token))`。不要把颜色写死在组件里。
- 右上角“主题编辑器”必须同时支持：tweakcn 配色方案列表（`data-theme-palette-option`，写入 `html[data-theme-palette]` 与 localStorage `simp-theme-palette`）和显示模式 自动/浅色/深色（复用 Starlight `starlight-theme` 逻辑）；`Header.astro` 在页面头部提前恢复 `data-theme-palette`。切换配色后 Mermaid 图也必须按新主题令牌重绘。
- 修改主题相关 CSS 后，至少在多个配色主题的亮色与暗色下检查正文、代码块、Mermaid 图、Quiz、TraceRunner、主题编辑器面板、版心/语言按钮的可读性，并验证右上角“主题编辑器”切换配色与显示模式都能正确驱动对应 tweakcn 令牌；配色与显示模式应独立生效并持久化。

## 6.1 版心与右侧目录布局（强制）

- 页面 nav 右上角必须提供“版心”按钮（`src/components/LayoutToggle.astro`），与“主题编辑器”和“中文 / EN”并排；按钮在“版心 · 较窄”和“版心 · 充满”之间切换，分别对应 `html[data-content-layout='narrow']`（默认 45rem 舒适版心）与 `html[data-content-layout='wide']`（自动充满中部）。
- 版心模式保存在 `localStorage` 的 `simp-content-layout` 键中，`Header.astro` 在页面头部内联提前设置 `data-content-layout` 以避免闪烁；新增页面或组件不得覆盖该属性。
- 桌面端右侧“本页内容”目录列宽使用 `--simp-toc-width: clamp(16rem, 20vw, 20rem)`，左边界靠右贴合、目录容器宽度充满目录列，避免右侧出现大片空白；中间版心在左导航与右目录之间居中。
- 窄版心模式正文最大宽度为 45rem（`--simp-content-narrow`）；充满模式取消最大宽度并铺满主内容区，保留适度左右内边距。修改布局 CSS 后至少检查 72rem 以上桌面宽度与普通内容页的目录、正文、Mermaid 图与表格可读性。

## 7. 代码与命令的准确性

- 语言特性以仓库当前实现为准：`README.md`、`simp语言语法.txt`、`examples/`、`selfhost/runtime.lua`、`selfhost/src/`。
- 不要写入尚未实现的语法、标准库或 CLI 选项；无法确定时先查源码或用 `./simp` / `./simpc` 实测。
- 第 0 章示例优先使用仓库自带示例，如 `examples/basics/hello_world.simp`、`examples/basics/control_values.simp`、`examples/collections/`。
- 命令示例优先使用根目录相对路径；临时构建产物说明写到 `target/` 或 `/tmp/`，不要把教学临时文件提交进仓库。
- 涉及 `Contract:`、`Veri:`、`AgentArea:`、`State`、`Live`、`Semantic`、`VM` 等高级主题时，保持与实现一致的缩进和大小写。

## 8. 纯静态与 GitHub Pages（强制）

- 教程站点必须是**纯前端静态站点**：不引入 SSR adapter、服务端 API 或运行时后端；Pagefind 搜索、Mermaid 渲染与 `Quiz`/`TraceRunner` 交互全部在浏览器端完成，依赖本地打包资源，不引用在线 CDN。
- 站内链接必须使用相对路径（如 `../02-patterns/`、`ch00/`），不要写死 `/ch00/` 这类根绝对路径，确保部署到 GitHub Pages 项目子路径时仍然可用。
- `astro.config.mjs` 从 `SITE_URL` 与 `BASE_PATH` 环境变量读取站点地址与基础路径，本地默认 `base: '/'`；不要为了本地预览去改动部署 workflow 的 `BASE_PATH`。
- GitHub Pages 部署由仓库根目录 `.github/workflows/deploy-tutorial.yml` 完成：它把 `BASE_PATH` 设为仓库名对应的子路径，安装 `tutorial/` 依赖并上传 `tutorial/dist`。
- 需要验证子路径构建时运行：

```sh
SITE_URL=https://kevinlenzz.github.io BASE_PATH=/simp pnpm build
```

检查生成页面中的站内链接、`_astro` 资源与 `pagefind` 路径都带有 `/simp/` 前缀。

## 9. 构建与验证

在 `tutorial/` 目录运行：

```sh
pnpm install
pnpm build
pnpm preview
```

提交前至少确认：

- `pnpm build` 退出码为 0；
- `dist/index.html` 存在且 `<html lang="zh-CN">`，`dist/en/index.html` 存在且 `<html lang="en">`；
- `dist/pagefind/` 存在并可用中英文查询命中结果；
- 新增 Mermaid 图在构建后的页面可渲染、字号清晰（16px 正常大小），`@panzoom/panzoom` 拖动/滚轮缩放/双击复位可用，亮暗主题切换后重绘正常；
- 右上角“中文 / EN”切换在中文页与英文页之间正确跳转并保留当前页面路径；
- 修改内容不改变第 0 章/第 1 章及以后的读者分层。
