package serve

import (
	"fmt"
	"path/filepath"
	"sort"
	"strings"

	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/prelude"
	"simp/internal/syntax"
)

// ---- positions ----

func offsetInIndex(idx *docIndex, pos protocol.Position) int {
	if idx == nil || idx.src == nil {
		return 0
	}
	line, start, ok := idx.src.Line(pos.Line)
	if !ok {
		return len(idx.src.Text)
	}
	col := idx.src.ByteColumn(pos.Line, pos.Character)
	if col > len(line) {
		col = len(line)
	}
	return start + col
}

// docFor returns the index of the document that declares sym. Source snippets
// in signatures (literal patterns, type annotations) have to be read from the
// declaring file, not from the file that mentions the symbol.
func (w *workspaceIndex) docFor(sym *indexSymbol, fallback *docIndex) *docIndex {
	if sym != nil && sym.File != "" {
		if idx := w.docs[sym.File]; idx != nil {
			return idx
		}
	}
	return fallback
}

func textOfSpan(src *diag.Source, span diag.Span) string {
	if src == nil || span.StartByte < 0 || span.EndByte > len(src.Text) || span.StartByte >= span.EndByte {
		return ""
	}
	return src.Text[span.StartByte:span.EndByte]
}

// ---- hover ----

func (s *Server) hover(raw []byte) (*protocol.Hover, error) {
	var p protocol.HoverParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	w := s.buildIndex()
	idx := w.docs[p.TextDocument.URI.FsPath()]
	if idx == nil {
		return nil, nil
	}
	off := offsetInIndex(idx, p.Position)
	if occ := idx.occurrenceAt(off); occ != nil && occ.Sym != nil {
		md := symbolMarkdown(w.docFor(occ.Sym, idx), occ.Sym)
		rng := idx.src.Range(occ.Span)
		return &protocol.Hover{
			Contents: &protocol.MarkupContent{Kind: protocol.MarkupKindMarkdown, Value: md},
			Range:    &rng,
		}, nil
	}
	return lexicalHover(idx, off), nil
}

func lexicalHover(idx *docIndex, off int) *protocol.Hover {
	// The parser lexer treats a whole formatted string as one token. Returning
	// that range lets the editor reuse a literal hover across interpolations.
	if idx.hoverTokens == nil {
		scan := semanticScanner{src: idx.src}
		scan.scanCode(0, len(idx.src.Text))
		idx.hoverTokens = scan.tokens
	}
	i := sort.Search(len(idx.hoverTokens), func(i int) bool { return idx.hoverTokens[i].span.EndByte > off })
	if i == len(idx.hoverTokens) || idx.hoverTokens[i].span.StartByte > off {
		return nil
	}
	tok := idx.hoverTokens[i]
	var value string
	switch tok.kind {
	case tokString, tokStringMultiline, tokStringEscape, tokStringDelimiter:
		value = "String literal"
	case tokStringRaw:
		value = "Raw string (`...`)"
	case tokFormatStringBrace, tokFormatStringPrefix, tokCommentLine, tokCommentDelimiter:
		return nil
	default:
		value = lexicalHoverMarkdown(textOfSpan(idx.src, tok.span))
	}
	if value == "" {
		return nil
	}
	rng := idx.src.Range(tok.span)
	return &protocol.Hover{Contents: &protocol.MarkupContent{Kind: protocol.MarkupKindMarkdown, Value: value}, Range: &rng}
}

func lexicalHoverMarkdown(text string) string {
	switch {
	case semanticKeywords[text]:
		return "```simp\n" + text + "\n```\n\nSimp keyword"
	case strings.HasPrefix(text, "@") && len(text) > 1:
		return "```simp\n" + text + "\n```\n\nAtom"
	case numberToken(text):
		kind := "Int"
		if strings.ContainsAny(text, ".eE") {
			kind = "Decimal"
		}
		return "```simp\n" + text + "\n```\n\n" + kind
	case strings.HasPrefix(text, "\"") || strings.HasPrefix(text, "`"):
		if strings.HasPrefix(text, "`") {
			return "Raw string (`...`)"
		}
		return "String literal"
	case semanticOperators[text]:
		return "Operator `" + text + "`"
	}
	return ""
}

func symbolMarkdown(idx *docIndex, sym *indexSymbol) string {
	if sym == nil {
		return ""
	}
	switch sym.Kind {
	case symFunction:
		if sym.Fun != nil {
			return funMarkdown(idx, sym.Fun)
		}
		return "```simp\n" + sym.Name + "\n```\n\nFunction"
	case symModule:
		title := "mod " + sym.Name + ":"
		if sym.Opaque {
			title = "module " + sym.Name + " (external)"
		}
		return "```simp\n" + title + "\n```"
	case symVariable, symParameter:
		label := sym.Name
		if t := idx.types.display(sym); t != "" {
			label += ": " + t
		}
		return "```simp\n" + label + "\n```\n\n" + capitalize(sym.Kind.String())
	case symBuiltin:
		out := "```simp\nbuiltin " + sym.Name + "\n```"
		if sym.Signature != nil {
			out = "```simp\nfun " + sym.signatureLabel() + "=\n```"
		}
		if sym.HasDoc && sym.Doc != "" {
			out += "\n\n" + sym.Doc
		}
		return out
	case symUnknown:
		if sym.Opaque {
			return "```simp\n" + sym.Name + "\n```\n\nExternal member"
		}
	}
	return "```simp\n" + sym.Name + "\n```"
}

