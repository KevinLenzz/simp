package compiler

import (
	"fmt"
	"strings"

	"simp/internal/typeexpr"
)

type matchNode struct {
	kind, name, typ string
	keys            []string
	children        []matchNode
	rest            *matchNode
}

func matchID(s string) bool {
	return s != "" && (s[0] == '_' || s[0] >= 'a' && s[0] <= 'z' || s[0] >= 'A' && s[0] <= 'Z')
}

func (p *parser) matchName() string {
	if !matchID(p.peek()) {
		p.fail("expected pattern name, got %q", p.peek())
	}
	return p.next()
}

func (p *parser) matchLiteral() string {
	s := p.peek()
	switch {
	case strings.HasPrefix(s, "@"):
		return "R.atom(" + q(p.next()[1:]) + ")"
	case s == "None":
		p.next()
		return "R.None"
	case s == "true" || s == "false" || s == "True" || s == "False" || s == "nil":
		return strings.ToLower(p.next())
	case s != "" && (strings.ContainsRune("0123456789-+\"`", rune(s[0]))):
		// Keep the expression parser from treating a closing lambda bar as bitwise OR.
		end := p.i + 1
		if s == "-" || s == "+" {
			if end >= len(p.t) || p.t[end] == "" || p.t[end][0] < '0' || p.t[end][0] > '9' {
				p.fail("expected number after %s", s)
			}
			end++
		}
		tokens := p.t
		p.t = tokens[:end]
		defer func() { p.t = tokens }()
		return p.expr()
	}
	p.fail("expected pattern literal, got %q", s)
	return ""
}

func (p *parser) matchNode() matchNode {
	s := p.peek()
	var n matchNode
	close := ""
	switch {
	case p.eat("["):
		n.kind, n.name, close = "seq", "List", "]"
	case p.eat("("):
		n.kind, n.name, close = "seq", "Tuple", ")"
	case p.eat("{"):
		n.kind, close = "map", "}"
	case p.eat("^"):
		return matchNode{kind: "literal", name: p.name(p.matchName())}
	case strings.HasPrefix(s, "$"):
		return matchNode{kind: "literal", name: p.name(p.next()[1:])}
	case strings.HasPrefix(s, "@"):
		name := p.next()[1:]
		if p.eat("(") {
			n.kind, n.name, close = "tag", name, ")"
		} else {
			return matchNode{kind: "literal", name: "R.atom(" + q(name) + ")"}
		}
	case !matchID(s) || s == "true" || s == "false" || s == "True" || s == "False" || s == "nil" || s == "None":
		lit := p.matchLiteral()
		if p.peek() == "<>" || p.peek() == "+" || p.peek() == ".." {
			op := p.next()
			if !plainStringToken(s) {
				p.fail("string prefix pattern requires a string literal without interpolation before %s", op)
			}
			rest := p.matchNode()
			return matchNode{kind: "prefix", name: lit, rest: &rest}
		}
		return matchNode{kind: "literal", name: lit}
	default:
		n.name = p.next()
		switch {
		case p.eat("("):
			n.kind, close = "tag", ")"
		case p.eat("%"):
			p.need("{")
			n.kind, close = "map", "}"
		default:
			n.kind = "var"
			return n
		}
	}
	for {
		if n.kind == "seq" && n.name == "List" && p.eat("|") {
			if len(n.children) == 0 {
				p.fail("list tail needs an element before |")
			}
			rest := p.matchNode()
			n.rest = &rest
			p.need(close)
			break
		}
		if p.eat(close) {
			break
		}
		var child matchNode
		if n.kind == "map" {
			key := p.peek()
			if matchID(key) || strings.HasPrefix(key, "@") {
				key = strings.TrimPrefix(p.next(), "@")
				n.keys = append(n.keys, "R.atom("+q(key)+")")
				if p.eat(":") || p.eat("=") || p.eat("=>") {
					child = p.matchNode()
				} else {
					child = matchNode{kind: "var", name: key}
				}
			} else {
				if p.eat("[") {
					n.keys = append(n.keys, p.expr())
					p.need("]")
				} else {
					n.keys = append(n.keys, p.matchLiteral())
				}
				if !p.eat("=>") {
					p.need(":")
				}
				child = p.matchNode()
			}
		} else {
			child = p.matchNode()
		}
		n.children = append(n.children, child)
		if p.eat("|") {
			if n.kind != "seq" || n.name != "List" {
				p.fail("only list patterns can have a | tail")
			}
			rest := p.matchNode()
			n.rest = &rest
			p.need(close)
			break
		}
		if p.eat(close) {
			break
		}
		if p.eat(",") {
			if p.peek() == "|" {
				p.fail("list tail needs an element before |")
			}
			continue
		}
		if !p.eat(",") {
			p.need(close)
			break
		}
	}
	return n
}

