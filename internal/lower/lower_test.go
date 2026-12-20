package lower

import (
	"bytes"
	"context"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"testing"
	"time"

	"simp/internal/ast"
	"simp/internal/compiler"
	"simp/internal/diag"
	"simp/internal/parse"
	"simp/internal/syntax"
)

// ---- helpers ----

// parseSource expands the macros of a source and parses it into a tree. It
// fails the test when the source does not lex or parse cleanly.
func parseSource(t *testing.T, name, text string) (*diag.Source, *ast.File) {
	t.Helper()
	src, file, diags := parseSourceLenient(t, name, text)
	if len(diags) > 0 {
		t.Fatalf("parse %s: %s", name, diag.MessageOf(diags[0]))
	}
	return src, file
}

// parseSourceLenient parses a source that may carry syntax errors and returns
// the diagnostics with the tree.
func parseSourceLenient(t *testing.T, name, text string) (*diag.Source, *ast.File, diag.List) {
	t.Helper()
	expanded, err := syntax.Expand(text)
	if err != nil {
		t.Fatalf("expand %s: %v", name, err)
	}
	src := diag.NewSource(name, expanded)
	toks, diags := syntax.Tokens(src)
	if len(diags) > 0 {
		t.Fatalf("lex %s: %s", name, diag.MessageOf(diags[0]))
	}
	file, diags := parse.File(src, toks)
	if file == nil {
		t.Fatalf("parse %s: no tree", name)
	}
	return src, file, diags
}

// lowerSource parses and lowers a source with an empty environment.
func lowerSource(t *testing.T, name, text string) string {
	t.Helper()
	src, file := parseSource(t, name, text)
	code, _ := Unit(src, file, Env{}, Options{})
	return code
}

var freshName = regexp.MustCompile(`\bv[0-9]+\b`)

// normalise renames the fresh variables of generated Lua so that two emitters
// can be compared without their numbering.
func normalise(code string) string { return freshName.ReplaceAllString(code, "v") }

// runLua runs generated Lua under LuaJIT and returns its standard output.
func runLua(t *testing.T, code string) (string, error) {
	t.Helper()
	dir := t.TempDir()
	file := filepath.Join(dir, "main.lua")
	if err := os.WriteFile(file, []byte(code), 0o644); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "luajit", file)
	cmd.Dir = dir
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return string(out), fmt.Errorf("%v: %s", err, stderr.String())
	}
	return string(out), nil
}

func TestPreludeRuntime(t *testing.T) {
	code, err := compiler.Compile(`print(filter[@name])
print(filter[@doc])
xs := [1,2,3]
print(xs.filter(|n|{n > 1}), map(xs, |n|{n * 2}))
fun filter(xs, f)=
    return "local"
print(xs.filter(|n|{true}))
`)
	if err != nil {
		t.Fatal(err)
	}
	out, err := runLua(t, code)
	if err != nil || !strings.HasPrefix(out, "filter\nKeep the elements") || !strings.Contains(out, "[2, 3]") || !strings.Contains(out, "[2, 4, 6]") || !strings.HasSuffix(out, "local\n") {
		t.Fatalf("prelude: %q %v", out, err)
	}
}

// exampleFiles lists the standalone example programs.
func exampleFiles(t *testing.T) []string {
	t.Helper()
	const root = "../../examples"
	var out []string
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			if path == filepath.Join(root, "projects") {
				return filepath.SkipDir
			}
			return nil
		}
		if filepath.Ext(path) == ".simp" {
			out = append(out, path)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	sort.Strings(out)
	return out
}

// spanOf returns the span of the first occurrence of sub in the source.
func spanOf(t *testing.T, src *diag.Source, sub string) diag.Span {
	t.Helper()
	i := strings.Index(src.Text, sub)
	if i < 0 {
		t.Fatalf("%q is not in the source", sub)
	}
	return src.Span(i, i+len(sub))
}

// ---- differential test against the legacy compiler ----

