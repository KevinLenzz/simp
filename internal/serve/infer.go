package serve

import (
	"strconv"
	"strings"
	"unicode/utf8"

	"simp/internal/ast"
	"simp/internal/typeexpr"
)

// Types are immutable. The zero value is unknown; keep map fields out of
// display names so recursive records never need to be printed recursively.
type valueType struct {
	name   string
	args   []valueType
	fields map[string]valueType
}

func typ(name string, args ...valueType) valueType { return valueType{name: name, args: args} }
func (t valueType) arg(i int) valueType {
	if i >= 0 && i < len(t.args) {
		return t.args[i]
	}
	return valueType{}
}
func (t valueType) text() string {
	var b strings.Builder
	var write func(valueType)
	write = func(v valueType) {
		if b.Len() > 256 {
			return
		}
		if v.name == "" {
			b.WriteString("Any")
			return
		}
		if v.name != "|" {
			b.WriteString(v.name)
		}
		if len(v.args) == 0 {
			return
		}
		for i, a := range v.args {
			group := v.name != "|" && len(a.args) > 0 && (len(v.args) > 1 || len(a.args) > 1 || a.name == "|")
			if v.name == "|" {
				if i > 0 {
					b.WriteString(" | ")
				}
			} else if !strings.HasPrefix(a.name, "'") {
				b.WriteByte('\'')
			}
			if group {
				b.WriteByte('(')
			}
			write(a)
			if group {
				b.WriteByte(')')
			}
			if b.Len() > 256 {
				return
			}
		}
	}
	if t.name == "" {
		return ""
	}
	write(t)
	if b.Len() > 256 {
		return t.nameOrAny()
	}
	return b.String()
}
func (t valueType) nameOrAny() string {
	if t.name == "|" {
		return "Any"
	}
	return t.name
}

func joinType(a, b valueType) valueType {
	if a.name == "" {
		return b
	}
	if b.name == "" {
		return a
	}
	if a.name == "Any" || b.name == "Any" {
		return typ("Any")
	}
	if a.name == b.name && len(a.args) == 0 && len(b.args) == 0 && a.fields == nil && b.fields == nil {
		return a
	}
	var parts []valueType
	seen := map[string]bool{}
	for _, v := range []valueType{a, b} {
		items := []valueType{v}
		if v.name == "|" {
			items = v.args
		}
		for _, item := range items {
			key := item.text()
			if !seen[key] {
				seen[key] = true
				parts = append(parts, item)
			}
		}
	}
	if len(parts) == 1 {
		return parts[0]
	}
	if len(parts) > 8 {
		return typ("Any")
	}
	return typ("|", parts...)
}

// Parse the nested annotation syntax accepted by the runtime.
func annotation(s string, bindings map[string]valueType) valueType {
	return annotationType(typeexpr.Parse(s), bindings, false)
}

func annotationType(t typeexpr.Type, bindings map[string]valueType, formal bool) valueType {
	if len(t.Keys) > 0 {
		return typ(t.Name + "%{" + strings.Join(t.Keys, ",") + "}")
	}
	n := t.Name
	if _, ok := bindings["'"+n]; ok {
		n = "'" + n
	}
	if v, ok := bindings[n]; ok && !formal {
		return v
	}
	v := typ(n)
	for _, a := range t.Args {
		v.args = append(v.args, annotationType(a, bindings, formal))
	}
	return v
}

type projection struct {
	source ast.Expr
	path   []step
}
type step struct {
	index      int
	field      string
	iterate    bool
	enumerate  bool
	rest       bool
	stringTail bool
}

func (t valueType) element() valueType {
	switch t.name {
	case "Map":
		return typ("Tuple", t.arg(0), t.arg(1))
	case "Str", "Char":
		return typ("Char")
	case "Iterator", "List":
		return t.arg(0)
	}
	return valueType{}
}

