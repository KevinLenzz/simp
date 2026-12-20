// Package parse turns the positioned token stream of internal/syntax into the
// syntax tree of internal/ast. It is the single frontend of the compiler: the
// syntax tree feeds the semantic checker, the query engine and the Lua
// lowering.
//
// The parser is recursive descent with a Pratt expression parser. It mirrors
// the grammar of the legacy compiler in internal/compiler, which stays the
// reference for what Simp accepts: the token consumption order and the
// accepted syntax are the same, only the result is a tree instead of Lua.
//
// A statement that cannot be parsed is abandoned with a sentinel panic
// (*parseError) that the statement loop recovers. Recovery records exactly one
// diagnostic, leaves an ast.ErrorStmt placeholder and resumes at the next
// statement, so one file can report several syntax errors. No other panic is
// used for control flow, and File never panics on any input.
package parse

import (
	"fmt"
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/syntax"
	"simp/internal/typeexpr"
)

// parseError is the sentinel panic value used to abandon one statement. It is
// the only panic type the statement loop recovers.
type parseError struct {
	code string
	msg  string
	span diag.Span
}

func (e *parseError) Error() string { return e.msg }

// parser holds the token cursor of one source unit. limit is the end of the
// visible token window; pattern literals lower it so that an expression stops
// before a closing lambda bar.
type parser struct {
	src   *diag.Source
	toks  []syntax.Token
	i     int
	limit int
	diags diag.List
	// trailingBlockExpr marks a statement ending in a block-form if
	// expression, whose closing DEDENT already consumed the newline.
	trailingBlockExpr bool
	aliases           map[string]typeexpr.Alias
	typeVars          map[string]bool
	labels            []string
	loops             int
}

func newParser(src *diag.Source, toks []syntax.Token) *parser {
	return &parser{src: src, toks: toks, limit: len(toks), aliases: map[string]typeexpr.Alias{}, typeVars: map[string]bool{}}
}

// File parses a token stream into a syntax tree. It never panics: syntax
// errors become diagnostics and the parser resumes at the next statement,
// leaving ErrorStmt placeholders where it could not build a node.
func File(src *diag.Source, toks []syntax.Token) (*ast.File, diag.List) {
	p := newParser(src, toks)
	var stmts []ast.Stmt
	for p.peek() != "" {
		if s := p.statementOrError(); s != nil {
			stmts = append(stmts, s)
		}
	}
	file := &ast.File{Stmts: stmts}
	if len(toks) > 0 {
		file.S = diag.Between(toks[0].Span, toks[len(toks)-1].Span)
	}
	return file, p.diags
}

// ---- token cursor ----

func (p *parser) at(k int) (syntax.Token, bool) {
	i := p.i + k
	if i < 0 || i >= len(p.toks) || i >= p.limit {
		return syntax.Token{}, false
	}
	return p.toks[i], true
}

func (p *parser) peek() string {
	if t, ok := p.at(0); ok {
		return t.Text
	}
	return ""
}

// ahead reports whether the token after the current one is s, the legacy
// exprAhead.
func (p *parser) ahead(s string) bool { return p.peekAt(1) == s }

func (p *parser) peekAt(k int) string {
	if t, ok := p.at(k); ok {
		return t.Text
	}
	return ""
}

func (p *parser) next() syntax.Token {
	t, ok := p.at(0)
	if !ok {
		p.failf(p.eofSpan(), "unexpected EOF")
	}
	p.i++
	return t
}

func (p *parser) eat(s string) bool {
	if p.peek() != s {
		return false
	}
	p.i++
	return true
}

func (p *parser) eatTok(s string) (syntax.Token, bool) {
	if p.peek() != s {
		return syntax.Token{}, false
	}
	t := p.toks[p.i]
	p.i++
	return t, true
}

func (p *parser) need(s string) syntax.Token {
	if p.peek() != s {
		p.failf(p.cur(), "expected %q, got %q", s, p.peek())
	}
	t := p.toks[p.i]
	p.i++
	return t
}

// cur is the span of the offending token, or the end of the stream.
func (p *parser) cur() diag.Span {
	if t, ok := p.at(0); ok {
		return t.Span
	}
	return p.eofSpan()
}

// prev is the span of the last consumed token.
func (p *parser) prev() diag.Span {
	if p.i-1 >= 0 && p.i-1 < len(p.toks) {
		return p.toks[p.i-1].Span
	}
	return diag.Span{}
}

