#!/usr/bin/env python3
"""Regenerate the embedded bootstrap runtime in selfhost/src/Runtime.simp."""
from pathlib import Path

root = Path(__file__).resolve().parent
runtime = (root / "runtime.lua").read_text()
chunks = runtime.split("`")
if len(chunks) == 1:
    expr = "`" + chunks[0] + "`"
else:
    parts = ["`" + c + "`" for c in chunks]
    expr = " + Lua.string.char(96) + ".join(parts)

target = root / "src" / "Runtime.simp"
target.write_text(
    "// Embedded Lua runtime and Prelude for the bootstrap Simp compiler.\n\n"
    "fun runtime_bundle()=\n"
    "    return " + expr + "\n"
)
