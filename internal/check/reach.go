package check

import "simp/internal/ast"

// Reachable reports, for every function a unit declares, whether it can
// execute. A function runs when a top level statement refers to it, when it is
// public and declared outside a function body, or when a function that runs
// refers to it. Anything else is dead code the backend may drop.
//
// The analysis is conservative: a name resolves to every function of that
// name, whatever scope it lives in, a member access counts as a reference to
// its name, and an operator is always reachable because the runtime dispatches
// it by name. Functions nested in a function that cannot run stay unreachable
// unless something else refers to them.
func Reachable(file *ast.File) map[*ast.Fun]bool {
	reach := make(map[*ast.Fun]bool)
	if file == nil {
		return reach
	}
	w := &reachWalker{byName: make(map[string][]*ast.Fun), nested: make(map[*ast.Fun]bool)}
	w.collect(file, false)

	var queue []*ast.Fun
	mark := func(f *ast.Fun) {
		if reach[f] {
			return
		}
		reach[f] = true
		queue = append(queue, f)
	}
	refer := func(names []string) {
		for _, name := range names {
			for _, f := range w.byName[name] {
				mark(f)
			}
		}
	}

	for _, f := range w.all {
		if f.IsOp || (!w.nested[f] && !isPrivate(f.Name)) {
			mark(f)
		}
	}
	var refs refList
	for _, s := range file.Stmts {
		refs.node(s)
	}
	refer(refs.names)

	for len(queue) > 0 {
		f := queue[0]
		queue = queue[1:]
		var refs refList
		for _, d := range f.Decorators {
			refs.node(d)
		}
		for i := range f.Clauses {
			refs.node(&f.Clauses[i])
		}
		refer(refs.names)
	}
	for _, f := range w.all {
		if _, ok := reach[f]; !ok {
			reach[f] = false
		}
	}
	return reach
}

// reachWalker indexes the functions of a unit.
type reachWalker struct {
	all    []*ast.Fun
	byName map[string][]*ast.Fun
	// nested holds the functions declared inside a function or closure body.
	nested map[*ast.Fun]bool
}

// collect records every function below n. inFunc tells whether n is inside a
// function body.
func (w *reachWalker) collect(n ast.Node, inFunc bool) {
	if nilNode(n) {
		return
	}
	switch x := n.(type) {
	case *ast.Fun:
		w.all = append(w.all, x)
		w.byName[x.Name] = append(w.byName[x.Name], x)
		if inFunc {
			w.nested[x] = true
		}
		for _, d := range x.Decorators {
			w.collect(d, inFunc)
		}
		for i := range x.Clauses {
			w.collect(&x.Clauses[i], true)
		}
	case *ast.Closure:
		w.collect(&x.Params, true)
		for _, s := range x.Body {
			w.collect(s, true)
		}
	default:
		for _, c := range children(n) {
			w.collect(c, inFunc)
		}
	}
}

// refList collects the names a tree refers to.
type refList struct {
	names []string
}

// node walks n without entering the clauses of a function declaration: they
// only run when the function is called, and its decorators run with the
// declaration.
func (r *refList) node(n ast.Node) {
	if nilNode(n) {
		return
	}
	switch x := n.(type) {
	case *ast.Ident:
		r.names = append(r.names, x.Name)
	case *ast.Field:
		r.node(x.Recv)
		r.names = append(r.names, x.Name)
	case *ast.DotCall:
		r.node(x.Recv)
		r.names = append(r.names, x.Name)
		for i := range x.Args {
			r.node(x.Args[i].Value)
		}
	case *ast.Fun:
		for _, d := range x.Decorators {
			r.node(d)
		}
	default:
		for _, c := range children(n) {
			r.node(c)
		}
	}
}