func capitalize(s string) string {
	if s == "" {
		return s
	}
	return strings.ToUpper(s[:1]) + s[1:]
}

func funMarkdown(idx *docIndex, fun *ast.Fun) string {
	var b strings.Builder
	b.WriteString("```simp\n")
	for i := range fun.Clauses {
		if i > 0 {
			b.WriteString("\n")
		}
		b.WriteString(funHeader(idx, fun, &fun.Clauses[i], true))
	}
	b.WriteString("\n```")
	if fun.HasDoc && strings.TrimSpace(fun.Doc) != "" {
		b.WriteString("\n\n---\n\n")
		b.WriteString(strings.TrimSpace(fun.Doc))
	}
	return b.String()
}

func funDetail(idx *docIndex, fun *ast.Fun) string {
	if fun == nil || len(fun.Clauses) == 0 {
		return ""
	}
	return funHeader(idx, fun, &fun.Clauses[0], true)
}

// funHeader renders the header of one clause: fun name'g(a: Int): Result =.
func funHeader(idx *docIndex, fun *ast.Fun, cl *ast.Clause, hover bool) string {
	var b strings.Builder
	if fun.IsOp {
		b.WriteString("op ")
	} else if hover {
		b.WriteString("fun ")
	}
	b.WriteString(fun.Name)
	for _, g := range fun.Generics {
		b.WriteString(g)
	}
	b.WriteString("(")
	b.WriteString(paramsLabel(idx, cl.Params))
	b.WriteString(")")
	result := cl.Result
	if result == "" && idx != nil && idx.types != nil {
		result = idx.types.result(cl)
	}
	if result != "" {
		b.WriteString(": ")
		b.WriteString(result)
	}
	if hover {
		b.WriteString(" =")
	}
	return b.String()
}

func paramsLabel(idx *docIndex, params ast.Params) string {
	var parts []string
	for i, item := range params.Items {
		label := patternLabel(idx, item)
		if i < len(params.Defaults) && params.Defaults[i] != nil {
			def := ""
			if idx != nil && idx.src != nil {
				def = strings.TrimSpace(textOfSpan(idx.src, params.Defaults[i].Span()))
			}
			if def == "" {
				def = "..."
			}
			label += " \\\\ " + def
		}
		parts = append(parts, label)
	}
	if params.Rest != nil {
		parts = append(parts, "*"+patternLabel(idx, params.Rest))
	}
	if params.Kw != nil {
		parts = append(parts, "**"+patternLabel(idx, params.Kw))
	}
	return strings.Join(parts, ", ")
}

func patternLabel(idx *docIndex, pat ast.Pattern) string {
	if pat == nil {
		return "_"
	}
	switch x := pat.(type) {
	case *ast.PWild:
		return "_"
	case *ast.PVar:
		if x.Type != "" {
			return x.Name + ": " + x.Type
		}
		if idx != nil && idx.types != nil {
			if sym := idx.byPVar[x]; sym != nil && sym.Kind == symParameter {
				if t := idx.types.display(sym); t != "" {
					return x.Name + ": " + t
				}
			}
		}
		return x.Name
	case *ast.PLit:
		if s := strings.TrimSpace(textOfSpan(idx.src, x.Span())); s != "" {
			return s
		}
		return "lit"
	case *ast.PSeq:
		open, close := "[", "]"
		if x.Kind == "Tuple" {
			open, close = "(", ")"
		}
		var items []string
		for _, item := range x.Items {
			items = append(items, patternLabel(idx, item))
		}
		body := strings.Join(items, ", ")
		if x.Rest != nil {
			body += " | " + patternLabel(idx, x.Rest)
		}
		out := open + body + close
		if x.Type != "" {
			out += ": " + x.Type
		}
		return out
	case *ast.PPrefix:
		if s := strings.TrimSpace(textOfSpan(idx.src, x.Span())); s != "" {
			return s
		}
		prefix := "..."
		if idx != nil && idx.src != nil && x.Prefix != nil {
			if s := strings.TrimSpace(textOfSpan(idx.src, x.Prefix.Span())); s != "" {
				prefix = s
			}
		}
		out := prefix + " <> " + patternLabel(idx, x.Rest)
		if x.Type != "" {
			out += ": " + x.Type
		}
		return out
	case *ast.PTag:
		var items []string
		for _, item := range x.Items {
			items = append(items, patternLabel(idx, item))
		}
		out := x.Name + "(" + strings.Join(items, ", ") + ")"
		if x.Type != "" {
			out += ": " + x.Type
		}
		return out
	case *ast.PMap:
		prefix := "{"
		if x.Type != "" {
			prefix = x.Type + "%{"
		}
		var parts []string
		for i := range x.Items {
			key := ""
			if i < len(x.Keys) {
				if s := strings.TrimSpace(textOfSpan(idx.src, x.Keys[i].Span())); s != "" {
					key = s + ": "
				}
			}
			parts = append(parts, key+patternLabel(idx, x.Items[i]))
		}
		return prefix + strings.Join(parts, ", ") + "}"
	}
	if s := strings.TrimSpace(textOfSpan(idx.src, pat.Span())); s != "" {
		return s
	}
	return "_"
}