// Bind destructuring by symbol identity, including shadowed names.
func (idx *docIndex) project(p ast.Pattern, e ast.Expr, path []step) {
	var items []ast.Pattern
	switch x := p.(type) {
	case *ast.PVar:
		idx.types.sources[idx.byPVar[x]] = projection{e, path}
	case *ast.PSeq:
		items = x.Items
		if x.Rest != nil {
			idx.project(x.Rest, e, append(path[:len(path):len(path)], step{index: len(x.Items), rest: true}))
		}
	case *ast.PPrefix:
		if x.Rest != nil {
			idx.project(x.Rest, e, append(path[:len(path):len(path)], step{stringTail: true}))
		}
	case *ast.PTag:
		items = x.Items
	case *ast.PMap:
		items = x.Items
	}
	for i, item := range items {
		s := step{index: i}
		switch x := p.(type) {
		case *ast.PTag:
			if x.Name == "Err" {
				s.index = 1
			}
		case *ast.PMap:
			if i >= len(x.Keys) {
				continue
			}
			key, ok := x.Keys[i].(*ast.Atom)
			if !ok {
				continue
			}
			s.field = key.Name
		case *ast.PSeq:
			if list, ok := e.(*ast.List); ok && len(path) == 0 && i < len(list.Items) {
				idx.project(item, list.Items[i], nil)
				continue
			}
		}
		idx.project(item, e, append(path[:len(path):len(path)], s))
	}
}

// One set of bindings and context-free answers per workspace revision.
type inference struct {
	refs    map[ast.Expr]*indexSymbol
	vars    map[*ast.PVar]*indexSymbol
	sources map[*indexSymbol]projection
	returns map[ast.Node][]ast.Expr
	memo    map[any]valueType
	labels  map[any]string
	inputs  map[*ast.PVar][]ast.Expr
	params  map[*indexSymbol]*ast.PVar
}

func newInference() *inference {
	return &inference{
		refs: make(map[ast.Expr]*indexSymbol), vars: make(map[*ast.PVar]*indexSymbol),
		sources: make(map[*indexSymbol]projection), returns: make(map[ast.Node][]ast.Expr),
		memo: make(map[any]valueType), labels: make(map[any]string),
		inputs: make(map[*ast.PVar][]ast.Expr), params: make(map[*indexSymbol]*ast.PVar),
	}
}

// Collect evidence without solving it. A callee in another file may not
// have been walked yet, so key this by syntax, not spelling or walk order.
func (in *inference) observe(fn *indexSymbol, recv ast.Expr, args []ast.Arg) {
	if fn == nil {
		return
	}
	if fn.Prelude && (fn.Name == "map" || fn.Name == "filter" || fn.Name == "transform") && len(args) > 0 {
		if recv == nil && len(args) == 2 {
			recv = args[0].Value
		}
		if c, ok := args[len(args)-1].Value.(*ast.Closure); ok && recv != nil && len(c.Params.Items) > 0 {
			if p, ok := c.Params.Items[0].(*ast.PVar); ok {
				in.sources[in.vars[p]] = projection{recv, []step{{iterate: true}}}
			}
		}
	}
	if fn.Prelude || fn.Fun == nil || len(fn.Fun.Clauses) != 1 {
		return
	}
	ps := fn.Fun.Clauses[0].Params
	params := ps.Items
	offset := 0
	if recv != nil {
		offset = 1
	}
	if len(args)+offset < ps.MinArgs() || len(args)+offset > len(params) {
		return
	}
	for _, a := range args {
		if a.Kind != ast.ArgPos {
			return
		}
	}
	for i, item := range params {
		p, ok := item.(*ast.PVar)
		if !ok || p.Type != "" || len(in.inputs[p]) > 64 {
			continue
		}
		if i >= len(args)+offset {
			break
		}
		e := recv
		if i >= offset {
			e = args[i-offset].Value
		}
		in.inputs[p] = append(in.inputs[p], e)
	}
}

// Specializations have private answers. Never reuse id(1)'s parameter
// binding when solving id("text"). Bound work even on branching recursion.
type solver struct {
	*inference
	active map[any]bool
	budget int
	depth  int
	cache  map[any]valueType
	// A truncated dependency is not a reusable answer for a later, shallower query.
	truncated int
}

