package check

import (
	"fmt"
	"strings"
	"testing"

	"simp/internal/ast"
	"simp/internal/diag"
)

// ---- fixtures ----

// The canvas is a block of blank lines. Every span a test builds lies inside
// it, so the range of a diagnostic is the row and the byte column of its span.
const (
	canvasRows = 60
	canvasCols = 100
)

func canvas() *diag.Source {
	var b strings.Builder
	for i := 0; i < canvasRows; i++ {
		b.WriteString(strings.Repeat(" ", canvasCols))
		b.WriteByte('\n')
	}
	return diag.NewSource("t.simp", b.String())
}

// sp builds a one line span that starts at a row and a byte column and is n
// bytes long.
func sp(row, col, n int) diag.Span {
	return diag.Span{
		Start:     diag.Point{Row: uint32(row), Column: uint32(col)},
		End:       diag.Point{Row: uint32(row), Column: uint32(col + n)},
		StartByte: row*canvasCols + col,
		EndByte:   row*canvasCols + col + n,
	}
}

func fileOf(stmts ...ast.Stmt) *ast.File {
	return &ast.File{Base: ast.Base{S: sp(0, 0, 1)}, Stmts: stmts}
}

// fileWith builds a unit whose first statements declare names, so that a case
// can use them without declaring them itself. The declarations live on row 0,
// which no case reports on.
func fileWith(names []string, stmts ...ast.Stmt) *ast.File {
	decls := make([]ast.Stmt, 0, len(names))
	for i, name := range names {
		decls = append(decls, decl(0, i*20, name, number(0, i*20+len(name)+3, "1")))
	}
	return fileOf(append(decls, stmts...)...)
}

// ---- expressions ----

func ident(row, col int, name string) *ast.Ident {
	return &ast.Ident{ExprBase: ast.ExprAt(sp(row, col, len(name))), Name: name}
}

func number(row, col int, text string) *ast.Number {
	return &ast.Number{ExprBase: ast.ExprAt(sp(row, col, len(text))), Text: text}
}

func boolean(row, col int) *ast.Bool {
	return &ast.Bool{ExprBase: ast.ExprAt(sp(row, col, 4)), Value: true}
}

// str is a string literal without interpolation.
func str(row, col int, text string) *ast.Str {
	s := sp(row, col, len(text)+2)
	return &ast.Str{ExprBase: ast.ExprAt(s), Parts: []ast.StrPart{{Base: ast.Base{S: s}, Text: text}}}
}

// interp is a string literal with one interpolated expression.
func interp(row, col int, text string, e ast.Expr) *ast.Str {
	s := sp(row, col, len(text)+2)
	return &ast.Str{
		ExprBase: ast.ExprAt(s),
		Parts: []ast.StrPart{
			{Base: ast.Base{S: s}, Text: text},
			{Base: ast.Base{S: spanOf(e)}, Expr: e},
		},
	}
}

func argsOf(exprs ...ast.Expr) []ast.Arg {
	args := make([]ast.Arg, 0, len(exprs))
	for _, e := range exprs {
		args = append(args, ast.Arg{Base: ast.Base{S: spanOf(e)}, Kind: ast.ArgPos, Value: e})
	}
	return args
}

// cover is the span from the start of a to the end of b.
func cover(a, b ast.Node) diag.Span { return diag.Between(a.Span(), b.Span()) }

func callOf(fn ast.Expr, args ...ast.Expr) *ast.Call {
	end := fn
	if len(args) > 0 {
		end = args[len(args)-1]
	}
	return &ast.Call{ExprBase: ast.ExprAt(cover(fn, end)), Fn: fn, Args: argsOf(args...)}
}

func dotCallAt(s diag.Span, recv ast.Expr, name string, args ...ast.Expr) *ast.DotCall {
	return &ast.DotCall{ExprBase: ast.ExprAt(s), Recv: recv, Name: name, Args: argsOf(args...)}
}

func fieldAt(s diag.Span, recv ast.Expr, name string) *ast.Field {
	return &ast.Field{ExprBase: ast.ExprAt(s), Recv: recv, Name: name}
}

func indexOf(recv, key ast.Expr) *ast.Index {
	return &ast.Index{ExprBase: ast.ExprAt(cover(recv, key)), Recv: recv, Key: key}
}

func receiveAt(s diag.Span, ch ast.Expr) *ast.Receive {
	return &ast.Receive{ExprBase: ast.ExprAt(s), Ch: ch}
}

func propagateAt(s diag.Span, x ast.Expr) *ast.Propagate {
	return &ast.Propagate{ExprBase: ast.ExprAt(s), X: x}
}

func closureOf(params ast.Params, body ...ast.Stmt) *ast.Closure {
	s := sp(0, 0, 1)
	if len(body) > 0 {
		s = cover(body[0], body[len(body)-1])
	}
	return &ast.Closure{ExprBase: ast.ExprAt(s), Params: params, Body: body}
}

// ---- patterns ----

func pvar(row, col int, name string) *ast.PVar {
	return &ast.PVar{PatternBase: ast.PatternAt(sp(row, col, len(name))), Name: name}
}

// typedPVar is a pattern variable with an annotation at its own position.
func typedPVar(row, col int, name, typ string, typeRow, typeCol int) *ast.PVar {
	return &ast.PVar{
		PatternBase: ast.PatternAt(sp(row, col, len(name))),
		Name:        name,
		Type:        typ,
		TypeSpan:    sp(typeRow, typeCol, len(typ)),
	}
}

func pwild(row, col int) *ast.PWild {
	return &ast.PWild{PatternBase: ast.PatternAt(sp(row, col, 1))}
}

func pseq(row, col int, items ...ast.Pattern) *ast.PSeq {
	return &ast.PSeq{PatternBase: ast.PatternAt(sp(row, col, 1)), Kind: "Tuple", Items: items}
}

func paramsOf(items ...ast.Pattern) ast.Params {
	return ast.Params{Base: ast.Base{S: sp(0, 0, 1)}, Items: items}
}

// ---- statements ----

func exprStmt(x ast.Expr) *ast.ExprStmt {
	return &ast.ExprStmt{StmtBase: ast.StmtAt(spanOf(x)), X: x}
}

func decl(row, col int, name string, value ast.Expr) *ast.Decl {
	return &ast.Decl{
		StmtBase: ast.StmtAt(sp(row, col, len(name))),
		Name:     name,
		NameSpan: sp(row, col, len(name)),
		Value:    value,
	}
}

// typedDecl is a declaration whose annotation has its own position.
func typedDecl(row, col int, name, typ string, typeRow, typeCol int, value ast.Expr) *ast.Decl {
	d := decl(row, col, name, value)
	d.Type = typ
	d.TypeSpan = sp(typeRow, typeCol, len(typ))
	return d
}

func assignAt(s diag.Span, target ast.Target, value ast.Expr) *ast.Assign {
	return &ast.Assign{StmtBase: ast.StmtAt(s), Target: target, Value: value}
}

func tident(row, col int, name string) *ast.TIdent {
	return &ast.TIdent{TargetBase: ast.TargetAt(sp(row, col, len(name))), Name: name}
}

func tfieldOf(recv ast.Target, name string) *ast.TField {
	return &ast.TField{TargetBase: ast.TargetAt(cover(recv, recv)), Recv: recv, Name: name}
}

func tindexOf(recv ast.Target, key ast.Expr) *ast.TIndex {
	return &ast.TIndex{TargetBase: ast.TargetAt(cover(recv, key)), Recv: recv, Key: key}
}

func clauseAt(row, col int, params ast.Params, body ...ast.Stmt) ast.Clause {
	return ast.Clause{Base: ast.Base{S: sp(row, col, 1)}, Params: params, Body: body}
}

func funAt(row, col int, name string, clauses ...ast.Clause) *ast.Fun {
	s := sp(row, col, len(name))
	return &ast.Fun{StmtBase: ast.StmtAt(s), Name: name, NameSpan: s, Clauses: clauses}
}

func opAt(row, col int, name string, clauses ...ast.Clause) *ast.Fun {
	f := funAt(row, col, name, clauses...)
	f.IsOp = true
	return f
}

func modAt(row, col int, name string, body ...ast.Stmt) *ast.Mod {
	s := sp(row, col, len(name))
	return &ast.Mod{StmtBase: ast.StmtAt(s), Name: name, NameSpan: s, Body: body}
}

func useItemAt(row, col int, name string) ast.UseItem {
	return ast.UseItem{Base: ast.Base{S: sp(row, col, len(name))}, Name: name}
}

func useOf(root ast.UseItem) *ast.Use {
	return &ast.Use{StmtBase: ast.StmtAt(root.Span()), Root: root}
}

func returnAt(s diag.Span, value ast.Expr) *ast.Return {
	return &ast.Return{StmtBase: ast.StmtAt(s), Value: value}
}

func yieldAt(s diag.Span, value ast.Expr) *ast.Yield {
	return &ast.Yield{StmtBase: ast.StmtAt(s), Value: value}
}

func breakAt(s diag.Span) *ast.Break {
	return &ast.Break{StmtBase: ast.StmtAt(s)}
}

func breakLabelAt(s, label diag.Span, name string) *ast.Break {
	return &ast.Break{StmtBase: ast.StmtAt(s), Label: name, LabelSpan: label}
}

func labeledAt(row, col int, name string, body ...ast.Stmt) *ast.Labeled {
	s := sp(row, col, len(name))
	return &ast.Labeled{StmtBase: ast.StmtAt(s), Name: name, NameSpan: s, Body: body}
}

func whileAt(s diag.Span, cond ast.Expr, body ...ast.Stmt) *ast.While {
	return &ast.While{StmtBase: ast.StmtAt(s), Cond: cond, Body: body}
}

func loopAt(s diag.Span, body ...ast.Stmt) *ast.Loop {
	return &ast.Loop{StmtBase: ast.StmtAt(s), Body: body}
}

func forAt(s diag.Span, pattern ast.Pattern, iter ast.Expr, body ...ast.Stmt) *ast.For {
	return &ast.For{StmtBase: ast.StmtAt(s), Pattern: pattern, Iter: iter, Body: body}
}

