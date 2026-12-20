package check

import (
	"simp/internal/ast"
	"simp/internal/diag"
)

// expr checks an expression and returns the symbol it denotes, which is nil
// for anything that is not a name or a member of a module.
func (c *Checker) expr(e ast.Expr) *Symbol {
	if nilNode(e) {
		return nil
	}
	switch x := e.(type) {
	case *ast.ErrorExpr:
		// The parser already reported it.
	case *ast.Ident:
		return c.ident(x)
	case *ast.Str:
		for i := range x.Parts {
			c.expr(x.Parts[i].Expr)
		}
	case *ast.List:
		for _, item := range x.Items {
			c.expr(item)
		}
	case *ast.Tuple:
		for _, item := range x.Items {
			c.expr(item)
		}
	case *ast.MapLit:
		for i := range x.Entries {
			c.expr(x.Entries[i].Key)
			c.expr(x.Entries[i].Value)
		}
	case *ast.Unary:
		c.expr(x.X)
	case *ast.Binary:
		c.expr(x.L)
		c.expr(x.R)
	case *ast.Call:
		c.call(x)
	case *ast.DotCall:
		c.dotCall(x)
	case *ast.Field:
		return c.member(c.expr(x.Recv), x.Recv, x.Name, x.Span())
	case *ast.Index:
		c.expr(x.Recv)
		c.expr(x.Key)
	case *ast.TagExpr:
		c.args(x.Args)
	case *ast.SpawnExpr:
		c.expr(x.Target)
	case *ast.HandleExpr:
		c.handleExpr(x)
	case *ast.Propagate:
		c.outsideFunction("?", x.Span())
		c.expr(x.X)
	case *ast.IfExpr:
		c.control(func() {
			c.expr(x.Cond)
			c.block(x.Then)
			for i := range x.Elifs {
				c.expr(x.Elifs[i].Cond)
				c.block(x.Elifs[i].Body)
			}
			c.block(x.Else)
		})
	case *ast.MatchExpr:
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
	case *ast.LoopExpr:
		c.control(func() {
			switch x.Kind {
			case "while":
				c.expr(x.Cond)
				c.loopBody(x.Body)
			case "loop":
				c.loopBody(x.Body)
			case "for", "efor":
				c.expr(x.Iter)
				c.push()
				c.pattern(x.Pattern, make(map[string]bool))
				c.loops++
				c.stmts(x.Body)
				c.loops--
				c.pop()
			}
		})
	case *ast.Closure:
		c.closure(x)
	}
	return nil
}

func (c *Checker) ident(x *ast.Ident) *Symbol {
	sym, ok := c.lookup(x.Name)
	if !ok {
		c.errorf(x.Span(), diag.CodeUndefined, "undefined variable %q", x.Name)
		return nil
	}
	return sym
}

func (c *Checker) args(args []ast.Arg) {
	for i := range args {
		c.expr(args[i].Value)
	}
}

// call checks a call and the two rules that depend on the function it calls:
// the sort callback restriction and the literal name C needs. The value of a
// call denotes nothing the checker can resolve.
func (c *Checker) call(x *ast.Call) {
	c.expr(x.Fn)
	c.args(x.Args)
	if id, ok := x.Fn.(*ast.Ident); ok && !c.shadowed(id.Name) {
		switch id.Name {
		case "sort", "sorted":
			if c.builtins[id.Name] {
				c.sortCallback(x.Args)
			}
		case "C":
			c.cCall(x)
		}
	}
}

func (c *Checker) dotCall(x *ast.DotCall) {
	recv := c.expr(x.Recv)
	c.member(recv, x.Recv, x.Name, x.Span())
	c.args(x.Args)
}

// member checks a member access on a module and returns the member. A
// receiver that is not a module, and a module whose members are not known,
// are left alone.
func (c *Checker) member(recv *Symbol, recvExpr ast.Expr, name string, span diag.Span) *Symbol {
	if recv == nil || recv.Kind != KindModule || c.opaque[recv] || recv.Members == nil {
		return nil
	}
	mod := pathName(recvExpr, recv.Name)
	sym, ok := recv.Members[name]
	if !ok {
		c.errorf(span, diag.CodeUnknownMember, "module %q has no public member %q", mod, name)
		return nil
	}
	if sym.Private {
		c.errorfRelated(span, sym.Span, "declared private here",
			diag.CodePrivateAccess, "module %q member %q is private", mod, name)
		return nil
	}
	return sym
}

// sortCallback reports a blocking actor operation inside a closure passed to
// sort or sorted: LuaJIT cannot yield across the callback boundary of table.sort.
func (c *Checker) sortCallback(args []ast.Arg) {
	for i := range args {
		closure, ok := args[i].Value.(*ast.Closure)
		if !ok || nilNode(closure) {
			continue
		}
		if span, found := firstBlocking(closure); found {
			c.errorf(span, diag.CodeBlockingCallback, "blocking operation in sort callback")
		}
	}
}

// cCall checks that the first argument of a C call names the function: it has
// to be a string without interpolation, because the compiler reads the
// signature of that name.
func (c *Checker) cCall(x *ast.Call) {
	if len(x.Args) == 0 {
		c.errorf(x.Span(), diag.CodeSyntax, "C expects a literal function name")
		return
	}
	first := x.Args[0]
	if literalString(first.Value) {
		return
	}
	c.errorf(orSpan(first.Span(), x.Span()), diag.CodeSyntax, "C expects a literal function name")
}

// literalString reports whether e is a string literal without interpolation.
func literalString(e ast.Expr) bool {
	s, ok := e.(*ast.Str)
	if !ok || nilNode(s) {
		return false
	}
	for _, part := range s.Parts {
		if !nilNode(part.Expr) {
			return false
		}
	}
	return true
}

// closure checks a closure: its own scope, its parameters bound first, and a
// body that starts a new function, so loops and labels do not reach into it.
func (c *Checker) closure(x *ast.Closure) {
	saved := c.enterFunction()
	c.push()
	c.params(x.Params)
	c.stmts(x.Body)
	c.pop()
	c.leaveFunction(saved)
}

// funcState is what a function body has to restore when it ends.
type funcState struct {
	module *Symbol
	loops  int
	labels []string
	depth  int
}

// enterFunction starts a function body: declarations inside it belong to no
// module, and loops, labels and the function depth are its own.
func (c *Checker) enterFunction() funcState {
	saved := funcState{module: c.module, loops: c.loops, labels: c.labels, depth: c.funcDepth}
	c.module = nil
	c.loops = 0
	c.labels = nil
	c.funcDepth++
	return saved
}

func (c *Checker) leaveFunction(saved funcState) {
	c.module = saved.module
	c.loops = saved.loops
	c.labels = saved.labels
	c.funcDepth = saved.depth
}

// pathName spells the module a member access starts from, so that a
// diagnostic can name it.
func pathName(e ast.Expr, fallback string) string {
	switch x := e.(type) {
	case *ast.Ident:
		return x.Name
	case *ast.Field:
		if base := pathName(x.Recv, ""); base != "" {
			return base + "." + x.Name
		}
		return x.Name
	}
	return fallback
}
