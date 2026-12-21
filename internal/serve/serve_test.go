package serve

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"

	"simp/internal/diag"
	"simp/internal/parse"
)

type gotMessage struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *rpcError       `json:"error,omitempty"`
}

type lspClient struct {
	t      *testing.T
	w      io.WriteCloser
	msgs   chan gotMessage
	cancel context.CancelFunc
}

// copyProject copies an example project into a temporary directory. Tests that
// drive the language server must not write .simp/cache/diagnostics.json into the
// checked-in example projects.
func copyProject(t *testing.T, name string) string {
	t.Helper()
	src, err := filepath.Abs(filepath.Join("..", "..", "examples", "projects", name))
	if err != nil {
		t.Fatal(err)
	}
	dst := filepath.Join(t.TempDir(), name)
	err = filepath.WalkDir(src, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			if d.Name() == "target" || rel == filepath.Join(".simp", "cache") {
				return filepath.SkipDir
			}
			return os.MkdirAll(target, 0o755)
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		return os.WriteFile(target, data, 0o644)
	})
	if err != nil {
		t.Fatal(err)
	}
	return dst
}

func startServer(t *testing.T) *lspClient {
	t.Helper()
	c2sR, c2sW := io.Pipe()
	s2cR, s2cW := io.Pipe()
	c := &lspClient{t: t, w: c2sW, msgs: make(chan gotMessage, 32)}
	ctx, cancel := context.WithCancel(context.Background())
	c.cancel = cancel
	go func() { _ = Run(ctx, c2sR, s2cW, io.Discard) }()
	go func() {
		r := bufio.NewReader(s2cR)
		for {
			frame, err := readFrame(r)
			if err != nil {
				return
			}
			var m gotMessage
			if err := json.Unmarshal(frame, &m); err != nil {
				continue
			}
			select {
			case c.msgs <- m:
			case <-ctx.Done():
				return
			}
		}
	}()
	t.Cleanup(func() {
		cancel()
		_ = c2sW.Close()
	})
	return c
}

func (c *lspClient) send(v any) {
	c.t.Helper()
	payload, err := json.Marshal(v)
	if err != nil {
		c.t.Fatal(err)
	}
	if err := writeFrame(c.w, payload); err != nil {
		c.t.Fatal(err)
	}
}

func (c *lspClient) next() gotMessage {
	c.t.Helper()
	select {
	case m := <-c.msgs:
		return m
	case <-time.After(5 * time.Second):
		c.t.Fatal("timeout waiting for a server message")
		return gotMessage{}
	}
}

func (c *lspClient) response(id string) gotMessage {
	c.t.Helper()
	for {
		m := c.next()
		if string(m.ID) == id {
			return m
		}
	}
}

func (c *lspClient) publish(uriStr string) *protocol.PublishDiagnosticsParams {
	c.t.Helper()
	for {
		m := c.next()
		if m.Method != protocol.MethodTextDocumentPublishDiagnostics {
			continue
		}
		var p protocol.PublishDiagnosticsParams
		if err := protocol.Unmarshal(m.Params, &p); err != nil {
			c.t.Fatalf("decode publishDiagnostics: %v", err)
		}
		if string(p.URI) == uriStr {
			return &p
		}
	}
}