func ifAt(s diag.Span, cond ast.Expr, then ...ast.Stmt) *ast.If {
	return &ast.If{StmtBase: ast.StmtAt(s), Cond: cond, Then: then}
}

func sendAt(s diag.Span, ch, value ast.Expr) *ast.Send {
	return &ast.Send{StmtBase: ast.StmtAt(s), Ch: ch, Value: value}
}

func selectAt(s diag.Span) *ast.Select {
	return &ast.Select{StmtBase: ast.StmtAt(s)}
}

func destructureAt(s diag.Span, pattern ast.Pattern, value ast.Expr) *ast.Destructure {
	return &ast.Destructure{StmtBase: ast.StmtAt(s), Pattern: pattern, Value: value}
}

func matchAt(s diag.Span, subject ast.Expr, arms ...ast.MatchArm) *ast.Match {
	return &ast.Match{StmtBase: ast.StmtAt(s), Subjects: []ast.Expr{subject}, Arms: arms}
}

// ---- checking ----

// want is one expected diagnostic: its code, its message and where it starts.
type want struct {
	code string
	msg  string
	row  int
	col  int
}

func checkFile(t *testing.T, file *ast.File, env Env) (*Checker, *Result) {
	t.Helper()
	c := New(canvas(), env)
	res := c.Check(file)
	if res == nil {
		t.Fatal("Check returned no result")
	}
	if res.Interface == nil {
		t.Fatal("Check returned no interface")
	}
	errors := 0
	for _, d := range c.Diagnostics {
		if d.Severity == 0 || d.Severity == 1 {
			errors++
		}
	}
	if len(res.Errors) != errors {
		t.Errorf("result lists %d error spans, checker recorded %d error diagnostics (%d total)", len(res.Errors), errors, len(c.Diagnostics))
	}
	return c, res
}

// errorDiagnostics keeps the blocking diagnostics of a list.
func errorDiagnostics(list diag.List) diag.List {
	var out diag.List
	for _, d := range list {
		if d.Severity == 0 || d.Severity == 1 {
			out = append(out, d)
		}
	}
	return out
}

// assertDiags compares the error diagnostics of a check with what a test expects.
func assertDiags(t *testing.T, c *Checker, want []want) {
	t.Helper()
	got := errorDiagnostics(c.Diagnostics)
	if len(got) != len(want) {
		t.Fatalf("got %d diagnostics, want %d:\n%s", len(got), len(want), dumpDiags(got))
	}
	for i, w := range want {
		d := got[i]
		if code := diag.CodeOf(d); code != w.code {
			t.Errorf("diagnostic %d: code %q, want %q", i, code, w.code)
		}
		if msg := diag.MessageOf(d); msg != w.msg {
			t.Errorf("diagnostic %d: message %q, want %q", i, msg, w.msg)
		}
		if int(d.Range.Start.Line) != w.row || int(d.Range.Start.Character) != w.col {
			t.Errorf("diagnostic %d: starts at %d:%d, want %d:%d",
				i, d.Range.Start.Line, d.Range.Start.Character, w.row, w.col)
		}
		if d.Severity != 1 {
			t.Errorf("diagnostic %d: severity %d, want an error", i, d.Severity)
		}
	}
}

func dumpDiags(list diag.List) string {
	var b strings.Builder
	for _, d := range list {
		fmt.Fprintf(&b, "  %d:%d %s %s\n", d.Range.Start.Line, d.Range.Start.Character, diag.CodeOf(d), diag.MessageOf(d))
	}
	return b.String()
}

// table runs one case per rule table entry.
func table(t *testing.T, cases []struct {
	name string
	file *ast.File
	env  Env
	want []want
}) {
	t.Helper()
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c, _ := checkFile(t, tc.file, tc.env)
			assertDiags(t, c, tc.want)
		})
	}
}

// ---- names ----

func TestUndefined(t *testing.T) {
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "unknown name",
			file: fileOf(exprStmt(ident(1, 4, "nope"))),
			want: []want{{diag.CodeUndefined, `undefined variable "nope"`, 1, 4}},
		},
		{
			name: "runtime builtin",
			file: fileOf(exprStmt(ident(1, 4, "print"))),
			want: nil,
		},
		{
			name: "runtime module",
			file: fileOf(exprStmt(ident(1, 4, "C"))),
			want: nil,
		},
		{
			name: "declared before use",
			file: fileOf(decl(1, 0, "x", number(1, 5, "1")), exprStmt(ident(2, 4, "x"))),
			want: nil,
		},
		{
			name: "no hoisting",
			file: fileOf(exprStmt(ident(1, 4, "x")), decl(2, 0, "x", number(2, 5, "1"))),
			want: []want{{diag.CodeUndefined, `undefined variable "x"`, 1, 4}},
		},
		{
			name: "a function sees its own name",
			file: fileOf(funAt(1, 0, "f", clauseAt(1, 2, paramsOf(), exprStmt(callOf(ident(1, 10, "f")))))),
			want: nil,
		},
		{
			name: "a function does not see a later one",
			file: fileOf(
				funAt(1, 0, "f", clauseAt(1, 2, paramsOf(), exprStmt(ident(1, 10, "g")))),
				funAt(2, 0, "g", clauseAt(2, 2, paramsOf())),
			),
			want: []want{{diag.CodeUndefined, `undefined variable "g"`, 1, 10}},
		},
		{
			name: "an import alias",
			file: fileOf(exprStmt(ident(1, 4, "Dep"))),
			env:  Env{Imports: map[string]Import{"Dep": {Opaque: true}}},
			want: nil,
		},
		{
			name: "an own builtin set",
			file: fileOf(exprStmt(ident(1, 4, "print"))),
			env:  Env{Builtins: map[string]bool{"emit": true}},
			want: []want{{diag.CodeUndefined, `undefined variable "print"`, 1, 4}},
		},
		{
			name: "every unknown name is reported",
			file: fileOf(exprStmt(ident(1, 0, "a")), exprStmt(ident(2, 0, "b"))),
			want: []want{
				{diag.CodeUndefined, `undefined variable "a"`, 1, 0},
				{diag.CodeUndefined, `undefined variable "b"`, 2, 0},
			},
		},
	})
}

func TestUndeclaredAssign(t *testing.T) {
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "plain target",
			file: fileOf(assignAt(sp(1, 0, 6), tident(1, 0, "x"), number(1, 4, "1"))),
			want: []want{{diag.CodeUndeclaredAssign, `undeclared variable "x"; declare with :=`, 1, 0}},
		},
		{
			name: "index chain",
			file: fileOf(assignAt(sp(1, 0, 9), tindexOf(tident(1, 0, "x"), number(1, 2, "0")), number(1, 7, "1"))),
			want: []want{{diag.CodeUndeclaredAssign, `undeclared variable "x"; declare with :=`, 1, 0}},
		},
		{
			name: "field chain",
			file: fileOf(assignAt(sp(1, 0, 9), tfieldOf(tident(1, 0, "x"), "y"), number(1, 7, "1"))),
			want: []want{{diag.CodeUndeclaredAssign, `undeclared variable "x"; declare with :=`, 1, 0}},
		},
		{
			name: "declared target",
			file: fileOf(
				decl(1, 0, "x", number(1, 5, "1")),
				assignAt(sp(2, 0, 6), tident(2, 0, "x"), number(2, 4, "2")),
			),
			want: nil,
		},
		{
			name: "a builtin is not a declaration",
			file: fileOf(assignAt(sp(1, 0, 10), tident(1, 0, "print"), number(1, 8, "1"))),
			want: []want{{diag.CodeUndeclaredAssign, `undeclared variable "print"; declare with :=`, 1, 0}},
		},
		{
			name: "the key of an index chain is checked",
			file: fileOf(
				decl(1, 0, "x", number(1, 5, "1")),
				assignAt(sp(2, 0, 9), tindexOf(tident(2, 0, "x"), ident(2, 2, "k")), number(2, 7, "1")),
			),
			want: []want{{diag.CodeUndefined, `undefined variable "k"`, 2, 2}},
		},
	})
}

// ---- declarations and scopes ----

func TestDeclarationOrder(t *testing.T) {
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "the decorator of a declaration runs before the name exists",
			file: fileOf(&ast.Decl{
				StmtBase:   ast.StmtAt(sp(1, 0, 12)),
				Name:       "x",
				NameSpan:   sp(1, 8, 1),
				Value:      number(1, 11, "1"),
				Decorators: []ast.Expr{ident(1, 0, "x")},
			}),
			want: []want{{diag.CodeUndefined, `undefined variable "x"`, 1, 0}},
		},
		{
			name: "the decorator of a function sees the function",
			file: fileOf(&ast.Fun{
				StmtBase:   ast.StmtAt(sp(1, 0, 12)),
				Name:       "f",
				NameSpan:   sp(1, 5, 1),
				Clauses:    []ast.Clause{clauseAt(1, 8, paramsOf())},
				Decorators: []ast.Expr{ident(1, 0, "f")},
			}),
			want: nil,
		},
		{
			name: "a decorator call is checked",
			file: fileOf(&ast.Fun{
				StmtBase:   ast.StmtAt(sp(1, 0, 20)),
				Name:       "f",
				NameSpan:   sp(1, 5, 1),
				Clauses:    []ast.Clause{clauseAt(1, 8, paramsOf())},
				Decorators: []ast.Expr{callOf(ident(1, 0, "deco"), ident(1, 5, "arg"))},
			}),
			want: []want{
				{diag.CodeUndefined, `undefined variable "deco"`, 1, 0},
				{diag.CodeUndefined, `undefined variable "arg"`, 1, 5},
			},
		},
		{
			name: "the value of a declaration is checked before the name exists",
			file: fileOf(decl(1, 0, "x", ident(1, 5, "x"))),
			want: []want{{diag.CodeUndefined, `undefined variable "x"`, 1, 5}},
		},
		{
			name: "a destructuring declaration binds after its value",
			file: fileOf(
				destructureAt(sp(1, 0, 10), pseq(1, 0, pvar(1, 0, "a"), pvar(1, 3, "b")), ident(1, 8, "a")),
				exprStmt(ident(2, 0, "b")),
			),
			want: []want{{diag.CodeUndefined, `undefined variable "a"`, 1, 8}},
		},
	})
}