// ---- definition, declaration, references, highlight ----

type positionQuery struct {
	uri protocol.TextDocumentIdentifier
	pos protocol.Position
}

func (s *Server) positionFromDefinition(raw []byte) (positionQuery, error) {
	var p protocol.DefinitionParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return positionQuery{}, err
	}
	return positionQuery{p.TextDocument, p.Position}, nil
}

func (s *Server) positionFromDeclaration(raw []byte) (positionQuery, error) {
	var p protocol.DeclarationParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return positionQuery{}, err
	}
	return positionQuery{p.TextDocument, p.Position}, nil
}

func (s *Server) definitionAt(q positionQuery) []protocol.Location {
	w := s.buildIndex()
	idx := w.docs[q.uri.URI.FsPath()]
	if idx == nil {
		return nil
	}
	occ := idx.occurrenceAt(offsetInIndex(idx, q.pos))
	if occ == nil {
		return nil
	}
	return w.definitionOf(occ.Sym)
}

func (s *Server) definition(raw []byte) (any, error) {
	q, err := s.positionFromDefinition(raw)
	if err != nil {
		return nil, err
	}
	return s.definitionAt(q), nil
}

func (s *Server) declaration(raw []byte) (any, error) {
	q, err := s.positionFromDeclaration(raw)
	if err != nil {
		return nil, err
	}
	return s.definitionAt(q), nil
}

func (s *Server) references(raw []byte) (any, error) {
	var p protocol.ReferenceParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	w := s.buildIndex()
	idx := w.docs[p.TextDocument.URI.FsPath()]
	if idx == nil {
		return []protocol.Location{}, nil
	}
	occ := idx.occurrenceAt(offsetInIndex(idx, p.Position))
	if occ == nil {
		return []protocol.Location{}, nil
	}
	return w.referencesTo(occ.Sym, p.Context.IncludeDeclaration), nil
}

func (s *Server) documentHighlight(raw []byte) (any, error) {
	var p protocol.DocumentHighlightParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	w := s.buildIndex()
	idx := w.docs[p.TextDocument.URI.FsPath()]
	if idx == nil {
		return []protocol.DocumentHighlight{}, nil
	}
	occ := idx.occurrenceAt(offsetInIndex(idx, p.Position))
	if occ == nil || occ.Sym == nil {
		return []protocol.DocumentHighlight{}, nil
	}
	var out []protocol.DocumentHighlight
	seen := map[int]bool{}
	for _, o := range idx.occs {
		if o.Sym != occ.Sym || seen[o.Span.StartByte] {
			continue
		}
		seen[o.Span.StartByte] = true
		kind := protocol.DocumentHighlightKindRead
		if o.IsDecl {
			kind = protocol.DocumentHighlightKindWrite
		}
		out = append(out, protocol.DocumentHighlight{Range: idx.src.Range(o.Span), Kind: kind})
	}
	return out, nil
}

// ---- completion ----

func isCompletionChar(c byte) bool {
	return c == '_' || c == '$' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9'
}

var completionKeywords = []string{
	"fun", "op", "mod", "use", "typedef", "if", "elif", "else", "while", "loop", "for", "efor",
	"in", "match", "when", "select", "case", "default", "break", "return",
	"yield", "go", "true", "false", "True", "False", "None", "and", "or",
	"not", "is",
}

func completionContext(text string, off int) (chain []string, partial string, dot bool) {
	if off > len(text) {
		off = len(text)
	}
	lineStart := strings.LastIndexByte(text[:off], '\n') + 1
	prefix := text[lineStart:off]
	j := len(prefix)
	for j > 0 && isCompletionChar(prefix[j-1]) {
		j--
	}
	partial = prefix[j:]
	before := strings.TrimRight(prefix[:j], " \t")
	if strings.HasSuffix(before, ".") {
		dot = true
		rest := strings.TrimRight(before[:len(before)-1], " \t")
		k := len(rest)
		for k > 0 && (isCompletionChar(rest[k-1]) || rest[k-1] == '.') {
			k--
		}
		chainText := rest[k:]
		if chainText != "" {
			chain = strings.Split(chainText, ".")
		}
	}
	return chain, partial, dot
}

