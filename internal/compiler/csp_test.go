package compiler

import "testing"

func TestRemovedGoroutineSyntax(t *testing.T) {
	for _, src := range []string{
		"go f(1)\n",
		"select:\n    default:\n        print(1)\n",
		"ch := chan()\n",
		"x := <-ch\n",
		"fun f()=\n    return spawn(||{None})\n",
	} {
		if _, err := Compile(src); err == nil {
			t.Errorf("accepted removed syntax %q", src)
		}
	}
}

func TestActorAskInSortCallbackRejected(t *testing.T) {
	if _, err := Compile("xs.sorted(|a,b|{ask(pid, 1)})\n"); err == nil {
		t.Error("accepted blocking ask in sort callback")
	}
}