func TestScopes(t *testing.T) {
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "a block scope ends with its block",
			file: fileOf(
				ifAt(sp(1, 0, 10), boolean(1, 3), decl(2, 4, "x", number(2, 9, "1"))),
				exprStmt(ident(3, 0, "x")),
			),
			want: []want{{diag.CodeUndefined, `undefined variable "x"`, 3, 0}},
		},
		{
			name: "an inner declaration shadows an outer one",
			file: fileOf(
				decl(1, 0, "x", number(1, 5, "1")),
				ifAt(sp(2, 0, 10), boolean(2, 3),
					decl(3, 4, "x", number(3, 9, "2")),
					exprStmt(ident(4, 4, "x")),
				),
				exprStmt(ident(5, 0, "x")),
			),
			want: nil,
		},
		{
			name: "the condition does not see what its block declares",
			file: fileOf(ifAt(sp(1, 0, 10), ident(1, 3, "cond"),
				decl(2, 4, "cond", number(2, 11, "1")),
				exprStmt(ident(3, 4, "cond")),
			)),
			want: []want{{diag.CodeUndefined, `undefined variable "cond"`, 1, 3}},
		},
		{
			name: "a clause binds its parameters first",
			file: fileOf(funAt(1, 0, "f", clauseAt(1, 2, paramsOf(pvar(1, 2, "a")),
				exprStmt(ident(2, 4, "a"))))),
			want: nil,
		},
		{
			name: "a guard sees the parameters",
			file: fileOf(&ast.Fun{
				StmtBase: ast.StmtAt(sp(1, 0, 3)),
				Name:     "f",
				NameSpan: sp(1, 0, 1),
				Clauses: []ast.Clause{{
					Base:   ast.Base{S: sp(1, 2, 1)},
					Params: paramsOf(pvar(1, 2, "a")),
					Guard:  ident(1, 6, "a"),
					Body:   []ast.Stmt{exprStmt(ident(2, 4, "a"))},
				}},
			}),
			want: nil,
		},
		{
			name: "a parameter does not outlive its clause",
			file: fileOf(
				funAt(1, 0, "f", clauseAt(1, 2, paramsOf(pvar(1, 2, "a")))),
				exprStmt(ident(2, 0, "a")),
			),
			want: []want{{diag.CodeUndefined, `undefined variable "a"`, 2, 0}},
		},
		{
			name: "each clause has its own parameters",
			file: fileOf(funAt(1, 0, "f",
				clauseAt(1, 2, paramsOf(pvar(1, 2, "a")), exprStmt(ident(2, 4, "a"))),
				clauseAt(3, 2, paramsOf(pvar(3, 2, "b")), exprStmt(ident(4, 4, "a"))),
			)),
			want: []want{{diag.CodeUndefined, `undefined variable "a"`, 4, 4}},
		},
		{
			name: "a closure binds its parameters",
			file: fileOf(exprStmt(closureOf(paramsOf(pvar(1, 0, "a")), exprStmt(ident(2, 4, "a"))))),
			want: nil,
		},
		{
			name: "a closure parameter does not leak",
			file: fileOf(
				exprStmt(closureOf(paramsOf(pvar(1, 0, "a")))),
				exprStmt(ident(2, 0, "a")),
			),
			want: []want{{diag.CodeUndefined, `undefined variable "a"`, 2, 0}},
		},
		{
			name: "a module body has its own scope",
			file: fileOf(
				modAt(1, 0, "M", decl(2, 4, "x", number(2, 9, "1"))),
				exprStmt(ident(3, 0, "x")),
			),
			want: []want{{diag.CodeUndefined, `undefined variable "x"`, 3, 0}},
		},
		{
			name: "a module body sees the enclosing scope",
			file: fileOf(
				decl(1, 0, "x", number(1, 5, "1")),
				modAt(2, 0, "M", exprStmt(ident(3, 4, "x"))),
			),
			want: nil,
		},
		{
			name: "a loop binds its pattern in the loop scope",
			file: fileWith([]string{"xs"},
				forAt(sp(1, 0, 10), pvar(1, 4, "i"), ident(1, 9, "xs"), exprStmt(ident(2, 4, "i"))),
				exprStmt(ident(3, 0, "i")),
			),
			want: []want{{diag.CodeUndefined, `undefined variable "i"`, 3, 0}},
		},
		{
			name: "the iterable is evaluated outside the pattern scope",
			file: fileOf(forAt(sp(1, 0, 10), pvar(1, 4, "x"), ident(1, 9, "x"))),
			want: []want{{diag.CodeUndefined, `undefined variable "x"`, 1, 9}},
		},
		{
			name: "a match arm binds its pattern",
			file: fileWith([]string{"v"}, matchAt(sp(1, 0, 10), ident(1, 6, "v"),
				ast.MatchArm{Base: ast.Base{S: sp(2, 4, 1)}, Pattern: pvar(2, 4, "x"), Body: []ast.Stmt{exprStmt(ident(3, 8, "x"))}},
				ast.MatchArm{Base: ast.Base{S: sp(4, 4, 1)}, Pattern: pvar(4, 4, "y"), Body: []ast.Stmt{exprStmt(ident(5, 8, "x"))}},
			)),
			want: []want{{diag.CodeUndefined, `undefined variable "x"`, 5, 8}},
		},
		{
			name: "a select case binds its received value",
			file: fileWith([]string{"ch"}, &ast.Select{
				StmtBase: ast.StmtAt(sp(1, 0, 6)),
				Cases: []ast.SelectCase{{
					Base:        ast.Base{S: sp(2, 4, 1)},
					Recv:        true,
					Binding:     "n",
					BindingSpan: sp(2, 4, 1),
					Ch:          ident(2, 10, "ch"),
					Body:        []ast.Stmt{exprStmt(ident(3, 8, "n"))},
				}},
			}),
			want: nil,
		},
		{
			name: "a select header is evaluated outside the case scope",
			file: fileOf(&ast.Select{
				StmtBase: ast.StmtAt(sp(1, 0, 6)),
				Cases: []ast.SelectCase{{
					Base:        ast.Base{S: sp(2, 4, 1)},
					Recv:        true,
					Binding:     "n",
					BindingSpan: sp(2, 4, 1),
					Ch:          ident(2, 10, "n"),
					Body:        []ast.Stmt{exprStmt(ident(3, 8, "n"))},
				}},
			}),
			want: []want{{diag.CodeUndefined, `undefined variable "n"`, 2, 10}},
		},
		{
			name: "a labelled block has its own scope",
			file: fileOf(
				labeledAt(1, 0, "outer", decl(2, 4, "x", number(2, 9, "1"))),
				exprStmt(ident(3, 0, "x")),
			),
			want: []want{{diag.CodeUndefined, `undefined variable "x"`, 3, 0}},
		},
		{
			name: "an import binds in the scope of the use",
			file: fileOf(
				ifAt(sp(1, 0, 10), boolean(1, 3), useOf(func() ast.UseItem {
					root := useItemAt(2, 4, "Dep")
					next := useItemAt(2, 8, "pub")
					root.Next = &next
					return root
				}())),
				exprStmt(ident(3, 0, "pub")),
			),
			env: Env{Imports: map[string]Import{"Dep": {Iface: &Interface{Members: map[string]*Symbol{
				"pub": {Name: "pub", Kind: KindValue},
			}}}}},
			want: []want{{diag.CodeUndefined, `undefined variable "pub"`, 3, 0}},
		},
	})
}

func TestPatternBinding(t *testing.T) {
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "a wildcard binds nothing",
			file: fileOf(
				destructureAt(sp(1, 0, 8), pwild(1, 0), number(1, 6, "1")),
				exprStmt(ident(2, 0, "_")),
			),
			want: []want{{diag.CodeUndefined, `undefined variable "_"`, 2, 0}},
		},
		{
			name: "a repeated variable is an equality constraint",
			file: fileOf(
				destructureAt(sp(1, 0, 12), pseq(1, 0, pvar(1, 0, "a"), pvar(1, 3, "a")), number(1, 9, "1")),
				exprStmt(ident(2, 0, "a")),
			),
			want: nil,
		},
		{
			name: "a repeated parameter is an equality constraint",
			file: fileOf(funAt(1, 0, "f", clauseAt(1, 2,
				paramsOf(pvar(1, 2, "a"), pvar(1, 4, "a")),
				exprStmt(ident(2, 4, "a")),
			))),
			want: nil,
		},
		{
			name: "a pinned name is a reference",
			file: fileOf(destructureAt(sp(1, 0, 12), &ast.PLit{
				PatternBase: ast.PatternAt(sp(1, 0, 2)),
				Value:       ident(1, 1, "pin"),
			}, number(1, 9, "1"))),
			want: []want{{diag.CodeUndefined, `undefined variable "pin"`, 1, 1}},
		},
		{
			name: "a pattern variable binds in the construct scope",
			file: fileWith([]string{"xs"}, forAt(sp(1, 0, 10), pseq(1, 4, pvar(1, 4, "a"), pvar(1, 6, "b")),
				ident(1, 11, "xs"), exprStmt(ident(2, 4, "b")))),
			want: nil,
		},
	})
}

// ---- names and modules ----

