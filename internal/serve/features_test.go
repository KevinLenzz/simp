package serve

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"

	"simp/internal/analyze"
	"simp/internal/diag"
	"simp/internal/testutil"
)

func (c *lspClient) request(method string, id int, params any) json.RawMessage {
	c.t.Helper()
	c.send(map[string]any{"jsonrpc": "2.0", "id": id, "method": method, "params": params})
	resp := c.response(strconv.Itoa(id))
	if resp.Error != nil {
		c.t.Fatalf("%s: error %+v", method, resp.Error)
	}
	return resp.Result
}

func (c *lspClient) open(uriVal uri.URI, text string) {
	c.t.Helper()
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidOpen,
		"params": &protocol.DidOpenTextDocumentParams{
			TextDocument: protocol.TextDocumentItem{
				URI: uriVal, LanguageID: "simp", Version: 1, Text: text,
			},
		},
	})
	c.publish(string(uriVal))
}

func positionParams(u uri.URI, line, char uint32) map[string]any {
	return map[string]any{
		"textDocument": map[string]any{"uri": string(u)},
		"position":     map[string]any{"line": line, "character": char},
	}
}

const utilSource = `mod Util:
    (* Adds one. *)
    fun inc(x: Int): Int =
        return x + 1
`

const mainSource = `use Util
fun add(a, b: Int): Int =
    return a + b
(* square *)
fun square(n: Int): Int =
    return n * n
x := Util.inc(1)
y := add(x, 2)
`

func indexedServer(t *testing.T) (*lspClient, uri.URI, uri.URI) {
	t.Helper()
	c := startServer(t)
	dir := t.TempDir()
	utilURI := uri.File(filepath.Join(dir, "Util.simp"))
	mainURI := uri.File(filepath.Join(dir, "main.simp"))
	c.open(utilURI, utilSource)
	c.open(mainURI, mainSource)
	return c, mainURI, utilURI
}

func TestDefinitionAndDeclaration(t *testing.T) {
	c, mainURI, utilURI := indexedServer(t)

	// Definition of the imported member Util.inc.
	res := c.request(protocol.MethodTextDocumentDefinition, 1, positionParams(mainURI, 6, 10))
	var locs []protocol.Location
	if err := protocol.Unmarshal(res, &locs); err != nil {
		t.Fatalf("decode definition: %v", err)
	}
	if len(locs) != 1 {
		t.Fatalf("got %d definitions, want 1: %+v", len(locs), locs)
	}
	if locs[0].URI != utilURI {
		t.Errorf("definition URI = %q, want %q", locs[0].URI, utilURI)
	}
	if locs[0].Range.Start.Line != 2 || locs[0].Range.Start.Character != 8 {
		t.Errorf("definition at %+v, want line 2 char 8", locs[0].Range.Start)
	}

	// Definition of a local variable.
	res = c.request(protocol.MethodTextDocumentDefinition, 2, positionParams(mainURI, 7, 9))
	locs = nil
	if err := protocol.Unmarshal(res, &locs); err != nil {
		t.Fatalf("decode local definition: %v", err)
	}
	if len(locs) != 1 || locs[0].URI != mainURI || locs[0].Range.Start.Line != 6 || locs[0].Range.Start.Character != 0 {
		t.Errorf("local definition = %+v", locs)
	}

	// Go to Declaration of the module alias in `use Util`.
	res = c.request(protocol.MethodTextDocumentDeclaration, 3, positionParams(mainURI, 0, 5))
	locs = nil
	if err := protocol.Unmarshal(res, &locs); err != nil {
		t.Fatalf("decode declaration: %v", err)
	}
	if len(locs) != 1 || locs[0].URI != utilURI || locs[0].Range.Start.Line != 0 || locs[0].Range.Start.Character != 4 {
		t.Errorf("declaration of Util = %+v", locs)
	}
}

func TestReferencesAndDocumentHighlight(t *testing.T) {
	c, mainURI, _ := indexedServer(t)
	params := map[string]any{
		"textDocument": map[string]any{"uri": string(mainURI)},
		"position":     map[string]any{"line": 1, "character": 5},
		"context":      map[string]any{"includeDeclaration": true},
	}
	res := c.request(protocol.MethodTextDocumentReferences, 1, params)
	var locs []protocol.Location
	if err := protocol.Unmarshal(res, &locs); err != nil {
		t.Fatalf("decode references: %v", err)
	}
	if len(locs) != 2 {
		t.Fatalf("got %d references, want 2: %+v", len(locs), locs)
	}
	// Without the declaration only the call remains.
	params["context"] = map[string]any{"includeDeclaration": false}
	res = c.request(protocol.MethodTextDocumentReferences, 2, params)
	locs = nil
	if err := protocol.Unmarshal(res, &locs); err != nil {
		t.Fatalf("decode references: %v", err)
	}
	if len(locs) != 1 || locs[0].Range.Start.Line != 7 {
		t.Errorf("references without declaration = %+v", locs)
	}
	// Document highlight returns both occurrences in main.simp.
	res = c.request(protocol.MethodTextDocumentDocumentHighlight, 3, positionParams(mainURI, 1, 5))
	var highlights []protocol.DocumentHighlight
	if err := protocol.Unmarshal(res, &highlights); err != nil {
		t.Fatalf("decode highlights: %v", err)
	}
	if len(highlights) != 2 {
		t.Errorf("highlights = %+v", highlights)
	}
}

func TestHoverShowsHeaderAndDoc(t *testing.T) {
	c, mainURI, _ := indexedServer(t)

	// Hover on a function with a doc comment shows header and doc.
	res := c.request(protocol.MethodTextDocumentHover, 1, positionParams(mainURI, 4, 6))
	var hover protocol.Hover
	if err := protocol.Unmarshal(res, &hover); err != nil {
		t.Fatalf("decode hover: %v", err)
	}
	md, ok := hover.Contents.(*protocol.MarkupContent)
	if !ok {
		t.Fatalf("hover contents is %T", hover.Contents)
	}
	if !strings.Contains(md.Value, "fun square(n: Int): Int =") {
		t.Errorf("hover does not contain the function header:\n%s", md.Value)
	}
	if !strings.Contains(md.Value, "square") {
		t.Errorf("hover does not contain the doc comment:\n%s", md.Value)
	}

	// Hover on an imported call shows the imported function's header and doc.
	res = c.request(protocol.MethodTextDocumentHover, 2, positionParams(mainURI, 6, 10))
	hover = protocol.Hover{}
	if err := protocol.Unmarshal(res, &hover); err != nil {
		t.Fatalf("decode hover: %v", err)
	}
	md, ok = hover.Contents.(*protocol.MarkupContent)
	if !ok {
		t.Fatalf("hover contents is %T", hover.Contents)
	}
	if !strings.Contains(md.Value, "fun inc(x: Int): Int =") || !strings.Contains(md.Value, "Adds one.") {
		t.Errorf("hover on imported function:\n%s", md.Value)
	}

	// Hover on a parameter shows the shared annotation type.
	res = c.request(protocol.MethodTextDocumentHover, 3, positionParams(mainURI, 2, 11))
	hover = protocol.Hover{}
	if err := protocol.Unmarshal(res, &hover); err != nil {
		t.Fatalf("decode hover: %v", err)
	}
	md, ok = hover.Contents.(*protocol.MarkupContent)
	if !ok {
		t.Fatalf("hover contents is %T", hover.Contents)
	}
	if !strings.Contains(md.Value, "a: Int") {
		t.Errorf("hover on parameter:\n%s", md.Value)
	}
}

