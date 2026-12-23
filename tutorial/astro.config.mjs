// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// GitHub Pages 项目站点可通过环境变量注入；本地默认部署在站点根路径。
// 示例：SITE_URL=https://<user>.github.io BASE_PATH=/simp pnpm build
const site = process.env.SITE_URL || 'https://kevinlenzz.github.io';
const base = process.env.BASE_PATH || '/';

export default defineConfig({
  site,
  base,
  integrations: [
    starlight({
      title: {
        'zh-CN': 'Simp 语言教程',
        en: 'Simp Language Tutorial',
      },
      description: '面向零基础读者与有经验开发者的 Simp 语言完整教程：从语法、工具链到 Actor、形式化验证、多 Agent 协作、分布式 VM 与热更新。',
      // Starlight 0.43 将默认语言放在 locales.root.lang；等价于旧版的 lang: 'zh-CN'。
      locales: {
        root: { label: '简体中文', lang: 'zh-CN' },
        en: { label: 'English', lang: 'en' },
      },
      customCss: ['./src/styles/tweakcn-themes.css', './src/styles/custom.css'],
      expressiveCode: {
        shiki: {
          langAlias: { simp: 'lua' },
        },
      },
      components: {
        Header: './src/components/Header.astro',
        MobileMenuFooter: './src/components/MobileMenuFooter.astro',
        Footer: './src/components/Footer.astro',
        LanguageSelect: './src/components/LanguageToggle.astro',
        ThemeSelect: './src/components/ThemeEditor.astro',
      },
      pagefind: {
        index: {
          includeCharacters: '+-<>=:_.@#',
        },
      },
      sidebar: [
        { label: '开始阅读', translations: { en: 'Start reading' }, slug: '' },
        {
          label: '第 0 章 · 完全零基础入门', translations: { en: 'Chapter 0 · Zero-basics guide' },
          items: [
            { label: '0.0 本章导读', translations: { en: '0.0 Chapter overview' }, slug: 'ch00' },
            { label: '0.1 程序、工具与计算机', translations: { en: '0.1 Programs, tools, and computers' }, slug: 'ch00/01-what-is-program' },
            { label: '0.2 终端、路径与文件', translations: { en: '0.2 Terminal, paths, and files' }, slug: 'ch00/02-terminal-and-files' },
            { label: '0.3 第一次运行 Simp', translations: { en: '0.3 Run Simp for the first time' }, slug: 'ch00/03-first-simp' },
            { label: '0.4 变量、文字、数字与选择', translations: { en: '0.4 Variables, text, numbers, and choices' }, slug: 'ch00/04-values-and-choices' },
            { label: '0.5 重复、函数与错误', translations: { en: '0.5 Loops, functions, and errors' }, slug: 'ch00/05-loops-functions-errors' },
            { label: '0.6 小项目：成绩记录器', translations: { en: '0.6 Mini project: score recorder' }, slug: 'ch00/06-beginner-project' },
            { label: '0.7 常见问题与自测清单', translations: { en: '0.7 FAQ and self-check' }, slug: 'ch00/07-faq-and-self-check' },
          ],
        },
        {
          label: '第 1 章 · 全景与工具链', translations: { en: 'Chapter 1 · Overview and toolchain' },
          items: [
            { label: '1.0 本章导读', translations: { en: '1.0 Chapter overview' }, slug: 'ch01' },
            { label: '1.1 Simp 的设计与编译流水线', translations: { en: '1.1 Simp design and compilation pipeline' }, slug: 'ch01/01-architecture' },
            { label: '1.2 CLI、构建产物与项目结构', translations: { en: '1.2 CLI, build output, and project layout' }, slug: 'ch01/02-cli-and-project' },
            { label: '1.3 LSP、诊断与学习路径', translations: { en: '1.3 LSP, diagnostics, and learning paths' }, slug: 'ch01/03-lsp-and-diagnostics' },
            { label: '1.4 术语、渊源与概念对照', translations: { en: '1.4 Terminology, lineage, and concepts' }, slug: 'ch01/04-terminology-lineage' },
          ],
        },
        {
          label: '第 2 章 · 基础语法', translations: { en: 'Chapter 2 · Basic syntax' },
          items: [
            { label: '2.0 本章导读', translations: { en: '2.0 Chapter overview' }, slug: 'ch02' },
            { label: '2.1 值、变量与运算符', translations: { en: '2.1 Values, variables, and operators' }, slug: 'ch02/01-values-and-operators' },
            { label: '2.2 字符串、数字与 range', translations: { en: '2.2 Strings, numbers, and range' }, slug: 'ch02/02-strings-numbers-range' },
            { label: '2.3 分支、循环与循环表达式', translations: { en: '2.3 Branches, loops, and loop expressions' }, slug: 'ch02/03-control-flow' },
          ],
        },
        {
          label: '第 3 章 · 集合与标准库', translations: { en: 'Chapter 3 · Collections and stdlib' },
          items: [
            { label: '3.0 本章导读', translations: { en: '3.0 Chapter overview' }, slug: 'ch03' },
            { label: '3.1 List、Map、Tuple 与 Atom', translations: { en: '3.1 List, Map, Tuple, and Atom' }, slug: 'ch03/01-lists-maps-tuples' },
            { label: '3.2 切片与不齐长嵌套列表', translations: { en: '3.2 Slicing and ragged nested lists' }, slug: 'ch03/02-slicing-and-ragged' },
            { label: '3.3 Option、Result 与标准库', translations: { en: '3.3 Option, Result, and stdlib' }, slug: 'ch03/03-option-result-stdlib' },
          ],
        },
        {
          label: '第 4 章 · 类型模型', translations: { en: 'Chapter 4 · Type model' },
          items: [
            { label: '4.0 本章导读', translations: { en: '4.0 Chapter overview' }, slug: 'ch04' },
            { label: '4.1 值的分类与运行时表示', translations: { en: '4.1 Value taxonomy and runtime representation' }, slug: 'ch04/01-value-taxonomy' },
            { label: '4.2 可选类型标注与运行时检查', translations: { en: '4.2 Optional type annotations and runtime checks' }, slug: 'ch04/02-type-annotations' },
            { label: '4.3 泛型、类型别名与记录类型', translations: { en: '4.3 Generics, typedef aliases, and record types' }, slug: 'ch04/03-generics-typedef' },
            { label: '4.4 类型、模式匹配与契约的分层', translations: { en: '4.4 Types, pattern matching, and contracts' }, slug: 'ch04/04-type-patterns-contracts' },
          ],
        },
        {
          label: '第 5 章 · 内存模型', translations: { en: 'Chapter 5 · Memory model' },
          items: [
            { label: '5.0 本章导读', translations: { en: '5.0 Chapter overview' }, slug: 'ch05' },
            { label: '5.1 变量、值与引用', translations: { en: '5.1 Variables, values, and references' }, slug: 'ch05/01-values-vs-references' },
            { label: '5.2 作用域、闭包与生命周期', translations: { en: '5.2 Scope, closures, and lifetime' }, slug: 'ch05/02-scope-closures-lifecycle' },
            { label: '5.3 Actor 隔离与消息复制', translations: { en: '5.3 Actor isolation and message copying' }, slug: 'ch05/03-actor-isolation-copy' },
            { label: '5.4 共享句柄、分布式边界与内存规则', translations: { en: '5.4 Shared handles, distributed boundaries, and memory rules' }, slug: 'ch05/04-shared-handles-boundaries' },
          ],
        },
        {
          label: '第 6 章 · 函数与模式匹配', translations: { en: 'Chapter 6 · Functions and pattern matching' },
          items: [
            { label: '6.0 本章导读', translations: { en: '6.0 Chapter overview' }, slug: 'ch06' },
            { label: '6.1 函数、默认参数与闭包', translations: { en: '6.1 Functions, default arguments, and closures' }, slug: 'ch06/01-functions' },
            { label: '6.2 多子句与模式匹配', translations: { en: '6.2 Multi-clause functions and pattern matching' }, slug: 'ch06/02-patterns' },
            { label: '6.3 装饰器与运算符重载', translations: { en: '6.3 Decorators and operator overloading' }, slug: 'ch06/03-decorators' },
          ],
        },
        {
          label: '第 7 章 · 模块、项目与包管理', translations: { en: 'Chapter 7 · Modules, projects, and packages' },
          items: [
            { label: '7.0 本章导读', translations: { en: '7.0 Chapter overview' }, slug: 'ch07' },
            { label: '7.1 模块与 use', translations: { en: '7.1 Modules and use' }, slug: 'ch07/01-modules' },
            { label: '7.2 项目清单、锁文件与工作区', translations: { en: '7.2 Project manifest, lockfile, and workspace' }, slug: 'ch07/02-projects' },
            { label: '7.3 packages、vendor 与缓存', translations: { en: '7.3 packages, vendor, and caches' }, slug: 'ch07/03-packages-vendor-cache' },
          ],
        },
        {
          label: '第 8 章 · 类型、契约与形式化验证', translations: { en: 'Chapter 8 · Contracts and formal verification' },
          items: [
            { label: '8.0 本章导读', translations: { en: '8.0 Chapter overview' }, slug: 'ch08' },
            { label: '8.1 类型标注与泛型', translations: { en: '8.1 Type annotations and generics' }, slug: 'ch08/01-types-generics' },
            { label: '8.2 Contract 与能力安全', translations: { en: '8.2 Contract and capability security' }, slug: 'ch08/02-contracts-capabilities' },
            { label: '8.3 Veri 形式化检验', translations: { en: '8.3 Veri formal checking' }, slug: 'ch08/03-veri' },
          ],
        },
        {
          label: '第 9 章 · 宏与元编程', translations: { en: 'Chapter 9 · Macros and metaprogramming' },
          items: [
            { label: '9.0 本章导读', translations: { en: '9.0 Chapter overview' }, slug: 'ch09' },
            { label: '9.1 卫生 AST 宏', translations: { en: '9.1 Hygienic AST macros' }, slug: 'ch09/01-hygienic-macros' },
            { label: '9.2 Lua 互操作与 C FFI', translations: { en: '9.2 Lua interop and C FFI' }, slug: 'ch09/02-lua-interop-c' },
          ],
        },
        {
          label: '第 10 章 · Actor 与代数效应', translations: { en: 'Chapter 10 · Actors and algebraic effects' },
          items: [
            { label: '10.0 本章导读', translations: { en: '10.0 Chapter overview' }, slug: 'ch10' },
            { label: '10.1 Actor 模型', translations: { en: '10.1 The Actor model' }, slug: 'ch10/01-actors' },
            { label: '10.2 代数效应与 Fail', translations: { en: '10.2 Algebraic effects and Fail' }, slug: 'ch10/02-effects' },
          ],
        },
        {
          label: '第 11 章 · 多 Agent、分布式 VM 与热更新', translations: { en: 'Chapter 11 · Multi-agent, distributed VM, and live updates' },
          items: [
            { label: '11.0 本章导读', translations: { en: '11.0 Chapter overview' }, slug: 'ch11' },
            { label: '11.1 AgentArea 与代码 CRDT', translations: { en: '11.1 AgentArea and code CRDTs' }, slug: 'ch11/01-agent-area-crdt' },
            { label: '11.2 Semantic 与分布式 VM', translations: { en: '11.2 Semantic and the distributed VM' }, slug: 'ch11/02-semantic-vm' },
            { label: '11.3 State 迁移与 Live 热更新', translations: { en: '11.3 State migration and Live hot updates' }, slug: 'ch11/03-live-update' },
          ],
        },
        {
          label: '第 12 章 · 综合实战与继续深入', translations: { en: 'Chapter 12 · Practice and going further' },
          items: [
            { label: '12.0 本章导读', translations: { en: '12.0 Chapter overview' }, slug: 'ch12' },
            { label: '12.1 测试、检查与调试', translations: { en: '12.1 Testing, checking, and debugging' }, slug: 'ch12/01-testing-debugging' },
            { label: '12.2 自举编译器与源码地图', translations: { en: '12.2 Self-hosting compiler and source map' }, slug: 'ch12/02-self-hosting' },
            { label: '12.3 下一步怎么学', translations: { en: '12.3 Next steps' }, slug: 'ch12/03-next-steps' },
          ],
        },
      ],
    }),
  ],
});
