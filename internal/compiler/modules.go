package compiler

import (
	"regexp"
	"simp/internal/prelude"
)

var moduleName = regexp.MustCompile(`^([A-Z]|\$[a-zA-Z_])[a-zA-Z_0-9]*$`)

func (p *parser) push() {
	p.scopes = append(p.scopes, make(map[string]string))
}

func (p *parser) pop() {
	p.scopes = p.scopes[:len(p.scopes)-1]
}

func (p *parser) bind(id string) string {
	if len(p.scopes) == 0 {
		p.push()
	}
	v := p.fresh()
	p.scopes[len(p.scopes)-1][id] = v
	return v
}

func (p *parser) name(id string) string {
	for i := len(p.scopes) - 1; i >= 0; i-- {
		if v, ok := p.scopes[i][id]; ok {
			return v
		}
	}
	if p.isActorState(id) {
		return "R.get(_state,R.atom(" + q(id) + "))"
	}
	switch id {
	case "chan", "channel", "send", "recv", "receive", "close", "spawn", "join", "select", "go":
		if id == "join" {
			break
		}
		p.fail("old goroutine builtin %q was removed; use actors and effects", id)
	}
	if prelude.Lookup(id) != nil {
		return "P[" + q(id) + "]"
	}
	return "R[" + q(id) + "]"
}

func (p *parser) export(id string) {
	if p.module == "" || id[0] == '$' {
		return
	}
	v := p.name(id)
	field := p.module + "[" + q(id) + "]"
	p.emit("%s = %s", field, v)
	p.modules[p.module][id] = field
	// Imported submodules are resolved by field expression, not local name.
	if members, ok := p.modules[v]; ok {
		p.modules[field] = members
	} else {
		delete(p.modules, field)
	}
}

func (p *parser) modDecl() {
	if !moduleName.MatchString(p.peek()) {
		p.fail("expected uppercase or private module name, got %q", p.peek())
	}
	id := p.next()
	p.need(":")
	v := p.bind(id)
	if p.modules == nil {
		p.modules = make(map[string]map[string]string)
	}
	p.modules[v] = make(map[string]string)
	p.emit("local %s = {__module=true}", v)
	p.export(id)
	outer := p.module
	p.module = v
	nested := p.moduleHasNestedMod()
	p.push()
	if !nested {
		p.emit("do")
	}
	for _, actorName := range blockActorNames(p.t, p.i) {
		actorTarget := p.bind(actorName)
		p.emit("local %s", actorTarget)
	}
	p.block()
	if !nested {
		p.emit("end")
	}
	p.pop()
	p.module = outer
}

func (p *parser) moduleHasNestedMod() bool {
	depth := 0
	for i := p.i; i < len(p.t); i++ {
		tok := p.t[i]
		switch tok {
		case "INDENT":
			depth++
		case "DEDENT":
			depth--
			if depth == 0 {
				return false
			}
		case "mod":
			if depth > 0 {
				return true
			}
		}
	}
	return false
}

func (p *parser) useDecl() {
	if !moduleName.MatchString(p.peek()) {
		p.fail("expected module name, got %q", p.peek())
	}
	id := p.next()
	v := p.name(id)
	if v == "R["+q("FunTools")+"]" {
		if p.modules == nil {
			p.modules = make(map[string]map[string]string)
		}
		p.modules[v] = map[string]string{"wraps": v + "[" + q("wraps") + "]"}
	}
	if p.modules[v] == nil {
		p.fail("unknown module %q", id)
	}
	if len(p.scopes) == 0 {
		p.push()
	}
	p.usePath(id, v)
	p.need("\n")
}

func (p *parser) usePath(id, v string) {
	scope := p.scopes[len(p.scopes)-1]
	all := p.eat("...")
	if !all && !p.eat(".") {
		scope[id] = v
		return
	}
	members := p.modules[v]
	if members == nil {
		p.fail("%q is not a module", id)
	}
	if all {
		if p.foreign[v] {
			p.fail("foreign module %q needs explicit import names", id)
		}
		for key, field := range members {
			scope[key] = field
		}
		return
	}
	group := p.eat("{")
	for {
		key := p.peek()
		field, ok := members[key]
		if p.foreign[v] && matchID(key) {
			field, ok = v+"["+q(key)+"]", true
		}
		if !ok {
			p.fail("module %q has no public member %q", id, key)
		}
		p.next()
		p.usePath(key, field)
		if !group || !p.eat(",") || p.peek() == "}" {
			break
		}
	}
	if group {
		p.need("}")
	}
}
