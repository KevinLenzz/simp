package compiler

import (
	"os/exec"
	"strings"
	"testing"
)

func TestGenericReturnMismatch(t *testing.T) {
	code, err := Compile(`fun wrong'a(x:'a):'a=
    return 1.5
print(wrong(1))
`)
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("luajit", "-")
	cmd.Stdin = strings.NewReader(code)
	out, err := cmd.CombinedOutput()
	if err == nil || !strings.Contains(string(out), "expected 'a") {
		t.Fatalf("expected generic return mismatch, got %v: %s", err, out)
	}
}
