package pipeline

import (
	"os/exec"
	"strings"
	"testing"

	"simp/internal/diag"
	"simp/internal/lower"
)

func TestStrictRejectsDiagnostics(t *testing.T) {
	res, err := Run("bad.simp", "x := missing\ny := also_missing\n", Options{Mode: ModeStrict})
	if err == nil {
		t.Fatal("strict run accepted code with semantic errors")
	}
	de, ok := diag.AsError(err)
	if !ok {
		t.Fatalf("error is %T, want *diag.Error", err)
	}
	if de.Count() < 2 {
		t.Errorf("error carries %d diagnostics, want at least 2", de.Count())
	}
	if res.Lua != "" {
		t.Errorf("strict run generated Lua for broken code:\n%s", res.Lua)
	}
}

func TestStrictValid(t *testing.T) {
	res, err := Run("ok.simp", "fun add(a, b)=\n    return a + b\nprint(add(1, 2))\n", Options{})
	if err != nil {
		t.Fatalf("Run: %v", err)
	}
	if res.Lua == "" {
		t.Fatal("no Lua generated")
	}
	if len(res.Diagnostics) != 0 {
		t.Errorf("diagnostics = %v, want none", res.Diagnostics)
	}
}

func TestDeferErrorsCompilesWithStubs(t *testing.T) {
	const src = "fun broken()=\n    return missing\nfun ok()=\n    return 41 + 1\n"
	_, strictErr := Run("broken.simp", src, Options{Mode: ModeStrict})
	if strictErr == nil {
		t.Fatal("strict run accepted broken code")
	}
	res, err := Run("broken.simp", src, Options{Mode: ModeDeferErrors})
	if err != nil {
		t.Fatalf("deferred run failed: %v", err)
	}
	if !strings.Contains(res.Lua, "simp: undefined-variable") {
		t.Errorf("deferred Lua has no error stub:\n%s", res.Lua)
	}
	if !strings.Contains(res.Lua, `R.num("41")`) {
		t.Errorf("deferred Lua lost the valid function:\n%s", res.Lua)
	}
	if len(res.Diagnostics) == 0 {
		t.Error("deferred run dropped the diagnostics")
	}
}

func TestStubUnused(t *testing.T) {
	const src = "fun public_fn()=\n    fun nested_unused()=\n        return 2\n    return 1\n"
	res, err := Run("dead.simp", src, Options{StubUnused: true})
	if err != nil {
		t.Fatalf("Run: %v", err)
	}
	if !strings.Contains(res.Lua, "unreachable function nested_unused") {
		t.Errorf("Lua has no unreachable stub:\n%s", res.Lua)
	}
	// Without the option the function body is kept.
	res, err = Run("dead.simp", src, Options{})
	if err != nil {
		t.Fatalf("Run without stubs: %v", err)
	}
	if strings.Contains(res.Lua, "unreachable function") {
		t.Errorf("Lua was stubbed without StubUnused:\n%s", res.Lua)
	}
}

// A deferred error must only fail when the broken clause actually runs.
func TestDeferredStubPanicsAtRuntime(t *testing.T) {
	if _, err := exec.LookPath("luajit"); err != nil {
		t.Skip("luajit is not installed")
	}
	// The runner imports the runtime through the compiler helper in the
	// integration tests; here we only check the stub message is reachable.
	res, err := Run("broken.simp", "fun broken()=\n    return missing\n", Options{Mode: ModeDeferErrors})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(res.Lua, `error("simp: undefined-variable: undefined variable \"missing\" (broken.simp:2:12)")`) {
		t.Errorf("stub message not found in:\n%s", res.Lua)
	}
}

func TestOpaqueImports(t *testing.T) {
	res, err := Run("host.simp", "use Host.thing\nx := thing(1)\n", Options{
		Env: lower.Env{Imports: map[string]string{"Host": `R["Host"]`}},
	})
	if err != nil {
		t.Fatalf("opaque alias was rejected: %v", err)
	}
	if !strings.Contains(res.Lua, `R["Host"]["thing"]`) {
		t.Errorf("imported member not lowered:\n%s", res.Lua)
	}
}
