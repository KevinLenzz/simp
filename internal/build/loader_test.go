package build

import (
	"path/filepath"
	"strings"
	"testing"

	"simp/internal/diag"
	"simp/internal/testutil"
)

func TestLoaderProject(t *testing.T) {
	dir := testutil.Fixture(t, map[string]string{
		"src/main.simp":    "use Foo.{Bar,Baz}\nuse Dep.x\n",
		"src/lib.simp":     "use Foo.Bar",
		"src/Foo.simp":     "use Dep.x\nmod Bar:\n    y := 1\nBaz := 2",
		"src/Dep/mod.simp": "x := `one\ntwo`\n",
	})
	want := "mod Dep:\n    x := `one\ntwo`\nmod Foo:\n    use Dep.x\n    mod Bar:\n        y := 1\n    Baz := 2\nuse Foo.Bar\nuse Foo.{Bar,Baz}\nuse Dep.x\n"
	for _, path := range []string{dir, filepath.Join(dir, "src/main.simp")} {
		got, err := LoadSource(path)
		if err != nil || got != want {
			t.Fatalf("got %q, %v; want %q", got, err, want)
		}
	}
}

func TestLinkedDiagnostics(t *testing.T) {
	for _, tc := range []struct {
		path, body, code string
		line, col        uint32
	}{
		{"Stats.simp", "fun loan_days(loan)=\n    return Ok(loan[@days]\n", diag.CodeUnclosedDelimiter, 1, 13},
		{"Stats.simp", "x := `first\nsecond`\nfun loan_days(loan)=\n    return missing\n", diag.CodeUndefined, 3, 11},
		{"Stats.simp", "fun loan_days(loan)=\n    return Ok(loan]\n", diag.CodeMismatchedDelimiter, 1, 18},
		{"Stats.simp", "fun loan_days(loan)=\n    return \"未结束\n", diag.CodeUnterminatedString, 1, 11},
		{"lib.simp", "message := \"界🙂\"\nbad := missing", diag.CodeUndefined, 1, 7},
		{"main.simp", "use Stats.loan_days\nprint(\"🙂\", missing)\n", diag.CodeUndefined, 1, 12},
		{"main.simp", "macro wrap(x) =\n    [{{x}}]\nuse Stats.loan_days\nprint(wrap(1),missing)\n", diag.CodeUndefined, 3, 14},
		{"main.simp", "macro wrap(x) =\n    [{{x}}]\nuse Stats.loan_days\nwrap()\n", diag.CodeMacro, 3, 0},
	} {
		t.Run(tc.path+"/"+tc.code, func(t *testing.T) {
			files := map[string]string{
				"simp.toml":      "module = \"github.com/example/desk\"\n",
				"src/main.simp":  "use Stats.loan_days\n",
				"src/lib.simp":   "answer := 42\n",
				"src/Stats.simp": "fun loan_days(loan)=\n    return loan\n",
			}
			files["src/"+tc.path] = tc.body
			root := testutil.Fixture(t, files)
			for _, project := range []bool{false, true} {
				var err error
				out := filepath.Join(root, "app.lua")
				if project {
					err = BuildProject(t.Context(), root, out, true, false, false)
				} else {
					err = BuildFile(filepath.Join(root, "src/main.simp"), out, false)
				}
				de, ok := diag.AsError(err)
				if !ok || len(de.Files) == 0 {
					t.Fatalf("project=%t: %v", project, err)
				}
				f := de.Files[0]
				d := f.Diagnostics[0]
				if f.Source.Name != filepath.Join(root, "src", tc.path) || f.Source.Text != tc.body || d.Range.Start.Line != tc.line || d.Range.Start.Character != tc.col || diag.CodeOf(d) != tc.code {
					t.Fatalf("project=%t: %v, %+v", project, err, d)
				}
				if tc.code == diag.CodeMismatchedDelimiter {
					if len(d.RelatedInformation) != 1 {
						t.Fatal("missing opener")
					}
					loc := d.RelatedInformation[0].Location
					if loc.URI.FsPath() != f.Source.Name || loc.Range.Start.Character != 13 || loc.Range.Start.Line != 1 {
						t.Fatalf("opener: %+v", loc)
					}
				}
			}
		})
	}
}

func TestLoaderInline(t *testing.T) {
	src := "use FunTools...\n/*\nuse Missing.x\n*/\nmod Foo:\n    mod Bar:\n        x := `\nuse Missing.y\n`\nuse Foo.Bar.x\n"
	dir := testutil.Fixture(t, map[string]string{"src/lib.simp": src, "src/Foo.simp": "use Missing.x"})
	got, err := LoadSource(dir)
	if err != nil || got != src {
		t.Fatalf("got %q, %v", got, err)
	}
}

func TestLoaderErrors(t *testing.T) {
	for body, want := range map[string]string{"use A.x": "A -> B -> A", "use Missing.x": "Missing.simp", "/*": "unterminated comment"} {
		dir := testutil.Fixture(t, map[string]string{"entry.simp": "use A.{x,y}", "A.simp": "use B.x", "B.simp": body})
		if _, err := LoadSource(filepath.Join(dir, "entry.simp")); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("got %v, want %s", err, want)
		}
	}
}
