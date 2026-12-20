package compiler

import (
	"strconv"
	"strings"

	"simp/internal/syntax"
)

func exprID(s string) bool {
	return s != "" && s != "INDENT" && s != "DEDENT" && (s[0] == '$' || s[0] == '_' || 'a' <= s[0] && s[0] <= 'z' || 'A' <= s[0] && s[0] <= 'Z')
}

func (p *parser) exprAhead(s string) bool {
	return p.i+1 < len(p.t) && p.t[p.i+1] == s
}

func (p *parser) expr() string { return p.pratt(1) }

// cExpr is the built-in C module unless a local name shadows it.
const cExpr = `R["C"]`

func (p *parser) noteC(name string) {
	if !cIdentifier.MatchString(name) {
		p.fail("invalid C function name %q", name)
	}
	for _, n := range p.cnames {
		if n == name {
			return
		}
	}
	p.cnames = append(p.cnames, name)
}

func cLiteralName(token string) (string, bool) {
	if len(token) < 2 {
		return "", false
	}
	switch token[0] {
	case '"':
		if strings.HasPrefix(token, `"""`) {
			return "", false
		}
		s := token[1 : len(token)-1]
		if strings.ContainsAny(s, "{$#\\") {
			return "", false
		}
		return s, true
	case '`':
		return token[1 : len(token)-1], true
	}
	return "", false
}

func exprPrec(op string) int {
	switch op {
	case "or":
		return 1
	case "and", "&&":
		return 2
	case "==", "!=", "<", "<=", ">", ">=", "in", "is", "not in":
		return 4
	case "|":
		return 5
	case "^":
		return 6
	case "&":
		return 7
	case "<<", ">>":
		return 8
	case "+", "-", "..":
		return 9
	case "*", "/", "//", "%":
		return 10
	case "**":
		return 12
	}
	return 0
}

func (p *parser) pratt(min int) string {
	left := p.exprPrefix()
	for {
		op := p.peek()
		switch op {
		case "(":
			if left == cExpr {
				// The current token is the opening parenthesis.
				name, ok := "", false
				if p.i+1 < len(p.t) {
					name, ok = cLiteralName(p.t[p.i+1])
				}
				if !ok {
					p.fail("C expects a literal function name")
				}
				p.noteC(name)
			}
			left = exprCall("R.call("+left, p.callArgs(left))
			continue
		case "[":
			p.next()
			left = "R.get(" + left + "," + p.expr() + ")"
			p.need("]")
			continue
		case ".":
			p.next()
			if !exprID(p.peek()) {
				p.fail("expected field name, got %q", p.peek())
			}
			id := p.next()
			if p.peek() == "(" {
				fallback := p.name(id)
				if left == cExpr {
					p.noteC(id)
				}
				left = exprCall("R.dot("+left+","+q(id)+","+fallback, p.callArgs(fallback))
			} else {
				left = "R.field(" + left + "," + q(id) + ")"
			}
			continue
		case "?":
			p.next()
			left = p.propagate(left)
			continue
		case "not":
			if p.exprAhead("in") {
				op = "not in"
			}
		}
		prec := exprPrec(op)
		if prec < min {
			return left
		}
		p.next()
		negate := op == "not in" || op == "is" && p.eat("not")
		if op == "not in" {
			p.need("in")
			op = "in"
		}
		if op == "&&" {
			op = "and"
		}
		// Power associates right and binds more tightly than unary minus.
		if op != "**" {
			prec++
		}
		right := p.pratt(prec)
		if op == "and" || op == "or" {
			left = "(" + left + " " + op + " " + right + ")"
		} else {
			left = "R.bin(" + q(op) + "," + left + "," + right + ")"
		}
		if negate {
			left = "(not " + left + ")"
		}
	}
}