func TestImportPathCompletion(t *testing.T) {
	for _, tc := range []struct{ line, want, exclude string }{
		{"use Li", "Library", "list_titles"},
		{"use Library.", "Catalog", "loadlib"},
		{"use Library.Catalog.ma", "make_book", "map"},
		{"use Library.{Catalog, ", "Loans", "Catalog"},
		{"use Stats.{|}", "summarize", "print"},
		{"use Stats.{summarize,|}", "identity", "summarize"},
		{"use Library.{Catalog.{|}}", "make_book", "Loans"},
		{"use Library.{Catalog.{make_book,|}}", "find_book", "make_book"},
		{"use Library.{Catalog.{make_book},|}", "Loans", "Catalog"},
		{"use Library.{Catalog.{make_book}, Loans.{|}}", "checkout", "make_book"},
		{"use Library.{\n    Catalog.{make_book,\n    |}\n}", "find_books", "make_book"},
		{"use ", "Stats", "main"},
	} {
		t.Run(tc.line, func(t *testing.T) {
			c := startServer(t)
			root := copyProject(t, "library_desk")
			u := uri.File(filepath.Join(root, "src", "main.simp"))
			before, after, _ := strings.Cut(tc.line, "|")
			c.open(u, "use Library.{Catalog, Loans}\nuse Library.Catalog.make_book\n"+before+after+"\nuse Library.Catalog.list_titles\n")
			params := positionParams(u, 2+uint32(strings.Count(before, "\n")), uint32(len(before)-strings.LastIndexByte(before, '\n')-1))
			if last := before[len(before)-1:]; last == "{" || last == "," {
				params["context"] = map[string]any{"triggerKind": 2, "triggerCharacter": last}
			}
			res := c.request(protocol.MethodTextDocumentCompletion, 1, params)
			var items []protocol.CompletionItem
			if err := protocol.Unmarshal(res, &items); err != nil || findCompletion(items, tc.want) == nil || findCompletion(items, tc.exclude) != nil {
				t.Fatalf("%v: %v", err, itemLabels(items))
			}
		})
	}
}

func TestCompletionMembersAndScope(t *testing.T) {
	c, mainURI, _ := indexedServer(t)

	// Member completion after `Util.` on line 6 (character 10 is right
	// after the dot).
	res := c.request(protocol.MethodTextDocumentCompletion, 1, positionParams(mainURI, 6, 10))
	var items []protocol.CompletionItem
	if err := protocol.Unmarshal(res, &items); err != nil {
		t.Fatalf("decode completion: %v", err)
	}
	if len(items) == 0 {
		t.Fatal("no member completions")
	}
	inc := findCompletion(items, "inc")
	if inc == nil {
		t.Fatalf("member inc missing from %v", itemLabels(items))
	}
	if inc.Kind != protocol.CompletionItemKindFunction {
		t.Errorf("inc kind = %v, want function", inc.Kind)
	}
	if detail, ok := inc.Detail.Get(); !ok || !strings.Contains(detail, "fun inc(x: Int): Int") {
		t.Errorf("inc detail = %q, %v", detail, ok)
	}
	if inc.Documentation == nil {
		t.Error("inc completion has no documentation")
	}

	// Scope completion in the middle of the file offers functions, modules,
	// builtins and keywords.
	res = c.request(protocol.MethodTextDocumentCompletion, 2, positionParams(mainURI, 6, 4))
	items = nil
	if err := protocol.Unmarshal(res, &items); err != nil {
		t.Fatalf("decode completion: %v", err)
	}
	for _, want := range []string{"add", "square", "Util", "print", "fun"} {
		if findCompletion(items, want) == nil {
			t.Errorf("completion missing %q: %v", want, itemLabels(items))
		}
	}
}

func findCompletion(items []protocol.CompletionItem, label string) *protocol.CompletionItem {
	for i := range items {
		if items[i].Label == label {
			return &items[i]
		}
	}
	return nil
}

func itemLabels(items []protocol.CompletionItem) []string {
	out := make([]string, len(items))
	for i := range items {
		out[i] = items[i].Label
	}
	return out
}

func TestStandardLibraryFeatures(t *testing.T) {
	session := analyze.New()
	session.SetFile("example.simp", "Lua.\nLua.math.\nC.\n")
	if ds := editorDiagnostics(session, "example.simp"); len(ds) != 0 {
		t.Fatal(ds)
	}
	if len(session.Diagnostics("example.simp")) != 3 {
		t.Fatal("incomplete fields must still fail strict checks")
	}
	c := startServer(t)
	u := uri.File(filepath.Join(t.TempDir(), "main.simp"))
	c.open(u, "print(Lua.math.sqrt(4), C.abs(-2))\nLua.\nLua.string.\nC.\n")
	for i, tc := range []struct {
		line, col uint32
		want      string
	}{{1, 4, "math"}, {2, 11, "upper"}, {3, 2, "abs"}, {0, 15, "sqrt"}} {
		var items []protocol.CompletionItem
		data := c.request(protocol.MethodTextDocumentCompletion, i+1, positionParams(u, tc.line, tc.col))
		if err := protocol.Unmarshal(data, &items); err != nil || findCompletion(items, tc.want) == nil {
			t.Fatalf("%s: %v %s", tc.want, err, data)
		}
	}
	for i, tc := range []struct {
		col  uint32
		want string
	}{{6, "print(*values: Any)"}, {20, "sqrt(x: Number): Decimal"}, {30, "abs(x: Int): Int"}} {
		var help protocol.SignatureHelp
		data := c.request(protocol.MethodTextDocumentSignatureHelp, i+10, positionParams(u, 0, tc.col))
		if err := protocol.Unmarshal(data, &help); err != nil || len(help.Signatures) != 1 || help.Signatures[0].Label != tc.want {
			t.Fatalf("%s: %v %s", tc.want, err, data)
		}
	}
	data := c.request(protocol.MethodTextDocumentHover, 20, positionParams(u, 0, 2))
	if !strings.Contains(string(data), "fun print(*values: Any)") {
		t.Fatal(string(data))
	}
}

