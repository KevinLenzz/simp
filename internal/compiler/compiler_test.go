package compiler

import (
	"strings"
	"testing"
)

func TestCompileErrors(t *testing.T) {
	for _, tc := range []struct {
		name, src, want string
	}{
		{"private import", "mod M:\n    $secret := 1\nuse M.$secret\n", `no public member "$secret"`},
		{"undeclared assignment", "x = 1\n", `undeclared variable "x"`},
		{"break outside loop", "break\n", "break outside loop"},
		{"unknown label", "break missing\n", `unknown break label "missing"`},
		{"return outside function", "return 1\n", "return outside function"},
		{"propagation outside function", "x := Ok(1)?\n", "? outside function"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			_, err := Compile(tc.src)
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Errorf("Compile error: %v, want substring %q", err, tc.want)
			}
		})
	}
}