func TestNameCase(t *testing.T) {
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "uppercase function name",
			file: fileOf(funAt(1, 4, "Bad", clauseAt(1, 8, paramsOf()))),
			want: []want{{diag.CodeNameCase, `expected lowercase function name, got "Bad"`, 1, 4}},
		},
		{
			name: "private function name",
			file: fileOf(funAt(1, 4, "$helper", clauseAt(1, 12, paramsOf()))),
			want: []want{{diag.CodeNameCase, `expected lowercase function name, got "$helper"`, 1, 4}},
		},
		{
			name: "underscore function name",
			file: fileOf(funAt(1, 4, "_f", clauseAt(1, 7, paramsOf()))),
			want: []want{{diag.CodeNameCase, `expected lowercase function name, got "_f"`, 1, 4}},
		},
		{
			name: "lowercase function name",
			file: fileOf(funAt(1, 4, "good", clauseAt(1, 9, paramsOf()))),
			want: nil,
		},
		{
			name: "an operator is exempt",
			file: fileOf(opAt(1, 4, "+", clauseAt(1, 7, paramsOf()))),
			want: nil,
		},
		{
			name: "lowercase module name",
			file: fileOf(modAt(1, 4, "mod", decl(2, 4, "x", number(2, 9, "1")))),
			want: []want{{diag.CodeNameCase, `expected uppercase or private module name, got "mod"`, 1, 4}},
		},
		{
			name: "module name with a digit first",
			file: fileOf(modAt(1, 4, "1M")),
			want: []want{{diag.CodeNameCase, `expected uppercase or private module name, got "1M"`, 1, 4}},
		},
		{
			name: "private module without a letter",
			file: fileOf(modAt(1, 4, "$1")),
			want: []want{{diag.CodeNameCase, `expected uppercase or private module name, got "$1"`, 1, 4}},
		},
		{
			name: "uppercase module name",
			file: fileOf(modAt(1, 4, "M2", decl(2, 4, "x", number(2, 9, "1")))),
			want: nil,
		},
		{
			name: "private module name",
			file: fileOf(modAt(1, 4, "$internal", decl(2, 4, "x", number(2, 9, "1")))),
			want: nil,
		},
		{
			name: "a function name inside a module",
			file: fileOf(modAt(1, 0, "M", funAt(2, 4, "Bad", clauseAt(2, 8, paramsOf())))),
			want: []want{{diag.CodeNameCase, `expected lowercase function name, got "Bad"`, 2, 4}},
		},
	})
}

// moduleFile is a unit that declares M with a public and a private member.
func moduleFile(extra ...ast.Stmt) *ast.File {
	stmts := []ast.Stmt{
		modAt(1, 0, "M",
			decl(2, 4, "pub", number(2, 10, "1")),
			decl(3, 4, "$priv", number(3, 12, "2")),
			funAt(4, 4, "run", clauseAt(4, 8, paramsOf())),
			modAt(5, 4, "Inner", decl(6, 8, "deep", number(6, 15, "3"))),
		),
	}
	return fileOf(append(stmts, extra...)...)
}

func TestUse(t *testing.T) {
	known := Import{Iface: &Interface{Members: map[string]*Symbol{
		"pub":  {Name: "pub", Kind: KindValue},
		"$sec": {Name: "$sec", Kind: KindValue, Private: true},
		"Sub":  {Name: "Sub", Kind: KindModule, Members: map[string]*Symbol{"leaf": {Name: "leaf", Kind: KindFunc}}},
	}}}
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "unknown module",
			file: fileOf(useOf(useItemAt(1, 4, "Nope"))),
			want: []want{{diag.CodeUnknownModule, `unknown module "Nope"`, 1, 4}},
		},
		{
			name: "the root is not a module",
			file: fileOf(decl(1, 0, "x", number(1, 5, "1")), useOf(useItemAt(2, 4, "x"))),
			want: []want{{diag.CodeUnknownModule, `unknown module "x"`, 2, 4}},
		},
		{
			name: "a declared module",
			file: moduleFile(useOf(useItemAt(7, 4, "M")), exprStmt(ident(8, 4, "M"))),
			want: nil,
		},
		{
			name: "a named member of a declared module",
			file: moduleFile(useOf(func() ast.UseItem {
				root := useItemAt(7, 4, "M")
				next := useItemAt(7, 6, "pub")
				root.Next = &next
				return root
			}()), exprStmt(ident(8, 4, "pub"))),
			want: nil,
		},
		{
			name: "an unknown member",
			file: moduleFile(useOf(func() ast.UseItem {
				root := useItemAt(7, 4, "M")
				next := useItemAt(7, 6, "nope")
				root.Next = &next
				return root
			}())),
			want: []want{{diag.CodeUnknownMember, `module "M" has no public member "nope"`, 7, 6}},
		},
		{
			name: "a private member",
			file: moduleFile(useOf(func() ast.UseItem {
				root := useItemAt(7, 4, "M")
				next := useItemAt(7, 6, "$priv")
				root.Next = &next
				return root
			}())),
			want: []want{{diag.CodePrivateAccess, `module "M" member "$priv" is private`, 7, 6}},
		},
		{
			name: "a wildcard imports the public members",
			file: moduleFile(useOf(func() ast.UseItem {
				root := useItemAt(7, 4, "M")
				root.All = true
				return root
			}()), exprStmt(ident(8, 4, "pub")), exprStmt(ident(9, 4, "run"))),
			want: nil,
		},
		{
			name: "a wildcard does not import a private member",
			file: moduleFile(useOf(func() ast.UseItem {
				root := useItemAt(7, 4, "M")
				root.All = true
				return root
			}()), exprStmt(ident(8, 4, "$priv"))),
			want: []want{{diag.CodeUndefined, `undefined variable "$priv"`, 8, 4}},
		},
		{
			name: "a group of names",
			file: moduleFile(useOf(func() ast.UseItem {
				root := useItemAt(7, 4, "M")
				root.Group = []ast.UseItem{useItemAt(7, 7, "pub"), useItemAt(7, 12, "run")}
				return root
			}()), exprStmt(ident(8, 4, "pub")), exprStmt(ident(9, 4, "run"))),
			want: nil,
		},
		{
			name: "an unknown name in a group",
			file: moduleFile(useOf(func() ast.UseItem {
				root := useItemAt(7, 4, "M")
				root.Group = []ast.UseItem{useItemAt(7, 7, "pub"), useItemAt(7, 12, "nope")}
				return root
			}())),
			want: []want{{diag.CodeUnknownMember, `module "M" has no public member "nope"`, 7, 12}},
		},
		{
			name: "a nested module member",
			file: moduleFile(useOf(func() ast.UseItem {
				root := useItemAt(7, 4, "M")
				inner := useItemAt(7, 6, "Inner")
				deep := useItemAt(7, 12, "deep")
				inner.Next = &deep
				root.Next = &inner
				return root
			}()), exprStmt(ident(8, 4, "deep"))),
			want: nil,
		},
		{
			name: "a segment that is not a module",
			file: moduleFile(useOf(func() ast.UseItem {
				root := useItemAt(7, 4, "M")
				mid := useItemAt(7, 6, "pub")
				leaf := useItemAt(7, 10, "deep")
				mid.Next = &leaf
				root.Next = &mid
				return root
			}())),
			want: []want{{diag.CodeUnknownModule, `"pub" is not a module`, 7, 6}},
		},
		{
			name: "an import alias",
			file: fileOf(useOf(useItemAt(1, 4, "Dep")), exprStmt(ident(2, 4, "Dep"))),
			env:  Env{Imports: map[string]Import{"Dep": known}},
			want: nil,
		},
		{
			name: "a member of an imported interface",
			file: fileOf(useOf(func() ast.UseItem {
				root := useItemAt(1, 4, "Dep")
				next := useItemAt(1, 8, "pub")
				root.Next = &next
				return root
			}()), exprStmt(ident(2, 4, "pub"))),
			env: Env{Imports: map[string]Import{"Dep": known}},
		},
		{
			name: "a private member of an imported interface",
			file: fileOf(useOf(func() ast.UseItem {
				root := useItemAt(1, 4, "Dep")
				next := useItemAt(1, 8, "$sec")
				root.Next = &next
				return root
			}())),
			env:  Env{Imports: map[string]Import{"Dep": known}},
			want: []want{{diag.CodePrivateAccess, `module "Dep" member "$sec" is private`, 1, 8}},
		},
		{
			name: "a wildcard on an opaque module",
			file: fileOf(useOf(func() ast.UseItem {
				root := useItemAt(1, 4, "Lua")
				root.All = true
				return root
			}())),
			env:  Env{Imports: map[string]Import{"Lua": {Opaque: true}}},
			want: []want{{diag.CodeUnknownMember, `foreign module "Lua" needs explicit import names`, 1, 4}},
		},
		{
			name: "an explicit name of an opaque module",
			file: fileOf(useOf(func() ast.UseItem {
				root := useItemAt(1, 4, "Lua")
				next := useItemAt(1, 8, "scale")
				root.Next = &next
				return root
			}()), exprStmt(ident(2, 4, "scale"))),
			env: Env{Imports: map[string]Import{"Lua": {Opaque: true}}},
		},
		{
			name: "the environment resolves a module of another file",
			file: fileOf(useOf(func() ast.UseItem {
				root := useItemAt(1, 4, "Other")
				next := useItemAt(1, 10, "pub")
				root.Next = &next
				return root
			}()), exprStmt(ident(2, 4, "pub"))),
			env: Env{Resolve: func(name string) (Import, bool) {
				if name != "Other" {
					return Import{}, false
				}
				return known, true
			}},
		},
		{
			name: "the environment does not resolve an unknown module",
			file: fileOf(useOf(useItemAt(1, 4, "Other"))),
			env:  Env{Resolve: func(string) (Import, bool) { return Import{}, false }},
			want: []want{{diag.CodeUnknownModule, `unknown module "Other"`, 1, 4}},
		},
		{
			name: "a runtime module",
			file: fileOf(useOf(func() ast.UseItem {
				root := useItemAt(1, 4, "FunTools")
				next := useItemAt(1, 13, "wraps")
				root.Next = &next
				return root
			}()), exprStmt(ident(2, 4, "wraps"))),
			want: nil,
		},
		{
			name: "an unknown member of a runtime module",
			file: fileOf(useOf(func() ast.UseItem {
				root := useItemAt(1, 4, "FunTools")
				next := useItemAt(1, 13, "nope")
				root.Next = &next
				return root
			}())),
			want: []want{{diag.CodeUnknownMember, `module "FunTools" has no public member "nope"`, 1, 13}},
		},
		{
			name: "the C module is opaque",
			file: fileOf(useOf(func() ast.UseItem {
				root := useItemAt(1, 4, "C")
				root.All = true
				return root
			}())),
			want: []want{{diag.CodeUnknownMember, `foreign module "C" needs explicit import names`, 1, 4}},
		},
		{
			name: "a module body can import",
			file: fileOf(modAt(1, 0, "M",
				useOf(func() ast.UseItem {
					root := useItemAt(2, 4, "Dep")
					next := useItemAt(2, 8, "pub")
					root.Next = &next
					return root
				}()),
				exprStmt(ident(3, 4, "pub")),
			)),
			env: Env{Imports: map[string]Import{"Dep": known}},
		},
	})
}