type matchCode struct {
	checks []string
	seen   map[string]string
	locals strings.Builder
}

func (m *matchCode) check(format string, args ...any) {
	m.checks = append(m.checks, fmt.Sprintf(format, args...))
}

func (m *matchCode) emit(p *parser, n matchNode, v string) {
	if n.typ != "" {
		m.check("R.patternTyped(%s,%s,G)", v, q(typeexpr.Encode(n.typ, p.generics)))
	}
	switch n.kind {
	case "var":
		if n.name == "_" {
			return
		}
		if prev, ok := m.seen[n.name]; ok {
			m.check("R.eq(%s,%s)", v, prev)
			return
		}
		m.seen[n.name] = v
		fmt.Fprintf(&m.locals, "local %s = %s\n", p.bind(n.name), v)
	case "literal":
		m.check("R.eq(%s,%s)", v, n.name)
	case "map":
		m.check("R.patternMap(%s,%s)", v, q(n.name))
		for i, c := range n.children {
			field := fmt.Sprintf("R.get(%s,%s)", v, n.keys[i])
			m.check("%s ~= nil", field)
			m.emit(p, c, field)
		}
	case "prefix":
		m.check("R.patternPrefix(%s,%s)", v, n.name)
		if n.rest != nil {
			m.emit(p, *n.rest, fmt.Sprintf("R.patternAfter(%s,%s)", v, n.name))
		}
	case "seq", "tag":
		if n.rest != nil {
			m.check("R.patternList(%s,%d)", v, len(n.children))
			m.check("R.patternShape(%s,false)", v)
		} else {
			m.check("R.is(%s,%s,%d)", v, q(n.name), len(n.children))
			m.check("R.patternShape(%s,%t)", v, n.kind == "tag")
		}
		for i, c := range n.children {
			m.emit(p, c, fmt.Sprintf("R.get(%s,%d)", v, i))
		}
		if n.rest != nil {
			m.emit(p, *n.rest, fmt.Sprintf("R.patternRest(%s,%d)", v, len(n.children)))
		}
	}
}

func plainStringToken(s string) bool {
	if strings.HasPrefix(s, "`") {
		return true
	}
	if !strings.HasPrefix(s, `"`) {
		return false
	}
	width := 1
	if strings.HasPrefix(s, `"""`) {
		width = 3
	}
	end := len(s) - width
	for i := width; i < end; i++ {
		if s[i] == '\\' {
			i++
			continue
		}
		if s[i] == '{' {
			return false
		}
	}
	return true
}

func (m *matchCode) result() (string, string) {
	if len(m.checks) == 0 {
		return "true", m.locals.String()
	}
	return strings.Join(m.checks, " and "), m.locals.String()
}

func (p *parser) pattern(value string, multiple bool) (condition, bindings string) {
	n := p.matchNode()
	if multiple && p.eat(",") {
		n = matchNode{kind: "seq", name: "Tuple", children: []matchNode{n}}
		for {
			n.children = append(n.children, p.matchNode())
			if !p.eat(",") {
				break
			}
		}
	}
	m := matchCode{seen: map[string]string{}}
	m.emit(p, n, value)
	return m.result()
}

type defaultClause struct {
	nodes    []matchNode
	defaults [][]string
	first    int
}

