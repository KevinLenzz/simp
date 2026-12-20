package lower

import (
	"fmt"
	"strings"

	"simp/internal/ast"
	"simp/internal/typeexpr"
)

// statement lowers one statement of a block.
func (l *lowerer) statement(s ast.Stmt) { l.stmt(s, false) }

// block lowers the statements of an indented block.
func (l *lowerer) block(stmts []ast.Stmt) {
	for _, s := range stmts {
		l.statement(s)
	}
}

// stmt lowers a statement. inClosure marks the direct statements of a closure
// body, where a return is wrapped so that it stays the last statement of its
// Lua block.
func (l *lowerer) stmt(s ast.Stmt, inClosure bool) {
	if s == nil {
		return
	}
	switch s.(type) {
	case *ast.Fun, *ast.Mod, *ast.ActorDecl, *ast.EffectDecl:
		// Declarations are never replaced as a whole: their clauses and inner
		// statements are.
	default:
		if msg, ok := l.stub(s.Span()); ok {
			l.emit("error(%s)", q(msg))
			return
		}
	}
	switch s := s.(type) {
	case *ast.Mod:
		l.modDecl(s)
		return
	case *ast.Use:
		l.useDecl(s)
		return
	case *ast.Fun:
		l.function(s)
		return
	case *ast.ActorDecl:
		l.actorDecl(s)
		return
	case *ast.EffectDecl:
		l.effectDecl(s)
		return
	case *ast.TypeAlias:
		return
	case *ast.ErrorStmt:
		l.errorStmt(s)
		return
	case *ast.If, *ast.While, *ast.Loop, *ast.For, *ast.Match, *ast.Break, *ast.Labeled:
		l.control(s)
		return
	}
	if inClosure {
		if _, ok := s.(*ast.Return); ok {
			l.emit("do")
			l.simple(s)
			l.emit("end")
			return
		}
	}
	l.simple(s)
}

// simple lowers the statements that are neither control flow nor declarations
// of functions.
func (l *lowerer) simple(s ast.Stmt) {
	switch s := s.(type) {
	case *ast.Return:
		v := "R.None"
		if s.Value != nil {
			v = l.expr(s.Value)
		}
		if l.result != "" {
			v = "R.typed(" + v + "," + q(typeexpr.Encode(l.result, l.generics)) + ",G," + q(l.result) + ")"
		}
		l.emit("do return %s end", v)
	case *ast.Yield:
		v := "R.None"
		if s.Value != nil {
			v = l.expr(s.Value)
		}
		l.generator = true
		l.emit("emitValue(%s)", v)
	case *ast.Send:
		ch := l.expr(s.Ch)
		v := l.expr(s.Value)
		l.emit("R.actor_send(%s,%s)", ch, v)
	case *ast.Decl:
		l.decl(s)
	case *ast.Destructure:
		l.destructure(s)
	case *ast.Assign:
		l.assign(s)
	case *ast.ExprStmt:
		v := l.expr(s.X)
		switch {
		case s.ImplicitReturn:
			l.emit("return %s", v)
		case l.valueTarget != "":
			l.emit("%s = %s", l.valueTarget, v)
		case strings.HasPrefix(v, "R.call("), strings.HasPrefix(v, "R.dot("):
			l.emit("%s", v)
		case !startsWithUnderscore(s.X):
			l.emit("do local unused = %s end", v)
		}
	case *ast.ErrorStmt:
		l.errorStmt(s)
	}
}

// startsWithUnderscore reports whether the first token of an expression
// statement is the name _, which the legacy emitter drops instead of
// evaluating.
func startsWithUnderscore(e ast.Expr) bool {
	switch x := e.(type) {
	case *ast.Ident:
		return x.Name == "_"
	case *ast.Call:
		return startsWithUnderscore(x.Fn)
	case *ast.DotCall:
		return startsWithUnderscore(x.Recv)
	case *ast.Field:
		return startsWithUnderscore(x.Recv)
	case *ast.Index:
		return startsWithUnderscore(x.Recv)
	case *ast.Propagate:
		return startsWithUnderscore(x.X)
	case *ast.Binary:
		return startsWithUnderscore(x.L)
	}
	return false
}

