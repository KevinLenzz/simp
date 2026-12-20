#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

GOPROXY=off go build -o simp ./cmd/simp
./simp -o bootstrap/simpc_stage1.lua selfhost/simpc.simp
luajit bootstrap/simpc_stage1.lua selfhost/simpc.simp bootstrap/simpc_stage2.lua
luajit bootstrap/simpc_stage2.lua selfhost/simpc.simp bootstrap/simpc_stage3.lua
cmp bootstrap/simpc_stage2.lua bootstrap/simpc_stage3.lua
luajit bootstrap/simpc_stage2.lua bootstrap/hello.simp bootstrap/hello.lua
out=$(luajit bootstrap/hello.lua)
test "$out" = "3"
printf 'bootstrap fixed point OK\n'
