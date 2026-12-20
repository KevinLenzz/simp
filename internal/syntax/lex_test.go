package syntax

import (
	"maps"
	"slices"
	"testing"

	"simp/internal/diag"
)

func texts(toks []Token) []string {
	out := make([]string, len(toks))
	for i, t := range toks {
		out[i] = t.Text
	}
	return out
}

func TestTokens(t *testing.T) {
	const quoted = `"hi ${call("name")}"`
	const multi = `"""one
  |two
  |three"""`
	for _, tt := range []struct {
		src  string
		want []string
	}{
		{"// nothing\n (* docs *)", nil},
		{"(*docs*) a /* hide\n */ b", []string{"a", "\n", "b", "\n"}},
		{"\"one\n  |two\"", []string{"\"one\n  |two\"", "\n"}},
		{"a\r\n  b\n    c // x\n\n  d\ne\n", []string{"a", "\n", "INDENT", "b", "\n", "INDENT", "c", "\n", "DEDENT", "d", "\n", "DEDENT", "e", "\n"}},
		{"a\n  b\n    c", []string{"a", "\n", "INDENT", "b", "\n", "INDENT", "c", "\n", "DEDENT", "DEDENT"}},
		{"f(*args, **kwargs) /* x */ := [\n (1,\n 2), {\n}\n]\nx", []string{"f", "(", "*", "args", ",", "**", "kwargs", ")", ":=", "[", "(", "1", ",", "2", ")", ",", "{", "}", "]", "\n", "x", "\n"}},
		{"f := |x: 'a|\n  {\n x\n}\ng := ||\n{}", []string{"f", ":=", "|", "x", ":", "'a", "|", "{", "x", "}", "\n", "g", ":=", "|", "|", "{", "}", "\n"}},
		{"@tag $v 12.30 ... => == != >= <= <> -> ||", []string{"@tag", "$v", "12.30", "...", "=>", "==", "!=", ">=", "<=", "<>", "->", "|", "|", "\n"}},
		{"f(a, b \\\\ 1)", []string{"f", "(", "a", ",", "b", "\\\\", "1", ")", "\n"}},
		{quoted + " " + multi + " `//\nx`", []string{quoted, multi, "`//\nx`", "\n"}},
	} {
		toks, diags := Tokens(diag.NewSource("t.simp", tt.src))
		if len(diags) > 0 {
			t.Errorf("%q: unexpected diagnostics: %v", tt.src, diags)
		}
		if got := texts(toks); !slices.Equal(got, tt.want) {
			t.Errorf("%q: got %q want %q", tt.src, got, tt.want)
		}
	}
}

// Token positions must agree with the byte offsets they were taken from.
func TestTokenPositions(t *testing.T) {
	const src = "x := 1\n  y := \"two\"\n"
	source := diag.NewSource("t.simp", src)
	toks, diags := Tokens(source)
	if len(diags) > 0 {
		t.Fatal(diags)
	}
	for _, tok := range toks {
		if tok.Span.StartByte < 0 || tok.Span.EndByte > len(src) || tok.Span.EndByte < tok.Span.StartByte {
			t.Fatalf("token %q has invalid bytes %d..%d", tok.Text, tok.Span.StartByte, tok.Span.EndByte)
		}
		if want := source.Point(tok.Span.StartByte); want != tok.Span.Start {
			t.Errorf("token %q starts at %+v, want %+v", tok.Text, tok.Span.Start, want)
		}
		if want := source.Point(tok.Span.EndByte); want != tok.Span.End {
			t.Errorf("token %q ends at %+v, want %+v", tok.Text, tok.Span.End, want)
		}
	}
	byText := map[string]Token{}
	for _, tok := range toks {
		if _, ok := byText[tok.Text]; !ok {
			byText[tok.Text] = tok
		}
	}
	if got := byText[":="].Span.Start; got != (diag.Point{Row: 0, Column: 2}) {
		t.Errorf("first := at %+v", got)
	}
	if got := byText["\"two\""].Span; got.Start != (diag.Point{Row: 1, Column: 7}) || got.End != (diag.Point{Row: 1, Column: 12}) {
		t.Errorf("string literal span %+v", got)
	}
	if got := byText["INDENT"].Span.Start; got != (diag.Point{Row: 1, Column: 0}) {
		t.Errorf("INDENT at %+v", got)
	}
	if got := byText["y"].Span.Start; got != (diag.Point{Row: 1, Column: 2}) {
		t.Errorf("y at %+v", got)
	}
}