func (p *parser) params(close string) (condition, bindings string, defaults defaultClause) {
	var nodes []matchNode
	var rest, kw *matchNode
	var defaultTokens [][]string
	start := 0
	first := -1
	defaultSeen := false
	for !p.eat(close) {
		if kw != nil {
			p.fail("** parameter must be last")
		}
		if p.peek() == "*" || p.peek() == "**" {
			if defaultSeen {
				p.fail("default parameters cannot be followed by * or **")
			}
			star := p.next()
			n := &matchNode{kind: "var", name: p.matchName()}
			if p.eat(":") {
				n.typ = p.matchAnnotation(close)
			}
			if star == "**" {
				kw = n
			} else if rest != nil {
				p.fail("duplicate * parameter")
			} else {
				rest = n
			}
		} else {
			if rest != nil {
				p.fail("expected ** parameter after * parameter")
			}
			n := p.matchNode()
			nodes = append(nodes, n)
			defaultTokens = append(defaultTokens, nil)
			if p.eat(":") {
				typ := p.matchAnnotation(close)
				for ; start < len(nodes); start++ {
					nodes[start].typ = typ
				}
			}
			if p.eat("\\\\") {
				if close == "|" {
					p.fail("default parameters are only supported on named functions")
				}
				if n.kind != "var" || n.name == "" {
					p.fail("default parameter must be a simple name")
				}
				defaultTokens[len(defaultTokens)-1] = p.captureExprTokens()
				if first < 0 {
					first = len(nodes) - 1
				}
				defaultSeen = true
			} else if defaultSeen {
				p.fail("required parameter cannot follow a default parameter")
			}
		}
		if !p.eat(",") {
			p.need(close)
			break
		}
	}
	if first < 0 {
		first = len(nodes)
		defaultTokens = nil
	}
	condition, bindings = p.emitParams(nodes, rest, kw)
	return condition, bindings, defaultClause{nodes: nodes, defaults: defaultTokens, first: first}
}

func (p *parser) emitParams(nodes []matchNode, rest, kw *matchNode) (string, string) {
	m := matchCode{seen: map[string]string{}}
	names := make([]string, len(nodes))
	for i, n := range nodes {
		names[i] = "false"
		if n.kind == "var" && n.name != "_" {
			names[i] = q(n.name)
		}
	}
	spec := "{" + strings.Join(names, ",") + "}"
	m.check("R.patternArgs(A,K,%s,%t,%t)", spec, rest != nil, kw != nil)
	for i, n := range nodes {
		m.emit(p, n, fmt.Sprintf("R.patternArg(A,K,%d,%s)", i, names[i]))
	}
	if rest != nil {
		m.emit(p, *rest, fmt.Sprintf("R.patternRest(A,%d)", len(nodes)))
	}
	if kw != nil {
		m.emit(p, *kw, "R.patternKeys(K,"+spec+")")
	}
	return m.result()
}

// captureExprTokens consumes an expression while discarding its emitted code.
func (p *parser) captureExprTokens() []string {
	start := p.i
	outer, outerNames := p.out, p.cnames
	var discard strings.Builder
	p.out, p.cnames = &discard, nil
	func() {
		defer func() { p.out, p.cnames = outer, outerNames }()
		p.expr()
	}()
	return append([]string(nil), p.t[start:p.i]...)
}

func (p *parser) exprFromTokens(tokens []string) string {
	oldT, oldI := p.t, p.i
	defer func() { p.t, p.i = oldT, oldI }()
	p.t, p.i = tokens, 0
	v := p.expr()
	if p.peek() != "" {
		p.fail("extra tokens in default value")
	}
	return v
}

