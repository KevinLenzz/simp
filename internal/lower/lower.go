// Package lower turns the syntax tree of internal/ast into the Lua the Simp
// runtime executes.
//
// The emitter is the code generator of the legacy compiler in
// internal/compiler, separated from parsing: internal/parse builds the tree
// and this package renders it. Every construct keeps the legacy shape
// — the fresh variable naming style, module tables and exports, multi-clause
// functions with their pattern conditions, generators, decorators, closures,
// propagation — so a program lowered from a tree runs exactly like the same
// program compiled from source.
//
// Lowering never reports errors: diagnostics belong to the parser and the
// semantic checker. A tree that carries an ast.ErrorExpr or ast.ErrorStmt
// placeholder is lowered only when Options.Tolerant is set, and a caller that
// wants broken code to stay loadable passes the spans PlanStubs selected in
// Options.Stubs.
package lower

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"

	"simp/internal/ast"
	"simp/internal/check"
	"simp/internal/diag"
	"simp/internal/prelude"
)

// Env carries what a unit needs to know about the units around it.
type Env struct {
	// Module is the Lua expression of the enclosing module, "" at top level.
	Module string
	// Modules is the registry shared by every unit: module Lua expression to
	// public member to Lua field expression. Lowering a unit adds to it.
	Modules map[string]map[string]string
	// Foreign marks module expressions whose members are resolved dynamically.
	Foreign map[string]bool
	// Imports binds dependency aliases to Lua expressions in the unit scope.
	Imports map[string]string
}

// Options tunes how a tree that cannot be lowered faithfully is rendered.
type Options struct {
	// Tolerant lowers error placeholders instead of failing on them.
	Tolerant bool
	// Stubs replaces the clause and statement spans it holds with a runtime
	// panic carrying the message.
	Stubs map[diag.Span]string
}

// cExpr is the built-in C module, which is what the name C resolves to unless
// a local declaration shadows it.
const cExpr = `R["C"]`

var cIdentifier = regexp.MustCompile(`^[a-zA-Z_][a-zA-Z_0-9]*$`)

// predeclareFunctions hoists locals for top-level functions only when a
// statement refers to a function declared later, enabling mutual recursion
// without changing output for existing single-pass programs.
func (l *lowerer) predeclareFunctions(stmts []ast.Stmt) {
	index := map[string]int{}
	for i, s := range stmts {
		if f, ok := s.(*ast.Fun); ok && !f.IsOp {
			if _, exists := index[f.Name]; !exists {
				index[f.Name] = i
			}
		}
	}
	if len(index) == 0 {
		return
	}
	forward := false
	for i, s := range stmts {
		if _, ok := s.(*ast.Fun); !ok {
			continue
		}
		check.Walk(s, func(n ast.Node) bool {
			if id, ok := n.(*ast.Ident); ok {
				if at, exists := index[id.Name]; exists && at > i {
					forward = true
				}
			}
			return true
		})
	}
	if !forward {
		return
	}
	if l.predeclared == nil {
		l.predeclared = map[*ast.Fun]string{}
	}
	scope := l.scopes[len(l.scopes)-1]
	for _, s := range stmts {
		f, ok := s.(*ast.Fun)
		if !ok || f.IsOp {
			continue
		}
		if _, exists := scope[f.Name]; exists {
			continue
		}
		target := l.bind(f.Name)
		l.emit("local %s", target)
		l.predeclared[f] = target
	}
}

// Unit lowers one compilation unit. cnames lists the C functions it calls
// through the builtin C module, in first-use order, without duplicates.
func Unit(src *diag.Source, file *ast.File, env Env, opts Options) (code string, cnames []string) {
	l := &lowerer{
		src:     src,
		opts:    opts,
		out:     new(strings.Builder),
		labels:  map[string]string{},
		modules: env.Modules,
		foreign: env.Foreign,
		module:  env.Module,
	}
	if l.modules == nil {
		l.modules = map[string]map[string]string{}
	}
	if l.foreign == nil {
		l.foreign = map[string]bool{}
	}
	l.push()
	for alias, expr := range env.Imports {
		l.scopes[0][alias] = expr
	}
	if file != nil {
		l.predeclareActors(file.Stmts)
		l.predeclareFunctions(file.Stmts)
		for _, s := range file.Stmts {
			l.statement(s)
		}
	}
	return l.out.String(), l.cnames
}

