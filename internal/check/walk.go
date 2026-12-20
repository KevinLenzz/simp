package check

import (
	"reflect"

	"simp/internal/ast"
	"simp/internal/diag"
)

// nilNode reports whether a node is missing, including an interface that
// holds a nil pointer: a tree built by hand can leave such a value behind.
func nilNode(n ast.Node) bool {
	if n == nil {
		return true
	}
	v := reflect.ValueOf(n)
	return v.Kind() == reflect.Pointer && v.IsNil()
}

// children returns the child nodes of n in source order. Nodes the checker
// does not know have no children.
func children(n ast.Node) []ast.Node {
	var out []ast.Node
	add := func(c ast.Node) {
		if !nilNode(c) {
			out = append(out, c)
		}
	}
	switch x := n.(type) {
	case *ast.File:
		for _, s := range x.Stmts {
			add(s)
		}
	case *ast.Str:
		for i := range x.Parts {
			add(&x.Parts[i])
		}
	case *ast.StrPart:
		add(x.Expr)
	case *ast.List:
		for _, item := range x.Items {
			add(item)
		}
	case *ast.Tuple:
		for _, item := range x.Items {
			add(item)
		}
	case *ast.MapLit:
		for i := range x.Entries {
			add(&x.Entries[i])
		}
	case *ast.MapEntry:
		add(x.Key)
		add(x.Value)
	case *ast.Unary:
		add(x.X)
	case *ast.Binary:
		add(x.L)
		add(x.R)
	case *ast.Call:
		add(x.Fn)
		for i := range x.Args {
			add(&x.Args[i])
		}
	case *ast.Arg:
		add(x.Value)
	case *ast.DotCall:
		add(x.Recv)
		for i := range x.Args {
			add(&x.Args[i])
		}
	case *ast.Field:
		add(x.Recv)
	case *ast.Index:
		add(x.Recv)
		add(x.Key)
	case *ast.TagExpr:
		for i := range x.Args {
			add(&x.Args[i])
		}
	case *ast.SpawnExpr:
		add(x.Target)
	case *ast.HandleExpr:
		for i := range x.Clauses {
			add(&x.Clauses[i])
		}
		for _, s := range x.Body {
			add(s)
		}
	case *ast.HandlerClause:
		for _, p := range x.Params {
			add(p)
		}
		add(x.Guard)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.Propagate:
		add(x.X)
	case *ast.Closure:
		add(&x.Params)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.PLit:
		add(x.Value)
	case *ast.PSeq:
		for _, item := range x.Items {
			add(item)
		}
		add(x.Rest)
	case *ast.PPrefix:
		add(x.Prefix)
		add(x.Rest)
	case *ast.PTag:
		for _, item := range x.Items {
			add(item)
		}
	case *ast.PMap:
		for _, k := range x.Keys {
			add(k)
		}
		for _, item := range x.Items {
			add(item)
		}
	case *ast.Params:
		for _, item := range x.Items {
			add(item)
		}
		for _, d := range x.Defaults {
			add(d)
		}
		if x.Rest != nil {
			add(x.Rest)
		}
		if x.Kw != nil {
			add(x.Kw)
		}
	case *ast.Decl:
		for _, d := range x.Decorators {
			add(d)
		}
		add(x.Value)
	case *ast.Destructure:
		add(x.Pattern)
		add(x.Value)
	case *ast.Assign:
		add(x.Target)
		add(x.Value)
	case *ast.TIndex:
		add(x.Recv)
		add(x.Key)
	case *ast.TField:
		add(x.Recv)
	case *ast.ExprStmt:
		add(x.X)
	case *ast.Return:
		add(x.Value)
	case *ast.Yield:
		add(x.Value)
	case *ast.Send:
		add(x.Ch)
		add(x.Value)
	case *ast.If:
		add(x.Cond)
		for _, s := range x.Then {
			add(s)
		}
		for i := range x.Elifs {
			add(&x.Elifs[i])
		}
		for _, s := range x.Else {
			add(s)
		}
	case *ast.IfExpr:
		add(x.Cond)
		for _, s := range x.Then {
			add(s)
		}
		for i := range x.Elifs {
			add(&x.Elifs[i])
		}
		for _, s := range x.Else {
			add(s)
		}
	case *ast.Elif:
		add(x.Cond)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.While:
		add(x.Cond)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.Loop:
		for _, s := range x.Body {
			add(s)
		}
	case *ast.For:
		add(x.Pattern)
		add(x.Iter)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.Match:
		for _, s := range x.Subjects {
			add(s)
		}
		for i := range x.Arms {
			add(&x.Arms[i])
		}
	case *ast.MatchExpr:
		for _, s := range x.Subjects {
			add(s)
		}
		for i := range x.Arms {
			add(&x.Arms[i])
		}
	case *ast.LoopExpr:
		add(x.Cond)
		add(x.Pattern)
		add(x.Iter)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.Break:
		add(x.Value)
	case *ast.TypeAlias:
	case *ast.MatchArm:
		add(x.Pattern)
		add(x.Guard)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.Labeled:
		for _, s := range x.Body {
			add(s)
		}
	case *ast.Mod:
		for _, s := range x.Body {
			add(s)
		}
	case *ast.Use:
		add(&x.Root)
	case *ast.UseItem:
		for i := range x.Group {
			add(&x.Group[i])
		}
		if x.Next != nil {
			add(x.Next)
		}
	case *ast.Fun:
		for _, d := range x.Decorators {
			add(d)
		}
		for i := range x.Clauses {
			add(&x.Clauses[i])
		}
	case *ast.Clause:
		add(&x.Params)
		add(x.Guard)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.EffectOp:
		add(&x.Params)
	case *ast.EffectDecl:
		for i := range x.Ops {
			add(&x.Ops[i])
		}
	case *ast.ActorState:
		add(x.Value)
	case *ast.ActorHandler:
		add(x.Pattern)
		add(x.Guard)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.ActorDecl:
		add(&x.Params)
		for i := range x.States {
			add(&x.States[i])
		}
		for i := range x.Handlers {
			add(&x.Handlers[i])
		}
	}
	return out
}

// Walk visits n and its descendants in source order. A visit that returns
// false stops the walk from descending into that node.
func Walk(n ast.Node, visit func(ast.Node) bool) { walk(n, visit) }

// walk visits n and its descendants in source order. A visit that returns
// false stops the walk from descending into that node.
func walk(n ast.Node, visit func(ast.Node) bool) {
	if nilNode(n) || !visit(n) {
		return
	}
	for _, c := range children(n) {
		walk(c, visit)
	}
}

// firstBlocking returns the span of the first blocking operation inside n:
// an actor ask call or an effect operation that may suspend. Channel syntax
// has been removed.
func firstBlocking(n ast.Node) (diag.Span, bool) {
	var span diag.Span
	found := false
	walk(n, func(x ast.Node) bool {
		if found {
			return false
		}
		switch op := x.(type) {
		case *ast.Call:
			if id, ok := op.Fn.(*ast.Ident); ok && id.Name == "ask" {
				span, found = x.Span(), true
				return false
			}
		case *ast.DotCall:
			if op.Name == "ask" {
				span, found = x.Span(), true
				return false
			}
		}
		return true
	})
	return span, found
}
