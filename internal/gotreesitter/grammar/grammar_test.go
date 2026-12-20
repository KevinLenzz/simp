package grammar

import (
	"os"
	"path/filepath"
	"testing"

	ts "github.com/odvcencio/gotreesitter"

	"simp/internal/syntax"
)

// firstProblem returns the first node the parser could not account for.
func firstProblem(n *ts.Node) *ts.Node {
	if n == nil {
		return nil
	}
	if n.IsError() || n.IsMissing() {
		return n
	}
	for i := 0; i < n.ChildCount(); i++ {
		if bad := firstProblem(n.Child(i)); bad != nil {
			return bad
		}
	}
	return nil
}

func TestExamplesParse(t *testing.T) {
	lang := Language()
	var files []string
	err := filepath.Walk("../../../examples", func(path string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		if !info.IsDir() && filepath.Ext(path) == ".simp" {
			files = append(files, path)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(files) == 0 {
		t.Fatal("no examples found")
	}
	clean := 0
	for _, path := range files {
		src, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		// Macro definitions are expanded before parsing, as the compiler does.
		text, err := syntax.Expand(string(src))
		if err != nil {
			t.Errorf("%s: macro: %v", path, err)
			continue
		}
		tree, err := Parse([]byte(text))
		if err != nil {
			t.Errorf("%s: %v", path, err)
			continue
		}
		root := tree.RootNode()
		if root.HasErrorOrMissing() {
			bad := firstProblem(root)
			t.Errorf("%s: %s\n  first problem: %s at %v\n  tree: %s", path, "parse error", bad.Type(lang), bad.StartPoint(), root.SExpr(lang))
			continue
		}
		clean++
		tree.Release()
	}
	t.Logf("%d/%d examples parse without errors", clean, len(files))
}

func TestPatternGrammar(t *testing.T) {
	src := "fun f([head | tail], User%{role: @admin, items: [first, second | rest], path: \"/api/\" <> suffix})=\n    return rest\n"
	tree, err := Parse([]byte(src))
	if err != nil {
		t.Fatal(err)
	}
	defer tree.Release()
	if root := tree.RootNode(); root.HasErrorOrMissing() {
		bad := firstProblem(root)
		t.Fatalf("first problem: %s at %v\n%s", bad.Type(Language()), bad.StartPoint(), root.SExpr(Language()))
	}
}
