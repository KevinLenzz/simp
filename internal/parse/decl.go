package parse

import (
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/typeexpr"
)

// control dispatches the control flow statements and labeled blocks. It
// reports whether the statement was one of them.
func (p *parser) control(start int) (ast.Stmt, bool) {
	switch p.peek() {
	case "select":
		p.next()
		return p.selectControl(start), true
	case "if":
		p.next()
		cond := p.expr()
		then := p.controlBlock()
		var elifs []ast.Elif
		for p.peek() == "elif" {
			elifStart := p.i
			p.next()
			c := p.expr()
			body := p.controlBlock()
			elifs = append(elifs, ast.Elif{Base: ast.Base{S: p.spanFrom(elifStart)}, Cond: c, Body: body})
		}
		var els []ast.Stmt
		hasElse := false
		if p.eat("else") {
			hasElse = true
			els = p.controlBlock()
		}
		return &ast.If{
			StmtBase: ast.StmtAt(p.spanFrom(start)),
			Cond:     cond,
			Then:     then,
			Elifs:    elifs,
			Else:     els,
			HasElse:  hasElse,
		}, true
	case "while", "loop":
		kw := p.next()
		var cond ast.Expr
		if kw.Text == "while" {
			cond = p.expr()
		}
		p.loops++
		body := p.controlBlock()
		p.loops--
		if kw.Text == "while" {
			return &ast.While{StmtBase: ast.StmtAt(p.spanFrom(start)), Cond: cond, Body: body}, true
		}
		return &ast.Loop{StmtBase: ast.StmtAt(p.spanFrom(start)), Body: body}, true
	case "for", "efor":
		kw := p.next()
		pat := p.pattern(true)
		p.need("in")
		iter := p.expr()
		p.need(":")
		p.loops++
		body := p.block()
		p.loops--
		return &ast.For{
			StmtBase:  ast.StmtAt(p.spanFrom(start)),
			Pattern:   pat,
			Iter:      iter,
			Body:      body,
			Enumerate: kw.Text == "efor",
		}, true
	case "match":
		p.next()
		return p.matchControl(start), true
	case "break":
		p.next()
		var label string
		var labelSpan diag.Span
		var value ast.Expr
		if s := p.peek(); s != "\n" && s != ";" && s != "}" {
			atEnd := p.peekAt(1) == "\n" || p.peekAt(1) == ";" || p.peekAt(1) == "}"
			if matchID(s) && atEnd && (p.hasLabel(s) || p.loops == 0) {
				tok := p.next()
				label, labelSpan = tok.Text, tok.Span
			} else {
				value = p.expr()
			}
		}
		span := p.spanFrom(start)
		p.need("\n")
		return &ast.Break{StmtBase: ast.StmtAt(span), Label: label, LabelSpan: labelSpan, Value: value}, true
	default:
		// A label is a name, a colon and a newline. The legacy block keyword
		// in front of it is dropped.
		label := p.i
		if p.peek() == "block" && !p.ahead(":") {
			label++
		}
		if label+2 >= len(p.toks) || label+2 >= p.limit {
			return nil, false
		}
		if !exprID(p.toks[label].Text) || p.toks[label+1].Text != ":" || p.toks[label+2].Text != "\n" {
			return nil, false
		}
		p.i = label
		name := p.next()
		p.labels = append(p.labels, name.Text)
		body := p.controlBlock()
		p.labels = p.labels[:len(p.labels)-1]
		return &ast.Labeled{
			StmtBase: ast.StmtAt(p.spanFrom(start)),
			Name:     name.Text,
			NameSpan: name.Span,
			Body:     body,
		}, true
	}
}

func (p *parser) hasLabel(name string) bool {
	for i := len(p.labels) - 1; i >= 0; i-- {
		if p.labels[i] == name {
			return true
		}
	}
	return false
}

