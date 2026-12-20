package compiler

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"

	"simp/internal/luaruntime"
	"simp/internal/prelude"
	"simp/internal/syntax"
	"simp/internal/typeexpr"
)

var cIdentifier = regexp.MustCompile(`^[a-zA-Z_][a-zA-Z_0-9]*$`)

type parser struct {
	t                       []string
	i, serial, loops, depth int
	out                     *strings.Builder
	valueResult             string
	blockExprEnd            bool
	wrappers                *[]defaultClause
	loopTargets             []string
	aliases                 map[string]typeexpr.Alias
	typeVars                map[string]bool
	scopes                  []map[string]string
	modules                 map[string]map[string]string
	module, result          string
	generics                []string
	generator               bool
	labels                  map[string]string
	docs                    map[int]string
	foreign                 map[string]bool
	cnames                  []string
	actorStates             map[string]bool
}

// Compile turns one source unit into Lua with the runtime. Programs that call
// C functions need the build entry points, which add the FFI or C API bridge.
func Compile(src string) (string, error) {
	code, names, err := CompileUnit(src)
	if err != nil {
		return "", err
	}
	if len(names) > 0 {
		return "", fmt.Errorf("C calls need the build entry points: use cinter.CompileJIT or simp build")
	}
	return WithRuntime("", code), nil
}

// CompileUnit reports which C functions the program calls so the build can
// read their signatures instead of requiring a hand-written cdef.
func CompileUnit(src string) (code string, cnames []string, err error) {
	p := newParser()
	code, err = p.unit(src)
	return code, p.cnames, err
}

// CompileLinked compiles one package unit of a multi-package program. modules
// and foreign are registries shared by every unit, keyed by the Lua expression
// that holds each module; imports binds dependency aliases to those expressions.
func CompileLinked(src, module string, modules map[string]map[string]string, foreign map[string]bool, imports map[string]string) (code string, cnames []string, err error) {
	p := newParser()
	if modules != nil {
		p.modules = modules
	}
	if foreign != nil {
		p.foreign = foreign
	}
	p.module = module
	for alias, expr := range imports {
		p.scopes[0][alias] = expr
	}
	code, err = p.unit(src)
	return code, p.cnames, err
}