// decl lowers name := value, name:Type = value and a decorated declaration.
func (l *lowerer) decl(d *ast.Decl) {
	ds := l.decorators(d.Decorators)
	v := l.expr(d.Value)
	if d.Type != "" {
		v = "R.typed(" + v + "," + q(typeexpr.Encode(d.Type, l.generics)) + ",nil," + q(d.Type) + ")"
	}
	for i := len(ds) - 1; i >= 0; i-- {
		v = "R.call(" + ds[i] + "," + v + ")"
	}
	l.emit("local %s = %s", l.bind(d.Name), v)
	l.export(d.Name)
}

// decorators lowers the decorators of a declaration in source order, which is
// before the value they decorate.
func (l *lowerer) decorators(ds []ast.Expr) []string {
	if len(ds) == 0 {
		return nil
	}
	out := make([]string, 0, len(ds))
	for _, d := range ds {
		out = append(out, l.expr(d))
	}
	return out
}

// destructure lowers pattern := value. The pattern is lowered before the value,
// and its bindings join the enclosing scope.
func (l *lowerer) destructure(d *ast.Destructure) {
	tmp := l.fresh()
	l.push()
	cond, bindings, order := l.pattern(d.Pattern, tmp)
	scope := l.scopes[len(l.scopes)-1]
	l.pop()
	v := l.expr(d.Value)
	l.emit("local %s = %s", tmp, v)
	l.emit("assert(%s,'destructuring failed')\n%s", cond, bindings)
	outer := l.scopes[len(l.scopes)-1]
	for _, k := range order {
		outer[k] = scope[k]
		l.export(k)
	}
}

// assign lowers target = value. A plain name keeps its kind through R.assign,
// while an index or field step writes through R.set.
func (l *lowerer) assign(a *ast.Assign) {
	switch t := a.Target.(type) {
	case *ast.TIdent:
		if l.isActorState(t.Name) {
			v := l.expr(a.Value)
			l.emit("R.set(_state,R.atom(%s),%s)", q(t.Name), v)
			return
		}
		target := l.name(t.Name)
		v := l.expr(a.Value)
		l.emit("%s = R.assign(%s,%s)", target, target, v)
		l.export(t.Name)
	case *ast.TField:
		recv := l.targetExpr(t.Recv)
		k := "R.atom(" + q(t.Name) + ")"
		v := l.expr(a.Value)
		l.emit("R.set(%s,%s,%s)", recv, k, v)
	case *ast.TIndex:
		recv := l.targetExpr(t.Recv)
		k := l.expr(t.Key)
		v := l.expr(a.Value)
		l.emit("R.set(%s,%s,%s)", recv, k, v)
	}
}

// targetExpr builds the Lua expression that reads the receiver of an
// assignment step.
func (l *lowerer) targetExpr(t ast.Target) string {
	switch t := t.(type) {
	case *ast.TIdent:
		return l.name(t.Name)
	case *ast.TField:
		recv := l.targetExpr(t.Recv)
		return "R.get(" + recv + ",R.atom(" + q(t.Name) + "))"
	case *ast.TIndex:
		recv := l.targetExpr(t.Recv)
		k := l.expr(t.Key)
		return "R.get(" + recv + "," + k + ")"
	}
	return "nil"
}

// modDecl lowers mod Name: with its body, exporting every public declaration
// of the body into the module table.
func (l *lowerer) modDecl(m *ast.Mod) {
	v := l.bind(m.Name)
	l.modules[v] = map[string]string{}
	l.emit("local %s = {__module=true}", v)
	l.export(m.Name)
	outer := l.module
	l.module = v
	l.push()
	if hasNestedMod(m.Body) {
		l.predeclareActors(m.Body)
		l.predeclareFunctions(m.Body)
		l.block(m.Body)
	} else {
		l.emit("do")
		l.predeclareActors(m.Body)
		l.predeclareFunctions(m.Body)
		l.block(m.Body)
		l.emit("end")
	}
	l.pop()
	l.module = outer
}

func hasNestedMod(stmts []ast.Stmt) bool {
	for _, s := range stmts {
		if _, ok := s.(*ast.Mod); ok {
			return true
		}
	}
	return false
}

// useDecl lowers use Root, use Root..., use Root.path and use Root.{a, b}.
func (l *lowerer) useDecl(u *ast.Use) {
	id := u.Root.Name
	v := l.name(id)
	if v == "R["+q("FunTools")+"]" {
		l.modules[v] = map[string]string{"wraps": v + "[" + q("wraps") + "]"}
	}
	if len(l.scopes) == 0 {
		l.push()
	}
	l.usePath(id, v, &u.Root)
}

