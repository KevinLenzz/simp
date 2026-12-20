package analyze

import (
	"strings"
	"testing"

	"simp/internal/diag"
)

func TestIncompleteCallRetainsExports(t *testing.T) {
	s := New(WithResolver(func(name string) (string, bool) { return "Stats.simp", name == "Stats" }))
	s.SetFile("Stats.simp", "fun loan_days(loan)=\n    return Ok(loan[@days]\n")
	s.SetFile("main.simp", "use Stats.loan_days\n")
	ds := s.Diagnostics("Stats.simp")
	if len(ds) != 1 || diag.CodeOf(ds[0]) != diag.CodeUnclosedDelimiter || ds[0].Range.Start.Character != 13 || ds[0].Range.End.Character != 14 {
		t.Fatalf("expected just the opening parenthesis: %+v", ds)
	}
	if ds := s.Diagnostics("main.simp"); len(ds) != 0 {
		t.Fatal(ds)
	}
	if s.Interface("Stats.simp").Members["loan_days"] == nil {
		t.Fatal("lost function during recovery")
	}
	s.SetFile("Stats.simp", "fun loan_days(loan)=\n    return Ok(loan[@days])\n")
	if ds := s.Diagnostics("Stats.simp"); len(ds) != 0 {
		t.Fatal(ds)
	}
}

func TestDiagnosticsCollectsEveryError(t *testing.T) {
	s := New()
	s.SetFile("a.simp", "x := missing\ny := other(1)\n")
	diags := s.Diagnostics("a.simp")
	if len(diags) < 2 {
		t.Fatalf("got %d diagnostics, want at least 2: %v", len(diags), diags)
	}
	for _, d := range diags {
		if diag.CodeOf(d) != diag.CodeUndefined {
			t.Errorf("code = %q, want %q (%s)", diag.CodeOf(d), diag.CodeUndefined, diag.MessageOf(d))
		}
	}
}

func TestPinCannotReferenceSamePatternBinding(t *testing.T) {
	s := New()
	s.SetFile("a.simp", "fun f(x, ^x)=\n    return x\n")
	ds := s.Diagnostics("a.simp")
	found := false
	for _, d := range ds {
		if strings.Contains(diag.MessageOf(d), "cannot pin") {
			found = true
		}
	}
	if !found {
		t.Fatalf("diagnostics = %v", ds)
	}
	s.SetFile("a.simp", "x := 10\nfun f(y, ^x)=\n    return y\nfun f(_, _)=\n    return 0\n")
	if ds := s.Diagnostics("a.simp"); len(ds) != 0 {
		t.Fatalf("outer pin diagnostics = %v", ds)
	}
}

func TestParseDiagnosticsAreIncluded(t *testing.T) {
	s := New()
	s.SetFile("a.simp", "x := nil\n")
	diags := s.Diagnostics("a.simp")
	if len(diags) != 1 {
		t.Fatalf("got %d diagnostics, want 1: %v", len(diags), diags)
	}
	if got := diag.MessageOf(diags[0]); got != "use None instead of nil" {
		t.Errorf("message = %q", got)
	}
}

func TestParseQueryIsReusedForIdenticalText(t *testing.T) {
	s := New()
	s.SetFile("a.simp", "x := 1\n")
	first := s.Parse("a.simp")
	s.ResetStats()
	s.SetFile("a.simp", "x := 1\n")
	second := s.Parse("a.simp")
	if first != second {
		t.Error("identical text produced a new parse")
	}
	if _, computed := s.Stats(); computed != 0 {
		t.Errorf("computed %d queries after identical text, want 0", computed)
	}
}

func TestEditingBodyKeepsDependentsFresh(t *testing.T) {
	const lib = "mod Lib:\n    fun helper(x)=\n        return x + 1\n"
	const main = "use Lib.helper\ny := helper(1)\n"
	s := New(WithResolver(func(name string) (string, bool) {
		if name == "Lib" {
			return "lib.simp", true
		}
		return "", false
	}))
	s.SetFile("lib.simp", lib)
	s.SetFile("main.simp", main)
	if diags := s.Diagnostics("main.simp"); len(diags) != 0 {
		t.Fatalf("initial diagnostics: %v", diags)
	}

	// Change only the body of helper: the interface of Lib is unchanged, so
	// the diagnostics of main must not be recomputed.
	s.ResetStats()
	s.SetFile("lib.simp", "mod Lib:\n    fun helper(x)=\n        return x + 2\n")
	if diags := s.Diagnostics("main.simp"); len(diags) != 0 {
		t.Fatalf("diagnostics after body edit: %v", diags)
	}
	_, computed := s.Stats()
	if computed > 2 {
		t.Errorf("computed %d queries after a body edit, want at most parse+interface (2)", computed)
	}

	// Rename the exported function: the interface changes, so main is checked
	// again and reports the missing member.
	s.ResetStats()
	s.SetFile("lib.simp", "mod Lib:\n    fun helper2(x)=\n        return x + 2\n")
	diags := s.Diagnostics("main.simp")
	if len(diags) == 0 {
		t.Fatal("expected main to be rechecked after an interface change")
	}
	found := false
	for _, d := range diags {
		if diag.CodeOf(d) == diag.CodeUnknownMember {
			found = true
		}
	}
	if !found {
		t.Errorf("diagnostics = %v, want unknown-member", diags)
	}
}

