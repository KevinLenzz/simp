package compiler

import (
	"strings"
)

// skipEffectRow consumes a Koka-style <Effect, ... | row> annotation. Effect
// rows are light metadata; handlers route effects dynamically at runtime.
func (p *parser) skipEffectRow() {
	p.need("<")
	for {
		s := p.peek()
		if s == "" || s == "\n" || s == "INDENT" || s == "DEDENT" {
			p.fail("unterminated effect annotation")
		}
		if p.eat(">") {
			return
		}
		if s != "," && s != "|" && !exprID(s) && !strings.HasPrefix(s, "'") {
			p.fail("unexpected %q in effect annotation", s)
		}
		p.next()
	}
}

// effectDecl reads effect Name: with operation signatures. The effect name
// becomes a module-like table of operation functions and each operation is
// bound in the current scope.
func (p *parser) effectDecl() {
	name := p.next()
	if !matchID(name) || name[0] < 'A' || name[0] > 'Z' {
		p.fail("expected uppercase effect name, got %q", name)
	}
	target := p.bind(name)
	p.need(":")
	p.need("\n")
	p.need("INDENT")
	var ops []string
	seen := map[string]bool{}
	for !p.eat("DEDENT") {
		if p.peek() == "\n" {
			p.next()
			continue
		}
		op := p.next()
		if !exprID(op) || op == "_" {
			p.fail("expected operation name, got %q", op)
		}
		if seen[op] {
			p.fail("duplicate operation %q in effect %s", op, name)
		}
		seen[op] = true
		p.need("(")
		p.push()
		_, _, defaults := p.params(")")
		if defaults.first < len(defaults.nodes) {
			p.fail("effect operations do not support default arguments")
		}
		p.pop()
		if p.eat(":") {
			p.annotation()
		}
		p.need("\n")
		ops = append(ops, op)
	}
	quoted := make([]string, len(ops))
	for i, op := range ops {
		quoted[i] = q(op)
	}
	p.emit("local %s = R.effect_group(%s,{%s})", target, q(name), strings.Join(quoted, ","))
	if p.modules == nil {
		p.modules = make(map[string]map[string]string)
	}
	if p.modules[target] == nil {
		p.modules[target] = make(map[string]string)
	}
	scope := p.scopes[len(p.scopes)-1]
	for _, op := range ops {
		field := target + "[" + q(op) + "]"
		p.modules[target][op] = field
		scope[op] = field
	}
	p.export(name)
}

// handlerClause streams one handler operation clause into a self-contained
// callable function. Its body stores its final expression in a result local;
// that value is returned to resume the handled operation.
func (p *parser) handlerClause(effect string) (string, string) {
	op := p.next()
	if !exprID(op) || op == "_" {
		p.fail("expected operation name in handler, got %q", op)
	}
	p.need("(")
	var code strings.Builder
	outer := p.out
	p.out = &code
	p.emit("R.fn(%s,function(_args,_k) local A,K=_args,_k", q(effect+"."+op))
	result := p.fresh()
	p.emit("local %s = R.None", result)
	module, labels, loops := p.module, p.labels, p.loops
	outerResult, generator, valueResult, depth := p.result, p.generator, p.valueResult, p.depth
	p.module, p.labels, p.loops = "", make(map[string]string), 0
	p.result, p.generator, p.valueResult = "", false, ""
	p.depth++
	p.push()
	cond, bindings, defaults := p.params(")")
	if defaults.first < len(defaults.nodes) {
		p.fail("handler clauses do not support default arguments")
	}
	p.emit("do local G={}\nif %s then\n%s", cond, bindings)
	guard := p.eat("when")
	if guard {
		p.emit("if %s then", p.expr())
	}
	p.need("=>")
	p.valueResult = result
	if p.peek() == "\n" {
		p.block()
	} else {
		p.emit("%s = %s", result, p.expr())
		p.need("\n")
	}
	p.emit("do return %s end", result)
	if guard {
		p.emit("end")
	}
	p.emit("end")
	p.emit("end")
	p.emit("error(%s) end)", q("no matching handler clause for "+effect+"."+op))
	p.pop()
	p.depth = depth
	p.result, p.generator, p.valueResult = outerResult, generator, valueResult
	p.module, p.labels, p.loops = module, labels, loops
	p.out = outer
	return op, code.String()
}

// handleExpr reads a handle expression after its keyword has been consumed:
// handle Effect: clauses do: body.
func (p *parser) handleExpr() string {
	effect := p.next()
	if !exprID(effect) {
		p.fail("expected effect name after handle, got %q", effect)
	}
	p.need(":")
	p.need("\n")
	p.need("INDENT")
	var parts []string
	for !p.eat("DEDENT") {
		if p.peek() == "\n" {
			p.next()
			continue
		}
		op, code := p.handlerClause(effect)
		parts = append(parts, "["+q(op)+"]="+code)
	}
	if len(parts) == 0 {
		p.fail("effect handler needs at least one operation clause")
	}
	p.need("do")
	p.need(":")
	result := p.fresh()
	outer := p.out
	outerResult := p.valueResult
	depth := p.depth
	var body strings.Builder
	p.out = &body
	p.emit("local %s = R.None", result)
	p.valueResult = result
	p.depth++
	p.push()
	inline := p.peek() != "\n"
	if inline {
		p.emit("%s = %s", result, p.expr())
	} else {
		p.block()
	}
	p.pop()
	p.depth = depth
	p.emit("return %s", result)
	p.valueResult = outerResult
	p.out = outer
	p.blockExprEnd = !inline
	return "R.handle(" + q(effect) + ",{" + strings.Join(parts, ",") + "},function()\n" + body.String() + "end)"
}