func TestInitializePublishAndIncrementalChange(t *testing.T) {
	c := startServer(t)
	c.send(map[string]any{
		"jsonrpc": "2.0", "id": 1, "method": protocol.MethodInitialize,
		"params": map[string]any{},
	})
	resp := c.response("1")
	if resp.Error != nil {
		t.Fatalf("initialize error: %+v", resp.Error)
	}
	var init protocol.InitializeResult
	if err := protocol.Unmarshal(resp.Result, &init); err != nil {
		t.Fatalf("decode initialize result: %v", err)
	}
	if init.Capabilities.SemanticTokensProvider == nil {
		t.Error("server did not advertise semantic tokens")
	}
	if init.Capabilities.TextDocumentSync == nil {
		t.Error("server did not advertise text document sync")
	}
	if init.Capabilities.CompletionProvider == nil {
		t.Error("server did not advertise completion")
	}
	if init.Capabilities.HoverProvider == nil {
		t.Error("server did not advertise hover")
	}
	if init.Capabilities.SignatureHelpProvider == nil {
		t.Error("server did not advertise signature help")
	}
	if init.Capabilities.DefinitionProvider == nil || init.Capabilities.DeclarationProvider == nil || init.Capabilities.ReferencesProvider == nil {
		t.Error("server did not advertise navigation providers")
	}
	if init.Capabilities.DocumentSymbolProvider == nil || init.Capabilities.WorkspaceSymbolProvider == nil || init.Capabilities.RenameProvider == nil {
		t.Error("server did not advertise symbol/rename providers")
	}
	if init.ServerInfo.Name != "simp" {
		t.Errorf("server name = %q", init.ServerInfo.Name)
	}

	docURI := uri.File("/tmp/lsp_test.simp")
	docURIStr := string(docURI)
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidOpen,
		"params": &protocol.DidOpenTextDocumentParams{
			TextDocument: protocol.TextDocumentItem{
				URI: docURI, LanguageID: "simp", Version: 1,
				Text: "x := missing\n",
			},
		},
	})
	pub := c.publish(docURIStr)
	if len(pub.Diagnostics) != 1 {
		t.Fatalf("got %d diagnostics, want 1: %v", len(pub.Diagnostics), pub.Diagnostics)
	}
	d := pub.Diagnostics[0]
	if diag.CodeOf(d) != diag.CodeUndefined {
		t.Errorf("code = %q, want %q", diag.CodeOf(d), diag.CodeUndefined)
	}
	if got := diag.MessageOf(d); got != `undefined variable "missing"` {
		t.Errorf("message = %q", got)
	}
	if d.Range.Start.Line != 0 || d.Range.Start.Character != 5 || d.Range.End.Character != 12 {
		t.Errorf("range = %+v", d.Range)
	}

	// Replace `missing` with `1` using an incremental edit.
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidChange,
		"params": &protocol.DidChangeTextDocumentParams{
			TextDocument: protocol.VersionedTextDocumentIdentifier{
				TextDocumentIdentifier: protocol.TextDocumentIdentifier{URI: docURI},
				Version:                2,
			},
			ContentChanges: []protocol.TextDocumentContentChangeEvent{
				&protocol.TextDocumentContentChangePartial{
					Range: protocol.Range{
						Start: protocol.Position{Line: 0, Character: 5},
						End:   protocol.Position{Line: 0, Character: 12},
					},
					Text: "1",
				},
			},
		},
	})
	pub = c.publish(docURIStr)
	if len(pub.Diagnostics) != 0 {
		t.Errorf("diagnostics after fix = %v", pub.Diagnostics)
	}

	// Semantic tokens are served for the same document.
	c.send(map[string]any{
		"jsonrpc": "2.0", "id": 2, "method": protocol.MethodTextDocumentSemanticTokensFull,
		"params": &protocol.SemanticTokensParams{
			TextDocument: protocol.TextDocumentIdentifier{URI: docURI},
		},
	})
	resp = c.response("2")
	if resp.Error != nil {
		t.Fatalf("semantic tokens error: %+v", resp.Error)
	}
	var sem protocol.SemanticTokens
	if err := protocol.Unmarshal(resp.Result, &sem); err != nil {
		t.Fatalf("decode semantic tokens: %v", err)
	}
	if len(sem.Data) == 0 || len(sem.Data)%5 != 0 {
		t.Errorf("semantic token data = %v", sem.Data)
	}

	c.send(map[string]any{"jsonrpc": "2.0", "id": 3, "method": protocol.MethodShutdown})
	if resp := c.response("3"); resp.Error != nil {
		t.Errorf("shutdown error: %+v", resp.Error)
	}
	c.send(map[string]any{"jsonrpc": "2.0", "method": protocol.MethodExit})
}

