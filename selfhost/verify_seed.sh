#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

expected=$(cat selfhost/bootstrap_seed.sha256)
actual=$(sha256sum bootstrap/simpc_seed.lua | awk '{print $1}')
if [[ "$actual" != "$expected" ]]; then
  echo "bootstrap seed hash mismatch: expected $expected, got $actual" >&2
  exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

luajit bootstrap/simpc_seed.lua selfhost/src/main.simp "$tmp/seed1.lua"
cmp bootstrap/simpc_seed.lua "$tmp/seed1.lua"
luajit "$tmp/seed1.lua" selfhost/src/main.simp "$tmp/seed2.lua"
cmp "$tmp/seed1.lua" "$tmp/seed2.lua"

luajit "$tmp/seed1.lua" bootstrap/hello.simp "$tmp/hello.lua"
test "$(luajit "$tmp/hello.lua")" = "3"

luajit "$tmp/seed1.lua" bootstrap/macros.simp "$tmp/macros.lua"
test "$(luajit "$tmp/macros.lua")" = "$(printf 'a\n3\noff\n10')"

luajit "$tmp/seed1.lua" examples/concurrency/actor_counter.simp "$tmp/actor.lua"
diff -u examples/concurrency/actor_counter.stdout <(luajit "$tmp/actor.lua")

luajit "$tmp/seed1.lua" examples/effects/fail_as_effect.simp "$tmp/fail_effect.lua"
diff -u examples/effects/fail_as_effect.stdout <(luajit "$tmp/fail_effect.lua")

printf 'bootstrap seed checks OK (level %s)\n' "$(cat selfhost/bootstrap-version.txt)"