// lowerer holds the state of one unit: the output being built, the scopes that
// map Simp names to Lua variables, the module registry and the serial that
// names fresh variables.
type lowerer struct {
	src  *diag.Source
	opts Options
	out  *strings.Builder
	// valueTarget receives the last expression evaluated in an if-expression branch.
	valueTarget string
	// loopTargets holds the result local of each enclosing loop ("" for
	// statement loops whose value is discarded).
	loopTargets []string
	// scopes maps a Simp name to its Lua variable, innermost last.
	scopes  []map[string]string
	modules map[string]map[string]string
	foreign map[string]bool
	// module is the Lua expression of the module declarations export into.
	module string
	serial int
	// result is the return type annotation of the clause being lowered.
	result   string
	generics []string
	// generator records that the clause being lowered yields.
	generator   bool
	labels      map[string]string
	cnames      []string
	predeclared map[*ast.Fun]string
	actorVars   map[*ast.ActorDecl]string
	actorStates map[string]bool
}

func q(s string) string { return strconv.Quote(s) }

func (l *lowerer) emit(f string, a ...any) { fmt.Fprintf(l.out, f+"\n", a...) }

func (l *lowerer) fresh() string {
	l.serial++
	return fmt.Sprintf("v%d", l.serial)
}

func (l *lowerer) push() { l.scopes = append(l.scopes, make(map[string]string)) }

func (l *lowerer) pop() { l.scopes = l.scopes[:len(l.scopes)-1] }

// bind declares a name in the innermost scope and returns its Lua variable.
func (l *lowerer) bind(id string) string {
	if len(l.scopes) == 0 {
		l.push()
	}
	v := l.fresh()
	l.scopes[len(l.scopes)-1][id] = v
	return v
}

// predeclareActors hoists locals for the direct actor declarations of one
// block, so functions above an actor can still refer to its definition value.
func (l *lowerer) predeclareActors(stmts []ast.Stmt) {
	for _, s := range stmts {
		a, ok := s.(*ast.ActorDecl)
		if !ok {
			continue
		}
		if _, exists := l.actorVars[a]; exists {
			continue
		}
		if len(l.scopes) == 0 {
			l.push()
		}
		target := l.fresh()
		l.scopes[len(l.scopes)-1][a.Name] = target
		l.emit("local %s", target)
		if l.actorVars == nil {
			l.actorVars = map[*ast.ActorDecl]string{}
		}
		l.actorVars[a] = target
	}
}

// isActorState reports whether id names an actor state field that is not
// shadowed by a local binding in the current scopes.
func (l *lowerer) isActorState(id string) bool {
	if l.actorStates == nil || !l.actorStates[id] {
		return false
	}
	for i := len(l.scopes) - 1; i >= 0; i-- {
		if _, ok := l.scopes[i][id]; ok {
			return false
		}
	}
	return true
}

// name resolves a Simp name, falling back to the builtin of the same name.
func (l *lowerer) name(id string) string {
	for i := len(l.scopes) - 1; i >= 0; i-- {
		if v, ok := l.scopes[i][id]; ok {
			return v
		}
	}
	if l.isActorState(id) {
		return "R.get(_state,R.atom(" + q(id) + "))"
	}
	if prelude.Lookup(id) != nil {
		return "P[" + q(id) + "]"
	}
	return "R[" + q(id) + "]"
}