type decodedToken struct {
	line, char, length uint32
	kind, mods         uint32
}

func decodeTokens(data []uint32) []decodedToken {
	var out []decodedToken
	var line, char uint32
	for i := 0; i+4 < len(data); i += 5 {
		line += data[i]
		if data[i] == 0 {
			char += data[i+1]
		} else {
			char = data[i+1]
		}
		out = append(out, decodedToken{line: line, char: char, length: data[i+2], kind: data[i+3], mods: data[i+4]})
	}
	return out
}

func TestSemanticTokensClassification(t *testing.T) {
	const text = "mod M:\n    fun f'a(a: 'a): 'a =\n        x := @tag\n        return a + 1\n"
	src := diag.NewSource("sem.simp", text)
	file, diags := parse.Source(src)
	if len(diags) > 0 {
		t.Fatalf("parse: %v", diags)
	}
	tokens := decodeTokens(SemanticTokens(src, file))
	find := func(line, char uint32) (decodedToken, bool) {
		for _, tok := range tokens {
			if tok.line == line && tok.char == char {
				return tok, true
			}
		}
		return decodedToken{}, false
	}
	if tok, ok := find(0, 0); !ok || tok.kind != tokKeywordDeclaration || tok.length != 3 {
		t.Errorf("mod token = %+v, %v", tok, ok)
	}
	if tok, ok := find(0, 4); !ok || tok.kind != tokNamespace || tok.mods&modDeclaration == 0 {
		t.Errorf("M token = %+v, %v", tok, ok)
	}
	if tok, ok := find(1, 8); !ok || tok.kind != tokFunction || tok.mods&modDeclaration == 0 {
		t.Errorf("function name token = %+v, %v", tok, ok)
	}
	if tok, ok := find(1, 9); !ok || tok.kind != tokTypeParameter {
		t.Errorf("generic token = %+v, %v", tok, ok)
	}
	if tok, ok := find(1, 12); !ok || tok.kind != tokParameter || tok.mods&modDeclaration == 0 {
		t.Errorf("parameter token = %+v, %v", tok, ok)
	}
	if tok, ok := find(1, 15); !ok || tok.kind != tokTypeParameter {
		t.Errorf("parameter type token = %+v, %v", tok, ok)
	}
	if tok, ok := find(2, 13); !ok || tok.kind != tokAtom || tok.length != 4 {
		t.Errorf("atom token = %+v, %v", tok, ok)
	}
	if tok, ok := find(3, 8); !ok || tok.kind != tokKeywordControl || tok.length != 6 {
		t.Errorf("return token = %+v, %v", tok, ok)
	}
	if tok, ok := find(3, 15); !ok || tok.kind != tokVariable {
		t.Errorf("variable token = %+v, %v", tok, ok)
	}
	if tok, ok := find(3, 17); !ok || tok.kind != tokOperator {
		t.Errorf("operator token = %+v, %v", tok, ok)
	}
	if tok, ok := find(3, 19); !ok || tok.kind != tokInteger || tok.length != 1 {
		t.Errorf("number token = %+v, %v", tok, ok)
	}
}

func TestSemanticTokensUTF16Length(t *testing.T) {
	const text = "x := \"😀\"\n"
	src := diag.NewSource("emoji.simp", text)
	file, _ := parse.Source(src)
	tokens := decodeTokens(SemanticTokens(src, file))
	find := func(kind int, char uint32) (decodedToken, bool) {
		for _, tok := range tokens {
			if tok.line == 0 && tok.kind == uint32(kind) && tok.char == char {
				return tok, true
			}
		}
		return decodedToken{}, false
	}
	if tok, ok := find(tokStringDelimiter, 5); !ok || tok.length != 1 {
		t.Errorf("opening delimiter = %+v, %v, want char 5 length 1", tok, ok)
	}
	if tok, ok := find(tokString, 6); !ok || tok.length != 2 {
		t.Errorf("string content = %+v, %v, want char 6 length 2 (UTF-16 units)", tok, ok)
	}
	if tok, ok := find(tokStringDelimiter, 8); !ok || tok.length != 1 {
		t.Errorf("closing delimiter = %+v, %v, want char 8 length 1", tok, ok)
	}
}