func (in *inference) solve() *solver {
	return &solver{inference: in, active: make(map[any]bool), budget: 8192, cache: in.memo}
}
func (in *inference) display(sym *indexSymbol) string {
	if sym.TypeText != "" || in == nil {
		return sym.TypeText
	}
	if v, ok := in.labels[sym]; ok {
		return v
	}
	t := in.solve().symbol(sym).text()
	in.labels[sym] = t
	return t
}
func (in *inference) result(cl *ast.Clause) string {
	if v, ok := in.labels[cl]; ok {
		return v
	}
	t := in.solve().body(cl).text()
	in.labels[cl] = t
	return t
}
func (q *solver) answer(key any, compute func() valueType) valueType {
	if v, ok := q.cache[key]; ok {
		return v
	}
	if q.active[key] || q.depth >= 96 || q.budget <= 0 {
		q.truncated++
		return valueType{}
	}
	before := q.truncated
	q.active[key] = true
	q.depth++
	q.budget--
	v := compute()
	q.depth--
	delete(q.active, key)
	if q.budget > 0 && before == q.truncated {
		q.cache[key] = v
	}
	return v
}
func (q *solver) symbol(s *indexSymbol) valueType {
	if s == nil {
		return valueType{}
	}
	return q.answer(s, func() valueType {
		if s.TypeText != "" {
			return annotation(s.TypeText, nil)
		}
		if s.Kind == symBuiltin && s.Name == "None" {
			return typ("Option", valueType{})
		}
		if s.Decl != nil {
			return q.expr(s.Decl.Value)
		}
		if p, ok := q.sources[s]; ok {
			v := q.answer(p.source, func() valueType { return q.expr(p.source) })
			for _, st := range p.path {
				switch {
				case st.rest:
					// The tail of a list has the same list type as the source.
				case st.stringTail:
					if v.name == "Str" || v.name == "Char" {
						v = typ("Str")
					} else {
						v = valueType{}
					}
				case st.enumerate:
					v = typ("Iterator", typ("Tuple", typ("Int"), v.element()))
				case st.iterate:
					v = v.element()
				case st.field != "":
					v = v.fields[st.field]
				case v.name == "List":
					v = v.arg(0)
				default:
					v = v.arg(st.index)
				}
			}
			return v
		}
		if s.Fun != nil {
			return typ("Fn")
		}
		if p := q.params[s]; p != nil {
			if len(q.inputs[p]) > 64 {
				return valueType{}
			}
			var t valueType
			for _, e := range q.inputs[p] {
				t = joinType(t, q.expr(e))
			}
			return t
		}
		return valueType{}
	})
}
func (q *solver) body(owner ast.Node) valueType {
	return q.answer(owner, func() valueType {
		var t valueType
		for _, e := range q.returns[owner] {
			t = joinType(t, q.expr(e))
		}
		return t
	})
}

// breakType joins the value types of breaks that target the current loop.
func (q *solver) breakType(stmts []ast.Stmt) valueType {
	var out valueType
	var walk func([]ast.Stmt)
	walk = func(list []ast.Stmt) {
		for _, st := range list {
			switch s := st.(type) {
			case *ast.Break:
				if s.Label == "" && s.Value != nil {
					out = joinType(out, q.expr(s.Value))
				}
			case *ast.If:
				walk(s.Then)
				for i := range s.Elifs {
					walk(s.Elifs[i].Body)
				}
				walk(s.Else)
			case *ast.Match:
				for i := range s.Arms {
					walk(s.Arms[i].Body)
				}
			case *ast.Labeled:
				walk(s.Body)
			}
		}
	}
	walk(stmts)
	return out
}

// branchType infers the value of an if-expression branch from its last
// expression statement (or explicit return).
func (q *solver) branchType(stmts []ast.Stmt) valueType {
	if len(stmts) == 0 {
		return valueType{}
	}
	switch s := stmts[len(stmts)-1].(type) {
	case *ast.ExprStmt:
		return q.expr(s.X)
	case *ast.Return:
		return q.expr(s.Value)
	}
	return valueType{}
}