func TestResolvedImportExports(t *testing.T) {
	s := New(WithResolver(func(name string) (string, bool) {
		if name == "Lib" {
			return "lib.simp", true
		}
		return "", false
	}))
	s.SetFile("lib.simp", "mod Lib:\n    fun helper(x)=\n        return x\n    $secret := 1\n")
	s.SetFile("main.simp", "use Lib.helper\ny := helper()\n")
	if diags := s.Diagnostics("main.simp"); len(diags) != 0 {
		t.Fatalf("diagnostics = %v", diags)
	}
	// A private member of the dependency is reported.
	s.SetFile("main.simp", "use Lib.$secret\ny := 1\n")
	diags := s.Diagnostics("main.simp")
	if len(diags) != 1 || diag.CodeOf(diags[0]) != diag.CodePrivateAccess {
		t.Fatalf("diagnostics = %v, want one private-access", diags)
	}
}

func TestOpaqueModule(t *testing.T) {
	s := New(WithOpaque("Host"))
	s.SetFile("main.simp", "use Host.thing\nx := thing(1)\n")
	if diags := s.Diagnostics("main.simp"); len(diags) != 0 {
		t.Fatalf("diagnostics = %v, want none for an opaque module", diags)
	}
	s.SetFile("main.simp", "use Host...\nx := 1\n")
	diags := s.Diagnostics("main.simp")
	if len(diags) == 0 || diag.CodeOf(diags[0]) != diag.CodeUnknownMember {
		t.Fatalf("diagnostics = %v, want unknown-member for a wildcard opaque import", diags)
	}
}

func TestEditingFileRechecksItself(t *testing.T) {
	s := New()
	s.SetFile("a.simp", "x := 1\ny := x\n")
	if diags := s.Diagnostics("a.simp"); len(diags) != 0 {
		t.Fatalf("initial diagnostics: %v", diags)
	}
	s.SetFile("a.simp", "x := 1\ny := missing\n")
	diags := s.Diagnostics("a.simp")
	if len(diags) != 1 || diag.CodeOf(diags[0]) != diag.CodeUndefined {
		t.Fatalf("diagnostics = %v, want one undefined-variable", diags)
	}
}

func TestLowerQuery(t *testing.T) {
	s := New()
	s.SetFile("ok.simp", "fun add(a, b)=\n    return a + b\nprint(add(1, 2))\n")
	lowered := s.Lower("ok.simp")
	if !strings.Contains(lowered.Lua, `R["add"]`) && !strings.Contains(lowered.Lua, "R.fn") {
		t.Errorf("lowered Lua does not define add:\n%s", lowered.Lua)
	}
	if strings.Contains(lowered.Lua, "simp:") {
		t.Errorf("valid program lowered with a stub:\n%s", lowered.Lua)
	}

	// A semantic error becomes a runtime stub instead of blocking lowering.
	s.SetFile("bad.simp", "fun f()=\n    return missing\n")
	if diags := s.Diagnostics("bad.simp"); len(diags) == 0 {
		t.Fatal("expected a diagnostic")
	}
	lowered = s.Lower("bad.simp")
	if !strings.Contains(lowered.Lua, "error(") || !strings.Contains(lowered.Lua, "undefined-variable") {
		t.Errorf("broken program did not lower to a stub:\n%s", lowered.Lua)
	}
}

func TestClosedFile(t *testing.T) {
	s := New()
	s.SetFile("a.simp", "x := 1\n")
	if got := s.Text("a.simp"); got != "x := 1\n" {
		t.Fatalf("Text = %q", got)
	}
	s.CloseFile("a.simp")
	if got := s.Text("a.simp"); got != "" {
		t.Errorf("Text after CloseFile = %q", got)
	}
	if diags := s.Diagnostics("a.simp"); len(diags) != 0 {
		t.Errorf("diagnostics after CloseFile = %v", diags)
	}
	parsed := s.Parse("a.simp")
	if parsed == nil || parsed.File == nil || len(parsed.File.Stmts) != 0 {
		t.Errorf("Parse after CloseFile = %#v", parsed)
	}
}
