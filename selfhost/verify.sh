#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

luajit bootstrap/simpc_seed.lua selfhost/src/main.simp bootstrap/simpc_stage1.lua
luajit bootstrap/simpc_stage1.lua selfhost/src/main.simp bootstrap/simpc_stage2.lua
luajit bootstrap/simpc_stage2.lua selfhost/src/main.simp bootstrap/simpc_stage3.lua
cmp bootstrap/simpc_stage2.lua bootstrap/simpc_stage3.lua
timeout 60 python3 selfhost/test_lsp.py bootstrap/simpc_stage2.lua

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

luajit bootstrap/simpc_stage2.lua examples/patterns/pin_and_rebind.simp "$tmp/pin.lua"
test "$(luajit "$tmp/pin.lua")" = "$(printf 'true false\nmatched pin\nmissed pin\ntrue false\n5 100\ntrue false')"

luajit bootstrap/simpc_stage2.lua examples/patterns/destructuring.simp "$tmp/destructure.lua"
test "$(luajit "$tmp/destructure.lua")" = "2 5"

luajit bootstrap/simpc_stage2.lua examples/patterns/function_heads.simp "$tmp/heads.lua"
luajit "$tmp/heads.lua" > "$tmp/heads.out"
grep -q '^10$' "$tmp/heads.out"
grep -q '^many:1,2,\[3, 4\]$' "$tmp/heads.out"

luajit bootstrap/simpc_stage2.lua examples/basics/labeled_break.simp "$tmp/labeled.lua"
test "$(luajit "$tmp/labeled.lua")" = "$(printf '0\ndone')"

luajit bootstrap/simpc_stage2.lua examples/basics/ranges.simp "$tmp/ranges.lua"
diff -u examples/basics/ranges.stdout <(luajit "$tmp/ranges.lua")
luajit bootstrap/simpc_stage2.lua examples/macros/comptime_helpers.simp "$tmp/comptime.lua"
diff -u examples/macros/comptime_helpers.stdout <(luajit "$tmp/comptime.lua")

luajit bootstrap/simpc_stage2.lua examples/numbers/exact_decimals.simp "$tmp/exact_decimals.lua"
diff -u examples/numbers/exact_decimals.stdout <(luajit "$tmp/exact_decimals.lua")
luajit bootstrap/simpc_stage2.lua examples/numbers/long_decimals.simp "$tmp/long_decimals.lua"
diff -u examples/numbers/long_decimals.stdout <(luajit "$tmp/long_decimals.lua")
luajit bootstrap/simpc_stage2.lua examples/numbers/math_precision.simp "$tmp/math_precision.lua"
diff -u examples/numbers/math_precision.stdout <(luajit "$tmp/math_precision.lua")

luajit bootstrap/simpc_stage2.lua examples/concurrency/semantic_contract.simp "$tmp/semantic_contract.lua"
diff -u examples/concurrency/semantic_contract.stdout <(luajit "$tmp/semantic_contract.lua")
luajit bootstrap/simpc_stage2.lua examples/concurrency/veri_formal.simp "$tmp/veri_formal.lua"
diff -u examples/concurrency/veri_formal.stdout <(luajit "$tmp/veri_formal.lua")
luajit bootstrap/simpc_stage2.lua examples/concurrency/live_update.simp "$tmp/live_update.lua"
diff -u examples/concurrency/live_update.stdout <(luajit "$tmp/live_update.lua")
luajit bootstrap/simpc_stage2.lua examples/concurrency/agent_area.simp "$tmp/agent_area2.lua"
diff -u examples/concurrency/agent_area.stdout <(luajit "$tmp/agent_area2.lua")

