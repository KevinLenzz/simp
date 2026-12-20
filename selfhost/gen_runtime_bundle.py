#!/usr/bin/env python3
"""Regenerate the embedded bootstrap runtime in selfhost/simpc.simp."""
from pathlib import Path

root = Path(__file__).resolve().parent
runtime = (root / "runtime.lua").read_text()
compiler = root / "simpc.simp"
text = compiler.read_text()
start = "// BEGIN RUNTIME BUNDLE"
end = "// END RUNTIME BUNDLE"
a = text.index(start)
b = text.index(end, a) + len(end)

chunks = runtime.split("`")
if len(chunks) == 1:
    expr = "`" + chunks[0] + "`"
else:
    parts = ["`" + c + "`" for c in chunks]
    expr = " + Lua.string.char(96) + ".join(parts)
block = start + "\nruntime_bundle := " + expr + "\n" + end
compiler.write_text(text[:a] + block + text[b:])
