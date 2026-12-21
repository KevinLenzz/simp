#!/usr/bin/env bash
# Run the bundled extension against the repository's own simpc binary in a disposable profile.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ ! -x "$PWD/simpc" ]]; then
  "$PWD/selfhost/build_native.sh"
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp -r examples/projects/library_desk "$tmp/project"
mkdir -p "$tmp/project/nested/src" "$tmp/project/invalid/src"
printf 'module = "github.com/example/nested"\n' > "$tmp/project/nested/simp.toml"
printf 'print(missing_value)\n' > "$tmp/project/nested/src/broken.simp"
printf 'module = "oops"\ntarget = "bad"\n' > "$tmp/project/invalid/simp.toml"
printf 'print(absent_name)\n' > "$tmp/project/invalid/src/main.simp"
export PATH="$PWD:$PATH"
export SIMP_TEST_MANIFEST=1 SIMP_TEST_CLOSED=1 SIMP_TEST_RESULT="$tmp/result"
code --wait --disable-extensions --disable-workspace-trust --disable-updates --skip-welcome \
  --user-data-dir="$tmp/profile" --extensions-dir="$tmp/extensions" \
  --extensionDevelopmentPath="$PWD/vscode-extension" \
  --extensionTestsPath="$PWD/vscode-extension/test/host.cjs" "$tmp/project"
# Some versions of the code launcher exit successfully even after test failures.
if ! test -s "$tmp/result"; then
  grep -h -A6 '\[error\]' "$tmp"/profile/logs/*/window*/renderer.log >&2 || true
  exit 1
fi
cat "$tmp/result"
