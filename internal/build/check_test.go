package build

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"go.lsp.dev/protocol"

	"simp/internal/diag"
	"simp/internal/testutil"
)

func TestCheckCLIDiagnostics(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "bad.simp")
	if err := os.WriteFile(file, []byte("x := missing\ny := also_missing\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	var stdout, stderr bytes.Buffer
	err := CheckCLI([]string{file}, &stdout, &stderr)
	if !errors.Is(err, ErrDiagnostics) {
		t.Fatalf("CheckCLI error = %v, want ErrDiagnostics", err)
	}
	out := stdout.String()
	if !strings.Contains(out, "undefined variable") || !strings.Contains(out, "missing") {
		t.Errorf("rendered diagnostics:\n%s", out)
	}
	if !strings.Contains(out, "~") {
		t.Errorf("renderer did not draw a wave underline:\n%s", out)
	}
}

func TestCheckCLIJSON(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "bad.simp")
	if err := os.WriteFile(file, []byte("fun f()=\n    return missing\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	var stdout, stderr bytes.Buffer
	err := CheckCLI([]string{"--json", file}, &stdout, &stderr)
	if !errors.Is(err, ErrDiagnostics) {
		t.Fatalf("CheckCLI error = %v, want ErrDiagnostics", err)
	}
	var report []struct {
		File        string            `json:"file"`
		Diagnostics []diag.Diagnostic `json:"diagnostics"`
	}
	if err := protocol.Unmarshal(stdout.Bytes(), &report); err != nil {
		t.Fatalf("decode JSON: %v\n%s", err, stdout.String())
	}
	if len(report) != 1 || report[0].File != file {
		t.Fatalf("report = %+v", report)
	}
	if len(report[0].Diagnostics) != 1 {
		t.Fatalf("diagnostics = %v", report[0].Diagnostics)
	}
	d := report[0].Diagnostics[0]
	if diag.CodeOf(d) != diag.CodeUndefined {
		t.Errorf("code = %q", diag.CodeOf(d))
	}
	if d.Range.Start.Line != 1 || d.Range.Start.Character != 11 {
		t.Errorf("range start = %+v", d.Range.Start)
	}
}

func TestCheckCLIClean(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "ok.simp")
	if err := os.WriteFile(file, []byte("fun add(a, b)=\n    return a + b\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	var stdout, stderr bytes.Buffer
	if err := CheckCLI([]string{file}, &stdout, &stderr); err != nil {
		t.Fatalf("CheckCLI: %v", err)
	}
	if stdout.Len() != 0 {
		t.Errorf("clean file produced output:\n%s", stdout.String())
	}
}

func TestCheckCLIProject(t *testing.T) {
	for _, dir := range []string{
		filepath.Join(examplesDir, "projects", "trail_report"),
		filepath.Join(examplesDir, "projects", "signal_meter"),
		filepath.Join(examplesDir, "projects", "library_desk"),
	} {
		t.Run(filepath.Base(dir), func(t *testing.T) {
			var stdout, stderr bytes.Buffer
			if err := CheckCLI([]string{dir}, &stdout, &stderr); err != nil {
				t.Fatalf("CheckCLI(%s): %v\n%s%s", dir, err, stdout.String(), stderr.String())
			}
		})
	}
}

func TestCheckCLIProjectFindsErrorInModule(t *testing.T) {
	root := testutil.Fixture(t, map[string]string{
		"simp.toml":     "module = \"github.com/x/p\"\n",
		"src/main.simp": "use Util.good\nx := good(1)\n",
		"src/Util.simp": "fun good(x)=\n    return x + 1\nfun bad()=\n    return nope\n",
	})
	var stdout, stderr bytes.Buffer
	err := CheckCLI([]string{root}, &stdout, &stderr)
	if !errors.Is(err, ErrDiagnostics) {
		t.Fatalf("error = %v", err)
	}
	if !strings.Contains(stdout.String(), "Util.simp") || !strings.Contains(stdout.String(), "nope") {
		t.Errorf("diagnostic does not point into the module:\n%s", stdout.String())
	}
}

func TestCheckCLIJSONClean(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "ok.simp")
	if err := os.WriteFile(file, []byte("x := 1\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	var stdout, stderr bytes.Buffer
	if err := CheckCLI([]string{"--json", file}, &stdout, &stderr); err != nil {
		t.Fatalf("CheckCLI: %v", err)
	}
	var decoded []json.RawMessage
	if err := json.Unmarshal(stdout.Bytes(), &decoded); err != nil {
		t.Fatalf("output is not JSON: %v\n%s", err, stdout.String())
	}
	// report is a non-nil empty slice in checkInput; JSON is [].
	if len(decoded) != 1 {
		t.Errorf("decoded = %s", stdout.String())
	}
}
