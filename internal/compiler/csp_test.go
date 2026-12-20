package compiler

import "testing"

func TestCSPErrors(t *testing.T) {
	for _, src := range []string{
		"go 1\n",
		"select:\n    default:\n        print(1)\n    default:\n        print(2)\n",
		"select:\n    case x := ch:\n        print(x)\n",
		"sort(xs, |a,b|{<-ch})\n",
		"xs.sorted(|a,b|{recv(ch)})\n",
	} {
		if _, err := Compile(src); err == nil {
			t.Errorf("accepted %q", src)
		}
	}
}
