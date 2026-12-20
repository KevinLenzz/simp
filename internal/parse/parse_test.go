package parse

import (
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/syntax"
)

// ---- helpers ----

func TestTypeArgumentDiagnostics(t *testing.T) {
	for _, tc := range []struct{ annotation, reason string }{
		{"List[Book]", "List'Book"},
		{"Book%{aa}", "expected atom"},
		{"Book%{@aa,@aa}", "duplicate map key"},
	} {
		_, ds := parseSource(t, "fun f(x:"+tc.annotation+")=\n    return x\n")
		if len(ds) == 0 || !strings.Contains(diag.MessageOf(ds[0]), tc.reason) {
			t.Errorf("%s: %v", tc.annotation, ds)
		}
	}
}

func parseSource(t *testing.T, src string) (*ast.File, diag.List) {
	t.Helper()
	s := diag.NewSource("t.simp", src)
	toks, diags := syntax.Tokens(s)
	if len(diags) > 0 {
		t.Fatalf("lex %q: %v", src, diags)
	}
	file, diags := File(s, toks)
	if file == nil {
		t.Fatalf("File(%q) returned nil", src)
	}
	return file, diags
}

func dumpOf(t *testing.T, src string) string {
	t.Helper()
	file, diags := parseSource(t, src)
	if len(diags) > 0 {
		t.Fatalf("parse %q: %v", src, diags)
	}
	return Dump(file)
}

// nodesOf collects every node of one type, in source order.
func nodesOf[T ast.Node](root ast.Node) []T {
	var out []T
	var walk func(ast.Node)
	walk = func(n ast.Node) {
		if v, ok := n.(T); ok {
			out = append(out, v)
		}
		for _, c := range children(n) {
			walk(c)
		}
	}
	walk(root)
	return out
}

func checkTable(t *testing.T, cases []struct{ name, src, want string }) {
	t.Helper()
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := dumpOf(t, tc.src); got != tc.want {
				t.Errorf("Dump(%q) =\n%s\nwant\n%s", tc.src, got, tc.want)
			}
		})
	}
}

// ---- examples ----

// Every example, including the project sources, has to lex and parse without
// a diagnostic.
func TestExamples(t *testing.T) {
	const root = "../../examples"
	count := 0
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() || filepath.Ext(path) != ".simp" {
			return nil
		}
		count++
		t.Run(strings.TrimPrefix(filepath.ToSlash(path), root+"/"), func(t *testing.T) {
			data, err := os.ReadFile(path)
			if err != nil {
				t.Fatal(err)
			}
			src := diag.NewSource(path, string(data))
			toks, diags := syntax.Tokens(src)
			if len(diags) > 0 {
				t.Fatalf("lex: %v", diags)
			}
			file, diags := File(src, toks)
			if file == nil {
				t.Fatal("File returned nil")
			}
			for _, d := range diags {
				t.Errorf("%d:%d: %s: %s", d.Range.Start.Line+1, d.Range.Start.Character+1, diag.CodeOf(d), diag.MessageOf(d))
			}
		})
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if count == 0 {
		t.Fatal("no examples discovered")
	}
}

// ---- statements ----