func (q *solver) expr(e ast.Expr) valueType {
	if e == nil {
		return valueType{}
	}
	if q.budget <= 0 || q.depth >= 96 {
		q.truncated++
		return valueType{}
	}
	q.budget--
	q.depth++
	defer func() { q.depth-- }()
	switch x := e.(type) {
	case *ast.Number:
		if strings.ContainsAny(x.Text, ".eE") {
			return typ("Decimal")
		}
		return typ("Int")
	case *ast.Str:
		if len(x.Parts) == 1 && x.Parts[0].Expr == nil && utf8.RuneCountInString(x.Parts[0].Text) == 1 {
			return typ("Char")
		}
		return typ("Str")
	case *ast.Bool:
		return typ("Bool")
	case *ast.Atom:
		return typ("Atom")
	case *ast.Ident:
		return q.symbol(q.refs[x])
	case *ast.List:
		var elem valueType
		for _, item := range x.Items {
			if q.budget <= 0 {
				return valueType{}
			}
			elem = joinType(elem, q.expr(item))
		}
		return typ("List", elem)
	case *ast.Tuple:
		var elems []valueType
		for _, item := range x.Items {
			if q.budget <= 0 {
				return valueType{}
			}
			elems = append(elems, q.expr(item))
		}
		return typ("Tuple", elems...)
	case *ast.MapLit:
		var k, v valueType
		fields := map[string]valueType{}
		for _, entry := range x.Entries {
			if q.budget <= 0 {
				return valueType{}
			}
			t := q.expr(entry.Value)
			k = joinType(k, q.expr(entry.Key))
			v = joinType(v, t)
			if key, ok := entry.Key.(*ast.Atom); ok {
				fields[key.Name] = t
			}
		}
		if x.Type != "" {
			return valueType{name: x.Type, fields: fields}
		}
		return valueType{name: "Map", args: []valueType{k, v}, fields: fields}
	case *ast.Field:
		if s := q.refs[x]; s != nil {
			return q.symbol(s)
		}
		return q.expr(x.Recv).fields[x.Name]
	case *ast.Index:
		t := q.expr(x.Recv)
		if key, ok := x.Key.(*ast.Atom); ok {
			if v, ok := t.fields[key.Name]; ok {
				return v
			}
		}
		switch t.name {
		case "List":
			return t.arg(0)
		case "Map":
			return t.arg(1)
		case "Str":
			return typ("Char")
		case "Tuple":
			if n, ok := x.Key.(*ast.Number); ok {
				if i, err := strconv.Atoi(n.Text); err == nil {
					return t.arg(i)
				}
			}
		}
	case *ast.Unary:
		if x.Op == "not" || x.Op == "!" {
			return typ("Bool")
		}
		return q.expr(x.X)
	case *ast.Binary:
		switch x.Op {
		case "==", "!=", "<", ">", "<=", ">=", "in", "not in", "is", "and", "or", "&&", "||":
			return typ("Bool")
		case "..":
			return typ("Str")
		case "+", "-", "*", "/", "//", "%", "**":
			l, r := q.expr(x.L), q.expr(x.R)
			if x.Op == "+" && l.name == "Str" && r.name == "Str" {
				return typ("Str")
			}
			if l.name == "Decimal" || r.name == "Decimal" || x.Op == "/" {
				return typ("Decimal")
			}
			if l.name == "Int" && r.name == "Int" {
				return typ("Int")
			}
		}
	case *ast.IfExpr:
		out := q.branchType(x.Then)
		for i := range x.Elifs {
			out = joinType(out, q.branchType(x.Elifs[i].Body))
		}
		if x.HasElse {
			out = joinType(out, q.branchType(x.Else))
		}
		return out
	case *ast.MatchExpr:
		var out valueType
		for i := range x.Arms {
			out = joinType(out, q.branchType(x.Arms[i].Body))
		}
		return out
	case *ast.LoopExpr:
		return q.breakType(x.Body)
	case *ast.Closure:
		return typ("Fn")
	case *ast.Propagate:
		if t := q.expr(x.X); t.name == "Option" || t.name == "Result" {
			return t.arg(0)
		}
	case *ast.Call:
		return q.call(q.refs[x.Fn], nil, x.Args)
	case *ast.DotCall:
		recv := x.Recv
		if s := q.refs[recv]; s != nil && s.Kind == symModule {
			recv = nil
		}
		return q.call(q.refs[x], recv, x.Args)
	}
	return valueType{}
}

func (q *solver) closureValue(args []ast.Arg, input ...valueType) valueType {
	if len(args) == 0 {
		return valueType{}
	}
	if c, ok := args[len(args)-1].Value.(*ast.Closure); ok {
		return q.specialize(c, c.Params, "", input)
	}
	return valueType{}
}

