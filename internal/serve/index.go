package serve

import (
	"sort"
	"strconv"
	"strings"

	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"

	"simp/internal/ast"
	"simp/internal/check"
	"simp/internal/diag"
	"simp/internal/prelude"
)

func uriFile(path string) uri.URI { return uri.File(path) }

func itoa(n int) string { return strconv.Itoa(n) }

func spanOr(a, b diag.Span) diag.Span {
	if a.EndByte > a.StartByte {
		return a
	}
	return b
}

// symKind classifies a symbol in the navigation index.
type symKind int

const (
	symUnknown symKind = iota
	symFunction
	symModule
	symVariable
	symParameter
	symBuiltin
)

func (k symKind) String() string {
	switch k {
	case symFunction:
		return "function"
	case symModule:
		return "module"
	case symVariable:
		return "variable"
	case symParameter:
		return "parameter"
	case symBuiltin:
		return "builtin"
	}
	return "symbol"
}

// indexSymbol is one definition the editor can navigate to and hover.
type indexSymbol struct {
	Name      string
	Kind      symKind
	File      string
	DefSpan   diag.Span
	FullSpan  diag.Span
	Doc       string
	HasDoc    bool
	Fun       *ast.Fun
	Mod       *ast.Mod
	Decl      *ast.Decl
	Members   map[string]*indexSymbol
	Private   bool
	Opaque    bool
	Top       bool
	Container string
	TypeText  string
	Signature *builtinSignature
	Prelude   bool
}

// indexOccurrence is one identifier occurrence and the symbol it resolves to.
type indexOccurrence struct {
	Name   string
	Span   diag.Span
	File   string
	Sym    *indexSymbol
	IsDecl bool
}

// scopeSnapshot is the set of names visible in one lexical range. It is
// recorded when a scope ends so completion can answer "what is visible here".
type scopeSnapshot struct {
	Span    diag.Span
	Visible map[string]*indexSymbol
}

// docIndex is the symbol and occurrence index of one open document.
type docIndex struct {
	types       *inference
	path        string
	src         *diag.Source
	file        *ast.File
	top         map[string]*indexSymbol
	all         []*indexSymbol
	occs        []*indexOccurrence
	maxEnd      []int
	hoverTokens []semanticToken
	scopes      []scopeSnapshot
	byDecl      map[*ast.Decl]*indexSymbol
	byFun       map[*ast.Fun]*indexSymbol
	byMod       map[*ast.Mod]*indexSymbol
	byPVar      map[*ast.PVar]*indexSymbol
	appliedUse  map[*ast.Use]bool
}

// workspaceIndex is the navigation view of every open document and every
// project file loaded from disk. The server event loop owns the snapshot.
type workspaceIndex struct {
	revision     uint64
	srv          *Server
	docs         map[string]*docIndex
	order        []string
	builtins     map[string]*indexSymbol
	builtinNames map[string]bool
	builtinMods  map[string]*indexSymbol
	fileModules  map[string]*indexSymbol
	opaqueMods   map[string]*indexSymbol
}

// buildIndex walks every open document and project file and resolves names
// across them.
func (s *Server) buildIndex() *workspaceIndex {
	rev := s.session.Revision()
	if s.index != nil && s.index.revision == rev {
		return s.index
	}
	types := newInference()
	w := &workspaceIndex{
		revision:     rev,
		srv:          s,
		docs:         map[string]*docIndex{},
		builtins:     map[string]*indexSymbol{},
		builtinNames: check.Globals(),
		builtinMods:  map[string]*indexSymbol{},
		fileModules:  map[string]*indexSymbol{},
		opaqueMods:   map[string]*indexSymbol{},
	}
	paths := s.indexPaths()
	for _, path := range paths {
		parsed := s.session.Parse(path)
		if parsed == nil || parsed.Source == nil || parsed.File == nil {
			continue
		}
		idx := &docIndex{
			types:      types,
			path:       path,
			src:        parsed.Source,
			file:       parsed.File,
			top:        map[string]*indexSymbol{},
			byDecl:     map[*ast.Decl]*indexSymbol{},
			byFun:      map[*ast.Fun]*indexSymbol{},
			byMod:      map[*ast.Mod]*indexSymbol{},
			byPVar:     map[*ast.PVar]*indexSymbol{},
			appliedUse: map[*ast.Use]bool{},
		}
		w.collectMembers(idx, parsed.File.Stmts, idx.top, "")
		w.docs[path] = idx
		w.order = append(w.order, path)
	}
	for _, path := range w.order {
		idx := w.docs[path]
		w.resolveDoc(idx)
		sort.SliceStable(idx.occs, func(i, j int) bool { return idx.occs[i].Span.StartByte < idx.occs[j].Span.StartByte })
		idx.maxEnd = make([]int, len(idx.occs))
		end := 0
		for i, o := range idx.occs {
			end = max(end, o.Span.EndByte)
			idx.maxEnd[i] = end
		}
	}
	s.index = w
	return w
}

