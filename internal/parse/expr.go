package parse

import (
	"strconv"
	"strings"
	"unicode"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/syntax"
)

// exprPrec is the legacy precedence table.
func exprPrec(op string) int {
	switch op {
	case "or", "||":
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

func (p *parser) expr() ast.Expr { return p.pratt(1) }

// pratt is the legacy operator precedence parser. ** associates right and
// binds more tightly than unary minus.
func (p *parser) pratt(min int) ast.Expr {
	left := p.exprPrefix()
	for {
		op := p.peek()
		switch op {
		case "(":
			args := p.callArgs()
			left = &ast.Call{
				ExprBase: ast.ExprAt(diag.Between(left.Span(), p.prev())),
				Fn:       left,
				Args:     args,
			}
			continue
		case "[":
			p.next()
			key := p.expr()
			closing := p.need("]")
			left = &ast.Index{
				ExprBase: ast.ExprAt(diag.Between(left.Span(), closing.Span)),
				Recv:     left,
				Key:      key,
			}
			continue
		case ".":
			p.next()
			if !exprID(p.peek()) {
				p.failf(p.cur(), "expected field name, got %q", p.peek())
			}
			id := p.next()
			if p.peek() == "(" {
				args := p.callArgs()
				left = &ast.DotCall{
					ExprBase: ast.ExprAt(diag.Between(left.Span(), p.prev())),
					Recv:     left,
					Name:     id.Text,
					NameSpan: id.Span,
					Args:     args,
				}
			} else {
				left = &ast.Field{
					ExprBase: ast.ExprAt(diag.Between(left.Span(), id.Span)),
					Recv:     left,
					Name:     id.Text,
					NameSpan: id.Span,
				}
			}
			continue
		case "?":
			q := p.next()
			left = &ast.Propagate{
				ExprBase: ast.ExprAt(diag.Between(left.Span(), q.Span)),
				X:        left,
			}
			continue
		case "not":
			if p.ahead("in") {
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
		switch op {
		case "&&":
			op = "and"
		case "||":
			op = "or"
		}
		if op != "**" {
			prec++
		}
		right := p.pratt(prec)
		left = &ast.Binary{
			ExprBase: ast.ExprAt(diag.Between(left.Span(), right.Span())),
			Op:       op,
			L:        left,
			R:        right,
			Negate:   negate,
		}
	}
}

// exprPrefix reads a prefix operator or a primary expression.
func (p *parser) exprPrefix() ast.Expr {
	if p.peek() == "" {
		p.failf(p.eofSpan(), "expected expression at EOF")
	}
	tok := p.next()
	s := tok.Text
	if s == "handle" && p.peek() != "(" {
		return p.handleExpr(tok.Span)
	}
	if s == "spawn" && exprID(p.peek()) {
		target := p.pratt(13)
		var name string
		var nameSpan diag.Span
		if p.eat("as") {
			at := p.peek()
			if len(at) < 2 || at[0] != '@' {
				p.failf(p.cur(), "expected @name after actor as, got %q", at)
			}
			nt := p.next()
			name, nameSpan = nt.Text[1:], nt.Span
		}
		return &ast.SpawnExpr{
			ExprBase: ast.ExprAt(diag.Between(tok.Span, p.prev())),
			Target:   target,
			Name:     name,
			NameSpan: nameSpan,
		}
	}
	switch s {
	case "if":
		return p.ifExpr(tok.Span)
	case "match":
		return p.matchExpr(tok.Span)
	case "loop", "while", "for", "efor":
		return p.loopExpr(tok.Span, s)
	case "<-":
		p.failf(tok.Span, "channel receive syntax `<-ch` was removed; use actor ask or message handlers")
	case "nil":
		p.failf(tok.Span, "use None instead of nil")
	case "true", "false":
		return &ast.Bool{ExprBase: ast.ExprAt(tok.Span), Value: s == "true"}
	case "True", "False":
		return &ast.Bool{ExprBase: ast.ExprAt(tok.Span), Value: s == "True"}
	case "-":
		x := p.pratt(11)
		return &ast.Unary{ExprBase: ast.ExprAt(diag.Between(tok.Span, x.Span())), Op: "-", X: x}
	case "+":
		x := p.pratt(11)
		return &ast.Unary{ExprBase: ast.ExprAt(diag.Between(tok.Span, x.Span())), Op: "+", X: x}
	case "not":
		x := p.pratt(3)
		return &ast.Unary{ExprBase: ast.ExprAt(diag.Between(tok.Span, x.Span())), Op: "not", X: x}
	case "!":
		x := p.pratt(11)
		return &ast.Unary{ExprBase: ast.ExprAt(diag.Between(tok.Span, x.Span())), Op: "!", X: x}
	case "|":
		return p.closure(p.i-1, tok.Span)
	case "{":
		return p.exprMap("", tok.Span)
	case "[":
		items := p.exprItems("]")
		return &ast.List{ExprBase: ast.ExprAt(diag.Between(tok.Span, p.prev())), Items: items}
	case "(":
		if closing, ok := p.eatTok(")"); ok {
			return &ast.Tuple{ExprBase: ast.ExprAt(diag.Between(tok.Span, closing.Span))}
		}
		first := p.expr()
		if _, ok := p.eatTok(")"); ok {
			// A parenthesized single expression is not a tuple.
			return first
		}
		p.need(",")
		items := append([]ast.Expr{first}, p.exprItems(")")...)
		return &ast.Tuple{ExprBase: ast.ExprAt(diag.Between(tok.Span, p.prev())), Items: items}
	}
	if s == "" {
		p.failf(tok.Span, "expected expression, got %q", s)
	}
	switch {
	case s[0] >= '0' && s[0] <= '9':
		return &ast.Number{ExprBase: ast.ExprAt(tok.Span), Text: s}
	case s[0] == '@':
		if len(s) > 1 && p.peek() == "(" {
			args := p.callArgs()
			return &ast.TagExpr{
				ExprBase: ast.ExprAt(diag.Between(tok.Span, p.prev())),
				Name:     s[1:],
				Args:     args,
			}
		}
		return &ast.Atom{ExprBase: ast.ExprAt(tok.Span), Name: s[1:]}
	case s[0] == '`':
		return p.rawString(tok)
	case s[0] == '"':
		return p.exprString(tok)
	case exprID(s):
		if p.peek() == "%" && p.ahead("{") {
			p.next()
			p.next()
			return p.exprMap(s, tok.Span)
		}
		return &ast.Ident{ExprBase: ast.ExprAt(tok.Span), Name: s}
	}
	p.failf(tok.Span, "expected expression, got %q", s)
	return nil
}

// exprItems reads a comma separated list up to end. A trailing comma is
// allowed.
func (p *parser) exprItems(end string) []ast.Expr {
	var items []ast.Expr
	for !p.eat(end) {
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		items = append(items, p.expr())
		if !p.eat(",") {
			p.need(end)
			break
		}
	}
	return items
}

// callArgs reads the arguments of a call, including *spread, **kw and
// name=value.
func (p *parser) callArgs() []ast.Arg {
	p.need("(")
	var args []ast.Arg
	for !p.eat(")") {
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		start := p.i
		var a ast.Arg
		switch {
		case p.eat("*"):
			a.Kind = ast.ArgSpread
			a.Value = p.expr()
		case p.eat("**"):
			a.Kind = ast.ArgKwSpread
			a.Value = p.expr()
		case exprID(p.peek()) && p.ahead("="):
			id := p.next()
			p.need("=")
			a.Kind = ast.ArgNamed
			a.Name = id.Text
			a.Value = p.expr()
		default:
			a.Kind = ast.ArgPos
			a.Value = p.expr()
		}
		a.Base = ast.Base{S: p.spanFrom(start)}
		args = append(args, a)
		if !p.eat(",") {
			p.need(")")
			break
		}
	}
	return args
}

// exprMap reads the entries of a map literal. The opening brace is already
// consumed; start is the span the literal begins at, which is the type name of
// a typed map.
func (p *parser) exprMap(name string, start diag.Span) *ast.MapLit {
	var entries []ast.MapEntry
	var closing syntax.Token
	for {
		if t, ok := p.eatTok("}"); ok {
			closing = t
			break
		}
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		entryStart := p.i
		var key, value ast.Expr
		shorthand := false
		s := p.peek()
		switch {
		case p.eat("["):
			key = p.expr()
			p.need("]")
		case strings.HasPrefix(s, "@"):
			tok := p.next()
			key = &ast.Atom{ExprBase: ast.ExprAt(tok.Span), Name: tok.Text[1:]}
			if p.peek() != ":" {
				// @name is shorthand for the variable of the same name.
				value = &ast.Ident{ExprBase: ast.ExprAt(tok.Span), Name: tok.Text[1:]}
				shorthand = true
			}
		case exprID(s):
			tok := p.next()
			key = &ast.Atom{ExprBase: ast.ExprAt(tok.Span), Name: tok.Text}
		default:
			key = p.expr()
		}
		if !shorthand {
			p.need(":")
			value = p.expr()
		}
		entries = append(entries, ast.MapEntry{
			Base:  ast.Base{S: p.spanFrom(entryStart)},
			Key:   key,
			Value: value,
		})
		if !p.eat(",") {
			closing = p.need("}")
			break
		}
	}
	return &ast.MapLit{
		ExprBase: ast.ExprAt(diag.Between(start, closing.Span)),
		Type:     name,
		Entries:  entries,
	}
}

// closure reads |params|{stmt; stmt}.
func (p *parser) closure(start int, open diag.Span) ast.Expr {
	clause := p.functionClause(true, start, open)
	return &ast.Closure{
		ExprBase: ast.ExprAt(diag.Between(open, p.prev())),
		Params:   clause.Params,
		Body:     clause.Body,
	}
}

// ifExpr reads an if expression. A branch after ':' is either an indented
// statement block or a single inline expression.
func (p *parser) ifExpr(start diag.Span) ast.Expr {
	cond := p.expr()
	then := p.ifExprBranch()
	var elifs []ast.Elif
	for p.peek() == "elif" {
		elifStart := p.i
		p.next()
		c := p.expr()
		body := p.ifExprBranch()
		elifs = append(elifs, ast.Elif{Base: ast.Base{S: p.spanFrom(elifStart)}, Cond: c, Body: body})
	}
	var els []ast.Stmt
	hasElse := false
	if p.eat("else") {
		hasElse = true
		els = p.ifExprBranch()
	}
	return &ast.IfExpr{
		ExprBase: ast.ExprAt(diag.Between(start, p.prev())),
		Cond:     cond,
		Then:     then,
		Elifs:    elifs,
		Else:     els,
		HasElse:  hasElse,
	}
}

// loopExpr reads a value-producing loop. Its result is supplied by a
// value-carrying break, or None when the loop finishes normally.
func (p *parser) loopExpr(start diag.Span, kind string) ast.Expr {
	loop := &ast.LoopExpr{Kind: kind}
	switch kind {
	case "while":
		loop.Cond = p.expr()
	case "for", "efor":
		loop.Pattern = p.pattern(true)
		p.need("in")
		loop.Iter = p.expr()
		loop.Enumerate = kind == "efor"
	}
	p.need(":")
	p.loops++
	loop.Body = p.block()
	p.loops--
	p.trailingBlockExpr = true
	loop.ExprBase = ast.ExprAt(diag.Between(start, p.prev()))
	return loop
}

// matchExpr reads a value-producing match with indented arms.
func (p *parser) matchExpr(start diag.Span) ast.Expr {
	subjects := []ast.Expr{p.expr()}
	for p.eat(",") {
		subjects = append(subjects, p.expr())
	}
	p.need(":")
	p.need("\n")
	p.need("INDENT")
	var arms []ast.MatchArm
	for !p.eat("DEDENT") {
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		armStart := p.i
		pat := p.pattern(true)
		var guard ast.Expr
		if p.eat("when") {
			guard = p.expr()
		}
		p.need("=>")
		var body []ast.Stmt
		discard := false
		switch {
		case p.peek() == "\n":
			body = p.block()
		case p.peek() == "_" && p.ahead("\n"):
			p.next()
			p.need("\n")
			discard = true
		default:
			stmtStart := p.i
			value := p.expr()
			p.need("\n")
			body = []ast.Stmt{&ast.ExprStmt{
				StmtBase: ast.StmtAt(p.spanFrom(stmtStart)),
				X:        value,
			}}
		}
		arms = append(arms, ast.MatchArm{
			Base:    ast.Base{S: p.spanFrom(armStart)},
			Pattern: pat,
			Guard:   guard,
			Body:    body,
			Discard: discard,
		})
	}
	p.trailingBlockExpr = true
	return &ast.MatchExpr{
		ExprBase: ast.ExprAt(diag.Between(start, p.prev())),
		Subjects: subjects,
		Arms:     arms,
	}
}

func (p *parser) ifExprBranch() []ast.Stmt {
	p.need(":")
	if p.peek() == "\n" {
		body := p.block()
		p.trailingBlockExpr = true
		return body
	}
	p.trailingBlockExpr = false
	start := p.i
	value := p.expr()
	return []ast.Stmt{&ast.ExprStmt{
		StmtBase: ast.StmtAt(p.spanFrom(start)),
		X:        value,
	}}
}

// rawString is a backtick string without escapes or interpolation.
func (p *parser) rawString(tok syntax.Token) ast.Expr {
	if len(tok.Text) < 2 {
		p.failf(tok.Span, "unterminated string")
	}
	inner := tok.Text[1 : len(tok.Text)-1]
	return &ast.Str{
		ExprBase: ast.ExprAt(tok.Span),
		Raw:      true,
		Parts:    []ast.StrPart{{Base: ast.Base{S: tok.Span}, Text: inner}},
	}
}

// exprString splits a double quoted string into literal text and interpolated
// expressions. Every interpolated expression is parsed by a sub-parser and its
// spans are rebased onto the source.
func (p *parser) exprString(tok syntax.Token) ast.Expr {
	width := 1
	if strings.HasPrefix(tok.Text, `"""`) {
		width = 3
	}
	if len(tok.Text) < 2*width {
		p.failf(tok.Span, "unterminated string")
	}
	content, offs := stringContent(tok.Text, width)
	base := tok.Span.StartByte
	var parts []ast.StrPart
	var buf []byte
	runStart, runEnd := -1, -1
	flush := func() {
		if len(buf) == 0 {
			return
		}
		from := base + offs[runStart]
		to := base + offs[runEnd-1] + 1
		parts = append(parts, ast.StrPart{Base: ast.Base{S: p.src.Span(from, to)}, Text: string(buf)})
		buf = buf[:0]
	}
	// appendText adds consumed bytes of the content to the current literal
	// run, remembering where the run starts and ends in the source.
	appendText := func(at int, text string, consumed int) {
		if runStart < 0 {
			runStart = at
		}
		buf = append(buf, text...)
		runEnd = at + consumed
	}
	i := 0
	for i < len(content) {
		open := i
		if (content[i] == '$' || content[i] == '#') && i+1 < len(content) && content[i+1] == '{' {
			i++
		}
		switch content[i] {
		case '\\':
			if i+1 < len(content) && strings.ContainsRune("{}$#", rune(content[i+1])) {
				appendText(i, content[i+1:i+2], 2)
				i += 2
				continue
			}
			r, multi, rest, err := strconv.UnquoteChar(content[i:], '"')
			if err != nil {
				p.failf(p.src.Span(base+offs[i], base+offs[i]+1), "invalid string escape near %q", content[i:])
			}
			if multi {
				appendText(i, string(r), len(content)-len(rest)-i)
			} else {
				appendText(i, string([]byte{byte(r)}), len(content)-len(rest)-i)
			}
			i = len(content) - len(rest)
		case '{':
			flush()
			depth, j := 1, i+1
			for ; j < len(content) && depth > 0; j++ {
				switch content[j] {
				case '"', '`':
					end := quoteEnd(content, j)
					if end < 0 {
						p.failf(tok.Span, "unterminated string")
					}
					j = end - 1
				case '{':
					depth++
				case '}':
					depth--
				}
			}
			if depth != 0 {
				p.failf(tok.Span, "unterminated interpolation")
			}
			raw := content[i+1 : j-1]
			frag := strings.TrimSpace(raw)
			if frag == "" {
				p.failf(p.src.Span(base+offs[i], base+offs[j-1]+1), "empty interpolation")
			}
			lead := len(raw) - len(strings.TrimLeftFunc(raw, unicode.IsSpace))
			at := p.src.Span(base+offs[open], base+offs[j-1]+1)
			expr := p.fragment(frag, base+offs[i+1+lead], at)
			parts = append(parts, ast.StrPart{Base: ast.Base{S: at}, Text: "", Expr: expr})
			i = j
			runStart = -1
		default:
			appendText(i, content[i:i+1], 1)
			i++
		}
	}
	flush()
	return &ast.Str{ExprBase: ast.ExprAt(tok.Span), Parts: parts}
}

// quoteEnd returns the offset after the literal starting at start, or -1 when
// it is not terminated. syntax.QuoteEnd panics in that case.
func quoteEnd(s string, start int) (end int) {
	defer func() {
		if recover() != nil {
			end = -1
		}
	}()
	return syntax.QuoteEnd(s, start)
}

// stringContent strips the quotes, normalizes line breaks and removes the
// margin of a multi line string. It returns the content together with the
// offset of every byte in the original token text, so that interpolated
// expressions can be given absolute positions.
func stringContent(tok string, width int) (string, []int) {
	body := tok[width : len(tok)-width]
	hasNewline := strings.Contains(strings.ReplaceAll(body, "\r\n", "\n"), "\n")
	var content []byte
	var offs []int
	n := len(body)
	lineStart := 0
	for {
		j := lineStart
		for j < n && body[j] != '\n' {
			j++
		}
		end := j
		if j < n && end > lineStart && body[end-1] == '\r' {
			end--
		}
		from := lineStart
		if hasNewline {
			k := lineStart
			for k < end && (body[k] == ' ' || body[k] == '\t') {
				k++
			}
			if k < end && body[k] == '|' {
				from = k + 1
			}
		}
		for m := from; m < end; m++ {
			content = append(content, body[m])
			offs = append(offs, width+m)
		}
		if j >= n {
			break
		}
		content = append(content, '\n')
		offs = append(offs, width+j)
		lineStart = j + 1
	}
	return string(content), offs
}

// fragment parses an interpolated expression and rebases its spans onto the
// source. base is the byte offset of the fragment, at the span of the
// interpolation in the source.
func (p *parser) fragment(text string, base int, at diag.Span) ast.Expr {
	sub := diag.NewSource("", text)
	toks, diags := syntax.Tokens(sub)
	if len(diags) > 0 {
		p.failf(at, "%s", diag.MessageOf(diags[0]))
	}
	sp := newParser(sub, toks)
	var expr ast.Expr
	func() {
		defer func() {
			r := recover()
			if r == nil {
				return
			}
			pe, ok := r.(*parseError)
			if !ok {
				p.failf(at, "invalid interpolation: %v", r)
			}
			p.failCode(pe.code, shiftSpan(pe.span, base, p.src), "%s", pe.msg)
		}()
		expr = sp.expr()
		sp.need("\n")
		if sp.peek() != "" {
			sp.failf(sp.cur(), "extra tokens in interpolation")
		}
	}()
	rebase(expr, base, p.src)
	return expr
}