// usePath binds the names of one segment of a use path.
func (l *lowerer) usePath(id, v string, item *ast.UseItem) {
	scope := l.scopes[len(l.scopes)-1]
	if !item.All && item.Group == nil && item.Next == nil {
		scope[id] = v
		return
	}
	members := l.modules[v]
	if item.All {
		for key, field := range members {
			scope[key] = field
		}
		return
	}
	if item.Group != nil {
		for i := range item.Group {
			g := &item.Group[i]
			l.useMember(v, members, g.Name, g)
		}
		return
	}
	l.useMember(v, members, item.Next.Name, item.Next)
}

// useMember resolves one member of a module and continues with its path. A
// foreign module resolves its members dynamically.
func (l *lowerer) useMember(v string, members map[string]string, key string, next *ast.UseItem) {
	field, ok := members[key]
	if l.foreign[v] && matchID(key) {
		field, ok = v+"["+q(key)+"]", true
	}
	if !ok {
		// The checker reports an unknown member; keep the unit loadable.
		field = v + "[" + q(key) + "]"
	}
	l.usePath(key, field, next)
}

// function lowers a fun or op declaration with all of its clauses.
func (l *lowerer) function(f *ast.Fun) {
	outer := l.generics
	l.generics = f.Generics
	defer func() { l.generics = outer }()
	ds := l.decorators(f.Decorators)
	var target string
	if f.IsOp {
		target = "R.ops[" + q(f.Name) + "]"
	} else if pre, ok := l.predeclared[f]; ok {
		target = pre
	} else {
		target = l.bind(f.Name)
		// Declare before assignment so recursive references see this local.
		l.emit("local %s", target)
	}
	l.emit("%s = R.fn(%s,function(...) local A,K=R.args(...)", target, q(f.Name))
	for i := range f.Clauses {
		l.functionClause(&f.Clauses[i], false)
	}
	for i := range f.Clauses {
		l.defaultWrappers(&f.Clauses[i], target)
	}
	l.emit("error(%s) end)", q("no matching clause for "+f.Name))
	if f.HasDoc {
		l.emit("%s[R.atom('doc')] = %s", target, q(f.Doc))
	}
	for i := len(ds) - 1; i >= 0; i-- {
		l.emit("%s = R.call(%s,%s)", target, ds[i], target)
	}
	if !f.IsOp {
		l.export(f.Name)
	}
}

// defaultWrappers emits lower-arity clauses that fill missing trailing
// parameters with their defaults and call the full clause.
func (l *lowerer) defaultWrappers(cl *ast.Clause, target string) {
	start := cl.Params.MinArgs()
	n := len(cl.Params.Items)
	if start >= n {
		return
	}
	for k := start; k < n; k++ {
		l.push()
		prefix := cl.Params.Items[:k]
		cond, bindings := l.params(&ast.Params{Items: prefix})
		l.emit("do local G={}\nif %s then\n%s", cond, bindings)
		var args []string
		for i, item := range prefix {
			name := "false"
			if pv, ok := item.(*ast.PVar); ok && pv.Name != "_" {
				name = q(pv.Name)
			}
			args = append(args, fmt.Sprintf("R.patternArg(A,K,%d,%s)", i, name))
		}
		for j := k; j < n; j++ {
			pv := cl.Params.Items[j].(*ast.PVar)
			value := l.expr(cl.Params.Defaults[j])
			var local string
			if pv.Name != "_" {
				local = l.bind(pv.Name)
			} else {
				local = l.fresh()
			}
			l.emit("local %s = %s", local, value)
			args = append(args, local)
		}
		call := "R.call(" + target
		if len(args) > 0 {
			call += "," + strings.Join(args, ",")
		}
		call += ")"
		l.emit("do return %s end", call)
		l.emit("end end")
		l.pop()
	}
}

