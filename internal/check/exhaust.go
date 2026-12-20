package check

import (
	"sort"
	"strconv"
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
)

// hpat is a normalized pattern constructor used by the exhaustiveness and
// usefulness checks. Finite families model bool, Option, Result, List and
// fixed-size Tuple; every other pattern is an open constructor. Open
// constructors never make a set exhaustive without a wildcard row.
type hpat struct {
	wild   bool
	ctor   string
	family string
	arity  int
	args   []hpat
}

type prow []hpat

func convertLiterals(ps []ast.Pattern, seen map[string]bool) []hpat {
	out := make([]hpat, len(ps))
	for i, p := range ps {
		out[i] = convertPattern(p, seen)
	}
	return out
}

func convertPattern(p ast.Pattern, seen map[string]bool) hpat {
	if p == nil {
		return hpat{wild: true}
	}
	switch x := p.(type) {
	case *ast.PWild:
		return hpat{wild: true}
	case *ast.PVar:
		if x.Name == "_" || x.Name == "" {
			return hpat{wild: true}
		}
		if seen[x.Name] {
			return hpat{ctor: "eq:" + x.Name, family: "open"}
		}
		seen[x.Name] = true
		return hpat{wild: true}
	case *ast.PLit:
		if id, ok := x.Value.(*ast.Ident); ok {
			if id.Name == "None" {
				return hpat{ctor: "option:None", family: "option"}
			}
			return hpat{ctor: "pin:" + id.Name, family: "open"}
		}
		if b, ok := x.Value.(*ast.Bool); ok {
			name := "false"
			if b.Value {
				name = "true"
			}
			return hpat{ctor: "bool:" + name, family: "bool"}
		}
		return hpat{ctor: "lit:" + exprKey(x.Value), family: "open"}
	case *ast.PSeq:
		if x.Kind == "List" {
			tail := hpat{ctor: "list:Nil", family: "list"}
			if x.Rest != nil {
				tail = convertPattern(x.Rest, seen)
			}
			for i := len(x.Items) - 1; i >= 0; i-- {
				tail = hpat{
					ctor: "list:Cons", family: "list", arity: 2,
					args: []hpat{convertPattern(x.Items[i], seen), tail},
				}
			}
			return tail
		}
		args := convertLiterals(x.Items, seen)
		return hpat{ctor: "tuple:" + strconv.Itoa(len(args)), family: "tuple:" + strconv.Itoa(len(args)), arity: len(args), args: args}
	case *ast.PTag:
		args := convertLiterals(x.Items, seen)
		switch x.Name {
		case "Some":
			return hpat{ctor: "option:Some", family: "option", arity: len(args), args: args}
		case "Ok":
			return hpat{ctor: "result:Ok", family: "result", arity: len(args), args: args}
		case "Err":
			return hpat{ctor: "result:Err", family: "result", arity: len(args), args: args}
		default:
			return hpat{ctor: "tag:" + x.Name, family: "tag:" + x.Name, arity: len(args), args: args}
		}
	case *ast.PPrefix:
		rest := convertPattern(x.Rest, seen)
		key := "prefix:" + exprKey(x.Prefix)
		return hpat{ctor: key, family: "open", arity: 1, args: []hpat{rest}}
	case *ast.PMap:
		var keys []string
		for _, k := range x.Keys {
			keys = append(keys, exprKey(k))
		}
		args := convertLiterals(x.Items, seen)
		key := "map:" + x.Type + "%{" + strings.Join(keys, ",") + "}"
		return hpat{ctor: key, family: "open", arity: len(args), args: args}
	}
	return hpat{ctor: "unknown", family: "open"}
}

func exprKey(e ast.Expr) string {
	switch x := e.(type) {
	case nil:
		return "nil"
	case *ast.Atom:
		return "@" + x.Name
	case *ast.Ident:
		return x.Name
	case *ast.Number:
		return x.Text
	case *ast.Bool:
		return strconv.FormatBool(x.Value)
	case *ast.Str:
		var b strings.Builder
		for _, p := range x.Parts {
			b.WriteString(p.Text)
			if p.Expr != nil {
				b.WriteString("{...}")
			}
		}
		return "s:" + b.String()
	case *ast.Unary:
		return x.Op + exprKey(x.X)
	}
	return "expr"
}

func wildRow(n int) prow {
	r := make(prow, n)
	for i := range r {
		r[i] = hpat{wild: true}
	}
	return r
}

func (p hpat) isWild() bool { return p.wild }

func specialize(rows []prow, c hpat) []prow {
	out := make([]prow, 0, len(rows))
	for _, r := range rows {
		if r[0].wild {
			nr := make(prow, 0, c.arity+len(r)-1)
			for i := 0; i < c.arity; i++ {
				nr = append(nr, hpat{wild: true})
			}
			nr = append(nr, r[1:]...)
			out = append(out, nr)
		} else if r[0].ctor == c.ctor {
			nr := make(prow, 0, len(r[0].args)+len(r)-1)
			nr = append(nr, r[0].args...)
			nr = append(nr, r[1:]...)
			out = append(out, nr)
		}
	}
	return out
}

func defaultRows(rows []prow) []prow {
	out := make([]prow, 0, len(rows))
	for _, r := range rows {
		if r[0].wild {
			out = append(out, r[1:])
		}
	}
	return out
}

