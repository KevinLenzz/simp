package parse

import (
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/syntax"
	"simp/internal/typeexpr"
)

// matchNameTok reads a pattern name.
func (p *parser) matchNameTok() syntax.Token {
	if !matchID(p.peek()) {
		p.failf(p.cur(), "expected pattern name, got %q", p.peek())
	}
	return p.next()
}

// matchLiteral reads the literal of a pattern. Numbers, signed numbers and
// strings are parsed as expressions over a truncated token window so that a
// closing lambda bar is not taken for a bitwise or.
func (p *parser) matchLiteral() ast.Expr {
	s := p.peek()
	switch {
	case strings.HasPrefix(s, "@"):
		tok := p.next()
		return &ast.Atom{ExprBase: ast.ExprAt(tok.Span), Name: tok.Text[1:]}
	case s == "None":
		tok := p.next()
		return &ast.Ident{ExprBase: ast.ExprAt(tok.Span), Name: "None"}
	case s == "true" || s == "false" || s == "True" || s == "False":
		tok := p.next()
		return &ast.Bool{ExprBase: ast.ExprAt(tok.Span), Value: strings.ToLower(tok.Text) == "true"}
	case s == "nil":
		tok := p.next()
		return &ast.Ident{ExprBase: ast.ExprAt(tok.Span), Name: "nil"}
	case s != "" && strings.ContainsRune("0123456789-+\"`", rune(s[0])):
		end := p.i + 1
		if s == "-" || s == "+" {
			next, ok := p.at(1)
			if !ok || next.Text == "" || next.Text[0] < '0' || next.Text[0] > '9' {
				p.failf(p.cur(), "expected number after %s", s)
			}
			end++
		}
		saved := p.limit
		p.limit = end
		defer func() { p.limit = saved }()
		return p.expr()
	}
	p.failf(p.cur(), "expected pattern literal, got %q", s)
	return nil
}

// matchNode reads one pattern.
func (p *parser) matchNode() ast.Pattern {
	start := p.i
	s := p.peek()
	switch {
	case p.eat("["):
		return p.matchSeq("List", "]", start)
	case p.eat("("):
		return p.matchSeq("Tuple", ")", start)
	case p.eat("{"):
		return p.matchMap("", "}", start)
	case p.eat("^"):
		name := p.matchNameTok()
		return &ast.PLit{
			PatternBase: ast.PatternAt(p.spanFrom(start)),
			Value:       &ast.Ident{ExprBase: ast.ExprAt(name.Span), Name: name.Text},
		}
	case strings.HasPrefix(s, "$"):
		tok := p.next()
		return &ast.PLit{
			PatternBase: ast.PatternAt(tok.Span),
			Value:       &ast.Ident{ExprBase: ast.ExprAt(tok.Span), Name: tok.Text[1:]},
		}
	case strings.HasPrefix(s, "@"):
		tok := p.next()
		name := tok.Text[1:]
		if p.peek() == "(" {
			return p.matchTagNamed(name, start)
		}
		return &ast.PLit{
			PatternBase: ast.PatternAt(tok.Span),
			Value:       &ast.Atom{ExprBase: ast.ExprAt(tok.Span), Name: name},
		}
	case !matchID(s) || s == "true" || s == "false" || s == "True" || s == "False" || s == "nil" || s == "None":
		value := p.matchLiteral()
		if p.peek() == "<>" || p.peek() == "+" || p.peek() == ".." {
			op := p.next()
			str, ok := value.(*ast.Str)
			if !ok || !plainString(str) {
				p.failf(op.Span, "string prefix pattern requires a string literal without interpolation before %s", op.Text)
			}
			rest := p.matchNode()
			return &ast.PPrefix{PatternBase: ast.PatternAt(p.spanFrom(start)), Prefix: value, Rest: rest}
		}
		return &ast.PLit{PatternBase: ast.PatternAt(p.spanFrom(start)), Value: value}
	default:
		name := p.next()
		switch {
		case p.eat("("):
			return p.matchTag(name, start)
		case p.eat("%"):
			p.need("{")
			return p.matchMap(name.Text, "}", start)
		default:
			return p.matchVar(name.Text, name.Span)
		}
	}
}