func TestFunctionHeadPatternFeatures(t *testing.T) {
	c := startServer(t)
	u := uri.File(filepath.Join(t.TempDir(), "main.simp"))
	text := `fun welcome(User%{role:@admin, name:name})=
    return "管理员 {name}，你好"
fun sum([])=
    return 0
fun sum([head | tail])=
    return head + sum(tail)
fun handle("/api/v2/" <> rest)=
    return rest
value := sum([1,2])
print(welcome(User%{role:@admin, name:"Ada"}), handle("/api/v2/users"))
`
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidOpen,
		"params": &protocol.DidOpenTextDocumentParams{
			TextDocument: protocol.TextDocumentItem{URI: u, LanguageID: "simp", Version: 1, Text: text},
		},
	})
	if pub := c.publish(string(u)); len(pub.Diagnostics) != 0 {
		for _, d := range pub.Diagnostics {
			if d.Severity == protocol.DiagnosticSeverityError {
				t.Fatalf("patterns reported errors: %v", pub.Diagnostics)
			}
		}
	}
	// Hover on the declaration shows its record, list-tail and prefix patterns.
	raw := c.request(protocol.MethodTextDocumentHover, 1, positionParams(u, 6, 5))
	var hover protocol.Hover
	if err := protocol.Unmarshal(raw, &hover); err != nil {
		t.Fatal(err)
	}
	if md, ok := hover.Contents.(*protocol.MarkupContent); !ok || !strings.Contains(md.Value, `fun handle("/api/v2/" <> rest)`) {
		t.Fatalf("hover: %s", raw)
	}
	// Both list-tail and prefix rest variables are in scope and can complete.
	for _, tc := range []struct {
		line, char uint32
		want       string
	}{
		{5, 16, "tail"},
		{7, 12, "rest"},
	} {
		raw = c.request(protocol.MethodTextDocumentCompletion, int(tc.line)+2, positionParams(u, tc.line, tc.char))
		var items []protocol.CompletionItem
		if err := protocol.Unmarshal(raw, &items); err != nil || findCompletion(items, tc.want) == nil {
			t.Fatalf("completion at %d:%d missing %s: %v %s", tc.line, tc.char, tc.want, err, raw)
		}
	}
	// Signature help keeps the literal prefix and tail spelling.
	line, char := projectTextPosition(t, text, `handle("/api/v2/users"`, len("handle("))
	raw = c.request(protocol.MethodTextDocumentSignatureHelp, 9, positionParams(u, line, char))
	var help protocol.SignatureHelp
	if err := protocol.Unmarshal(raw, &help); err != nil || len(help.Signatures) != 1 || !strings.Contains(help.Signatures[0].Label, `"/api/v2/" <> rest`) {
		t.Fatalf("signature: %s", raw)
	}
}

func TestDefaultParameterFeatures(t *testing.T) {
	c := startServer(t)
	u := uri.File(filepath.Join(t.TempDir(), "main.simp"))
	text := "fun greet(name, greeting: Str \\\\ \"Hello\")=\n    return \"{greeting}, {name}\"\nvalue := greet(\"Ada\")\n"
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidOpen,
		"params": &protocol.DidOpenTextDocumentParams{
			TextDocument: protocol.TextDocumentItem{URI: u, LanguageID: "simp", Version: 1, Text: text},
		},
	})
	if pub := c.publish(string(u)); len(pub.Diagnostics) != 0 {
		t.Fatalf("default parameters reported diagnostics: %v", pub.Diagnostics)
	}
	raw := c.request(protocol.MethodTextDocumentHover, 1, positionParams(u, 0, 5))
	var hover protocol.Hover
	if err := protocol.Unmarshal(raw, &hover); err != nil {
		t.Fatal(err)
	}
	if md, ok := hover.Contents.(*protocol.MarkupContent); !ok || !strings.Contains(md.Value, `greeting: Str \\ "Hello"`) {
		t.Fatalf("hover: %s", raw)
	}
	line, char := projectTextPosition(t, text, `greet("Ada")`, len("greet("))
	raw = c.request(protocol.MethodTextDocumentSignatureHelp, 2, positionParams(u, line, char))
	var help protocol.SignatureHelp
	if err := protocol.Unmarshal(raw, &help); err != nil || len(help.Signatures) != 1 || !strings.Contains(help.Signatures[0].Label, `greeting: Str \\ "Hello"`) {
		t.Fatalf("signature: %s", raw)
	}
}

func TestSignatureHelp(t *testing.T) {
	c, mainURI, _ := indexedServer(t)
	// Cursor after the comma in `add(x, 2)`.
	res := c.request(protocol.MethodTextDocumentSignatureHelp, 1, positionParams(mainURI, 7, 12))
	var help protocol.SignatureHelp
	if err := protocol.Unmarshal(res, &help); err != nil {
		t.Fatalf("decode signature help: %v", err)
	}
	if len(help.Signatures) != 1 {
		t.Fatalf("signatures = %+v", help.Signatures)
	}
	sig := help.Signatures[0]
	if sig.Label != "add(a: Int, b: Int): Int" {
		t.Errorf("signature label = %q", sig.Label)
	}
	if len(sig.Parameters) != 2 {
		t.Fatalf("parameters = %+v", sig.Parameters)
	}
	if active, ok := help.ActiveParameter.Get(); !ok || active != 1 {
		t.Errorf("active parameter = %v, %v, want 1", active, ok)
	}
}

func TestDocumentAndWorkspaceSymbols(t *testing.T) {
	c, mainURI, _ := indexedServer(t)
	res := c.request(protocol.MethodTextDocumentDocumentSymbol, 1, &protocol.DocumentSymbolParams{
		TextDocument: protocol.TextDocumentIdentifier{URI: mainURI},
	})
	var symbols []protocol.DocumentSymbol
	if err := protocol.Unmarshal(res, &symbols); err != nil {
		t.Fatalf("decode document symbols: %v", err)
	}
	names := map[string]protocol.DocumentSymbol{}
	for _, sym := range symbols {
		names[sym.Name] = sym
	}
	for _, want := range []string{"add", "square", "x", "y"} {
		if _, ok := names[want]; !ok {
			t.Errorf("document symbol %q missing", want)
		}
	}
	if sym, ok := names["add"]; ok {
		if sym.Kind != protocol.SymbolKindFunction {
			t.Errorf("add kind = %v", sym.Kind)
		}
		if sym.Detail != nil && !strings.Contains(*sym.Detail, "fun add") {
			t.Errorf("add detail = %q", *sym.Detail)
		}
	}

	res = c.request(protocol.MethodWorkspaceSymbol, 2, &protocol.WorkspaceSymbolParams{Query: "sq"})
	var infos []protocol.SymbolInformation
	if err := protocol.Unmarshal(res, &infos); err != nil {
		t.Fatalf("decode workspace symbols: %v", err)
	}
	if len(infos) == 0 {
		t.Fatal("no workspace symbols for query sq")
	}
	if infos[0].Name != "square" || infos[0].Location.URI != mainURI {
		t.Errorf("workspace symbol = %+v", infos[0])
	}
}

