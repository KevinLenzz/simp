// Package db is a small demand-driven query engine in the style of Salsa.
//
// Inputs are cells written with SetInput. Queries are pure functions of other
// queries and inputs, evaluated on demand and memoized. Every read a query
// performs is recorded as a dependency edge. When an input changes, the global
// revision advances and queries are verified lazily: a query is recomputed only
// if one of its dependencies changed. A recomputed query whose result equals
// the previous one keeps its old change revision, so its dependents stay valid
// (early cutoff).
//
// This is what lets a resident compiler keep everything in memory, the way Zig
// shares its AST and semantic results with the editor: an edit re-runs only the
// queries that depend on the edited file, and only as far as their results
// actually change. Dependencies and the embedded runtime are parsed and
// checked once and stay cached.
package db

import (
	"reflect"
	"slices"
	"strings"
	"sync"

	"golang.org/x/sync/singleflight"
)

// Revision counts input changes.
type Revision uint64

func (db *DB) Revision() Revision {
	db.mu.Lock()
	defer db.mu.Unlock()
	return db.clock
}

type input struct {
	value     any
	changedAt Revision
}

type dependency struct {
	key       string
	changedAt Revision
}

type entry struct {
	compute   func(*Ctx) any
	value     any
	deps      []dependency
	changedAt Revision
	verified  Revision
	computed  bool
}

// DB holds inputs and memoized query results. Use New to create one.
type DB struct {
	mu       sync.Mutex
	clock    Revision
	inputs   map[string]*input
	memo     map[string]*entry
	flight   singleflight.Group
	computes uint64
}

// Ctx is the handle a query uses to read inputs and call other queries. Every
// read is recorded as a dependency of the query being evaluated.
type Ctx struct {
	db    *DB
	deps  []dependency
	seen  map[string]bool
	chain []string
}

// New returns an empty database.
func New() *DB {
	return &DB{inputs: map[string]*input{}, memo: map[string]*entry{}}
}

// SetInput stores an input value. The revision advances only when the value
// actually changes.
func (db *DB) SetInput(key string, value any) {
	db.mu.Lock()
	defer db.mu.Unlock()
	in := db.inputs[key]
	if in == nil {
		db.clock++
		db.inputs[key] = &input{value: value, changedAt: db.clock}
		return
	}
	if reflect.DeepEqual(in.value, value) {
		return
	}
	db.clock++
	in.value, in.changedAt = value, db.clock
}

// Run evaluates a top-level query.
func Run[T any](db *DB, key string, compute func(*Ctx) T) T {
	value, _ := db.fetch(key, func(c *Ctx) any { return compute(c) }, []string{key})
	return value.(T)
}

// Input reads an input from inside a query. It panics when the input is unset.
func Input[T any](c *Ctx, key string) T {
	c.db.mu.Lock()
	in := c.db.inputs[key]
	c.db.mu.Unlock()
	if in == nil {
		panic("db: unset input " + key)
	}
	c.depend(key, in.changedAt)
	return in.value.(T)
}

// Query evaluates another query from inside a query, reusing its memoized
// result when its dependencies have not changed.
func Query[T any](c *Ctx, key string, compute func(*Ctx) T) T {
	if slices.Contains(c.chain, key) {
		panic("db: query cycle: " + strings.Join(append(slices.Clone(c.chain), key), " -> "))
	}
	value, rev := c.db.fetch(key, func(c *Ctx) any { return compute(c) }, append(slices.Clone(c.chain), key))
	c.depend(key, rev)
	return value.(T)
}

func (c *Ctx) depend(key string, rev Revision) {
	if c.seen[key] {
		return
	}
	c.seen[key] = true
	c.deps = append(c.deps, dependency{key: key, changedAt: rev})
}

// fetch returns the current value of a query and the revision at which it last
// changed. chain lists the queries being computed by the current call.
func (db *DB) fetch(key string, compute func(*Ctx) any, chain []string) (any, Revision) {
	db.mu.Lock()
	e := db.memo[key]
	if e == nil {
		e = &entry{compute: compute}
		db.memo[key] = e
	}
	if e.computed && e.verified == db.clock {
		value, rev := e.value, e.changedAt
		db.mu.Unlock()
		return value, rev
	}
	deps, computed, now := slices.Clone(e.deps), e.computed, db.clock
	db.mu.Unlock()

	// Red-green: make every dependency current, then compare change revisions.
	if computed {
		fresh := true
		for _, d := range deps {
			rev, ok := db.currentRevision(d.key, chain)
			if !ok || rev != d.changedAt {
				fresh = false
				break
			}
		}
		if fresh {
			db.mu.Lock()
			// Verified as of now; a later input change advances the clock past it.
			if e.verified != now {
				e.verified = now
			}
			value, rev := e.value, e.changedAt
			db.mu.Unlock()
			return value, rev
		}
	}

	// Green failed: recompute, at most once per key even with concurrent callers.
	// A caller that reaches the singleflight after another one already finished
	// re-checks the entry instead of computing a second time.
	value, _, _ := db.flight.Do(key, func() (any, error) {
		db.mu.Lock()
		cur := db.memo[key]
		if cur.computed && cur.verified == db.clock {
			v := cur.value
			db.mu.Unlock()
			return v, nil
		}
		db.mu.Unlock()
		return db.recompute(key, chain), nil
	})
	db.mu.Lock()
	rev := db.memo[key].changedAt
	db.mu.Unlock()
	return value, rev
}

// currentRevision returns the change revision of an input or query, making a
// stale query current first. It reports false for an unknown key or a cycle.
func (db *DB) currentRevision(key string, chain []string) (Revision, bool) {
	db.mu.Lock()
	if in := db.inputs[key]; in != nil {
		rev := in.changedAt
		db.mu.Unlock()
		return rev, true
	}
	child := db.memo[key]
	db.mu.Unlock()
	if child == nil || slices.Contains(chain, key) {
		return 0, false
	}
	_, rev := db.fetch(key, child.compute, append(slices.Clone(chain), key))
	return rev, true
}

func (db *DB) recompute(key string, chain []string) any {
	db.mu.Lock()
	e := db.memo[key]
	compute, old, hadOld := e.compute, e.value, e.computed
	start := db.clock
	db.computes++
	db.mu.Unlock()

	ctx := &Ctx{db: db, seen: map[string]bool{}, chain: chain}
	value := compute(ctx)

	db.mu.Lock()
	defer db.mu.Unlock()
	e.value, e.deps, e.computed = value, ctx.deps, true
	// The result is valid as of the revision it was computed against.
	e.verified = start
	// Early cutoff: an unchanged result keeps its change revision.
	if !hadOld || !reflect.DeepEqual(old, value) {
		e.changedAt = start
	}
	return value
}

// Stats returns the number of memoized queries and how many query evaluations
// have run since the last ResetStats.
func (db *DB) Stats() (memoized int, computed uint64) {
	db.mu.Lock()
	defer db.mu.Unlock()
	return len(db.memo), db.computes
}

// ResetStats restarts the evaluation counter.
func (db *DB) ResetStats() {
	db.mu.Lock()
	defer db.mu.Unlock()
	db.computes = 0
}