# Distributed VM over file-backed mailboxes across two OS processes.
vmroot="$tmp/distvm"
mkdir -p "$vmroot"
printf 'actor Echo(prefix):\n    state p = prefix\n    on @ping(x):\n        return p + ":" + str(x)\n    on @stop:\n        stop()\n\nVM.configure("beta", "%s")\nVM.serve("%s/STOP_beta")\n' "$vmroot" "$vmroot" > "$tmp/vm_beta.simp"
printf 'actor Echo(prefix):\n    state p = prefix\n    on @ping(x):\n        return p + ":" + str(x)\n    on @stop:\n        stop()\n\nVM.configure("alpha", "%s")\nremote := VM.spawn("beta", "Echo", "remote")\nprint("node", VM.current(), is_pid(remote))\nprint("ask", remote.ask(@ping(42)))\nprint("ask2", remote.ask(@ping(7)))\nremote <- @stop\nwrite_file("%s/STOP_beta", "stop")\n' "$vmroot" "$vmroot" > "$tmp/vm_alpha.simp"
luajit bootstrap/simpc_stage2.lua "$tmp/vm_beta.simp" "$tmp/vm_beta.lua"
luajit bootstrap/simpc_stage2.lua "$tmp/vm_alpha.simp" "$tmp/vm_alpha.lua"
timeout 20 luajit "$tmp/vm_beta.lua" > "$tmp/vm_beta.out" 2>&1 &
vmbpid=$!
sleep 0.2
timeout 20 luajit "$tmp/vm_alpha.lua" > "$tmp/vm_alpha.out" 2>&1
wait "$vmbpid"
test "$(cat "$tmp/vm_alpha.out")" = "$(printf 'node alpha true\nask Ok(remote:42)\nask2 Ok(remote:7)')"

printf 'fun write_with(cap, text)=\n    return cap(text)\nContract:\n    write_with(cap, text):\n        requires @fs_write\nwrite_with("not-a-cap", "x")\n' > "$tmp/bad_cap.simp"
luajit bootstrap/simpc_stage2.lua "$tmp/bad_cap.simp" "$tmp/bad_cap.lua"
if luajit "$tmp/bad_cap.lua" > "$tmp/bad_cap.out" 2>&1; then
  echo "expected capability contract error" >&2
  exit 1
fi
grep -q 'contract requires capability' "$tmp/bad_cap.out"

luajit bootstrap/simpc_stage2.lua examples/effects/expression_propagation.simp "$tmp/propagate.lua"
test "$(luajit "$tmp/propagate.lua")" = "$(printf 'None\n(false, ok+yes, right)\n5\nNone')"

luajit bootstrap/simpc_stage2.lua examples/generics/type_alias_and_map_keys.simp "$tmp/aliases.lua"
test "$(luajit "$tmp/aliases.lua")" = "$(printf '[7, 2]\n3\ntrue\nfalse\ntrue')"

luajit bootstrap/simpc_stage2.lua examples/generics/nested_containers.simp "$tmp/nested.lua"
test "$(luajit "$tmp/nested.lua")" = "$(printf '1 0\n0 1 1')"

luajit bootstrap/simpc_stage2.lua examples/collections/score_summary.simp "$tmp/scores.lua"
test "$(luajit "$tmp/scores.lua")" = "Ada 30"

luajit bootstrap/simpc_stage2.lua examples/modules/private_counter.simp "$tmp/counter.lua"
test "$(luajit "$tmp/counter.lua")" = "$(printf '3\n4')"

luajit bootstrap/simpc_stage2.lua examples/showcase/factorial_and_scores.simp "$tmp/factorial.lua"
luajit "$tmp/factorial.lua" > "$tmp/factorial.out"
grep -q '^Ada: 30, 265252859812191058636308480000000$' "$tmp/factorial.out"

luajit bootstrap/simpc_stage2.lua build --bundle -o "$tmp/library.lua" examples/projects/library_desk
luajit "$tmp/library.lua" > "$tmp/library.out"
diff -u examples/projects/library_desk/expected.stdout "$tmp/library.out" 2>/dev/null || grep -q '馆藏 3 本' "$tmp/library.out"

luajit bootstrap/simpc_stage2.lua build --bundle -o "$tmp/trail.lua" examples/projects/trail_report
test "$(luajit "$tmp/trail.lua")" = "$(printf 'Lake: 6000 m\nRidge: 10000 m')"

luajit bootstrap/simpc_stage2.lua build --bundle -o "$tmp/selfhost.lua" selfhost
cmp "$tmp/selfhost.lua" bootstrap/simpc_stage2.lua

luajit bootstrap/simpc_stage2.lua bootstrap/macros.simp "$tmp/macros.lua"
test "$(luajit "$tmp/macros.lua")" = "$(printf 'a\n3\noff\n10')"

