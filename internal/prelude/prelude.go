// Package prelude links the implicit Simp collection library to its Lua
// implementations. The same declarations supply editor signatures and docs.
package prelude

import (
	_ "embed"
	"fmt"
	"strings"
	"sync"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/parse"
)

//go:embed collections.simp
var source string

type library struct {
	functions map[string]*ast.Fun
	lua       string
}

var load = sync.OnceValue(func() library {
	file, diags := parse.Source(diag.NewSource("collections.simp", source))
	if len(diags) > 0 {
		panic(fmt.Sprintf("prelude: %v", diags[0]))
	}
	var b strings.Builder
	b.WriteString("local P = {}\n")
	functions := make(map[string]*ast.Fun)
	for _, st := range file.Stmts {
		fn := st.(*ast.Fun)
		if !fn.HasDoc || functions[fn.Name] != nil {
			panic("invalid prelude declaration: " + fn.Name)
		}
		functions[fn.Name] = fn
		// A direct Lua forwarding clause can bind the implementation
		// without allocating argument lists or rechecking every list element.
		target := ""
		for _, cl := range fn.Clauses {
			if len(cl.Body) != 1 || cl.Guard != nil || cl.Params.Rest != nil || cl.Params.Kw != nil {
				panic(fn.Name)
			}
			call := cl.Body[0].(*ast.Return).Value.(*ast.DotCall)
			if call.Recv.(*ast.Ident).Name != "Lua" || len(call.Args) != len(cl.Params.Items) || target != "" && target != call.Name {
				panic(fn.Name)
			}
			for i, arg := range call.Args {
				if arg.Kind != ast.ArgPos || arg.Value.(*ast.Ident).Name != cl.Params.Items[i].(*ast.PVar).Name {
					panic(fn.Name)
				}
			}
			target = call.Name
		}
		fmt.Fprintf(&b, "P[%q] = R.fn(%q,assert(R[%q]),%q)\n", fn.Name, fn.Name, target, fn.Doc)
	}
	return library{functions, b.String()}
})

func Lookup(name string) *ast.Fun { return load().functions[name] }
func Each(visit func(*ast.Fun)) {
	for _, f := range load().functions {
		visit(f)
	}
}
func Lua() string { return load().lua }
