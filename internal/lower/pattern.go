package lower

import (
	"fmt"
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/typeexpr"
)

// pnode is one node of a pattern with its keys and literals already lowered,
// which mirrors the order the legacy emitter parses them in: a pattern is read
// before its condition is built, so the expressions a pattern carries are
// evaluated before any of its bindings are named.
type pnode struct {
	kind, name, typ string
	keys            []string
	children        []pnode
	rest            *pnode
}

// patternNode lowers the expressions a pattern carries, in source order.
func (l *lowerer) patternNode(p ast.Pattern) pnode {
	switch p := p.(type) {
	case *ast.PWild:
		return pnode{kind: "var", name: "_"}
	case *ast.PVar:
		return pnode{kind: "var", name: p.Name, typ: p.Type}
	case *ast.PLit:
		return pnode{kind: "literal", name: l.expr(p.Value)}
	case *ast.PSeq:
		n := pnode{kind: "seq", name: p.Kind, typ: p.Type}
		for _, c := range p.Items {
			n.children = append(n.children, l.patternNode(c))
		}
		if p.Rest != nil {
			rest := l.patternNode(p.Rest)
			n.rest = &rest
		}
		return n
	case *ast.PPrefix:
		n := pnode{kind: "prefix", name: l.expr(p.Prefix), typ: p.Type}
		if p.Rest != nil {
			rest := l.patternNode(p.Rest)
			n.rest = &rest
		}
		return n
	case *ast.PTag:
		n := pnode{kind: "tag", name: p.Name, typ: p.Type}
		for _, c := range p.Items {
			n.children = append(n.children, l.patternNode(c))
		}
		return n
	case *ast.PMap:
		// The tree keeps one field for both the Name%{...} spelling of a map
		// pattern and the annotation a parameter list gives it, while the
		// legacy emitter checks both. The name is read back from the source.
		name := l.mapPatternName(p.Span())
		typ := p.Type
		if name != "" && typ == name {
			typ = ""
		}
		n := pnode{kind: "map", name: name, typ: typ}
		for i, key := range p.Keys {
			n.keys = append(n.keys, l.expr(key))
			if i < len(p.Items) {
				n.children = append(n.children, l.patternNode(p.Items[i]))
			}
		}
		return n
	}
	return pnode{kind: "literal", name: "nil"}
}

// mapPatternName returns the type name of a Name%{...} map pattern, which is
// empty for an anonymous one. An annotation in a parameter list replaces the
// field the tree keeps, so the spelling is read from the source.
func (l *lowerer) mapPatternName(span diag.Span) string {
	if l.src == nil || span.StartByte < 0 || span.EndByte > len(l.src.Text) || span.StartByte > span.EndByte {
		return ""
	}
	text := l.src.Text[span.StartByte:span.EndByte]
	open := strings.IndexByte(text, '{')
	if open < 0 {
		return ""
	}
	head := strings.TrimSpace(text[:open])
	if !strings.HasSuffix(head, "%") {
		return ""
	}
	name := strings.TrimSpace(strings.TrimSuffix(head, "%"))
	if !matchID(name) {
		return ""
	}
	return name
}

// matchCode collects the condition and the bindings of a pattern.
type matchCode struct {
	checks []string
	seen   map[string]string
	locals strings.Builder
	// order lists the names bound by the pattern, in first-binding order.
	order []string
}

func (m *matchCode) check(format string, args ...any) {
	m.checks = append(m.checks, fmt.Sprintf(format, args...))
}

func (m *matchCode) emit(l *lowerer, n pnode, v string) {
	if n.typ != "" {
		m.check("R.patternTyped(%s,%s,G)", v, q(typeexpr.Encode(n.typ, l.generics)))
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
		m.order = append(m.order, n.name)
		fmt.Fprintf(&m.locals, "local %s = %s\n", l.bind(n.name), v)
	case "literal":
		m.check("R.eq(%s,%s)", v, n.name)
	case "map":
		m.check("R.patternMap(%s,%s)", v, q(n.name))
		for i, c := range n.children {
			field := fmt.Sprintf("R.get(%s,%s)", v, n.keys[i])
			m.check("%s ~= nil", field)
			m.emit(l, c, field)
		}
	case "prefix":
		m.check("R.patternPrefix(%s,%s)", v, n.name)
		if n.rest != nil {
			m.emit(l, *n.rest, fmt.Sprintf("R.patternAfter(%s,%s)", v, n.name))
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
			m.emit(l, c, fmt.Sprintf("R.get(%s,%d)", v, i))
		}
		if n.rest != nil {
			m.emit(l, *n.rest, fmt.Sprintf("R.patternRest(%s,%d)", v, len(n.children)))
		}
	}
}

func (m *matchCode) result() (string, string) {
	if len(m.checks) == 0 {
		return "true", m.locals.String()
	}
	return strings.Join(m.checks, " and "), m.locals.String()
}

// pattern lowers a pattern against a value expression. It returns the
// condition, the bindings and the names the pattern bound.
func (l *lowerer) pattern(p ast.Pattern, value string) (condition, bindings string, order []string) {
	n := l.patternNode(p)
	m := &matchCode{seen: map[string]string{}}
	m.emit(l, n, value)
	condition, bindings = m.result()
	return condition, bindings, m.order
}

// params lowers a parameter list into the condition and the bindings of a
// clause.
func (l *lowerer) params(ps *ast.Params) (condition, bindings string) {
	nodes := make([]pnode, 0, len(ps.Items))
	for _, it := range ps.Items {
		nodes = append(nodes, l.patternNode(it))
	}
	var rest, kw *pnode
	if ps.Rest != nil {
		n := l.patternNode(ps.Rest)
		rest = &n
	}
	if ps.Kw != nil {
		n := l.patternNode(ps.Kw)
		kw = &n
	}
	m := &matchCode{seen: map[string]string{}}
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
		m.emit(l, n, fmt.Sprintf("R.patternArg(A,K,%d,%s)", i, names[i]))
	}
	if rest != nil {
		m.emit(l, *rest, fmt.Sprintf("R.patternRest(A,%d)", len(nodes)))
	}
	if kw != nil {
		m.emit(l, *kw, "R.patternKeys(K,"+spec+")")
	}
	condition, bindings = m.result()
	return condition, bindings
}