func TestWorkspaceProjectDiagnostics(t *testing.T) {
	cases := []struct {
		name  string
		files []string
	}{
		{"trail_report", []string{"Trail.simp", "Report.simp", "main.simp"}},
		{"signal_meter", []string{"main.simp"}},
		{"library_desk", []string{"Library.simp", "Stats.simp", "main.simp"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c := startServer(t)
			dir := filepath.Join(copyProject(t, tc.name), "src")
			for _, name := range tc.files {
				abs, err := filepath.Abs(filepath.Join(dir, name))
				if err != nil {
					t.Fatal(err)
				}
				data, err := os.ReadFile(abs)
				if err != nil {
					t.Fatal(err)
				}
				u := uri.File(abs)
				c.send(map[string]any{
					"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidOpen,
					"params": &protocol.DidOpenTextDocumentParams{
						TextDocument: protocol.TextDocumentItem{
							URI: u, LanguageID: "simp", Version: 1, Text: string(data),
						},
					},
				})
				pub := c.publish(string(u))
				if len(pub.Diagnostics) != 0 {
					t.Errorf("%s diagnostics = %v", name, pub.Diagnostics)
				}
			}
		})
	}
}

func openLibraryDesk(t *testing.T) (*lspClient, map[string]uri.URI, map[string]string) {
	t.Helper()
	c := startServer(t)
	root := filepath.Join(copyProject(t, "library_desk"), "src")
	uris := map[string]uri.URI{}
	texts := map[string]string{}
	for _, name := range []string{"Library.simp", "Stats.simp", "main.simp"} {
		abs, err := filepath.Abs(filepath.Join(root, name))
		if err != nil {
			t.Fatal(err)
		}
		data, err := os.ReadFile(abs)
		if err != nil {
			t.Fatal(err)
		}
		u := uri.File(abs)
		uris[name] = u
		texts[name] = string(data)
		c.open(u, string(data))
	}
	return c, uris, texts
}

// projectTextPosition returns the UTF-16 position of needle plus offset inside text.
func projectTextPosition(t *testing.T, text, needle string, offset int) (uint32, uint32) {
	t.Helper()
	i := strings.Index(text, needle)
	if i < 0 || offset < 0 || i+offset >= len(text) {
		t.Fatalf("needle %q with offset %d not found", needle, offset)
	}
	src := diag.NewSource("", text)
	p := src.Range(src.Span(i+offset, i+offset+1)).Start
	return p.Line, p.Character
}

func TestPreludeFeatures(t *testing.T) {
	c, uris, texts := openLibraryDesk(t)
	u := uris["Stats.simp"]
	line, col := projectTextPosition(t, texts["Stats.simp"], "books.filter(", len("books."))
	var h protocol.Hover
	raw := c.request(protocol.MethodTextDocumentHover, 301, positionParams(u, line, col+1))
	if err := protocol.Unmarshal(raw, &h); err != nil {
		t.Fatal(err)
	}
	md, ok := h.Contents.(*protocol.MarkupContent)
	if !ok || !strings.Contains(md.Value, "fun filter'T(items: Iterable'T, predicate: Fn): List'T") || !strings.Contains(md.Value, "Keep the elements") {
		t.Fatalf("hover: %s", raw)
	}
	var items []protocol.CompletionItem
	raw = c.request(protocol.MethodTextDocumentCompletion, 302, positionParams(u, line, col))
	if err := protocol.Unmarshal(raw, &items); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"filter", "map", "size", "all", "any", "assign", "at", "back"} {
		item := findCompletion(items, name)
		if item == nil || item.Documentation == nil || item.LabelDetails == nil || item.LabelDetails.Detail == nil || !strings.Contains(*item.LabelDetails.Detail, "(") {
			t.Errorf("missing signature or docs: %+v", item)
		}
	}
	for _, name := range []string{"args", "arith", "bin", "atom"} {
		if findCompletion(items, name) != nil {
			t.Errorf("runtime helper leaked: %s", name)
		}
	}
	var help protocol.SignatureHelp
	raw = c.request(protocol.MethodTextDocumentSignatureHelp, 303, positionParams(u, line, col+uint32(len("filter("))))
	if err := protocol.Unmarshal(raw, &help); err != nil {
		t.Fatal(err)
	}
	if len(help.Signatures) != 1 || help.Signatures[0].Documentation == nil || len(help.Signatures[0].Parameters) != 2 || !strings.Contains(help.Signatures[0].Label, "predicate: Fn") {
		t.Fatalf("signature: %s", raw)
	}
}

func TestStatsAndInterpolationHover(t *testing.T) {
	c, uris, texts := openLibraryDesk(t)
	name := "Stats.simp"
	for i, tc := range []struct {
		needle, want string
		width        uint32
	}{
		{"available :=", "available: List'Book", 9},
		{"借阅《", "String literal", 3},
		{"loan[@title]", "loan", 4},
		{"@title]}》", "@title", 6},
		{"idx + 1", "idx: Int", 3},
		{"+ 1}", "Operator", 1},
		{"1}. {title}", "Int", 1},
		{"title}\"", "title: Str", 5},
	} {
		line, col := projectTextPosition(t, texts[name], tc.needle, 0)
		raw := c.request(protocol.MethodTextDocumentHover, 100+i, positionParams(uris[name], line, col))
		var h protocol.Hover
		if err := protocol.Unmarshal(raw, &h); err != nil {
			t.Fatal(err)
		}
		md, ok := h.Contents.(*protocol.MarkupContent)
		if !ok || !strings.Contains(md.Value, tc.want) || h.Range == nil || h.Range.Start.Character != col || h.Range.End.Character != col+tc.width {
			t.Errorf("%s: want %s at %d width %d, got %s", tc.needle, tc.want, col, tc.width, raw)
		}
	}
}