func TestModuleMemberAccess(t *testing.T) {
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "a public member",
			file: moduleFile(exprStmt(fieldAt(sp(7, 4, 6), ident(7, 4, "M"), "pub"))),
			want: nil,
		},
		{
			name: "an unknown member",
			file: moduleFile(exprStmt(fieldAt(sp(7, 4, 7), ident(7, 4, "M"), "nope"))),
			want: []want{{diag.CodeUnknownMember, `module "M" has no public member "nope"`, 7, 4}},
		},
		{
			name: "a private member",
			file: moduleFile(exprStmt(fieldAt(sp(7, 4, 8), ident(7, 4, "M"), "$priv"))),
			want: []want{{diag.CodePrivateAccess, `module "M" member "$priv" is private`, 7, 4}},
		},
		{
			name: "a member call",
			file: moduleFile(exprStmt(dotCallAt(sp(7, 4, 8), ident(7, 4, "M"), "run"))),
			want: nil,
		},
		{
			name: "an unknown member call",
			file: moduleFile(exprStmt(dotCallAt(sp(7, 4, 9), ident(7, 4, "M"), "nope"))),
			want: []want{{diag.CodeUnknownMember, `module "M" has no public member "nope"`, 7, 4}},
		},
		{
			name: "a member of a nested module",
			file: moduleFile(exprStmt(fieldAt(sp(7, 4, 11), fieldAt(sp(7, 4, 8), ident(7, 4, "M"), "Inner"), "deep"))),
			want: nil,
		},
		{
			name: "an unknown member of a nested module",
			file: moduleFile(exprStmt(fieldAt(sp(7, 4, 11), fieldAt(sp(7, 4, 8), ident(7, 4, "M"), "Inner"), "nope"))),
			want: []want{{diag.CodeUnknownMember, `module "M.Inner" has no public member "nope"`, 7, 4}},
		},
		{
			name: "an opaque module is not checked",
			file: fileOf(exprStmt(fieldAt(sp(1, 4, 10), ident(1, 4, "Lua"), "anything"))),
			env:  Env{Imports: map[string]Import{"Lua": {Opaque: true}}},
			want: nil,
		},
		{
			name: "a receiver that is not a module is not checked",
			file: fileOf(
				decl(1, 0, "x", number(1, 5, "1")),
				exprStmt(fieldAt(sp(2, 4, 6), ident(2, 4, "x"), "nope")),
			),
			want: nil,
		},
		{
			name: "a member of an imported module",
			file: fileOf(exprStmt(fieldAt(sp(1, 4, 8), ident(1, 4, "Dep"), "pub"))),
			env:  Env{Imports: map[string]Import{"Dep": {Iface: &Interface{Members: map[string]*Symbol{"pub": {Name: "pub"}}}}}},
			want: nil,
		},
		{
			name: "an unknown member of an imported module",
			file: fileOf(exprStmt(fieldAt(sp(1, 4, 9), ident(1, 4, "Dep"), "nope"))),
			env:  Env{Imports: map[string]Import{"Dep": {Iface: &Interface{Members: map[string]*Symbol{"pub": {Name: "pub"}}}}}},
			want: []want{{diag.CodeUnknownMember, `module "Dep" has no public member "nope"`, 1, 4}},
		},
		{
			name: "a member of a module bound by a use",
			file: fileOf(
				useOf(useItemAt(1, 4, "Dep")),
				exprStmt(fieldAt(sp(2, 4, 8), ident(2, 4, "Dep"), "nope")),
			),
			env:  Env{Imports: map[string]Import{"Dep": {Iface: &Interface{Members: map[string]*Symbol{"pub": {Name: "pub"}}}}}},
			want: []want{{diag.CodeUnknownMember, `module "Dep" has no public member "nope"`, 2, 4}},
		},
	})
}

// ---- control flow ----

func TestBreakAndLabels(t *testing.T) {
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "break outside a loop",
			file: fileOf(breakAt(sp(1, 4, 5))),
			want: []want{{diag.CodeBreakOutsideLoop, "break outside loop", 1, 4}},
		},
		{
			name: "break inside a while",
			file: fileOf(whileAt(sp(1, 0, 10), boolean(1, 6), breakAt(sp(2, 4, 5)))),
			want: nil,
		},
		{
			name: "break inside a loop",
			file: fileOf(loopAt(sp(1, 0, 5), breakAt(sp(2, 4, 5)))),
			want: nil,
		},
		{
			name: "break inside a for",
			file: fileWith([]string{"xs"},
				forAt(sp(1, 0, 10), pvar(1, 4, "i"), ident(1, 9, "xs"), breakAt(sp(2, 4, 5)))),
			want: nil,
		},
		{
			name: "break inside a nested loop",
			file: fileOf(whileAt(sp(1, 0, 10), boolean(1, 6),
				loopAt(sp(2, 4, 5), breakAt(sp(3, 8, 5))))),
			want: nil,
		},
		{
			name: "a loop of an enclosing block does not count",
			file: fileOf(whileAt(sp(1, 0, 10), boolean(1, 6),
				ifAt(sp(2, 4, 10), boolean(2, 7), breakAt(sp(3, 8, 5))))),
			want: nil,
		},
		{
			name: "a closure does not inherit the loops of its function",
			file: fileOf(whileAt(sp(1, 0, 10), boolean(1, 6),
				exprStmt(closureOf(paramsOf(), breakAt(sp(3, 8, 5)))))),
			want: []want{{diag.CodeBreakOutsideLoop, "break outside loop", 3, 8}},
		},
		{
			name: "a function does not inherit the loops of its function",
			file: fileOf(whileAt(sp(1, 0, 10), boolean(1, 6),
				funAt(2, 4, "f", clauseAt(2, 6, paramsOf(), breakAt(sp(3, 8, 5)))))),
			want: []want{{diag.CodeBreakOutsideLoop, "break outside loop", 3, 8}},
		},
		{
			name: "an unknown label",
			file: fileOf(breakLabelAt(sp(1, 4, 9), sp(1, 10, 4), "done")),
			want: []want{{diag.CodeUnknownLabel, `unknown break label "done"`, 1, 10}},
		},
		{
			name: "a label of a block",
			file: fileOf(labeledAt(1, 0, "done", breakLabelAt(sp(2, 4, 9), sp(2, 10, 4), "done"))),
			want: nil,
		},
		{
			name: "a label does not outlive its block",
			file: fileOf(
				labeledAt(1, 0, "done", exprStmt(number(2, 4, "1"))),
				breakLabelAt(sp(3, 4, 9), sp(3, 10, 4), "done"),
			),
			want: []want{{diag.CodeUnknownLabel, `unknown break label "done"`, 3, 10}},
		},
		{
			name: "a label is visible in a loop of its block",
			file: fileOf(labeledAt(1, 0, "done",
				whileAt(sp(2, 4, 10), boolean(2, 10),
					breakLabelAt(sp(3, 8, 9), sp(3, 14, 4), "done")))),
			want: nil,
		},
		{
			name: "an inner label shadows an outer one",
			file: fileOf(labeledAt(1, 0, "done",
				labeledAt(2, 4, "done", breakLabelAt(sp(3, 8, 9), sp(3, 14, 4), "done")),
				breakLabelAt(sp(4, 4, 9), sp(4, 10, 4), "done"),
			)),
			want: nil,
		},
		{
			name: "a labelled break needs no loop",
			file: fileOf(labeledAt(1, 0, "done", breakLabelAt(sp(2, 4, 9), sp(2, 10, 4), "done"))),
			want: nil,
		},
		{
			name: "a closure does not inherit the labels of its function",
			file: fileOf(labeledAt(1, 0, "done",
				exprStmt(closureOf(paramsOf(), breakLabelAt(sp(3, 8, 9), sp(3, 14, 4), "done"))))),
			want: []want{{diag.CodeUnknownLabel, `unknown break label "done"`, 3, 14}},
		},
		{
			name: "a function does not inherit the labels of its function",
			file: fileOf(labeledAt(1, 0, "done",
				funAt(2, 4, "f", clauseAt(2, 6, paramsOf(), breakLabelAt(sp(3, 8, 9), sp(3, 14, 4), "done"))))),
			want: []want{{diag.CodeUnknownLabel, `unknown break label "done"`, 3, 14}},
		},
	})
}

func TestOutsideFunction(t *testing.T) {
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "return at the top level",
			file: fileOf(returnAt(sp(1, 4, 6), number(1, 11, "1"))),
			want: []want{{diag.CodeOutsideFunction, "return outside function", 1, 4}},
		},
		{
			name: "yield at the top level",
			file: fileOf(yieldAt(sp(1, 4, 5), number(1, 10, "1"))),
			want: []want{{diag.CodeOutsideFunction, "yield outside function", 1, 4}},
		},
		{
			name: "propagate at the top level",
			file: fileOf(exprStmt(propagateAt(sp(1, 4, 2), number(1, 4, "1")))),
			want: []want{{diag.CodeOutsideFunction, "? outside function", 1, 4}},
		},
		{
			name: "return inside a function",
			file: fileOf(funAt(1, 0, "f", clauseAt(1, 2, paramsOf(), returnAt(sp(2, 4, 6), number(2, 11, "1"))))),
			want: nil,
		},
		{
			name: "yield inside a function",
			file: fileOf(funAt(1, 0, "f", clauseAt(1, 2, paramsOf(), yieldAt(sp(2, 4, 5), number(2, 10, "1"))))),
			want: nil,
		},
		{
			name: "propagate inside a function",
			file: fileOf(funAt(1, 0, "f", clauseAt(1, 2, paramsOf(),
				exprStmt(propagateAt(sp(2, 4, 2), ident(2, 4, "x")))))),
			want: []want{{diag.CodeUndefined, `undefined variable "x"`, 2, 4}},
		},
		{
			name: "return inside a closure",
			file: fileOf(exprStmt(closureOf(paramsOf(), returnAt(sp(2, 4, 6), number(2, 11, "1"))))),
			want: nil,
		},
		{
			name: "propagate inside a closure of a function",
			file: fileOf(funAt(1, 0, "f", clauseAt(1, 2, paramsOf(),
				exprStmt(closureOf(paramsOf(), exprStmt(propagateAt(sp(3, 8, 2), ident(3, 8, "x")))))))),
			want: []want{{diag.CodeUndefined, `undefined variable "x"`, 3, 8}},
		},
		{
			name: "a return in a module body is still outside a function",
			file: fileOf(modAt(1, 0, "M", returnAt(sp(2, 4, 6), nil))),
			want: []want{{diag.CodeOutsideFunction, "return outside function", 2, 4}},
		},
	})
}

