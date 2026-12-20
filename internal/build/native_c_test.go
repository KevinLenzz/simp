package build

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// C calls without cdef, compiled by clx and run as a native program.
func TestNativeCCalls(t *testing.T) {
	clx := os.Getenv("CLX")
	if clx == "" {
		t.Skip("CLX is not set")
	}
	const src = `print(C.abs(-12))
print(C("abs", -7))
print(C.pow(2,3))
print(C.strlen("abcd"))
`
	dir := t.TempDir()
	input := filepath.Join(dir, "ffi.simp")
	if err := os.WriteFile(input, []byte(src), 0600); err != nil {
		t.Fatal(err)
	}
	if err := BuildFile(input, filepath.Join(dir, "demo"), true); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command(filepath.Join(dir, "demo")).CombinedOutput()
	if err != nil || string(out) != "12\n7\n8\n4\n" {
		t.Fatalf("demo: %v: %q", err, out)
	}
}