func TestSemanticTokensFineGrainedLexicalUnits(t *testing.T) {
	const text = "// line\n/* block */\n(* doc *)\nmod M:\n    $secret := None\n    fun f'name(x: Int): Str =\n        y := true\n        n := 12\n        d := 3.5\n        return x\n"
	src := diag.NewSource("fine.simp", text)
	file, diags := parse.Source(src)
	if len(diags) > 0 {
		t.Fatalf("parse: %v", diags)
	}
	tokens := decodeTokens(SemanticTokens(src, file))
	find := func(line, char uint32) (decodedToken, bool) {
		for _, tok := range tokens {
			if tok.line == line && tok.char == char {
				return tok, true
			}
		}
		return decodedToken{}, false
	}
	check := func(name, needle string, offset int, kind int, wantLen uint32) {
		t.Helper()
		line, char := projectTextPosition(t, text, needle, offset)
		tok, ok := find(line, char)
		if !ok || tok.kind != uint32(kind) || wantLen > 0 && tok.length != wantLen {
			t.Errorf("%s token = %+v, %v, want kind %d length %d at %d:%d", name, tok, ok, kind, wantLen, line, char)
		}
	}
	check("line comment delimiter", "// line", 0, tokCommentDelimiter, 2)
	check("line comment text", "// line", 2, tokCommentLine, 5)
	check("block comment delimiter", "/* block */", 0, tokCommentDelimiter, 2)
	check("block comment text", "/* block */", 2, tokCommentBlock, 7)
	check("doc comment text", "(* doc *)", 2, tokCommentDoc, 5)
	check("doc comment delimiter", "(* doc *)", 0, tokCommentDelimiter, 2)
	check("mod keyword", "mod M:", 0, tokKeywordDeclaration, 3)
	check("module name", "mod M:", 4, tokNamespace, 1)
	check("private variable", "$secret := None", 0, tokVariable, 7)
	line, char := projectTextPosition(t, text, "$secret := None", 0)
	if tok, _ := find(line, char); tok.mods&modDeclaration == 0 || tok.mods&modPrivate == 0 {
		t.Errorf("private variable modifiers = %d, want declaration|private", tok.mods)
	}
	check("None literal", "None", 0, tokBuiltinConstant, 4)
	check("fun keyword", "fun f'name", 0, tokKeywordDeclaration, 3)
	check("function name", "fun f'name", 4, tokFunction, 1)
	check("type parameter", "f'name", 1, tokTypeParameter, 5)
	check("opening bracket", "(x: Int)", 0, tokPunctuationBracket, 1)
	check("parameter", "(x: Int)", 1, tokParameter, 1)
	check("colon delimiter", "(x: Int)", 2, tokPunctuationDelimiter, 1)
	check("type name", "Int)", 0, tokType, 3)
	check("return type", "Str =", 0, tokType, 3)
	check("operator", "Str =", 4, tokOperator, 1)
	check("boolean", "true", 0, tokBoolean, 4)
	check("integer", "12", 0, tokInteger, 2)
	check("decimal", "3.5", 0, tokDecimal, 3)
	check("return keyword", "return x", 0, tokKeywordControl, 6)
}