func TestStatements(t *testing.T) {
	checkTable(t, []struct{ name, src, want string }{
		{"declaration", "x := 1\n", `(File (Decl name=x (Number 1)))`},
		{"typed declaration", "x:Int = 1\n", `(File (Decl name=x type="Int" (Number 1)))`},
		{"typed map declaration", "u:User={a:1}\n", `(File (Decl name=u type="User" (MapLit type="User" (Entry (Atom a) (Number 1)))))`},
		{"decorated declaration", "@dec\nx := 1\n", `(File (Decl name=x (Decorator (Ident dec)) (Number 1)))`},
		{"decorator with arguments", "@dec(1)\nx := 1\n", `(File (Decl name=x (Decorator (Call (Ident dec) (Arg pos (Number 1)))) (Number 1)))`},
		{"tuple destructuring", "a, b := (1, 2)\n", `(File (Destructure (PSeq Tuple (PVar a) (PVar b)) (Tuple (Number 1) (Number 2))))`},
		{"list destructuring", "[a, Some(b)] := v\n", `(File (Destructure (PSeq List (PVar a) (PTag Some (PVar b))) (Ident v)))`},
		{"assignment", "x = 1\n", `(File (Assign (TIdent x) (Number 1)))`},
		{"field assignment", "x.y = 1\n", `(File (Assign (TField (TIdent x) name=y) (Number 1)))`},
		{"index assignment", "x[0] = 1\n", `(File (Assign (TIndex (TIdent x) (Number 0)) (Number 1)))`},
		{"assignment chain", "x.y[0].z = 1\n", `(File (Assign (TField (TIndex (TField (TIdent x) name=y) (Number 0)) name=z) (Number 1)))`},
		{"expression statement", "f(1)\n", `(File (ExprStmt (Call (Ident f) (Arg pos (Number 1)))))`},
		{"return", "return 1\n", `(File (Return (Number 1)))`},
		{"bare return", "return\n", `(File (Return))`},
		{"yield", "yield 1\n", `(File (Yield (Number 1)))`},
		{"go", "go f(1)\n", `(File (Go (Call (Ident f) (Arg pos (Number 1)))))`},
		{"go dot call", "go f.g(1)\n", `(File (Go (DotCall (Ident f) name=g (Arg pos (Number 1)))))`},
		{"send", "ch <- 1\n", `(File (Send (Ident ch) (Number 1)))`},
		{"tag value", "x := @add(5)\n", `(File (Decl name=x (Tag add (Arg pos (Number 5)))))`},
		{"spawn actor", "p := spawn Counter(1) as @counter\n", `(File (Decl name=p (Spawn (Call (Ident Counter) (Arg pos (Number 1))) as=counter)))`},
		{"actor declaration", "actor Counter(initial):\n    state count: Int = initial\n    on @add(n) when n > 0:\n        count = count + n\n",
			`(File (Actor Counter (Params (Item (PVar initial))) (State count type="Int" (Ident initial)) (On (PTag add (PVar n)) (Guard (Binary > (Ident n) (Number 0))) (Body (Assign (TIdent count) (Binary + (Ident count) (Ident n)))))))`},
		{"send to an index", "ch[0] <- 1\n", `(File (Send (Index (Ident ch) (Number 0)) (Number 1)))`},
		{"break", "break\n", `(File (Break))`},
		{"break label", "break out\n", `(File (Break out))`},
		{"loop expression", "x := loop:\n    break 5\ny := 1\n",
			`(File (Decl name=x (LoopExpr loop (Body (Break (Number 5))))) (Decl name=y (Number 1)))`},
		{"for expression", "x := for i in xs:\n    break i\n",
			`(File (Decl name=x (LoopExpr for (PVar i) (Ident xs) (Body (Break (Ident i))))))`},
		{"while value break", "while true:\n    break 5\n",
			`(File (While (Bool true) (Body (Break (Number 5)))))`},
		{"type alias", "typedef UserId = Int\nfun f(x:UserId)=\n    return x\n",
			`(File (TypeAlias UserId Int) (Fun f (Clause (Params (Item (PVar x type="Int"))) (Body (Return (Ident x))))))`},
		{"generic type alias", "typedef Box'T = List'T\nfun f(x:Box'Int)=\n    return x\n",
			`(File (TypeAlias Box generic='T List'T) (Fun f (Clause (Params (Item (PVar x type="List'Int"))) (Body (Return (Ident x))))))`},
		{"labeled block", "out:\n    break out\n", `(File (Labeled out (Body (Break out))))`},
		{"labeled block keyword", "block out:\n    break out\n", `(File (Labeled out (Body (Break out))))`},
		{"if", "if a:\n    b\n", `(File (If (Ident a) (Then (ExprStmt (Ident b)))))`},
		{"if elif else", "if a:\n    b\nelif c:\n    d\nelse:\n    e\n",
			`(File (If (Ident a) (Then (ExprStmt (Ident b))) (Elif (Ident c) (Body (ExprStmt (Ident d)))) (Else (ExprStmt (Ident e)))))`},
		{"while", "while a:\n    b\n", `(File (While (Ident a) (Body (ExprStmt (Ident b)))))`},
		{"loop", "loop:\n    b\n", `(File (Loop (Body (ExprStmt (Ident b)))))`},
		{"for", "for i in x:\n    b\n", `(File (For (PVar i) (Ident x) (Body (ExprStmt (Ident b)))))`},
		{"for tuple pattern", "for i, j in x:\n    b\n", `(File (For (PSeq Tuple (PVar i) (PVar j)) (Ident x) (Body (ExprStmt (Ident b)))))`},
		{"efor tuple pattern", "efor i, j in x:\n    b\n", `(File (For enumerate (PSeq Tuple (PVar i) (PVar j)) (Ident x) (Body (ExprStmt (Ident b)))))`},
		{"inline if expression", "x := if a: 1 else: 2\n", `(File (Decl name=x (IfExpr (Ident a) (Then (ExprStmt (Number 1))) (Else (ExprStmt (Number 2))))))`},
		{"block if expression", "x := if a:\n    1\nelif b:\n    2\nelse:\n    3\ny := 4\n",
			`(File (Decl name=x (IfExpr (Ident a) (Then (ExprStmt (Number 1))) (Elif (Ident b) (Body (ExprStmt (Number 2)))) (Else (ExprStmt (Number 3))))) (Decl name=y (Number 4)))`},
		{"return if expression", "return if a:\n    1\nelse:\n    2\n",
			`(File (Return (IfExpr (Ident a) (Then (ExprStmt (Number 1))) (Else (ExprStmt (Number 2))))))`},
		{"if expression argument", "print(if a: 1 else: 2)\n",
			`(File (ExprStmt (Call (Ident print) (Arg pos (IfExpr (Ident a) (Then (ExprStmt (Number 1))) (Else (ExprStmt (Number 2))))))))`},
		{"match expression", "x := match y:\n    Ok(v) => v\n    Err(_) => 0\nz := 1\n",
			`(File (Decl name=x (MatchExpr (Subject (Ident y)) (Arm (PTag Ok (PVar v)) (Body (ExprStmt (Ident v)))) (Arm (PTag Err (PWild)) (Body (ExprStmt (Number 0)))))) (Decl name=z (Number 1)))`},
		{"match expression block arm", "x := match y:\n    Some(v) =>\n        out := v + 1\n        out\n    None => 0\n",
			`(File (Decl name=x (MatchExpr (Subject (Ident y)) (Arm (PTag Some (PVar v)) (Body (Decl name=out (Binary + (Ident v) (Number 1))) (ExprStmt (Ident out)))) (Arm (PLit (Ident None)) (Body (ExprStmt (Number 0)))))))`},
		{"match statement arm", "match x:\n    1 => print(1)\n",
			`(File (Match (Subject (Ident x)) (Arm (PLit (Number 1)) (Body (ExprStmt (Call (Ident print) (Arg pos (Number 1))))))))`},
		{"match block arm", "match x:\n    1 =>\n        print(1)\n",
			`(File (Match (Subject (Ident x)) (Arm (PLit (Number 1)) (Body (ExprStmt (Call (Ident print) (Arg pos (Number 1))))))))`},
		{"match discard arm", "match x:\n    _ => _\n", `(File (Match (Subject (Ident x)) (Arm (PWild) discard (Body))))`},
		{"match guard", "match x:\n    a when b => _\n", `(File (Match (Subject (Ident x)) (Arm (PVar a) (Guard (Ident b)) discard (Body))))`},
		{"match several subjects", "match x, y:\n    a, b => _\n",
			`(File (Match (Subject (Ident x)) (Subject (Ident y)) (Arm (PSeq Tuple (PVar a) (PVar b)) discard (Body))))`},
		{"select receive", "select:\n    case <-ch:\n        print(1)\n",
			`(File (Select (Case recv (Ident ch) (Body (ExprStmt (Call (Ident print) (Arg pos (Number 1))))))))`},
		{"select binding", "select:\n    case v := <-ch:\n        print(v)\n",
			`(File (Select (Case recv binding=v (Ident ch) (Body (ExprStmt (Call (Ident print) (Arg pos (Ident v))))))))`},
		{"select send", "select:\n    case ch <- 1:\n        print(1)\n",
			`(File (Select (Case send (Ident ch) (Number 1) (Body (ExprStmt (Call (Ident print) (Arg pos (Number 1))))))))`},
		{"select default", "select:\n    default:\n        print(1)\n",
			`(File (Select (Case default (Body (ExprStmt (Call (Ident print) (Arg pos (Number 1))))))))`},
	})
}

