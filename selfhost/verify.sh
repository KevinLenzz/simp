#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

GOPROXY=off go build -o simp ./cmd/simp
./simp build --bundle -o bootstrap/simpc_stage1.lua selfhost
luajit bootstrap/simpc_stage1.lua selfhost/src/main.simp bootstrap/simpc_stage2.lua
luajit bootstrap/simpc_stage2.lua selfhost/src/main.simp bootstrap/simpc_stage3.lua
cmp bootstrap/simpc_stage2.lua bootstrap/simpc_stage3.lua

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

luajit bootstrap/simpc_stage2.lua bootstrap/hello.simp "$tmp/hello.lua"
test "$(luajit "$tmp/hello.lua")" = "3"

luajit bootstrap/simpc_stage2.lua bootstrap/patterns.simp "$tmp/patterns.lua"
test "$(luajit "$tmp/patterns.lua")" = "zero one none some:5 err pair:5 negative other"

luajit bootstrap/simpc_stage2.lua bootstrap/closures.simp "$tmp/closures.lua"
test "$(luajit "$tmp/closures.lua")" = "$(printf '10\n5\n13')"

luajit bootstrap/simpc_stage2.lua bootstrap/defaults_lists.simp "$tmp/defaults_lists.lua"
test "$(luajit "$tmp/defaults_lists.lua")" = "6 Hello, Ada Hi, Ada 15 17 17"

luajit bootstrap/simpc_stage2.lua bootstrap/maps.simp "$tmp/maps.lua"
test "$(luajit "$tmp/maps.lua")" = "$(printf 'Ada @admin 2 3 one\nadmin:Ada user:Lin other')"

luajit bootstrap/simpc_stage2.lua bootstrap/modules.simp "$tmp/modules.lua"
test "$(luajit "$tmp/modules.lua")" = "10 12 5"

luajit bootstrap/simpc_stage2.lua bootstrap/expressions.simp "$tmp/expressions.lua"
test "$(luajit "$tmp/expressions.lua")" = "$(printf '6 -1 0\nzero other\n(5, 25) None\n(6, 6)\nzero negative pair:7 value:9\ndiff:3\n0:a\n1:b\n2:c\n0 a\n1 b\n2 c\nescaped {x} raw {x}')"

luajit bootstrap/simpc_stage2.lua examples/collections/library_stdlib.simp "$tmp/stdlib.lua"
luajit "$tmp/stdlib.lua" > "$tmp/stdlib.out"
grep -q '^3 3 3.5 10$' "$tmp/stdlib.out"
grep -q '^6 (3, 2)$' "$tmp/stdlib.out"

printf 'bootstrap fixed point and sample checks OK\n'