// columnUniverse returns finite constructors when every explicit constructor
// in the first column belongs to one closed family.
func columnUniverse(rows []prow) ([]hpat, bool) {
	family := ""
	arity := -1
	seen := map[string]bool{}
	for _, r := range rows {
		if r[0].wild {
			continue
		}
		c := r[0]
		if seen[c.ctor] {
			continue
		}
		seen[c.ctor] = true
		if family == "" {
			family = c.family
		} else if family != c.family {
			return nil, false
		}
		if strings.HasPrefix(c.family, "tuple:") {
			if arity < 0 {
				arity = c.arity
			} else if arity != c.arity {
				return nil, false
			}
		}
	}
	switch {
	case family == "bool":
		return []hpat{{ctor: "bool:false", family: "bool"}, {ctor: "bool:true", family: "bool"}}, true
	case family == "option":
		return []hpat{{ctor: "option:None", family: "option"}, {ctor: "option:Some", family: "option", arity: 1}}, true
	case family == "result":
		return []hpat{{ctor: "result:Ok", family: "result", arity: 1}, {ctor: "result:Err", family: "result", arity: 1}}, true
	case family == "list":
		return []hpat{{ctor: "list:Nil", family: "list"}, {ctor: "list:Cons", family: "list", arity: 2}}, true
	case strings.HasPrefix(family, "tuple:"):
		if arity >= 0 {
			return []hpat{{ctor: family, family: family, arity: arity}}, true
		}
	}
	return nil, false
}

// useful reports whether some value matched by q is not covered by rows.
func useful(rows []prow, q prow, depth int) bool {
	if depth > 48 {
		return true
	}
	if len(q) == 0 {
		return len(rows) == 0
	}
	if !q[0].isWild() {
		args := append(append([]hpat(nil), q[0].args...), q[1:]...)
		return useful(specialize(rows, q[0]), args, depth+1)
	}
	if cols, ok := columnUniverse(rows); ok {
		for _, c := range cols {
			sub := make(prow, 0, c.arity+len(q)-1)
			for i := 0; i < c.arity; i++ {
				sub = append(sub, hpat{wild: true})
			}
			sub = append(sub, q[1:]...)
			if useful(specialize(rows, c), sub, depth+1) {
				return true
			}
		}
		return false
	}
	return useful(defaultRows(rows), q[1:], depth+1)
}

func missingHint(rows []prow) string {
	if len(rows) == 0 {
		return ""
	}
	cols, ok := columnUniverse(rows)
	if !ok {
		return ""
	}
	set := map[string]bool{}
	for _, r := range rows {
		if r[0].wild {
			return ""
		}
		set[r[0].ctor] = true
	}
	var missing []string
	for _, c := range cols {
		if set[c.ctor] {
			continue
		}
		switch c.ctor {
		case "bool:false":
			missing = append(missing, "false")
		case "bool:true":
			missing = append(missing, "true")
		case "option:None":
			missing = append(missing, "None")
		case "option:Some":
			missing = append(missing, "Some(_)")
		case "result:Ok":
			missing = append(missing, "Ok(_)")
		case "result:Err":
			missing = append(missing, "Err(_)")
		case "list:Nil":
			missing = append(missing, "[]")
		case "list:Cons":
			missing = append(missing, "[_ | _]")
		default:
			missing = append(missing, "_")
		}
	}
	sort.Strings(missing)
	return strings.Join(missing, ", ")
}

func clauseRow(cl *ast.Clause) prow {
	seen := map[string]bool{}
	out := make(prow, len(cl.Params.Items))
	for i, p := range cl.Params.Items {
		out[i] = convertPattern(p, seen)
	}
	return out
}

func matchRow(arm *ast.MatchArm) prow {
	return prow{convertPattern(arm.Pattern, map[string]bool{})}
}

// checkClauses warns about unreachable clauses and non-exhaustive function
// clauses. Clauses with rest/keyword/default parameters are left alone because
// their effective arity is synthesized by the backend.
func (c *Checker) checkClauses(f *ast.Fun) {
	if f == nil || len(f.Clauses) == 0 {
		return
	}
	arity := len(f.Clauses[0].Params.Items)
	for i := range f.Clauses {
		cl := &f.Clauses[i]
		if len(cl.Params.Items) != arity || cl.Params.Rest != nil || cl.Params.Kw != nil || len(cl.Params.Defaults) > 0 {
			return
		}
	}
	var prior []prow
	for i := range f.Clauses {
		cl := &f.Clauses[i]
		q := clauseRow(cl)
		if !useful(prior, q, 0) {
			c.warnf(cl.Span(), diag.CodeUnreachablePattern, "unreachable function clause: an earlier clause always matches")
		}
		if cl.Guard == nil {
			prior = append(prior, q)
		}
	}
	if useful(prior, wildRow(arity), 0) {
		if hint := missingHint(prior); hint != "" {
			c.warnf(f.Span(), diag.CodeNonExhaustive, "non-exhaustive function clauses: missing %s; add a catch-all clause", hint)
		} else {
			c.warnf(f.Span(), diag.CodeNonExhaustive, "non-exhaustive function clauses: add a catch-all clause")
		}
	}
}

// checkArms warns about unreachable arms and non-exhaustive matches.
func (c *Checker) checkArms(arms []ast.MatchArm, span diag.Span) {
	var prior []prow
	for i := range arms {
		arm := &arms[i]
		q := matchRow(arm)
		if !useful(prior, q, 0) {
			c.warnf(arm.Pattern.Span(), diag.CodeUnreachablePattern, "unreachable match arm: an earlier arm always matches")
		}
		if arm.Guard == nil {
			prior = append(prior, q)
		}
	}
	if useful(prior, wildRow(1), 0) {
		if hint := missingHint(prior); hint != "" {
			c.warnf(span, diag.CodeNonExhaustive, "non-exhaustive match: missing %s; add a wildcard arm (_)", hint)
		} else {
			c.warnf(span, diag.CodeNonExhaustive, "non-exhaustive match: add a wildcard arm (_)")
		}
	}
}
