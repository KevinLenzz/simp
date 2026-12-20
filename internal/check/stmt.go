package check

import (
	"simp/internal/ast"
	"simp/internal/diag"
)

// stmts checks a list of statements in the current scope.
func (c *Checker) stmts(list []ast.Stmt) {
	for _, s := range list {
		c.stmt(s)
	}
}

func (c *Checker) stmt(s ast.Stmt) {
	if nilNode(s) {
		return
	}
	switch x := s.(type) {
	case *ast.ErrorStmt:
		// The parser already reported it.
	case *ast.Decl:
		c.declStmt(x)
	case *ast.Destructure:
		c.destructure(x)
	case *ast.Assign:
		c.assign(x)
	case *ast.ExprStmt:
		c.expr(x.X)
	case *ast.Return:
		c.outsideFunction("return", x.Span())
		c.expr(x.Value)
	case *ast.Yield:
		c.outsideFunction("yield", x.Span())
		if c.actorHandler {
			c.errorf(x.Span(), diag.CodeSyntax, "yield is not allowed inside an actor handler")
		}
		c.expr(x.Value)
	case *ast.Go:
		c.expr(x.Call)
	case *ast.Send:
		c.expr(x.Ch)
		c.expr(x.Value)
	case *ast.If:
		c.control(func() {
			c.expr(x.Cond)
			c.block(x.Then)
			for i := range x.Elifs {
				c.expr(x.Elifs[i].Cond)
				c.block(x.Elifs[i].Body)
			}
			c.block(x.Else)
		})
	case *ast.While:
		c.control(func() {
			c.expr(x.Cond)
			c.loopBody(x.Body)
		})
	case *ast.Loop:
		c.control(func() { c.loopBody(x.Body) })
	case *ast.For:
		c.control(func() {
			// The iterable is evaluated outside the scope of the pattern.
			c.expr(x.Iter)
			c.push()
			c.pattern(x.Pattern, make(map[string]bool))
			c.loops++
			c.stmts(x.Body)
			c.loops--
			c.pop()
		})
	case *ast.Match:
		c.control(func() {
			for _, subject := range x.Subjects {
				c.expr(subject)
			}
			for i := range x.Arms {
				arm := &x.Arms[i]
				c.push()
				c.pattern(arm.Pattern, make(map[string]bool))
				c.expr(arm.Guard)
				c.stmts(arm.Body)
				c.pop()
			}
		})
		c.checkArms(x.Arms, x.Span())
	case *ast.Select:
		c.control(func() {
			// Every header is evaluated before any body runs.
			for i := range x.Cases {
				c.expr(x.Cases[i].Ch)
				c.expr(x.Cases[i].Value)
			}
			for i := range x.Cases {
				sc := &x.Cases[i]
				c.push()
				if sc.Binding != "" {
					c.declareLocal(sc.Binding, KindValue, sc.BindingSpan)
				}
				c.stmts(sc.Body)
				c.pop()
			}
		})
	case *ast.Break:
		c.breakStmt(x)
	case *ast.TypeAlias:
	case *ast.Labeled:
		c.control(func() {
			c.push()
			c.labels = append(c.labels, x.Name)
			c.stmts(x.Body)
			c.labels = c.labels[:len(c.labels)-1]
			c.pop()
		})
	case *ast.Mod:
		c.mod(x)
	case *ast.Use:
		c.use(x)
	case *ast.Fun:
		c.fun(x)
	case *ast.ActorDecl:
		c.actorDecl(x)
	}
}

// control checks a control statement. What it declares belongs to no module:
// only the statements written directly in a module body are its members.
func (c *Checker) control(body func()) {
	module := c.module
	c.module = nil
	body()
	c.module = module
}

// block checks a nested block in its own scope.
func (c *Checker) block(stmts []ast.Stmt) {
	c.push()
	c.stmts(stmts)
	c.pop()
}