func (p *parser) eofSpan() diag.Span {
	if len(p.toks) == 0 {
		return diag.Span{}
	}
	last := p.toks[len(p.toks)-1].Span
	return diag.Span{Start: last.End, End: last.End, StartByte: last.EndByte, EndByte: last.EndByte}
}

// spanOf covers the tokens from index start to index end, both inclusive.
func (p *parser) spanOf(start, end int) diag.Span {
	if len(p.toks) == 0 {
		return diag.Span{}
	}
	if start < 0 {
		start = 0
	}
	if start >= len(p.toks) {
		start = len(p.toks) - 1
	}
	if end < start {
		end = start
	}
	if end >= len(p.toks) {
		end = len(p.toks) - 1
	}
	return diag.Between(p.toks[start].Span, p.toks[end].Span)
}

// spanFrom covers the tokens from index start to the last consumed one.
func (p *parser) spanFrom(start int) diag.Span { return p.spanOf(start, p.i-1) }

func (p *parser) failf(span diag.Span, format string, args ...any) {
	panic(&parseError{code: diag.CodeSyntax, msg: fmt.Sprintf(format, args...), span: span})
}

func (p *parser) failCode(code string, span diag.Span, format string, args ...any) {
	panic(&parseError{code: code, msg: fmt.Sprintf(format, args...), span: span})
}

// ---- token classes ----

// exprID is the legacy identifier test for expression positions.
func exprID(s string) bool {
	return s != "" && s != "INDENT" && s != "DEDENT" &&
		(s[0] == '$' || s[0] == '_' || 'a' <= s[0] && s[0] <= 'z' || 'A' <= s[0] && s[0] <= 'Z')
}

// matchID is the legacy identifier test for pattern positions.
func matchID(s string) bool {
	return s != "" && (s[0] == '_' || s[0] >= 'a' && s[0] <= 'z' || s[0] >= 'A' && s[0] <= 'Z')
}

// nameLike accepts every token that can name a module or one of its members.
// Whether the name is spelled with the right case is a semantic question.
func nameLike(s string) bool {
	return s != "" && (s[0] == '_' || s[0] == '$' || 'a' <= s[0] && s[0] <= 'z' || 'A' <= s[0] && s[0] <= 'Z')
}

// ---- statements ----

// statementOrError parses one statement and turns a failure into a diagnostic
// plus an ErrorStmt placeholder. It is the only place that recovers.
func (p *parser) statementOrError() ast.Stmt {
	start := p.i
	var stmt ast.Stmt
	var err *parseError
	func() {
		defer func() {
			r := recover()
			if r == nil {
				return
			}
			pe, ok := r.(*parseError)
			if !ok {
				pe = &parseError{
					code: diag.CodeSyntax,
					msg:  fmt.Sprintf("internal parser error: %v", r),
					span: p.cur(),
				}
			}
			err = pe
		}()
		stmt = p.statement()
	}()
	if err == nil {
		return stmt
	}
	p.diags = append(p.diags, diag.Errorf(p.src, err.span, err.code, "%s", err.msg))
	span := p.spanOf(start, p.i-1)
	p.skipStatement(start)
	return &ast.ErrorStmt{StmtBase: ast.StmtAt(span), Code: diag.CodeSyntax, Message: err.msg}
}

// skipStatement resumes after a failed statement: it drops the rest of the
// logical line and the blocks that belong to the statement. start is the first
// token of the failed statement, so that a newline the statement already
// consumed does not swallow the line after it.
func (p *parser) skipStatement(start int) {
	p.limit = len(p.toks)
	// Blocks the failed statement opened and did not close: it left the
	// parser inside them, and they belong to the statement.
	open := 0
	for i := start; i < p.i && i < len(p.toks); i++ {
		switch p.toks[i].Text {
		case "INDENT":
			open++
		case "DEDENT":
			open--
		}
	}
	if open < 0 {
		open = 0
	}
	if p.i <= start || p.toks[p.i-1].Text != "\n" {
		for p.i < len(p.toks) && p.toks[p.i].Text != "\n" {
			p.i++
		}
		if p.i < len(p.toks) {
			p.i++
		}
	}
	if open > 0 {
		for open > 0 && p.i < len(p.toks) {
			switch p.toks[p.i].Text {
			case "INDENT":
				open++
			case "DEDENT":
				open--
			}
			p.i++
		}
		return
	}
	if p.i < len(p.toks) && p.toks[p.i].Text == "INDENT" {
		depth := 0
		for p.i < len(p.toks) {
			switch p.toks[p.i].Text {
			case "INDENT":
				depth++
			case "DEDENT":
				depth--
			}
			p.i++
			if depth == 0 {
				break
			}
		}
	}
}

