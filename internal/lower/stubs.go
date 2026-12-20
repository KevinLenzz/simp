package lower

import (
	"fmt"

	"go.lsp.dev/protocol"

	"simp/internal/ast"
	"simp/internal/diag"
)

// PlanStubs decides which clauses and statements must be replaced by runtime
// panic stubs: for each error diagnostic, the innermost function clause or
// non-function, non-module statement whose range contains it. The message is
// "simp: <code>: <message> (<file>:<line>:<col>)"; the first error wins.
func PlanStubs(src *diag.Source, file *ast.File, errors []diag.Diagnostic) map[diag.Span]string {
	stubs := map[diag.Span]string{}
	if src == nil || file == nil {
		return stubs
	}
	name := src.Name
	if name == "" {
		name = "<source>"
	}
	for _, d := range errors {
		if !isError(d) {
			continue
		}
		start := byteOffset(src, d.Range.Start.Line, d.Range.Start.Character)
		end := byteOffset(src, d.Range.End.Line, d.Range.End.Character)
		span, ok := stubNode(file, start, end)
		if !ok {
			continue
		}
		if _, done := stubs[span]; done {
			// The first error wins for a node several errors land in.
			continue
		}
		stubs[span] = fmt.Sprintf("simp: %s: %s (%s:%d:%d)",
			diag.CodeOf(d), diag.MessageOf(d), name, d.Range.Start.Line+1, d.Range.Start.Character+1)
	}
	return stubs
}

// isError reports whether a diagnostic blocks compilation. An unset severity
// counts as an error, as LSP clients do.
func isError(d diag.Diagnostic) bool {
	return d.Severity == 0 || d.Severity == protocol.DiagnosticSeverityError
}

// byteOffset converts an LSP position, whose column counts UTF-16 code units,
// to a byte offset of the source.
func byteOffset(src *diag.Source, row, char uint32) int {
	line, start, ok := src.Line(row)
	if !ok {
		return len(src.Text)
	}
	col := src.ByteColumn(row, char)
	if col > len(line) {
		col = len(line)
	}
	return start + col
}

// contains reports whether a node covers the byte range of a diagnostic.
func contains(s diag.Span, start, end int) bool {
	return s.StartByte <= start && end <= s.EndByte
}

// stubNode returns the span of the innermost clause or statement that covers
// the byte range. Function and module declarations are never stubbed as a
// whole: only their clauses and inner statements are.
func stubNode(n ast.Node, start, end int) (diag.Span, bool) {
	if n == nil {
		return diag.Span{}, false
	}
	// The file node is the search root: a diagnostic may point past its last
	// token, and it is never a stub target itself.
	if _, root := n.(*ast.File); !root && !contains(n.Span(), start, end) {
		return diag.Span{}, false
	}
	var span diag.Span
	found := false
	children(n, func(c ast.Node) bool {
		if s, ok := stubNode(c, start, end); ok {
			span, found = s, true
			return false
		}
		return true
	})
	if found {
		return span, true
	}
	switch n.(type) {
	case *ast.Fun, *ast.Mod:
		return diag.Span{}, false
	case *ast.Clause:
		return n.Span(), true
	}
	if _, ok := n.(ast.Stmt); ok {
		return n.Span(), true
	}
	return diag.Span{}, false
}