// Every standalone example is lowered and compiled by the legacy emitter; both
// programs have to run the same and lower to the same Lua.
func TestExamplesMatchLegacyEmitter(t *testing.T) {
	if _, err := exec.LookPath("luajit"); err != nil {
		t.Skip("luajit is not installed")
	}
	files := exampleFiles(t)
	if len(files) == 0 {
		t.Fatal("no examples discovered")
	}
	for _, path := range files {
		t.Run(strings.TrimPrefix(filepath.ToSlash(path), "../../examples/"), func(t *testing.T) {
			text, err := os.ReadFile(path)
			if err != nil {
				t.Fatal(err)
			}
			legacy, _, err := compiler.CompileUnit(string(text))
			if err != nil {
				t.Fatalf("legacy compile: %v", err)
			}
			got := lowerSource(t, path, string(text))

			if legacy != got {
				if normalise(legacy) != normalise(got) {
					t.Errorf("lowered Lua differs from the legacy emitter\n--- legacy\n%s\n--- lower\n%s", legacy, got)
				} else {
					t.Logf("lowered Lua differs only in the numbering of fresh variables")
				}
			}

			wantOut, wantErr := runLua(t, compiler.WithRuntime("", legacy))
			gotOut, gotErr := runLua(t, compiler.WithRuntime("", got))
			if wantOut != gotOut {
				t.Errorf("stdout = %q, legacy stdout = %q", gotOut, wantOut)
			}
			if (wantErr == nil) != (gotErr == nil) {
				t.Errorf("run error = %v, legacy run error = %v", gotErr, wantErr)
			}
		})
	}
}

// ---- tolerant placeholders ----

func TestTolerantStatementPlaceholder(t *testing.T) {
	src, file, diags := parseSourceLenient(t, "broken.simp", "x := 1\ny := =\nz := 3\n")
	if len(diags) == 0 {
		t.Fatal("expected a syntax diagnostic")
	}
	placeholder, ok := file.Stmts[1].(*ast.ErrorStmt)
	if !ok {
		t.Fatalf("second statement is %T, want *ast.ErrorStmt", file.Stmts[1])
	}

	assertPanics(t, "lowering an ErrorStmt without Tolerant", func() {
		Unit(src, file, Env{}, Options{})
	})

	code, _ := Unit(src, file, Env{}, Options{Tolerant: true})
	want := "error(" + q("simp: "+placeholder.Message) + ")"
	if !strings.Contains(code, want) {
		t.Errorf("tolerant lowering = %q, want it to contain %q", code, want)
	}
	// The statements around the placeholder are still lowered.
	if !strings.Contains(code, `local v1 = R.num("1")`) || !strings.Contains(code, `local v2 = R.num("3")`) {
		t.Errorf("tolerant lowering lost the statements around the placeholder:\n%s", code)
	}
}

func TestTolerantExpressionPlaceholder(t *testing.T) {
	span := diag.Span{StartByte: 0, EndByte: 1}
	file := &ast.File{Stmts: []ast.Stmt{
		&ast.Decl{
			StmtBase: ast.StmtAt(span),
			Name:     "x",
			Value: &ast.ErrorExpr{
				ExprBase: ast.ExprAt(span),
				Code:     diag.CodeSyntax,
				Message:  "expected expression",
			},
		},
	}}
	src := diag.NewSource("broken.simp", "")

	assertPanics(t, "lowering an ErrorExpr without Tolerant", func() {
		Unit(src, file, Env{}, Options{})
	})

	code, _ := Unit(src, file, Env{}, Options{Tolerant: true})
	want := `local v1 = error("simp: expected expression")`
	if code != want+"\n" {
		t.Errorf("tolerant lowering = %q, want %q", code, want+"\n")
	}
}

func assertPanics(t *testing.T, what string, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Errorf("%s did not panic", what)
		}
	}()
	f()
}

// ---- stubs ----

const stubSource = "mod M:\n" +
	"    fun f(x)=\n" +
	"        a := 1\n" +
	"        b := 2\n" +
	"    c := 3\n"

func TestPlanStubsInnermostNodeWins(t *testing.T) {
	src, file := parseSource(t, "stub.simp", stubSource)
	fun := findFun(t, file, "f")
	declB := fun.Clauses[0].Body[1]

	stubs := PlanStubs(src, file, []diag.Diagnostic{
		diag.Errorf(src, spanOf(t, src, "b := 2"), diag.CodeUndefined, "undefined variable %q", "b"),
	})
	if len(stubs) != 1 {
		t.Fatalf("stubs = %v, want one entry", stubs)
	}
	if _, ok := stubs[declB.Span()]; !ok {
		t.Errorf("stubbed span = %v, want the statement %v", stubs, declB.Span())
	}
}