// WithRuntime places the Lua runtime and an optional bridge before generated code.
func WithRuntime(bridge, code string) string {
	return strings.Join(append(luaruntime.Chunks(), patternLua, prelude.Lua(), bridge, code), "\n")
}
func newParser() *parser {
	p := &parser{out: new(strings.Builder), labels: map[string]string{}, modules: map[string]map[string]string{}, foreign: map[string]bool{}, aliases: map[string]typeexpr.Alias{}, typeVars: map[string]bool{}}
	p.push()
	return p
}
func (p *parser) unit(src string) (code string, err error) {
	defer func() {
		if v := recover(); v != nil {
			if msg, ok := v.(string); ok {
				code = ""
				err = fmt.Errorf("simp: %s", msg)
			} else {
				panic(v)
			}
		}
	}()
	src, err = syntax.Expand(src)
	if err != nil {
		return "", err
	}
	p.t, p.docs = syntax.LexWithDocs(src)
	for _, name := range topLevelActorNames(p.t) {
		actorTarget := p.bind(name)
		p.emit("local %s", actorTarget)
	}
	for p.peek() != "" {
		p.statement()
	}
	return p.out.String(), nil
}
func q(s string) string                   { return strconv.Quote(s) }
func (p *parser) fresh() string           { p.serial++; return fmt.Sprintf("v%d", p.serial) }
func (p *parser) emit(f string, a ...any) { fmt.Fprintf(p.out, f+"\n", a...) }
func (p *parser) peek() string {
	if p.i >= len(p.t) {
		return ""
	}
	return p.t[p.i]
}
func (p *parser) next() string {
	s := p.peek()
	if s == "" {
		p.fail("unexpected EOF")
	}
	p.i++
	return s
}
func (p *parser) eat(s string) bool {
	if p.peek() != s {
		return false
	}
	p.i++
	return true
}
func (p *parser) need(s string) {
	if !p.eat(s) {
		p.fail("expected %q, got %q", s, p.peek())
	}
}
func (p *parser) fail(f string, a ...any) {
	line := 1
	for _, t := range p.t[:p.i] {
		if t == "\n" {
			line++
		}
	}
	panic(fmt.Sprintf("logical line %d: %s", line, fmt.Sprintf(f, a...)))
}
func (p *parser) fragment(src string) string {
	t, i := p.t, p.i
	p.t, p.i = syntax.Lex(strings.TrimSpace(src)), 0
	v := p.expr()
	p.need("\n")
	if p.peek() != "" {
		p.fail("extra tokens in interpolation")
	}
	p.t, p.i = t, i
	return v
}
func (p *parser) propagate(v string) string {
	if p.depth == 0 {
		p.fail("? outside function")
	}
	return "R.propagate(" + v + ")"
}
func (p *parser) block() {
	p.need("\n")
	p.need("INDENT")
	for !p.eat("DEDENT") {
		p.statement()
	}
}
func (p *parser) decorators() (ds []string) {
	for strings.HasPrefix(p.peek(), "@") {
		v := p.name(p.next()[1:])
		if p.peek() == "(" {
			v = exprCall("R.call("+v, p.args())
		}
		ds = append(ds, v)
		p.eat("\n")
	}
	return
}
func (p *parser) statement() {
	p.blockExprEnd = false
	switch p.peek() {
	case "mod":
		p.next()
		p.modDecl()
		return
	case "use":
		p.next()
		p.useDecl()
		return
	case "typedef":
		p.next()
		p.typeAlias()
		return
	case "actor":
		if p.i+1 < len(p.t) && exprID(p.t[p.i+1]) {
			p.next()
			p.actorDecl()
			return
		}
	case "effect":
		if p.i+1 < len(p.t) && exprID(p.t[p.i+1]) {
			p.next()
			p.effectDecl()
			return
		}
	case "end", "try", "catch":
		p.fail("unsupported keyword %q", p.peek())
	}
	if p.peek() == "go" && !p.exprAhead(":=") && !p.exprAhead("=") && !p.exprAhead(":") {
		p.fail("`go` goroutine syntax was removed; use actors and spawn")
	}
	if p.peek() == "select" && p.exprAhead(":") {
		p.fail("`select` channel syntax was removed; use actors and message patterns")
	}
	if p.control() {
		return
	}
	ds := p.decorators()
	if p.peek() == "fun" || p.peek() == "op" {
		p.function(ds)
		return
	}
	p.simple(false, ds)
	if p.blockExprEnd {
		p.blockExprEnd = false
	} else {
		p.need("\n")
	}
}
func (p *parser) assignment() string {
	depth := 0
	for _, s := range p.t[p.i:] {
		switch s {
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
				return s
			}
		case "|":
			if depth == 0 {
				return ""
			}
		}
	}
	return ""
}
func (p *parser) simple(closure bool, ds []string) {
	if len(ds) > 0 && !p.exprAhead(":=") {
		p.fail("expected decorated declaration")
	}
	switch p.peek() {
	case "return", "yield":
		if p.depth == 0 {
			p.fail("%s outside function", p.peek())
		}
		op := p.next()
		v := "R.None"
		if s := p.peek(); s != "\n" && s != ";" && s != "}" {
			v = p.expr()
		}
		if op == "yield" {
			p.generator = true
			p.emit("emitValue(%s)", v)
		} else {
			if p.result != "" {
				v = "R.typed(" + v + "," + q(typeexpr.Encode(p.result, p.generics)) + ",G," + q(p.result) + ")"
			}
			p.emit("do return %s end", v)
		}
		return
	}
	if p.sendStmt() {
		return
	}
	id := p.peek()
	ident := exprID(id) || strings.HasPrefix(id, "$")
	if ident && (p.exprAhead(":=") || p.exprAhead(":")) {
		p.next()
		typ := ""
		if p.eat(":") {
			typ = p.annotation()
			p.need("=")
		} else {
			p.need(":=")
		}
		var v string
		if typ != "" && p.eat("{") {
			v = p.exprMap(typeexpr.Parse(typ).Name)
		} else {
			v = p.expr()
		}
		if typ != "" {
			v = "R.typed(" + v + "," + q(typeexpr.Encode(typ, p.generics)) + ",nil," + q(typ) + ")"
		}
		for i := len(ds) - 1; i >= 0; i-- {
			v = "R.call(" + ds[i] + "," + v + ")"
		}
		p.emit("local %s = %s", p.bind(id), v)
		p.export(id)
		return
	}
	switch p.assignment() {
	case ":=":
		tmp := p.fresh()
		p.push()
		cond, bindings := p.pattern(tmp, true)
		scope := p.scopes[len(p.scopes)-1]
		p.pop()
		p.need(":=")
		p.emit("local %s = %s", tmp, p.expr())
		p.emit("assert(%s,'destructuring failed')\n%s", cond, bindings)
		for k, v := range scope {
			p.scopes[len(p.scopes)-1][k] = v
			p.export(k)
		}
		return
	case "=":
		if !ident {
			p.fail("expected assignment target")
		}
		p.next()
		if p.isActorState(id) && p.peek() != "[" && p.peek() != "." {
			p.need("=")
			p.emit("R.set(_state,R.atom(%s),%s)", q(id), p.expr())
			return
		}
		target := p.name(id)
		if strings.HasPrefix(target, "R[") || strings.HasPrefix(target, "P[") {
			p.fail("undeclared variable %q; declare with :=", id)
		}
		for p.peek() == "[" || p.peek() == "." {
			var k string
			if p.eat(".") {
				k = "R.atom(" + q(p.matchName()) + ")"
			} else {
				p.need("[")
				k = p.expr()
				p.need("]")
			}
			if p.eat("=") {
				p.emit("R.set(%s,%s,%s)", target, k, p.expr())
				return
			}
			target = "R.get(" + target + "," + k + ")"
		}
		p.need("=")
		p.emit("%s = R.assign(%s,%s)", target, target, p.expr())
		p.export(id)
		return
	}
	v := p.expr()
	if closure && p.peek() == "}" {
		p.emit("return %s", v)
	} else if p.valueResult != "" {
		p.emit("%s = %s", p.valueResult, v)
	} else if strings.HasPrefix(v, "R.call(") || strings.HasPrefix(v, "R.dot(") {
		p.emit("%s", v)
	} else if id != "_" {
		p.emit("do local unused = %s end", v)
	}
}
