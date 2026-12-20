package check

import (
	"strings"
	"testing"

	"simp/internal/diag"
	"simp/internal/parse"
)

func checkWarnings(t *testing.T, src string) diag.List {
	t.Helper()
	file, pdiags := parse.Source(diag.NewSource("test.simp", src))
	if len(pdiags) > 0 {
		t.Fatalf("parse diagnostics: %v", pdiags)
	}
	c := New(diag.NewSource("test.simp", src), Env{})
	c.Check(file)
	var out diag.List
	for _, d := range c.Diagnostics {
		if d.Severity == 2 {
			out = append(out, d)
		}
	}
	return out
}

func hasWarning(ds diag.List, code, text string) bool {
	for _, d := range ds {
		if diag.CodeOf(d) == code && strings.Contains(diag.MessageOf(d), text) {
			return true
		}
	}
	return false
}

func TestMatchExhaustivenessWarnings(t *testing.T) {
	for _, tc := range []struct {
		name, src, missing string
	}{
		{"option", "fun f(x)=\n    return match x:\n        Some(v) => v\n", "None"},
		{"result", "fun f(x)=\n    return match x:\n        Ok(v) => v\n", "Err(_)"},
		{"bool", "fun f(x)=\n    return match x:\n        true => 1\n", "false"},
		{"list", "fun f(x)=\n    return match x:\n        [head | tail] => head\n", "[]"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ds := checkWarnings(t, tc.src)
			if !hasWarning(ds, diag.CodeNonExhaustive, tc.missing) {
				t.Fatalf("warnings = %v, want non-exhaustive missing %s", ds, tc.missing)
			}
		})
	}
	for _, src := range []string{
		"fun f(x)=\n    return match x:\n        [] => 0\n        [head | tail] => head\n",
		"fun f(x)=\n    return match x:\n        Some(v) => v\n        None => 0\n",
		"fun f(x)=\n    return match x:\n        Ok(v) => v\n        Err(_) => 0\n",
		"fun f(x)=\n    return match x:\n        true => 1\n        false => 0\n",
	} {
		if ds := checkWarnings(t, src); len(ds) != 0 {
			t.Errorf("exhaustive snippet has warnings: %v\n%s", ds, src)
		}
	}
}

func TestUnreachablePatternWarnings(t *testing.T) {
	ds := checkWarnings(t, "fun f(x)=\n    return match x:\n        _ => 1\n        2 => 3\n")
	if !hasWarning(ds, diag.CodeUnreachablePattern, "unreachable match arm") {
		t.Fatalf("match warnings = %v", ds)
	}
	ds = checkWarnings(t, "fun f(_)=\n    return 1\nfun f(2)=\n    return 2\n")
	if !hasWarning(ds, diag.CodeUnreachablePattern, "unreachable function clause") {
		t.Fatalf("clause warnings = %v", ds)
	}
	ds = checkWarnings(t, "fun f(x) when x > 0 =\n    return x\n")
	if !hasWarning(ds, diag.CodeNonExhaustive, "catch-all") {
		t.Fatalf("guarded warning = %v", ds)
	}
}