// collectMembers creates the symbols declared directly in stmts. Direct
// statements are the members of a module, mirroring check.InterfaceOf.
func (w *workspaceIndex) collectMembers(idx *docIndex, stmts []ast.Stmt, target map[string]*indexSymbol, container string) {
	for _, st := range stmts {
		switch x := st.(type) {
		case *ast.Decl:
			sym := &indexSymbol{
				Name: x.Name, Kind: symVariable, File: idx.path,
				DefSpan: spanOr(x.NameSpan, x.Span()), FullSpan: x.Span(),
				Decl: x, Private: strings.HasPrefix(x.Name, "$"), Top: true,
				Container: container, TypeText: x.Type,
			}
			target[x.Name] = sym
			idx.all = append(idx.all, sym)
			idx.byDecl[x] = sym
		case *ast.Destructure:
			w.collectPatternSymbols(idx, x.Pattern, target, container, x.Span())
		case *ast.Fun:
			if x.IsOp {
				continue
			}
			sym := &indexSymbol{
				Name: x.Name, Kind: symFunction, File: idx.path,
				DefSpan: spanOr(x.NameSpan, x.Span()), FullSpan: x.Span(),
				Doc: x.Doc, HasDoc: x.HasDoc, Fun: x,
				Private: strings.HasPrefix(x.Name, "$"), Top: true, Container: container,
			}
			target[x.Name] = sym
			idx.all = append(idx.all, sym)
			idx.byFun[x] = sym
		case *ast.Mod:
			sym := &indexSymbol{
				Name: x.Name, Kind: symModule, File: idx.path,
				DefSpan: spanOr(x.NameSpan, x.Span()), FullSpan: x.Span(),
				Mod: x, Members: map[string]*indexSymbol{},
				Private: strings.HasPrefix(x.Name, "$"), Top: true, Container: container,
			}
			target[x.Name] = sym
			idx.all = append(idx.all, sym)
			idx.byMod[x] = sym
			childContainer := x.Name
			if container != "" {
				childContainer = container + "." + x.Name
			}
			w.collectMembers(idx, x.Body, sym.Members, childContainer)
		}
	}
}

func (w *workspaceIndex) collectPatternSymbols(idx *docIndex, pat ast.Pattern, target map[string]*indexSymbol, container string, full diag.Span) {
	switch x := pat.(type) {
	case *ast.PVar:
		if x.Name == "" || x.Name == "_" {
			return
		}
		sym := &indexSymbol{
			Name: x.Name, Kind: symVariable, File: idx.path,
			DefSpan: x.Span(), FullSpan: full, Private: strings.HasPrefix(x.Name, "$"),
			Top: true, Container: container, TypeText: x.Type,
		}
		target[x.Name] = sym
		idx.all = append(idx.all, sym)
		idx.byPVar[x] = sym
	case *ast.PSeq:
		for _, item := range x.Items {
			w.collectPatternSymbols(idx, item, target, container, full)
		}
		w.collectPatternSymbols(idx, x.Rest, target, container, full)
	case *ast.PPrefix:
		w.collectPatternSymbols(idx, x.Rest, target, container, full)
	case *ast.PTag:
		for _, item := range x.Items {
			w.collectPatternSymbols(idx, item, target, container, full)
		}
	case *ast.PMap:
		for _, item := range x.Items {
			w.collectPatternSymbols(idx, item, target, container, full)
		}
	}
}

// ---- lexical scopes ----

type nameScope struct {
	parent *nameScope
	syms   map[string]*indexSymbol
}

func newNameScope(parent *nameScope) *nameScope {
	return &nameScope{parent: parent, syms: map[string]*indexSymbol{}}
}

func (s *nameScope) set(name string, sym *indexSymbol) {
	if s == nil || name == "" || sym == nil {
		return
	}
	s.syms[name] = sym
}

func (s *nameScope) lookup(name string) (*indexSymbol, bool) {
	for cur := s; cur != nil; cur = cur.parent {
		if sym, ok := cur.syms[name]; ok {
			return sym, true
		}
	}
	return nil, false
}

func (s *nameScope) flatten() map[string]*indexSymbol {
	var chain []*nameScope
	for cur := s; cur != nil; cur = cur.parent {
		chain = append(chain, cur)
	}
	out := map[string]*indexSymbol{}
	for i := len(chain) - 1; i >= 0; i-- {
		for name, sym := range chain[i].syms {
			out[name] = sym
		}
	}
	return out
}

// walkCtx carries the state of the scope walk of one document.
type walkCtx struct {
	owner ast.Node
	w     *workspaceIndex
	idx   *docIndex
}

