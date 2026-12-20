package lower

import (
	"fmt"
	"strings"

	"simp/internal/ast"
)

// expr lowers an expression to the Lua that evaluates it. Statements that the
// expression needs, such as the propagation of a ?, are emitted into the
// current output before the expression is used.
func (l *lowerer) expr(e ast.Expr) string {
	if e == nil {
		return l.errorExpr(&ast.ErrorExpr{Code: "lower", Message: "missing expression"})
	}
	switch e := e.(type) {
	case *ast.Ident:
		return l.name(e.Name)
	case *ast.Atom:
		return "R.atom(" + q(e.Name) + ")"
	case *ast.Number:
		return "R.num(" + q(e.Text) + ")"
	case *ast.Bool:
		if e.Value {
			return "true"
		}
		return "false"
	case *ast.Str:
		return l.str(e)
	case *ast.List:
		return "R.list(" + l.exprItems(e.Items) + ")"
	case *ast.Tuple:
		return "R.tuple(" + l.exprItems(e.Items) + ")"
	case *ast.MapLit:
		return l.mapLit(e)
	case *ast.Unary:
		return l.unary(e)
	case *ast.Binary:
		return l.binary(e)
	case *ast.Call:
		return l.call(e)
	case *ast.DotCall:
		return l.dotCall(e)
	case *ast.Field:
		recv := l.expr(e.Recv)
		return "R.field(" + recv + "," + q(e.Name) + ")"
	case *ast.Index:
		recv := l.expr(e.Recv)
		key := l.expr(e.Key)
		return "R.get(" + recv + "," + key + ")"
	case *ast.Receive:
		ch := l.expr(e.Ch)
		return received("R.recv(" + ch + ")")
	case *ast.TagExpr:
		return "R.tag(" + q(e.Name) + argSuffix(l.args(e.Args)) + ")"
	case *ast.SpawnExpr:
		var def, args string
		switch t := e.Target.(type) {
		case *ast.Call:
			def = l.expr(t.Fn)
			args = l.args(t.Args)
		case *ast.DotCall:
			def = "R.field(" + l.expr(t.Recv) + "," + q(t.Name) + ")"
			args = l.args(t.Args)
		default:
			def = l.expr(e.Target)
		}
		suffix := argSuffix(args)
		if e.Name != "" {
			return "R.actor_spawn_named(" + def + "," + q(e.Name) + suffix + ")"
		}
		return "R.actor_spawn(" + def + suffix + ")"
	case *ast.Propagate:
		v := l.expr(e.X)
		return l.propagate(v)
	case *ast.IfExpr:
		return l.ifExpr(e)
	case *ast.MatchExpr:
		return l.matchExpr(e)
	case *ast.LoopExpr:
		return l.loopExpr(e)
	case *ast.Closure:
		return l.closure(e)
	case *ast.ErrorExpr:
		return l.errorExpr(e)
	}
	return l.errorExpr(&ast.ErrorExpr{
		ExprBase: ast.ExprAt(e.Span()),
		Code:     "lower",
		Message:  fmt.Sprintf("unsupported expression %T", e),
	})
}

// ifExpr lowers a value-producing conditional to an immediately called Lua
// function. Each branch writes its last evaluated expression to a result local.
func (l *lowerer) ifExpr(x *ast.IfExpr) string {
	result := l.fresh()
	outer := l.out
	var body strings.Builder
	l.out = &body
	l.emit("local %s = R.None", result)
	outerTarget := l.valueTarget
	l.valueTarget = result
	l.emit("if %s then", l.expr(x.Cond))
	l.valueBlock(x.Then)
	for i := range x.Elifs {
		l.emit("elseif %s then", l.expr(x.Elifs[i].Cond))
		l.valueBlock(x.Elifs[i].Body)
	}
	if x.HasElse {
		l.emit("else")
		l.valueBlock(x.Else)
	}
	l.emit("end")
	l.valueTarget = outerTarget
	l.out = outer
	return "(function()\n" + body.String() + "return " + result + " end)()"
}

// matchExpr lowers a value-producing match to an immediately called Lua
// function. The first matching arm writes its last expression to the result.
func (l *lowerer) matchExpr(m *ast.MatchExpr) string {
	result := l.fresh()
	outer := l.out
	var body strings.Builder
	l.out = &body
	l.emit("local %s = R.None", result)
	outerTarget := l.valueTarget
	l.valueTarget = result
	var values []string
	for _, s := range m.Subjects {
		values = append(values, l.expr(s))
	}
	subject := ""
	if len(values) > 0 {
		subject = values[0]
	}
	if len(values) > 1 {
		subject = "R.tuple(" + strings.Join(values, ", ") + ")"
	}
	value := l.fresh()
	l.emit("local %s = %s", value, subject)
	for i := range m.Arms {
		arm := &m.Arms[i]
		l.push()
		cond, bindings, _ := l.pattern(arm.Pattern, value)
		l.emit("if %s then", cond)
		l.emit("%s", bindings)
		guard := arm.Guard != nil
		if guard {
			l.emit("if %s then", l.expr(arm.Guard))
		}
		l.emit("do")
		l.block(arm.Body)
		l.emit("end")
		l.emit("return %s", result)
		if guard {
			l.emit("end")
		}
		l.emit("end")
		l.pop()
	}
	l.emit("return %s", result)
	l.valueTarget = outerTarget
	l.out = outer
	return "(function()\n" + body.String() + "end)()"
}

