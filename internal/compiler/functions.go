package compiler

import "strings"

func (p *parser) function(decorators []string) {
	outer := p.generics
	outerVars := p.typeVars
	p.generics = nil
	p.typeVars = map[string]bool{}
	defer func() { p.generics = outer; p.typeVars = outerVars }()
	doc, documented := p.docs[p.i]
	kind, name := p.next(), p.next()
	var target string
	if kind == "fun" {
		if name == "" || name[0] < 'a' || name[0] > 'z' {
			p.fail("expected lowercase function name, got %q", name)
		}
		target = p.bind(name)
		// Declare before assignment so recursive references see this local.
		p.emit("local %s", target)
	} else {
		target = "R.ops[" + q(name) + "]"
	}
	p.emit("%s = R.fn(%s,function(...) local A,K=R.args(...)", target, q(name))
	var wrappers []defaultClause
	oldWrappers := p.wrappers
	p.wrappers = &wrappers
	defer func() { p.wrappers = oldWrappers }()
	for {
		for strings.HasPrefix(p.peek(), "'") {
			g := p.next()
			p.generics = append(p.generics, g)
			p.typeVars[strings.TrimPrefix(g, "'")] = true
		}
		p.need("(")
		p.functionClause(false)
		if p.peek() != kind || !p.exprAhead(name) {
			break
		}
		p.next()
		p.next()
	}
	p.emitDefaultWrappers(wrappers, target)
	p.emit("error(%s) end)", q("no matching clause for "+name))
	if documented {
		p.emit("%s[R.atom('doc')] = %s", target, q(doc))
	}
	for i := len(decorators) - 1; i >= 0; i-- {
		p.emit("%s = R.call(%s,%s)", target, decorators[i], target)
	}
	if kind == "fun" {
		p.export(name)
	}
}

func (p *parser) closure() string {
	outer := p.out
	var code strings.Builder
	p.out = &code
	p.emit(`R.fn("<closure>",function(...) local A,K=R.args(...)`)
	p.functionClause(true)
	p.emit(`error("no matching clause for closure") end)`)
	p.out = outer
	return code.String()
}

func (p *parser) functionClause(closure bool) {
	module, labels, loops := p.module, p.labels, p.loops
	result, generator, out := p.result, p.generator, p.out
	valueResult := p.valueResult
	p.valueResult = ""
	p.module, p.labels, p.loops = "", make(map[string]string), 0
	p.result, p.generator = "", false
	p.depth++
	p.push()
	close := ")"
	if closure {
		close = "|"
	}
	cond, bindings, defaults := p.params(close)
	if defaults.first < len(defaults.nodes) {
		if closure {
			p.fail("default parameters are only supported on named functions")
		}
		if p.wrappers != nil {
			*p.wrappers = append(*p.wrappers, defaults)
		}
	}
	p.emit("do local G={}\nif %s then\n%s", cond, bindings)
	if !closure && p.eat(":") {
		effects := false
		if p.peek() == "<" {
			p.skipEffectRow()
			effects = true
		}
		if !effects || (p.peek() != "=" && p.peek() != "when") {
			p.result = p.annotation()
		}
	}
	guard := !closure && p.eat("when")
	if guard {
		p.emit("if %s then", p.expr())
	}

	var body strings.Builder
	p.out = &body
	if closure {
		p.need("{")
		for !p.eat("}") {
			decorators := p.decorators()
			earlyReturn := p.peek() == "return"
			if earlyReturn {
				p.emit("do")
			}
			p.simple(true, decorators)
			if earlyReturn {
				p.emit("end")
			}
			if p.peek() != "}" {
				p.need(";")
				if p.peek() == "}" {
					p.fail("trailing semicolon in closure")
				}
			}
		}
	} else {
		p.need("=")
		p.block()
	}
	p.out = out
	if p.generator {
		p.emit("return R.generator(function(emitValue)\n%s\nend)", body.String())
	} else {
		// Lua requires a return to be the last statement in its block.
		p.emit("do\n%s\nend\nreturn R.None", body.String())
	}
	if guard {
		p.emit("end")
	}
	p.emit("end end")
	p.pop()
	p.depth--
	p.module, p.labels, p.loops = module, labels, loops
	p.result, p.generator = result, generator
	p.valueResult = valueResult
}