// resolveDoc seeds the file scope (declarations and imports) and walks every
// statement to record occurrences and scope snapshots.
func (w *workspaceIndex) resolveDoc(idx *docIndex) {
	if idx == nil || idx.file == nil {
		return
	}
	root := newNameScope(nil)
	for name, sym := range idx.top {
		root.set(name, sym)
	}
	ctx := &walkCtx{w: w, idx: idx}
	for _, st := range idx.file.Stmts {
		if use, ok := st.(*ast.Use); ok {
			w.applyUse(idx, root, use)
		}
	}
	ctx.walkStmts(root, idx.file.Stmts)
	idx.scopes = append(idx.scopes, scopeSnapshot{
		Span:    idx.src.Span(0, len(idx.src.Text)),
		Visible: root.flatten(),
	})
}

func (ctx *walkCtx) addOcc(name string, span diag.Span, sym *indexSymbol, isDecl bool) {
	if span.EndByte <= span.StartByte || name == "" {
		return
	}
	ctx.idx.occs = append(ctx.idx.occs, &indexOccurrence{
		Name: name, Span: span, File: ctx.idx.path, Sym: sym, IsDecl: isDecl,
	})
}

func (w *workspaceIndex) builtinSymbol(name string) *indexSymbol {
	if name == "C" || name == "Lua" {
		mod, _ := w.builtinModule(name)
		return mod
	}
	if sym, ok := w.builtins[name]; ok {
		return sym
	}
	sym := &indexSymbol{Name: name, Kind: symBuiltin, Container: "builtin"}
	if name == "print" {
		sym = standardFunction("builtin", "print", "*values: Any", "", "Write values separated by spaces, followed by a newline. Each value is formatted with `str`.")
	}
	if fn := prelude.Lookup(name); fn != nil {
		sym.Kind, sym.Fun, sym.Prelude = symFunction, fn, true
		sym.Container, sym.Doc, sym.HasDoc = "Prelude", fn.Doc, fn.HasDoc
	}
	if name == "wraps" {
		sym.Doc = "Copies the function metadata @name, @doc and @wrapped and returns the wrapper."
		sym.HasDoc = true
	}
	w.builtins[name] = sym
	return sym
}

func (ctx *walkCtx) lookup(sc *nameScope, name string) *indexSymbol {
	if sym, ok := sc.lookup(name); ok {
		return sym
	}
	if ctx.w.builtinNames[name] {
		return ctx.w.builtinSymbol(name)
	}
	return nil
}

func (ctx *walkCtx) recordIdent(sc *nameScope, id *ast.Ident, isDecl bool) *indexSymbol {
	if id == nil {
		return nil
	}
	sym := ctx.lookup(sc, id.Name)
	ctx.addOcc(id.Name, id.Span(), sym, isDecl)
	return sym
}

// applyUse resolves a use declaration in sc and records its name occurrences.
func (w *workspaceIndex) applyUse(idx *docIndex, sc *nameScope, use *ast.Use) {
	if use == nil || idx.appliedUse[use] {
		return
	}
	idx.appliedUse[use] = true
	rootSym := w.resolveModuleName(idx, sc, use.Root.Name)
	if rootSym == nil {
		w.addOccTo(idx, use.Root.Name, use.Root.NameSpan, nil, false)
		return
	}
	w.usePath(idx, sc, &use.Root, rootSym)
}

func (w *workspaceIndex) addOccTo(idx *docIndex, name string, span diag.Span, sym *indexSymbol, isDecl bool) {
	if span.EndByte <= span.StartByte || name == "" {
		return
	}
	idx.occs = append(idx.occs, &indexOccurrence{
		Name: name, Span: span, File: idx.path, Sym: sym, IsDecl: isDecl,
	})
}

func (w *workspaceIndex) usePath(idx *docIndex, sc *nameScope, item *ast.UseItem, sym *indexSymbol) {
	if item == nil {
		return
	}
	span := item.NameSpan
	if span.EndByte <= span.StartByte {
		span = item.Span()
	}
	w.addOccTo(idx, item.Name, span, sym, false)
	if item.All {
		if sym != nil && sym.Kind == symModule {
			for name, member := range sym.Members {
				if !member.Private {
					sc.set(name, member)
				}
			}
		}
		return
	}
	if len(item.Group) > 0 {
		for i := range item.Group {
			group := &item.Group[i]
			member := w.memberOf(sym, group.Name)
			if member == nil {
				member = w.unknownMember(group.Name, sym)
			}
			w.usePath(idx, sc, group, member)
		}
		return
	}
	if item.Next != nil {
		member := w.memberOf(sym, item.Next.Name)
		if member == nil {
			member = w.unknownMember(item.Next.Name, sym)
		}
		w.usePath(idx, sc, item.Next, member)
		return
	}
	if sym != nil {
		sc.set(item.Name, sym)
	}
}