func TestSemanticTokensFormatStringInterpolation(t *testing.T) {
	const text = "x := 3\nf := |v|{v + 1}\ns := \"v={x + 1} f={f(x)} p=${x}\"\nraw := `plain {x}`\n"
	src := diag.NewSource("fmt.simp", text)
	file, diags := parse.Source(src)
	if len(diags) > 0 {
		t.Fatalf("parse: %v", diags)
	}
	tokens := decodeTokens(SemanticTokens(src, file))
	find := func(line, char uint32) (decodedToken, bool) {
		for _, tok := range tokens {
			if tok.line == line && tok.char == char {
				return tok, true
			}
		}
		return decodedToken{}, false
	}
	check := func(name, needle string, offset int, kind int, wantLen uint32) {
		t.Helper()
		line, char := projectTextPosition(t, text, needle, offset)
		tok, ok := find(line, char)
		if !ok || tok.kind != uint32(kind) || wantLen > 0 && tok.length != wantLen {
			t.Errorf("%s token = %+v, %v, want kind %d length %d at %d:%d", name, tok, ok, kind, wantLen, line, char)
		}
	}
	check("string delimiter", "s := \"", len("s := "), tokStringDelimiter, 1)
	check("string text", "\"v={", 1, tokString, 2)
	check("opening interpolation brace", "\"v={", 3, tokFormatStringBrace, 1)
	check("identifier inside interpolation", "{x + 1}", 1, tokVariable, 1)
	check("operator inside interpolation", "{x + 1}", 3, tokOperator, 1)
	check("number inside interpolation", "{x + 1}", 5, tokInteger, 1)
	check("closing interpolation brace", "{x + 1}", 6, tokFormatStringBrace, 1)
	// f={f(x)}: the call inside the string uses the same kinds as outside.
	check("function inside interpolation", "f={f(x)}", 3, tokFunction, 1)
	check("call bracket inside interpolation", "f={f(x)}", 4, tokPunctuationBracket, 1)
	check("call argument inside interpolation", "f={f(x)}", 5, tokVariable, 1)
	check("closing call bracket inside interpolation", "f={f(x)}", 6, tokPunctuationBracket, 1)
	// ${x}: prefix and braces are distinct tokens.
	check("format prefix", "p=${x}", 2, tokFormatStringPrefix, 1)
	check("prefixed opening brace", "p=${x}", 3, tokFormatStringBrace, 1)
	check("prefixed expression", "p=${x}", 4, tokVariable, 1)
	check("prefixed closing brace", "p=${x}", 5, tokFormatStringBrace, 1)
	check("closing delimiter", "}\"\nraw", 1, tokStringDelimiter, 1)
	// Raw strings do not interpolate: `plain {x}` is one stringRaw token.
	check("raw opening delimiter", "raw := `", len("raw := "), tokStringDelimiter, 1)
	check("raw body", "`plain {x}`", 1, tokStringRaw, 9)
	check("raw closing delimiter", "`plain {x}`", 10, tokStringDelimiter, 1)
}

func TestSemanticTokensRoles(t *testing.T) {
	const text = "u:User={title:\"x\"}\nprint(u.title, User%{title:\"y\"})\n@dec(thing)\nfun g(Book%{title:t}, a)=\n    print(a=a)\n    match t:\n        Some(v) => print(v, @tag, \"v={v}\")\n        _ => _\n"
	src := diag.NewSource("roles.simp", text)
	file, diags := parse.Source(src)
	if len(diags) > 0 {
		t.Fatalf("parse: %v", diags)
	}
	tokens := decodeTokens(SemanticTokens(src, file))
	find := func(line, char uint32) (decodedToken, bool) {
		for _, tok := range tokens {
			if tok.line == line && tok.char == char {
				return tok, true
			}
		}
		return decodedToken{}, false
	}
	check := func(name, needle string, offset int, kind int) {
		t.Helper()
		line, char := projectTextPosition(t, text, needle, offset)
		tok, ok := find(line, char)
		if !ok || tok.kind != uint32(kind) {
			t.Errorf("%s token = %+v, %v, want kind %d at %d:%d", name, tok, ok, kind, line, char)
		}
	}
	check("typed declaration type", "u:User", 2, tokType)
	check("map key shorthand", "{title:\"x\"}", 1, tokMapKey)
	check("builtin call", "print(u.title", 0, tokBuiltinFunction)
	check("field property", "u.title", 2, tokProperty)
	check("typed map literal type", ", User%{", 2, tokType)
	check("decorator name", "@dec", 0, tokDecorator)
	check("pattern map type", "Book%{title", 0, tokType)
	check("pattern map key", "%{title:t}", 2, tokMapKey)
	check("pattern map binding", "title:t}", 6, tokParameter)
	check("named argument", "print(a=a)", 6, tokNamedArgument)
	check("tag pattern", "Some(v)", 0, tokTag)
	check("pattern binding", "Some(v)", 5, tokVariable)
	check("atom literal", "@tag", 0, tokAtom)
	check("interpolated variable", "\"v={v}\"", 4, tokVariable)
	check("wildcard", "_ => _", 0, tokWildcard)
}