func (p *parser) matchVar(name string, span diag.Span) ast.Pattern {
	if name == "_" {
		return &ast.PWild{PatternBase: ast.PatternAt(span)}
	}
	return &ast.PVar{PatternBase: ast.PatternAt(span), Name: name}
}

func (p *parser) matchSeq(kind, closing string, start int) ast.Pattern {
	var items []ast.Pattern
	var rest ast.Pattern
	for {
		if p.eat(closing) {
			break
		}
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		if p.peek() == "|" {
			p.failf(p.cur(), "list tail needs an element before |")
		}
		items = append(items, p.matchNode())
		if p.peek() == "|" {
			op := p.next()
			if kind != "List" {
				p.failf(op.Span, "tuple pattern cannot have a | tail")
			}
			rest = p.matchNode()
			p.need(closing)
			break
		}
		if p.eat(closing) {
			break
		}
		if !p.eat(",") {
			p.need(closing)
			break
		}
		if p.peek() == "|" {
			p.failf(p.cur(), "list tail needs an element before |")
		}
	}
	return &ast.PSeq{PatternBase: ast.PatternAt(p.spanFrom(start)), Kind: kind, Items: items, Rest: rest}
}

func plainString(s *ast.Str) bool {
	if s.Raw {
		return true
	}
	for _, part := range s.Parts {
		if part.Expr != nil {
			return false
		}
	}
	return true
}

func (p *parser) matchTag(name syntax.Token, start int) ast.Pattern {
	return p.matchTagItems(name.Text, start)
}

// matchTagNamed reads the pattern payload of @tag(...). The opening
// parenthesis is the current token.
func (p *parser) matchTagNamed(name string, start int) ast.Pattern {
	p.need("(")
	return p.matchTagItems(name, start)
}

func (p *parser) matchTagItems(name string, start int) ast.Pattern {
	var items []ast.Pattern
	for !p.eat(")") {
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		items = append(items, p.matchNode())
		if !p.eat(",") {
			p.need(")")
			break
		}
	}
	return &ast.PTag{PatternBase: ast.PatternAt(p.spanFrom(start)), Name: name, Items: items}
}

func (p *parser) matchMap(typ, closing string, start int) ast.Pattern {
	var keys []ast.Expr
	var items []ast.Pattern
	for !p.eat(closing) {
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		var child ast.Pattern
		key := p.peek()
		if matchID(key) || strings.HasPrefix(key, "@") {
			tok := p.next()
			name := strings.TrimPrefix(tok.Text, "@")
			keys = append(keys, &ast.Atom{ExprBase: ast.ExprAt(tok.Span), Name: name})
			if p.eat(":") || p.eat("=") || p.eat("=>") {
				child = p.matchNode()
			} else {
				child = p.matchVar(name, tok.Span)
			}
		} else {
			if p.eat("[") {
				keys = append(keys, p.expr())
				p.need("]")
			} else {
				keys = append(keys, p.matchLiteral())
			}
			if !p.eat("=>") {
				p.need(":")
			}
			child = p.matchNode()
		}
		items = append(items, child)
		if !p.eat(",") {
			p.need(closing)
			break
		}
	}
	return &ast.PMap{PatternBase: ast.PatternAt(p.spanFrom(start)), Type: typ, Keys: keys, Items: items}
}

// pattern reads a pattern, optionally a comma separated tuple of patterns.
func (p *parser) pattern(multiple bool) ast.Pattern {
	start := p.i
	n := p.matchNode()
	if multiple && p.eat(",") {
		items := []ast.Pattern{n}
		for {
			items = append(items, p.matchNode())
			if !p.eat(",") {
				break
			}
		}
		return &ast.PSeq{PatternBase: ast.PatternAt(p.spanFrom(start)), Kind: "Tuple", Items: items}
	}
	return n
}