func TestTypeParameter(t *testing.T) {
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "a declared type parameter",
			file: fileOf(&ast.Fun{
				StmtBase: ast.StmtAt(sp(1, 0, 4)),
				Name:     "same",
				NameSpan: sp(1, 0, 4),
				Generics: []string{"'a"},
				Clauses: []ast.Clause{{
					Base:       ast.Base{S: sp(1, 8, 1)},
					Params:     paramsOf(typedPVar(1, 8, "x", "'a", 1, 12)),
					Result:     "'a",
					ResultSpan: sp(1, 16, 2),
				}},
			}),
			want: nil,
		},
		{
			name: "an undeclared type parameter in a parameter",
			file: fileOf(funAt(1, 0, "f", clauseAt(1, 2,
				paramsOf(typedPVar(1, 2, "x", "List'a", 1, 6))))),
			want: []want{{diag.CodeTypeParameter, `undeclared type parameter "'a"`, 1, 6}},
		},
		{
			name: "an undeclared type parameter in a result",
			file: fileOf(&ast.Fun{
				StmtBase: ast.StmtAt(sp(1, 0, 1)),
				Name:     "f",
				NameSpan: sp(1, 0, 1),
				Clauses: []ast.Clause{{
					Base:       ast.Base{S: sp(1, 2, 1)},
					Params:     paramsOf(),
					Result:     "Option'b",
					ResultSpan: sp(1, 8, 10),
				}},
			}),
			want: []want{{diag.CodeTypeParameter, `undeclared type parameter "'b"`, 1, 8}},
		},
		{
			name: "an annotation outside a function",
			file: fileOf(typedDecl(1, 0, "x", "'a", 1, 4, number(1, 9, "1"))),
			want: []want{{diag.CodeTypeParameter, `undeclared type parameter "'a"`, 1, 4}},
		},
		{
			name: "an annotation inside a function",
			file: fileOf(funAt(1, 0, "f", clauseAt(1, 2, paramsOf(),
				typedDecl(2, 4, "x", "'a", 2, 8, number(2, 13, "1"))))),
			want: []want{{diag.CodeTypeParameter, `undeclared type parameter "'a"`, 2, 8}},
		},
		{
			name: "a type parameter of the enclosing function",
			file: fileOf(&ast.Fun{
				StmtBase: ast.StmtAt(sp(1, 0, 1)),
				Name:     "f",
				NameSpan: sp(1, 0, 1),
				Generics: []string{"'a"},
				Clauses: []ast.Clause{{
					Base:   ast.Base{S: sp(1, 2, 1)},
					Params: paramsOf(),
					Body:   []ast.Stmt{typedDecl(2, 4, "x", "'a", 2, 8, number(2, 13, "1"))},
				}},
			}),
			want: nil,
		},
		{
			name: "a closure parameter uses the enclosing type parameters",
			file: fileOf(&ast.Fun{
				StmtBase: ast.StmtAt(sp(1, 0, 1)),
				Name:     "f",
				NameSpan: sp(1, 0, 1),
				Generics: []string{"'a"},
				Clauses: []ast.Clause{{
					Base:   ast.Base{S: sp(1, 2, 1)},
					Params: paramsOf(),
					Body: []ast.Stmt{exprStmt(closureOf(
						paramsOf(typedPVar(2, 4, "y", "'a", 2, 8)),
						exprStmt(ident(3, 8, "y")),
					))},
				}},
			}),
			want: nil,
		},
		{
			name: "a closure at the top level has no type parameters",
			file: fileOf(exprStmt(closureOf(paramsOf(typedPVar(1, 0, "y", "'a", 1, 4))))),
			want: []want{{diag.CodeTypeParameter, `undeclared type parameter "'a"`, 1, 4}},
		},
		{
			name: "a pattern annotation",
			file: fileWith([]string{"xs"},
				forAt(sp(1, 0, 12), typedPVar(1, 4, "x", "'a", 1, 8), ident(1, 13, "xs"))),
			want: []want{{diag.CodeTypeParameter, `undeclared type parameter "'a"`, 1, 8}},
		},
		{
			name: "a sequence pattern annotation",
			file: fileOf(destructureAt(sp(1, 0, 12), &ast.PSeq{
				PatternBase: ast.PatternAt(sp(1, 0, 5)),
				Kind:        "List",
				Type:        "List'a",
				Items:       []ast.Pattern{pvar(1, 1, "x")},
			}, number(1, 9, "1"))),
			want: []want{{diag.CodeTypeParameter, `undeclared type parameter "'a"`, 1, 0}},
		},
		{
			name: "every undeclared type parameter is reported once",
			file: fileOf(typedDecl(1, 0, "x", "Map'a'b", 1, 4, number(1, 16, "1"))),
			want: []want{
				{diag.CodeTypeParameter, `undeclared type parameter "'a"`, 1, 4},
				{diag.CodeTypeParameter, `undeclared type parameter "'b"`, 1, 4},
			},
		},
		{
			name: "a type parameter without its quote",
			file: fileOf(&ast.Fun{
				StmtBase: ast.StmtAt(sp(1, 0, 1)),
				Name:     "f",
				NameSpan: sp(1, 0, 1),
				Generics: []string{"a"},
				Clauses: []ast.Clause{{
					Base:   ast.Base{S: sp(1, 2, 1)},
					Params: paramsOf(typedPVar(1, 2, "x", "'a", 1, 6)),
				}},
			}),
			want: nil,
		},
	})
}

// ---- concurrency ----

func TestSortCallback(t *testing.T) {
	closureArg := func(body ...ast.Stmt) ast.Expr { return closureOf(paramsOf(), body...) }
	// Every case uses the same names, declared on row 0.
	names := []string{"xs", "ch", "c", "x", "less"}
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "a receive in the callback",
			file: fileWith(names, exprStmt(callOf(ident(1, 0, "sort"),
				ident(1, 5, "xs"),
				closureArg(exprStmt(receiveAt(sp(2, 4, 3), ident(2, 7, "ch"))))))),
			want: []want{{diag.CodeBlockingCallback, "blocking channel operation in sort callback", 2, 4}},
		},
		{
			name: "a send in the callback",
			file: fileWith(names, exprStmt(callOf(ident(1, 0, "sorted"),
				ident(1, 7, "xs"),
				closureArg(sendAt(sp(2, 4, 5), ident(2, 4, "ch"), number(2, 9, "1")))))),
			want: []want{{diag.CodeBlockingCallback, "blocking channel operation in sort callback", 2, 4}},
		},
		{
			name: "a select in the callback",
			file: fileWith(names, exprStmt(callOf(ident(1, 0, "sort"),
				ident(1, 5, "xs"),
				closureArg(selectAt(sp(2, 4, 6)))))),
			want: []want{{diag.CodeBlockingCallback, "blocking channel operation in sort callback", 2, 4}},
		},
		{
			name: "a channel operation deeper in the callback",
			file: fileWith(names, exprStmt(callOf(ident(1, 0, "sort"),
				ident(1, 5, "xs"),
				closureArg(ifAt(sp(2, 4, 10), ident(2, 7, "c"),
					exprStmt(receiveAt(sp(3, 8, 3), ident(3, 11, "ch")))))))),
			want: []want{{diag.CodeBlockingCallback, "blocking channel operation in sort callback", 3, 8}},
		},
		{
			name: "a channel operation in a nested closure",
			file: func() *ast.File {
				inner := closureOf(paramsOf(), exprStmt(receiveAt(sp(3, 8, 3), ident(3, 11, "ch"))))
				callback := closureArg(exprStmt(inner))
				return fileWith(names, exprStmt(callOf(ident(1, 0, "sort"), ident(1, 5, "xs"), callback)))
			}(),
			want: []want{{diag.CodeBlockingCallback, "blocking channel operation in sort callback", 3, 8}},
		},
		{
			name: "a callback without a channel operation",
			file: fileWith(names, exprStmt(callOf(ident(1, 0, "sort"),
				ident(1, 5, "xs"),
				closureArg(exprStmt(ident(2, 4, "x")))))),
			want: nil,
		},
		{
			name: "an argument that is not a closure",
			file: fileWith(names, exprStmt(callOf(ident(1, 0, "sort"), ident(1, 5, "less")))),
			want: nil,
		},
		{
			name: "a shadowed sort",
			file: fileWith(names,
				funAt(1, 0, "sort", clauseAt(1, 5, paramsOf())),
				exprStmt(callOf(ident(2, 0, "sort"),
					ident(2, 5, "xs"),
					closureArg(exprStmt(receiveAt(sp(3, 4, 3), ident(3, 7, "ch")))))),
			),
			want: nil,
		},
		{
			name: "a channel operation outside a callback",
			file: fileWith(names, exprStmt(receiveAt(sp(1, 4, 3), ident(1, 7, "ch")))),
			want: nil,
		},
		{
			name: "a closure argument of another function",
			file: fileWith(names, exprStmt(callOf(ident(1, 0, "map"),
				ident(1, 4, "xs"),
				closureArg(exprStmt(receiveAt(sp(2, 4, 3), ident(2, 7, "ch"))))))),
			want: nil,
		},
		{
			name: "a sort that is not a builtin",
			file: fileWith(names, exprStmt(callOf(ident(1, 0, "sort"),
				ident(1, 5, "xs"),
				closureArg(exprStmt(receiveAt(sp(2, 4, 3), ident(2, 7, "ch"))))))),
			env:  Env{Builtins: map[string]bool{"print": true}},
			want: []want{{diag.CodeUndefined, `undefined variable "sort"`, 1, 0}},
		},
	})
}