// export publishes a name in the enclosing module. Private names and names
// declared outside a module are not exported.
func (l *lowerer) export(id string) {
	if l.module == "" || id == "" || id[0] == '$' {
		return
	}
	v := l.name(id)
	field := l.module + "[" + q(id) + "]"
	l.emit("%s = %s", field, v)
	if l.modules[l.module] == nil {
		l.modules[l.module] = map[string]string{}
	}
	l.modules[l.module][id] = field
	// Imported submodules are resolved by field expression, not local name.
	if members, ok := l.modules[v]; ok {
		l.modules[field] = members
	} else {
		delete(l.modules, field)
	}
}

// stub returns the panic message that replaces the node with the given span.
func (l *lowerer) stub(span diag.Span) (string, bool) {
	if len(l.opts.Stubs) == 0 {
		return "", false
	}
	msg, ok := l.opts.Stubs[span]
	return msg, ok
}

// received turns the nil of a closed channel into None; false stays a message.
func received(value string) string {
	return "(function(v) if v==nil then return R.None end return v end)(" + value + ")"
}

// noteC records a C function the unit calls, in first-use order.
func (l *lowerer) noteC(name string) {
	if !cIdentifier.MatchString(name) {
		return
	}
	for _, n := range l.cnames {
		if n == name {
			return
		}
	}
	l.cnames = append(l.cnames, name)
}

// cLiteralName reads the function name of a C("name", ...) call. Only a
// literal without interpolation or escapes names a C function.
func cLiteralName(token string) (string, bool) {
	if len(token) < 2 {
		return "", false
	}
	switch token[0] {
	case '"':
		if strings.HasPrefix(token, `"""`) {
			return "", false
		}
		s := token[1 : len(token)-1]
		if strings.ContainsAny(s, "{$#\\") {
			return "", false
		}
		return s, true
	case '`':
		return token[1 : len(token)-1], true
	}
	return "", false
}

// cnameArg returns the C function name of the first argument of a call on the
// builtin C module. The argument has to be the string token itself, as the
// legacy emitter reads the token that follows the opening parenthesis.
func (l *lowerer) cnameArg(args []ast.Arg) (string, bool) {
	if len(args) == 0 || l.src == nil {
		return "", false
	}
	s, ok := args[0].Value.(*ast.Str)
	if !ok || args[0].Span() != s.Span() {
		return "", false
	}
	span := s.Span()
	if span.StartByte < 0 || span.EndByte > len(l.src.Text) || span.StartByte > span.EndByte {
		return "", false
	}
	return cLiteralName(l.src.Text[span.StartByte:span.EndByte])
}

// matchID is the identifier test of pattern positions, which is also the test
// for a member name of a foreign module.
func matchID(s string) bool {
	return s != "" && (s[0] == '_' || s[0] >= 'a' && s[0] <= 'z' || s[0] >= 'A' && s[0] <= 'Z')
}

// argSuffix appends a comma when a call has arguments.
func argSuffix(args string) string {
	if args == "" {
		return ""
	}
	return "," + args
}

// errorExpr lowers the placeholder of an expression that could not be parsed.
func (l *lowerer) errorExpr(e *ast.ErrorExpr) string {
	if !l.opts.Tolerant {
		panic(fmt.Sprintf("lower: %s placeholder for an expression (%s) at %d:%d; pass Options.Tolerant to lower it",
			e.Code, e.Message, e.Span().Start.Row+1, e.Span().Start.Column+1))
	}
	return "error(" + q("simp: "+e.Message) + ")"
}

// errorStmt lowers the placeholder of a statement that could not be parsed.
func (l *lowerer) errorStmt(s *ast.ErrorStmt) {
	if !l.opts.Tolerant {
		panic(fmt.Sprintf("lower: %s placeholder for a statement (%s) at %d:%d; pass Options.Tolerant to lower it",
			s.Code, s.Message, s.Span().Start.Row+1, s.Span().Start.Column+1))
	}
	l.emit("error(%s)", q("simp: "+s.Message))
}
