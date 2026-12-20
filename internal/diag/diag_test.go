package diag

import (
	"bytes"
	"strings"
	"testing"

	"go.lsp.dev/protocol"
)

func TestRangeUsesUTF16Columns(t *testing.T) {
	// "界" is three bytes and one UTF-16 unit; "🙂" is four bytes and two units.
	src := NewSource("t.simp", "a := \"界🙂\"\nb := 1\n")
	span := src.Span(6, 13) // the literal including both quotes
	got := src.Range(span)
	if got.Start != (protocol.Position{Line: 0, Character: 6}) || got.End != (protocol.Position{Line: 0, Character: 9}) {
		t.Fatalf("range %+v", got)
	}
	if col := src.ByteColumn(0, 7); col != 9 {
		t.Fatalf("character 7 is byte %d, want 9", col)
	}
	if col := src.ByteColumn(0, 9); col != 13 {
		t.Fatalf("character 9 is byte %d, want 13", col)
	}
	if col := src.ByteColumn(1, 99); col != 6 {
		t.Fatalf("clamped column %d", col)
	}
}

func TestDiagnosticFields(t *testing.T) {
	src := NewSource("t.simp", "x := 1\n")
	d := Errorf(src, src.Span(0, 1), CodeUndefined, "undefined variable %q", "x")
	if d.Severity != protocol.DiagnosticSeverityError || CodeOf(d) != CodeUndefined || MessageOf(d) != `undefined variable "x"` {
		t.Fatalf("diagnostic %+v", d)
	}
	if d.Range.Start != (protocol.Position{Line: 0, Character: 0}) || d.Range.End != (protocol.Position{Line: 0, Character: 1}) {
		t.Fatalf("range %+v", d.Range)
	}
	if source, ok := d.Source.Get(); !ok || source != SourceName {
		t.Fatalf("source %v", d.Source)
	}
	d = WithRelated(d, src, src.Span(5, 6), "first declared here")
	if len(d.RelatedInformation) != 1 || d.RelatedInformation[0].Message != "first declared here" {
		t.Fatalf("related %+v", d.RelatedInformation)
	}
}

func TestListOrderAndErrors(t *testing.T) {
	src := NewSource("t.simp", "a\nb\nc\n")
	l := List{
		Warningf(src, src.Span(4, 5), CodeImport, "second"),
		Errorf(src, src.Span(2, 3), CodeUndefined, "first"),
		New(src, src.Span(2, 3), 0, CodeSyntax, "unset severity"),
	}
	l.Sort()
	if got := []string{MessageOf(l[0]), MessageOf(l[1]), MessageOf(l[2])}; got[0] != "unset severity" || got[1] != "first" || got[2] != "second" {
		t.Fatalf("order %q", got)
	}
	if !l.HasErrors() {
		t.Fatal("errors not detected")
	}
	if (List{Warningf(src, src.Span(0, 1), CodeImport, "w")}).HasErrors() {
		t.Fatal("warning counted as error")
	}
	err := &Error{Files: []*File{{Source: src, Diagnostics: l}}}
	if _, ok := AsError(err); !ok {
		t.Fatal("AsError failed")
	}
	if !strings.Contains(err.Error(), "t.simp:2:1: unset severity") {
		t.Fatalf("error text %q", err.Error())
	}
}

func TestRender(t *testing.T) {
	const text = "fun add(a, b)=\n    return a + total\nprint(add(1, 2))\n"
	src := NewSource("sum.simp", text)
	f := &File{Source: src, Diagnostics: List{
		Errorf(src, src.Span(strings.Index(text, "total"), strings.Index(text, "total")+5), CodeUndefined, `undefined variable "total"`),
		Warningf(src, src.Span(strings.LastIndex(text, ")"), len(text)-1), CodeImport, "unused result"),
	}}
	var buf bytes.Buffer
	NewRenderer(&buf).RenderFile(f)
	want := `error[undefined-variable]: undefined variable "total"
  --> sum.simp:2:16
   |
 2 |     return a + total
   |                ~~~~~ undefined variable "total"

warning[import]: unused result
  --> sum.simp:3:16
   |
 3 | print(add(1, 2))
   |                ~ unused result
`
	if buf.String() != want {
		t.Fatalf("rendered:\n%s\nwant:\n%s", buf.String(), want)
	}
}

func TestRenderTabsAndMultiline(t *testing.T) {
	const text = "if ok:\n\tx := [\n\t\t1,\n\t\t2]\n"
	src := NewSource("t.simp", text)
	start := strings.Index(text, "[")
	f := &File{Source: src, Diagnostics: List{Errorf(src, src.Span(start, start+len("[\n\t\t1,\n\t\t2]")), CodeSyntax, "list is not allowed here")}}
	var buf bytes.Buffer
	NewRenderer(&buf).RenderFile(f)
	got := buf.String()
	for _, want := range []string{
		"error[syntax]: list is not allowed here\n  --> t.simp:2:7\n",
		" 2 |     x := [\n   |          ~\n",
		" 3 |         1,\n   | ~~~~~~~~~~\n",
		" 4 |         2]\n   | ~~~~~~~~~~ list is not allowed here\n",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("missing %q in:\n%s", want, got)
		}
	}
}

func TestRenderRelatedInformation(t *testing.T) {
	const text = "mod M:\n    $secret := 1\n    x := $secret\n"
	src := NewSource("r.simp", text)
	use := strings.LastIndex(text, "$secret")
	decl := strings.Index(text, "$secret")
	d := Errorf(src, src.Span(use, use+len("$secret")), CodePrivateAccess, "module member is private")
	d = WithRelated(d, src, src.Span(decl, decl+len("$secret")), "declared private here")
	var buf bytes.Buffer
	NewRenderer(&buf).RenderFile(&File{Source: src, Diagnostics: List{d}})
	got := buf.String()
	if !strings.Contains(got, "= declared private here (r.simp:2:5)") {
		t.Errorf("related note missing:\n%s", got)
	}
}

func TestRenderError(t *testing.T) {
	var buf bytes.Buffer
	r := NewRenderer(&buf)
	if r.RenderError(errString("plain")) {
		t.Fatal("plain error rendered")
	}
	if buf.Len() != 0 {
		t.Fatalf("wrote %q", buf.String())
	}
	src := NewSource("t.simp", "x\n")
	if !r.RenderError(&Error{Files: []*File{{Source: src, Diagnostics: List{Errorf(src, src.Span(0, 1), CodeSyntax, "bad")}}}}) {
		t.Fatal("diagnostics error not rendered")
	}
	if !strings.Contains(buf.String(), "error[syntax]: bad") {
		t.Fatalf("output %q", buf.String())
	}
}

type errString string

func (e errString) Error() string { return string(e) }
