package parse

import (
	"strconv"
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
)

// Dump renders a tree as an S-expression for tests and debugging. Spans are
// left out so that a dump is stable; the position tests read them from the
// nodes.
func Dump(n ast.Node) string {
	var b strings.Builder
	dumpNode(&b, n)
	return b.String()
}

func dumpNode(b *strings.Builder, n ast.Node) {
	switch x := n.(type) {
	case nil:
		b.WriteString("nil")
	case *ast.File:
		b.WriteString("(File")
		dumpList(b, x.Stmts)
		b.WriteString(")")
	case *ast.Ident:
		b.WriteString("(Ident " + x.Name + ")")
	case *ast.Atom:
		b.WriteString("(Atom " + x.Name + ")")
	case *ast.Number:
		b.WriteString("(Number " + x.Text + ")")
	case *ast.Bool:
		b.WriteString("(Bool " + strconv.FormatBool(x.Value) + ")")
	case *ast.Str:
		if x.Raw {
			b.WriteString("(Str raw")
		} else {
			b.WriteString("(Str")
		}
		for _, part := range x.Parts {
			if part.Expr != nil {
				b.WriteString(" (Interp ")
				dumpNode(b, part.Expr)
				b.WriteString(")")
			} else {
				b.WriteString(" (Text " + strconv.Quote(part.Text) + ")")
			}
		}
		b.WriteString(")")
	case *ast.List:
		b.WriteString("(List")
		dumpExprs(b, x.Items)
		b.WriteString(")")
	case *ast.Tuple:
		b.WriteString("(Tuple")
		dumpExprs(b, x.Items)
		b.WriteString(")")
	case *ast.MapLit:
		b.WriteString("(MapLit")
		if x.Type != "" {
			b.WriteString(" type=" + strconv.Quote(x.Type))
		}
		for _, e := range x.Entries {
			b.WriteString(" (Entry ")
			dumpNode(b, e.Key)
			b.WriteString(" ")
			dumpNode(b, e.Value)
			b.WriteString(")")
		}
		b.WriteString(")")
	case *ast.Unary:
		b.WriteString("(Unary " + x.Op + " ")
		dumpNode(b, x.X)
		b.WriteString(")")
	case *ast.Binary:
		b.WriteString("(Binary " + x.Op)
		if x.Negate {
			b.WriteString(" negate")
		}
		b.WriteString(" ")
		dumpNode(b, x.L)
		b.WriteString(" ")
		dumpNode(b, x.R)
		b.WriteString(")")
	case *ast.Call:
		b.WriteString("(Call ")
		dumpNode(b, x.Fn)
		dumpArgs(b, x.Args)
		b.WriteString(")")
	case *ast.DotCall:
		b.WriteString("(DotCall ")
		dumpNode(b, x.Recv)
		b.WriteString(" name=" + x.Name)
		dumpArgs(b, x.Args)
		b.WriteString(")")
	case *ast.Field:
		b.WriteString("(Field ")
		dumpNode(b, x.Recv)
		b.WriteString(" name=" + x.Name + ")")
	case *ast.Index:
		b.WriteString("(Index ")
		dumpNode(b, x.Recv)
		b.WriteString(" ")
		dumpNode(b, x.Key)
		b.WriteString(")")
	case *ast.TagExpr:
		b.WriteString("(Tag " + x.Name)
		dumpArgs(b, x.Args)
		b.WriteString(")")
	case *ast.SpawnExpr:
		b.WriteString("(Spawn ")
		dumpNode(b, x.Target)
		if x.Name != "" {
			b.WriteString(" as=" + x.Name)
		}
		b.WriteString(")")
	case *ast.HandleExpr:
		b.WriteString("(Handle " + x.Effect)
		for i := range x.Clauses {
			b.WriteString(" ")
			dumpNode(b, &x.Clauses[i])
		}
		b.WriteString(" (Body")
		dumpList(b, x.Body)
		b.WriteString("))")
	case *ast.HandlerClause:
		b.WriteString("(On " + x.Op)
		for _, p := range x.Params {
			b.WriteString(" ")
			dumpNode(b, p)
		}
		if x.Guard != nil {
			b.WriteString(" (Guard ")
			dumpNode(b, x.Guard)
			b.WriteString(")")
		}
		b.WriteString(" (Body")
		dumpList(b, x.Body)
		b.WriteString("))")
	case *ast.Propagate:
		b.WriteString("(Propagate ")
		dumpNode(b, x.X)
		b.WriteString(")")
	case *ast.Closure:
		b.WriteString("(Closure ")
		dumpParams(b, x.Params)
		dumpList(b, x.Body)
		b.WriteString(")")
	case *ast.ErrorExpr:
		b.WriteString("(ErrorExpr " + strconv.Quote(x.Message) + ")")
	case *ast.PWild:
		b.WriteString("(PWild)")
	case *ast.PVar:
		b.WriteString("(PVar " + x.Name)
		if x.Type != "" {
			b.WriteString(" type=" + strconv.Quote(x.Type))
		}
		b.WriteString(")")
	case *ast.PLit:
		b.WriteString("(PLit ")
		dumpNode(b, x.Value)
		b.WriteString(")")
	case *ast.PSeq:
		b.WriteString("(PSeq " + x.Kind)
		if x.Type != "" {
			b.WriteString(" type=" + strconv.Quote(x.Type))
		}
		dumpPatterns(b, x.Items)
		if x.Rest != nil {
			b.WriteString(" (Rest ")
			dumpNode(b, x.Rest)
			b.WriteString(")")
		}
		b.WriteString(")")
	case *ast.PPrefix:
		b.WriteString("(PPrefix ")
		dumpNode(b, x.Prefix)
		b.WriteString(" ")
		dumpNode(b, x.Rest)
		b.WriteString(")")
	case *ast.PTag:
		b.WriteString("(PTag " + x.Name)
		if x.Type != "" {
			b.WriteString(" type=" + strconv.Quote(x.Type))
		}
		dumpPatterns(b, x.Items)
		b.WriteString(")")
	case *ast.PMap:
		b.WriteString("(PMap")
		if x.Type != "" {
			b.WriteString(" type=" + strconv.Quote(x.Type))
		}
		for i, key := range x.Keys {
			b.WriteString(" (Key ")
			dumpNode(b, key)
			b.WriteString(") (Item ")
			if i < len(x.Items) {
				dumpNode(b, x.Items[i])
			} else {
				b.WriteString("nil")
			}
			b.WriteString(")")
		}
		b.WriteString(")")
	case *ast.Params:
		dumpParams(b, *x)
	case *ast.Decl:
		b.WriteString("(Decl name=" + x.Name)
		if x.Type != "" {
			b.WriteString(" type=" + strconv.Quote(x.Type))
		}
		for _, d := range x.Decorators {
			b.WriteString(" (Decorator ")
			dumpNode(b, d)
			b.WriteString(")")
		}
		b.WriteString(" ")
		dumpNode(b, x.Value)
		b.WriteString(")")
	case *ast.Destructure:
		b.WriteString("(Destructure ")
		dumpNode(b, x.Pattern)
		b.WriteString(" ")
		dumpNode(b, x.Value)
		b.WriteString(")")
	case *ast.Assign:
		b.WriteString("(Assign ")
		dumpNode(b, x.Target)
		b.WriteString(" ")
		dumpNode(b, x.Value)
		b.WriteString(")")
	case *ast.TIdent:
		b.WriteString("(TIdent " + x.Name + ")")
	case *ast.TIndex:
		b.WriteString("(TIndex ")
		dumpNode(b, x.Recv)
		b.WriteString(" ")
		dumpNode(b, x.Key)
		b.WriteString(")")
	case *ast.TField:
		b.WriteString("(TField ")
		dumpNode(b, x.Recv)
		b.WriteString(" name=" + x.Name + ")")
	case *ast.ExprStmt:
		b.WriteString("(ExprStmt")
		if x.ImplicitReturn {
			b.WriteString(" implicit")
		}
		b.WriteString(" ")
		dumpNode(b, x.X)
		b.WriteString(")")
	case *ast.Return:
		b.WriteString("(Return")
		if x.Value != nil {
			b.WriteString(" ")
			dumpNode(b, x.Value)
		}
		b.WriteString(")")
	case *ast.Yield:
		b.WriteString("(Yield")
		if x.Value != nil {
			b.WriteString(" ")
			dumpNode(b, x.Value)
		}
		b.WriteString(")")
	case *ast.Send:
		b.WriteString("(Send ")
		dumpNode(b, x.Ch)
		b.WriteString(" ")
		dumpNode(b, x.Value)
		b.WriteString(")")
	case *ast.If:
		b.WriteString("(If ")
		dumpNode(b, x.Cond)
		b.WriteString(" (Then")
		dumpList(b, x.Then)
		b.WriteString(")")
		for _, e := range x.Elifs {
			b.WriteString(" (Elif ")
			dumpNode(b, e.Cond)
			b.WriteString(" (Body")
			dumpList(b, e.Body)
			b.WriteString("))")
		}
		if x.HasElse {
			b.WriteString(" (Else")
			dumpList(b, x.Else)
			b.WriteString(")")
		}
		b.WriteString(")")
	case *ast.IfExpr:
		b.WriteString("(IfExpr ")
		dumpNode(b, x.Cond)
		b.WriteString(" (Then")
		dumpList(b, x.Then)
		b.WriteString(")")
		for _, e := range x.Elifs {
			b.WriteString(" (Elif ")
			dumpNode(b, e.Cond)
			b.WriteString(" (Body")
			dumpList(b, e.Body)
			b.WriteString("))")
		}
		if x.HasElse {
			b.WriteString(" (Else")
			dumpList(b, x.Else)
			b.WriteString(")")
		}
		b.WriteString(")")
	case *ast.While:
		b.WriteString("(While ")
		dumpNode(b, x.Cond)
		b.WriteString(" (Body")
		dumpList(b, x.Body)
		b.WriteString("))")
	case *ast.Loop:
		b.WriteString("(Loop (Body")
		dumpList(b, x.Body)
		b.WriteString("))")
	case *ast.For:
		b.WriteString("(For")
		if x.Enumerate {
			b.WriteString(" enumerate")
		}
		b.WriteString(" ")
		dumpNode(b, x.Pattern)
		b.WriteString(" ")
		dumpNode(b, x.Iter)
		b.WriteString(" (Body")
		dumpList(b, x.Body)
		b.WriteString("))")
	case *ast.Match:
		b.WriteString("(Match")
		for _, s := range x.Subjects {
			b.WriteString(" (Subject ")
			dumpNode(b, s)
			b.WriteString(")")
		}
		for _, arm := range x.Arms {
			b.WriteString(" (Arm ")
			dumpNode(b, arm.Pattern)
			if arm.Guard != nil {
				b.WriteString(" (Guard ")
				dumpNode(b, arm.Guard)
				b.WriteString(")")
			}
			if arm.Discard {
				b.WriteString(" discard")
			}
			b.WriteString(" (Body")
			dumpList(b, arm.Body)
			b.WriteString("))")
		}
		b.WriteString(")")
	case *ast.MatchExpr:
		b.WriteString("(MatchExpr")
		for _, s := range x.Subjects {
			b.WriteString(" (Subject ")
			dumpNode(b, s)
			b.WriteString(")")
		}
		for _, arm := range x.Arms {
			b.WriteString(" (Arm ")
			dumpNode(b, arm.Pattern)
			if arm.Guard != nil {
				b.WriteString(" (Guard ")
				dumpNode(b, arm.Guard)
				b.WriteString(")")
			}
			if arm.Discard {
				b.WriteString(" discard")
			}
			b.WriteString(" (Body")
			dumpList(b, arm.Body)
			b.WriteString("))")
		}
		b.WriteString(")")
	case *ast.Break:
		b.WriteString("(Break")
		if x.Label != "" {
			b.WriteString(" " + x.Label)
		}
		if x.Value != nil {
			b.WriteString(" ")
			dumpNode(b, x.Value)
		}
		b.WriteString(")")
	case *ast.LoopExpr:
		b.WriteString("(LoopExpr " + x.Kind)
		if x.Cond != nil {
			b.WriteString(" ")
			dumpNode(b, x.Cond)
		}
		if x.Pattern != nil {
			b.WriteString(" ")
			dumpNode(b, x.Pattern)
			b.WriteString(" ")
			dumpNode(b, x.Iter)
		}
		b.WriteString(" (Body")
		dumpList(b, x.Body)
		b.WriteString("))")
	case *ast.TypeAlias:
		b.WriteString("(TypeAlias " + x.Name)
		for _, g := range x.Generics {
			b.WriteString(" generic=" + g)
		}
		b.WriteString(" " + x.Type + ")")
	case *ast.Labeled:
		b.WriteString("(Labeled " + x.Name + " (Body")
		dumpList(b, x.Body)
		b.WriteString("))")
	case *ast.Mod:
		b.WriteString("(Mod " + x.Name + " (Body")
		dumpList(b, x.Body)
		b.WriteString("))")
	case *ast.Use:
		b.WriteString("(Use ")
		dumpUseItem(b, x.Root)
		b.WriteString(")")
	case *ast.UseItem:
		dumpUseItem(b, *x)
	case *ast.Clause:
		b.WriteString("(Clause ")
		dumpParams(b, x.Params)
		if x.Effects != "" {
			b.WriteString(" effects=" + strconv.Quote(x.Effects))
		}
		if x.Result != "" {
			b.WriteString(" result=" + strconv.Quote(x.Result))
		}
		if x.Guard != nil {
			b.WriteString(" (Guard ")
			dumpNode(b, x.Guard)
			b.WriteString(")")
		}
		b.WriteString(" (Body")
		dumpList(b, x.Body)
		b.WriteString("))")
	case *ast.Fun:
		b.WriteString("(Fun " + x.Name)
		if x.IsOp {
			b.WriteString(" op")
		}
		if x.HasDoc {
			b.WriteString(" doc=" + strconv.Quote(x.Doc))
		}
		for _, g := range x.Generics {
			b.WriteString(" generic=" + g)
		}
		for _, d := range x.Decorators {
			b.WriteString(" (Decorator ")
			dumpNode(b, d)
			b.WriteString(")")
		}
		for _, c := range x.Clauses {
			b.WriteString(" ")
			dumpNode(b, &c)
		}
		b.WriteString(")")
	case *ast.EffectOp:
		b.WriteString("(Op " + x.Name + " ")
		dumpParams(b, x.Params)
		if x.Result != "" {
			b.WriteString(" result=" + strconv.Quote(x.Result))
		}
		b.WriteString(")")
	case *ast.EffectDecl:
		b.WriteString("(Effect " + x.Name)
		for i := range x.Ops {
			b.WriteString(" ")
			dumpNode(b, &x.Ops[i])
		}
		b.WriteString(")")
	case *ast.ActorState:
		b.WriteString("(State " + x.Name)
		if x.Type != "" {
			b.WriteString(" type=" + strconv.Quote(x.Type))
		}
		b.WriteString(" ")
		dumpNode(b, x.Value)
		b.WriteString(")")
	case *ast.ActorHandler:
		b.WriteString("(On ")
		dumpNode(b, x.Pattern)
		if x.Guard != nil {
			b.WriteString(" (Guard ")
			dumpNode(b, x.Guard)
			b.WriteString(")")
		}
		b.WriteString(" (Body")
		dumpList(b, x.Body)
		b.WriteString("))")
	case *ast.ActorDecl:
		b.WriteString("(Actor " + x.Name)
		if len(x.Params.Items) > 0 || x.Params.Rest != nil || x.Params.Kw != nil {
			b.WriteString(" ")
			dumpParams(b, x.Params)
		}
		for i := range x.States {
			b.WriteString(" ")
			dumpNode(b, &x.States[i])
		}
		for i := range x.Handlers {
			b.WriteString(" ")
			dumpNode(b, &x.Handlers[i])
		}
		b.WriteString(")")
	case *ast.ErrorStmt:
		b.WriteString("(ErrorStmt " + strconv.Quote(x.Message) + ")")
	default:
		b.WriteString("(unknown)")
	}
}