// ---- expressions ----

func TestExpressions(t *testing.T) {
	checkTable(t, []struct{ name, src, want string }{
		{"precedence", "1 + 2 * 3\n", `(File (ExprStmt (Binary + (Number 1) (Binary * (Number 2) (Number 3)))))`},
		{"left associative", "1 - 2 - 3\n", `(File (ExprStmt (Binary - (Binary - (Number 1) (Number 2)) (Number 3))))`},
		{"power is right associative", "2 ** 3 ** 4\n", `(File (ExprStmt (Binary ** (Number 2) (Binary ** (Number 3) (Number 4)))))`},
		{"unary minus below power", "-2 ** 2\n", `(File (ExprStmt (Unary - (Binary ** (Number 2) (Number 2)))))`},
		{"and binds tighter than or", "a and b or c\n", `(File (ExprStmt (Binary or (Binary and (Ident a) (Ident b)) (Ident c))))`},
		{"ampersands normalize", "a && b\n", `(File (ExprStmt (Binary and (Ident a) (Ident b))))`},
		{"not in", "a not in b\n", `(File (ExprStmt (Binary in negate (Ident a) (Ident b))))`},
		{"is not", "a is not b\n", `(File (ExprStmt (Binary is negate (Ident a) (Ident b))))`},
		{"is", "a is b\n", `(File (ExprStmt (Binary is (Ident a) (Ident b))))`},
		{"not", "not a\n", `(File (ExprStmt (Unary not (Ident a))))`},
		{"bang", "!a\n", `(File (ExprStmt (Unary ! (Ident a))))`},
		{"unary plus", "+a\n", `(File (ExprStmt (Unary + (Ident a))))`},
		{"receive", "<-ch\n", `(File (ExprStmt (Receive (Ident ch))))`},
		{"bitwise or", "a | b\n", `(File (ExprStmt (Binary | (Ident a) (Ident b))))`},
		{"call arguments", "f(1, *a, **k, n=2)\n",
			`(File (ExprStmt (Call (Ident f) (Arg pos (Number 1)) (Arg spread (Ident a)) (Arg kwspread (Ident k)) (Arg named name=n (Number 2)))))`},
		{"postfix chain", "a.b[0].c(1)?\n",
			`(File (ExprStmt (Propagate (DotCall (Index (Field (Ident a) name=b) (Number 0)) name=c (Arg pos (Number 1))))))`},
		{"field", "a.b\n", `(File (ExprStmt (Field (Ident a) name=b)))`},
		{"atom", "x := @name\n", `(File (Decl name=x (Atom name)))`},
		{"booleans", "true\nFalse\n", `(File (ExprStmt (Bool true)) (ExprStmt (Bool false)))`},
		{"number", "1.5e3\n", `(File (ExprStmt (Number 1.5e3)))`},
		{"private name", "$v\n", `(File (ExprStmt (Ident $v)))`},
		{"list", "[1, 2,]\n", `(File (ExprStmt (List (Number 1) (Number 2))))`},
		{"empty list", "[]\n", `(File (ExprStmt (List)))`},
		{"map keys", "{a: 1, [@b]: 2, @c, 1: 3}\n",
			`(File (ExprStmt (MapLit (Entry (Atom a) (Number 1)) (Entry (Atom b) (Number 2)) (Entry (Atom c) (Ident c)) (Entry (Number 1) (Number 3)))))`},
		{"empty map", "{}\n", `(File (ExprStmt (MapLit)))`},
		{"typed map", "T%{a: 1}\n", `(File (ExprStmt (MapLit type="T" (Entry (Atom a) (Number 1)))))`},
		{"empty tuple", "()\n", `(File (ExprStmt (Tuple)))`},
		{"grouping is not a tuple", "(a)\n", `(File (ExprStmt (Ident a)))`},
		{"tuple", "(a, b)\n", `(File (ExprStmt (Tuple (Ident a) (Ident b))))`},
		{"closure", "||{1}\n", `(File (ExprStmt (Closure (Params) (ExprStmt implicit (Number 1)))))`},
		{"closure parameters", "|x, *a, **k|{x; a}\n",
			`(File (ExprStmt (Closure (Params (Item (PVar x)) (Rest *(PVar a)) (Kw **(PVar k))) (ExprStmt (Ident x)) (ExprStmt implicit (Ident a)))))`},
		{"closure annotation", "|x, y: Int|{1}\n",
			`(File (ExprStmt (Closure (Params (Item (PVar x type="Int")) (Item (PVar y type="Int"))) (ExprStmt implicit (Number 1)))))`},
		{"closure with decorators", "||{@d x := 1; x}\n",
			`(File (ExprStmt (Closure (Params) (Decl name=x (Decorator (Ident d)) (Number 1)) (ExprStmt implicit (Ident x)))))`},
		{"closure with an early return", "||{return 1; 2}\n",
			`(File (ExprStmt (Closure (Params) (Return (Number 1)) (ExprStmt implicit (Number 2)))))`},
	})
}

