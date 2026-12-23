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
        cases = json.loads(Path(__file__).with_name("inference_cases.json").read_text())
        for version, case in enumerate(cases, 6):
            send("textDocument/didChange", dict(textDocument=dict(doc, version=version),
                 contentChanges=[dict(text=case["source"])]))
            diagnostics(doc["uri"])
            entries = query("completion", len(case["source"].splitlines()), 0)
            actual = {item["label"]: item.get("detail") for item in entries}
            for symbol in query("documentSymbol"):
                name = symbol["name"]
                if name in case["types"] and name not in actual:
                    start = symbol["location"]["range"]["start"]
                    hover = query("hover", start["line"], start["character"])
                    assert name + ": " + case["types"][name] in hover["contents"]["value"], hover
                    actual[name] = case["types"][name]
            errors = {k: (actual.get(k), v) for k, v in case["types"].items()
                      if v and actual.get(k) != v}
            assert not errors, errors
        def replace(text):
            global version
            version += 1
            send("textDocument/didChange", dict(textDocument=dict(doc, version=version),
                 contentChanges=[dict(text=text)]))
            return diagnostics(doc["uri"])

        replace('// line\n/* block */\n(* doc *)\nmod M:\n    $secret := None\n'
                "    fun f'name(x: Int): Str =\n"
                '        y := true\n        d := 3.5\n        return "😀{x + 1}"\n')
        legend = caps["semanticTokensProvider"]["legend"]["tokenTypes"]
        data = iter(query("semanticTokens/full")["data"])
        tokens = {}
        row = col = 0
        for dr, dc, length, kind, mods in zip(data, data, data, data, data):
            assert dr >= 0 and dc >= 0
            row += dr
            col = dc if dr else col + dc
            tokens[row, col] = (legend[kind], length, mods)
        assert tokens[0, 0][:2] == ("commentDelimiter", 2)
        assert tokens[1, 2][:2] == ("commentBlock", 7)
        assert tokens[2, 2][:2] == ("commentDoc", 5)
        assert tokens[4, 4] == ("variable", 7, 3)
        assert tokens[5, 9][:2] == ("typeParameter", 5)
        assert tokens[5, 15][0] == "parameter"
        assert tokens[7, 13][0] == "decimal"
        assert tokens[8, 16][:2] == ("string", 2)
        assert tokens[8, 18][0] == "formatStringBrace"
        assert query("definition", 8, 19)["range"]["start"] == dict(line=5, character=15)
        assert len(query("rename", 8, 19, newName="number")["changes"][doc["uri"]]) == 2
        replace('print(Lua.math.sqrt(4), C.abs(-2))\nLua.string.\n')
        assert "sqrt(x: Number)" in query("hover", 0, 16)["contents"]["value"]
        assert "abs(x: Int)" in query("hover", 0, 27)["contents"]["value"]
        assert "upper" in {x["label"] for x in query("completion", 1, 11)}
        replace('values := [1,2].filter(|x|{x > 0})\n')
        assert "Keep the elements" in query("hover", 0, 17)["contents"]["value"]
        assert len(query("signatureHelp", 0, 23)["signatures"][0]["parameters"]) == 2
        assert send("simp/checkFile", {"uri": lib.as_uri()}, True) == []
        replace("use Tools\nresult := Tools.twice(4)\n")
        assert "result: Int" in query("hover", 1, 0)["contents"]["value"]
        lib.write_text('fun twice(x)=\n    return "changed"\n')
        send("workspace/didChangeWatchedFiles", {"changes":[{"uri":lib.as_uri(),"type":2}]})
        assert not diagnostics(doc["uri"])
        assert "result: Str" in query("hover", 1, 0)["contents"]["value"]
        lib.write_text("mod Group:\n    fun one()=\n        return 1\n"
                       "    fun two()=\n        return 2\n")
        send("workspace/didChangeWatchedFiles", {"changes":[{"uri":lib.as_uri(),"type":2}]})
        diagnostics(doc["uri"])
        replace("use Tools.{Group.{one, }}\n")
        labels = {item["label"] for item in query("completion", 0, 23)}
        assert "two" in labels and "one" not in labels, labels
        replace("x := 1\nf := |x|{x + 1}\nprint(x)\n")
        assert query("definition", 1, 9)["range"]["start"] == dict(line=1, character=6)
        assert query("definition", 2, 6)["range"]["start"] == dict(line=0, character=0)
        replace("fun f(x)=\n    if true:\n        x := 1\n        print(x)\n    return x\n")
        assert query("definition", 3, 14)["range"]["start"]["line"] == 2
        assert query("definition", 4, 11)["range"]["start"]["line"] == 0
        assert caps["codeActionProvider"]["codeActionKinds"] == ["quickfix"]
        text = 'total := 3\nprint("😀", toatl)\nmissing_value = 4\n'
        errors = replace(text)
        assert len(errors) == 2, errors
        assert errors[0]["range"] == {"start":dict(line=1,character=12),
                                      "end":dict(line=1,character=17)}
        for error, expected in zip(errors, ["total", ":="]):
            actions = query("codeAction", range=error["range"], context={"diagnostics":[error]})
            assert len(actions) == 1, actions
            change = actions[0]["edit"]["documentChanges"][0]
            assert change["textDocument"] == dict(doc, version=version)
            assert change["edits"][0]["newText"] == expected
            assert not query("codeAction", range=error["range"],
                             context={"only":["refactor"], "diagnostics":[error]})
        send("textDocument/didChange", dict(textDocument=dict(doc, version=version-1),
             contentChanges=[dict(text="")]))
        assert query("documentSymbol")[0]["name"] == "total"
        code = root / "typo.simp"
        code.write_text(text)
        cli = subprocess.run(["luajit", sys.argv[1], "check", "--json", str(code)],
                             capture_output=True, text=True, timeout=10)
        assert cli.returncode == 1 and json.loads(cli.stdout)[0]["diagnostics"] == errors, cli
        cli = subprocess.run(["luajit", sys.argv[1], "check", str(code)],
                             capture_output=True, text=True, timeout=10)
        assert '^~~~~ [undefined-variable]' in cli.stdout, cli
        errors = replace("fun Bad_Name(x)=\n    return x\nbad:List'a = []\n")
        positions = {e["code"]: (e["range"]["start"]["character"],
                                 e["range"]["end"]["character"]) for e in errors}
        assert positions["name-case"] == (4,12), positions
        assert positions["undeclared-type-parameter"] == (8,10), positions
        errors = replace("use Tools.Group.onne\n")
        member = next(e for e in errors if e["code"] == "unknown-member")
        assert member["range"]["start"]["character"] == 16, member
        assert query("codeAction", range=member["range"],
                     context={"diagnostics":[member]})[0]["title"] == "Replace onne with one"
        errors = replace("foo := 1\nfood := 2\nprint(fooo)\n")
        assert "did you mean" not in errors[0]["message"]
        assert not query("codeAction", range=errors[0]["range"], context={"diagnostics":errors})
        errors = replace('print("你好😀", prnit)\r\n')
        assert errors[0]["range"] == {"start":dict(line=0,character=14),
                                      "end":dict(line=0,character=19)}
        assert 'did you mean "print"' in errors[0]["message"]
        invalid = 'module = "oops"\ntarget = "bad"\n'
        (root / "simp.toml").write_text(invalid)
        issues = send("simp/checkManifest", {"text":invalid}, True)
        assert [d["range"]["start"]["line"] for d in issues] == [0,1], issues
        assert replace("print(missing_value)\n")[0]["code"] == "undefined-variable"
        assert replace('print("ok")\n') == []
        assert send("shutdown", None, True) is None
        send("exit", None)
        assert server.wait(timeout=5) == 0

    proj = root / "tetris"
    (proj / "src").mkdir(parents=True)
    (proj / "test").mkdir()
    (proj / "simp.toml").write_text('module = "github.com/example/tetris"\ntarget = "luajit"\n')
    tetris = proj / "src" / "Tetris.simp"
    tetris.write_text("fun board_width()=\n    return 10\n")
    test_file = proj / "test" / "TetrisTest.simp"
    test_source = "use Tetris\n\nprint(Tetris.board_width())\n"
    test_file.write_text(test_source)
    doc = {"uri": test_file.as_uri()}
    with subprocess.Popen(["luajit", sys.argv[1], "serve", "--stdio"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as server:
        send("initialize", {"rootUri": proj.as_uri()}, True)
        send("initialized", {})
        send("textDocument/didOpen", dict(textDocument=dict(doc, text=test_source, version=1)))
        assert diagnostics(doc["uri"]) == []
        assert query("definition", 2, 16)["uri"] == tetris.as_uri()
        assert send("simp/checkFile", {"uri": test_file.as_uri()}, True) in (None, [])
        cli = subprocess.run(["luajit", sys.argv[1], "check", str(test_file)],
                             capture_output=True, text=True, timeout=10)
        assert cli.returncode == 0, cli
        assert send("shutdown", None, True) is None
        send("exit", None)
        assert server.wait(timeout=5) == 0
print("Simp LSP stdio checks OK")
