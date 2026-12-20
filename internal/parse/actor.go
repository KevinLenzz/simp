package parse

import (
	"simp/internal/ast"
	"simp/internal/diag"
)

// actorDecl reads an actor declaration:
//
//	actor Name(params):
//	    state field [: Type] = value
//	    on pattern [when guard]:
//	        body
//
// The actor keyword has already been consumed. The state fields are declared
// in source order and are visible to later initializers and to every handler.
func (p *parser) actorDecl(start int) ast.Stmt {
	name := p.next()
	if !matchID(name.Text) || name.Text[0] < 'A' || name.Text[0] > 'Z' {
		p.failf(name.Span, "expected uppercase actor name, got %q", name.Text)
	}
	var params ast.Params
	if p.peek() == "(" {
		open := p.next()
		params = p.params(open.Span, ")")
		for _, d := range params.Defaults {
			if d != nil {
				p.failf(d.Span(), "actor parameters do not support default values")
			}
		}
		if params.Rest != nil || params.Kw != nil {
			p.failf(name.Span, "actor parameters do not support *args or **kwargs")
		}
	}
	p.need(":")
	p.need("\n")
	p.need("INDENT")
	var states []ast.ActorState
	var handlers []ast.ActorHandler
	seen := map[string]bool{}
	seenHandler := false
	for !p.eat("DEDENT") {
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		switch p.peek() {
		case "state":
			if seenHandler {
				p.failf(p.cur(), "actor state fields must be declared before on handlers")
			}
			p.next()
			field := p.next()
			if !exprID(field.Text) || field.Text == "_" {
				p.failf(field.Span, "expected state name, got %q", field.Text)
			}
			if seen[field.Text] {
				p.failf(field.Span, "duplicate actor state %q", field.Text)
			}
			seen[field.Text] = true
			var typ string
			var typSpan diag.Span
			if p.eat(":") {
				typ, typSpan = p.annotation()
			}
			if !p.eat("=") && !p.eat(":=") {
				p.need("=")
			}
			value := p.expr()
			span := p.spanFrom(start)
			p.need("\n")
			states = append(states, ast.ActorState{
				Base:     ast.Base{S: span},
				Name:     field.Text,
				NameSpan: field.Span,
				Type:     typ,
				TypeSpan: typSpan,
				Value:    value,
			})
		case "on":
			seenHandler = true
			hStart := p.i
			p.next()
			pat := p.pattern(true)
			var guard ast.Expr
			if p.eat("when") {
				guard = p.expr()
			}
			p.need(":")
			body := p.block()
			handlers = append(handlers, ast.ActorHandler{
				Base:    ast.Base{S: p.spanFrom(hStart)},
				Pattern: pat,
				Guard:   guard,
				Body:    body,
			})
		default:
			p.failf(p.cur(), "expected state or on in actor body, got %q", p.peek())
		}
	}
	return &ast.ActorDecl{
		StmtBase: ast.StmtAt(p.spanFrom(start)),
		Name:     name.Text,
		NameSpan: name.Span,
		Params:   params,
		States:   states,
		Handlers: handlers,
	}
}