func TestTokenDocs(t *testing.T) {
	for _, tt := range []struct {
		src  string
		want map[int]string
	}{
		{"(* first *)\nfun a\n(*second*)\nfun b", map[int]string{0: "first", 3: "second"}},
		{"x\n  (* first\n  second *)\n  @a\n  @b(\n    fun\n  )\n  fun f", map[int]string{10: "first\n  second"}},
		{"(* *)\r\n@a fun f", map[int]string{1: ""}},
		{"x (* inline *)\nfun a\n(* same *) fun b", nil},
		{"(* stale *)\nx\nfun a\n(* detached *)\n\nfun b", nil},
		{"`\n(* raw *)\n`\nfun a\n\"\"\"\n(* quoted *)\n\"\"\"\nfun b", nil},
		{"/*\n(* hidden *)\n*/\nfun a", nil},
	} {
		toks, diags := Tokens(diag.NewSource("t.simp", tt.src))
		if len(diags) > 0 {
			t.Fatalf("%q: %v", tt.src, diags)
		}
		got := map[int]string{}
		for i, tok := range toks {
			if tok.HasDoc {
				got[i] = tok.Doc
				if tok.Text != "fun" {
					t.Errorf("%q: doc attached to %q", tt.src, tok.Text)
				}
			}
		}
		if !maps.Equal(got, tt.want) {
			t.Errorf("%q: docs %#v want %#v", tt.src, got, tt.want)
		}
	}
}

func TestTokenErrors(t *testing.T) {
	for _, tt := range []struct {
		src, code, message string
		line, char         uint32
	}{
		{"(]", diag.CodeMismatchedDelimiter, "expected ')' to close '(', found ']'", 0, 1},
		{"[", diag.CodeUnclosedDelimiter, "unclosed '[': missing ']'", 0, 0},
		{"}", diag.CodeUnexpectedCloser, "unexpected '}': no matching '{'", 0, 0},
		{"@", diag.CodeInvalidPrefix, "expected an identifier after '@'", 0, 0},
		{"a\n  b\n c", diag.CodeIndentation, "inconsistent indentation: width 1, expected one of [0 2]", 2, 0},
		{"/*", diag.CodeUnterminatedComment, `unterminated comment: missing "*/"`, 0, 0},
		{"(* docs", diag.CodeUnterminatedComment, `unterminated comment: missing "*)"`, 0, 0},
		{"`raw", diag.CodeUnterminatedString, "unterminated string: missing \"`\"", 0, 0},
		{`"oops`, diag.CodeUnterminatedString, `unterminated string: missing "\""`, 0, 0},
		{"\\", diag.CodeLex, `unexpected character "\\"`, 0, 0},
	} {
		t.Run(tt.src, func(t *testing.T) {
			toks, diags := Tokens(diag.NewSource("t.simp", tt.src))
			if toks != nil {
				t.Errorf("tokens returned with diagnostics: %q", texts(toks))
			}
			if len(diags) != 1 {
				t.Fatalf("got %d diagnostics, want 1: %v", len(diags), diags)
			}
			d := diags[0]
			if diag.CodeOf(d) != tt.code || diag.MessageOf(d) != tt.message {
				t.Errorf("got %s: %s", diag.CodeOf(d), diag.MessageOf(d))
			}
			if d.Range.Start.Line != tt.line || d.Range.Start.Character != tt.char {
				t.Errorf("range starts at %d:%d, want %d:%d", d.Range.Start.Line, d.Range.Start.Character, tt.line, tt.char)
			}
		})
	}
}

// Every misaligned line is reported, not only the first one.
func TestTokenErrorsCollect(t *testing.T) {
	_, diags := Tokens(diag.NewSource("t.simp", "a\n  b\n c\n  d\n e\n"))
	if len(diags) != 2 {
		t.Fatalf("got %d diagnostics, want 2: %v", len(diags), diags)
	}
	for i, want := range []uint32{2, 4} {
		if diags[i].Range.Start.Line != want {
			t.Errorf("diagnostic %d on line %d, want %d", i, diags[i].Range.Start.Line, want)
		}
	}
}