func (p *parser) exprPrefix() string {
	if p.peek() == "" {
		p.fail("expected expression at EOF")
		return ""
	}
	s := p.next()
	if s == "spawn" && exprID(p.peek()) {
		return p.spawnExpr()
	}
	if s == "handle" && p.peek() != "(" {
		return p.handleExpr()
	}
	if strings.HasPrefix(s, "@") && len(s) > 1 {
		if p.peek() == "(" {
			args := p.callArgs("")
			return exprCall("R.tag("+q(s[1:]), args)
		}
		return "R.atom(" + q(s[1:]) + ")"
	}
	switch s {
	case "if":
		return p.ifExpr()
	case "match":
		return p.matchExpr()
	case "loop", "while", "for", "efor":
		return p.loopExpr(s)
	case "nil":
		p.fail("use None instead of nil")
	case "true", "false":
		return s
	case "True", "False":
		return strings.ToLower(s)
	case "-":
		return "R.neg(" + p.pratt(11) + ")"
	case "+":
		return p.pratt(11)
	case "not":
		return "(not " + p.pratt(3) + ")"
	case "!":
		return "(not " + p.pratt(11) + ")"
	case "|":
		return p.closure()
	case "{":
		return p.exprMap("")
	case "[":
		return "R.list(" + p.exprItems("]", p.expr) + ")"
	case "(":
		if p.eat(")") {
			return "R.tuple()"
		}
		first := p.expr()
		if p.eat(")") {
			return first
		}
		p.need(",")
		return exprCall("R.tuple("+first, p.exprItems(")", p.expr))
	}
	switch {
	case s[0] >= '0' && s[0] <= '9':
		return "R.num(" + q(s) + ")"
	case s[0] == '`':
		return q(s[1 : len(s)-1])
	case s[0] == '"':
		return p.exprString(s)
	case exprID(s):
		if p.peek() == "%" && p.exprAhead("{") {
			p.next()
			p.next()
			return p.exprMap(s)
		}
		return p.name(s)
	}
	p.fail("expected expression, got %q", s)
	return ""
}

// ifExpr compiles a value-producing if expression to an immediately called
// Lua function. Every expression statement in a branch updates the result.
func (p *parser) ifExpr() string {
	result := p.fresh()
	outer := p.out
	outerResult := p.valueResult
	var body strings.Builder
	p.out = &body
	p.valueResult = result
	p.emit("local %s = R.None", result)
	cond := p.expr()
	p.emit("if %s then", cond)
	p.valueBranch()
	for p.eat("elif") {
		c := p.expr()
		p.emit("elseif %s then", c)
		p.valueBranch()
	}
	if p.eat("else") {
		p.emit("else")
		p.valueBranch()
	}
	p.emit("end")
	p.out = outer
	p.valueResult = outerResult
	return "(function()\n" + body.String() + "return " + result + " end)()"
}

func (p *parser) valueBranch() {
	p.need(":")
	p.push()
	if p.peek() == "\n" {
		p.block()
		p.blockExprEnd = true
	} else {
		v := p.expr()
		p.emit("%s = %s", p.valueResult, v)
		p.blockExprEnd = false
	}
	p.pop()
}

// loopExpr compiles a value-producing loop to an immediately called Lua
// function. A break with a value stores that value in the result local.
func (p *parser) loopExpr(kind string) string {
	result := p.fresh()
	outer := p.out
	outerResult := p.valueResult
	outerTargets := p.loopTargets
	var body strings.Builder
	p.out = &body
	p.valueResult = ""
	p.emit("local %s = R.None", result)
	p.loopTargets = append(p.loopTargets, result)
	p.loops++
	switch kind {
	case "while":
		cond := p.expr()
		p.emit("while %s do", cond)
		p.controlBlock()
		p.emit("end")
	case "loop":
		p.emit("while true do")
		p.controlBlock()
		p.emit("end")
	case "for", "efor":
		item := p.fresh()
		p.push()
		cond, bindings := p.pattern(item, true)
		p.need("in")
		scope := p.scopes[len(p.scopes)-1]
		p.pop()
		iter := p.expr()
		if kind == "efor" {
			iter = "R.call(" + p.name("enumerate") + "," + iter + ")"
		}
		p.emit("for %s in R.iter(%s) do", item, iter)
		p.scopes = append(p.scopes, scope)
		p.emit("if %s then", cond)
		p.emit("%s", bindings)
		p.need(":")
		p.block()
		p.pop()
		p.emit("end end")
	}
	p.loops--
	p.loopTargets = outerTargets
	p.emit("return %s", result)
	p.out = outer
	p.valueResult = outerResult
	p.blockExprEnd = true
	return "(function()\n" + body.String() + "end)()"
}

// matchExpr compiles a value-producing match to an immediately called Lua
// function. The first arm that matches returns its result local.
func (p *parser) matchExpr() string {
	result := p.fresh()
	outer := p.out
	outerResult := p.valueResult
	var body strings.Builder
	p.out = &body
	p.valueResult = result
	p.emit("local %s = R.None", result)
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
	value := p.fresh()
	p.emit("local %s = %s", value, subject)
	for !p.eat("DEDENT") {
		p.push()
		cond, bindings := p.pattern(value, true)
		p.emit("if %s then", cond)
		p.emit("%s", bindings)
		guard := p.eat("when")
		if guard {
			c := p.expr()
			p.emit("if %s then", c)
		}
		p.need("=>")
		p.emit("do")
		switch {
		case p.peek() == "\n":
			p.block()
		case p.peek() == "_" && p.exprAhead("\n"):
			p.next()
			p.need("\n")
		default:
			v := p.expr()
			p.emit("%s = %s", result, v)
			p.need("\n")
		}
		p.emit("end")
		p.emit("return %s", result)
		if guard {
			p.emit("end")
		}
		p.emit("end")
		p.pop()
	}
	p.emit("return %s", result)
	p.out = outer
	p.valueResult = outerResult
	p.blockExprEnd = true
	return "(function()\n" + body.String() + "end)()"
}

