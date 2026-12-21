#!/usr/bin/env bash
# 测试俄罗斯方块规则，并在临时副本中按上游方式构建 raylib-lua 后冒烟运行。
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
src="$here/vendor/raylib-lua"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT

# 1. 纯 Simp 规则测试（不加载 raylib 宿主）。
mkdir -p "$build/logic/src"
cp "$here/src/Tetris.simp" "$build/logic/src/Tetris.simp"
cp "$here/test/TetrisTest.simp" "$build/logic/src/main.simp"
printf 'module = "github.com/example/tetris_logic"\ntarget = "luajit"\n' > "$build/logic/simp.toml"
"$repo/simp" build --bundle -o "$build/tetris_logic.lua" "$build/logic"
luajit "$build/tetris_logic.lua" | grep -qx 'TETRIS_LOGIC_OK'

# 2. 在系统临时目录构建上游 raylua_s，不修改 vendor 源树或项目 target。
hostdir="$build/raylib-lua-host"
mkdir -p "$hostdir"
(cd "$src" && tar --exclude=.git --exclude=.gitmodules --exclude='*.o' --exclude='*.a' -cf - .) \
  | tar -C "$hostdir" -xf -
if command -v brew >/dev/null 2>&1; then
  prefix=$(brew --prefix 2>/dev/null || true)
  if [[ -n "$prefix" ]]; then
    export CPATH="$prefix/include${CPATH:+:$CPATH}"
    export LIBRARY_PATH="$prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
  fi
fi
if ! make -C "$hostdir" -j2 raylua_s > "$build/make.log" 2>&1; then
  cat "$build/make.log" >&2
  exit 1
fi

# 3. 同步/锁定 Simp 包、编译项目，并用隐藏窗口冒烟跑完 150 帧。
cd "$here"
if [[ -f simp.lock ]]; then
  "$repo/simp" sync --locked
else
  "$repo/simp" sync
fi
"$repo/simp" build --bundle -o "$build/tetris_app.lua" .
"$repo/simp" check .
TETRIS_SMOKE=1 timeout 20 "$hostdir/raylua_s" "$build/tetris_app.lua" > "$build/smoke.log" 2>&1
grep -q '^TETRIS_SMOKE_OK frames=150 ' "$build/smoke.log"
echo "tetris Simp project checks OK"
