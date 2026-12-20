package check

import (
	"simp/internal/ast"
	"simp/internal/diag"
)

// effectDecl checks an effect declaration. The effect name is a module-like
// symbol whose members are its operations, and each operation is also bound as
// a callable name in the current scope.
func (c *Checker) effectDecl(x *ast.EffectDecl) {
	if !moduleName.MatchString(x.Name) {
		c.errorf(orSpan(x.NameSpan, x.Span()), diag.CodeNameCase,
			"expected uppercase effect name, got %q", x.Name)
	}
	sym := c.declare(x.Name, KindModule, orSpan(x.NameSpan, x.Span()))
	if sym.Members == nil {
		sym.Members = make(map[string]*Symbol)
	}
	for i := range x.Ops {
		op := &x.Ops[i]
		opSym := &Symbol{Name: op.Name, Kind: KindFunc, Span: orSpan(op.NameSpan, op.Span())}
		if _, exists := sym.Members[op.Name]; exists {
			c.errorf(orSpan(op.NameSpan, op.Span()), diag.CodeDuplicateDefinition,
				"duplicate operation %q in effect %s", op.Name, x.Name)
		}
		sym.Members[op.Name] = opSym
		c.declareLocal(op.Name, KindFunc, orSpan(op.NameSpan, op.Span()))
		c.control(func() {
			c.push()
			c.params(op.Params)
			c.annotation(op.Result, orSpan(op.ResultSpan, op.Span()))
			c.pop()
		})
	}
}

// handleExpr checks an effect handler expression. Each clause is a function
// scope whose body may return the resume value or abort the handler.
func (c *Checker) handleExpr(x *ast.HandleExpr) {
	if x.Effect != "Fail" {
		sym, ok := c.lookup(x.Effect)
		if !ok || sym.Kind != KindModule {
			c.errorf(x.EffectSpan, diag.CodeUndefined, "unknown effect %q", x.Effect)
		} else if !c.opaque[sym] && sym.Members != nil {
			for i := range x.Clauses {
				cl := &x.Clauses[i]
				if _, exists := sym.Members[cl.Op]; !exists {
					c.errorf(orSpan(cl.OpSpan, cl.Span()), diag.CodeUnknownMember,
						"effect %q has no operation %q", x.Effect, cl.Op)
				}
			}
		}
	} else {
		for i := range x.Clauses {
			if x.Clauses[i].Op != "fail" {
				c.errorf(orSpan(x.Clauses[i].OpSpan, x.Clauses[i].Span()), diag.CodeUnknownMember,
					"effect %q has no operation %q", x.Effect, x.Clauses[i].Op)
			}
		}
	}
	for i := range x.Clauses {
		cl := &x.Clauses[i]
		saved := c.enterFunction()
		oldHandler := c.actorHandler
		c.actorHandler = true
		c.push()
		seen := make(map[string]bool)
		for _, p := range cl.Params {
			c.pattern(p, seen)
		}
		c.expr(cl.Guard)
		c.stmts(cl.Body)
		c.pop()
		c.actorHandler = oldHandler
		c.leaveFunction(saved)
	}
	saved := c.enterFunction()
	c.control(func() {
		c.block(x.Body)
	})
	c.leaveFunction(saved)
}