func TestWorkspaceProjectFeatures(t *testing.T) {
	c, uris, texts := openLibraryDesk(t)
	mainURI := uris["main.simp"]
	mainText := texts["main.simp"]
	libText := texts["Library.simp"]

	// Jump to the definition of a function called through a module path.
	line, char := projectTextPosition(t, mainText, `Catalog.make_book("结构编程"`, len("Catalog.")+2)
	res := c.request(protocol.MethodTextDocumentDefinition, 1, positionParams(mainURI, line, char))
	var locs []protocol.Location
	if err := protocol.Unmarshal(res, &locs); err != nil {
		t.Fatalf("decode definition: %v", err)
	}
	wantLine, wantChar := projectTextPosition(t, libText, "fun make_book", len("fun "))
	if len(locs) != 1 || locs[0].URI != uris["Library.simp"] || locs[0].Range.Start.Line != wantLine || locs[0].Range.Start.Character != wantChar {
		t.Errorf("definition of make_book = %+v, want %s %d:%d", locs, uris["Library.simp"], wantLine, wantChar)
	}

	// Jump to the declaration of Catalog imported from a use group.
	line, char = projectTextPosition(t, mainText, "use Library.{Catalog", len("use Library.{")+1)
	res = c.request(protocol.MethodTextDocumentDeclaration, 2, positionParams(mainURI, line, char))
	locs = nil
	if err := protocol.Unmarshal(res, &locs); err != nil {
		t.Fatalf("decode declaration: %v", err)
	}
	wantLine, wantChar = projectTextPosition(t, libText, "mod Catalog:", len("mod "))
	if len(locs) != 1 || locs[0].URI != uris["Library.simp"] || locs[0].Range.Start.Line != wantLine || locs[0].Range.Start.Character != wantChar {
		t.Errorf("declaration of Catalog = %+v, want line %d char %d", locs, wantLine, wantChar)
	}

	// Hover on a multi-clause imported function shows every clause and its doc.
	line, char = projectTextPosition(t, mainText, "describe_status(book[@status])", 2)
	res = c.request(protocol.MethodTextDocumentHover, 3, positionParams(mainURI, line, char))
	var hover protocol.Hover
	if err := protocol.Unmarshal(res, &hover); err != nil {
		t.Fatalf("decode hover: %v", err)
	}
	md, ok := hover.Contents.(*protocol.MarkupContent)
	if !ok {
		t.Fatalf("hover contents is %T", hover.Contents)
	}
	for _, want := range []string{
		"fun describe_status(@available): Str =",
		"fun describe_status(@loaned): Str =",
		"用多子句把状态原子翻译成中文标签",
	} {
		if !strings.Contains(md.Value, want) {
			t.Errorf("hover on describe_status missing %q:\n%s", want, md.Value)
		}
	}

	// Hover on a generic function shows the type parameter.
	line, char = projectTextPosition(t, mainText, "identity(label)", 2)
	res = c.request(protocol.MethodTextDocumentHover, 4, positionParams(mainURI, line, char))
	hover = protocol.Hover{}
	if err := protocol.Unmarshal(res, &hover); err != nil {
		t.Fatalf("decode generic hover: %v", err)
	}
	md, ok = hover.Contents.(*protocol.MarkupContent)
	if !ok {
		t.Fatalf("generic hover contents is %T", hover.Contents)
	}
	for _, want := range []string{"fun identity'a(value: 'a): 'a =", "泛型恒等函数"} {
		if !strings.Contains(md.Value, want) {
			t.Errorf("hover on identity missing %q:\n%s", want, md.Value)
		}
	}

	// Member completion after Catalog. offers every public Catalog function.
	line, char = projectTextPosition(t, mainText, `Catalog.make_book("结构编程"`, len("Catalog."))
	res = c.request(protocol.MethodTextDocumentCompletion, 5, positionParams(mainURI, line, char))
	var items []protocol.CompletionItem
	if err := protocol.Unmarshal(res, &items); err != nil {
		t.Fatalf("decode completion: %v", err)
	}
	for _, want := range []string{"make_book", "mark_loaned", "mark_returned", "find_books", "find_book", "list_titles"} {
		if findCompletion(items, want) == nil {
			t.Errorf("Catalog member completion missing %q: %v", want, itemLabels(items))
		}
	}

	// Signature help inside a typed call.
	line, char = projectTextPosition(t, mainText, "summarize(books)", len("summarize(")+2)
	res = c.request(protocol.MethodTextDocumentSignatureHelp, 6, positionParams(mainURI, line, char))
	var help protocol.SignatureHelp
	if err := protocol.Unmarshal(res, &help); err != nil {
		t.Fatalf("decode signature help: %v", err)
	}
	if len(help.Signatures) != 1 || help.Signatures[0].Label != "summarize(books: List'Book): Tuple'Int'Int'(List'Any)" {
		t.Errorf("signatures = %+v", help.Signatures)
	}

	// References to a function declared in Library.simp reach Stats.simp and main.simp.
	line, char = projectTextPosition(t, libText, "fun checkout", len("fun ")+2)
	res = c.request(protocol.MethodTextDocumentReferences, 7, map[string]any{
		"textDocument": map[string]any{"uri": string(uris["Library.simp"])},
		"position":     map[string]any{"line": line, "character": char},
		"context":      map[string]any{"includeDeclaration": true},
	})
	var refs []protocol.Location
	if err := protocol.Unmarshal(res, &refs); err != nil {
		t.Fatalf("decode references: %v", err)
	}
	files := map[string]bool{}
	for _, loc := range refs {
		files[filepath.Clean(loc.URI.FsPath())] = true
	}
	for _, name := range []string{"Library.simp", "Stats.simp", "main.simp"} {
		if !files[filepath.Clean(uris[name].FsPath())] {
			t.Errorf("references to checkout missing %s: %+v", name, refs)
		}
	}
	if len(refs) < 5 {
		t.Errorf("references to checkout = %d, want at least 5", len(refs))
	}

	// Document symbols include nested modules and functions.
	res = c.request(protocol.MethodTextDocumentDocumentSymbol, 8, &protocol.DocumentSymbolParams{
		TextDocument: protocol.TextDocumentIdentifier{URI: uris["Library.simp"]},
	})
	var symbols []protocol.DocumentSymbol
	if err := protocol.Unmarshal(res, &symbols); err != nil {
		t.Fatalf("decode document symbols: %v", err)
	}
	byName := map[string]protocol.DocumentSymbol{}
	for _, sym := range symbols {
		byName[sym.Name] = sym
	}
	catalog, ok := byName["Catalog"]
	if !ok {
		t.Fatalf("Library document symbols missing Catalog: %v", byName)
	}
	children := map[string]bool{}
	for _, sym := range catalog.Children {
		children[sym.Name] = true
	}
	for _, want := range []string{"make_book", "find_book", "find_books", "list_titles", "mark_loaned", "mark_returned", "$shelf"} {
		if !children[want] {
			t.Errorf("Catalog document symbols missing %q", want)
		}
	}
	if _, ok := byName["Loans"]; !ok {
		t.Errorf("Library document symbols missing Loans: %v", byName)
	}

	// Workspace symbols find declarations across the open project files.
	res = c.request(protocol.MethodWorkspaceSymbol, 9, &protocol.WorkspaceSymbolParams{Query: "make_book"})
	var infos []protocol.SymbolInformation
	if err := protocol.Unmarshal(res, &infos); err != nil {
		t.Fatalf("decode workspace symbols: %v", err)
	}
	found := false
	for _, info := range infos {
		if info.Name == "make_book" && info.Location.URI == uris["Library.simp"] {
			found = true
		}
	}
	if !found {
		t.Errorf("workspace symbols for make_book = %+v", infos)
	}

	// Rename updates the declaration and every call across the open files.
	line, char = projectTextPosition(t, mainText, `make_book("编译器手记"`, 2)
	res = c.request(protocol.MethodTextDocumentPrepareRename, 10, positionParams(mainURI, line, char))
	var rng protocol.Range
	if err := protocol.Unmarshal(res, &rng); err != nil {
		t.Fatalf("decode prepare rename: %v", err)
	}
	if rng.Start.Line != line {
		t.Errorf("prepare rename range = %+v, want line %d", rng, line)
	}
	res = c.request(protocol.MethodTextDocumentRename, 11, map[string]any{
		"textDocument": map[string]any{"uri": string(mainURI)},
		"position":     map[string]any{"line": line, "character": char},
		"newName":      "create_book",
	})
	var edit protocol.WorkspaceEdit
	if err := protocol.Unmarshal(res, &edit); err != nil {
		t.Fatalf("decode rename: %v", err)
	}
	libEdits := edit.Changes[uris["Library.simp"]]
	mainEdits := edit.Changes[mainURI]
	if len(libEdits) == 0 || len(mainEdits) < 3 {
		t.Fatalf("rename edits: Library=%+v main=%+v", libEdits, mainEdits)
	}
	for _, e := range append(append([]protocol.TextEdit{}, libEdits...), mainEdits...) {
		if e.NewText != "create_book" {
			t.Errorf("rename edit = %+v", e)
		}
	}
}