// loopExpr lowers a value-producing while/loop/for expression. A break with
// a value stores it in the result local; normal completion returns None.
func (l *lowerer) loopExpr(e *ast.LoopExpr) string {
	result := l.fresh()
	outer := l.out
	outerTarget := l.valueTarget
	var body strings.Builder
	l.out = &body
	l.valueTarget = ""
	l.emit("local %s = R.None", result)
	l.loopTargets = append(l.loopTargets, result)
	switch e.Kind {
	case "while":
		l.emit("while %s do", l.expr(e.Cond))
		l.controlBlock(e.Body)
		l.emit("end")
	case "loop":
		l.emit("while true do")
		l.controlBlock(e.Body)
		l.emit("end")
	case "for", "efor":
		item := l.fresh()
		l.push()
		cond, bindings, _ := l.pattern(e.Pattern, item)
		scope := l.scopes[len(l.scopes)-1]
		l.pop()
		iter := l.expr(e.Iter)
		if e.Enumerate {
			iter = "R.call(" + l.name("enumerate") + "," + iter + ")"
		}
		l.emit("for %s in R.iter(%s) do", item, iter)
		l.scopes = append(l.scopes, scope)
		l.emit("if %s then", cond)
		l.emit("%s", bindings)
		l.block(e.Body)
		l.pop()
		l.emit("end end")
	}
	l.loopTargets = l.loopTargets[:len(l.loopTargets)-1]
	l.emit("return %s", result)
	l.valueTarget = outerTarget
	l.out = outer
	return "(function()\n" + body.String() + "end)()"
}

func (l *lowerer) valueBlock(stmts []ast.Stmt) {
	l.push()
	for _, s := range stmts {
		l.statement(s)
	}
	l.pop()
}

func (l *lowerer) exprItems(items []ast.Expr) string {
	if len(items) == 0 {
		return ""
	}
	parts := make([]string, 0, len(items))
	for _, it := range items {
		parts = append(parts, l.expr(it))
	}
	return strings.Join(parts, ",")
}

// mapLit lowers {k: v} and Type%{k: v}.
func (l *lowerer) mapLit(m *ast.MapLit) string {
	var flat []string
	for i := range m.Entries {
		key := l.expr(m.Entries[i].Key)
		value := l.expr(m.Entries[i].Value)
		flat = append(flat, key+","+value)
	}
	return "R.map(" + q(m.Type) + ",{" + strings.Join(flat, ",") + "})"
}

// unary lowers -x, +x, not x and !x.
func (l *lowerer) unary(u *ast.Unary) string {
	x := l.expr(u.X)
	switch u.Op {
	case "-":
		return "R.neg(" + x + ")"
	case "+":
		return x
	case "not", "!":
		return "(not " + x + ")"
	}
	return "(not " + x + ")"
}

// binary lowers a binary operation. and and or short circuit, every other
// operator goes through the runtime so that an overload can take over.
func (l *lowerer) binary(b *ast.Binary) string {
	left := l.expr(b.L)
	right := l.expr(b.R)
	var out string
	if b.Op == "and" || b.Op == "or" {
		out = "(" + left + " " + b.Op + " " + right + ")"
	} else {
		out = "R.bin(" + q(b.Op) + "," + left + "," + right + ")"
	}
	if b.Negate {
		out = "(not " + out + ")"
	}
	return out
}

// call lowers f(a, b), recording the C function of a call on the builtin C
// module.
func (l *lowerer) call(c *ast.Call) string {
	fn := l.expr(c.Fn)
	if fn == cExpr {
		if name, ok := l.cnameArg(c.Args); ok {
			l.noteC(name)
		}
	}
	args := l.args(c.Args)
	return "R.call(" + fn + argSuffix(args) + ")"
}

// dotCall lowers recv.name(args), which the runtime resolves as a module
// member call, a field call or a first-argument call.
func (l *lowerer) dotCall(d *ast.DotCall) string {
	recv := l.expr(d.Recv)
	fallback := l.name(d.Name)
	if recv == cExpr {
		l.noteC(d.Name)
	}
	args := l.args(d.Args)
	return "R.dot(" + recv + "," + q(d.Name) + "," + fallback + argSuffix(args) + ")"
}

// args lowers the arguments of a call, including *spread, **kw and name=value.
func (l *lowerer) args(args []ast.Arg) string {
	if len(args) == 0 {
		return ""
	}
	parts := make([]string, 0, len(args))
	for i := range args {
		a := &args[i]
		switch a.Kind {
		case ast.ArgSpread:
			parts = append(parts, "R.spread("+l.expr(a.Value)+")")
		case ast.ArgKwSpread:
			parts = append(parts, "R.kw("+l.expr(a.Value)+")")
		case ast.ArgNamed:
			parts = append(parts, "R.named("+q(a.Name)+","+l.expr(a.Value)+")")
		default:
			parts = append(parts, l.expr(a.Value))
		}
	}
	return strings.Join(parts, ",")
}

// str lowers a double quoted string with interpolation, or a raw backtick
// string.
func (l *lowerer) str(s *ast.Str) string {
	if s.Raw {
		var text strings.Builder
		for _, part := range s.Parts {
			text.WriteString(part.Text)
		}
		return q(text.String())
	}
	var parts []string
	for _, part := range s.Parts {
		if part.Expr != nil {
			parts = append(parts, "R.str("+l.expr(part.Expr)+")")
		} else if part.Text != "" {
			parts = append(parts, q(part.Text))
		}
	}
	switch len(parts) {
	case 0:
		return q("")
	case 1:
		return parts[0]
	}
	return "(" + strings.Join(parts, " .. ") + ")"
}

// propagate lowers x? as an expression. R.propagate unwinds to the nearest
// R.fn boundary on Err or None and returns the unwrapped Ok/Some value.
func (l *lowerer) propagate(v string) string {
	return "R.propagate(" + v + ")"
}