func resolveReceiverChain(w *workspaceIndex, visible map[string]*indexSymbol, chain []string) *indexSymbol {
	if len(chain) == 0 {
		return nil
	}
	sym := visible[chain[0]]
	if sym == nil && w.builtinNames[chain[0]] {
		sym = w.builtinSymbol(chain[0])
	}
	for _, seg := range chain[1:] {
		if sym == nil || sym.Kind != symModule {
			return nil
		}
		sym = w.memberOf(sym, seg)
	}
	return sym
}

func completionKind(k symKind) protocol.CompletionItemKind {
	switch k {
	case symFunction, symBuiltin:
		return protocol.CompletionItemKindFunction
	case symModule:
		return protocol.CompletionItemKindModule
	case symVariable, symParameter:
		return protocol.CompletionItemKindVariable
	}
	return protocol.CompletionItemKindValue
}

func completionItemFor(idx *docIndex, sym *indexSymbol) protocol.CompletionItem {
	item := protocol.CompletionItem{Label: sym.Name, Kind: completionKind(sym.Kind)}
	detail := ""
	switch sym.Kind {
	case symFunction:
		if sym.Fun != nil {
			detail = funDetail(idx, sym.Fun)
			suffix := strings.TrimSuffix(strings.TrimPrefix(detail, "fun "+sym.Name), " =")
			item.LabelDetails = &protocol.CompletionItemLabelDetails{Detail: &suffix}
			if sym.Prelude {
				item.LabelDetails.Description = &sym.Container
				detail = strings.TrimSuffix(detail, " =")
			}
		} else {
			detail = "function"
		}
	case symModule:
		detail = "mod " + sym.Name
		if sym.Opaque {
			detail = "external module " + sym.Name
		}
	case symVariable, symParameter:
		if t := idx.types.display(sym); t != "" {
			detail = t
		} else {
			detail = sym.Kind.String()
		}
	case symBuiltin:
		detail = "builtin"
		if sym.Signature != nil {
			detail = "fun " + sym.signatureLabel()
		}
	case symUnknown:
		detail = "external"
	}
	if detail != "" {
		item.Detail = protocol.NewOptional(detail)
	}
	if sym.HasDoc && strings.TrimSpace(sym.Doc) != "" {
		item.Documentation = &protocol.MarkupContent{Kind: protocol.MarkupKindMarkdown, Value: strings.TrimSpace(sym.Doc)}
	}
	return item
}

// Each open group owns a module path and its own set of selected siblings.
// Scan only up to the cursor: auto-inserted closing braces must not pop it.
func importContext(text string) (parent, partial string, used map[string]bool, ok bool) {
	start := len(text)
	for {
		i := strings.LastIndexByte(text[:start], '\n') + 1
		line := strings.TrimLeft(text[i:start], " \t")
		if strings.HasPrefix(line, "pub ") || strings.HasPrefix(line, "pub\t") {
			line = strings.TrimLeft(line[3:], " \t")
		}
		if strings.HasPrefix(line, "use ") || strings.HasPrefix(line, "use\t") {
			text = text[start-len(line)+3:]
			break
		}
		if i == 0 || strings.ContainsAny(line, "=():;\"`") {
			return
		}
		start = i - 1
	}
	type group struct {
		base, item string
		selected   map[string]bool
	}
	stack := []group{{selected: map[string]bool{}}}
	for i := 0; i < len(text); {
		g := &stack[len(stack)-1]
		if strings.HasPrefix(text[i:], "//") {
			end := strings.IndexByte(text[i:], '\n')
			if end < 0 {
				return
			}
			i += end
		}
		if isCompletionChar(text[i]) {
			j := i
			for i < len(text) && isCompletionChar(text[i]) {
				i++
			}
			partial = text[j:i]
			if g.item == "" {
				g.item = partial
			}
			continue
		}
		switch text[i] {
		case '\n':
			if len(stack) == 1 {
				return
			}
		case ' ', '\t', '\r':
		case '.':
			if partial != "" {
				parent = strings.TrimPrefix(parent+"."+partial, ".")
				partial = ""
			}
		case '{':
			stack = append(stack, group{base: parent, selected: map[string]bool{}})
		case '}':
			if len(stack) == 1 {
				return
			}
			stack = stack[:len(stack)-1]
			parent, partial = stack[len(stack)-1].base, ""
		case ',':
			if len(stack) == 1 {
				return
			}
			g.selected[g.item] = true
			g.item, parent, partial = "", g.base, ""
		default:
			return
		}
		i++
	}
	g := stack[len(stack)-1]
	if parent == g.base {
		used = g.selected
	}
	return parent, partial, used, true
}

