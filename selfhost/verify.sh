#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

GOPROXY=off go build -o simp ./cmd/simp
./simp -o bootstrap/simpc_stage1.lua selfhost/simpc.simp
luajit bootstrap/simpc_stage1.lua selfhost/simpc.simp bootstrap/simpc_stage2.lua
luajit bootstrap/simpc_stage2.lua selfhost/simpc.simp bootstrap/simpc_stage3.lua
cmp bootstrap/simpc_stage2.lua bootstrap/simpc_stage3.lua

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

luajit bootstrap/simpc_stage2.lua bootstrap/hello.simp "$tmp/hello.lua"
test "$(luajit "$tmp/hello.lua")" = "3"

luajit bootstrap/simpc_stage2.lua bootstrap/patterns.simp "$tmp/patterns.lua"
test "$(luajit "$tmp/patterns.lua")" = "zero one none some:5 err pair:5 negative other"

luajit bootstrap/simpc_stage2.lua bootstrap/closures.simp "$tmp/closures.lua"
test "$(luajit "$tmp/closures.lua")" = "$(printf '10\n5\n13')"

printf 'bootstrap fixed point and sample checks OK\n'