func (w *workspaceIndex) unknownMember(name string, parent *indexSymbol) *indexSymbol {
	container := ""
	opaque := false
	if parent != nil {
		container = parent.Name
		opaque = parent.Opaque
	}
	return &indexSymbol{Name: name, Kind: symUnknown, Container: container, Opaque: opaque}
}

// resolveModuleName resolves the root of a use declaration: a module in scope,
// a builtin module, an open document named after the module, or an opaque
// dependency of the workspace manifest.
func (w *workspaceIndex) resolveModuleName(idx *docIndex, sc *nameScope, name string) *indexSymbol {
	if sym, ok := sc.lookup(name); ok && sym.Kind == symModule {
		return sym
	}
	if sym, ok := w.builtinModule(name); ok {
		return sym
	}
	for _, path := range w.order {
		if moduleName(path) != name {
			continue
		}
		dep := w.docs[path]
		if dep == nil {
			continue
		}
		if sym, ok := dep.top[name]; ok && sym.Kind == symModule {
			return sym
		}
		if sym, ok := w.fileModules[path]; ok {
			return sym
		}
		members := map[string]*indexSymbol{}
		for memberName, member := range dep.top {
			members[memberName] = member
		}
		sym := &indexSymbol{
			Name: name, Kind: symModule, File: path,
			DefSpan: diag.Span{}, FullSpan: diag.Span{}, Members: members, Top: true,
		}
		w.fileModules[path] = sym
		return sym
	}
	if w.srv != nil && w.srv.opaque[name] {
		if sym, ok := w.opaqueMods[name]; ok {
			return sym
		}
		sym := &indexSymbol{Name: name, Kind: symModule, Opaque: true, Members: map[string]*indexSymbol{}}
		w.opaqueMods[name] = sym
		return sym
	}
	return nil
}

func (w *workspaceIndex) builtinModule(name string) (*indexSymbol, bool) {
	if sym, ok := w.builtinMods[name]; ok {
		return sym, true
	}
	switch name {
	case "FunTools":
		members := map[string]*indexSymbol{}
		wraps := w.builtinSymbol("wraps")
		members["wraps"] = wraps
		sym := &indexSymbol{Name: "FunTools", Kind: symModule, Members: members, Container: "builtin"}
		w.builtinMods[name] = sym
		return sym, true
	case "C", "Lua":
		sym := standardModule(name)
		w.builtinMods[name] = sym
		return sym, true
	}
	return nil, false
}

// memberOf resolves a member of a module symbol. Members of opaque modules are
// created on demand so completion and hover stay useful without declarations.
func (w *workspaceIndex) memberOf(parent *indexSymbol, name string) *indexSymbol {
	if parent == nil || parent.Kind != symModule {
		return nil
	}
	if parent.Members == nil {
		parent.Members = map[string]*indexSymbol{}
	}
	if member, ok := parent.Members[name]; ok {
		return member
	}
	if parent.Opaque {
		member := &indexSymbol{Name: name, Kind: symUnknown, Opaque: true, Container: parent.Name}
		parent.Members[name] = member
		return member
	}
	return nil
}

// ---- statement and expression walk ----

func (ctx *walkCtx) walkScope(parent *nameScope, span diag.Span, seed map[string]*indexSymbol, fn func(sc *nameScope)) *nameScope {
	sc := newNameScope(parent)
	for name, sym := range seed {
		sc.set(name, sym)
	}
	fn(sc)
	ctx.idx.scopes = append(ctx.idx.scopes, scopeSnapshot{Span: span, Visible: sc.flatten()})
	return sc
}

func bodySpan(stmts []ast.Stmt, fallback diag.Span) diag.Span {
	if len(stmts) == 0 {
		return fallback
	}
	return diag.Between(stmts[0].Span(), stmts[len(stmts)-1].Span())
}

func (ctx *walkCtx) walkStmts(sc *nameScope, stmts []ast.Stmt) {
	for _, st := range stmts {
		ctx.walkStmt(sc, st)
	}
}