// loopBody checks the body of a loop in its own scope.
func (c *Checker) loopBody(stmts []ast.Stmt) {
	c.push()
	c.loops++
	c.stmts(stmts)
	c.loops--
	c.pop()
}

func (c *Checker) declStmt(x *ast.Decl) {
	// The decorators of a declaration run before the name exists.
	for _, d := range x.Decorators {
		c.expr(d)
	}
	c.annotation(x.Type, orSpan(x.TypeSpan, x.Span()))
	c.expr(x.Value)
	c.declare(x.Name, KindValue, orSpan(x.NameSpan, x.Span()))
}

func (c *Checker) destructure(x *ast.Destructure) {
	c.expr(x.Value)
	c.pattern(x.Pattern, make(map[string]bool))
}

func (c *Checker) assign(x *ast.Assign) {
	c.target(x.Target)
	c.expr(x.Value)
}

// target checks an assignment target. Only the base name has to be declared;
// the steps of an index or field chain are ordinary expressions.
func (c *Checker) target(t ast.Target) {
	if nilNode(t) {
		return
	}
	switch x := t.(type) {
	case *ast.TIdent:
		if _, ok := c.Scope.Lookup(x.Name); !ok {
			c.errorf(x.Span(), diag.CodeUndeclaredAssign, "undeclared variable %q; declare with :=", x.Name)
		}
	case *ast.TIndex:
		c.target(x.Recv)
		c.expr(x.Key)
	case *ast.TField:
		c.target(x.Recv)
	}
}

func (c *Checker) breakStmt(x *ast.Break) {
	if x.Value != nil {
		c.expr(x.Value)
	}
	if x.Label == "" {
		if c.loops == 0 {
			c.errorf(x.Span(), diag.CodeBreakOutsideLoop, "break outside loop")
		}
		return
	}
	if !c.hasLabel(x.Label) {
		c.errorf(orSpan(x.LabelSpan, x.Span()), diag.CodeUnknownLabel, "unknown break label %q", x.Label)
	}
}

func (c *Checker) hasLabel(name string) bool {
	for i := len(c.labels) - 1; i >= 0; i-- {
		if c.labels[i] == name {
			return true
		}
	}
	return false
}

// mod checks a module declaration. The module is bound before its body, so
// that the body can name it.
func (c *Checker) mod(x *ast.Mod) {
	if !moduleName.MatchString(x.Name) {
		c.errorf(orSpan(x.NameSpan, x.Span()), diag.CodeNameCase,
			"expected uppercase or private module name, got %q", x.Name)
	}
	sym := c.declare(x.Name, KindModule, orSpan(x.NameSpan, x.Span()))
	if sym.Members == nil {
		sym.Members = make(map[string]*Symbol)
	}
	outer := c.module
	c.module = sym
	c.push()
	for _, st := range x.Body {
		if f, ok := st.(*ast.Fun); ok && !f.IsOp {
			c.Scope.Declare(&Symbol{Name: f.Name, Kind: KindFunc, Span: orSpan(f.NameSpan, f.Span())})
		}
	}
	c.stmts(x.Body)
	c.pop()
	c.module = outer
}

// fun checks a function or operator declaration. The name is bound before the
// decorators and the clauses, so both can refer to the function itself.
func (c *Checker) fun(x *ast.Fun) {
	if !x.IsOp && !lowerFirst(x.Name) {
		c.errorf(orSpan(x.NameSpan, x.Span()), diag.CodeNameCase,
			"expected lowercase function name, got %q", x.Name)
	}
	if !x.IsOp {
		c.declare(x.Name, KindFunc, orSpan(x.NameSpan, x.Span()))
	}
	for _, d := range x.Decorators {
		c.expr(d)
	}
	outer := c.generics
	c.generics = genericsSet(x.Generics)
	for i := range x.Clauses {
		c.clause(&x.Clauses[i])
	}
	c.generics = outer
	c.checkClauses(x)
}