func dumpList(b *strings.Builder, stmts []ast.Stmt) {
	for _, s := range stmts {
		b.WriteString(" ")
		dumpNode(b, s)
	}
}

func dumpExprs(b *strings.Builder, exprs []ast.Expr) {
	for _, e := range exprs {
		b.WriteString(" ")
		dumpNode(b, e)
	}
}

func dumpPatterns(b *strings.Builder, pats []ast.Pattern) {
	for _, p := range pats {
		b.WriteString(" ")
		dumpNode(b, p)
	}
}

func dumpArgs(b *strings.Builder, args []ast.Arg) {
	for _, a := range args {
		switch a.Kind {
		case ast.ArgSpread:
			b.WriteString(" (Arg spread ")
		case ast.ArgKwSpread:
			b.WriteString(" (Arg kwspread ")
		case ast.ArgNamed:
			b.WriteString(" (Arg named name=" + a.Name + " ")
		default:
			b.WriteString(" (Arg pos ")
		}
		dumpNode(b, a.Value)
		b.WriteString(")")
	}
}

func dumpParams(b *strings.Builder, params ast.Params) {
	b.WriteString("(Params")
	for _, item := range params.Items {
		b.WriteString(" (Item ")
		dumpNode(b, item)
		b.WriteString(")")
	}
	for _, d := range params.Defaults {
		if d != nil {
			b.WriteString(" (Default ")
			dumpNode(b, d)
			b.WriteString(")")
		}
	}
	if params.Rest != nil {
		b.WriteString(" (Rest *")
		dumpNode(b, params.Rest)
		b.WriteString(")")
	}
	if params.Kw != nil {
		b.WriteString(" (Kw **")
		dumpNode(b, params.Kw)
		b.WriteString(")")
	}
	b.WriteString(")")
}

