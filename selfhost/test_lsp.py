"""Exercise the compiled Simp language server over real stdio frames."""
import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory


def send(method, params, request=False):
    message = dict(jsonrpc="2.0", method=method, params=params)
    if request:
        message["id"] = method
    body = json.dumps(message).encode()
    server.stdin.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
    server.stdin.flush()
    if request:
        response = receive()
        assert response["id"] == method, response
        return response["result"]


def receive():
    header = server.stdout.readline()
    assert header.startswith(b"Content-Length: "), header
    assert server.stdout.readline() == b"\r\n"
    return json.loads(server.stdout.read(int(header.split()[1])))


def diagnostics(uri):
    msg = receive()
    assert msg["method"] == "textDocument/publishDiagnostics", msg
    assert msg["params"]["uri"] == uri
    return msg["params"]["diagnostics"]


def query(method, line=1, column=16, **extra):
    return send("textDocument/" + method, dict(textDocument=doc,
                position=dict(line=line, character=column), **extra), True)


with TemporaryDirectory(prefix="simp lsp ") as tmp:
    root = Path(tmp)
    lib = root / "Tools.simp"
    lib.write_text("fun twice(x)=\n    return x + x\n")
    doc = {"uri": (root / "main.simp").as_uri()}
    source = 'use Tools.twice\nprint("😀", twice(bad))\n'
    with subprocess.Popen(["luajit", sys.argv[1], "serve", "--stdio"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as server:
        caps = send("initialize", {"rootUri": root.as_uri()}, True)["capabilities"]
        assert caps["textDocumentSync"]["change"] == 2
        send("initialized", {})
        send("textDocument/didOpen", dict(textDocument=dict(doc, text=source, version=1)))
        ds = diagnostics(doc["uri"])
        assert len(ds) == 1 and ds[0]["range"]["start"]["character"] == 18, ds
        send("textDocument/didChange", dict(textDocument=dict(doc, version=2),
             contentChanges=[dict(range={"start": dict(line=1, character=18),
                                         "end": dict(line=1, character=21)}, text="3")]))
        assert diagnostics(doc["uri"]) == []
        for method in ("definition", "declaration"):
            assert query(method)["uri"] == lib.as_uri()
        assert "twice(x)" in query("hover")["contents"]["value"]
        assert query("signatureHelp", column=18)["signatures"]
        assert query("semanticTokens/full")["data"]
        assert query("prepareRename")["start"]["character"] == 12
        assert len(query("rename", newName="double")["changes"]) == 2
        assert len(query("references", context={"includeDeclaration": True})) == 3
        assert len(query("documentHighlight")) == 2
        assert "twice" in [x["label"] for x in query("completion", 0, 10)]
        assert send("workspace/symbol", {"query": "twice"}, True)
        send("textDocument/didOpen", dict(textDocument=dict(uri=lib.as_uri(),
             text="fun other()=\n    return 0\n", version=1)))
        assert diagnostics(doc["uri"])[0]["code"] == "unknown-member"
        assert diagnostics(lib.as_uri()) == []
        send("textDocument/didClose", dict(textDocument=dict(uri=lib.as_uri())))
        assert diagnostics(lib.as_uri()) == []
        assert diagnostics(doc["uri"]) == []
        # Full-document replacement is also legal with incremental sync.
        macro = Path(__file__).resolve().parents[1] / "examples/macros/reflection_hook.simp"
        send("textDocument/didChange", dict(textDocument=dict(doc, version=3),
             contentChanges=[dict(text=macro.read_text())]))
        assert diagnostics(doc["uri"]) == []
        assert any(item["name"] == "alpha" for item in query("documentSymbol"))
        send("textDocument/didChange", dict(textDocument=dict(doc, version=4),
             contentChanges=[dict(text="use Missing.foo\nprint(foo())\n")]))
        assert "unknown-module" in [d["code"] for d in diagnostics(doc["uri"])]
        send("textDocument/didChange", dict(textDocument=dict(doc, version=5),
             contentChanges=[dict(text="")]))
        assert diagnostics(doc["uri"]) == []
        assert send("shutdown", None, True) is None
        send("exit", None)
        assert server.wait(timeout=5) == 0
print("Simp LSP stdio checks OK")