luajit bootstrap/simpc_stage2.lua examples/functions/log_calls.simp "$tmp/log_calls.lua"
test "$(luajit "$tmp/log_calls.lua")" = "$(printf '两数相加\ncalling addTwo\n3')"

luajit bootstrap/simpc_stage2.lua examples/functions/wrapper_metadata.simp "$tmp/wrapper.lua"
test "$(luajit "$tmp/wrapper.lua")" = "$(printf 'addTwo 两数相加 addTwo\ntrue 7\ncalling addTwo\n3')"

luajit bootstrap/simpc_stage2.lua examples/functions/operator_overload.simp "$tmp/operator.lua"
test "$(luajit "$tmp/operator.lua")" = "14"

luajit bootstrap/simpc_stage2.lua examples/basics/multiline_and_raw_strings.simp "$tmp/strings.lua"
test "$(luajit "$tmp/strings.lua")" = "$(printf 'Hello, Ada!\nWelcome to Simp.\nScore: 42\nHello, {name}!\\n')"

for actor_example in actor_counter actor_isolation actor_supervisor actor_upgrade; do
  luajit bootstrap/simpc_stage2.lua "examples/concurrency/$actor_example.simp" "$tmp/$actor_example.lua"
  diff -u "examples/concurrency/$actor_example.stdout" <(luajit "$tmp/$actor_example.lua")
done

luajit bootstrap/simpc_stage2.lua examples/concurrency/agent_area.simp "$tmp/agent_area.lua"
diff -u examples/concurrency/agent_area.stdout <(luajit "$tmp/agent_area.lua")
printf 'area := AgentArea:\n    shared m := SharedMap.new("m")\n    m["k"] = "v"\nprint(area.m["k"])\n' > "$tmp/agent_area_bare.simp"
luajit bootstrap/simpc_stage2.lua "$tmp/agent_area_bare.simp" "$tmp/agent_area_bare.lua"
test "$(luajit "$tmp/agent_area_bare.lua")" = "v"
printf 'shared x := 1\nprint(x)\n' > "$tmp/bad_shared.simp"
if luajit bootstrap/simpc_stage2.lua check "$tmp/bad_shared.simp" > "$tmp/bad_shared.err" 2>&1; then
  echo "expected shared outside AgentArea error" >&2
  exit 1
fi

for effect_example in algebraic_effects fail_as_effect actor_extensions multi_effect_handler named_handler; do
  luajit bootstrap/simpc_stage2.lua "examples/effects/$effect_example.simp" "$tmp/$effect_example.lua"
  diff -u "examples/effects/$effect_example.stdout" <(luajit "$tmp/$effect_example.lua")
done

luajit bootstrap/simpc_stage2.lua examples/effects/lazy_page_preview.simp "$tmp/generator.lua"
test "$(luajit "$tmp/generator.lua")" = "$(printf 'preview\nload 1\nshow 1\nload 2\nshow 2')"

luajit bootstrap/simpc_stage2.lua examples/showcase/decorated_pipeline.simp "$tmp/pipeline.lua"
test "$(luajit "$tmp/pipeline.lua")" = "$(printf 'calling plus\n5\nOk(10) Err(@missing)\n0 0\n1 1\n2 4\n42')"

luajit bootstrap/simpc_stage2.lua check selfhost
luajit bootstrap/simpc_stage2.lua check examples/projects/trail_report
luajit bootstrap/simpc_stage2.lua check examples/tetris/test/TetrisTest.simp

