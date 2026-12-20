package compiler

import (
	"strings"
	"testing"
)

func TestPrefixPatternValidation(t *testing.T) {
	for _, tc := range []struct{ src, want string }{
		{"fun f([| tail])=\n    return 1\n", "list tail needs an element before |"},
		{"fun f((a | tail))=\n    return 1\n", "| tail"},
		{"fun f(1 <> rest)=\n    return 1\n", "string literal"},
		{"fun f(\"a{x}\" <> rest)=\n    return 1\n", "string literal"},
		{"fun f(a \\\\ 1, b)=\n    return a\n", "required parameter cannot follow"},
		{"fun f([a] \\\\ [])=\n    return a\n", "simple name"},
	} {
		if _, _, err := CompileUnit(tc.src); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%q: error = %v, want %q", tc.src, err, tc.want)
		}
	}
}