func TestPlanStubsUsesTheClause(t *testing.T) {
	src, file := parseSource(t, "stub.simp", stubSource)
	fun := findFun(t, file, "f")

	stubs := PlanStubs(src, file, []diag.Diagnostic{
		diag.Errorf(src, spanOf(t, src, "x)="), diag.CodeUndefined, "undefined variable %q", "x"),
	})
	if len(stubs) != 1 {
		t.Fatalf("stubs = %v, want one entry", stubs)
	}
	if _, ok := stubs[fun.Clauses[0].Span()]; !ok {
		t.Errorf("stubbed span = %v, want the clause %v", stubs, fun.Clauses[0].Span())
	}
}

func TestPlanStubsNeverStubsDeclarationsWhole(t *testing.T) {
	src, file := parseSource(t, "stub.simp", stubSource)
	mod := file.Stmts[0].(*ast.Mod)
	fun := findFun(t, file, "f")

	// A diagnostic on the mod or fun keyword is outside every clause and every
	// inner statement, and neither declaration is a stub target.
	for _, d := range []diag.Diagnostic{
		diag.Errorf(src, spanOf(t, src, "mod M"), diag.CodeNameCase, "bad module name"),
		diag.Errorf(src, spanOf(t, src, "fun f"), diag.CodeNameCase, "bad function name"),
	} {
		if stubs := PlanStubs(src, file, []diag.Diagnostic{d}); len(stubs) != 0 {
			t.Errorf("stubs = %v, want none for %q", stubs, diag.MessageOf(d))
		}
	}

	// A diagnostic inside the module body but outside a function still picks
	// the statement, never the module.
	stubs := PlanStubs(src, file, []diag.Diagnostic{
		diag.Errorf(src, spanOf(t, src, "c := 3"), diag.CodeUndefined, "undefined variable %q", "c"),
	})
	if _, ok := stubs[mod.Span()]; ok {
		t.Error("the module declaration was stubbed as a whole")
	}
	if len(stubs) != 1 {
		t.Fatalf("stubs = %v, want one entry", stubs)
	}
	if _, ok := stubs[mod.Body[1].Span()]; !ok {
		t.Errorf("stubbed span = %v, want the statement %v", stubs, mod.Body[1].Span())
	}
	if _, ok := stubs[fun.Span()]; ok {
		t.Error("the function declaration was stubbed as a whole")
	}
}

func TestPlanStubsFirstErrorWins(t *testing.T) {
	src, file := parseSource(t, "stub.simp", stubSource)
	fun := findFun(t, file, "f")
	stmt := fun.Clauses[0].Body[1]

	stubs := PlanStubs(src, file, []diag.Diagnostic{
		diag.Errorf(src, spanOf(t, src, "b := 2"), diag.CodeUndefined, "first"),
		diag.Errorf(src, spanOf(t, src, "2"), diag.CodeUndeclaredAssign, "second"),
	})
	if len(stubs) != 1 {
		t.Fatalf("stubs = %v, want one entry", stubs)
	}
	want := "simp: undefined-variable: first (stub.simp:4:9)"
	if got := stubs[stmt.Span()]; got != want {
		t.Errorf("stub message = %q, want %q", got, want)
	}
}

func TestPlanStubsIgnoresWarnings(t *testing.T) {
	src, file := parseSource(t, "stub.simp", stubSource)
	warning := diag.Warningf(src, spanOf(t, src, "b := 2"), diag.CodeUndefined, "unused")
	if stubs := PlanStubs(src, file, []diag.Diagnostic{warning}); len(stubs) != 0 {
		t.Errorf("stubs = %v, want none for a warning", stubs)
	}
}

func TestUnitStubsStatements(t *testing.T) {
	src, file := parseSource(t, "stub.simp", "fun f()=\n    a := 1\n    return a\n")
	fun := findFun(t, file, "f")
	body := fun.Clauses[0].Body
	stubs := map[diag.Span]string{body[0].Span(): "simp: broken (stub.simp:2:5)"}

	code, _ := Unit(src, file, Env{}, Options{Stubs: stubs})
	if !strings.Contains(code, `error("simp: broken (stub.simp:2:5)")`) {
		t.Errorf("stubbed statement was not replaced:\n%s", code)
	}
	if strings.Contains(code, `R.num("1")`) {
		t.Errorf("stubbed statement was still lowered:\n%s", code)
	}
	if !strings.Contains(code, `do return R["a"] end`) {
		t.Errorf("the statements around the stub were lost:\n%s", code)
	}
}