// preludeResult gives precise types to polymorphic Option/Result/collection
// methods whose Prelude signature is intentionally generic.
func (q *solver) preludeResult(name string, values []valueType, args []ast.Arg) (valueType, bool) {
	recv := valueType{}
	if len(values) > 0 {
		recv = values[0]
	}
	switch name {
	case "map", "transform":
		if len(values) == 2 && len(args) > 0 {
			switch recv.name {
			case "Option":
				return typ("Option", q.closureValue(args, recv.arg(0))), true
			case "Result":
				return typ("Result", q.closureValue(args, recv.arg(0)), recv.arg(1)), true
			default:
				return typ("List", q.closureValue(args, recv.element())), true
			}
		}
		if recv.name == "Option" {
			return typ("Option", valueType{}), true
		}
		if recv.name == "Result" {
			return typ("Result", valueType{}, recv.arg(1)), true
		}
		return typ("List", valueType{}), true
	case "filter":
		if recv.name == "Option" {
			return recv, true
		}
	case "is_some", "is_none", "is_ok", "is_err", "has_key", "starts_with", "ends_with":
		return typ("Bool"), true
	case "slice":
		if recv.name == "Str" || recv.name == "Char" {
			return typ("Str"), true
		}
	case "unwrap", "expect":
		if recv.name == "Option" || recv.name == "Result" {
			return recv.arg(0), true
		}
	case "unwrap_err", "expect_err":
		if recv.name == "Option" || recv.name == "Result" {
			return recv.arg(1), true
		}
	case "unwrap_or", "map_or":
		if recv.name == "Option" || recv.name == "Result" {
			inner := recv.arg(0)
			if name == "unwrap_or" {
				if len(values) > 1 {
					return joinType(inner, values[1]), true
				}
				return inner, true
			}
			return joinType(inner, q.closureValue(args, inner)), true
		}
	case "unwrap_or_else", "map_or_else":
		if recv.name == "Option" || recv.name == "Result" {
			inner := recv.arg(0)
			defInput := []valueType{}
			if recv.name == "Result" {
				defInput = []valueType{recv.arg(1)}
			}
			def := q.closureValue(args, defInput...)
			if name == "unwrap_or_else" {
				return joinType(inner, def), true
			}
			return joinType(q.closureValue(args, inner), def), true
		}
	case "ok":
		if recv.name == "Result" {
			return typ("Option", recv.arg(0)), true
		}
	case "err":
		if recv.name == "Result" {
			return typ("Option", recv.arg(1)), true
		}
	case "map_err":
		if recv.name == "Result" {
			return typ("Result", recv.arg(0), q.closureValue(args, recv.arg(1))), true
		}
		return recv, true
	case "and_then":
		if recv.name == "Option" || recv.name == "Result" {
			if len(args) > 0 {
				return q.closureValue(args, recv.arg(0)), true
			}
		}
	case "or_else":
		if recv.name == "Option" || recv.name == "Result" {
			in := []valueType{}
			if recv.name == "Result" {
				in = []valueType{recv.arg(1)}
			}
			return joinType(recv, q.closureValue(args, in...)), true
		}
	case "or":
		if len(values) > 1 {
			return joinType(recv, values[1]), true
		}
	case "ok_or":
		if recv.name == "Option" && len(values) > 1 {
			return typ("Result", recv.arg(0), values[1]), true
		}
	case "ok_or_else":
		if recv.name == "Option" {
			return typ("Result", recv.arg(0), q.closureValue(args)), true
		}
	case "is_some_and", "is_ok_and":
		return typ("Bool"), true
	case "inspect":
		if recv.name == "Option" || recv.name == "Result" {
			return recv, true
		}
	case "zip":
		if recv.name == "Option" && len(values) > 1 && values[1].name == "Option" {
			return typ("Option", typ("Tuple", recv.arg(0), values[1].arg(0))), true
		}
	case "flatten":
		if recv.name == "Option" || recv.name == "Result" {
			return recv.arg(0), true
		}
	case "entries":
		if recv.name == "Map" {
			return typ("List", typ("Tuple", recv.arg(0), recv.arg(1))), true
		}
	case "keys", "values":
		if recv.name == "Map" {
			if name == "keys" {
				return typ("List", recv.arg(0)), true
			}
			return typ("List", recv.arg(1)), true
		}
	case "get_or":
		if recv.name == "Map" {
			out := recv.arg(1)
			if len(values) > 2 {
				out = joinType(out, values[2])
			}
			return out, true
		}
	case "flat_map", "filter_map":
		if len(args) > 0 {
			if out := q.closureValue(args, recv.element()); out.name == "Option" {
				return typ("List", out.arg(0)), true
			}
		}
	case "take", "skip", "take_while", "skip_while", "unique":
		if recv.name != "" {
			return typ("List", recv.element()), true
		}
	}
	return valueType{}, false
}

func bindType(formal, actual valueType, g map[string]valueType) {
	if formal.name == "Iterable" && len(formal.args) == 1 {
		bindType(formal.args[0], actual.element(), g)
		return
	}
	if actual.name == "" {
		return
	}
	if strings.HasPrefix(formal.name, "'") {
		g[formal.name] = joinType(g[formal.name], actual)
		return
	}
	if formal.name == actual.name {
		for i, arg := range formal.args {
			bindType(arg, actual.arg(i), g)
		}
	}
}

