package check

import (
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/typeexpr"
)

// params binds the parameters of a clause or a closure in the current scope.
// A name that appears twice is an equality constraint, not a second binding.
func (c *Checker) params(p ast.Params) {
	seen := make(map[string]bool)
	for i, item := range p.Items {
		if i < len(p.Defaults) && p.Defaults[i] != nil {
			c.expr(p.Defaults[i])
		}
		c.pattern(item, seen)
	}
	if p.Rest != nil {
		c.pattern(p.Rest, seen)
	}
	if p.Kw != nil {
		c.pattern(p.Kw, seen)
	}
}

// pattern checks a pattern and binds its variables in the current scope. A
// name seen before in the same pattern is an equality constraint: it binds
// nothing and is not an error.
func (c *Checker) pattern(p ast.Pattern, seen map[string]bool) {
	if nilNode(p) {
		return
	}
	switch x := p.(type) {
	case *ast.PVar:
		c.annotation(x.Type, orSpan(x.TypeSpan, x.Span()))
		if x.Name == "_" || seen[x.Name] {
			return
		}
		if seen != nil {
			seen[x.Name] = true
		}
		c.declare(x.Name, KindValue, x.Span())
	case *ast.PLit:
		// A pinned or a $ name is an ordinary reference. Pinning a name that
		// this same pattern just introduced would compare against a binding
		// that does not exist before the match; repeated bare names express
		// that equality constraint instead.
		if id, ok := x.Value.(*ast.Ident); ok && !strings.HasPrefix(id.Name, "$") && seen[id.Name] {
			c.errorf(id.Span(), diag.CodeSyntax,
				"cannot pin %q bound earlier in the same pattern; repeat the bare name to require equality", id.Name)
			return
		}
		c.expr(x.Value)
	case *ast.PSeq:
		c.annotation(x.Type, x.Span())
		for _, item := range x.Items {
			c.pattern(item, seen)
		}
		c.pattern(x.Rest, seen)
	case *ast.PPrefix:
		c.annotation(x.Type, x.Span())
		c.expr(x.Prefix)
		c.pattern(x.Rest, seen)
	case *ast.PTag:
		c.annotation(x.Type, x.Span())
		for _, item := range x.Items {
			c.pattern(item, seen)
		}
	case *ast.PMap:
		c.annotation(x.Type, x.Span())
		for _, key := range x.Keys {
			c.expr(key)
		}
		for _, item := range x.Items {
			c.pattern(item, seen)
		}
	}
}

// annotation reports every type variable of an annotation the enclosing
// function does not declare. Outside a function no type variable is declared.
func (c *Checker) annotation(text string, span diag.Span) {
	if text == "" {
		return
	}
	reported := make(map[string]bool)
	report := func(v string) {
		if reported[v] || c.generics[v] {
			return
		}
		reported[v] = true
		c.errorf(span, diag.CodeTypeParameter, "undeclared type parameter %q", v)
	}
	var visit func(typeexpr.Type)
	visit = func(t typeexpr.Type) {
		if strings.HasPrefix(t.Name, "'") {
			report(t.Name)
		}
		for _, k := range t.Keys {
			if strings.HasPrefix(k, "'") {
				report(k)
			}
		}
		for _, a := range t.Args {
			if len(a.Name) > 0 && a.Name[0] >= 'a' && a.Name[0] <= 'z' {
				report("'" + a.Name)
			}
			visit(a)
		}
	}
	visit(typeexpr.Parse(text))
}

// genericsSet turns the type parameters of a function into a set. A parameter
// is written with its quote, which is added when it is missing.
func genericsSet(generics []string) map[string]bool {
	set := make(map[string]bool, len(generics))
	for _, g := range generics {
		if g == "" {
			continue
		}
		if !strings.HasPrefix(g, "'") {
			g = "'" + g
		}
		set[g] = true
	}
	return set
}