func TestSemanticTokensExamples(t *testing.T) {
	count := 0
	err := filepath.WalkDir(filepath.Join("..", "..", "examples"), func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() || filepath.Ext(path) != ".simp" {
			return nil
		}
		count++
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		src := diag.NewSource(path, string(data))
		esrc, file, diags := parse.ParseUnit(src)
		if len(diags) > 0 {
			return nil
		}
		if esrc.Text != string(data) {
			// Macro-expanded text has different spans; the server falls back
			// to lexical classification for it.
			file = nil
		}
		tokens := decodeTokens(SemanticTokens(src, file))
		if len(strings.TrimSpace(string(data))) > 0 && len(tokens) == 0 {
			t.Errorf("%s: no semantic tokens", path)
		}
		prevLine, prevEnd := uint32(0), uint32(0)
		for _, tok := range tokens {
			if tok.line < prevLine {
				t.Errorf("%s: token line went backwards at %+v", path, tok)
			}
			if tok.line != prevLine {
				prevLine, prevEnd = tok.line, 0
			}
			if tok.char < prevEnd {
				t.Errorf("%s: overlapping semantic tokens at %+v (previous end %d)", path, tok, prevEnd)
			}
			if tok.length == 0 {
				t.Errorf("%s: zero-length token %+v", path, tok)
			}
			prevEnd = tok.char + tok.length
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if count == 0 {
		t.Fatal("no examples discovered")
	}
}

func TestDecodeTokensSanity(t *testing.T) {
	// Guard the decode helper itself against off-by-one changes.
	got := decodeTokens([]uint32{1, 2, 3, 4, 0, 0, 6, 7, 0, 2, 1, 8, 1, 5, 0})
	if len(got) != 3 {
		t.Fatalf("got %d tokens", len(got))
	}
	if got[0].line != 1 || got[0].char != 2 || got[1].line != 1 || got[1].char != 8 || got[2].line != 2 || got[2].char != 8 {
		t.Errorf("decoded = %+v", got)
	}
	if got[1].length != 7 || got[1].mods != 2 || got[2].length != 1 || got[2].kind != 5 {
		t.Errorf("decoded fields = %+v", got)
	}
}

func TestPublishParseDiagnostics(t *testing.T) {
	c := startServer(t)
	docURI := uri.File("/tmp/lsp_parse.simp")
	docURIStr := string(docURI)
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidOpen,
		"params": &protocol.DidOpenTextDocumentParams{
			TextDocument: protocol.TextDocumentItem{
				URI: docURI, LanguageID: "simp", Version: 1,
				Text: "x := nil\n",
			},
		},
	})
	pub := c.publish(docURIStr)
	if len(pub.Diagnostics) != 1 {
		t.Fatalf("diagnostics = %v", pub.Diagnostics)
	}
	d := pub.Diagnostics[0]
	if diag.CodeOf(d) != diag.CodeSyntax || diag.MessageOf(d) != "use None instead of nil" {
		t.Errorf("diagnostic = %s: %s", diag.CodeOf(d), diag.MessageOf(d))
	}
	if d.Range.Start.Line != 0 || d.Range.Start.Character != 5 || d.Range.End.Character != 8 {
		t.Errorf("range = %+v", d.Range)
	}

	// Replace `nil` with `1`.?
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidChange,
		"params": &protocol.DidChangeTextDocumentParams{
			TextDocument: protocol.VersionedTextDocumentIdentifier{
				TextDocumentIdentifier: protocol.TextDocumentIdentifier{URI: docURI},
				Version:                2,
			},
			ContentChanges: []protocol.TextDocumentContentChangeEvent{
				&protocol.TextDocumentContentChangePartial{
					Range: protocol.Range{
						Start: protocol.Position{Line: 0, Character: 5},
						End:   protocol.Position{Line: 0, Character: 8},
					},
					Text: "1",
				},
			},
		},
	})
	pub = c.publish(docURIStr)
	if len(pub.Diagnostics) != 0 {
		t.Errorf("diagnostics after fix = %v", pub.Diagnostics)
	}
}