// actorDecl lowers an actor declaration to an immutable actor definition
// value. The initializer builds a private state map and each on-clause is a
// message handler over that map. Generated handlers read and write state
// fields through R.get/R.set, so upgrading the handler definition keeps state.
func (l *lowerer) actorDecl(a *ast.ActorDecl) {
	outerModule := l.module
	l.module = ""
	target, ok := l.actorVars[a]
	if !ok {
		target = l.bind(a.Name)
		l.emit("local %s", target)
	}
	l.emit("%s = R.actor_def(%s,R.fn(%s,function(...) local A,K=R.args(...)", target, q(a.Name), q(a.Name+".init"))
	l.push()
	cond, bindings := l.params(&a.Params)
	l.emit("do local G={}\nif %s then\n%s", cond, bindings)
	l.emit(`local _state = R.map("",{})`)
	oldStates := l.actorStates
	l.actorStates = map[string]bool{}
	for i := range a.States {
		st := &a.States[i]
		v := l.expr(st.Value)
		if st.Type != "" {
			v = "R.typed(" + v + "," + q(typeexpr.Encode(st.Type, l.generics)) + ",nil," + q(st.Type) + ")"
		}
		l.emit("R.set(_state,R.atom(%s),%s)", q(st.Name), v)
		l.actorStates[st.Name] = true
	}
	l.emit("return _state")
	l.emit("end end")
	l.emit("error(%s)", q("no matching actor constructor for "+a.Name))
	l.emit("end),R.fn(%s,function(_state,_msg)", q(a.Name+".handler"))
	l.pop()
	allStates := map[string]bool{}
	for _, st := range a.States {
		allStates[st.Name] = true
	}
	l.actorStates = allStates
	for i := range a.Handlers {
		h := &a.Handlers[i]
		l.push()
		cond, bindings, _ := l.pattern(h.Pattern, "_msg")
		l.emit("do local G={}\nif %s then\n%s", cond, bindings)
		if h.Guard != nil {
			l.emit("if %s then", l.expr(h.Guard))
		}
		outerLoops, outerLabels, outerResult, outerVT, outerGen := l.loopTargets, l.labels, l.result, l.valueTarget, l.generator
		l.loopTargets, l.labels, l.result, l.valueTarget, l.generator = nil, map[string]string{}, "", "", false
		l.block(h.Body)
		l.loopTargets, l.labels, l.result, l.valueTarget, l.generator = outerLoops, outerLabels, outerResult, outerVT, outerGen
		l.emit("do return R.None end")
		if h.Guard != nil {
			l.emit("end")
		}
		l.emit("end")
		l.emit("end")
		l.pop()
	}
	l.emit("error(%s..R.str(_msg))", q("unhandled actor message for "+a.Name+": "))
	l.emit("end))")
	l.actorStates = oldStates
	l.module = outerModule
	l.export(a.Name)
}

// effectDecl lowers an effect declaration into a module-like table of
// operation functions. Bare operation names are bound in the current scope.
func (l *lowerer) effectDecl(e *ast.EffectDecl) {
	target := l.bind(e.Name)
	var names []string
	for i := range e.Ops {
		names = append(names, q(e.Ops[i].Name))
	}
	l.emit("local %s = R.effect_group(%s,{%s})", target, q(e.Name), strings.Join(names, ","))
	if l.modules[target] == nil {
		l.modules[target] = map[string]string{}
	}
	scope := l.scopes[len(l.scopes)-1]
	for i := range e.Ops {
		op := &e.Ops[i]
		field := target + "[" + q(op.Name) + "]"
		l.modules[target][op.Name] = field
		scope[op.Name] = field
	}
	l.export(e.Name)
}

// handlerClause lowers one effect handler clause to a callable function that
// receives the operation arguments list and keyword map and returns the value
// used to resume the operation.
func (l *lowerer) handlerClause(effect string, cl *ast.HandlerClause) string {
	var code strings.Builder
	outer := l.out
	l.out = &code
	outerModule, outerLabels, outerLoops := l.module, l.labels, l.loopTargets
	outerResult, outerGen, outerVT := l.result, l.generator, l.valueTarget
	l.module, l.labels, l.loopTargets = "", map[string]string{}, nil
	l.result, l.generator, l.valueTarget = "", false, ""
	l.emit("R.fn(%s,function(_args,_k) local A,K=_args,_k", q(effect+"."+cl.Op))
	result := l.fresh()
	l.emit("local %s = R.None", result)
	l.push()
	params := ast.Params{Items: cl.Params}
	cond, bindings := l.params(&params)
	l.emit("do local G={}\nif %s then\n%s", cond, bindings)
	if cl.Guard != nil {
		l.emit("if %s then", l.expr(cl.Guard))
	}
	l.valueTarget = result
	l.block(cl.Body)
	l.emit("do return %s end", result)
	l.valueTarget = ""
	if cl.Guard != nil {
		l.emit("end")
	}
	l.emit("end")
	l.emit("end")
	l.emit("error(%s) end)", q("no matching handler clause for "+effect+"."+cl.Op))
	l.pop()
	l.out = outer
	l.module, l.labels, l.loopTargets = outerModule, outerLabels, outerLoops
	l.result, l.generator, l.valueTarget = outerResult, outerGen, outerVT
	return code.String()
}