func (w *workspaceIndex) importCandidates(idx *docIndex, off int, visible map[string]*indexSymbol, add func(*indexSymbol)) bool {
	parent, partial, used, ok := importContext(idx.src.Text[:off])
	if !ok {
		return false
	}
	roots := map[string]*indexSymbol{}
	for _, name := range []string{"FunTools", "Lua", "C"} {
		roots[name], _ = w.builtinModule(name)
	}
	for name := range w.srv.opaque {
		roots[name] = &indexSymbol{Name: name, Kind: symModule, Opaque: true}
	}
	root := w.srv.fileRoot[idx.path]
	dir := filepath.Dir(idx.path)
	if root != "" && dir != root {
		dir = filepath.Join(root, "src")
	}
	for _, file := range w.order {
		name := moduleName(file)
		if file == idx.path || name == "main" || name == "lib" || name == "" {
			continue
		}
		if file != filepath.Join(dir, name+".simp") && file != filepath.Join(dir, name, "mod.simp") {
			continue
		}
		mod := w.docs[file].top[name]
		if mod == nil || mod.Kind != symModule {
			mod = &indexSymbol{Name: name, Kind: symModule, File: file, Members: w.docs[file].top}
		}
		roots[name] = mod
	}
	for name, sym := range visible {
		if sym.Kind == symModule {
			roots[name] = sym
		}
	}
	candidates := roots
	if parent != "" {
		for _, part := range strings.Split(parent, ".") {
			mod := candidates[strings.TrimSpace(part)]
			if mod == nil || mod.Kind != symModule || mod.Private {
				return true
			}
			candidates = mod.Members
		}
	}
	for name, sym := range candidates {
		if !used[name] && !sym.Private && !strings.HasPrefix(name, "$") && strings.HasPrefix(strings.ToLower(name), strings.ToLower(partial)) {
			add(sym)
		}
	}
	return true
}

func (s *Server) completion(raw []byte) (any, error) {
	var p protocol.CompletionParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	w := s.buildIndex()
	idx := w.docs[p.TextDocument.URI.FsPath()]
	if idx == nil {
		return []protocol.CompletionItem{}, nil
	}
	off := offsetInIndex(idx, p.Position)
	chain, _, dot := completionContext(idx.src.Text, off)
	visible := idx.visibleAt(off)
	items := map[string]protocol.CompletionItem{}
	addSym := func(sym *indexSymbol) {
		if sym == nil || sym.Name == "" {
			return
		}
		if _, exists := items[sym.Name]; exists {
			return
		}
		items[sym.Name] = completionItemFor(w.docFor(sym, idx), sym)
	}
	if w.importCandidates(idx, off, visible, addSym) {
		// Only importable symbols belong here.
	} else if trigger := p.Context.TriggerCharacter; trigger != nil && (*trigger == "{" || *trigger == ",") {
		return []protocol.CompletionItem{}, nil
	} else if dot {
		recv := resolveReceiverChain(w, visible, chain)
		if recv != nil && recv.Kind == symModule {
			names := make([]string, 0, len(recv.Members))
			for name := range recv.Members {
				names = append(names, name)
			}
			sort.Strings(names)
			for _, name := range names {
				member := recv.Members[name]
				if member.Private || strings.HasPrefix(name, "$") {
					continue
				}
				addSym(member)
			}
		} else {
			// Simp allows b.f(x) for any function f: offer the functions in
			// scope as method-style calls on a non-module receiver.
			names := make([]string, 0, len(visible))
			for name := range visible {
				names = append(names, name)
			}
			sort.Strings(names)
			for _, name := range names {
				sym := visible[name]
				if sym != nil && (sym.Kind == symFunction || sym.Kind == symBuiltin) {
					addSym(sym)
				}
			}
			prelude.Each(func(fn *ast.Fun) {
				if visible[fn.Name] == nil {
					addSym(w.builtinSymbol(fn.Name))
				}
			})
		}
	} else {
		names := make([]string, 0, len(visible))
		for name := range visible {
			names = append(names, name)
		}
		sort.Strings(names)
		for _, name := range names {
			addSym(visible[name])
		}
		for name := range w.builtinNames {
			if _, exists := visible[name]; exists {
				continue
			}
			if name == "FunTools" || name == "C" || name == "Lua" {
				if mod, ok := w.builtinModule(name); ok {
					addSym(mod)
				}
				continue
			}
			switch name {
			case "print", "str", "Ok", "Err", "Some", "None", "channel", "chan", "recv", "send", "close", "join", "spawn", "cdef", "loadlib", "cstr":
				addSym(w.builtinSymbol(name))
			default:
				if prelude.Lookup(name) != nil {
					addSym(w.builtinSymbol(name))
				}
			}
		}
		for _, kw := range completionKeywords {
			if _, exists := items[kw]; exists {
				continue
			}
			items[kw] = protocol.CompletionItem{
				Label:  kw,
				Kind:   protocol.CompletionItemKindKeyword,
				Detail: protocol.NewOptional("keyword"),
			}
		}
	}
	labels := make([]string, 0, len(items))
	for label := range items {
		labels = append(labels, label)
	}
	sort.Strings(labels)
	out := make([]protocol.CompletionItem, 0, len(labels))
	for _, label := range labels {
		out = append(out, items[label])
	}
	return out, nil
}