// A real VS Code session usually opens only the file the user clicks. The
// server has to discover the surrounding project from the workspace roots or
// from the opened file itself; the diagnostics must not depend on opening
// every module of the project first.
func TestWorkspaceProjectSingleFileDiagnostics(t *testing.T) {
	for _, name := range []string{"workspaceFolders", "rootUri", "opened file only"} {
		t.Run(name, func(t *testing.T) {
			root := copyProject(t, "library_desk")
			rootURI := uri.File(root)
			mainPath := filepath.Join(root, "src", "main.simp")
			data, err := os.ReadFile(mainPath)
			if err != nil {
				t.Fatal(err)
			}
			mainURI := uri.File(mainPath)
			var params map[string]any
			switch name {
			case "workspaceFolders":
				params = map[string]any{"workspaceFolders": []map[string]any{{"uri": string(rootURI), "name": "library_desk"}}}
			case "rootUri":
				params = map[string]any{"rootUri": string(rootURI)}
			default:
				params = map[string]any{}
			}
			c := startServer(t)
			c.send(map[string]any{"jsonrpc": "2.0", "id": 1, "method": protocol.MethodInitialize, "params": params})
			if resp := c.response("1"); resp.Error != nil {
				t.Fatalf("initialize error: %+v", resp.Error)
			}
			c.send(map[string]any{
				"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidOpen,
				"params": &protocol.DidOpenTextDocumentParams{
					TextDocument: protocol.TextDocumentItem{
						URI: mainURI, LanguageID: "simp", Version: 1, Text: string(data),
					},
				},
			})
			pub := c.publish(string(mainURI))
			if len(pub.Diagnostics) != 0 {
				t.Fatalf("main.simp diagnostics with only main open = %v", pub.Diagnostics)
			}
		})
	}
}

// Navigation must work into project files that are not open in the editor.
func TestWorkspaceProjectClosedFileNavigation(t *testing.T) {
	root := copyProject(t, "library_desk")
	src := filepath.Join(root, "src")
	mainPath := filepath.Join(src, "main.simp")
	libPath := filepath.Join(src, "Library.simp")
	mainData, err := os.ReadFile(mainPath)
	if err != nil {
		t.Fatal(err)
	}
	libData, err := os.ReadFile(libPath)
	if err != nil {
		t.Fatal(err)
	}
	mainURI := uri.File(mainPath)
	libURI := uri.File(libPath)
	mainText := string(mainData)
	libText := string(libData)

	c := startServer(t)
	c.send(map[string]any{
		"jsonrpc": "2.0", "id": 1, "method": protocol.MethodInitialize,
		"params": map[string]any{"rootUri": string(uri.File(root))},
	})
	if resp := c.response("1"); resp.Error != nil {
		t.Fatalf("initialize error: %+v", resp.Error)
	}
	c.open(mainURI, mainText)

	// Definition goes into Library.simp although only main.simp is open.
	line, char := projectTextPosition(t, mainText, `Catalog.make_book("结构编程"`, len("Catalog.")+2)
	res := c.request(protocol.MethodTextDocumentDefinition, 2, positionParams(mainURI, line, char))
	var locs []protocol.Location
	if err := protocol.Unmarshal(res, &locs); err != nil {
		t.Fatalf("decode definition: %v", err)
	}
	wantLine, wantChar := projectTextPosition(t, libText, "fun make_book", len("fun "))
	if len(locs) != 1 || locs[0].URI != libURI || locs[0].Range.Start.Line != wantLine || locs[0].Range.Start.Character != wantChar {
		t.Errorf("definition of make_book = %+v, want %s %d:%d", locs, libURI, wantLine, wantChar)
	}

	// Hover reads the documentation from the closed Stats.simp.
	line, char = projectTextPosition(t, mainText, "describe_status(book[@status])", 2)
	res = c.request(protocol.MethodTextDocumentHover, 3, positionParams(mainURI, line, char))
	var hover protocol.Hover
	if err := protocol.Unmarshal(res, &hover); err != nil {
		t.Fatalf("decode hover: %v", err)
	}
	md, ok := hover.Contents.(*protocol.MarkupContent)
	if !ok {
		t.Fatalf("hover contents is %T", hover.Contents)
	}
	for _, want := range []string{"fun describe_status(@available): Str =", "用多子句把状态原子翻译成中文标签"} {
		if !strings.Contains(md.Value, want) {
			t.Errorf("hover on describe_status missing %q:\n%s", want, md.Value)
		}
	}

	// Completion lists members of the closed Library.Catalog module.
	line, char = projectTextPosition(t, mainText, `Catalog.make_book("结构编程"`, len("Catalog."))
	res = c.request(protocol.MethodTextDocumentCompletion, 4, positionParams(mainURI, line, char))
	var items []protocol.CompletionItem
	if err := protocol.Unmarshal(res, &items); err != nil {
		t.Fatalf("decode completion: %v", err)
	}
	for _, want := range []string{"make_book", "mark_loaned", "list_titles"} {
		if findCompletion(items, want) == nil {
			t.Errorf("Catalog completion missing %q: %v", want, itemLabels(items))
		}
	}

	// References from main.simp include the declaration in the closed Library.simp.
	line, char = projectTextPosition(t, mainText, "find_book(books", 2)
	res = c.request(protocol.MethodTextDocumentReferences, 5, map[string]any{
		"textDocument": map[string]any{"uri": string(mainURI)},
		"position":     map[string]any{"line": line, "character": char},
		"context":      map[string]any{"includeDeclaration": true},
	})
	var refs []protocol.Location
	if err := protocol.Unmarshal(res, &refs); err != nil {
		t.Fatalf("decode references: %v", err)
	}
	seenLib := false
	for _, loc := range refs {
		if loc.URI == libURI {
			seenLib = true
		}
	}
	if !seenLib {
		t.Errorf("references to find_book missing Library.simp: %+v", refs)
	}

	// Rename updates the closed declaration and the open call site.
	res = c.request(protocol.MethodTextDocumentRename, 6, map[string]any{
		"textDocument": map[string]any{"uri": string(mainURI)},
		"position":     map[string]any{"line": line, "character": char},
		"newName":      "locate_book",
	})
	var edit protocol.WorkspaceEdit
	if err := protocol.Unmarshal(res, &edit); err != nil {
		t.Fatalf("decode rename: %v", err)
	}
	if len(edit.Changes[libURI]) == 0 || len(edit.Changes[mainURI]) == 0 {
		t.Errorf("rename edits = %+v", edit.Changes)
	}
}