// params reads a parameter list up to closing. A type annotation after a
// parameter applies to every parameter that does not have one yet.
func (p *parser) params(open diag.Span, closing string) ast.Params {
	var items []ast.Pattern
	var defaults []ast.Expr
	var rest, kw *ast.PVar
	shared := 0
	defaultSeen := false
	var closeTok syntax.Token
	for {
		if t, ok := p.eatTok(closing); ok {
			closeTok = t
			break
		}
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		if kw != nil {
			p.failf(p.cur(), "** parameter must be last")
		}
		if p.peek() == "*" || p.peek() == "**" {
			if defaultSeen {
				p.failf(p.cur(), "default parameters cannot be followed by * or **")
			}
			star := p.next()
			name := p.matchNameTok()
			n := &ast.PVar{
				PatternBase: ast.PatternAt(diag.Between(star.Span, name.Span)),
				Name:        name.Text,
			}
			if p.eat(":") {
				n.Type, n.TypeSpan = p.matchAnnotation(closing)
			}
			if star.Text == "**" {
				kw = n
			} else if rest != nil {
				p.failf(star.Span, "duplicate * parameter")
			} else {
				rest = n
			}
		} else {
			if rest != nil {
				p.failf(p.cur(), "expected ** parameter after * parameter")
			}
			n := p.matchNode()
			items = append(items, n)
			defaults = append(defaults, nil)
			if p.eat(":") {
				typ, span := p.matchAnnotation(closing)
				for ; shared < len(items); shared++ {
					setPatternType(items[shared], typ, span)
				}
			}
			if p.peek() == "\\\\" {
				sep := p.next()
				if closing == "|" {
					p.failf(sep.Span, "default parameters are only supported on named functions")
				}
				if _, ok := n.(*ast.PVar); !ok {
					p.failf(sep.Span, "default parameter must be a simple name")
				}
				defaults[len(defaults)-1] = p.expr()
				defaultSeen = true
			} else if defaultSeen {
				p.failf(n.Span(), "required parameter cannot follow a default parameter")
			}
		}
		if !p.eat(",") {
			closeTok = p.need(closing)
			break
		}
	}
	if !defaultSeen {
		defaults = nil
	}
	return ast.Params{
		Base:     ast.Base{S: diag.Between(open, closeTok.Span)},
		Items:    items,
		Rest:     rest,
		Kw:       kw,
		Defaults: defaults,
	}
}

// setPatternType records the annotation a parameter list shares between its
// parameters.
func setPatternType(n ast.Pattern, typ string, span diag.Span) {
	switch x := n.(type) {
	case *ast.PVar:
		x.Type, x.TypeSpan = typ, span
	case *ast.PSeq:
		x.Type = typ
	case *ast.PTag:
		x.Type = typ
	case *ast.PMap:
		x.Type = typ
	case *ast.PPrefix:
		x.Type = typ
	}
}

// annotation reads a type annotation outside a parameter list.
func (p *parser) annotation() (string, diag.Span) { return p.matchAnnotation("") }

// matchAnnotation reads a type annotation. closing is "|" inside a closure
// parameter list, where a lambda's closing bar is not a union operator.
func (p *parser) matchAnnotation(closing string) (string, diag.Span) {
	start := p.i
	for {
		if _, err := typeexpr.Read(p.peek, func() string { return p.next().Text }); err != nil {
			p.failf(p.cur(), "%s", err)
		}
		if p.peek() != "|" {
			break
		}
		// A lambda's closing bar is not a union operator.
		if closing == "|" {
			if p.i+1 >= len(p.toks) {
				break
			}
			s := p.peekAt(1)
			if !matchID(s) && !strings.HasPrefix(s, "'") {
				break
			}
			anotherBar := false
			for j := p.i + 1; j < len(p.toks); j++ {
				tok := p.toks[j].Text
				if tok == "|" {
					anotherBar = true
					break
				}
				if tok == "\n" || tok == "{" || tok == "=>" {
					break
				}
			}
			if !anotherBar {
				break
			}
		}
		p.next()
	}
	end := min(p.i, len(p.toks))
	tokens := make([]string, 0, end-start)
	for i := start; i < end; i++ {
		tokens = append(tokens, p.toks[i].Text)
	}
	tokens = typeexpr.ExpandTokensVars(tokens, p.aliases, p.typeVars)
	return strings.Join(tokens, ""), p.spanOf(start, p.i-1)
}
