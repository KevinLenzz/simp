package parse

import (
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
)

// parseEffectRow reads a Koka-style <Effect, Effect | row> annotation. The
// annotation is light metadata: effects are routed dynamically by handlers, so
// the row is stored rather than statically enforced.
func (p *parser) parseEffectRow() (string, diag.Span) {
	open := p.need("<")
	var parts []string
	for {
		s := p.peek()
		if s == "" {
			p.failf(open.Span, "unterminated effect annotation")
		}
		if s == ">" {
			close := p.next()
			return strings.Join(parts, ""), diag.Between(open.Span, close.Span)
		}
		if s == "\n" || s == "INDENT" || s == "DEDENT" {
			p.failf(open.Span, "unterminated effect annotation")
		}
		if s != "," && s != "|" && !exprID(s) && !strings.HasPrefix(s, "'") {
			p.failf(p.cur(), "unexpected %q in effect annotation", s)
		}
		parts = append(parts, p.next().Text)
	}
}

// effectDecl reads effect Name: with operation signatures. The operation lines
// have the form op(params) [: ReturnType].
func (p *parser) effectDecl(start int) ast.Stmt {
	name := p.next()
	if !matchID(name.Text) || name.Text[0] < 'A' || name.Text[0] > 'Z' {
		p.failf(name.Span, "expected uppercase effect name, got %q", name.Text)
	}
	p.need(":")
	p.need("\n")
	p.need("INDENT")
	var ops []ast.EffectOp
	seen := map[string]bool{}
	for !p.eat("DEDENT") {
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		if p.peek() == "\n" {
			p.next()
			continue
		}
		opStart := p.i
		opTok := p.next()
		if !matchID(opTok.Text) || opTok.Text == "_" {
			p.failf(opTok.Span, "expected operation name, got %q", opTok.Text)
		}
		if seen[opTok.Text] {
			p.failf(opTok.Span, "duplicate operation %q in effect %s", opTok.Text, name.Text)
		}
		seen[opTok.Text] = true
		open := p.need("(")
		params := p.params(open.Span, ")")
		for _, d := range params.Defaults {
			if d != nil {
				p.failf(d.Span(), "effect operations do not support default arguments")
			}
		}
		if params.Rest != nil || params.Kw != nil {
			p.failf(opTok.Span, "effect operations do not support *args or **kwargs")
		}
		var result string
		var resultSpan diag.Span
		if p.eat(":") {
			result, resultSpan = p.annotation()
		}
		span := p.spanFrom(opStart)
		p.need("\n")
		ops = append(ops, ast.EffectOp{
			Base:       ast.Base{S: span},
			Name:       opTok.Text,
			NameSpan:   opTok.Span,
			Params:     params,
			Result:     result,
			ResultSpan: resultSpan,
		})
	}
	return &ast.EffectDecl{
		StmtBase: ast.StmtAt(p.spanFrom(start)),
		Name:     name.Text,
		NameSpan: name.Span,
		Ops:      ops,
	}
}

// handleExpr reads:
//
//	handle Effect:
//	    op(params) => expr
//	    op(params) =>
//	        statements
//	do:
//	    body
//
// A clause body's last expression is returned as the value that resumes the
// operation; abort(value) escapes the handler instead.
func (p *parser) handleExpr(start diag.Span) ast.Expr {
	tok := p.next()
	if !exprID(tok.Text) {
		p.failf(tok.Span, "expected effect name after handle, got %q", tok.Text)
	}
	effect, effectSpan := tok.Text, tok.Span
	p.need(":")
	p.need("\n")
	p.need("INDENT")
	var clauses []ast.HandlerClause
	for !p.eat("DEDENT") {
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF in effect handler")
		}
		if p.peek() == "\n" {
			p.next()
			continue
		}
		clauseStart := p.i
		opTok := p.next()
		if !matchID(opTok.Text) || opTok.Text == "_" {
			p.failf(opTok.Span, "expected operation name in handler, got %q", opTok.Text)
		}
		p.need("(")
		var params []ast.Pattern
		for !p.eat(")") {
			if p.peek() == "" {
				p.failf(p.eofSpan(), "unexpected EOF in handler parameters")
			}
			params = append(params, p.matchNode())
			if !p.eat(",") {
				p.need(")")
				break
			}
		}
		var guard ast.Expr
		if p.eat("when") {
			guard = p.expr()
		}
		p.need("=>")
		var body []ast.Stmt
		if p.peek() == "\n" {
			body = p.block()
		} else {
			stmtStart := p.i
			value := p.expr()
			body = []ast.Stmt{&ast.ExprStmt{
				StmtBase: ast.StmtAt(p.spanFrom(stmtStart)),
				X:        value,
			}}
			p.need("\n")
		}
		clauses = append(clauses, ast.HandlerClause{
			Base:   ast.Base{S: p.spanFrom(clauseStart)},
			Op:     opTok.Text,
			OpSpan: opTok.Span,
			Params: params,
			Guard:  guard,
			Body:   body,
		})
	}
	if len(clauses) == 0 {
		p.failf(p.cur(), "effect handler needs at least one operation clause")
	}
	p.need("do")
	p.need(":")
	var body []ast.Stmt
	inline := p.peek() != "\n"
	if inline {
		stmtStart := p.i
		value := p.expr()
		body = []ast.Stmt{&ast.ExprStmt{
			StmtBase: ast.StmtAt(p.spanFrom(stmtStart)),
			X:        value,
		}}
		p.trailingBlockExpr = false
	} else {
		body = p.block()
		p.trailingBlockExpr = true
	}
	return &ast.HandleExpr{
		ExprBase:   ast.ExprAt(diag.Between(start, p.prev())),
		Effect:     effect,
		EffectSpan: effectSpan,
		Clauses:    clauses,
		Body:       body,
	}
}