// children visits the direct children of a node in source order. It stops at
// the first child visit that reports false.
func children(n ast.Node, visit func(ast.Node) bool) {
	ok := true
	walk := func(c ast.Node) {
		if !ok || c == nil {
			return
		}
		ok = visit(c)
	}
	walkExprs := func(es []ast.Expr) {
		for _, e := range es {
			walk(e)
		}
	}
	walkStmts := func(ss []ast.Stmt) {
		for _, s := range ss {
			walk(s)
		}
	}
	walkArgs := func(as []ast.Arg) {
		for i := range as {
			walk(as[i].Value)
		}
	}
	walkPatterns := func(ps []ast.Pattern) {
		for _, p := range ps {
			walk(p)
		}
	}
	walkParams := func(p ast.Params) {
		walkPatterns(p.Items)
		walkExprs(p.Defaults)
		if p.Rest != nil {
			walk(p.Rest)
		}
		if p.Kw != nil {
			walk(p.Kw)
		}
	}
	walkTarget := func(t ast.Target) {
		switch t := t.(type) {
		case *ast.TIndex:
			walk(t.Recv)
			walk(t.Key)
		case *ast.TField:
			walk(t.Recv)
		}
	}

	switch x := n.(type) {
	case *ast.File:
		walkStmts(x.Stmts)
	case *ast.Decl:
		walkExprs(x.Decorators)
		walk(x.Value)
	case *ast.Destructure:
		walk(x.Pattern)
		walk(x.Value)
	case *ast.Assign:
		walkTarget(x.Target)
		walk(x.Value)
	case *ast.ExprStmt:
		walk(x.X)
	case *ast.Return:
		walk(x.Value)
	case *ast.Yield:
		walk(x.Value)
	case *ast.Send:
		walk(x.Ch)
		walk(x.Value)
	case *ast.If:
		walk(x.Cond)
		walkStmts(x.Then)
		for i := range x.Elifs {
			walk(x.Elifs[i].Cond)
			walkStmts(x.Elifs[i].Body)
		}
		walkStmts(x.Else)
	case *ast.IfExpr:
		walk(x.Cond)
		walkStmts(x.Then)
		for i := range x.Elifs {
			walk(x.Elifs[i].Cond)
			walkStmts(x.Elifs[i].Body)
		}
		walkStmts(x.Else)
	case *ast.While:
		walk(x.Cond)
		walkStmts(x.Body)
	case *ast.Loop:
		walkStmts(x.Body)
	case *ast.For:
		walk(x.Pattern)
		walk(x.Iter)
		walkStmts(x.Body)
	case *ast.Match:
		walkExprs(x.Subjects)
		for i := range x.Arms {
			walk(x.Arms[i].Pattern)
			walk(x.Arms[i].Guard)
			walkStmts(x.Arms[i].Body)
		}
	case *ast.Labeled:
		walkStmts(x.Body)
	case *ast.Mod:
		walkStmts(x.Body)
	case *ast.Fun:
		walkExprs(x.Decorators)
		for i := range x.Clauses {
			walk(&x.Clauses[i])
		}
	case *ast.Clause:
		walkParams(x.Params)
		walk(x.Guard)
		walkStmts(x.Body)
	case *ast.Str:
		for _, part := range x.Parts {
			walk(part.Expr)
		}
	case *ast.List:
		walkExprs(x.Items)
	case *ast.Tuple:
		walkExprs(x.Items)
	case *ast.MapLit:
		for i := range x.Entries {
			walk(x.Entries[i].Key)
			walk(x.Entries[i].Value)
		}
	case *ast.Unary:
		walk(x.X)
	case *ast.Binary:
		walk(x.L)
		walk(x.R)
	case *ast.Call:
		walk(x.Fn)
		walkArgs(x.Args)
	case *ast.DotCall:
		walk(x.Recv)
		walkArgs(x.Args)
	case *ast.Field:
		walk(x.Recv)
	case *ast.Index:
		walk(x.Recv)
		walk(x.Key)
	case *ast.Propagate:
		walk(x.X)
	case *ast.MatchExpr:
		walkExprs(x.Subjects)
		for i := range x.Arms {
			walk(x.Arms[i].Pattern)
			walk(x.Arms[i].Guard)
			walkStmts(x.Arms[i].Body)
		}
	case *ast.HandleExpr:
		for i := range x.Clauses {
			walkPatterns(x.Clauses[i].Params)
			walk(x.Clauses[i].Guard)
			walkStmts(x.Clauses[i].Body)
		}
		walkStmts(x.Body)
	case *ast.TagExpr:
		walkArgs(x.Args)
	case *ast.SpawnExpr:
		walk(x.Target)
	case *ast.EffectDecl:
		for i := range x.Ops {
			walkParams(x.Ops[i].Params)
		}
	case *ast.LoopExpr:
		walk(x.Cond)
		walk(x.Pattern)
		walk(x.Iter)
		walkStmts(x.Body)
	case *ast.Break:
		walk(x.Value)
	case *ast.TypeAlias:
	case *ast.Closure:
		walkParams(x.Params)
		walkStmts(x.Body)
	case *ast.PLit:
		walk(x.Value)
	case *ast.PSeq:
		walkPatterns(x.Items)
		walk(x.Rest)
	case *ast.PPrefix:
		walk(x.Prefix)
		walk(x.Rest)
	case *ast.PTag:
		walkPatterns(x.Items)
	case *ast.PMap:
		walkExprs(x.Keys)
		walkPatterns(x.Items)
	}
}