func (p *parser) emitDefaultWrappers(clauses []defaultClause, target string) {
	for _, dc := range clauses {
		n := len(dc.nodes)
		for k := dc.first; k < n; k++ {
			p.push()
			cond, bindings := p.emitParams(dc.nodes[:k], nil, nil)
			p.emit("do local G={}\nif %s then\n%s", cond, bindings)
			var args []string
			for i := 0; i < k; i++ {
				name := "false"
				if item := dc.nodes[i]; item.kind == "var" && item.name != "_" {
					name = q(item.name)
				}
				args = append(args, fmt.Sprintf("R.patternArg(A,K,%d,%s)", i, name))
			}
			for j := k; j < n; j++ {
				value := p.exprFromTokens(dc.defaults[j])
				item := dc.nodes[j]
				var local string
				if item.name != "_" {
					local = p.bind(item.name)
				} else {
					local = p.fresh()
				}
				p.emit("local %s = %s", local, value)
				args = append(args, local)
			}
			call := "R.call(" + target
			if len(args) > 0 {
				call += "," + strings.Join(args, ",")
			}
			call += ")"
			p.emit("do return %s end", call)
			p.emit("end end")
			p.pop()
		}
	}
}

func (p *parser) annotation() string { return p.matchAnnotation("") }

func (p *parser) typeAlias() {
	name := p.next()
	if !matchID(name) || name[0] < 'A' || name[0] > 'Z' {
		p.fail("expected uppercase type alias name, got %q", name)
	}
	if _, exists := p.aliases[name]; exists {
		p.fail("duplicate type alias %q", name)
	}
	var params []string
	oldVars := p.typeVars
	vars := map[string]bool{}
	for k, v := range oldVars {
		vars[k] = v
	}
	for strings.HasPrefix(p.peek(), "'") {
		tok := p.next()
		if len(tok) < 2 || !matchID(tok[1:]) {
			p.fail("expected type parameter after apostrophe")
		}
		params = append(params, tok)
		vars[tok[1:]] = true
	}
	p.typeVars = vars
	p.need("=")
	typ := p.annotation()
	p.typeVars = oldVars
	p.need("\n")
	p.aliases[name] = typeexpr.Alias{Params: params, Body: typeexpr.Tokens(typ)}
}

func (p *parser) matchAnnotation(close string) string {
	start := p.i
	for {
		if _, err := typeexpr.Read(p.peek, p.next); err != nil {
			p.fail("%s", err)
		}
		if p.peek() != "|" {
			break
		}
		// A lambda's closing bar is not a union operator.
		if close == "|" {
			if p.i+1 >= len(p.t) {
				break
			}
			s := p.t[p.i+1]
			if !matchID(s) && !strings.HasPrefix(s, "'") {
				break
			}
			anotherBar := false
			for _, tok := range p.t[p.i+1:] {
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
	tokens := append([]string(nil), p.t[start:p.i]...)
	tokens = typeexpr.ExpandTokensVars(tokens, p.aliases, p.typeVars)
	return strings.Join(tokens, "")
}

const patternLua = `
do
-- R.typed asserts on mismatch and can return false on success.
function R.patternTyped(v,t,G)
    local ok = pcall(R.typed,v,t,G)
    return ok
end
function R.patternShape(v,tag)
    return not v.entries and (v.tag==true)==tag
end
function R.patternMap(v,name)
    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))
end
function R.patternList(v,n)
    return R.is(v,'List') and R.len(v)>=n
end
function R.patternPrefix(v,p)
    return type(v)=='string' and v:sub(1,#p)==p
end
function R.patternAfter(v,p)
    return v:sub(#p+1)
end
function R.patternArgs(a,k,names,rest,kw)
    if not rest and #a>#names then return false end
    local used={}
    local count=0
    for i,name in ipairs(names) do
        if i<=#a then
            if name and R.get(k,name)~=nil then return false end
        else
            if not name or used[name] or R.get(k,name)==nil then return false end
            used[name]=true
            count=count+1
        end
    end
    return kw or count==R.len(k)
end
function R.patternArg(a,k,i,name)
    if i<#a then return R.get(a,i) end
    return R.get(k,name)
end
function R.patternRest(a,n)
    local t=R.list()
    for i=n+1,#a do t[#t+1]=a[i] end
    return t
end
function R.patternKeys(k,names)
    local used,t={},R.map('',{})
    for _,name in ipairs(names) do if name then used[name]=true end end
    for _,e in ipairs(k.order) do
        if not used[e.key] then R.set(t,e.key,e.value) end
    end
    return t
end
end
`
