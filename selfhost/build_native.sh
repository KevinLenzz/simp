#!/usr/bin/env bash
# Build the standalone native simpc compiler with clx.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)

clx="${CLX:-clx}"
if ! command -v "$clx" >/dev/null 2>&1; then
  echo "simpc native build: cannot find clx; install clx or set CLX=/path/to/clx" >&2
  exit 1
fi

# --debug builds much faster and uses less memory; --size/--fast take longer.
mode="--debug"
if [[ $# -gt 0 ]]; then
  case "$1" in
    --debug|--size|--fast)
      mode="$1"
      shift
      ;;
  esac
fi
out="${1:-$root/simpc}"

if grep -q ']====]' "$root/selfhost/runtime.lua"; then
  echo "simpc native build: runtime.lua contains the embedding delimiter" >&2
  exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
  printf 'SIMP_EMBEDDED_RUNTIME = [====[\n'
  cat "$root/selfhost/runtime.lua"
  printf '\n]====]\n'
  cat "$root/bootstrap/simpc_seed.lua"
} > "$tmp/simpc_native.lua"

"$clx" "$tmp/simpc_native.lua" -o "$out" "$mode"
if command -v strip >/dev/null 2>&1; then
  strip "$out" 2>/dev/null || true
fi
