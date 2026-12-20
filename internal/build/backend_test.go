package build

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"simp/internal/diag"
)

func TestLuaStandardLibrary(t *testing.T) {
	if _, err := exec.LookPath("luajit"); err != nil {
		t.Skip("luajit is not installed")
	}
	dir := t.TempDir()
	src, out := filepath.Join(dir, "main.simp"), filepath.Join(dir, "main.lua")
	if err := os.WriteFile(src, []byte(`print("a" + "b", Lua.math.sqrt(2.25), Lua.string.upper("abc"), Lua.table.concat(["a", "b"], "-"))`), 0600); err != nil {
		t.Fatal(err)
	}
	if err := BuildFile(src, out, false); err != nil {
		t.Fatal(err)
	}
	if got, err := exec.Command("luajit", out).CombinedOutput(); err != nil || string(got) != "ab 1.5 ABC a-b\n" {
		t.Fatalf("%v: %s", err, got)
	}
}

func TestBuildStrictRejectsErrors(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "broken.simp")
	if err := os.WriteFile(file, []byte("fun broken()=\n    return missing\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(dir, "out.lua")
	err := BuildFileWith(file, out, false, DefaultBuildOptions())
	if err == nil {
		t.Fatal("strict build accepted broken source")
	}
	de, ok := diag.AsError(err)
	if !ok {
		t.Fatalf("error is %T, want *diag.Error: %v", err, err)
	}
	if de.Count() == 0 {
		t.Error("diagnostics error carries no diagnostics")
	}
	if _, statErr := os.Stat(out); !os.IsNotExist(statErr) {
		t.Errorf("strict build wrote %s", out)
	}
}

func TestBuildDeferredErrorsRunsValidPart(t *testing.T) {
	if _, err := exec.LookPath("luajit"); err != nil {
		t.Skip("luajit is not installed")
	}
	dir := t.TempDir()
	file := filepath.Join(dir, "broken.simp")
	const src = "fun broken()=\n    return missing\nfun ok()=\n    return 42\nprint(ok())\n"
	if err := os.WriteFile(file, []byte(src), 0o644); err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(dir, "out.lua")
	opts := DefaultBuildOptions().DeferErrors(true)
	if err := BuildFileWith(file, out, false, opts); err != nil {
		t.Fatalf("deferred build: %v", err)
	}
	payload, err := os.ReadFile(out)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(payload), "simp: undefined-variable") {
		t.Errorf("deferred Lua has no stub:\n%s", payload)
	}
	cmd := exec.Command("luajit", out)
	got, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("luajit: %v\n%s", err, got)
	}
	if string(got) != "42\n" {
		t.Errorf("stdout = %q, want 42", got)
	}
}

func TestBuildStubUnused(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "dead.simp")
	const src = "fun public_fn()=\n    fun nested_unused()=\n        return 2\n    return 1\n"
	if err := os.WriteFile(file, []byte(src), 0o644); err != nil {
		t.Fatal(err)
	}
	opts := DefaultBuildOptions().StubUnused(true)
	out := filepath.Join(dir, "dead.lua")
	if err := BuildFileWith(file, out, false, opts); err != nil {
		t.Fatalf("build: %v", err)
	}
	payload, err := os.ReadFile(out)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(payload), "unreachable function nested_unused") {
		t.Errorf("unused function was not stubbed:\n%s", payload)
	}
}

func TestProjectDeferredErrors(t *testing.T) {
	root := resolvedProject(t, "", "fun f()=\n    return missing\nprint(1)\n")
	out := filepath.Join(t.TempDir(), "bundle.lua")
	opts := DefaultBuildOptions().DeferErrors(true)
	if err := BuildProjectOutput(t.Context(), root, out, true, false, false, opts); err != nil {
		t.Fatalf("deferred project build: %v", err)
	}
}
