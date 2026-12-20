package compiler

import (
	"strings"

	"simp/internal/typeexpr"
)

// scanActorStates returns the state names declared directly in the actor body
// starting at the current token position. Nested handler blocks are ignored.
func (p *parser) scanActorStates() []string {
	var out []string
	depth := 0
	started := false
	for i := p.i; i < len(p.t); i++ {
		switch p.t[i] {
		case "INDENT":
			depth++
			started = true
		case "DEDENT":
			depth--
			if started && depth <= 0 {
				return out
			}
		case "state":
			if depth == 1 && i+1 < len(p.t) && exprID(p.t[i+1]) {
				out = append(out, p.t[i+1])
			}
		}
	}
	return out
}

// actorDecl reads an actor declaration after its keyword has been consumed.
// It emits the same shape as the AST lowering: an init function that returns
// an isolated state map and a handler function that receives state and message.
func (p *parser) actorDecl() {
	name := p.next()
	if !matchID(name) || name[0] < 'A' || name[0] > 'Z' {
		p.fail("expected uppercase actor name, got %q", name)
	}
	target, found := p.findBinding(name)
	if !found {
		target = p.bind(name)
		p.emit("local %s", target)
	}
	allStates := map[string]bool{}
	for _, s := range p.scanActorStates() {
		allStates[s] = true
	}
	p.push()
	paramCond, paramBindings := "R.patternArgs(A,K,{},false,false)", ""
	if p.peek() == "(" {
		p.need("(")
		var defaults defaultClause
		paramCond, paramBindings, defaults = p.params(")")
		if defaults.first < len(defaults.nodes) {
			p.fail("actor parameters do not support default values")
		}
	}
	p.need(":")
	p.need("\n")
	p.need("INDENT")

	outerOut := p.out
	oldModule := p.module
	oldStates := p.actorStates
	p.module = ""

	outerLoops, outerLabels := p.loops, p.labels
	p.loops, p.labels = 0, make(map[string]string)
	p.actorStates = map[string]bool{}
	initOut := new(strings.Builder)
	handlerOut := new(strings.Builder)
	p.out = initOut
	p.emit(`local _state = R.map("",{})`)

	paramScope := true
	seenState := map[string]bool{}
	seenHandler := false
	active := map[string]bool{}
	for !p.eat("DEDENT") {
		if p.peek() == "\n" {
			p.next()
			continue
		}
		switch p.peek() {
		case "state":
			if seenHandler {
				p.fail("actor state fields must be declared before on handlers")
			}
			p.next()
			field := p.next()
			if !exprID(field) || field == "_" {
				p.fail("expected state name, got %q", field)
			}
			if seenState[field] {
				p.fail("duplicate actor state %q", field)
			}
			seenState[field] = true
			typ := ""
			if p.eat(":") {
				typ = p.annotation()
			}
			if !p.eat("=") {
				p.need(":=")
			}
			p.actorStates = active
			v := p.expr()
			if typ != "" {
				v = "R.typed(" + v + "," + q(typeexpr.Encode(typ, p.generics)) + ",nil," + q(typ) + ")"
			}
			p.emit("R.set(_state,R.atom(%s),%s)", q(field), v)
			p.need("\n")
			active[field] = true
		case "on":
			if paramScope {
				p.pop()
				paramScope = false
			}
			seenHandler = true
			p.next()
			p.out = handlerOut
			p.actorStates = allStates
			p.push()
			cond, bindings := p.pattern("_msg", true)
			p.depth++
			p.emit("do local G={}\nif %s then\n%s", cond, bindings)
			guard := false
			if p.eat("when") {
				guard = true
				p.emit("if %s then", p.expr())
			}
			p.need(":")
			p.need("\n")
			p.need("INDENT")
			oldResult, oldGen, oldVT := p.result, p.generator, p.valueResult
			p.result, p.generator, p.valueResult = "", false, ""
			for !p.eat("DEDENT") {
				p.statement()
			}
			p.result, p.generator, p.valueResult = oldResult, oldGen, oldVT
			p.depth--
			p.emit("do return R.None end")
			if guard {
				p.emit("end")
			}
			p.emit("end")
			p.emit("end")
			p.pop()
			p.out = initOut
		default:
			p.fail("expected state or on in actor body, got %q", p.peek())
		}
	}
	if paramScope {
		p.pop()
	}
	p.out = outerOut
	p.module = oldModule
	p.actorStates = oldStates
	p.loops, p.labels = outerLoops, outerLabels

	p.emit("%s = R.actor_def(%s,R.fn(%s,function(...) local A,K=R.args(...)", target, q(name), q(name+".init"))
	p.emit("do local G={}\nif %s then\n%s", paramCond, paramBindings)
	p.out.WriteString(initOut.String())
	p.emit("return _state")
	p.emit("end end")
	p.emit("error(%s)", q("no matching actor constructor for "+name))
	p.emit("end),R.fn(%s,function(_state,_msg)", q(name+".handler"))
	p.out.WriteString(handlerOut.String())
	p.emit("error(%s..R.str(_msg))", q("unhandled actor message for "+name+": "))
	p.emit("end))")
	if oldModule != "" {
		p.export(name)
	}
}