// typeAlias reads typedef Name'Generics = Type. Aliases are resolved while
// parsing annotations and remain file-local.
func (p *parser) typeAlias(start int) ast.Stmt {
	name := p.next()
	if !matchID(name.Text) || name.Text[0] < 'A' || name.Text[0] > 'Z' {
		p.failf(name.Span, "expected uppercase type alias name, got %q", name.Text)
	}
	if _, exists := p.aliases[name.Text]; exists {
		p.failf(name.Span, "duplicate type alias %q", name.Text)
	}
	var params []string
	oldVars := p.typeVars
	vars := map[string]bool{}
	for k, v := range oldVars {
		vars[k] = v
	}
	for strings.HasPrefix(p.peek(), "'") {
		tok := p.next()
		if len(tok.Text) < 2 || !matchID(tok.Text[1:]) {
			p.failf(tok.Span, "expected type parameter after apostrophe")
		}
		params = append(params, tok.Text)
		vars[tok.Text[1:]] = true
	}
	p.typeVars = vars
	p.need("=")
	typ, typSpan := p.annotation()
	p.typeVars = oldVars
	p.need("\n")
	p.aliases[name.Text] = typeexpr.Alias{Params: params, Body: typeexpr.Tokens(typ)}
	return &ast.TypeAlias{
		StmtBase: ast.StmtAt(p.spanFrom(start)),
		Name:     name.Text,
		NameSpan: name.Span,
		Generics: params,
		Type:     typ,
		TypeSpan: typSpan,
	}
}

// matchControl reads match subject[, subject]: with its arms.
func (p *parser) matchControl(start int) ast.Stmt {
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
			if s := p.statementOrError(); s != nil {
				body = []ast.Stmt{s}
			}
		}
		arms = append(arms, ast.MatchArm{
			Base:    ast.Base{S: p.spanFrom(armStart)},
			Pattern: pat,
			Guard:   guard,
			Body:    body,
			Discard: discard,
		})
	}
	return &ast.Match{StmtBase: ast.StmtAt(p.spanFrom(start)), Subjects: subjects, Arms: arms}
}

// selectControl reads select: with its channel cases and optional default.
func (p *parser) selectControl(start int) ast.Stmt {
	p.need(":")
	p.need("\n")
	p.need("INDENT")
	var cases []ast.SelectCase
	hasDefault := false
	for !p.eat("DEDENT") {
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		caseStart := p.i
		var c ast.SelectCase
		if tok, ok := p.eatTok("default"); ok {
			if hasDefault {
				p.failf(tok.Span, "duplicate select default")
			}
			hasDefault = true
			c.IsDefault = true
		} else {
			p.need("case")
			if exprID(p.peek()) && p.ahead(":=") {
				tok := p.next()
				c.Binding, c.BindingSpan = tok.Text, tok.Span
				p.need(":=")
			}
			if c.Binding != "" || p.peek() == "<-" {
				p.need("<-")
				c.Recv = true
				c.Ch = p.expr()
			} else {
				c.Ch = p.expr()
				p.need("<-")
				c.Value = p.expr()
			}
		}
		p.need(":")
		c.Body = p.block()
		c.Base = ast.Base{S: p.spanFrom(caseStart)}
		cases = append(cases, c)
	}
	return &ast.Select{StmtBase: ast.StmtAt(p.spanFrom(start)), Cases: cases, HasDefault: hasDefault}
}

// function reads a fun or op declaration. Adjacent clauses of the same kind
// and name are merged into one declaration.
func (p *parser) function(start int, ds []ast.Expr) ast.Stmt {
	kind := p.next()
	name := p.next()
	oldVars := p.typeVars
	p.typeVars = map[string]bool{}
	defer func() { p.typeVars = oldVars }()
	var generics []string
	var clauses []ast.Clause
	for {
		clauseStart := p.i
		for strings.HasPrefix(p.peek(), "'") {
			g := p.next().Text
			generics = append(generics, g)
			p.typeVars[strings.TrimPrefix(g, "'")] = true
		}
		open := p.need("(")
		clauses = append(clauses, p.functionClause(false, clauseStart, open.Span))
		if p.peek() != kind.Text || !p.ahead(name.Text) {
			break
		}
		p.next()
		p.next()
	}
	return &ast.Fun{
		StmtBase:   ast.StmtAt(p.spanFrom(start)),
		Name:       name.Text,
		NameSpan:   name.Span,
		IsOp:       kind.Text == "op",
		Generics:   generics,
		Clauses:    clauses,
		Decorators: ds,
		Doc:        kind.Doc,
		HasDoc:     kind.HasDoc,
	}
}

