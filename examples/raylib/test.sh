#!/usr/bin/env bash
# Build upstream raylib-lua in a disposable copy, then run the Simp project on
# its native host with the vendored package managed by Simp.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
src="$here/vendor/raylib-lua"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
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

cd "$here"
if [[ -f simp.lock ]]; then
  "$repo/simp" sync --locked
else
  "$repo/simp" sync
fi
"$repo/simp" build --bundle -o "$build/raylib_app.lua" .
"$repo/simp" check .
timeout 20 "$hostdir/raylua_s" "$build/raylib_app.lua" \
  > "$build/raylib_app.log" 2>&1
grep -E '^(ready|size|clamp|text|gray|length|closed) ' "$build/raylib_app.log" > "$build/result.txt"
diff -u "$here/expected.stdout" "$build/result.txt"
echo "raylib-lua Simp project checks OK"