// ---- strings ----

func TestDefaultParameters(t *testing.T) {
	got := dumpOf(t, "fun greet(name, greeting: Str \\\\ \"Hello\")=\n    return name\n")
	want := `(File (Fun greet (Clause (Params (Item (PVar name type="Str")) (Item (PVar greeting type="Str")) (Default (Str (Text "Hello")))) (Body (Return (Ident name))))))`
	if got != want {
		t.Fatalf("default dump:\n%s\nwant\n%s", got, want)
	}
	for _, tc := range []struct{ src, want string }{
		{"fun f(a \\\\ 1, b)=\n    return a\n", "required parameter cannot follow a default parameter"},
		{"fun f([a] \\\\ [])=\n    return a\n", "default parameter must be a simple name"},
		{"fun f(a \\\\ 1, *rest)=\n    return a\n", "default parameters cannot be followed by * or **"},
		{"f := |a \\\\ 1|{a}\n", "default parameters are only supported on named functions"},
	} {
		t.Run(tc.src, func(t *testing.T) {
			_, ds := parseSource(t, tc.src)
			if len(ds) == 0 || !strings.Contains(diag.MessageOf(ds[0]), tc.want) {
				t.Fatalf("diagnostics = %v, want %q", ds, tc.want)
			}
		})
	}
}

func TestTypeAliasDiagnostics(t *testing.T) {
	for _, tc := range []struct{ src, want string }{
		{"typedef lower = Int\n", "expected uppercase type alias name"},
		{"typedef Age = Int\ntypedef Age = Str\n", "duplicate type alias"},
	} {
		_, ds := parseSource(t, tc.src)
		if len(ds) == 0 || !strings.Contains(diag.MessageOf(ds[0]), tc.want) {
			t.Fatalf("diagnostics = %v, want %q", ds, tc.want)
		}
	}
}

func TestInvalidPatternDiagnostics(t *testing.T) {
	for _, tc := range []struct{ src, want string }{
		{"fun f([| tail])=\n    return 1\n", "list tail needs an element before |"},
		{"fun f([a, | tail])=\n    return 1\n", "list tail needs an element before |"},
		{"fun f((a | tail))=\n    return 1\n", "tuple pattern cannot have a | tail"},
		{"fun f(1 <> rest)=\n    return 1\n", "string prefix pattern requires a string literal"},
		{"fun f(\"a{x}\" <> rest)=\n    return 1\n", "without interpolation"},
	} {
		t.Run(tc.src, func(t *testing.T) {
			_, ds := parseSource(t, tc.src)
			if len(ds) != 1 || !strings.Contains(diag.MessageOf(ds[0]), tc.want) {
				t.Fatalf("diagnostics = %v, want %q", ds, tc.want)
			}
		})
	}
	// An escaped brace is literal text, not interpolation.
	if got := dumpOf(t, "match s:\n    \"a\\{x}\" <> rest => rest\n"); !strings.Contains(got, `(PPrefix (Str (Text "a{x}")) (PVar rest))`) {
		t.Fatalf("escaped brace prefix: %s", got)
	}
}

func TestStrings(t *testing.T) {
	checkTable(t, []struct{ name, src, want string }{
		{"interpolation", "x := \"a{b}c\"\n", `(File (Decl name=x (Str (Text "a") (Interp (Ident b)) (Text "c"))))`},
		{"dollar interpolation", "x := \"a${b}c\"\n", `(File (Decl name=x (Str (Text "a") (Interp (Ident b)) (Text "c"))))`},
		{"hash interpolation", "x := \"a#{b}c\"\n", `(File (Decl name=x (Str (Text "a") (Interp (Ident b)) (Text "c"))))`},
		{"interpolated call", "x := \"{f(1)}\"\n", `(File (Decl name=x (Str (Interp (Call (Ident f) (Arg pos (Number 1)))))))`},
		{"escaped brace", "x := \"a\\{b}c\"\n", `(File (Decl name=x (Str (Text "a{b}c"))))`},
		{"escapes", "x := \"a\\nb\"\n", `(File (Decl name=x (Str (Text "a\nb"))))`},
		{"empty string", "x := \"\"\n", `(File (Decl name=x (Str)))`},
		{"raw string", "x := `raw {x}`\n", `(File (Decl name=x (Str raw (Text "raw {x}"))))`},
		{"margin", "x := \"\"\"a\n  |b\"\"\"\n", `(File (Decl name=x (Str (Text "a\nb"))))`},
		{"margin with interpolation", "x := \"\"\"a\n  |{b}\"\"\"\n", `(File (Decl name=x (Str (Text "a\n") (Interp (Ident b)))))`},
		{"single line has no margin", "x := \"|a\"\n", `(File (Decl name=x (Str (Text "|a"))))`},
	})
}

// ---- patterns ----