func exprCall(prefix, args string) string {
	if args != "" {
		prefix += "," + args
	}
	return prefix + ")"
}

func (p *parser) exprItems(end string, item func() string) string {
	var items []string
	for !p.eat(end) {
		items = append(items, item())
		if !p.eat(",") {
			p.need(end)
			break
		}
	}
	return strings.Join(items, ",")
}

func (p *parser) args() string { return p.callArgs("") }

func (p *parser) callArgs(callee string) string {
	p.need("(")
	return p.exprItems(")", func() string {
		if p.peek() == "|" && (callee == `P["sort"]` || callee == `P["sorted"]`) {
			start := p.i
			arg := p.expr()
			p.checkSortCallback(p.t[start:p.i])
			return arg
		}
		switch {
		case p.eat("*"):
			return "R.spread(" + p.expr() + ")"
		case p.eat("**"):
			return "R.kw(" + p.expr() + ")"
		case exprID(p.peek()) && p.exprAhead("="):
			id := p.next()
			p.need("=")
			return "R.named(" + q(id) + "," + p.expr() + ")"
		}
		return p.expr()
	})
}

func (p *parser) exprMap(name string) string {
	flat := p.exprItems("}", func() string {
		var key string
		s := p.peek()
		switch {
		case p.eat("["):
			key = p.expr()
			p.need("]")
		case strings.HasPrefix(s, "@"):
			p.next()
			key = "R.atom(" + q(s[1:]) + ")"
			if p.peek() != ":" {
				return key + "," + p.name(s[1:])
			}
		case exprID(s):
			key = "R.atom(" + q(p.next()) + ")"
		default:
			key = p.expr()
		}
		p.need(":")
		return key + "," + p.expr()
	})
	return "R.map(" + q(name) + ",{" + flat + "})"
}

func (p *parser) exprString(token string) string {
	width := 1
	if strings.HasPrefix(token, `"""`) {
		width = 3
	}
	s := token[width : len(token)-width]
	lines := strings.Split(strings.ReplaceAll(s, "\r\n", "\n"), "\n")
	for i, line := range lines {
		if rest, ok := strings.CutPrefix(strings.TrimLeft(line, " \t"), "|"); ok && len(lines) > 1 {
			lines[i] = rest
		}
	}
	s = strings.Join(lines, "\n")
	var parts []string
	var text strings.Builder
	flush := func() {
		if text.Len() > 0 {
			parts = append(parts, q(text.String()))
			text.Reset()
		}
	}
	for len(s) > 0 {
		if strings.HasPrefix(s, "${") || strings.HasPrefix(s, "#{") {
			s = s[1:]
		}
		switch s[0] {
		case '\\':
			if len(s) > 1 && strings.ContainsRune("{}$#", rune(s[1])) {
				text.WriteByte(s[1])
				s = s[2:]
				continue
			}
			r, multi, rest, err := strconv.UnquoteChar(s, '"')
			if err != nil {
				p.fail("invalid string escape near %q", s)
			}
			if multi {
				text.WriteRune(r)
			} else {
				text.WriteByte(byte(r))
			}
			s = rest
		case '{':
			flush()
			depth, i := 1, 1
			for ; i < len(s) && depth > 0; i++ {
				switch s[i] {
				case '"', '`':
					i = syntax.QuoteEnd(s, i) - 1
				case '{':
					depth++
				case '}':
					depth--
				}
			}
			if depth != 0 {
				p.fail("unterminated interpolation")
			}
			src := strings.TrimSpace(s[1 : i-1])
			if src == "" {
				p.fail("empty interpolation")
			}
			parts = append(parts, "R.str("+p.fragment(src)+")")
			s = s[i:]
		default:
			text.WriteByte(s[0])
			s = s[1:]
		}
	}
	flush()
	if len(parts) == 0 {
		return q("")
	}
	if len(parts) == 1 {
		return parts[0]
	}
	return "(" + strings.Join(parts, " .. ") + ")"
}