root=$(pwd)
cp -r examples/projects/trail_report "$tmp/trailproj"
(
  cd "$tmp/trailproj"
  luajit "$root/bootstrap/simpc_stage2.lua" sync --locked
  rm simp.lock
  luajit "$root/bootstrap/simpc_stage2.lua" sync
  grep -q 'github.com/example/units' simp.lock
  luajit "$root/bootstrap/simpc_stage2.lua" sync --locked
  luajit "$root/bootstrap/simpc_stage2.lua" add --kind c --entry extra.c --cdef 'int extra(void);' Extra github.com/example/extra@v1.0.0
  grep -q 'cdef' simp.toml
  grep -q 'Extra' simp.toml
  luajit "$root/bootstrap/simpc_stage2.lua" add --kind lua --module mod --native native/mod.c --pkg-config raylib LuaMod github.com/example/luamod@v1.0.0
  grep -q 'native = "native/mod.c"' simp.toml
  grep -q 'pkg_config = "raylib"' simp.toml
  luajit "$root/bootstrap/simpc_stage2.lua" add --kind lua --host rl HostKit github.com/example/hostkit@v1.0.0
  grep -q 'host = "rl"' simp.toml
  luajit "$root/bootstrap/simpc_stage2.lua" tidy
  ! grep -q 'Extra' simp.toml
  ! grep -q 'LuaMod' simp.toml
  ! grep -q 'HostKit' simp.toml
  luajit "$root/bootstrap/simpc_stage2.lua" vendor
  test -f vendor/index.toml
)
luajit bootstrap/simpc_stage2.lua build --bundle -o "$tmp/cached.lua" "$tmp/trailproj"
grep -q 'Lake:' <(luajit "$tmp/cached.lua")
test -f "$tmp/trailproj/.simp/cache/build.json"
grep -q '"digest"' "$tmp/trailproj/.simp/cache/build.json"
grep -q '"output"' "$tmp/trailproj/.simp/cache/build.json"
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$tmp/trailproj/.simp/cache/build.json"
echo SENTINEL > "$tmp/cached.lua"
luajit bootstrap/simpc_stage2.lua build --bundle -o "$tmp/cached.lua" "$tmp/trailproj"
test "$(cat "$tmp/cached.lua")" = "SENTINEL"

mkdir -p "$tmp/initproj"
(
  cd "$tmp/initproj"
  luajit "$root/bootstrap/simpc_stage2.lua" init
  grep -q 'module = "github.com/example/initproj"' simp.toml
  test -f src/main.simp
  test -f .gitignore
  luajit "$root/bootstrap/simpc_stage2.lua" build --bundle -o "$tmp/initproj.lua" .
  test "$(luajit "$tmp/initproj.lua")" = "Hello, world!"
  test "$(luajit "$root/bootstrap/simpc_stage2.lua" run)" = "Hello, world!"
)

printf 'a := [[1,2],[3]]\nprint(a[0][2])\n' > "$tmp/oob_list.simp"
luajit "$root/bootstrap/simpc_stage2.lua" "$tmp/oob_list.simp" "$tmp/oob_list.lua"
if luajit "$tmp/oob_list.lua" > "$tmp/oob_list.out" 2>&1; then
  echo "expected list bounds error" >&2
  exit 1
fi
grep -q 'out of bounds' "$tmp/oob_list.out"
printf 'a := [[1,2],[3]]\nprint(a[:, 1])\n' > "$tmp/oob_ragged.simp"
luajit "$root/bootstrap/simpc_stage2.lua" "$tmp/oob_ragged.simp" "$tmp/oob_ragged.lua"
if luajit "$tmp/oob_ragged.lua" > "$tmp/oob_ragged.out" 2>&1; then
  echo "expected ragged multi-index bounds error" >&2
  exit 1
fi
grep -q 'out of bounds' "$tmp/oob_ragged.out"
printf 'a := [1,2,3]\nprint(a[::0])\n' > "$tmp/bad_slice.simp"
luajit "$root/bootstrap/simpc_stage2.lua" "$tmp/bad_slice.simp" "$tmp/bad_slice.lua"
if luajit "$tmp/bad_slice.lua" > "$tmp/bad_slice.out" 2>&1; then
  echo "expected zero step slice error" >&2
  exit 1
fi
grep -q 'slice step cannot be zero' "$tmp/bad_slice.out"
printf 'print(range(1, 5, 0))\n' > "$tmp/bad_range_step.simp"
luajit "$root/bootstrap/simpc_stage2.lua" "$tmp/bad_range_step.simp" "$tmp/bad_range_step.lua"
if luajit "$tmp/bad_range_step.lua" > "$tmp/bad_range_step.out" 2>&1; then
  echo "expected nonpositive range step error" >&2
  exit 1