// handleExpr lowers a handler expression to R.handle. Clause bodies resume
// their operation by returning; abort(value) escapes the handler.
func (l *lowerer) handleExpr(e *ast.HandleExpr) string {
	parts := make([]string, 0, len(e.Clauses))
	for i := range e.Clauses {
		cl := &e.Clauses[i]
		parts = append(parts, "["+q(cl.Op)+"]="+l.handlerClause(e.Effect, cl))
	}
	table := "{" + strings.Join(parts, ",") + "}"
	result := l.fresh()
	outer := l.out
	var body strings.Builder
	l.out = &body
	l.emit("local %s = R.None", result)
	outerTarget := l.valueTarget
	l.valueTarget = result
	l.valueBlock(e.Body)
	l.emit("return %s", result)
	l.valueTarget = outerTarget
	l.out = outer
	return "R.handle(" + q(e.Effect) + "," + table + ",function()\n" + body.String() + "end)"
}

// closure lowers |params|{stmt; stmt} to the function value of a closure.
func (l *lowerer) closure(c *ast.Closure) string {
	outer := l.out
	var code strings.Builder
	l.out = &code
	l.emit(`R.fn("<closure>",function(...) local A,K=R.args(...)`)
	l.functionClause(&ast.Clause{Base: c.Base, Params: c.Params, Body: c.Body}, true)
	l.emit(`error("no matching clause for closure") end)`)
	l.out = outer
	return code.String()
}

// functionClause lowers one clause: its parameter conditions and bindings, the
// optional return type and guard, and the body.
func (l *lowerer) functionClause(c *ast.Clause, closure bool) {
	module, labels := l.module, l.labels
	result, generator, out := l.result, l.generator, l.out
	valueTarget := l.valueTarget
	l.valueTarget = ""
	l.module, l.labels = "", map[string]string{}
	l.result, l.generator = "", false
	l.push()
	cond, bindings := l.params(&c.Params)
	l.emit("do local G={}\nif %s then\n%s", cond, bindings)
	if !closure && c.Result != "" {
		l.result = c.Result
	}
	guard := !closure && c.Guard != nil
	if guard {
		l.emit("if %s then", l.expr(c.Guard))
	}

	var body strings.Builder
	l.out = &body
	if msg, ok := l.stub(c.Span()); ok {
		l.emit("error(%s)", q(msg))
		// The stubbed body is not lowered, so the generator form comes from
		// the body it replaces.
		if containsYield(c.Body) {
			l.generator = true
		}
	} else if closure {
		l.closureBody(c.Body)
	} else {
		l.block(c.Body)
	}
	l.out = out
	if l.generator {
		l.emit("return R.generator(function(emitValue)\n%s\nend)", body.String())
	} else {
		// Lua requires a return to be the last statement in its block.
		l.emit("do\n%s\nend\nreturn R.None", body.String())
	}
	if guard {
		l.emit("end")
	}
	l.emit("end end")
	l.pop()
	l.module, l.labels = module, labels
	l.result, l.generator = result, generator
	l.valueTarget = valueTarget
}

// closureBody lowers the statements of a closure body, which are separated by
// semicolons instead of indentation.
func (l *lowerer) closureBody(stmts []ast.Stmt) {
	for _, s := range stmts {
		l.stmt(s, true)
	}
}

// containsYield reports whether the statements yield in the clause they belong
// to. A nested closure or function declaration is a clause of its own.
func containsYield(stmts []ast.Stmt) bool {
	for _, s := range stmts {
		switch s := s.(type) {
		case *ast.Yield:
			return true
		case *ast.If:
			if containsYield(s.Then) {
				return true
			}
			for _, e := range s.Elifs {
				if containsYield(e.Body) {
					return true
				}
			}
			if containsYield(s.Else) {
				return true
			}
		case *ast.While:
			if containsYield(s.Body) {
				return true
			}
		case *ast.Loop:
			if containsYield(s.Body) {
				return true
			}
		case *ast.For:
			if containsYield(s.Body) {
				return true
			}
		case *ast.Match:
			for _, a := range s.Arms {
				if containsYield(a.Body) {
					return true
				}
			}
		case *ast.Labeled:
			if containsYield(s.Body) {
				return true
			}
		case *ast.Mod:
			if containsYield(s.Body) {
				return true
			}
		}
	}
	return false
}