// ---- signature help ----

type sigToken struct {
	text       string
	start, end int
}

func isSigWord(s string) bool {
	if s == "" {
		return false
	}
	c := s[0]
	if !(c == '_' || c == '$' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
		return false
	}
	return true
}

func sigWordChar(c byte) bool {
	return c == '_' || c == '$' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9'
}

func safeQuoteEnd(text string, i int) (end int, ok bool) {
	defer func() {
		if recover() != nil {
			ok = false
		}
	}()
	end = syntax.QuoteEnd(text, i)
	return end, true
}

func looksLikeDocComment(text string, i int) bool {
	if !strings.HasPrefix(text[i:], "(*") {
		return false
	}
	if i+2 >= len(text) || strings.ContainsAny(text[i+2:i+3], " \t\r\n") {
		return true
	}
	rest := text[i+2:]
	close := strings.IndexByte(rest, ')')
	return close > 0 && i+2+close+1 < len(text) && text[i+2+close+1] == '*'
}

// scanSigTokens scans the source up to limit without requiring balanced
// brackets, which is what signature help needs while a call is being typed.
func scanSigTokens(text string, limit int) []sigToken {
	if limit > len(text) {
		limit = len(text)
	}
	var out []sigToken
	for i := 0; i < limit; {
		c := text[i]
		switch {
		case c == ' ' || c == '\t' || c == '\r' || c == '\n':
			i++
		case strings.HasPrefix(text[i:], "//"):
			for i < limit && text[i] != '\n' {
				i++
			}
		case strings.HasPrefix(text[i:], "/*"):
			end := strings.Index(text[i+2:], "*/")
			if end < 0 {
				return out
			}
			i += end + 4
		case looksLikeDocComment(text, i):
			end := strings.Index(text[i+2:], "*)")
			if end < 0 {
				return out
			}
			i += end + 4
		case c == '"' || c == '`':
			end, ok := safeQuoteEnd(text, i)
			if !ok || end > limit {
				return out
			}
			i = end
		case sigWordChar(c):
			start := i
			for i < limit && sigWordChar(text[i]) {
				i++
			}
			out = append(out, sigToken{text: text[start:i], start: start, end: i})
		case c >= '0' && c <= '9':
			for i < limit && (sigWordChar(text[i]) || text[i] == '.') {
				i++
			}
		default:
			if strings.IndexByte("()[]{},.", c) >= 0 {
				out = append(out, sigToken{text: string(c), start: i, end: i + 1})
			}
			i++
		}
	}
	return out
}

func matchingDelim(open, close byte) bool {
	return open == '(' && close == ')' || open == '[' && close == ']' || open == '{' && close == '}'
}