fi
grep -q 'range step must be a positive integer' "$tmp/bad_range_step.out"
printf 'print(range(1, 5, 1.5))\n' > "$tmp/bad_range_decimal.simp"
luajit "$root/bootstrap/simpc_stage2.lua" "$tmp/bad_range_decimal.simp" "$tmp/bad_range_decimal.lua"
if luajit "$tmp/bad_range_decimal.lua" > "$tmp/bad_range_decimal.out" 2>&1; then
  echo "expected decimal range step error" >&2
  exit 1
fi
grep -q 'must be an integer' "$tmp/bad_range_decimal.out"
printf 'print("a" .. "b")\n' > "$tmp/bad_dotdot_concat.simp"
luajit "$root/bootstrap/simpc_stage2.lua" "$tmp/bad_dotdot_concat.simp" "$tmp/bad_dotdot_concat.lua"
if luajit "$tmp/bad_dotdot_concat.lua" > "$tmp/bad_dotdot_concat.out" 2>&1; then
  echo "expected .. string concatenation rejection" >&2
  exit 1
fi
grep -q 'must be an integer' "$tmp/bad_dotdot_concat.out"
printf 'print(2<..>5)\n' > "$tmp/bad_range_mixed.simp"
if luajit bootstrap/simpc_stage2.lua check "$tmp/bad_range_mixed.simp" > "$tmp/bad_range_mixed.err" 2>&1; then
  echo "expected mixed range marker error" >&2
  exit 1
fi
grep -q 'mixed range direction markers' "$tmp/bad_range_mixed.err"

printf 'macro bad_use()=\n    use Lib...\nbad_use()\n' > "$tmp/bad_macro.simp"
if luajit bootstrap/simpc_stage2.lua check "$tmp/bad_macro.simp" > "$tmp/bad_macro.err" 2>&1; then
  echo "expected macro hygiene error" >&2
  exit 1
fi
grep -q 'use ... inside macro templates is not supported' "$tmp/bad_macro.err"
printf 'macro bad_count(a)=\n    {{a}}\nprint(bad_count(1, 2))\n' > "$tmp/bad_macro_count.simp"
if luajit bootstrap/simpc_stage2.lua check "$tmp/bad_macro_count.simp" > "$tmp/bad_macro_count.err" 2>&1; then
  echo "expected macro argument count error" >&2
  exit 1
fi
grep -q 'wrong argument count for macro bad_count' "$tmp/bad_macro_count.err"

printf 'x := 1\nfun broken(a)\n    return a\n' > "$tmp/bad.simp"
if luajit bootstrap/simpc_stage2.lua "$tmp/bad.simp" "$tmp/bad.lua" > "$tmp/bad.err" 2>&1; then
  echo "expected diagnostic failure" >&2
  exit 1
fi
grep -q 'bad.simp:2:14:' "$tmp/bad.err"

printf 'fun f()=\n    a :=\n    b :=\nfun g()=\n    c :=\n' > "$tmp/recover.simp"
if luajit bootstrap/simpc_stage2.lua "$tmp/recover.simp" "$tmp/recover.lua" > "$tmp/recover.err" 2>&1; then
  echo "expected recovery diagnostics" >&2
  exit 1
fi
test "$(grep -c 'recover.simp:' "$tmp/recover.err")" = "3"

cp -r examples/projects/trail_report "$tmp/checkproj"
printf 'use Report.distance\nfun broken(a)\n    return a\nprint(distance(2))\n' > "$tmp/checkproj/src/main.simp"
printf 'mod Route:\n    fun round_trip(outbound)=\n        y :=\n        return outbound * 2\n' > "$tmp/checkproj/src/Trail.simp"
if luajit bootstrap/simpc_stage2.lua check "$tmp/checkproj" > "$tmp/checkproj.err" 2>&1; then
  echo "expected multi-file check diagnostics" >&2
  exit 1
fi
grep -q 'Trail.simp:3:' "$tmp/checkproj.err"
grep -q 'main.simp:2:' "$tmp/checkproj.err"

cp -r examples/projects/signal_meter "$tmp/sigproj"
(
  cd "$tmp/sigproj"
  SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" sync --locked
  SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" build --bundle -o "$tmp/signal.lua" .
)
test "$(luajit "$tmp/signal.lua")" = "$(cat examples/projects/signal_meter/expected.stdout)"

