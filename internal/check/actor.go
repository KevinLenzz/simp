package check

import (
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
)

// actorDecl checks an actor declaration. Its parameters and state fields are
// private to the actor: the body is not part of the enclosing module, state
// fields are visible to later initializers and every handler, and each handler
// is a function scope of its own.
func (c *Checker) actorDecl(x *ast.ActorDecl) {
	if !moduleName.MatchString(x.Name) {
		c.errorf(orSpan(x.NameSpan, x.Span()), diag.CodeNameCase,
			"expected uppercase actor name, got %q", x.Name)
	}
	if !strings.HasPrefix(x.Name, "$") {
		// Public actors use the same naming rule as modules.
		if x.Name == "" || x.Name[0] < 'A' || x.Name[0] > 'Z' {
			c.errorf(orSpan(x.NameSpan, x.Span()), diag.CodeNameCase,
				"expected uppercase actor name, got %q", x.Name)
		}
	}
	c.declare(x.Name, KindValue, orSpan(x.NameSpan, x.Span()))
	c.control(func() {
		// Parameters are visible only while state fields are initialized.
		c.push()
		c.params(x.Params)
		c.push()
		seen := map[string]bool{}
		var states []*Symbol
		for i := range x.States {
			st := &x.States[i]
			if seen[st.Name] {
				c.errorf(orSpan(st.NameSpan, st.Span()), diag.CodeSyntax, "duplicate actor state %q", st.Name)
				continue
			}
			seen[st.Name] = true
			if _, exists := c.Scope.Lookup(st.Name); exists {
				c.errorf(orSpan(st.NameSpan, st.Span()), diag.CodeSyntax,
					"actor state %q conflicts with a parameter", st.Name)
			}
			c.annotation(st.Type, orSpan(st.TypeSpan, st.Span()))
			c.expr(st.Value)
			states = append(states, c.declareLocal(st.Name, KindValue, orSpan(st.NameSpan, st.Span())))
		}
		c.pop()
		c.pop()
		// Handlers see state fields but not constructor parameters.
		c.push()
		for _, sym := range states {
			c.Scope.Declare(&Symbol{Name: sym.Name, Kind: KindValue, Span: sym.Span})
		}
		for i := range x.Handlers {
			h := &x.Handlers[i]
			saved := c.enterFunction()
			oldActorHandler := c.actorHandler
			c.actorHandler = true
			c.push()
			c.pattern(h.Pattern, map[string]bool{})
			c.expr(h.Guard)
			c.stmts(h.Body)
			c.pop()
			c.actorHandler = oldActorHandler
			c.leaveFunction(saved)
		}
		c.pop()
	})
}
