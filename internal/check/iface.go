package check

import (
	"simp/internal/ast"
	"simp/internal/diag"
)

// InterfaceOf collects the declarations a unit makes at its top level and in
// its modules: the names another unit can import. It reads declarations only,
// so it never reports anything and tolerates the placeholders a failed parse
// leaves behind.
func InterfaceOf(file *ast.File) *Interface {
	iface := &Interface{Members: make(map[string]*Symbol)}
	if file != nil {
		collectDecls(iface.Members, file.Stmts)
	}
	return iface
}

// collectDecls adds the declarations of a statement list to members. Control
// flow is not followed: what a branch declares is not a declaration of the
// unit, and neither is the body of a function.
func collectDecls(members map[string]*Symbol, stmts []ast.Stmt) {
	for _, s := range stmts {
		switch x := s.(type) {
		case *ast.Decl:
			putMember(members, x.Name, KindValue, x.NameSpan)
		case *ast.Destructure:
			collectPattern(members, x.Pattern)
		case *ast.Fun:
			// An operator is dispatched by the runtime, not by name.
			if !x.IsOp {
				putMember(members, x.Name, KindFunc, x.NameSpan)
			}
		case *ast.ActorDecl:
			putMember(members, x.Name, KindValue, x.NameSpan)
		case *ast.EffectDecl:
			sym := putMember(members, x.Name, KindModule, x.NameSpan)
			sym.Members = make(map[string]*Symbol)
			for i := range x.Ops {
				op := &x.Ops[i]
				sym.Members[op.Name] = &Symbol{Name: op.Name, Kind: KindFunc, Span: op.NameSpan}
			}
		case *ast.Mod:
			mod := putMember(members, x.Name, KindModule, x.NameSpan)
			if mod.Members == nil {
				mod.Members = make(map[string]*Symbol)
			}
			collectDecls(mod.Members, x.Body)
		}
	}
}

// collectPattern adds the variables a destructuring declaration binds.
func collectPattern(members map[string]*Symbol, p ast.Pattern) {
	switch x := p.(type) {
	case *ast.PVar:
		if x.Name != "_" {
			putMember(members, x.Name, KindValue, x.Span())
		}
	case *ast.PSeq:
		for _, item := range x.Items {
			collectPattern(members, item)
		}
		collectPattern(members, x.Rest)
	case *ast.PPrefix:
		collectPattern(members, x.Rest)
	case *ast.PTag:
		for _, item := range x.Items {
			collectPattern(members, item)
		}
	case *ast.PMap:
		for _, item := range x.Items {
			collectPattern(members, item)
		}
	}
}

func putMember(members map[string]*Symbol, name string, kind Kind, span diag.Span) *Symbol {
	sym := &Symbol{Name: name, Kind: kind, Span: span, Private: isPrivate(name)}
	members[name] = sym
	return sym
}