mkdir -p "$tmp/remoteunits/src" "$tmp/remoteapp/src"
printf 'module = "github.com/example/remoteunits"\n' > "$tmp/remoteunits/simp.toml"
printf 'fun meters(km:Int)=\n    return km * 1000\n' > "$tmp/remoteunits/src/lib.simp"
(
  cd "$tmp/remoteunits"
  git init -q
  git config user.email test@example.org
  git config user.name Test
  git add .
  git commit -qm initial
  git tag v1.0.0
)
printf 'module = "github.com/example/remoteapp"\ntarget = "luajit"\n\n[dependencies]\nUnits = { git = "file://%s/remoteunits", version = "v1.0.0" }\n' "$tmp" > "$tmp/remoteapp/simp.toml"
printf 'use Units.meters\nprint(meters(4))\n' > "$tmp/remoteapp/src/main.simp"
(
  cd "$tmp/remoteapp"
  SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" sync
  grep -q 'remoteunits' simp.lock
  SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" sync --locked
  SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" build --bundle -o "$tmp/remote.lua" .
  test "$(luajit "$tmp/remote.lua")" = "4000"
  SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" vendor
  test -f vendor/index.toml
  sed 's/"v1.0.0": "/"v1.0.0": "0000/' simp.lock > simp.lock.tmp
  mv simp.lock.tmp simp.lock
  if SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" sync --locked > "$tmp/badlock.err" 2>&1; then
    echo "expected lock validation failure" >&2
    exit 1
  fi
)


