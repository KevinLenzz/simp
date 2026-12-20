// Package pipeline runs the compiler frontend and backend of one unit: it
// parses the source, checks it, decides whether diagnostics block code
// generation, chooses runtime panic stubs for broken or unreachable code, and
// lowers the tree to Lua.
//
// The frontend never stops at the first problem: parse and checker diagnostics
// are collected together. The backend mode then decides what happens to them:
// ModeStrict refuses to generate code when an error is present, while
// ModeDeferErrors replaces each erroneous clause or statement with a runtime
// panic stub so the rest of the program still builds and runs.
package pipeline

import (
	"simp/internal/ast"
	"simp/internal/check"
	"simp/internal/diag"
	"simp/internal/lower"
	"simp/internal/parse"
)

// Mode selects how error diagnostics affect code generation.
type Mode int

const (
	// ModeStrict blocks code generation when any error diagnostic exists.
	ModeStrict Mode = iota
	// ModeDeferErrors lowers erroneous clauses and statements to runtime panic
	// stubs instead of blocking.
	ModeDeferErrors
)

// Options configures one run.
type Options struct {
	// Mode is the backend policy for error diagnostics.
	Mode Mode
	// StubUnused replaces every clause of a function that check.Reachable
	// reports unreachable with a runtime panic stub.
	StubUnused bool
	// Builtins replaces the runtime builtin set of the checker.
	Builtins map[string]bool
	// Imports binds dependency aliases for the checker. Aliases present in Env
	// but not here are treated as opaque modules.
	Imports map[string]check.Import
	// Env is what the lowering knows about the modules around the unit.
	Env lower.Env
}

// Result is the outcome of one run. Even when Run returns an error, Source,
// File and Diagnostics are filled in for rendering.
type Result struct {
	// Source is the text the tree was built from (expanded when macros were
	// used).
	Source *diag.Source
	// File is the syntax tree, never nil.
	File *ast.File
	// Diagnostics holds every parse and semantic diagnostic, sorted.
	Diagnostics diag.List
	// Lua is the lowered code when code generation succeeded.
	Lua string
	// CNames lists the C functions the unit calls.
	CNames []string
}

// Run parses, checks and (unless diagnostics block it) lowers one unit.
func Run(name, text string, opts Options) (Result, error) {
	src := diag.NewSource(name, text)
	esrc, file, diags := parse.ParseUnit(src)
	if file == nil {
		file = &ast.File{}
	}
	env := check.Env{
		Builtins: opts.Builtins,
		Imports:  map[string]check.Import{},
	}
	for alias, imp := range opts.Imports {
		env.Imports[alias] = imp
	}
	for alias := range opts.Env.Imports {
		if _, ok := env.Imports[alias]; !ok {
			env.Imports[alias] = check.Import{Opaque: true}
		}
	}
	chk := check.New(esrc, env)
	chk.Check(file)
	all := make(diag.List, 0, len(diags)+len(chk.Diagnostics))
	all = append(all, diags...)
	all = append(all, chk.Diagnostics...)
	all.Sort()

	res := Result{Source: esrc, File: file, Diagnostics: all}
	if opts.Mode == ModeStrict && all.HasErrors() {
		return res, &diag.Error{Files: []*diag.File{{Source: esrc, Diagnostics: all}}}
	}

	stubs := map[diag.Span]string{}
	if opts.Mode == ModeDeferErrors {
		stubs = lower.PlanStubs(esrc, file, all)
	}
	if opts.StubUnused {
		for fun, reach := range check.Reachable(file) {
			if reach {
				continue
			}
			for i := range fun.Clauses {
				span := fun.Clauses[i].Span()
				if _, ok := stubs[span]; !ok {
					stubs[span] = "simp: unreachable function " + fun.Name
				}
			}
		}
	}
	code, names := lower.Unit(esrc, file, opts.Env, lower.Options{
		Tolerant: opts.Mode == ModeDeferErrors,
		Stubs:    stubs,
	})
	res.Lua = code
	res.CNames = names
	return res, nil
}