func (ctx *walkCtx) walkStmt(sc *nameScope, st ast.Stmt) {
	if st == nil {
		return
	}
	switch x := st.(type) {
	case *ast.ErrorStmt:
		return
	case *ast.Decl:
		sym := ctx.idx.byDecl[x]
		if sym == nil {
			sym = &indexSymbol{
				Name: x.Name, Kind: symVariable, File: ctx.idx.path,
				DefSpan: spanOr(x.NameSpan, x.Span()), FullSpan: x.Span(),
				Decl: x, Private: strings.HasPrefix(x.Name, "$"), TypeText: x.Type,
			}
			ctx.idx.byDecl[x] = sym
			ctx.idx.all = append(ctx.idx.all, sym)
		}
		for _, d := range x.Decorators {
			ctx.walkExpr(sc, d)
		}
		ctx.walkExpr(sc, x.Value)
		ctx.addOcc(x.Name, spanOr(x.NameSpan, x.Span()), sym, true)
		sc.set(x.Name, sym)
	case *ast.Destructure:
		ctx.walkExpr(sc, x.Value)
		ctx.bindPattern(sc, x.Pattern, symVariable, true)
		ctx.idx.project(x.Pattern, x.Value, nil)
	case *ast.Assign:
		ctx.walkTarget(sc, x.Target)
		ctx.walkExpr(sc, x.Value)
	case *ast.ExprStmt:
		if x.ImplicitReturn {
			ctx.idx.types.returns[ctx.owner] = append(ctx.idx.types.returns[ctx.owner], x.X)
		}
		ctx.walkExpr(sc, x.X)
	case *ast.Return:
		ctx.idx.types.returns[ctx.owner] = append(ctx.idx.types.returns[ctx.owner], x.Value)
		ctx.walkExpr(sc, x.Value)
	case *ast.Yield:
		ctx.walkExpr(sc, x.Value)
	case *ast.Go:
		ctx.walkExpr(sc, x.Call)
	case *ast.Send:
		ctx.walkExpr(sc, x.Ch)
		ctx.walkExpr(sc, x.Value)
	case *ast.If:
		ctx.walkExpr(sc, x.Cond)
		ctx.walkScope(sc, bodySpan(x.Then, x.Span()), nil, func(inner *nameScope) {
			ctx.walkStmts(inner, x.Then)
		})
		for i := range x.Elifs {
			e := &x.Elifs[i]
			ctx.walkExpr(sc, e.Cond)
			ctx.walkScope(sc, bodySpan(e.Body, e.Span()), nil, func(inner *nameScope) {
				ctx.walkStmts(inner, e.Body)
			})
		}
		if x.HasElse {
			ctx.walkScope(sc, bodySpan(x.Else, x.Span()), nil, func(inner *nameScope) {
				ctx.walkStmts(inner, x.Else)
			})
		}
	case *ast.While:
		ctx.walkExpr(sc, x.Cond)
		ctx.walkScope(sc, bodySpan(x.Body, x.Span()), nil, func(inner *nameScope) {
			ctx.walkStmts(inner, x.Body)
		})
	case *ast.Loop:
		ctx.walkScope(sc, bodySpan(x.Body, x.Span()), nil, func(inner *nameScope) {
			ctx.walkStmts(inner, x.Body)
		})
	case *ast.For:
		ctx.walkExpr(sc, x.Iter)
		ctx.walkScope(sc, x.Span(), nil, func(inner *nameScope) {
			ctx.bindPattern(inner, x.Pattern, symVariable, true)
			path := []step{{iterate: true}}
			if x.Enumerate {
				path = []step{{enumerate: true}, {iterate: true}}
			}
			ctx.idx.project(x.Pattern, x.Iter, path)
			ctx.walkStmts(inner, x.Body)
		})
	case *ast.Match:
		for _, subject := range x.Subjects {
			ctx.walkExpr(sc, subject)
		}
		for i := range x.Arms {
			arm := &x.Arms[i]
			ctx.walkScope(sc, arm.Span(), nil, func(inner *nameScope) {
				ctx.bindPattern(inner, arm.Pattern, symVariable, true)
				if len(x.Subjects) == 1 {
					ctx.idx.project(arm.Pattern, x.Subjects[0], nil)
				}
				ctx.walkExpr(inner, arm.Guard)
				ctx.walkStmts(inner, arm.Body)
			})
		}
	case *ast.Select:
		for i := range x.Cases {
			ctx.walkExpr(sc, x.Cases[i].Ch)
			ctx.walkExpr(sc, x.Cases[i].Value)
		}
		for i := range x.Cases {
			c := &x.Cases[i]
			ctx.walkScope(sc, c.Span(), nil, func(inner *nameScope) {
				if c.Binding != "" {
					sym := &indexSymbol{
						Name: c.Binding, Kind: symVariable, File: ctx.idx.path,
						DefSpan: spanOr(c.BindingSpan, c.Span()), FullSpan: c.Span(),
						Private: strings.HasPrefix(c.Binding, "$"),
					}
					ctx.idx.all = append(ctx.idx.all, sym)
					ctx.addOcc(c.Binding, spanOr(c.BindingSpan, c.Span()), sym, true)
					inner.set(c.Binding, sym)
				}
				ctx.walkStmts(inner, c.Body)
			})
		}
	case *ast.Break:
		ctx.walkExpr(sc, x.Value)
	case *ast.TypeAlias:
	case *ast.Labeled:
		ctx.walkScope(sc, x.Span(), nil, func(inner *nameScope) {
			ctx.walkStmts(inner, x.Body)
		})
	case *ast.Mod:
		sym := ctx.idx.byMod[x]
		if sym == nil {
			sym = &indexSymbol{
				Name: x.Name, Kind: symModule, File: ctx.idx.path,
				DefSpan: spanOr(x.NameSpan, x.Span()), FullSpan: x.Span(),
				Mod: x, Members: map[string]*indexSymbol{},
				Private: strings.HasPrefix(x.Name, "$"),
			}
			ctx.idx.byMod[x] = sym
			ctx.idx.all = append(ctx.idx.all, sym)
			ctx.w.collectMembers(ctx.idx, x.Body, sym.Members, x.Name)
		}
		ctx.addOcc(x.Name, spanOr(x.NameSpan, x.Span()), sym, true)
		sc.set(x.Name, sym)
		ctx.walkScope(sc, x.Span(), sym.Members, func(inner *nameScope) {
			ctx.walkStmts(inner, x.Body)
		})
	case *ast.Use:
		ctx.w.applyUse(ctx.idx, sc, x)
	case *ast.Fun:
		isOp := x.IsOp
		sym := ctx.idx.byFun[x]
		if !isOp && sym == nil {
			sym = &indexSymbol{
				Name: x.Name, Kind: symFunction, File: ctx.idx.path,
				DefSpan: spanOr(x.NameSpan, x.Span()), FullSpan: x.Span(),
				Doc: x.Doc, HasDoc: x.HasDoc, Fun: x,
				Private: strings.HasPrefix(x.Name, "$"),
			}
			ctx.idx.byFun[x] = sym
			ctx.idx.all = append(ctx.idx.all, sym)
		}
		if !isOp && sym != nil {
			ctx.addOcc(x.Name, spanOr(x.NameSpan, x.Span()), sym, true)
			sc.set(x.Name, sym)
		}
		for _, d := range x.Decorators {
			ctx.walkExpr(sc, d)
		}
		for i := range x.Clauses {
			cl := &x.Clauses[i]
			ctx.walkScope(sc, cl.Span(), nil, func(inner *nameScope) {
				prev := ctx.owner
				ctx.owner = cl
				ctx.bindParams(inner, cl.Params)
				ctx.walkExpr(inner, cl.Guard)
				ctx.walkStmts(inner, cl.Body)
				ctx.owner = prev
			})
		}
	}
}