// functionClause reads one clause: the parameters, the optional result type
// and guard of a function, and the body. A closure has a body of statements
// separated by semicolons instead of an indented block.
func (p *parser) functionClause(closure bool, start int, open diag.Span) ast.Clause {
	oldLabels := p.labels
	oldLoops := p.loops
	p.labels = nil
	p.loops = 0
	defer func() { p.labels = oldLabels; p.loops = oldLoops }()
	closing := ")"
	if closure {
		closing = "|"
	}
	params := p.params(open, closing)
	if closure {
		for _, d := range params.Defaults {
			if d != nil {
				p.failf(d.Span(), "default parameters are only supported on named functions")
			}
		}
	}
	var result string
	var resultSpan diag.Span
	if !closure && p.eat(":") {
		result, resultSpan = p.annotation()
	}
	var guard ast.Expr
	if !closure && p.eat("when") {
		guard = p.expr()
	}
	var body []ast.Stmt
	if closure {
		p.need("{")
		for !p.eat("}") {
			if p.peek() == "" {
				p.failf(p.eofSpan(), "unexpected EOF")
			}
			stmtStart := p.i
			ds := p.decorators()
			body = append(body, p.simple(true, ds, stmtStart))
			if p.peek() != "}" {
				p.need(";")
				if p.peek() == "}" {
					p.failf(p.cur(), "trailing semicolon in closure")
				}
			}
		}
	} else {
		p.need("=")
		body = p.block()
	}
	return ast.Clause{
		Base:       ast.Base{S: p.spanFrom(start)},
		Params:     params,
		Result:     result,
		ResultSpan: resultSpan,
		Guard:      guard,
		Body:       body,
	}
}

// macroDecl consumes a macro definition and drops it. Macros are expanded
// before lexing, so a source that still carries its definitions has to parse
// as well: the definition is consumed the way syntax.Expand removes it, and
// the tree keeps no node for it. It reports false when the statement is not a
// macro definition, which leaves it to the ordinary statement rules.
func (p *parser) macroDecl() bool {
	if !matchID(p.peekAt(1)) || p.peekAt(2) != "(" {
		return false
	}
	p.next()
	p.next()
	depth := 0
	for {
		s := p.peek()
		if s == "" || s == "\n" {
			p.failf(p.cur(), "expected macro parameter list, got %q", s)
		}
		p.next()
		switch s {
		case "(":
			depth++
		case ")":
			depth--
		}
		if depth == 0 {
			break
		}
	}
	p.need("=")
	p.need("\n")
	p.need("INDENT")
	depth = 1
	for depth > 0 {
		switch p.peek() {
		case "":
			p.failf(p.eofSpan(), "unexpected EOF")
		case "INDENT":
			depth++
		case "DEDENT":
			depth--
		}
		p.next()
	}
	return true
}

// modDecl reads mod Name: with an indented body.
func (p *parser) modDecl(start int) ast.Stmt {
	name := p.next()
	if !nameLike(name.Text) {
		p.failf(name.Span, "expected uppercase or private module name, got %q", name.Text)
	}
	p.need(":")
	body := p.block()
	return &ast.Mod{
		StmtBase: ast.StmtAt(p.spanFrom(start)),
		Name:     name.Text,
		NameSpan: name.Span,
		Body:     body,
	}
}

// useDecl reads use Root, use Root..., use Root.path and use Root.{a, b}.
func (p *parser) useDecl(start int) ast.Stmt {
	name := p.next()
	if !nameLike(name.Text) {
		p.failf(name.Span, "expected module name, got %q", name.Text)
	}
	root := p.useItem(p.i - 1)
	p.need("\n")
	return &ast.Use{StmtBase: ast.StmtAt(p.spanFrom(start)), Root: root}
}

// useItem reads the path that follows a name in a use declaration.
func (p *parser) useItem(index int) ast.UseItem {
	name := p.toks[index]
	item := ast.UseItem{Base: ast.Base{S: name.Span}, Name: name.Text, NameSpan: name.Span}
	if p.eat("...") {
		item.All = true
		item.S = p.spanFrom(index)
		return item
	}
	if !p.eat(".") {
		return item
	}
	if p.eat("{") {
		var group []ast.UseItem
		for {
			key := p.next()
			if !nameLike(key.Text) {
				p.failf(key.Span, "expected module name, got %q", key.Text)
			}
			group = append(group, p.useItem(p.i-1))
			if !p.eat(",") || p.peek() == "}" {
				break
			}
		}
		p.need("}")
		item.Group = group
		item.S = p.spanFrom(index)
		return item
	}
	key := p.next()
	if !nameLike(key.Text) {
		p.failf(key.Span, "expected module name, got %q", key.Text)
	}
	next := p.useItem(p.i - 1)
	item.Next = &next
	item.S = p.spanFrom(index)
	return item
}
