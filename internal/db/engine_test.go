package db

import (
	"fmt"
	"strconv"
	"strings"
	"sync"
	"testing"
)

func TestMemoizesUntilInputChanges(t *testing.T) {
	d := New()
	d.SetInput("a", 1)
	double := func(c *Ctx) int { return Input[int](c, "a") * 2 }
	if got := Run(d, "double", double); got != 2 {
		t.Fatalf("got %d", got)
	}
	if got := Run(d, "double", double); got != 2 {
		t.Fatalf("got %d", got)
	}
	if _, computed := d.Stats(); computed != 1 {
		t.Fatalf("computed %d times, want 1", computed)
	}
	d.SetInput("a", 1) // same value: no revision
	if got := Run(d, "double", double); got != 2 {
		t.Fatalf("got %d", got)
	}
	if _, computed := d.Stats(); computed != 1 {
		t.Fatalf("computed %d times after an unchanged write", computed)
	}
	d.SetInput("a", 5)
	if got := Run(d, "double", double); got != 10 {
		t.Fatalf("got %d", got)
	}
	if _, computed := d.Stats(); computed != 2 {
		t.Fatalf("computed %d times, want 2", computed)
	}
}

func TestUnrelatedQueriesAreNotRecomputed(t *testing.T) {
	d := New()
	d.SetInput("a", 1)
	d.SetInput("b", 1)
	a := func(c *Ctx) int { return Input[int](c, "a") }
	b := func(c *Ctx) int { return Input[int](c, "b") }
	Run(d, "a", a)
	Run(d, "b", b)
	d.ResetStats()
	d.SetInput("a", 2)
	Run(d, "a", a)
	Run(d, "b", b)
	if _, computed := d.Stats(); computed != 1 {
		t.Fatalf("computed %d queries, want 1", computed)
	}
}

// A dependency whose result does not change must not invalidate its dependents.
func TestEarlyCutoff(t *testing.T) {
	d := New()
	d.SetInput("name", "ada")
	d.SetInput("count", "1")
	length := func(c *Ctx) int { return len(Input[string](c, "name")) }
	summary := func(c *Ctx) string {
		return strings.Repeat("x", Query(c, "length", length)) + Input[string](c, "count")
	}
	if got := Run(d, "summary", summary); got != "xxx1" {
		t.Fatalf("got %q", got)
	}
	d.ResetStats()
	// Same length, different text: "length" recomputes, "summary" does not.
	d.SetInput("name", "bob")
	if got := Run(d, "summary", summary); got != "xxx1" {
		t.Fatalf("got %q", got)
	}
	if _, computed := d.Stats(); computed != 1 {
		t.Fatalf("computed %d queries, want 1 (only length)", computed)
	}
	d.SetInput("count", "2")
	if got := Run(d, "summary", summary); got != "xxx2" {
		t.Fatalf("got %q", got)
	}
	if _, computed := d.Stats(); computed != 2 {
		t.Fatalf("computed %d queries, want 2", computed)
	}
}

func TestDiamondDependency(t *testing.T) {
	d := New()
	d.SetInput("x", 2)
	shared := func(c *Ctx) int { return Input[int](c, "x") + 1 }
	left := func(c *Ctx) int { return Query(c, "shared", shared) * 2 }
	right := func(c *Ctx) int { return Query(c, "shared", shared) * 3 }
	top := func(c *Ctx) int { return Query(c, "left", left) + Query(c, "right", right) }
	if got := Run(d, "top", top); got != 15 {
		t.Fatalf("got %d", got)
	}
	d.ResetStats()
	d.SetInput("x", 3)
	if got := Run(d, "top", top); got != 20 {
		t.Fatalf("got %d", got)
	}
	if _, computed := d.Stats(); computed != 4 {
		t.Fatalf("computed %d queries, want 4 (shared once)", computed)
	}
}

func TestDeepChainVerifies(t *testing.T) {
	d := New()
	d.SetInput("x", 1)
	const depth = 50
	var step func(i int) func(*Ctx) int
	step = func(i int) func(*Ctx) int {
		return func(c *Ctx) int {
			if i == 0 {
				return Input[int](c, "x")
			}
			return Query(c, "q"+strconv.Itoa(i-1), step(i-1)) + 1
		}
	}
	run := func() int { return Run(d, "q"+strconv.Itoa(depth), step(depth)) }
	if got := run(); got != depth+1 {
		t.Fatalf("got %d", got)
	}
	d.ResetStats()
	d.SetInput("x", 10)
	if got := run(); got != depth+10 {
		t.Fatalf("got %d", got)
	}
	if _, computed := d.Stats(); computed != depth+1 {
		t.Fatalf("computed %d queries, want %d", computed, depth+1)
	}
}

func TestConcurrentCallersComputeOnce(t *testing.T) {
	d := New()
	d.SetInput("x", 1)
	var mu sync.Mutex
	calls := 0
	slow := func(c *Ctx) int {
		mu.Lock()
		calls++
		mu.Unlock()
		return Input[int](c, "x") * 2
	}
	var wg sync.WaitGroup
	for i := 0; i < 20; i++ {
		wg.Go(func() {
			if got := Run(d, "slow", slow); got != 2 {
				t.Errorf("got %d", got)
			}
		})
	}
	wg.Wait()
	if calls != 1 {
		t.Fatalf("computed %d times, want 1", calls)
	}
}

func TestCycleIsReported(t *testing.T) {
	d := New()
	defer func() {
		if r := recover(); r == nil || !strings.Contains(fmt.Sprint(r), "query cycle") {
			t.Fatalf("recovered %v", r)
		}
	}()
	Run(d, "a", func(c *Ctx) int {
		return Query(c, "b", func(c *Ctx) int { return Query(c, "a", func(c *Ctx) int { return 0 }) })
	})
}

func TestUnsetInputPanics(t *testing.T) {
	d := New()
	defer func() {
		if r := recover(); r == nil || !strings.Contains(fmt.Sprint(r), "unset input") {
			t.Fatalf("recovered %v", r)
		}
	}()
	Run(d, "a", func(c *Ctx) int { return Input[int](c, "missing") })
}