func TestUnitStubsClause(t *testing.T) {
	src, file := parseSource(t, "stub.simp", "fun f(x)=\n    return x\n")
	fun := findFun(t, file, "f")
	stubs := map[diag.Span]string{fun.Clauses[0].Span(): "simp: broken clause"}

	code, _ := Unit(src, file, Env{}, Options{Stubs: stubs})
	if !strings.Contains(code, `error("simp: broken clause")`) {
		t.Errorf("stubbed clause was not replaced:\n%s", code)
	}
	// The clause keeps its parameters, so the function still has a shape.
	if !strings.Contains(code, `R.patternArgs(A,K,{"x"},false,false)`) {
		t.Errorf("the stubbed clause lost its parameters:\n%s", code)
	}
	if strings.Contains(code, "do return v2 end") {
		t.Errorf("the body of a stubbed clause was still lowered:\n%s", code)
	}
}

func TestUnitStubsGeneratorClause(t *testing.T) {
	src, file := parseSource(t, "stub.simp", "fun g(n)=\n    for i in range(n):\n        yield i\n")
	fun := findFun(t, file, "g")
	stubs := map[diag.Span]string{fun.Clauses[0].Span(): "simp: broken generator"}

	code, _ := Unit(src, file, Env{}, Options{Stubs: stubs})
	if !strings.Contains(code, "return R.generator(function(emitValue)") {
		t.Errorf("a stubbed generator clause lost its generator form:\n%s", code)
	}
	if !strings.Contains(code, `error("simp: broken generator")`) {
		t.Errorf("the stub is missing from the generator:\n%s", code)
	}
}

func TestUnitNeverStubsDeclarationsWhole(t *testing.T) {
	src, file := parseSource(t, "stub.simp", stubSource)
	mod := file.Stmts[0].(*ast.Mod)
	fun := findFun(t, file, "f")
	stubs := map[diag.Span]string{
		mod.Span(): "simp: module",
		fun.Span(): "simp: function",
	}

	code, _ := Unit(src, file, Env{}, Options{Stubs: stubs})
	if strings.Contains(code, "simp: module") || strings.Contains(code, "simp: function") {
		t.Errorf("a declaration was stubbed as a whole:\n%s", code)
	}
	if !strings.Contains(code, `R.fn("f"`) {
		t.Errorf("the function declaration was lost:\n%s", code)
	}
}

func findFun(t *testing.T, file *ast.File, name string) *ast.Fun {
	t.Helper()
	var found *ast.Fun
	var walk func([]ast.Stmt)
	walk = func(stmts []ast.Stmt) {
		for _, s := range stmts {
			switch s := s.(type) {
			case *ast.Fun:
				if s.Name == name {
					found = s
				}
				for i := range s.Clauses {
					walk(s.Clauses[i].Body)
				}
			case *ast.Mod:
				walk(s.Body)
			}
		}
	}
	walk(file.Stmts)
	if found == nil {
		t.Fatalf("no function named %q", name)
	}
	return found
}

// ---- C names ----

func TestCNames(t *testing.T) {
	for _, tc := range []struct {
		name, src string
		want      []string
	}{
		{"member call", "print(C.abs(-12))\n", []string{"abs"}},
		{"literal name", "print(C(\"strlen\", \"abcd\"))\n", []string{"strlen"}},
		{"raw literal name", "print(C(`puts`, \"hi\"))\n", []string{"puts"}},
		{"first use order without duplicates", "C.a()\nC.b()\nC.a()\n", []string{"a", "b"}},
		{"nested arguments", "C.a(C.b())\n", []string{"a", "b"}},
		{"shadowed C is not the builtin", "C := 1\nprint(C.abs(2))\n", nil},
		{"interpolated name is not a C name", "print(C(\"a{b}\"))\n", nil},
		{"escaped name is not a C name", "print(C(\"a\\\\nb\"))\n", nil},
		{"parenthesised name is not a C name", "print(C((\"abs\")))\n", nil},
		{"invalid identifier is not a C name", "print(C(\"not a name\"))\n", nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			src, file := parseSource(t, "c.simp", tc.src)
			_, got := Unit(src, file, Env{}, Options{})
			if len(got) != len(tc.want) {
				t.Fatalf("cnames = %v, want %v", got, tc.want)
			}
			for i := range got {
				if got[i] != tc.want[i] {
					t.Fatalf("cnames = %v, want %v", got, tc.want)
				}
			}
		})
	}
}