func (s *Server) signatureHelp(raw []byte) (*protocol.SignatureHelp, error) {
	var p protocol.SignatureHelpParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	w := s.buildIndex()
	idx := w.docs[p.TextDocument.URI.FsPath()]
	if idx == nil {
		return nil, nil
	}
	off := offsetInIndex(idx, p.Position)
	toks := scanSigTokens(idx.src.Text, off)
	type frame struct {
		ch    byte
		index int
	}
	var stack []frame
	for i, tok := range toks {
		if len(tok.text) != 1 {
			continue
		}
		c := tok.text[0]
		switch c {
		case '(', '[', '{':
			stack = append(stack, frame{c, i})
		case ')', ']', '}':
			if len(stack) > 0 && matchingDelim(stack[len(stack)-1].ch, c) {
				stack = stack[:len(stack)-1]
			}
		}
	}
	openIdx := -1
	for i := len(stack) - 1; i >= 0; i-- {
		if stack[i].ch == '(' {
			openIdx = stack[i].index
			break
		}
	}
	if openIdx < 0 {
		return nil, nil
	}
	ci := openIdx - 1
	if ci < 0 || !isSigWord(toks[ci].text) {
		return nil, nil
	}
	names := []sigToken{toks[ci]}
	ci--
	for ci >= 1 && toks[ci].text == "." && isSigWord(toks[ci-1].text) {
		names = append([]sigToken{toks[ci-1]}, names...)
		ci -= 2
	}
	if ci >= 0 && (toks[ci].text == "fun" || toks[ci].text == "op") {
		return nil, nil
	}
	commas, depth := 0, 0
	for j := openIdx + 1; j < len(toks); j++ {
		switch toks[j].text {
		case "(", "[", "{":
			depth++
		case ")", "]", "}":
			if depth > 0 {
				depth--
			}
		case ",":
			if depth == 0 {
				commas++
			}
		}
	}
	visible := idx.visibleAt(off)
	methodStyle := false
	var fn *indexSymbol
	if len(names) == 1 {
		name := names[0].text
		if sym, ok := visible[name]; ok {
			fn = sym
		} else if w.builtinNames[name] {
			fn = w.builtinSymbol(name)
		}
	} else {
		root := visible[names[0].text]
		if root == nil && w.builtinNames[names[0].text] {
			root = w.builtinSymbol(names[0].text)
		}
		if root != nil && root.Kind == symModule {
			cur := root
			for _, seg := range names[1:] {
				cur = w.memberOf(cur, seg.text)
				if cur == nil {
					break
				}
			}
			fn = cur
		} else {
			// b.f(...) calls f(b, ...): method-style fallback.
			last := names[len(names)-1].text
			if sym, ok := visible[last]; ok && sym.Kind == symFunction {
				fn, methodStyle = sym, true
			} else if w.builtinNames[last] {
				fn, methodStyle = w.builtinSymbol(last), true
			}
		}
	}
	if fn == nil {
		return nil, nil
	}
	active := uint32(commas)
	if methodStyle {
		active++
	}
	if fn.Signature != nil {
		return fn.signatureHelp(active), nil
	}
	if fn.Kind == symBuiltin || fn.Fun == nil {
		label := fn.Name + "(...)"
		return &protocol.SignatureHelp{
			Signatures:      []protocol.SignatureInformation{{Label: label}},
			ActiveParameter: protocol.NewNullable(active),
		}, nil
	}
	defIdx := w.docFor(fn, idx)
	var sigs []protocol.SignatureInformation
	for i := range fn.Fun.Clauses {
		cl := &fn.Fun.Clauses[i]
		sig := protocol.SignatureInformation{Label: funHeader(defIdx, fn.Fun, cl, false)}
		for _, item := range cl.Params.Items {
			sig.Parameters = append(sig.Parameters, protocol.ParameterInformation{
				Label: protocol.String(patternLabel(defIdx, item)),
			})
		}
		if cl.Params.Rest != nil {
			sig.Parameters = append(sig.Parameters, protocol.ParameterInformation{
				Label: protocol.String("*" + patternLabel(defIdx, cl.Params.Rest)),
			})
		}
		if cl.Params.Kw != nil {
			sig.Parameters = append(sig.Parameters, protocol.ParameterInformation{
				Label: protocol.String("**" + patternLabel(defIdx, cl.Params.Kw)),
			})
		}
		if fn.Fun.HasDoc && strings.TrimSpace(fn.Fun.Doc) != "" {
			sig.Documentation = &protocol.MarkupContent{Kind: protocol.MarkupKindMarkdown, Value: strings.TrimSpace(fn.Fun.Doc)}
		}
		sigs = append(sigs, sig)
	}
	zero := uint32(0)
	return &protocol.SignatureHelp{
		Signatures:      sigs,
		ActiveSignature: &zero,
		ActiveParameter: protocol.NewNullable(active),
	}, nil
}

// ---- document and workspace symbols ----

func symbolKind(k symKind) protocol.SymbolKind {
	switch k {
	case symFunction, symBuiltin:
		return protocol.SymbolKindFunction
	case symModule:
		return protocol.SymbolKindNamespace
	case symParameter:
		return protocol.SymbolKindVariable
	case symVariable:
		return protocol.SymbolKindVariable
	}
	return protocol.SymbolKindObject
}

func (s *Server) documentSymbols(raw []byte) (any, error) {
	var p protocol.DocumentSymbolParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	w := s.buildIndex()
	idx := w.docs[p.TextDocument.URI.FsPath()]
	if idx == nil {
		return []protocol.DocumentSymbol{}, nil
	}
	return w.docSymbolsForStmts(idx, idx.file.Stmts), nil
}

func (w *workspaceIndex) docSymbolsForStmts(idx *docIndex, stmts []ast.Stmt) []protocol.DocumentSymbol {
	var out []protocol.DocumentSymbol
	for _, st := range stmts {
		switch x := st.(type) {
		case *ast.Mod:
			detail := "mod " + x.Name
			ds := protocol.DocumentSymbol{
				Name:           x.Name,
				Detail:         &detail,
				Kind:           protocol.SymbolKindNamespace,
				Range:          idx.src.Range(x.Span()),
				SelectionRange: idx.src.Range(spanOr(x.NameSpan, x.Span())),
			}
			ds.Children = w.docSymbolsForStmts(idx, x.Body)
			out = append(out, ds)
		case *ast.Fun:
			if x.IsOp {
				continue
			}
			detail := funDetail(idx, x)
			out = append(out, protocol.DocumentSymbol{
				Name:           x.Name,
				Detail:         &detail,
				Kind:           protocol.SymbolKindFunction,
				Range:          idx.src.Range(x.Span()),
				SelectionRange: idx.src.Range(spanOr(x.NameSpan, x.Span())),
			})
		case *ast.Decl:
			detail := "variable"
			if x.Type != "" {
				detail = x.Type
			}
			out = append(out, protocol.DocumentSymbol{
				Name:           x.Name,
				Detail:         &detail,
				Kind:           protocol.SymbolKindVariable,
				Range:          idx.src.Range(x.Span()),
				SelectionRange: idx.src.Range(spanOr(x.NameSpan, x.Span())),
			})
		case *ast.Destructure:
			for _, pv := range patternPVars(x.Pattern) {
				if pv.Name == "" || pv.Name == "_" {
					continue
				}
				detail := "variable"
				if pv.Type != "" {
					detail = pv.Type
				}
				out = append(out, protocol.DocumentSymbol{
					Name:           pv.Name,
					Detail:         &detail,
					Kind:           protocol.SymbolKindVariable,
					Range:          idx.src.Range(x.Span()),
					SelectionRange: idx.src.Range(pv.Span()),
				})
			}
		}
	}
	return out
}