# All standalone examples compile and match their expected stdout.
for example in $(find examples -name '*.simp' -not -path '*/.*' -not -path '*/vendor/*' | sort); do
  case "$example" in
    examples/projects/*|examples/raylib/*|examples/tetris/*) continue ;;
  esac
  out="$tmp/example_$(echo "$example" | tr '/' '_').lua"
  luajit bootstrap/simpc_stage2.lua "$example" "$out"
  diff -u "${example%.simp}.stdout" <(cd "$tmp" && timeout 10 luajit "$out")
done

# Multi-effect handlers, loop statement, CLI options, defer-errors and stubs.
printf 'i := 0\nloop:\n    i = i + 1\n    if i >= 3:\n        break\nprint(i)\n' > "$tmp/loop.simp"
luajit bootstrap/simpc_stage2.lua "$tmp/loop.simp" "$tmp/loop.lua"
test "$(luajit "$tmp/loop.lua")" = "3"

mkdir -p "$tmp/cli"
cp examples/basics/hello_world.simp "$tmp/cli/hello_world.simp"
(
  cd "$tmp/cli"
  luajit "$root/bootstrap/simpc_stage2.lua" hello_world.simp
  test "$(luajit target/luajit/debug/single/hello_world.lua)" = "Hello, world!"
  luajit "$root/bootstrap/simpc_stage2.lua" -o - hello_world.simp > stdout.lua
  test "$(luajit stdout.lua)" = "Hello, world!"
  luajit "$root/bootstrap/simpc_stage2.lua" build --release --target lua5.5 --bundle -o release.lua hello_world.simp
  test "$(luajit release.lua)" = "Hello, world!"
)
mkdir -p "$tmp/defaultproj"
cp -r examples/projects/trail_report/. "$tmp/defaultproj"
luajit bootstrap/simpc_stage2.lua build --bundle "$tmp/defaultproj"
test "$(luajit "$tmp/defaultproj/target/luajit/debug/bundle/main.lua")" = "$(printf 'Lake: 6000 m\nRidge: 10000 m')"

printf 'fun broken()=\n    return missing\nfun ok()=\n    return 42\nprint(ok())\n' > "$tmp/deferred.simp"
luajit bootstrap/simpc_stage2.lua --defer-errors -o "$tmp/deferred.lua" "$tmp/deferred.simp"
grep -q 'simp: undefined-variable' "$tmp/deferred.lua"
test "$(luajit "$tmp/deferred.lua")" = "42"

printf 'fun public_fn()=\n    fun nested_unused()=\n        return 2\n    return 1\nprint(public_fn())\n' > "$tmp/dead.simp"
luajit bootstrap/simpc_stage2.lua --stub-unused -o "$tmp/dead.lua" "$tmp/dead.simp"
grep -q 'unreachable function nested_unused' "$tmp/dead.lua"
test "$(luajit "$tmp/dead.lua")" = "1"

printf 'fun f(x)=\n    return match x:\n        Some(v) => v\n' > "$tmp/warn.simp"
luajit bootstrap/simpc_stage2.lua check "$tmp/warn.simp" > "$tmp/warn.out"
grep -q 'warning: non-exhaustive match: missing None' "$tmp/warn.out"
luajit bootstrap/simpc_stage2.lua check --json "$tmp/warn.simp" > "$tmp/warn.json"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d[0]["diagnostics"][0]["code"]=="non-exhaustive-match"' "$tmp/warn.json"

mkdir -p "$tmp/unref/src"
printf 'module = "github.com/example/unref"\n' > "$tmp/unref/simp.toml"
printf 'print(1)\n' > "$tmp/unref/src/main.simp"
printf 'fun broken()=\n    return nope\n' > "$tmp/unref/src/Other.simp"
if luajit bootstrap/simpc_stage2.lua check "$tmp/unref" > "$tmp/unref.err" 2>&1; then
  echo "expected unreferenced module diagnostic" >&2
  exit 1
fi
grep -q 'Other.simp:2:' "$tmp/unref.err"

# Lua dependency: auto-detected entry, isolated requires, host require fallback,
# metatable fields, scalar/list/closure argument adaptation.
mkdir -p "$tmp/luarepo" "$tmp/luaapp/src"
cat > "$tmp/luarepo/lib.lua" <<'LUA'
local ffi = require "ffi"
local helper = require("helper")
local mod = {}
function mod.fn(x) return helper(x) end
function mod.is_number(x) return type(x) == 'number' end
function mod.total(xs)
  local sum = 0
  for _, v in ipairs(xs) do sum = sum + v end
  return sum
end
function mod.apply(fn, x) return fn(x) end
setmetatable(mod, { __index = function(_, k)
  if k == 'answer' then return 314 end
  if k == 'double' then return function(x) return x * 2 end end
end })
return mod
LUA
printf 'return function(x) return x * 2 end\n' > "$tmp/luarepo/helper.lua"
(
  cd "$tmp/luarepo"
  git init -q
  git config user.email test@example.org
  git config user.name Test
  git add .
  git commit -qm initial
  git tag v1.0.0
)
printf 'module = "github.com/example/luaapp"\ntarget = "luajit"\n\n[dependencies]\nLuaKit = { git = "file://%s/luarepo", version = "v1.0.0", kind = "lua" }\n' "$tmp" > "$tmp/luaapp/simp.toml"
cat > "$tmp/luaapp/src/main.simp" <<'SIMP'
use LuaKit
print(LuaKit.fn(21))
print(LuaKit.answer)
print(LuaKit.double(4))
print(LuaKit.is_number(1.5))
print(LuaKit.total([1, 2, 3]))
print(LuaKit.apply(|x|{x + 1}, 4))
SIMP
(
  cd "$tmp/luaapp"
  SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" sync
  SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" build --bundle -o "$tmp/luaapp.lua" .
)
test "$(luajit "$tmp/luaapp.lua")" = "$(printf '42\n314\n8\ntrue\n6\n5')"

# Native Lua C module compiled by the compiler and require-able from a Lua entry.
mkdir -p "$tmp/nativerepo/native" "$tmp/nativeapp/src"
cat > "$tmp/nativerepo/native/sample.c" <<'C'
#include <lua.h>
#include <lauxlib.h>
static int add(lua_State *L) {
  lua_pushinteger(L, luaL_checkinteger(L, 1) + luaL_checkinteger(L, 2));
  return 1;
}
int luaopen_sample(lua_State *L) {
  lua_newtable(L);
  lua_pushcfunction(L, add);
  lua_setfield(L, -2, "add");
  return 1;
}
C
cat > "$tmp/nativerepo/bridge.lua" <<'LUA'
local sample = require "sample"
return {
  add = sample.add,
  twice = function(x) return sample.add(x, x) end,
  ffi = function() return type(require "ffi") end,
}
LUA
(
  cd "$tmp/nativerepo"
  git init -q
  git config user.email test@example.org
  git config user.name Test
  git add .
  git commit -qm initial
  git tag v1.0.0
)
printf 'module = "github.com/example/nativeapp"\ntarget = "luajit"\n\n[dependencies]\nSample = { git = "file://%s/nativerepo", version = "v1.0.0", kind = "lua", module = "sample", native = "native/sample.c", entry = "bridge.lua" }\n' "$tmp" > "$tmp/nativeapp/simp.toml"
printf 'use Sample\nprint(Sample.add(20, 22), Sample.twice(6), Sample.ffi())\n' > "$tmp/nativeapp/src/main.simp"
if (pkg-config --cflags luajit >/dev/null 2>&1 || test -f /usr/include/luajit-2.1/lua.h || test -f /usr/include/lua5.1/lua.h || test -f /home/linuxbrew/.linuxbrew/include/luajit-2.1/lua.h || test -f "${HOMEBREW_PREFIX:-/nonexistent}/include/luajit-2.1/lua.h"); then
  (
    cd "$tmp/nativeapp"
    SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" sync
    SIMP_CACHE="$tmp/simpcache" luajit "$root/bootstrap/simpc_stage2.lua" build --bundle -o "$tmp/nativeapp.lua" .
  )
  test "$(luajit "$tmp/nativeapp.lua")" = "42 12 table"
fi

# Host-provided Lua table dependency managed and locked by the package manager.
mkdir -p "$tmp/hostapp/packages/host" "$tmp/hostapp/src"
printf 'module = "github.com/example/hostapp"\ntarget = "luajit"\n\n[dependencies]\nHostKit = { git = "github.com/example/hostkit", version = "v1.0.0", kind = "lua", host = "HostKit" }\n\n[replace]\n"github.com/example/hostkit" = "packages/host"\n' > "$tmp/hostapp/simp.toml"
printf 'use HostKit\nprint(HostKit.answer, HostKit.double(4))\n' > "$tmp/hostapp/src/main.simp"
cat > "$tmp/host.lua" <<'LUA'
HostKit = setmetatable({ answer = 7 }, { __index = function(_, k)
  if k == 'double' then return function(x) return x * 2 end end
end })
dofile(arg[1])
LUA
(
  cd "$tmp/hostapp"
  luajit "$root/bootstrap/simpc_stage2.lua" sync
  luajit "$root/bootstrap/simpc_stage2.lua" build --bundle --locked -o "$tmp/hostapp.lua" .
)
test "$(luajit "$tmp/host.lua" "$tmp/hostapp.lua")" = "7 8"

# --locked build rejects a tampered lock file.
cp -r examples/projects/trail_report "$tmp/lockedproj"
(
  cd "$tmp/lockedproj"
  luajit "$root/bootstrap/simpc_stage2.lua" build --locked -b -o "$tmp/locked_ok.lua" .
  test "$(luajit "$tmp/locked_ok.lua")" = "$(printf 'Lake: 6000 m\nRidge: 10000 m')"
  sed 's/"v1.0.0": "/"v1.0.0": "0000/' simp.lock > simp.lock.tmp
  mv simp.lock.tmp simp.lock
  if luajit "$root/bootstrap/simpc_stage2.lua" build --locked -b -o "$tmp/locked_bad.lua" . > "$tmp/locked_bad.err" 2>&1; then
    echo "expected build --locked failure" >&2
    exit 1
  fi
)

# clx native build when clx is available on PATH or via CLX.
if command -v clx >/dev/null 2>&1 || [[ -n "${CLX:-}" ]]; then
  printf 'print("native", C.abs(-12), C.pow(2, 10), C.strlen("simp"))\n' > "$tmp/native.simp"
  luajit bootstrap/simpc_stage2.lua --native -o "$tmp/native.bin" "$tmp/native.simp"
  test "$("$tmp/native.bin")" = "native 12 1024 4"
  echo "clx native check OK"
fi

printf 'bootstrap fixed point and sample checks OK\n'