// control lowers the control flow statements and labeled blocks. Nothing
// inside them is exported into a module.
func (l *lowerer) control(s ast.Stmt) {
	module := l.module
	l.module = ""
	defer func() { l.module = module }()

	switch s := s.(type) {
	case *ast.If:
		l.emit("if %s then", l.expr(s.Cond))
		l.controlBlock(s.Then)
		for i := range s.Elifs {
			l.emit("elseif %s then", l.expr(s.Elifs[i].Cond))
			l.controlBlock(s.Elifs[i].Body)
		}
		if s.HasElse {
			l.emit("else")
			l.controlBlock(s.Else)
		}
		l.emit("end")
	case *ast.While:
		cond := l.expr(s.Cond)
		l.emit("while %s do", cond)
		l.loopTargets = append(l.loopTargets, "")
		l.controlBlock(s.Body)
		l.loopTargets = l.loopTargets[:len(l.loopTargets)-1]
		l.emit("end")
	case *ast.Loop:
		l.emit("while true do")
		l.loopTargets = append(l.loopTargets, "")
		l.controlBlock(s.Body)
		l.loopTargets = l.loopTargets[:len(l.loopTargets)-1]
		l.emit("end")
	case *ast.For:
		l.forStmt(s)
	case *ast.Match:
		l.matchStmt(s)
	case *ast.Break:
		if s.Label == "" {
			if s.Value != nil {
				value := l.expr(s.Value)
				target := ""
				if len(l.loopTargets) > 0 {
					target = l.loopTargets[len(l.loopTargets)-1]
				}
				if target != "" {
					l.emit("do %s = %s; break end", target, value)
				} else {
					l.emit("do local unused = %s; break end", value)
				}
				return
			}
			l.emit("break")
			return
		}
		if target, ok := l.labels[s.Label]; ok {
			l.emit("goto %s", target)
			return
		}
		// The checker reports an unknown label; keep the unit loadable.
		l.emit("break")
	case *ast.Labeled:
		old, exists := l.labels[s.Name]
		target := l.fresh()
		l.labels[s.Name] = target
		l.emit("do")
		l.controlBlock(s.Body)
		l.emit("end ::%s::", target)
		if exists {
			l.labels[s.Name] = old
		} else {
			delete(l.labels, s.Name)
		}
	}
}

// controlBlock lowers a block that opens a scope of its own.
func (l *lowerer) controlBlock(stmts []ast.Stmt) {
	l.push()
	l.block(stmts)
	l.pop()
}

// forStmt lowers for pattern in iter. The iterable resolves names outside the
// scope of the pattern.
func (l *lowerer) forStmt(f *ast.For) {
	item := l.fresh()
	l.push()
	cond, bindings, _ := l.pattern(f.Pattern, item)
	scope := l.scopes[len(l.scopes)-1]
	l.pop()
	iter := l.expr(f.Iter)
	if f.Enumerate {
		iter = "R.call(" + l.name("enumerate") + "," + iter + ")"
	}
	l.emit("for %s in R.iter(%s) do", item, iter)
	l.scopes = append(l.scopes, scope)
	l.emit("if %s then", cond)
	l.emit("%s", bindings)
	l.loopTargets = append(l.loopTargets, "")
	l.block(f.Body)
	l.loopTargets = l.loopTargets[:len(l.loopTargets)-1]
	l.pop()
	l.emit("end end")
}

// matchStmt lowers match subject[, subject] with its arms.
func (l *lowerer) matchStmt(m *ast.Match) {
	values := make([]string, 0, len(m.Subjects))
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
	value, done := l.fresh(), l.fresh()
	l.emit("do local %s = %s", value, subject)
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
		// Keep a possible return last in its Lua block.
		l.emit("do")
		l.block(arm.Body)
		l.emit("end goto %s", done)
		if guard {
			l.emit("end")
		}
		l.emit("end")
		l.pop()
	}
	l.emit("::%s:: end", done)
}
