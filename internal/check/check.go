// Package check implements the semantic checker of Simp.
//
// The checker walks the syntax tree of one unit, resolves every name against a
// chain of lexical scopes and records what it finds as diagnostics. It never
// stops at the first problem: an unknown name is reported and the walk goes
// on, so one pass reports every error of a file. The placeholders the parser
// leaves behind (ast.ErrorStmt and ast.ErrorExpr) are skipped, and no input
// makes Check panic.
//
// The rules mirror what internal/compiler enforced while it emitted Lua:
// module exports and private names, the case of function and module names,
// the scope of break and labels, the placement of return, yield and ?, the
// type parameters of a function, the blocking operations a sort callback may
// not contain and the literal name a C call needs.
package check

import (
	"regexp"
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/prelude"
)

// Kind classifies what a symbol names.
type Kind int

// The kinds of symbol the checker tells apart.
const (
	KindValue Kind = iota
	KindFunc
	KindModule
	KindBuiltin
)

// String returns the name of the kind.
func (k Kind) String() string {
	switch k {
	case KindValue:
		return "value"
	case KindFunc:
		return "func"
	case KindModule:
		return "module"
	case KindBuiltin:
		return "builtin"
	}
	return "unknown"
}

// Symbol is one name binding.
type Symbol struct {
	// Name is the identifier the symbol is bound to.
	Name string
	// Kind tells a value from a function, a module and a runtime builtin.
	Kind Kind
	// Span is where the name was declared. It is zero for a symbol that comes
	// from an import or from the runtime.
	Span diag.Span
	// Private marks a name a module does not export: it starts with $.
	Private bool
	// Members holds the declarations of a module symbol. Private members are
	// kept and flagged, so that a private access can be told apart from a
	// missing member. It is nil when the members are not known.
	Members map[string]*Symbol
}

// Interface is the set of names a unit declares at its top level.
type Interface struct {
	Members map[string]*Symbol
}

// Import is a module another unit provides.
type Import struct {
	// Opaque marks a module whose members are not known, such as a Lua or a C
	// dependency: only explicit names can be imported from it.
	Opaque bool
	// Iface holds the members of a module the checker knows.
	Iface *Interface
}

// Env is what a unit knows about the world outside its own source.
type Env struct {
	// Imports binds the dependency aliases of the unit in its file scope.
	Imports map[string]Import
	// Builtins overrides the implicit global names. Globals() is used when
	// it is nil.
	Builtins map[string]bool
	// Resolve is an optional fallback for modules that live in another file.
	Resolve func(name string) (Import, bool)
}

// Checker walks one syntax tree.
type Checker struct {
	// Scope is the scope the walk is currently in.
	Scope *Scope
	// Diagnostics collects every problem found, in the order it was found.
	Diagnostics diag.List

	src            *diag.Source
	builtins       map[string]bool
	imports        map[string]Import
	resolve        func(name string) (Import, bool)
	builtinModules map[string]*Symbol
	opaque         map[*Symbol]bool
	errSpans       []diag.Span

	// module is the module whose body is being walked, nil outside a module
	// body: only declarations made directly in a module body are its members.
	module *Symbol
	// loops counts the loops of the function being walked.
	loops int
	// labels holds the labels of the function being walked, innermost last.
	labels []string
	// funcDepth counts the function clauses and closures being walked.
	funcDepth int
	// generics holds the type parameters of the function being walked.
	generics map[string]bool
	// actorHandler marks the body of an actor on-clause, where yield is not
	// allowed because handlers are message callbacks, not generators.
	actorHandler bool
}

// Result is what one check produced.
type Result struct {
	// Interface holds the declarations of the unit.
	Interface *Interface
	// Errors lists the spans of the error diagnostics, for the backend.
	Errors []diag.Span
}

// New returns a checker for src. The dependency aliases of env are bound in
// the file scope.
func New(src *diag.Source, env Env) *Checker {
	if src == nil {
		src = diag.NewSource("", "")
	}
	c := &Checker{
		src:      src,
		builtins: env.Builtins,
		imports:  env.Imports,
		resolve:  env.Resolve,
		opaque:   make(map[*Symbol]bool),
	}
	if c.builtins == nil {
		c.builtins = Globals()
	}
	c.reset()
	return c
}

// Check walks file and returns what it found. It never panics and never stops
// at the first error. Diagnostics of a previous Check are dropped.
func (c *Checker) Check(file *ast.File) *Result {
	res := &Result{Interface: InterfaceOf(file)}
	c.Diagnostics = nil
	c.errSpans = nil
	c.reset()
	root := c.Scope
	func() {
		defer func() {
			r := recover()
			if r == nil {
				return
			}
			// A tree that cannot be walked must not take the caller down.
			c.Scope = root
			c.module, c.loops, c.labels, c.funcDepth, c.generics = nil, 0, nil, 0, nil
			c.errorf(spanOf(file), diag.CodeSyntax, "internal checker error: %v", r)
		}()
		if file != nil {
			for _, st := range file.Stmts {
				if f, ok := st.(*ast.Fun); ok && !f.IsOp {
					c.Scope.Declare(&Symbol{Name: f.Name, Kind: KindFunc, Span: orSpan(f.NameSpan, f.Span())})
				}
			}
			c.stmts(file.Stmts)
		}
	}()
	c.Scope = root
	res.Errors = c.errSpans
	return res
}