// Closing an edited project module restores its disk content so open files that
// import it are re-checked against what is actually on disk.
func TestWorkspaceProjectCloseRestoresDisk(t *testing.T) {
	root := copyProject(t, "library_desk")
	src := filepath.Join(root, "src")
	mainPath := filepath.Join(src, "main.simp")
	libPath := filepath.Join(src, "Library.simp")
	mainData, err := os.ReadFile(mainPath)
	if err != nil {
		t.Fatal(err)
	}
	libData, err := os.ReadFile(libPath)
	if err != nil {
		t.Fatal(err)
	}
	mainURI := uri.File(mainPath)
	libURI := uri.File(libPath)

	c := startServer(t)
	c.send(map[string]any{
		"jsonrpc": "2.0", "id": 1, "method": protocol.MethodInitialize,
		"params": map[string]any{"rootUri": string(uri.File(root))},
	})
	if resp := c.response("1"); resp.Error != nil {
		t.Fatalf("initialize error: %+v", resp.Error)
	}
	c.open(mainURI, string(mainData))
	c.open(libURI, string(libData))

	// Remove every Catalog export in the open Library.simp.
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidChange,
		"params": &protocol.DidChangeTextDocumentParams{
			TextDocument: protocol.VersionedTextDocumentIdentifier{
				TextDocumentIdentifier: protocol.TextDocumentIdentifier{URI: libURI},
				Version:                2,
			},
			ContentChanges: []protocol.TextDocumentContentChangeEvent{
				&protocol.TextDocumentContentChangeWholeDocument{Text: "mod Catalog:\n    fun other()=\n        return 1\n"},
			},
		},
	})
	if pub := c.publish(string(mainURI)); len(pub.Diagnostics) == 0 {
		t.Fatal("main.simp diagnostics stayed clean after Catalog exports were removed")
	}

	// Closing Library.simp reverts it to disk; main.simp becomes clean again.
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidClose,
		"params": &protocol.DidCloseTextDocumentParams{
			TextDocument: protocol.TextDocumentIdentifier{URI: libURI},
		},
	})
	if pub := c.publish(string(libURI)); len(pub.Diagnostics) != 0 {
		t.Errorf("closed Library.simp still has diagnostics: %v", pub.Diagnostics)
	}
	if pub := c.publish(string(mainURI)); len(pub.Diagnostics) != 0 {
		t.Errorf("main.simp diagnostics after close = %v", pub.Diagnostics)
	}
}

func waitPublishes(t *testing.T, c *lspClient, uris ...uri.URI) map[uri.URI]*protocol.PublishDiagnosticsParams {
	t.Helper()
	need := map[string]bool{}
	for _, u := range uris {
		need[string(u)] = true
	}
	out := map[uri.URI]*protocol.PublishDiagnosticsParams{}
	for len(need) > 0 {
		m := c.next()
		if m.Method != protocol.MethodTextDocumentPublishDiagnostics {
			continue
		}
		var p protocol.PublishDiagnosticsParams
		if err := protocol.Unmarshal(m.Params, &p); err != nil {
			t.Fatalf("decode publishDiagnostics: %v", err)
		}
		key := string(p.URI)
		if need[key] {
			delete(need, key)
			pCopy := p
			out[p.URI] = &pCopy
		}
	}
	return out
}

func initializeProject(t *testing.T, c *lspClient, root string) {
	t.Helper()
	c.send(map[string]any{
		"jsonrpc": "2.0", "id": 1, "method": protocol.MethodInitialize,
		"params": map[string]any{"rootUri": string(uri.File(root))},
	})
	if resp := c.response("1"); resp.Error != nil {
		t.Fatalf("initialize error: %+v", resp.Error)
	}
}

func notifyInitialized(c *lspClient) {
	c.send(map[string]any{"jsonrpc": "2.0", "method": protocol.MethodInitialized, "params": map[string]any{}})
}

