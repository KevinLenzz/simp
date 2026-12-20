package compiler

import "strings"

func (p *parser) control() bool {
	module := p.module
	p.module = ""
	defer func() { p.module = module }()

	switch p.peek() {
	case "select":
		p.next()
		p.selectControl()
	case "if":
		p.next()
		p.emit("if %s then", p.expr())
		p.controlBlock()
		for p.eat("elif") {
			p.emit("elseif %s then", p.expr())
			p.controlBlock()
		}
		if p.eat("else") {
			p.emit("else")
			p.controlBlock()
		}
		p.emit("end")
	case "while", "loop":
		cond := "true"
		if p.next() == "while" {
			cond = p.expr()
		}
		p.emit("while %s do", cond)
		p.loops++
		p.loopTargets = append(p.loopTargets, "")
		p.controlBlock()
		p.loopTargets = p.loopTargets[:len(p.loopTargets)-1]
		p.loops--
		p.emit("end")
	case "for", "efor":
		enumerate := p.peek() == "efor"
		p.next()
		item := p.fresh()
		p.push()
		cond, bindings := p.pattern(item, true)
		p.need("in")
		// The iterable must resolve names outside the pattern's scope.
		scope := p.scopes[len(p.scopes)-1]
		p.pop()
		iter := p.expr()
		if enumerate {
			iter = "R.call(" + p.name("enumerate") + "," + iter + ")"
		}
		p.emit("for %s in R.iter(%s) do", item, iter)
		p.scopes = append(p.scopes, scope)
		p.emit("if %s then", cond)
		p.emit("%s", bindings)
		p.need(":")
		p.loops++
		p.loopTargets = append(p.loopTargets, "")
		p.block()
		p.loopTargets = p.loopTargets[:len(p.loopTargets)-1]
		p.loops--
		p.pop()
		p.emit("end end")
	case "match":
		p.next()
		p.matchControl()
	case "break":
		p.next()
		label := ""
		value := ""
		if p.peek() != "\n" && p.peek() != ";" && p.peek() != "}" {
			if exprID(p.peek()) && p.i+1 < len(p.t) && (p.t[p.i+1] == "\n" || p.t[p.i+1] == ";" || p.t[p.i+1] == "}") {
				if _, ok := p.labels[p.peek()]; ok || p.loops == 0 {
					label = p.next()
				}
			}
			if label == "" {
				value = p.expr()
			}
		}
		if label != "" {
			target, ok := p.labels[label]
			if !ok {
				p.fail("unknown break label %q", label)
			}
			p.emit("goto %s", target)
		} else if value != "" {
			if p.loops == 0 {
				p.fail("break outside loop")
			}
			target := ""
			if len(p.loopTargets) > 0 {
				target = p.loopTargets[len(p.loopTargets)-1]
			}
			if target != "" {
				p.emit("do %s = %s; break end", target, value)
			} else {
				p.emit("do local unused = %s; break end", value)
			}
		} else {
			if p.loops == 0 {
				p.fail("break outside loop")
			}
			p.emit("break")
		}
		p.need("\n")
	default:
		start := p.i
		if p.peek() == "block" && !p.exprAhead(":") {
			start++
		}
		if start+2 >= len(p.t) || !exprID(p.t[start]) || p.t[start+1] != ":" || p.t[start+2] != "\n" {
			return false
		}
		p.i = start
		name := p.next()
		if p.labels == nil {
			p.labels = make(map[string]string)
		}
		old, exists := p.labels[name]
		target := p.fresh()
		p.labels[name] = target
		p.emit("do")
		p.controlBlock()
		p.emit("end ::%s::", target)
		if exists {
			p.labels[name] = old
		} else {
			delete(p.labels, name)
		}
	}
	return true
}

func (p *parser) controlBlock() {
	p.need(":")
	p.push()
	p.block()
	p.pop()
}

func (p *parser) matchControl() {
	values := []string{p.expr()}
	for p.eat(",") {
		values = append(values, p.expr())
	}
	subject := values[0]
	if len(values) > 1 {
		subject = "R.tuple(" + strings.Join(values, ", ") + ")"
	}
	p.need(":")
	p.need("\n")
	p.need("INDENT")
	value, done := p.fresh(), p.fresh()
	p.emit("do local %s = %s", value, subject)
	for !p.eat("DEDENT") {
		p.push()
		cond, bindings := p.pattern(value, true)
		p.emit("if %s then", cond)
		p.emit("%s", bindings)
		guard := p.eat("when")
		if guard {
			p.emit("if %s then", p.expr())
		}
		p.need("=>")
		// Keep a possible return last in its Lua block.
		p.emit("do")
		switch {
		case p.peek() == "\n":
			p.block()
		case p.peek() == "_" && p.exprAhead("\n"):
			p.next()
			p.need("\n")
		default:
			p.statement()
		}
		p.emit("end goto %s", done)
		if guard {
			p.emit("end")
		}
		p.emit("end")
		p.pop()
	}
	p.emit("::%s:: end", done)
}