// reset puts the checker back into its initial state: a fresh file scope that
// holds the dependency aliases, and no module, loop, label or function.
func (c *Checker) reset() {
	c.Scope = NewScope(nil)
	c.module, c.loops, c.labels, c.funcDepth, c.generics = nil, 0, nil, 0, nil
	c.actorHandler = false
	c.initBuiltinModules()
	for name, imp := range c.imports {
		c.Scope.Declare(c.importSymbol(name, imp))
	}
}

// initBuiltinModules builds the modules the runtime provides: FunTools with
// its wraps member, and the opaque C and Lua modules.
func (c *Checker) initBuiltinModules() {
	funTools := &Symbol{
		Name:    "FunTools",
		Kind:    KindModule,
		Members: map[string]*Symbol{"wraps": {Name: "wraps", Kind: KindFunc}},
	}
	cModule := &Symbol{Name: "C", Kind: KindModule}
	c.builtinModules = map[string]*Symbol{"FunTools": funTools, "C": cModule}
	c.opaque[cModule] = true
	luaModule := &Symbol{Name: "Lua", Kind: KindModule}
	c.builtinModules["Lua"] = luaModule
	c.opaque[luaModule] = true
}

// importSymbol builds the module symbol of an import. A module without an
// interface is treated like an opaque one: nothing is known about it.
func (c *Checker) importSymbol(name string, imp Import) *Symbol {
	sym := &Symbol{Name: name, Kind: KindModule}
	if imp.Iface != nil {
		sym.Members = imp.Iface.Members
	}
	if imp.Opaque || imp.Iface == nil {
		c.opaque[sym] = true
	}
	return sym
}

// lookup resolves a name: the scope chain first, then the modules and the
// functions of the runtime.
func (c *Checker) lookup(name string) (*Symbol, bool) {
	if sym, ok := c.Scope.Lookup(name); ok {
		return sym, true
	}
	if sym, ok := c.builtinModules[name]; ok {
		return sym, true
	}
	if c.builtins[name] {
		if prelude.Lookup(name) != nil {
			return &Symbol{Name: name, Kind: KindFunc}, true
		}
		return &Symbol{Name: name, Kind: KindBuiltin}, true
	}
	return nil, false
}

// shadowed reports whether a declaration hides the runtime name.
func (c *Checker) shadowed(name string) bool {
	_, ok := c.Scope.Lookup(name)
	return ok
}

func (c *Checker) push() { c.Scope = NewScope(c.Scope) }

func (c *Checker) pop() { c.Scope = c.Scope.Parent() }

// declare binds name in the current scope and records it as a member of the
// module being walked.
func (c *Checker) declare(name string, kind Kind, span diag.Span) *Symbol {
	sym := c.declareLocal(name, kind, span)
	c.addMember(sym)
	return sym
}

// declareLocal binds name in the current scope only.
func (c *Checker) declareLocal(name string, kind Kind, span diag.Span) *Symbol {
	sym := &Symbol{Name: name, Kind: kind, Span: span, Private: isPrivate(name)}
	c.Scope.Declare(sym)
	return sym
}

func (c *Checker) addMember(sym *Symbol) {
	if c.module == nil {
		return
	}
	if c.module.Members == nil {
		c.module.Members = make(map[string]*Symbol)
	}
	c.module.Members[sym.Name] = sym
}

// errorf records an error diagnostic and returns it.
func (c *Checker) errorf(span diag.Span, code, format string, args ...any) diag.Diagnostic {
	d := diag.Errorf(c.src, span, code, format, args...)
	c.Diagnostics = append(c.Diagnostics, d)
	c.errSpans = append(c.errSpans, span)
	return d
}

// warnf records a warning diagnostic without blocking code generation.
func (c *Checker) warnf(span diag.Span, code, format string, args ...any) diag.Diagnostic {
	d := diag.Warningf(c.src, span, code, format, args...)
	c.Diagnostics = append(c.Diagnostics, d)
	return d
}

// errorfRelated records an error diagnostic with a secondary location.
func (c *Checker) errorfRelated(span, related diag.Span, note, code, format string, args ...any) {
	d := c.errorf(span, code, format, args...)
	if related == (diag.Span{}) {
		return
	}
	c.Diagnostics[len(c.Diagnostics)-1] = diag.WithRelated(d, c.src, related, note)
}

// outsideFunction reports a statement or expression that only a function may
// contain when the walk is not inside one.
func (c *Checker) outsideFunction(word string, span diag.Span) {
	if c.funcDepth == 0 {
		c.errorf(span, diag.CodeOutsideFunction, "%s outside function", word)
	}
}

// isPrivate reports whether a name is one a module keeps to itself.
func isPrivate(name string) bool { return strings.HasPrefix(name, "$") }

// moduleName is the shape a module name must have: an uppercase letter, or a
// private module whose name starts with $ and continues with a letter.
var moduleName = regexp.MustCompile(`^([A-Z]|\$[a-zA-Z_])[a-zA-Z_0-9]*$`)

// lowerFirst reports whether a function name starts with a lowercase letter.
func lowerFirst(name string) bool {
	return name != "" && name[0] >= 'a' && name[0] <= 'z'
}

// orSpan returns a, or b when a is not set.
func orSpan(a, b diag.Span) diag.Span {
	if a == (diag.Span{}) {
		return b
	}
	return a
}

// spanOf returns the span of a node, or the zero span for a missing one.
func spanOf(n ast.Node) diag.Span {
	if nilNode(n) {
		return diag.Span{}
	}
	return n.Span()
}
