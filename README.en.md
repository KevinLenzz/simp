[简体中文](README.md) | **English**

# Simp

Simp is a procedural, dynamically typed programming language with indentation-based syntax. Its compiler is fully self-hosted: the compiler source lives in [`selfhost/`](selfhost/) and is written in Simp, while the runtime and standard library live in [`selfhost/runtime.lua`](selfhost/runtime.lua) and are implemented in pure Lua. Simp programs compile to a single Lua file with the runtime embedded; no Go toolchain is required.

The [`./simp`](simp) wrapper in the repository root runs the frozen self-hosting seed [`bootstrap/simpc_seed.lua`](bootstrap/simpc_seed.lua) through LuaJIT. The compiler can also be built as a standalone native binary `./simpc` with [clx](https://github.com/samyeyo/clx), embedding the target runtime so it can run outside the repository.

## Tutorials

- [Chinese Tutorial (online)](https://kevinlenzz.github.io/simp/)
- [English Tutorial (online)](https://kevinlenzz.github.io/simp/en/)
- [Tutorial source](tutorial/)

The tutorial is strictly split by audience: Chapter 0 is for complete beginners and assumes no prior coding or terminal experience; Chapter 1 onward is for readers with general programming and toolchain knowledge, covering the type model, memory model, functions and pattern matching, modules and projects, contracts and Veri, macros, Actors, algebraic effects, multi-agent CRDTs, the distributed VM, and live updates. The top-right controls of the tutorial site switch between Chinese and English, select color themes, and toggle content width.

The tutorial site is built with pnpm and Astro Starlight as a pure static frontend. It includes Pagefind search for both Chinese and English and deploys to GitHub Pages through GitHub Actions.

## Quick start

Running Simp requires [LuaJIT](https://luajit.org/). Native builds additionally require [clx](https://github.com/samyeyo/clx), a C toolchain (`cc`, `ar`), and a C++ toolchain.

```sh
# Compile and run a single file
./simp examples/basics/hello_world.simp

# Generate a Lua file
./simp -o /tmp/hello.lua examples/basics/hello_world.simp
luajit /tmp/hello.lua

# Static checks
./simp check examples/basics/hello_world.simp
./simp check --json examples/projects/trail_report
```

A minimal Simp program:

```simp
fun greet(name)=
    return "Hello, {name}"

print(greet("Simp"))
```

Build the native compiler `./simpc`:

```sh
CLX=/path/to/clx ./selfhost/build_native.sh
./simpc --help
```

## Common commands

Run these commands from the repository root:

| Command | Description |
| ---- | ---- |
| `./simp file.simp` | Compile and run a single file using the frozen seed |
| `./simp -o out.lua file.simp` | Emit Lua only; `-o -` writes to standard output |
| `./simp build --bundle -o app.lua project/` | Build a project as a single Lua file |
| `./simp build --native --release project/` | Build a native executable through clx |
| `./simp check [--json] file-or-project` | Static checks; exits non-zero on errors |
| `./simpc serve --stdio` | Start the Simp language server for the [VS Code extension](vscode-extension/README.md) |
| `./simp init` / `add` / `tidy` / `sync` / `vendor` | Create projects, manage dependencies, lock versions, and export snapshots |
| `./selfhost/verify.sh` | Verify the self-hosting fixed point and run full regressions |
| `./selfhost/verify_seed.sh` | Verify the frozen bootstrap seed |

## Projects and dependencies

- A project entry point is `src/main.simp`; an optional `src/lib.simp` runs before it.
- `simp.toml` declares the module name, target Lua version, dependencies, `[workspace]`, and `[replace]`.
- `simp.lock` records dependency versions and source-tree SHA-256 hashes; `--locked` is intended for CI and reproducible builds.
- `packages/` is for local hand-written packages used during development, `vendor/` stores exported dependency snapshots, and `.simp/cache/build.json` records build cache state.
- Dependencies can be plain Simp source, Lua packages (`kind = "lua"`, with entries, host tables, and native Lua C modules), or C source packages (`kind = "c"`).
- Module imports include `use Module`, `use Module.member`, and `use Module.{a, b}`, along with module-private members. See the tutorial and [package documentation](PACKAGES.md) for details.

## Language features

- **Basics**: `:=` declarations, `=` assignments, indentation scopes, string interpolation, arbitrary-precision decimal `Int`/`Decimal`, `List`/`Map`/`Tuple`/`Atom`, `range`, and Python/NumPy-style slicing.
- **Functions and patterns**: default arguments, `*args`/`**kwargs`, closures, multi-clause functions, destructuring, `when` guards, pin patterns, `match`, decorators, and operator overloading.
- **Type and memory models**: dynamic runtime types, optional runtime type annotations, generics `'T`, `typedef`, union types, open named Map records; value vs reference semantics, aliasing, lexical scoping, closure capture, and GC.
- **Error handling**: Rust-style `Option`/`Result`, `?` propagation, and the built-in `Fail` algebraic effect; standard APIs such as `parse_int` and file functions return explicit results.
- **Standard library**: the pure-Lua Prelude provides strings, collections, Maps, Option/Result, math, file, and path helpers with `value.method(...)` chaining.
- **Actors and algebraic effects**: isolated state, FIFO mailboxes, deep copy at boundaries, `spawn`/`<-`/`ask`, monitoring, and behavior upgrades; `effect`/`handle`, multi-effect handlers, and named handlers.
- **Contracts, verification, and semantic publishing**: `Contract:` pre/postconditions and capability tokens, `Veri:` finite-domain exhaustive `proved` checks or sampling `tested` checks, and content-addressed `Semantic` nodes.
- **Multi-agent and live updates**: `AgentArea:`, `CodeDoc`/`SharedMap` CRDTs, `State` schema migrations, `Live.deploy` shadow traffic, atomic cutover, and auto-rollback; a file-mailbox distributed Actor `VM`.
- **Macros and interoperability**: hygienic AST macros, compile-time evaluation and declaration reflection, `finished` hooks; `Lua.*` bridging, C FFI (`C.*`, `cdef`), and native builds.

## Repository layout

| Path | Contents |
| ---- | ---- |
| [`simp`](simp) / `simpc` | LuaJIT seed wrapper / optional native compiler binary |
| [`selfhost/src/`](selfhost/src/) | Self-hosted compiler source (lexer, parser, checker, codegen, macros, modules, project system, LSP, etc.) |
| [`selfhost/runtime.lua`](selfhost/runtime.lua) | Pure-Lua runtime and Prelude |
| [`bootstrap/`](bootstrap/) | Frozen bootstrap seed and fixed-point scripts |
| [`examples/`](examples/) | Runnable examples, projects, and expected outputs |
| [`tutorial/`](tutorial/) | Chinese/English Astro Starlight tutorial source |
| [`vscode-extension/`](vscode-extension/README.md) | VS Code extension and LSP client |
| [`PACKAGES.md`](PACKAGES.md) | Package management and cross-language build guide |
| [`simp语言语法.txt`](simp语言语法.txt) | Quick reference for language syntax and implementation details |

## Examples and documentation

- [Tutorial (Chinese)](https://kevinlenzz.github.io/simp/) · [Tutorial (English)](https://kevinlenzz.github.io/simp/en/) · [Tutorial source](tutorial/)
- [Examples index and test instructions](examples/README.md)
- [Package management and cross-language builds](PACKAGES.md)
- [VS Code extension](vscode-extension/README.md)
- [Language syntax and implementation notes](simp语言语法.txt)

## Local verification

```sh
# Self-hosting fixed point, examples, projects, LSP, and CLI regressions
./selfhost/verify.sh
./selfhost/verify_seed.sh

# Build the static tutorial site
cd tutorial
pnpm install
pnpm build
```

## Scope and limitations

- Actors and algebraic effects in one process run on a single-threaded cooperative scheduler; multi-core parallelism comes from independent processes in the distributed VM.
- `Veri:` `proved` results apply only to finite complete input domains; `tested` uses boundary samples and deterministic fuzzing and is not a mathematical proof.
- Actor messages are copied by value and reject functions, closures, and threads; explicit handles such as `Pid`, `RemotePid`, `CodeDoc`, `SharedMap`, and `StateCell` are passed by reference. Distributed VM serialization does not support functions, CRDT handles, or cyclic values.
- `simp.lock` detects dependency drift but is not a signature; you still need to trust a dependency source on first fetch. Native C bridging supports a limited set of signatures and does not automatically scan arbitrary system headers.