func TestCCall(t *testing.T) {
	names := []string{"name", "x"}
	table(t, []struct {
		name string
		file *ast.File
		env  Env
		want []want
	}{
		{
			name: "a literal name",
			file: fileOf(exprStmt(callOf(ident(1, 0, "C"), str(1, 2, "abs"), number(1, 8, "1")))),
			want: nil,
		},
		{
			name: "a literal name alone",
			file: fileOf(exprStmt(callOf(ident(1, 0, "C"), str(1, 2, "abs")))),
			want: nil,
		},
		{
			name: "a name that is not a literal",
			file: fileWith(names, exprStmt(callOf(ident(1, 0, "C"), ident(1, 2, "name")))),
			want: []want{{diag.CodeSyntax, "C expects a literal function name", 1, 2}},
		},
		{
			name: "an interpolated name",
			file: fileWith(names, exprStmt(callOf(ident(1, 0, "C"), interp(1, 2, "ab", ident(1, 6, "x"))))),
			want: []want{{diag.CodeSyntax, "C expects a literal function name", 1, 2}},
		},
		{
			name: "no argument at all",
			file: fileOf(exprStmt(callOf(ident(1, 0, "C")))),
			want: []want{{diag.CodeSyntax, "C expects a literal function name", 1, 0}},
		},
		{
			name: "a shadowed C",
			file: fileWith(names,
				decl(1, 0, "C", number(1, 5, "1")),
				exprStmt(callOf(ident(2, 0, "C"), ident(2, 2, "name"))),
			),
			want: nil,
		},
		{
			name: "a member call on C is not this rule",
			file: fileOf(exprStmt(dotCallAt(sp(1, 0, 8), ident(1, 0, "C"), "abs", number(1, 7, "1")))),
			want: nil,
		},
	})
}

// ---- several diagnostics in one file ----

func TestSeveralDiagnostics(t *testing.T) {
	file := fileOf(
		exprStmt(ident(1, 0, "missing")),
		assignAt(sp(2, 0, 6), tident(2, 0, "x"), number(2, 4, "1")),
		funAt(3, 0, "Bad", clauseAt(3, 4, paramsOf())),
		breakAt(sp(4, 0, 5)),
		returnAt(sp(5, 0, 6), nil),
		modAt(6, 0, "low"),
	)
	c, res := checkFile(t, file, Env{})
	assertDiags(t, c, []want{
		{diag.CodeUndefined, `undefined variable "missing"`, 1, 0},
		{diag.CodeUndeclaredAssign, `undeclared variable "x"; declare with :=`, 2, 0},
		{diag.CodeNameCase, `expected lowercase function name, got "Bad"`, 3, 0},
		{diag.CodeBreakOutsideLoop, "break outside loop", 4, 0},
		{diag.CodeOutsideFunction, "return outside function", 5, 0},
		{diag.CodeNameCase, `expected uppercase or private module name, got "low"`, 6, 0},
	})
	if len(res.Errors) != 6 {
		t.Fatalf("result lists %d error spans, want 6", len(res.Errors))
	}
	if got := res.Errors[0]; got != sp(1, 0, 7) {
		t.Errorf("first error span %+v, want %+v", got, sp(1, 0, 7))
	}
	if res.Interface == nil || len(res.Interface.Members) != 2 {
		t.Errorf("interface %+v, want the two declarations of the file", res.Interface)
	}
	if _, ok := res.Interface.Members["Bad"]; !ok {
		t.Error("the interface lost the function the checker rejected")
	}
}

// ---- placeholders and robustness ----

func TestPlaceholders(t *testing.T) {
	file := fileOf(
		&ast.ErrorStmt{StmtBase: ast.StmtAt(sp(1, 0, 4)), Code: diag.CodeSyntax, Message: "boom"},
		exprStmt(&ast.ErrorExpr{ExprBase: ast.ExprAt(sp(2, 0, 4)), Code: diag.CodeSyntax, Message: "boom"}),
		decl(3, 0, "x", number(3, 5, "1")),
		exprStmt(ident(4, 0, "x")),
	)
	c, _ := checkFile(t, file, Env{})
	assertDiags(t, c, nil)
}

func TestCheckNeverPanics(t *testing.T) {
	files := []*ast.File{
		nil,
		{},
		fileOf(nil),
		fileOf(&ast.Decl{StmtBase: ast.StmtAt(sp(1, 0, 1)), Name: "x"}),
		fileOf(&ast.Fun{StmtBase: ast.StmtAt(sp(1, 0, 1)), Name: "f"}),
		fileOf(&ast.Use{StmtBase: ast.StmtAt(sp(1, 0, 1))}),
		fileOf(exprStmt(&ast.Call{ExprBase: ast.ExprAt(sp(1, 0, 1))})),
		fileOf(&ast.Assign{StmtBase: ast.StmtAt(sp(1, 0, 1))}),
		fileOf(&ast.For{StmtBase: ast.StmtAt(sp(1, 0, 1))}),
		fileOf(&ast.Select{StmtBase: ast.StmtAt(sp(1, 0, 1)), Cases: []ast.SelectCase{{}}}),
		fileOf(&ast.Match{StmtBase: ast.StmtAt(sp(1, 0, 1)), Arms: []ast.MatchArm{{}}}),
		fileOf(exprStmt(&ast.Closure{ExprBase: ast.ExprAt(sp(1, 0, 1))})),
		fileOf(&ast.Mod{StmtBase: ast.StmtAt(sp(1, 0, 1)), Name: "M"}),
		fileOf(&ast.Destructure{StmtBase: ast.StmtAt(sp(1, 0, 1))}),
		fileOf(&ast.Break{StmtBase: ast.StmtAt(sp(1, 0, 1)), Label: "l"}),
		fileOf(exprStmt(&ast.DotCall{ExprBase: ast.ExprAt(sp(1, 0, 1)), Name: "x"})),
		fileOf(&ast.Labeled{StmtBase: ast.StmtAt(sp(1, 0, 1)), Name: "l"}),
	}
	for i, file := range files {
		c := New(canvas(), Env{})
		res := c.Check(file)
		if res == nil || res.Interface == nil {
			t.Fatalf("file %d: Check returned %+v", i, res)
		}
		if len(res.Errors) != len(c.Diagnostics) {
			t.Errorf("file %d: %d error spans for %d diagnostics", i, len(res.Errors), len(c.Diagnostics))
		}
	}
	// A nil source must not take the checker down either.
	if res := New(nil, Env{}).Check(files[4]); res == nil {
		t.Fatal("Check with a nil source returned no result")
	}
}

func TestCheckIsRepeatable(t *testing.T) {
	file := fileOf(exprStmt(ident(1, 0, "missing")), decl(2, 0, "x", number(2, 5, "1")))
	c := New(canvas(), Env{})
	c.Check(file)
	c.Check(file)
	assertDiags(t, c, []want{{diag.CodeUndefined, `undefined variable "missing"`, 1, 0}})
	if _, ok := c.Scope.Lookup("x"); !ok {
		t.Error("the file scope lost its declarations")
	}
	if c.Scope.Depth() != 0 {
		t.Errorf("scope depth %d after Check, want 0", c.Scope.Depth())
	}
}

// ---- scope ----

func TestScope(t *testing.T) {
	root := NewScope(nil)
	if root.Depth() != 0 || root.Parent() != nil {
		t.Fatalf("root scope has depth %d and parent %v", root.Depth(), root.Parent())
	}
	a := &Symbol{Name: "a", Kind: KindValue}
	if prev := root.Declare(a); prev != nil {
		t.Errorf("Declare returned %+v, want nil for a fresh name", prev)
	}
	b := &Symbol{Name: "a", Kind: KindFunc}
	if prev := root.Declare(b); prev != a {
		t.Errorf("Declare returned %+v, want the previous symbol", prev)
	}
	if sym, ok := root.LookupLocal("a"); !ok || sym != b {
		t.Errorf("LookupLocal returned %+v, %v; want the new symbol", sym, ok)
	}
	child := NewScope(root)
	if child.Depth() != 1 || child.Parent() != root {
		t.Fatalf("child scope has depth %d and parent %v", child.Depth(), child.Parent())
	}
	if _, ok := child.LookupLocal("a"); ok {
		t.Error("LookupLocal found a name of the parent scope")
	}
	if sym, ok := child.Lookup("a"); !ok || sym != b {
		t.Errorf("Lookup returned %+v, %v; want the symbol of the parent scope", sym, ok)
	}
	if _, ok := child.Lookup("nope"); ok {
		t.Error("Lookup found a name that was never declared")
	}
	inner := &Symbol{Name: "a", Kind: KindModule}
	child.Declare(inner)
	if sym, _ := child.Lookup("a"); sym != inner {
		t.Errorf("Lookup returned %+v, want the symbol of the inner scope", sym)
	}
	if sym, _ := root.Lookup("a"); sym != b {
		t.Errorf("the parent scope changed to %+v", sym)
	}
	if prev := root.Declare(nil); prev != nil {
		t.Errorf("Declare(nil) returned %+v", prev)
	}
	var missing *Scope
	if _, ok := missing.Lookup("a"); ok {
		t.Error("a nil scope resolved a name")
	}
	if missing.Depth() != 0 || missing.Parent() != nil {
		t.Error("a nil scope reported a depth or a parent")
	}
}

// ---- interface ----