// clause checks one clause: its own scope, the parameters bound first, then
// the guard and the body of a new function.
func (c *Checker) clause(cl *ast.Clause) {
	saved := c.enterFunction()
	c.push()
	c.params(cl.Params)
	c.annotation(cl.Result, orSpan(cl.ResultSpan, cl.Span()))
	c.expr(cl.Guard)
	c.stmts(cl.Body)
	c.pop()
	c.leaveFunction(saved)
}

// use checks an import: the root has to be a module, and every name it takes
// from one has to exist and be public.
func (c *Checker) use(x *ast.Use) {
	sym, ok := c.useRoot(x.Root.Name)
	if !ok {
		c.errorf(x.Root.Span(), diag.CodeUnknownModule, "unknown module %q", x.Root.Name)
		return
	}
	c.usePath(&x.Root, sym, c.unknownMembers(sym))
}

// unknownMembers reports whether nothing is known about the members of sym.
func (c *Checker) unknownMembers(sym *Symbol) bool {
	return c.opaque[sym] || (sym.Kind == KindModule && sym.Members == nil)
}

// useRoot resolves the first segment of a use path: a module of the scope
// chain, one of the runtime, or one the environment resolves.
func (c *Checker) useRoot(name string) (*Symbol, bool) {
	if sym, ok := c.Scope.Lookup(name); ok {
		return sym, sym.Kind == KindModule
	}
	if sym, ok := c.builtinModules[name]; ok {
		return sym, true
	}
	if c.resolve != nil {
		if imp, ok := c.resolve(name); ok {
			return c.importSymbol(name, imp), true
		}
	}
	return nil, false
}

// usePath binds the name of item to sym and follows the rest of the path.
// unknown marks a module whose members are not known.
func (c *Checker) usePath(item *ast.UseItem, sym *Symbol, unknown bool) {
	if !item.All && item.Next == nil && len(item.Group) == 0 {
		c.bindUse(item.Name, sym)
		return
	}
	if !unknown && (sym == nil || sym.Kind != KindModule) {
		c.errorf(item.Span(), diag.CodeUnknownModule, "%q is not a module", item.Name)
		return
	}
	if item.All {
		if unknown {
			c.errorf(item.Span(), diag.CodeUnknownMember,
				"foreign module %q needs explicit import names", item.Name)
			return
		}
		for name, member := range sym.Members {
			if !member.Private {
				c.bindUse(name, member)
			}
		}
		return
	}
	for i := range item.Group {
		c.useMember(item.Name, sym, unknown, &item.Group[i])
	}
	if item.Next != nil {
		c.useMember(item.Name, sym, unknown, item.Next)
	}
}

// useMember takes one name out of a module. An opaque module accepts every
// name: nothing is known about what it holds.
func (c *Checker) useMember(modName string, mod *Symbol, unknown bool, item *ast.UseItem) {
	if unknown {
		c.usePath(item, &Symbol{Name: item.Name, Kind: KindModule}, true)
		return
	}
	member, ok := mod.Members[item.Name]
	if !ok {
		c.errorf(item.Span(), diag.CodeUnknownMember,
			"module %q has no public member %q", modName, item.Name)
		return
	}
	if member.Private {
		c.errorfRelated(item.Span(), member.Span, "declared private here",
			diag.CodePrivateAccess, "module %q member %q is private", modName, item.Name)
		return
	}
	c.usePath(item, member, c.unknownMembers(member))
}

// bindUse binds an imported name in the current scope. An import is local to
// the unit: it is not a member of the module it is written in.
func (c *Checker) bindUse(name string, sym *Symbol) {
	bound := &Symbol{Name: name, Kind: KindValue}
	if sym != nil {
		bound.Kind, bound.Span, bound.Private, bound.Members = sym.Kind, sym.Span, sym.Private, sym.Members
		c.opaque[bound] = c.opaque[sym]
	}
	c.Scope.Declare(bound)
}