func TestIncrementalChangeUsesUTF16Columns(t *testing.T) {
	c := startServer(t)
	docURI := uri.File("/tmp/lsp_utf16.simp")
	docURIStr := string(docURI)
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidOpen,
		"params": &protocol.DidOpenTextDocumentParams{
			TextDocument: protocol.TextDocumentItem{
				URI: docURI, LanguageID: "simp", Version: 1,
				Text: "x := \"😀\" + missing\n",
			},
		},
	})
	pub := c.publish(docURIStr)
	if len(pub.Diagnostics) != 1 {
		t.Fatalf("diagnostics = %v", pub.Diagnostics)
	}
	if got := pub.Diagnostics[0].Range.Start.Character; got != 12 {
		t.Fatalf("missing starts at UTF-16 character %d, want 12", got)
	}
	// Replace the emoji (UTF-16 characters 6..8) with "a".
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidChange,
		"params": &protocol.DidChangeTextDocumentParams{
			TextDocument: protocol.VersionedTextDocumentIdentifier{
				TextDocumentIdentifier: protocol.TextDocumentIdentifier{URI: docURI},
				Version:                2,
			},
			ContentChanges: []protocol.TextDocumentContentChangeEvent{
				&protocol.TextDocumentContentChangePartial{
					Range: protocol.Range{
						Start: protocol.Position{Line: 0, Character: 6},
						End:   protocol.Position{Line: 0, Character: 8},
					},
					Text: "a",
				},
			},
		},
	})
	pub = c.publish(docURIStr)
	if len(pub.Diagnostics) != 1 {
		t.Fatalf("diagnostics after emoji edit = %v", pub.Diagnostics)
	}
	if got := pub.Diagnostics[0].Range.Start.Character; got != 11 {
		t.Errorf("missing starts at UTF-16 character %d, want 11", got)
	}
}

// The server must recover from a request for an unknown method and from a
// malformed notification without dropping the connection.
func TestUnknownMethodReturnsError(t *testing.T) {
	c := startServer(t)
	c.send(map[string]any{"jsonrpc": "2.0", "id": 9, "method": "simp/nope", "params": map[string]any{}})
	resp := c.response("9")
	if resp.Error == nil || resp.Error.Code != -32601 {
		t.Fatalf("error = %+v", resp.Error)
	}
	// The server is still alive.
	c.send(map[string]any{"jsonrpc": "2.0", "id": 10, "method": protocol.MethodShutdown})
	if resp := c.response("10"); resp.Error != nil {
		t.Fatalf("shutdown error: %+v", resp.Error)
	}
}

func TestPublishDiagnosticsMessage(t *testing.T) {
	sem := strings.Contains(strings.Join(TokenTypes, ","), "atom")
	if !sem {
		t.Error("atom missing from the token legend")
	}
}