func patternPVars(pat ast.Pattern) []*ast.PVar {
	var out []*ast.PVar
	var walkPat func(ast.Pattern)
	walkPat = func(p ast.Pattern) {
		switch x := p.(type) {
		case *ast.PVar:
			out = append(out, x)
		case *ast.PSeq:
			for _, item := range x.Items {
				walkPat(item)
			}
			walkPat(x.Rest)
		case *ast.PPrefix:
			walkPat(x.Rest)
		case *ast.PTag:
			for _, item := range x.Items {
				walkPat(item)
			}
		case *ast.PMap:
			for _, item := range x.Items {
				walkPat(item)
			}
		}
	}
	walkPat(pat)
	return out
}

func relaxedMatch(query, name string) bool {
	if query == "" {
		return true
	}
	q := strings.ToLower(query)
	n := strings.ToLower(name)
	i := 0
	for j := 0; j < len(n) && i < len(q); j++ {
		if n[j] == q[i] {
			i++
		}
	}
	return i == len(q)
}

func (s *Server) workspaceSymbols(raw []byte) (any, error) {
	var p protocol.WorkspaceSymbolParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	w := s.buildIndex()
	var out []protocol.SymbolInformation
	for _, path := range w.order {
		idx := w.docs[path]
		if idx == nil {
			continue
		}
		for _, sym := range idx.all {
			if !sym.Top || sym.Private || sym.File == "" {
				continue
			}
			if sym.Kind != symFunction && sym.Kind != symModule && sym.Kind != symVariable {
				continue
			}
			if !relaxedMatch(p.Query, sym.Name) {
				continue
			}
			loc, ok := w.location(path, sym.DefSpan)
			if !ok {
				continue
			}
			info := protocol.SymbolInformation{
				BaseSymbolInformation: protocol.BaseSymbolInformation{
					Name: sym.Name,
					Kind: symbolKind(sym.Kind),
				},
				Location: loc,
			}
			if sym.Container != "" {
				container := sym.Container
				info.ContainerName = &container
			}
			out = append(out, info)
		}
	}
	return out, nil
}

// ---- rename ----

var identName = func(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '_' || c == '$' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' {
			continue
		}
		if i > 0 && c >= '0' && c <= '9' {
			continue
		}
		return false
	}
	return true
}

func renameable(sym *indexSymbol) bool {
	return sym != nil && sym.File != "" && sym.Kind != symBuiltin && sym.Kind != symUnknown
}

func (s *Server) prepareRename(raw []byte) (any, error) {
	var p protocol.PrepareRenameParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	w := s.buildIndex()
	idx := w.docs[p.TextDocument.URI.FsPath()]
	if idx == nil {
		return nil, nil
	}
	occ := idx.occurrenceAt(offsetInIndex(idx, p.Position))
	if occ == nil || !renameable(occ.Sym) {
		return nil, nil
	}
	rng := idx.src.Range(occ.Span)
	return &rng, nil
}

func (s *Server) rename(raw []byte) (any, error) {
	var p protocol.RenameParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	if !identName(p.NewName) {
		return nil, fmt.Errorf("invalid identifier %q", p.NewName)
	}
	w := s.buildIndex()
	idx := w.docs[p.TextDocument.URI.FsPath()]
	if idx == nil {
		return nil, fmt.Errorf("document is not open")
	}
	occ := idx.occurrenceAt(offsetInIndex(idx, p.Position))
	if occ == nil || !renameable(occ.Sym) {
		return nil, fmt.Errorf("cannot rename here")
	}
	locs := w.referencesTo(occ.Sym, true)
	if len(locs) == 0 {
		if l, ok := w.location(occ.Sym.File, occ.Sym.DefSpan); ok {
			locs = append(locs, l)
		}
	}
	changes := map[uri.URI][]protocol.TextEdit{}
	seen := map[string]bool{}
	for _, loc := range locs {
		key := string(loc.URI) + ":" + itoa(int(loc.Range.Start.Line)) + ":" + itoa(int(loc.Range.Start.Character)) +
			":" + itoa(int(loc.Range.End.Line)) + ":" + itoa(int(loc.Range.End.Character))
		if seen[key] {
			continue
		}
		seen[key] = true
		changes[loc.URI] = append(changes[loc.URI], protocol.TextEdit{Range: loc.Range, NewText: p.NewName})
	}
	return &protocol.WorkspaceEdit{Changes: changes}, nil
}
