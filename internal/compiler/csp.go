package compiler

// sendStmt reports whether the statement is an actor message send
// target <- value and lowers it to R.actor_send. Channel and goroutine syntax
// has been removed; the token is kept only for concise actor messages.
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
			p.emit("R.actor_send(%s,%s)", ch, p.expr())
			return true
		}
	}
	return false
}

// LuaJIT cannot yield across table.sort's C callback boundary.
func (p *parser) checkSortCallback(tokens []string) {
	for i, token := range tokens {
		if (token == "ask" || token == "abort") && i+1 < len(tokens) && tokens[i+1] == "(" && p.name(token) == "R["+q(token)+"]" {
			p.fail("blocking %s in sort callback", token)
		}
	}
}