func (q *solver) specialize(owner ast.Node, params ast.Params, result string, args []valueType, generics ...string) valueType {
	if q.active[owner] || q.budget <= 0 {
		q.truncated++
		return valueType{}
	}
	g := map[string]valueType{}
	for _, name := range generics {
		g[name] = valueType{}
	}
	frame := map[any]valueType{}
	for i, p := range params.Items {
		if i >= len(args) {
			break
		}
		if v, ok := p.(*ast.PVar); ok {
			bindType(annotationType(typeexpr.Parse(v.Type), g, true), args[i], g)
			if args[i].name != "" || v.Type == "" {
				frame[q.vars[v]] = args[i]
			}
		}
	}
	if result != "" {
		return annotation(result, g)
	}
	prev := q.cache
	q.cache = frame
	t := q.body(owner)
	q.cache = prev
	return t
}

// A definite match stops dispatch. Unknown values and guards leave later
// clauses reachable; only discard a clause when a mismatch is provable.
func matchClause(cl *ast.Clause, values []valueType, exprs []ast.Arg, recv ast.Expr) (possible, certain bool) {
	if len(values) < cl.Params.MinArgs() || (cl.Params.Rest == nil && len(values) > len(cl.Params.Items)) {
		return false, false
	}
	certain = cl.Guard == nil
	for i, p := range cl.Params.Items {
		if i >= len(values) {
			certain = false
			continue
		}
		switch x := p.(type) {
		case *ast.PWild:
		case *ast.PVar:
			t := values[i].name
			if x.Type == "" || x.Type == "Any" {
				continue
			}
			if t == "" || t == "|" || t == "Any" || strings.ContainsAny(x.Type, "'|%") {
				certain = false
				continue
			}
			if x.Type == t || x.Type == "Str" && t == "Char" || x.Type == "Number" && (t == "Int" || t == "Decimal") || x.Type == "Decimal" && t == "Int" {
				continue
			}
			if x.Type == "Int" && t == "Decimal" || x.Type == "Char" && t == "Str" {
				certain = false
				continue
			}
			return false, false
		case *ast.PLit:
			arg := recv
			if recv == nil {
				arg = exprs[i].Value
			} else if i > 0 {
				arg = exprs[i-1].Value
			}
			want, ok := x.Value.(*ast.Atom)
			got, known := arg.(*ast.Atom)
			if !ok || !known {
				certain = false
				continue
			}
			if want.Name != got.Name {
				return false, false
			}
		default:
			certain = false
		}
	}
	return true, certain
}

func (q *solver) call(fn *indexSymbol, recv ast.Expr, args []ast.Arg) valueType {
	if fn == nil {
		return valueType{}
	}
	if fn.Signature != nil && fn.Signature.result != "" {
		return typ(fn.Signature.result)
	}
	var values []valueType
	if recv != nil {
		values = append(values, q.expr(recv))
	}
	for _, a := range args {
		if a.Kind != ast.ArgPos {
			return valueType{}
		}
		values = append(values, q.expr(a.Value))
	}
	if fn.Prelude {
		if out, ok := q.preludeResult(fn.Name, values, args); ok {
			return out
		}
		for i := range fn.Fun.Clauses {
			cl := &fn.Fun.Clauses[i]
			if len(cl.Params.Items) != len(values) {
				continue
			}
			g := map[string]valueType{}
			for _, name := range fn.Fun.Generics {
				g[name] = valueType{}
			}
			for j, p := range cl.Params.Items {
				bindType(annotationType(typeexpr.Parse(p.(*ast.PVar).Type), g, true), values[j], g)
			}
			return annotation(cl.Result, g)
		}
		return valueType{}
	}
	if fn.Fun != nil {
		var out valueType
		for i := range fn.Fun.Clauses {
			cl := &fn.Fun.Clauses[i]
			possible, certain := matchClause(cl, values, args, recv)
			if !possible {
				continue
			}
			out = joinType(out, q.specialize(cl, cl.Params, cl.Result, values, fn.Fun.Generics...))
			if certain || q.budget <= 0 {
				break
			}
		}
		return out
	}
	if fn.Decl != nil {
		if c, ok := fn.Decl.Value.(*ast.Closure); ok {
			return q.specialize(c, c.Params, "", values)
		}
	}
	if fn.Kind != symBuiltin {
		return valueType{}
	}
	var first valueType
	if len(values) > 0 {
		first = values[0]
	}
	switch fn.Name {
	case "str":
		return typ("Str")
	case "Some":
		return typ("Option", first)
	case "Ok":
		return typ("Result", first, valueType{})
	case "Err":
		return typ("Result", valueType{}, first)
	}
	return valueType{}
}