// statement dispatches in the order of the legacy statement().
func (p *parser) statement() ast.Stmt {
	start := p.i
	p.trailingBlockExpr = false
	switch p.peek() {
	case "actor":
		if exprID(p.peekAt(1)) {
			p.next()
			return p.actorDecl(start)
		}
	case "effect":
		if exprID(p.peekAt(1)) {
			p.next()
			return p.effectDecl(start)
		}
	case "mod":
		p.next()
		return p.modDecl(start)
	case "use":
		p.next()
		return p.useDecl(start)
	case "end", "try", "catch":
		p.failCode(diag.CodeUnsupportedKeyword, p.cur(), "unsupported keyword %q", p.peek())
	case "macro":
		if p.macroDecl() {
			return nil
		}
	case "typedef":
		p.next()
		return p.typeAlias(start)
	}
	if p.peek() == "go" && !p.ahead(":=") && !p.ahead("=") && !p.ahead(":") {
		p.failf(p.cur(), "`go` goroutine syntax was removed; use actors and spawn")
	}
	if p.peek() == "select" && p.ahead(":") {
		p.failf(p.cur(), "`select` channel syntax was removed; use actors and message patterns")
	}
	if s, ok := p.control(start); ok {
		return s
	}
	ds := p.decorators()
	if p.peek() == "fun" || p.peek() == "op" {
		return p.function(start, ds)
	}
	s := p.simple(false, ds, start)
	if p.trailingBlockExpr {
		p.trailingBlockExpr = false
	} else {
		p.need("\n")
	}
	return s
}

// decorators reads @name and @name(args), each optionally followed by a
// newline token.
func (p *parser) decorators() []ast.Expr {
	var ds []ast.Expr
	for strings.HasPrefix(p.peek(), "@") {
		tok := p.next()
		name := &ast.Ident{ExprBase: ast.ExprAt(tok.Span), Name: tok.Text[1:]}
		var d ast.Expr = name
		if p.peek() == "(" {
			args := p.callArgs()
			d = &ast.Call{ExprBase: ast.ExprAt(diag.Between(tok.Span, p.prev())), Fn: name, Args: args}
		}
		ds = append(ds, d)
		p.eat("\n")
	}
	return ds
}

// block is a newline, an INDENT, statements and a DEDENT.
func (p *parser) block() []ast.Stmt {
	p.need("\n")
	p.need("INDENT")
	var stmts []ast.Stmt
	for !p.eat("DEDENT") {
		if p.peek() == "" {
			p.failf(p.eofSpan(), "unexpected EOF")
		}
		if s := p.statementOrError(); s != nil {
			stmts = append(stmts, s)
		}
	}
	return stmts
}

// controlBlock is a colon and an indented block.
func (p *parser) controlBlock() []ast.Stmt {
	p.need(":")
	return p.block()
}

// simple is the legacy simple(): the statements that are neither control flow
// nor declarations of functions.
func (p *parser) simple(closure bool, ds []ast.Expr, start int) ast.Stmt {
	if len(ds) > 0 && !p.ahead(":=") {
		p.failf(p.cur(), "expected decorated declaration")
	}
	switch p.peek() {
	case "return", "yield":
		tok := p.next()
		var v ast.Expr
		if s := p.peek(); s != "\n" && s != ";" && s != "}" {
			v = p.expr()
		}
		span := p.spanFrom(start)
		if tok.Text == "yield" {
			return &ast.Yield{StmtBase: ast.StmtAt(span), Value: v}
		}
		return &ast.Return{StmtBase: ast.StmtAt(span), Value: v}
	case "go":
		p.failf(p.cur(), "`go` goroutine syntax was removed; use actors and spawn")
	}
	if s, ok := p.sendStmt(start); ok {
		return s
	}
	id := p.peek()
	ident := exprID(id) || strings.HasPrefix(id, "$")
	if ident && (p.ahead(":=") || p.ahead(":")) {
		return p.decl(start, ds)
	}
	switch p.assignment() {
	case ":=":
		pat := p.pattern(true)
		p.need(":=")
		v := p.expr()
		return &ast.Destructure{StmtBase: ast.StmtAt(p.spanFrom(start)), Pattern: pat, Value: v}
	case "=":
		return p.assign(start)
	}
	v := p.expr()
	return &ast.ExprStmt{
		StmtBase:       ast.StmtAt(p.spanFrom(start)),
		X:              v,
		ImplicitReturn: closure && p.peek() == "}",
	}
}