func TestPatterns(t *testing.T) {
	checkTable(t, []struct{ name, src, want string }{
		{"list pattern", "match x:\n    [1, 2] => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PSeq List (PLit (Number 1)) (PLit (Number 2))) discard (Body))))`},
		{"tuple pattern", "match x:\n    (1, 2) => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PSeq Tuple (PLit (Number 1)) (PLit (Number 2))) discard (Body))))`},
		{"map pattern", "match x:\n    {a: b} => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PMap (Key (Atom a)) (Item (PVar b))) discard (Body))))`},
		{"atom key pattern", "match x:\n    {@a: b} => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PMap (Key (Atom a)) (Item (PVar b))) discard (Body))))`},
		{"shorthand key pattern", "match x:\n    {a} => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PMap (Key (Atom a)) (Item (PVar a))) discard (Body))))`},
		{"computed key pattern", "match x:\n    {[k]: v} => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PMap (Key (Ident k)) (Item (PVar v))) discard (Body))))`},
		{"literal key pattern", "match x:\n    {1: v} => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PMap (Key (Number 1)) (Item (PVar v))) discard (Body))))`},
		{"tag pattern", "match x:\n    Some(v) => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PTag Some (PVar v)) discard (Body))))`},
		{"typed map pattern", "match x:\n    T%{a: b} => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PMap type="T" (Key (Atom a)) (Item (PVar b))) discard (Body))))`},
		{"pin pattern", "match x:\n    ^y => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PLit (Ident y)) discard (Body))))`},
		{"private pin pattern", "match x:\n    $y => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PLit (Ident y)) discard (Body))))`},
		{"string pattern", "match x:\n    \"s\" => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PLit (Str (Text "s"))) discard (Body))))`},
		{"list tail pattern", "match x:\n    [head | tail] => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PSeq List (PVar head) (Rest (PVar tail))) discard (Body))))`},
		{"list multi-head tail pattern", "match x:\n    [first, second | rest] => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PSeq List (PVar first) (PVar second) (Rest (PVar rest))) discard (Body))))`},
		{"empty list pattern", "match x:\n    [] => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PSeq List) discard (Body))))`},
		{"string prefix pattern", "match x:\n    \"/api/\" <> rest => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PPrefix (Str (Text "/api/")) (PVar rest)) discard (Body))))`},
		{"string prefix plus pattern", "match x:\n    \"/api/\" + rest => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PPrefix (Str (Text "/api/")) (PVar rest)) discard (Body))))`},
		{"string prefix concat pattern", "match x:\n    \"/api/\" .. rest => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PPrefix (Str (Text "/api/")) (PVar rest)) discard (Body))))`},
		{"nested function head patterns", "fun handle(User%{items:[head | tail]}, \"/v1/\" <> rest)=\n    return rest\n",
			`(File (Fun handle (Clause (Params (Item (PMap type="User" (Key (Atom items)) (Item (PSeq List (PVar head) (Rest (PVar tail)))))) (Item (PPrefix (Str (Text "/v1/")) (PVar rest)))) (Body (Return (Ident rest))))))`},
		{"negative number pattern", "match x:\n    -1 => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PLit (Unary - (Number 1))) discard (Body))))`},
		{"none pattern", "match x:\n    None => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PLit (Ident None)) discard (Body))))`},
		{"boolean pattern", "match x:\n    true => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PLit (Bool true)) discard (Body))))`},
		{"atom pattern", "match x:\n    @a => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PLit (Atom a)) discard (Body))))`},
		{"wildcard pattern", "match x:\n    _ => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PWild) discard (Body))))`},
		{"variable pattern", "match x:\n    a => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PVar a) discard (Body))))`},
		{"repeated variable pattern", "match x:\n    a, a => _\n",
			`(File (Match (Subject (Ident x)) (Arm (PSeq Tuple (PVar a) (PVar a)) discard (Body))))`},
	})
}

// ---- functions, operators and modules ----

func TestDeclarations(t *testing.T) {
	checkTable(t, []struct{ name, src, want string }{
		{"function", "fun f(x)=\n    x\n", `(File (Fun f (Clause (Params (Item (PVar x))) (Body (ExprStmt (Ident x))))))`},
		{"operator", "op +(a, b)=\n    1\n",
			`(File (Fun + op (Clause (Params (Item (PVar a)) (Item (PVar b))) (Body (ExprStmt (Number 1))))))`},
		{"generics", "fun f'a(x: 'a): 'a=\n    x\n",
			`(File (Fun f generic='a (Clause (Params (Item (PVar x type="'a"))) result="'a" (Body (ExprStmt (Ident x))))))`},
		{"result type", "fun f(): Int=\n    1\n", `(File (Fun f (Clause (Params) result="Int" (Body (ExprStmt (Number 1))))))`},
		{"guard", "fun f(x) when x > 1 =\n    1\n",
			`(File (Fun f (Clause (Params (Item (PVar x))) (Guard (Binary > (Ident x) (Number 1))) (Body (ExprStmt (Number 1))))))`},
		{"rest and keyword parameters", "fun f(*args, **kwargs)=\n    1\n",
			`(File (Fun f (Clause (Params (Rest *(PVar args)) (Kw **(PVar kwargs))) (Body (ExprStmt (Number 1))))))`},
		{"shared annotation", "fun f(a, b: Int)=\n    1\n",
			`(File (Fun f (Clause (Params (Item (PVar a type="Int")) (Item (PVar b type="Int"))) (Body (ExprStmt (Number 1))))))`},
		{"merged clauses", "fun f(1)=\n    1\nfun f(2)=\n    2\n",
			`(File (Fun f (Clause (Params (Item (PLit (Number 1)))) (Body (ExprStmt (Number 1)))) (Clause (Params (Item (PLit (Number 2)))) (Body (ExprStmt (Number 2))))))`},
		{"different names do not merge", "fun f(1)=\n    1\nfun g(2)=\n    2\n",
			`(File (Fun f (Clause (Params (Item (PLit (Number 1)))) (Body (ExprStmt (Number 1))))) (Fun g (Clause (Params (Item (PLit (Number 2)))) (Body (ExprStmt (Number 2))))))`},
		{"a decorator starts a new declaration", "fun f(1)=\n    1\n@d\nfun f(2)=\n    2\n",
			`(File (Fun f (Clause (Params (Item (PLit (Number 1)))) (Body (ExprStmt (Number 1))))) (Fun f (Decorator (Ident d)) (Clause (Params (Item (PLit (Number 2)))) (Body (ExprStmt (Number 2))))))`},
		{"documented function", "(* adds *)\nfun f()=\n    1\n",
			`(File (Fun f doc="adds" (Clause (Params) (Body (ExprStmt (Number 1))))))`},
		{"decorated function", "@log\n@wrap(1)\nfun f()=\n    1\n",
			`(File (Fun f (Decorator (Ident log)) (Decorator (Call (Ident wrap) (Arg pos (Number 1)))) (Clause (Params) (Body (ExprStmt (Number 1))))))`},
		{"module", "mod M:\n    x := 1\n", `(File (Mod M (Body (Decl name=x (Number 1)))))`},
		{"use", "use M\n", `(File (Use (Item M)))`},
		{"use all", "use M...\n", `(File (Use (Item M ...)))`},
		{"use path", "use M.f.g\n", `(File (Use (Item M (Next (Item f (Next (Item g)))))))`},
		{"use group", "use M.{a, b...}\n", `(File (Use (Item M (Group (Item a)) (Group (Item b ...)))))`},
		{"use nested group", "use M.{a.{b, c}}\n", `(File (Use (Item M (Group (Item a (Group (Item b)) (Group (Item c)))))))`},
		{"use group with a trailing comma", "use M.{a,}\n", `(File (Use (Item M (Group (Item a)))))`},
	})
}

// ---- positions ----

func checkSpan(t *testing.T, name string, got diag.Span, startRow, startCol, endRow, endCol uint32) {
	t.Helper()
	want := diag.Span{
		Start: diag.Point{Row: startRow, Column: startCol},
		End:   diag.Point{Row: endRow, Column: endCol},
	}
	if got.Start != want.Start || got.End != want.End {
		t.Errorf("%s spans %d:%d..%d:%d, want %d:%d..%d:%d",
			name, got.Start.Row, got.Start.Column, got.End.Row, got.End.Column,
			startRow, startCol, endRow, endCol)
	}
}

func TestSpans(t *testing.T) {
	src := "x := 1\ny := f(2)\n"
	file, diags := parseSource(t, src)
	if len(diags) > 0 {
		t.Fatal(diags)
	}
	checkSpan(t, "file", file.Span(), 0, 0, 1, 9)
	if len(file.Stmts) != 2 {
		t.Fatalf("got %d statements", len(file.Stmts))
	}
	checkSpan(t, "first declaration", file.Stmts[0].Span(), 0, 0, 0, 6)
	checkSpan(t, "second declaration", file.Stmts[1].Span(), 1, 0, 1, 9)
	numbers := nodesOf[*ast.Number](file)
	if len(numbers) != 2 {
		t.Fatalf("got %d numbers", len(numbers))
	}
	checkSpan(t, "number 1", numbers[0].Span(), 0, 5, 0, 6)
	checkSpan(t, "number 2", numbers[1].Span(), 1, 7, 1, 8)
	calls := nodesOf[*ast.Call](file)
	if len(calls) != 1 {
		t.Fatalf("got %d calls", len(calls))
	}
	checkSpan(t, "call", calls[0].Span(), 1, 5, 1, 9)
	idents := nodesOf[*ast.Ident](file)
	checkSpan(t, "callee", idents[len(idents)-1].Span(), 1, 5, 1, 6)
}

// An interpolated expression is parsed from a fragment and has to keep the
// positions it has in the source, even across the margin of a multi line
// string.
func TestInterpolationSpans(t *testing.T) {
	src := "x := \"a{b}\"\ny := \"\"\"c\n  |{d}\"\"\"\n"
	file, diags := parseSource(t, src)
	if len(diags) > 0 {
		t.Fatal(diags)
	}
	idents := nodesOf[*ast.Ident](file)
	var b, d *ast.Ident
	for _, id := range idents {
		switch id.Name {
		case "b":
			b = id
		case "d":
			d = id
		}
	}
	if b == nil || d == nil {
		t.Fatalf("interpolated names not found: %s", Dump(file))
	}
	checkSpan(t, "b", b.Span(), 0, 8, 0, 9)
	checkSpan(t, "d", d.Span(), 2, 4, 2, 5)
	var interps []*ast.StrPart
	for _, part := range nodesOf[*ast.StrPart](file) {
		if part.Expr != nil {
			interps = append(interps, part)
		}
	}
	if len(interps) != 2 {
		t.Fatalf("got %d interpolated parts: %s", len(interps), Dump(file))
	}
	checkSpan(t, "interpolation of b", interps[0].Span(), 0, 7, 0, 10)
	checkSpan(t, "interpolation of d", interps[1].Span(), 2, 3, 2, 6)
	if interps[0].Text != "" {
		t.Errorf("interpolation part carries text %q", interps[0].Text)
	}
	// A fragment that interpolates again is rebased twice.
	nested := "x := \"\"\"\n  |{f(\"{g}\")}\n  \"\"\"\n"
	file, diags = parseSource(t, nested)
	if len(diags) > 0 {
		t.Fatal(diags)
	}
	idents = nodesOf[*ast.Ident](file)
	var g *ast.Ident
	for _, id := range idents {
		if id.Name == "g" {
			g = id
		}
	}
	if g == nil {
		t.Fatalf("nested name not found: %s", Dump(file))
	}
	checkSpan(t, "g", g.Span(), 1, 8, 1, 9)
}

func TestNodeSpans(t *testing.T) {
	src := "fun f(a: Int, b)= \n    match a:\n        [x] => x\n"
	file, diags := parseSource(t, src)
	if len(diags) > 0 {
		t.Fatal(diags)
	}
	funs := nodesOf[*ast.Fun](file)
	if len(funs) != 1 {
		t.Fatalf("got %d functions", len(funs))
	}
	checkSpan(t, "function", funs[0].Span(), 0, 0, 2, 16)
	checkSpan(t, "function name", funs[0].NameSpan, 0, 4, 0, 5)
	if len(funs[0].Clauses) != 1 {
		t.Fatalf("got %d clauses", len(funs[0].Clauses))
	}
	checkSpan(t, "clause", funs[0].Clauses[0].Span(), 0, 5, 2, 16)
	checkSpan(t, "parameters", funs[0].Clauses[0].Params.Span(), 0, 5, 0, 16)
	vars := nodesOf[*ast.PVar](file)
	if len(vars) != 3 {
		t.Fatalf("got %d pattern variables: %s", len(vars), Dump(file))
	}
	checkSpan(t, "annotated parameter", vars[0].Span(), 0, 6, 0, 7)
	checkSpan(t, "annotation", vars[0].TypeSpan, 0, 9, 0, 12)
	if vars[0].Type != "Int" {
		t.Errorf("annotation = %q", vars[0].Type)
	}
	checkSpan(t, "pattern variable", vars[2].Span(), 2, 9, 2, 10)
	seqs := nodesOf[*ast.PSeq](file)
	if len(seqs) != 1 {
		t.Fatalf("got %d sequence patterns", len(seqs))
	}
	checkSpan(t, "list pattern", seqs[0].Span(), 2, 8, 2, 11)
	arms := nodesOf[*ast.MatchArm](file)
	if len(arms) != 1 {
		t.Fatalf("got %d arms", len(arms))
	}
	checkSpan(t, "match arm", arms[0].Span(), 2, 8, 2, 16)
}

// ---- recovery ----

func TestRecovery(t *testing.T) {
	src := "x := \ny := 1\nz = = 2\nw := 3\n"
	file, diags := parseSource(t, src)
	if len(diags) != 2 {
		t.Fatalf("got %d diagnostics, want 2: %v", len(diags), diags)
	}
	if got, want := diags[0].Range.Start.Line, uint32(0); got != want {
		t.Errorf("first diagnostic on line %d, want %d", got, want)
	}
	if got, want := diags[1].Range.Start.Line, uint32(2); got != want {
		t.Errorf("second diagnostic on line %d, want %d", got, want)
	}
	for _, d := range diags {
		if diag.CodeOf(d) != diag.CodeSyntax {
			t.Errorf("code = %q, want %q", diag.CodeOf(d), diag.CodeSyntax)
		}
	}
	if got, want := diag.MessageOf(diags[0]), `expected expression, got "\n"`; got != want {
		t.Errorf("first message = %q, want %q", got, want)
	}
	if got, want := diag.MessageOf(diags[1]), `expected expression, got "="`; got != want {
		t.Errorf("second message = %q, want %q", got, want)
	}
	if len(file.Stmts) != 4 {
		t.Fatalf("got %d statements: %s", len(file.Stmts), Dump(file))
	}
	first, ok := file.Stmts[0].(*ast.ErrorStmt)
	if !ok {
		t.Fatalf("first statement is %T, want *ast.ErrorStmt", file.Stmts[0])
	}
	if first.Code != diag.CodeSyntax || first.Message != diag.MessageOf(diags[0]) {
		t.Errorf("ErrorStmt = %+v", first)
	}
	checkSpan(t, "first ErrorStmt", first.Span(), 0, 0, 0, 4)
	if _, ok := file.Stmts[2].(*ast.ErrorStmt); !ok {
		t.Fatalf("third statement is %T, want *ast.ErrorStmt", file.Stmts[2])
	}
	for i, want := range map[int]string{1: "y", 3: "w"} {
		decl, ok := file.Stmts[i].(*ast.Decl)
		if !ok {
			t.Fatalf("statement %d is %T, want *ast.Decl", i, file.Stmts[i])
		}
		if decl.Name != want {
			t.Errorf("statement %d declares %q, want %q", i, decl.Name, want)
		}
	}
}

// A statement that fails inside a block does not lose the rest of the block.
func TestRecoveryInBlock(t *testing.T) {
	src := "fun f()=\n    a := \n    b := 2\n"
	file, diags := parseSource(t, src)
	if len(diags) != 1 {
		t.Fatalf("got %d diagnostics, want 1: %v", len(diags), diags)
	}
	if got, want := diags[0].Range.Start.Line, uint32(1); got != want {
		t.Errorf("diagnostic on line %d, want %d", got, want)
	}
	funs := nodesOf[*ast.Fun](file)
	if len(funs) != 1 || len(funs[0].Clauses) != 1 {
		t.Fatalf("got %s", Dump(file))
	}
	body := funs[0].Clauses[0].Body
	if len(body) != 2 {
		t.Fatalf("got %d statements in the body: %s", len(body), Dump(file))
	}
	if _, ok := body[0].(*ast.ErrorStmt); !ok {
		t.Errorf("first body statement is %T, want *ast.ErrorStmt", body[0])
	}
	if decl, ok := body[1].(*ast.Decl); !ok || decl.Name != "b" {
		t.Errorf("second body statement is %s, want the declaration of b", Dump(body[1]))
	}
}

// A failed block header takes its indented block with it.
func TestRecoverySkipsBlock(t *testing.T) {
	src := "if x\n    y := 1\nz := 2\n"
	file, diags := parseSource(t, src)
	if len(diags) != 1 {
		t.Fatalf("got %d diagnostics, want 1: %v", len(diags), diags)
	}
	if got, want := diag.MessageOf(diags[0]), `expected ":", got "\n"`; got != want {
		t.Errorf("message = %q, want %q", got, want)
	}
	if len(file.Stmts) != 2 {
		t.Fatalf("got %d statements: %s", len(file.Stmts), Dump(file))
	}
	if _, ok := file.Stmts[0].(*ast.ErrorStmt); !ok {
		t.Errorf("first statement is %T, want *ast.ErrorStmt", file.Stmts[0])
	}
	if decl, ok := file.Stmts[1].(*ast.Decl); !ok || decl.Name != "z" {
		t.Errorf("second statement is %s, want the declaration of z", Dump(file.Stmts[1]))
	}
}

// The unsupported keywords are reported with their own code.
func TestUnsupportedKeywords(t *testing.T) {
	for _, src := range []string{"end\nx := 1\n", "try\nx := 1\n", "catch\nx := 1\n"} {
		file, diags := parseSource(t, src)
		if len(diags) != 1 {
			t.Fatalf("%q: got %d diagnostics, want 1: %v", src, len(diags), diags)
		}
		if got := diag.CodeOf(diags[0]); got != diag.CodeUnsupportedKeyword {
			t.Errorf("%q: code = %q, want %q", src, got, diag.CodeUnsupportedKeyword)
		}
		if !strings.HasPrefix(diag.MessageOf(diags[0]), "unsupported keyword ") {
			t.Errorf("%q: message = %q", src, diag.MessageOf(diags[0]))
		}
		if len(file.Stmts) != 2 {
			t.Fatalf("%q: got %d statements: %s", src, len(file.Stmts), Dump(file))
		}
		if _, ok := file.Stmts[0].(*ast.ErrorStmt); !ok {
			t.Errorf("%q: first statement is %T, want *ast.ErrorStmt", src, file.Stmts[0])
		}
		if decl, ok := file.Stmts[1].(*ast.Decl); !ok || decl.Name != "x" {
			t.Errorf("%q: second statement is %s", src, Dump(file.Stmts[1]))
		}
	}
}

// Every diagnostic of a broken file points at the offending token.
func TestDiagnosticSpans(t *testing.T) {
	for _, tc := range []struct {
		src, message string
		line, char   uint32
	}{
		{"x := nil\n", "use None instead of nil", 0, 5},
		{"go 1\n", "go requires a call", 0, 3},
		{"1 = 2\n", "expected assignment target", 0, 0},
		{"x := 1\ny.\n", `expected field name, got "\n"`, 1, 2},
		{"@d\nx = 1\n", "expected decorated declaration", 1, 0},
		{"|x|{1;}\n", "trailing semicolon in closure", 0, 6},
		{"select:\n    default:\n        1\n    default:\n        2\n", "duplicate select default", 3, 4},
		{"select:\n    case x := ch:\n        1\n", `expected "<-", got "ch"`, 1, 14},
		{"fun f(*a, *b)=\n    1\n", "duplicate * parameter", 0, 10},
		{"fun f(**k, a)=\n    1\n", "** parameter must be last", 0, 11},
		{"x := \"{}\"\n", "empty interpolation", 0, 6},
		{"match x:\n    => _\n", `expected pattern literal, got "=>"`, 1, 4},
	} {
		t.Run(tc.src, func(t *testing.T) {
			_, diags := parseSource(t, tc.src)
			if len(diags) != 1 {
				t.Fatalf("got %d diagnostics, want 1: %v", len(diags), diags)
			}
			if tc.message != "" {
				if got := diag.MessageOf(diags[0]); got != tc.message {
					t.Errorf("message = %q, want %q", got, tc.message)
				}
			}
			if diags[0].Range.Start.Line != tc.line || diags[0].Range.Start.Character != tc.char {
				t.Errorf("diagnostic at %d:%d, want %d:%d",
					diags[0].Range.Start.Line, diags[0].Range.Start.Character, tc.line, tc.char)
			}
		})
	}
}

// ---- robustness ----

func TestEmptyFile(t *testing.T) {
	src := diag.NewSource("t.simp", "")
	file, diags := File(src, nil)
	if file == nil {
		t.Fatal("File returned nil")
	}
	if len(file.Stmts) != 0 || len(diags) != 0 {
		t.Errorf("got %d statements and %d diagnostics", len(file.Stmts), len(diags))
	}
	if got := Dump(file); got != "(File)" {
		t.Errorf("Dump = %q", got)
	}
}

// Truncating a program at any byte must not panic: it either fails to lex or
// produces diagnostics.
func TestNeverPanics(t *testing.T) {
	const program = `mod M:
    fun f(a: Int, b: Int): Int =
        x := a + b * 2
        if x > 1:
            print("hi {x}")
        elif x == 0:
            return None
        else:
            match x:
                [1, 2] => _
                Some(v) when v > 0 => print(v)
                _ => _
        for i in [1, 2]:
            go f(i, 2)
        select:
            case v := <-ch:
                print(v)
            default:
                break
        return x
use M.f
y := |a, b|{a + b}
z := "a${b}#{c}"
`
	for i := 0; i <= len(program); i++ {
		src := diag.NewSource("t.simp", program[:i])
		toks, diags := syntax.Tokens(src)
		if len(diags) > 0 {
			continue
		}
		file, diags := File(src, toks)
		if file == nil {
			t.Fatalf("prefix %d: File returned nil", i)
		}
		for _, d := range diags {
			if diag.CodeOf(d) == "" || diag.MessageOf(d) == "" {
				t.Errorf("prefix %d: diagnostic without a code or message", i)
			}
		}
	}
}

func TestSourceMacroErrorSpan(t *testing.T) {
	src := diag.NewSource("m.simp", "x := 1\nmacro oops\n")
	file, diags := Source(src)
	if file == nil {
		t.Fatal("Source returned nil")
	}
	if len(diags) != 1 {
		t.Fatalf("got %d diagnostics, want 1: %v", len(diags), diags)
	}
	if diag.CodeOf(diags[0]) != diag.CodeMacro {
		t.Errorf("code = %q, want %q", diag.CodeOf(diags[0]), diag.CodeMacro)
	}
	if diags[0].Range.Start.Line != 1 {
		t.Errorf("diagnostic on line %d, want 1", diags[0].Range.Start.Line)
	}
}

func TestDump(t *testing.T) {
	if got := Dump(nil); got != "nil" {
		t.Errorf("Dump(nil) = %q", got)
	}
	if got := Dump(&ast.Ident{ExprBase: ast.ExprAt(diag.Span{}), Name: "x"}); got != "(Ident x)" {
		t.Errorf("Dump(ident) = %q", got)
	}
}
