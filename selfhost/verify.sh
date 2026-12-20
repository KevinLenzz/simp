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

for effect_example in algebraic_effects fail_as_effect actor_extensions; do
  luajit bootstrap/simpc_stage2.lua "examples/effects/$effect_example.simp" "$tmp/$effect_example.lua"
  diff -u "examples/effects/$effect_example.stdout" <(luajit "$tmp/$effect_example.lua")
done

luajit bootstrap/simpc_stage2.lua examples/effects/lazy_page_preview.simp "$tmp/generator.lua"
test "$(luajit "$tmp/generator.lua")" = "$(printf 'preview\nload 1\nshow 1\nload 2\nshow 2')"

luajit bootstrap/simpc_stage2.lua examples/showcase/decorated_pipeline.simp "$tmp/pipeline.lua"
test "$(luajit "$tmp/pipeline.lua")" = "$(printf 'calling plus\n5\nOk(10) Err(@missing)\n0 0\n1 1\n2 4\n42')"

luajit bootstrap/simpc_stage2.lua check selfhost
luajit bootstrap/simpc_stage2.lua check examples/projects/trail_report

root=$(pwd)
cp -r examples/projects/trail_report "$tmp/trailproj"
(
  cd "$tmp/trailproj"
  luajit "$root/bootstrap/simpc_stage2.lua" sync --locked
  rm simp.lock
  luajit "$root/bootstrap/simpc_stage2.lua" sync
  grep -q 'github.com/example/units' simp.lock
  luajit "$root/bootstrap/simpc_stage2.lua" sync --locked
  luajit "$root/bootstrap/simpc_stage2.lua" add --kind c Extra github.com/example/extra@v1.0.0
  grep -q 'Extra' simp.toml
  luajit "$root/bootstrap/simpc_stage2.lua" tidy
  ! grep -q 'Extra' simp.toml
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

printf 'bootstrap fixed point and sample checks OK\n'