func (ctx *walkCtx) bindParams(sc *nameScope, params ast.Params) {
	for i, item := range params.Items {
		if i < len(params.Defaults) && params.Defaults[i] != nil {
			ctx.walkExpr(sc, params.Defaults[i])
		}
		ctx.bindPattern(sc, item, symParameter, true)
	}
	if params.Rest != nil {
		ctx.bindPattern(sc, params.Rest, symParameter, true)
	}
	if params.Kw != nil {
		ctx.bindPattern(sc, params.Kw, symParameter, true)
	}
}

func (ctx *walkCtx) bindPattern(sc *nameScope, pat ast.Pattern, kind symKind, isDecl bool) {
	if pat == nil {
		return
	}
	switch x := pat.(type) {
	case *ast.PWild:
		return
	case *ast.PVar:
		if x.Name == "" || x.Name == "_" {
			return
		}
		sym := ctx.idx.byPVar[x]
		if sym == nil {
			sym = &indexSymbol{
				Name: x.Name, Kind: kind, File: ctx.idx.path,
				DefSpan: x.Span(), FullSpan: x.Span(), Private: strings.HasPrefix(x.Name, "$"),
				TypeText: x.Type,
			}
			ctx.idx.byPVar[x] = sym
			ctx.idx.all = append(ctx.idx.all, sym)
		} else if kind == symParameter {
			sym.Kind = symParameter
		}
		ctx.idx.types.vars[x] = sym
		if kind == symParameter {
			ctx.idx.types.params[sym] = x
		}
		ctx.addOcc(x.Name, x.Span(), sym, isDecl)
		sc.set(x.Name, sym)
	case *ast.PLit:
		if id, ok := x.Value.(*ast.Ident); ok {
			ctx.walkExpr(sc, id)
		}
	case *ast.PSeq:
		for _, item := range x.Items {
			ctx.bindPattern(sc, item, kind, isDecl)
		}
		ctx.bindPattern(sc, x.Rest, kind, isDecl)
	case *ast.PPrefix:
		ctx.walkExpr(sc, x.Prefix)
		ctx.bindPattern(sc, x.Rest, kind, isDecl)
	case *ast.PTag:
		for _, item := range x.Items {
			ctx.bindPattern(sc, item, kind, isDecl)
		}
	case *ast.PMap:
		for _, key := range x.Keys {
			ctx.walkExpr(sc, key)
		}
		for _, item := range x.Items {
			ctx.bindPattern(sc, item, kind, isDecl)
		}
	}
}

func (ctx *walkCtx) walkTarget(sc *nameScope, t ast.Target) {
	if t == nil {
		return
	}
	switch x := t.(type) {
	case *ast.TIdent:
		sym := ctx.lookup(sc, x.Name)
		ctx.addOcc(x.Name, x.Span(), sym, false)
	case *ast.TIndex:
		ctx.walkTarget(sc, x.Recv)
		ctx.walkExpr(sc, x.Key)
	case *ast.TField:
		ctx.walkTarget(sc, x.Recv)
	}
}