func dumpUseItem(b *strings.Builder, item ast.UseItem) {
	b.WriteString("(Item " + item.Name)
	if item.All {
		b.WriteString(" ...")
	}
	for _, g := range item.Group {
		b.WriteString(" (Group ")
		dumpUseItem(b, g)
		b.WriteString(")")
	}
	if item.Next != nil {
		b.WriteString(" (Next ")
		dumpUseItem(b, *item.Next)
		b.WriteString(")")
	}
	b.WriteString(")")
}

// spanPtr returns the embedded span of a node, or nil for a node the parser
// does not build.
func spanPtr(n ast.Node) *diag.Span {
	switch x := n.(type) {
	case *ast.File:
		return &x.S
	case *ast.Ident:
		return &x.S
	case *ast.Atom:
		return &x.S
	case *ast.Number:
		return &x.S
	case *ast.Bool:
		return &x.S
	case *ast.Str:
		return &x.S
	case *ast.StrPart:
		return &x.S
	case *ast.List:
		return &x.S
	case *ast.Tuple:
		return &x.S
	case *ast.MapLit:
		return &x.S
	case *ast.MapEntry:
		return &x.S
	case *ast.Unary:
		return &x.S
	case *ast.Binary:
		return &x.S
	case *ast.Arg:
		return &x.S
	case *ast.Call:
		return &x.S
	case *ast.DotCall:
		return &x.S
	case *ast.Field:
		return &x.S
	case *ast.Index:
		return &x.S
	case *ast.TagExpr:
		return &x.S
	case *ast.SpawnExpr:
		return &x.S
	case *ast.HandleExpr:
		return &x.S
	case *ast.HandlerClause:
		return &x.S
	case *ast.Propagate:
		return &x.S
	case *ast.Closure:
		return &x.S
	case *ast.ErrorExpr:
		return &x.S
	case *ast.PWild:
		return &x.S
	case *ast.PVar:
		return &x.S
	case *ast.PLit:
		return &x.S
	case *ast.PSeq:
		return &x.S
	case *ast.PPrefix:
		return &x.S
	case *ast.PTag:
		return &x.S
	case *ast.PMap:
		return &x.S
	case *ast.Params:
		return &x.S
	case *ast.Decl:
		return &x.S
	case *ast.Destructure:
		return &x.S
	case *ast.Assign:
		return &x.S
	case *ast.TIdent:
		return &x.S
	case *ast.TIndex:
		return &x.S
	case *ast.TField:
		return &x.S
	case *ast.ExprStmt:
		return &x.S
	case *ast.Return:
		return &x.S
	case *ast.Yield:
		return &x.S
	case *ast.Send:
		return &x.S
	case *ast.Elif:
		return &x.S
	case *ast.If:
		return &x.S
	case *ast.IfExpr:
		return &x.S
	case *ast.MatchExpr:
		return &x.S
	case *ast.LoopExpr:
		return &x.S
	case *ast.TypeAlias:
		return &x.S
	case *ast.While:
		return &x.S
	case *ast.Loop:
		return &x.S
	case *ast.For:
		return &x.S
	case *ast.MatchArm:
		return &x.S
	case *ast.Match:
		return &x.S
	case *ast.Break:
		return &x.S
	case *ast.Labeled:
		return &x.S
	case *ast.Mod:
		return &x.S
	case *ast.UseItem:
		return &x.S
	case *ast.Use:
		return &x.S
	case *ast.Clause:
		return &x.S
	case *ast.Fun:
		return &x.S
	case *ast.EffectOp:
		return &x.S
	case *ast.EffectDecl:
		return &x.S
	case *ast.ActorState:
		return &x.S
	case *ast.ActorHandler:
		return &x.S
	case *ast.ActorDecl:
		return &x.S
	case *ast.ErrorStmt:
		return &x.S
	}
	return nil
}