// spawnExpr reads the actor spawn expression after spawn. The next token is
// the actor name, optionally qualified by a module path, followed by optional
// constructor arguments and an optional as @name registration.
func (p *parser) spawnExpr() string {
	id := p.next()
	if !exprID(id) {
		p.fail("expected actor name after spawn, got %q", id)
	}
	base := p.name(id)
	for p.eat(".") {
		field := p.next()
		if !exprID(field) {
			p.fail("expected actor field name, got %q", field)
		}
		base = "R.field(" + base + "," + q(field) + ")"
	}
	args := ""
	if p.peek() == "(" {
		args = p.callArgs("")
	}
	name := ""
	if p.eat("as") {
		tok := p.next()
		if len(tok) < 2 || tok[0] != '@' {
			p.fail("expected @name after actor as, got %q", tok)
		}
		name = tok[1:]
	}
	call := "R.actor_spawn("
	if name != "" {
		call = "R.actor_spawn_named("
	}
	call += base
	if name != "" {
		call += "," + q(name)
	}
	if args != "" {
		call += "," + args
	}
	return call + ")"
}

// findBinding looks a name up in the lexical scopes without creating one.
func (p *parser) findBinding(id string) (string, bool) {
	for i := len(p.scopes) - 1; i >= 0; i-- {
		if v, ok := p.scopes[i][id]; ok {
			return v, true
		}
	}
	return "", false
}

// isActorState reports whether id names an actor state field that is not
// shadowed by a local binding.
func (p *parser) isActorState(id string) bool {
	if p.actorStates == nil || !p.actorStates[id] {
		return false
	}
	for i := len(p.scopes) - 1; i >= 0; i-- {
		if _, ok := p.scopes[i][id]; ok {
			return false
		}
	}
	return true
}

// topLevelActorNames collects actor declarations at top level so they can be
// predeclared before any function that refers to them is emitted.
func topLevelActorNames(toks []string) []string {
	depth := 0
	var out []string
	for i := 0; i < len(toks); i++ {
		switch toks[i] {
		case "INDENT":
			depth++
		case "DEDENT":
			depth--
		case "actor":
			if depth == 0 && i+1 < len(toks) && matchID(toks[i+1]) && toks[i+1][0] >= 'A' && toks[i+1][0] <= 'Z' {
				out = append(out, toks[i+1])
			}
		}
	}
	return out
}

// blockActorNames collects the direct actor declarations of an indented block
// starting at the newline/INDENT tokens of the block. It mirrors the actor
// hoisting the AST lowering performs for module bodies.
func blockActorNames(toks []string, start int) []string {
	depth := 0
	started := false
	var out []string
	for i := start; i < len(toks); i++ {
		switch toks[i] {
		case "INDENT":
			depth++
			started = true
		case "DEDENT":
			depth--
			if started && depth <= 0 {
				return out
			}
		case "actor":
			if depth == 1 && i+1 < len(toks) && matchID(toks[i+1]) && toks[i+1][0] >= 'A' && toks[i+1][0] <= 'Z' {
				out = append(out, toks[i+1])
			}
		}
	}
	return out
}