func TestInterfaceOf(t *testing.T) {
	file := fileOf(
		decl(1, 0, "value", number(1, 8, "1")),
		decl(2, 0, "$hidden", number(2, 10, "1")),
		funAt(3, 0, "run", clauseAt(3, 4, paramsOf())),
		funAt(4, 0, "$internal", clauseAt(4, 11, paramsOf())),
		opAt(5, 0, "+", clauseAt(5, 3, paramsOf())),
		modAt(6, 0, "M",
			decl(7, 4, "member", number(7, 13, "1")),
			funAt(8, 4, "act", clauseAt(8, 8, paramsOf())),
			modAt(9, 4, "N", decl(10, 8, "deep", number(10, 15, "1"))),
		),
		modAt(11, 0, "$Private", decl(12, 4, "x", number(12, 9, "1"))),
		destructureAt(sp(13, 0, 12), pseq(13, 0, pvar(13, 0, "a"), pvar(13, 3, "b")), number(13, 9, "1")),
		&ast.ErrorStmt{StmtBase: ast.StmtAt(sp(14, 0, 4)), Code: diag.CodeSyntax, Message: "boom"},
		useOf(useItemAt(15, 0, "Dep")),
		ifAt(sp(16, 0, 10), ident(16, 3, "c"), decl(17, 4, "inside", number(17, 13, "1"))),
	)
	iface := InterfaceOf(file)
	if iface == nil || iface.Members == nil {
		t.Fatal("InterfaceOf returned no members")
	}
	for _, name := range []string{"value", "$hidden", "run", "$internal", "M", "$Private", "a", "b"} {
		if _, ok := iface.Members[name]; !ok {
			t.Errorf("interface has no member %q", name)
		}
	}
	for _, name := range []string{"+", "Dep", "inside", "member", "deep"} {
		if _, ok := iface.Members[name]; ok {
			t.Errorf("interface has member %q", name)
		}
	}
	if m := iface.Members["value"]; m.Kind != KindValue || m.Private {
		t.Errorf("value is %+v, want a public value", m)
	}
	if m := iface.Members["$hidden"]; !m.Private {
		t.Errorf("$hidden is %+v, want a private member", m)
	}
	if m := iface.Members["run"]; m.Kind != KindFunc {
		t.Errorf("run is %+v, want a function", m)
	}
	mod := iface.Members["M"]
	if mod.Kind != KindModule || mod.Members == nil {
		t.Fatalf("M is %+v, want a module with members", mod)
	}
	if _, ok := mod.Members["member"]; !ok {
		t.Error("M has no member value")
	}
	if _, ok := mod.Members["act"]; !ok {
		t.Error("M has no member function")
	}
	if _, ok := mod.Members["deep"]; ok {
		t.Error("M exports the member of its nested module")
	}
	inner := mod.Members["N"]
	if inner == nil || inner.Members == nil {
		t.Fatalf("M.N is %+v, want a module with members", inner)
	}
	if _, ok := inner.Members["deep"]; !ok {
		t.Error("M.N has no member deep")
	}
	if m := iface.Members["$Private"]; !m.Private || m.Kind != KindModule {
		t.Errorf("$Private is %+v, want a private module", m)
	}
	if got := InterfaceOf(nil); got == nil || len(got.Members) != 0 {
		t.Errorf("InterfaceOf(nil) = %+v, want an empty interface", got)
	}
}

func TestResultInterface(t *testing.T) {
	file := fileOf(
		decl(1, 0, "value", number(1, 8, "1")),
		modAt(2, 0, "M", decl(3, 4, "member", number(3, 13, "1"))),
		exprStmt(ident(4, 0, "missing")),
	)
	_, res := checkFile(t, file, Env{})
	if _, ok := res.Interface.Members["value"]; !ok {
		t.Error("the result interface has no value")
	}
	if mod, ok := res.Interface.Members["M"]; !ok || mod.Members["member"] == nil {
		t.Error("the result interface has no module member")
	}
}

// ---- reachability ----

func TestReachable(t *testing.T) {
	t.Run("a top level reference", func(t *testing.T) {
		used := funAt(1, 0, "used", clauseAt(1, 5, paramsOf()))
		dead := funAt(2, 0, "$dead", clauseAt(2, 7, paramsOf()))
		file := fileOf(used, dead, exprStmt(callOf(ident(3, 0, "used"))))
		reach := Reachable(file)
		if !reach[used] {
			t.Error("a function called at the top level is not reachable")
		}
		if reach[dead] {
			t.Error("a private function nothing refers to is reachable")
		}
	})

	t.Run("a public function is a root", func(t *testing.T) {
		exported := funAt(1, 0, "exported", clauseAt(1, 10, paramsOf()))
		reach := Reachable(fileOf(exported))
		if !reach[exported] {
			t.Error("a public function is not reachable")
		}
	})

	t.Run("references are transitive", func(t *testing.T) {
		first := funAt(1, 0, "first", clauseAt(1, 6, paramsOf(), exprStmt(callOf(ident(2, 4, "second")))))
		second := funAt(3, 0, "second", clauseAt(3, 7, paramsOf(), exprStmt(callOf(ident(4, 4, "third")))))
		third := funAt(5, 0, "third", clauseAt(5, 6, paramsOf()))
		reach := Reachable(fileOf(first, second, third))
		for _, f := range []*ast.Fun{first, second, third} {
			if !reach[f] {
				t.Errorf("%s is not reachable", f.Name)
			}
		}
	})

	t.Run("a private function is reachable through a reference", func(t *testing.T) {
		helper := funAt(1, 0, "$helper", clauseAt(1, 9, paramsOf()))
		caller := funAt(2, 0, "caller", clauseAt(2, 7, paramsOf(), exprStmt(ident(3, 4, "$helper"))))
		reach := Reachable(fileOf(helper, caller))
		if !reach[helper] || !reach[caller] {
			t.Error("a private function a public one refers to is not reachable")
		}
	})

	t.Run("a function nested in a dead function", func(t *testing.T) {
		nested := funAt(2, 4, "nested", clauseAt(2, 11, paramsOf()))
		dead := funAt(1, 0, "$dead", clauseAt(1, 7, paramsOf(), nested))
		reach := Reachable(fileOf(dead))
		if reach[dead] || reach[nested] {
			t.Error("a function nested in a dead function is reachable")
		}
	})

	t.Run("a nested function that is referenced elsewhere", func(t *testing.T) {
		nested := funAt(2, 4, "nested", clauseAt(2, 11, paramsOf()))
		dead := funAt(1, 0, "$dead", clauseAt(1, 7, paramsOf(), nested))
		file := fileOf(dead, exprStmt(ident(3, 0, "nested")))
		reach := Reachable(file)
		if !reach[nested] {
			t.Error("a nested function referenced at the top level is not reachable")
		}
		if reach[dead] {
			t.Error("the dead function became reachable")
		}
	})

	t.Run("a nested function of a reachable function needs a reference", func(t *testing.T) {
		nested := funAt(2, 4, "nested", clauseAt(2, 11, paramsOf()))
		live := funAt(1, 0, "live", clauseAt(1, 5, paramsOf(), nested))
		reach := Reachable(fileOf(live))
		if !reach[live] {
			t.Error("the outer function is not reachable")
		}
		if reach[nested] {
			t.Error("a nested function nothing refers to is reachable")
		}
	})

	t.Run("a public module member is a root", func(t *testing.T) {
		member := funAt(2, 4, "member", clauseAt(2, 11, paramsOf()))
		hidden := funAt(3, 4, "$hidden", clauseAt(3, 13, paramsOf()))
		file := fileOf(modAt(1, 0, "M", member, hidden))
		reach := Reachable(file)
		if !reach[member] {
			t.Error("a public module member is not reachable")
		}
		if reach[hidden] {
			t.Error("a private module member nothing refers to is reachable")
		}
	})

	t.Run("a decorator is a reference", func(t *testing.T) {
		deco := funAt(1, 0, "$deco", clauseAt(1, 7, paramsOf()))
		target := funAt(2, 0, "target", clauseAt(2, 7, paramsOf()))
		target.Decorators = []ast.Expr{ident(2, 0, "$deco")}
		reach := Reachable(fileOf(deco, target))
		if !reach[deco] {
			t.Error("a function used as a decorator is not reachable")
		}
	})

	t.Run("a value reference counts", func(t *testing.T) {
		fn := funAt(1, 0, "$fn", clauseAt(1, 5, paramsOf()))
		file := fileOf(fn, decl(2, 0, "alias", ident(2, 9, "$fn")))
		if !Reachable(file)[fn] {
			t.Error("a function a top level value refers to is not reachable")
		}
	})

	t.Run("an operator is reachable", func(t *testing.T) {
		op := opAt(1, 0, "+", clauseAt(1, 3, paramsOf()))
		if !Reachable(fileOf(op))[op] {
			t.Error("an operator is not reachable")
		}
	})

	t.Run("a reference inside a dead function does not count", func(t *testing.T) {
		target := funAt(1, 0, "$target", clauseAt(1, 9, paramsOf()))
		dead := funAt(2, 0, "$dead", clauseAt(2, 7, paramsOf(), exprStmt(ident(3, 4, "$target"))))
		reach := Reachable(fileOf(target, dead))
		if reach[target] || reach[dead] {
			t.Error("a reference inside a dead function made something reachable")
		}
	})

	t.Run("a member name counts", func(t *testing.T) {
		member := funAt(2, 4, "$member", clauseAt(2, 13, paramsOf()))
		file := fileOf(modAt(1, 0, "M", member), exprStmt(dotCallAt(sp(3, 0, 10), ident(3, 0, "M"), "$member")))
		if !Reachable(file)[member] {
			t.Error("a module member called at the top level is not reachable")
		}
	})

	t.Run("no file", func(t *testing.T) {
		if reach := Reachable(nil); len(reach) != 0 {
			t.Errorf("Reachable(nil) = %+v, want an empty map", reach)
		}
	})
}

// ---- builtins ----

func TestBuiltins(t *testing.T) {
	names := Builtins()
	for _, name := range []string{"filter", "map", "sort", "sorted"} {
		if names[name] || !Globals()[name] {
			t.Errorf("%s must be a prelude function", name)
		}
	}
	for _, name := range []string{"print", "Some", "Ok"} {
		if !names[name] {
			t.Errorf("Builtins() has no %q", name)
		}
	}
	if names["no_such_builtin"] {
		t.Error(`Builtins() has "no_such_builtin"`)
	}
	if names["wraps"] {
		t.Error("Builtins() exports the member of a runtime module")
	}
	// The caller owns the map it gets.
	names["no_such_builtin"] = true
	if Builtins()["no_such_builtin"] {
		t.Error("Builtins() returns a map the caller can change")
	}
}