// Diagnostics persist in .simp/cache/diagnostics.json across editor sessions. Files
// with a stored entry publish it immediately; files without one are diagnosed in
// the background; opening a file recomputes and stores its diagnostics.
func TestDiagnosticStorePersistsAndReusesCache(t *testing.T) {
	root := testutil.Fixture(t, map[string]string{
		"simp.toml":       "module = \"github.com/example/lint_desk\"\n",
		"src/main.simp":   "use Broken.bad\nx := 1\n",
		"src/Broken.simp": "mod Broken:\n    fun bad()=\n        return missing_name\n",
		"src/Clean.simp":  "mod Clean:\n    fun ok()=\n        return 1\n",
	})
	brokenPath := filepath.Join(root, "src", "Broken.simp")
	cleanPath := filepath.Join(root, "src", "Clean.simp")
	mainPath := filepath.Join(root, "src", "main.simp")
	brokenURI := uri.File(brokenPath)
	cleanURI := uri.File(cleanPath)
	mainURI := uri.File(mainPath)

	// First session: no store, all files are diagnosed in the background.
	c := startServer(t)
	initializeProject(t, c, root)
	notifyInitialized(c)
	first := waitPublishes(t, c, brokenURI, cleanURI, mainURI)
	if _, err := os.Stat(filepath.Join(root, ".simp", "cache", "diagnostics.json")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(root, "target")); !os.IsNotExist(err) {
		t.Fatalf("diagnostics should not create target/: %v", err)
	}
	if len(first[brokenURI].Diagnostics) == 0 || diag.CodeOf(first[brokenURI].Diagnostics[0]) != diag.CodeUndefined {
		t.Fatalf("Broken.simp diagnostics = %v", first[brokenURI].Diagnostics)
	}
	if len(first[cleanURI].Diagnostics) != 0 || len(first[mainURI].Diagnostics) != 0 {
		t.Errorf("clean files diagnostics = %v / %v", first[cleanURI].Diagnostics, first[mainURI].Diagnostics)
	}
	store := loadDiagnosticStore(root)
	if store.Format != diagnosticStoreFormat || len(store.Files) != 3 {
		t.Fatalf("store = %+v", store)
	}
	for _, rel := range []string{"src/Broken.simp", "src/Clean.simp", "src/main.simp"} {
		if _, ok := store.Files[rel]; !ok {
			t.Fatalf("store missing %s: %+v", rel, store.Files)
		}
	}

	// Turn Clean.simp's cached entry into an error. The next session must reuse
	// the cached entry as-is even though the file on disk is clean.
	store.Files["src/Clean.simp"] = storedDiagnostics{Diagnostics: first[brokenURI].Diagnostics}
	if err := saveDiagnosticStore(root, store); err != nil {
		t.Fatal(err)
	}

	c2 := startServer(t)
	initializeProject(t, c2, root)
	notifyInitialized(c2)
	second := waitPublishes(t, c2, brokenURI, cleanURI, mainURI)
	if len(second[brokenURI].Diagnostics) == 0 {
		t.Errorf("cached Broken.simp diagnostics = %v", second[brokenURI].Diagnostics)
	}
	if len(second[cleanURI].Diagnostics) == 0 || !strings.Contains(diag.MessageOf(second[cleanURI].Diagnostics[0]), "missing_name") {
		t.Fatalf("Clean.simp did not use cached diagnostics: %v", second[cleanURI].Diagnostics)
	}

	// Opening Clean.simp recomputes fresh diagnostics and rewrites the cache.
	cleanData, err := os.ReadFile(cleanPath)
	if err != nil {
		t.Fatal(err)
	}
	c2.open(cleanURI, string(cleanData))
	if updated := loadDiagnosticStore(root); len(updated.Files["src/Clean.simp"].Diagnostics) != 0 {
		t.Errorf("Clean.simp cache after open = %v", updated.Files["src/Clean.simp"].Diagnostics)
	}

	// Editing Broken.simp also updates the persisted diagnostics.
	brokenData, err := os.ReadFile(brokenPath)
	if err != nil {
		t.Fatal(err)
	}
	c2.open(brokenURI, string(brokenData))
	c2.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidChange,
		"params": &protocol.DidChangeTextDocumentParams{
			TextDocument: protocol.VersionedTextDocumentIdentifier{
				TextDocumentIdentifier: protocol.TextDocumentIdentifier{URI: brokenURI},
				Version:                2,
			},
			ContentChanges: []protocol.TextDocumentContentChangeEvent{
				&protocol.TextDocumentContentChangeWholeDocument{Text: "mod Broken:\n    fun bad()=\n        return 1\n"},
			},
		},
	})
	if pub := c2.publish(string(brokenURI)); len(pub.Diagnostics) != 0 {
		t.Errorf("Broken.simp diagnostics after fix = %v", pub.Diagnostics)
	}
	if updated := loadDiagnosticStore(root); len(updated.Files["src/Broken.simp"].Diagnostics) != 0 {
		t.Errorf("Broken.simp cache after fix = %v", updated.Files["src/Broken.simp"].Diagnostics)
	}
}

// A workspace folder that is not itself a project still discovers projects
// below it and diagnoses their files at startup.
func TestDiagnosticStoreScansNestedWorkspaceProjects(t *testing.T) {
	outer := t.TempDir()
	testutil.PutFile(t, outer, "proj/simp.toml", "module = \"github.com/example/nested\"\n")
	testutil.PutFile(t, outer, "proj/src/main.simp", "x := missing_nested\n")
	mainPath := filepath.Join(outer, "proj", "src", "main.simp")
	mainURI := uri.File(mainPath)

	c := startServer(t)
	c.send(map[string]any{
		"jsonrpc": "2.0", "id": 1, "method": protocol.MethodInitialize,
		"params": map[string]any{
			"workspaceFolders": []map[string]any{{"uri": string(uri.File(outer)), "name": "outer"}},
		},
	})
	if resp := c.response("1"); resp.Error != nil {
		t.Fatalf("initialize error: %+v", resp.Error)
	}
	notifyInitialized(c)
	pub := waitPublishes(t, c, mainURI)[mainURI]
	if len(pub.Diagnostics) == 0 || diag.CodeOf(pub.Diagnostics[0]) != diag.CodeUndefined {
		t.Fatalf("nested project diagnostics = %v", pub.Diagnostics)
	}
	store := loadDiagnosticStore(filepath.Join(outer, "proj"))
	if _, ok := store.Files["src/main.simp"]; !ok {
		t.Fatalf("nested project store = %+v", store.Files)
	}
}

func TestWorkspaceProjectSandboxDiagnostics(t *testing.T) {
	c := startServer(t)
	abs := filepath.Join(copyProject(t, "library_desk"), "sandbox", "diagnostics.simp")
	data, err := os.ReadFile(abs)
	if err != nil {
		t.Fatal(err)
	}
	u := uri.File(abs)
	c.send(map[string]any{
		"jsonrpc": "2.0", "method": protocol.MethodTextDocumentDidOpen,
		"params": &protocol.DidOpenTextDocumentParams{
			TextDocument: protocol.TextDocumentItem{
				URI: u, LanguageID: "simp", Version: 1, Text: string(data),
			},
		},
	})
	pub := c.publish(string(u))
	if len(pub.Diagnostics) < 6 {
		t.Fatalf("sandbox diagnostics = %v, want several errors", pub.Diagnostics)
	}
	codes := map[string]bool{}
	for _, d := range pub.Diagnostics {
		codes[diag.CodeOf(d)] = true
	}
	for _, want := range []string{
		diag.CodeNameCase,
		diag.CodeUnknownMember,
		diag.CodeUnknownModule,
		diag.CodeUndefined,
		diag.CodeTypeParameter,
		diag.CodeUndeclaredAssign,
		diag.CodeBreakOutsideLoop,
		diag.CodeOutsideFunction,
	} {
		if !codes[want] {
			t.Errorf("sandbox diagnostics missing code %s: %v", want, pub.Diagnostics)
		}
	}
}

func TestRenameAndPrepareRename(t *testing.T) {
	c, mainURI, _ := indexedServer(t)
	res := c.request(protocol.MethodTextDocumentPrepareRename, 1, positionParams(mainURI, 1, 5))
	var rng protocol.Range
	if err := protocol.Unmarshal(res, &rng); err != nil {
		t.Fatalf("decode prepare rename: %v", err)
	}
	if rng.Start.Line != 1 || rng.Start.Character != 4 || rng.End.Character != 7 {
		t.Errorf("prepare rename range = %+v", rng)
	}

	res = c.request(protocol.MethodTextDocumentRename, 2, map[string]any{
		"textDocument": map[string]any{"uri": string(mainURI)},
		"position":     map[string]any{"line": 1, "character": 5},
		"newName":      "sum",
	})
	var edit protocol.WorkspaceEdit
	if err := protocol.Unmarshal(res, &edit); err != nil {
		t.Fatalf("decode rename: %v", err)
	}
	edits := edit.Changes[mainURI]
	if len(edits) != 2 {
		t.Fatalf("rename edits = %+v", edits)
	}
	for _, e := range edits {
		if e.NewText != "sum" {
			t.Errorf("edit new text = %q", e.NewText)
		}
	}
}