// decl reads name := value, name:Type = value and name:Type = {...}.
func (p *parser) decl(start int, ds []ast.Expr) ast.Stmt {
	nameTok := p.next()
	var typ string
	var typSpan diag.Span
	if p.eat(":") {
		typ, typSpan = p.annotation()
		p.need("=")
	} else {
		p.need(":=")
	}
	var v ast.Expr
	if typ != "" && p.peek() == "{" {
		open := p.next()
		v = p.exprMap(typeexpr.Parse(typ).Name, open.Span)
	} else {
		v = p.expr()
	}
	return &ast.Decl{
		StmtBase:   ast.StmtAt(p.spanFrom(start)),
		Name:       nameTok.Text,
		NameSpan:   nameTok.Span,
		Type:       typ,
		TypeSpan:   typSpan,
		Value:      v,
		Decorators: ds,
	}
}

// assign reads target = value where the target is a name followed by any
// chain of [key] and .field steps.
func (p *parser) assign(start int) ast.Stmt {
	id := p.peek()
	if !exprID(id) && !strings.HasPrefix(id, "$") {
		p.failf(p.cur(), "expected assignment target")
	}
	nameTok := p.next()
	target := ast.Target(&ast.TIdent{TargetBase: ast.TargetAt(nameTok.Span), Name: id})
	for p.peek() == "[" || p.peek() == "." {
		var step ast.Target
		if p.peek() == "." {
			dot := p.next()
			field := p.matchNameTok()
			step = &ast.TField{
				TargetBase: ast.TargetAt(diag.Between(dot.Span, field.Span)),
				Recv:       target,
				Name:       field.Text,
			}
		} else {
			open := p.next()
			key := p.expr()
			closing := p.need("]")
			step = &ast.TIndex{
				TargetBase: ast.TargetAt(diag.Between(open.Span, closing.Span)),
				Recv:       target,
				Key:        key,
			}
		}
		if p.eat("=") {
			v := p.expr()
			return &ast.Assign{StmtBase: ast.StmtAt(p.spanFrom(start)), Target: step, Value: v}
		}
		target = step
	}
	p.need("=")
	v := p.expr()
	return &ast.Assign{StmtBase: ast.StmtAt(p.spanFrom(start)), Target: target, Value: v}
}

// assignment looks ahead for the = or := that makes the statement an
// assignment, without parsing the target.
func (p *parser) assignment() string {
	depth := 0
	for i := p.i; i < len(p.toks) && i < p.limit; i++ {
		switch p.toks[i].Text {
		case "(", "[", "{":
			depth++
		case ")", "]", "}":
			depth--
			if depth < 0 {
				return ""
			}
		case "\n", ";":
			return ""
		case "=", ":=":
			if depth == 0 {
				return p.toks[i].Text
			}
		case "|":
			if depth == 0 {
				return ""
			}
		}
	}
	return ""
}

// sendStmt reports whether the statement is an actor message send target <- value
// and parses it when it is.
func (p *parser) sendStmt(start int) (ast.Stmt, bool) {
	depth := 0
	for i := p.i; i < len(p.toks) && i < p.limit; i++ {
		switch p.toks[i].Text {
		case "(", "[", "{":
			depth++
		case ")", "]", "}":
			depth--
			if depth < 0 {
				return nil, false
			}
		case "\n", ";":
			return nil, false
		case "=", ":=":
			if depth == 0 {
				return nil, false
			}
		case "<-":
			if depth != 0 {
				continue
			}
			if i == p.i {
				return nil, false
			}
			prev := p.toks[i-1].Text
			if exprPrec(prev) != 0 || prev == "not" || prev == "!" {
				continue
			}
			ch := p.expr()
			p.need("<-")
			v := p.expr()
			return &ast.Send{StmtBase: ast.StmtAt(p.spanFrom(start)), Ch: ch, Value: v}, true
		}
	}
	return nil, false
}
