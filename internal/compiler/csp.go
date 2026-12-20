package compiler

import "strings"

// A closed channel returns Lua nil, but false is a valid message.
func received(value string) string {
	return "(function(v) if v==nil then return R.None end return v end)(" + value + ")"
}

// Look ahead without compiling the target: parsing '?' can emit statements.
func (p *parser) sendStmt() bool {
	depth := 0
	for i, token := range p.t[p.i:] {
		switch token {
		case "(", "[", "{":
			depth++
		case ")", "]", "}":
			depth--
			if depth < 0 {
				return false
			}
		case "\n", ";":
			return false
		case "=", ":=":
			if depth == 0 {
				return false
			}
		case "<-":
			if depth != 0 {
				continue
			}
			if i == 0 {
				return false
			}
			prev := p.t[p.i+i-1]
			if exprPrec(prev) != 0 || prev == "not" || prev == "!" {
				continue
			}
			ch := p.expr()
			p.need("<-")
			p.emit("R.send(%s,%s)", ch, p.expr())
			return true
		}
	}
	return false
}

func (p *parser) goStmt() {
	p.need("go")
	call := p.expr()
	// Pass the dispatch function to spawn, evaluating operands in the caller.
	for _, dispatch := range []string{"R.call", "R.dot"} {
		if args, ok := strings.CutPrefix(call, dispatch+"("); ok {
			p.emit("R.spawn(%s,%s)", dispatch, strings.TrimSuffix(args, ")"))
			return
		}
	}
	p.fail("go requires a call")
}

func (p *parser) selectControl() {
	p.need(":")
	p.need("\n")
	p.need("INDENT")
	cases, choice, value := p.fresh(), p.fresh(), p.fresh()
	p.emit("do local %s = {}", cases)
	// Evaluate all headers in source order before dispatching any body.
	var bodies strings.Builder
	headers := p.out
	count, hasDefault := 0, false
	for !p.eat("DEDENT") {
		index, binding := 0, ""
		if p.eat("default") {
			if hasDefault {
				p.fail("duplicate select default")
			}
			hasDefault = true
		} else {
			p.need("case")
			count++
			index = count
			if exprID(p.peek()) && p.exprAhead(":=") {
				binding = p.next()
				p.need(":=")
			}
			if binding != "" || p.peek() == "<-" {
				p.need("<-")
				p.emit("%s[%d] = {'recv',%s}", cases, index, p.expr())
			} else {
				ch := p.expr()
				p.need("<-")
				p.emit("%s[%d] = {'send',%s,%s}", cases, index, ch, p.expr())
			}
		}
		p.need(":")
		p.out = &bodies
		p.emit("if %s == %d then", choice, index)
		p.push()
		if binding != "" {
			p.emit("local %s = %s", p.bind(binding), received(value))
		}
		p.block()
		p.pop()
		p.emit("end")
		p.out = headers
	}
	p.emit("local %s,%s = R.select(%s,%t)", choice, value, cases, hasDefault)
	p.emit("%send", bodies.String())
}

// LuaJIT cannot yield across table.sort's C callback boundary.
func (p *parser) checkSortCallback(tokens []string) {
	for i, token := range tokens {
		switch token {
		case "<-":
			p.fail("blocking channel operation in sort callback")
		case "send", "recv", "receive", "join":
			if i+1 < len(tokens) && tokens[i+1] == "(" && p.name(token) == "R["+q(token)+"]" {
				p.fail("blocking %s in sort callback", token)
			}
		}
	}
}