// walkExpr records occurrences inside e and returns the module or function
// symbol e denotes, when it denotes one.
func (ctx *walkCtx) walkExpr(sc *nameScope, e ast.Expr) *indexSymbol {
	if e == nil {
		return nil
	}
	switch x := e.(type) {
	case *ast.ErrorExpr:
		return nil
	case *ast.Ident:
		sym := ctx.lookup(sc, x.Name)
		ctx.idx.types.refs[x] = sym
		ctx.addOcc(x.Name, x.Span(), sym, false)
		return sym
	case *ast.Atom, *ast.Number, *ast.Bool:
		return nil
	case *ast.Str:
		for i := range x.Parts {
			ctx.walkExpr(sc, x.Parts[i].Expr)
		}
	case *ast.List:
		for _, item := range x.Items {
			ctx.walkExpr(sc, item)
		}
	case *ast.Tuple:
		for _, item := range x.Items {
			ctx.walkExpr(sc, item)
		}
	case *ast.MapLit:
		for i := range x.Entries {
			ctx.walkExpr(sc, x.Entries[i].Key)
			ctx.walkExpr(sc, x.Entries[i].Value)
		}
	case *ast.Unary:
		ctx.walkExpr(sc, x.X)
	case *ast.Binary:
		ctx.walkExpr(sc, x.L)
		ctx.walkExpr(sc, x.R)
	case *ast.Call:
		fn := ctx.walkExpr(sc, x.Fn)
		for i := range x.Args {
			ctx.walkExpr(sc, x.Args[i].Value)
		}
		ctx.idx.types.observe(fn, nil, x.Args)
	case *ast.DotCall:
		recv := ctx.walkExpr(sc, x.Recv)
		var target *indexSymbol
		if recv != nil && recv.Kind == symModule {
			target = ctx.w.memberOf(recv, x.Name)
		} else {
			// b.f(x) falls back to f(b, x): resolve the callable by name.
			if sym, ok := sc.lookup(x.Name); ok && (sym.Kind == symFunction || sym.Kind == symBuiltin) {
				target = sym
			} else if ctx.w.builtinNames[x.Name] {
				target = ctx.w.builtinSymbol(x.Name)
			}
		}
		ctx.idx.types.refs[x] = target
		var receiver ast.Expr
		if recv == nil || recv.Kind != symModule {
			receiver = x.Recv
		}
		if x.NameSpan.EndByte > x.NameSpan.StartByte {
			ctx.addOcc(x.Name, x.NameSpan, target, false)
		}
		for i := range x.Args {
			ctx.walkExpr(sc, x.Args[i].Value)
		}
		ctx.idx.types.observe(target, receiver, x.Args)
	case *ast.Field:
		recv := ctx.walkExpr(sc, x.Recv)
		if recv != nil && recv.Kind == symModule {
			target := ctx.w.memberOf(recv, x.Name)
			ctx.idx.types.refs[x] = target
			if x.NameSpan.EndByte > x.NameSpan.StartByte {
				ctx.addOcc(x.Name, x.NameSpan, target, false)
			}
			return target
		}
	case *ast.Index:
		ctx.walkExpr(sc, x.Recv)
		ctx.walkExpr(sc, x.Key)
	case *ast.Receive:
		ctx.walkExpr(sc, x.Ch)
	case *ast.Propagate:
		ctx.walkExpr(sc, x.X)
	case *ast.MatchExpr:
		for _, subject := range x.Subjects {
			ctx.walkExpr(sc, subject)
		}
		for i := range x.Arms {
			arm := &x.Arms[i]
			ctx.walkScope(sc, arm.Span(), nil, func(inner *nameScope) {
				ctx.bindPattern(inner, arm.Pattern, symVariable, true)
				if len(x.Subjects) == 1 {
					ctx.idx.project(arm.Pattern, x.Subjects[0], nil)
				}
				ctx.walkExpr(inner, arm.Guard)
				ctx.walkStmts(inner, arm.Body)
			})
		}
	case *ast.LoopExpr:
		ctx.walkExpr(sc, x.Cond)
		ctx.walkExpr(sc, x.Iter)
		ctx.walkScope(sc, x.Span(), nil, func(inner *nameScope) {
			if x.Pattern != nil {
				ctx.bindPattern(inner, x.Pattern, symVariable, true)
				path := []step{{iterate: true}}
				if x.Enumerate {
					path = []step{{enumerate: true}, {iterate: true}}
				}
				ctx.idx.project(x.Pattern, x.Iter, path)
			}
			ctx.walkStmts(inner, x.Body)
		})
	case *ast.IfExpr:
		ctx.walkExpr(sc, x.Cond)
		ctx.walkScope(sc, bodySpan(x.Then, x.Span()), nil, func(inner *nameScope) {
			ctx.walkStmts(inner, x.Then)
		})
		for i := range x.Elifs {
			e := &x.Elifs[i]
			ctx.walkExpr(sc, e.Cond)
			ctx.walkScope(sc, bodySpan(e.Body, e.Span()), nil, func(inner *nameScope) {
				ctx.walkStmts(inner, e.Body)
			})
		}
		if x.HasElse {
			ctx.walkScope(sc, bodySpan(x.Else, x.Span()), nil, func(inner *nameScope) {
				ctx.walkStmts(inner, x.Else)
			})
		}
	case *ast.Closure:
		ctx.walkScope(sc, x.Span(), nil, func(inner *nameScope) {
			prev := ctx.owner
			ctx.owner = x
			ctx.bindParams(inner, x.Params)
			ctx.walkStmts(inner, x.Body)
			ctx.owner = prev
		})
	}
	return nil
}