// children returns the child nodes of n in source order.
func children(n ast.Node) []ast.Node {
	var out []ast.Node
	add := func(c ast.Node) {
		if c != nil {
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
		for _, e := range x.Items {
			add(e)
		}
	case *ast.Tuple:
		for _, e := range x.Items {
			add(e)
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
		for _, p := range x.Items {
			add(p)
		}
		if x.Rest != nil {
			add(x.Rest)
		}
	case *ast.PPrefix:
		add(x.Prefix)
		add(x.Rest)
	case *ast.PTag:
		for _, p := range x.Items {
			add(p)
		}
	case *ast.PMap:
		for _, k := range x.Keys {
			add(k)
		}
		for _, p := range x.Items {
			add(p)
		}
	case *ast.Params:
		for _, p := range x.Items {
			add(p)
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
	case *ast.MatchArm:
		add(x.Pattern)
		add(x.Guard)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.Break:
		add(x.Value)
	case *ast.LoopExpr:
		add(x.Cond)
		add(x.Pattern)
		add(x.Iter)
		for _, s := range x.Body {
			add(s)
		}
	case *ast.Labeled:
		for _, s := range x.Body {
			add(s)
		}
	case *ast.TypeAlias:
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

// shiftSpan moves a span by base bytes and recomputes its points.
func shiftSpan(s diag.Span, base int, src *diag.Source) diag.Span {
	return diag.Span{
		Start:     src.Point(s.StartByte + base),
		End:       src.Point(s.EndByte + base),
		StartByte: s.StartByte + base,
		EndByte:   s.EndByte + base,
	}
}

// rebase moves every span of a subtree parsed from a fragment onto the source.
func rebase(n ast.Node, base int, src *diag.Source) {
	if n == nil {
		return
	}
	if sp := spanPtr(n); sp != nil {
		*sp = shiftSpan(*sp, base, src)
	}
	// Member names are stored separately from the enclosing expression.
	switch x := n.(type) {
	case *ast.DotCall:
		x.NameSpan = shiftSpan(x.NameSpan, base, src)
	case *ast.Field:
		x.NameSpan = shiftSpan(x.NameSpan, base, src)
	}
	for _, c := range children(n) {
		rebase(c, base, src)
	}
}