// ---- lookups on the finished index ----

// occurrenceAt finds the smallest occurrence covering the byte offset.
func (idx *docIndex) occurrenceAt(off int) *indexOccurrence {
	// Prefix maxima keep overlapping spans searchable. Prefer a containing
	// identifier over one immediately to the left of the cursor.
	var best, left *indexOccurrence
	n := sort.Search(len(idx.occs), func(i int) bool { return idx.occs[i].Span.StartByte > off })
	for i := n - 1; i >= 0 && idx.maxEnd[i] >= off; i-- {
		occ := idx.occs[i]
		if occ.Span.EndByte > off && (best == nil || spanSize(occ.Span) <= spanSize(best.Span)) {
			best = occ
		}
		if occ.Span.EndByte == off && (left == nil || spanSize(occ.Span) <= spanSize(left.Span)) {
			left = occ
		}
	}
	if best == nil {
		return left
	}
	return best
}

func spanSize(s diag.Span) int { return s.EndByte - s.StartByte }

func (w *workspaceIndex) uriFor(path string) string {
	if w.srv != nil {
		if u, ok := w.srv.docs[path]; ok {
			return string(u)
		}
	}
	return string(uriFile(path))
}

func (w *workspaceIndex) location(path string, span diag.Span) (protocol.Location, bool) {
	if path == "" {
		return protocol.Location{}, false
	}
	idx := w.docs[path]
	if idx == nil {
		return protocol.Location{}, false
	}
	return protocol.Location{URI: uriFile(path), Range: idx.src.Range(span)}, true
}

func (w *workspaceIndex) definitionOf(sym *indexSymbol) []protocol.Location {
	if sym == nil || sym.File == "" || sym.Kind == symBuiltin || sym.Kind == symUnknown {
		return nil
	}
	loc, ok := w.location(sym.File, sym.DefSpan)
	if !ok {
		return nil
	}
	return []protocol.Location{loc}
}

func (w *workspaceIndex) referencesTo(idxSym *indexSymbol, includeDecl bool) []protocol.Location {
	if idxSym == nil || idxSym.Kind == symBuiltin || idxSym.Kind == symUnknown {
		return nil
	}
	var out []protocol.Location
	seen := map[string]bool{}
	for _, path := range w.order {
		idx := w.docs[path]
		if idx == nil {
			continue
		}
		for _, occ := range idx.occs {
			if occ.Sym != idxSym {
				continue
			}
			if occ.IsDecl && !includeDecl {
				continue
			}
			key := path + ":" + itoa(occ.Span.StartByte) + ":" + itoa(occ.Span.EndByte)
			if seen[key] {
				continue
			}
			seen[key] = true
			out = append(out, protocol.Location{URI: uriFile(path), Range: idx.src.Range(occ.Span)})
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].URI != out[j].URI {
			return out[i].URI < out[j].URI
		}
		if out[i].Range.Start.Line != out[j].Range.Start.Line {
			return out[i].Range.Start.Line < out[j].Range.Start.Line
		}
		return out[i].Range.Start.Character < out[j].Range.Start.Character
	})
	return out
}

// visibleAt returns the visible names at a byte offset, choosing the smallest
// recorded scope snapshot that covers it.
func (idx *docIndex) visibleAt(off int) map[string]*indexSymbol {
	var best *scopeSnapshot
	for i := range idx.scopes {
		snap := &idx.scopes[i]
		if snap.Span.StartByte <= off && off <= snap.Span.EndByte {
			if best == nil || spanSize(snap.Span) <= spanSize(best.Span) {
				best = snap
			}
		}
	}
	if best != nil {
		return best.Visible
	}
	for i := len(idx.scopes) - 1; i >= 0; i-- {
		if idx.scopes[i].Span.StartByte == 0 {
			return idx.scopes[i].Visible
		}
	}
	return idx.top
}
