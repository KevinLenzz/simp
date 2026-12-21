package serve

import (
	"sort"
	"strings"
	"unicode/utf8"

	"simp/internal/ast"
	"simp/internal/check"
	"simp/internal/diag"
)

// TokenTypes is the semantic token legend of the server, in the order the
// token type indices of SemanticTokens refer to it.
var TokenTypes = []string{
	"keywordDeclaration",   // 0
	"keywordControl",       // 1
	"keywordOperator",      // 2
	"boolean",              // 3
	"builtinConstant",      // 4
	"namespace",            // 5
	"type",                 // 6
	"typeParameter",        // 7
	"function",             // 8
	"method",               // 9
	"builtinFunction",      // 10
	"parameter",            // 11
	"namedArgument",        // 12
	"variable",             // 13
	"property",             // 14
	"mapKey",               // 15
	"atom",                 // 16
	"tag",                  // 17
	"decorator",            // 18
	"label",                // 19
	"wildcard",             // 20
	"operator",             // 21
	"punctuationBracket",   // 22
	"punctuationDelimiter", // 23
	"integer",              // 24
	"decimal",              // 25
	"string",               // 26
	"stringRaw",            // 27
	"stringMultiline",      // 28
	"stringDelimiter",      // 29
	"stringEscape",         // 30
	"formatStringBrace",    // 31
	"formatStringPrefix",   // 32
	"commentLine",          // 33
	"commentBlock",         // 34
	"commentDoc",           // 35
	"commentDelimiter",     // 36
}

// TokenModifiers is the semantic token modifier legend.
var TokenModifiers = []string{"declaration", "private"}

var semanticKeywords = map[string]bool{
	"fun": true, "op": true, "mod": true, "use": true, "macro": true, "typedef": true,
	"if": true, "elif": true, "else": true, "while": true, "loop": true,
	"for": true, "efor": true, "in": true, "match": true, "when": true,
	"break": true, "return": true, "yield": true,
	"actor": true, "state": true, "on": true, "as": true, "spawn": true,
	"effect": true, "handle": true, "do": true,
	"true": true, "false": true, "True": true, "False": true, "None": true,
}

var semanticOperators = map[string]bool{
	"+": true, "-": true, "*": true, "/": true, "%": true, "**": true,
	"=": true, ":=": true, "==": true, "!=": true, "<": true, "<=": true,
	">": true, ">=": true, "&&": true, "||": true, "!": true, "not": true,
	"and": true, "or": true, "~": true, "&": true, "|": true, "^": true,
	"<<": true, ">>": true, "..": true, "=>": true, "<-": true, "->": true,
	"?": true, "+=": true, "-=": true, "*=": true, "/=": true, "%=": true,
	"\\\\": true,
}

const (
	tokKeywordDeclaration = iota
	tokKeywordControl
	tokKeywordOperator
	tokBoolean
	tokBuiltinConstant
	tokNamespace
	tokType
	tokTypeParameter
	tokFunction
	tokMethod
	tokBuiltinFunction
	tokParameter
	tokNamedArgument
	tokVariable
	tokProperty
	tokMapKey
	tokAtom
	tokTag
	tokDecorator
	tokLabel
	tokWildcard
	tokOperator
	tokPunctuationBracket
	tokPunctuationDelimiter
	tokInteger
	tokDecimal
	tokString
	tokStringRaw
	tokStringMultiline
	tokStringDelimiter
	tokStringEscape
	tokFormatStringBrace
	tokFormatStringPrefix
	tokCommentLine
	tokCommentBlock
	tokCommentDoc
	tokCommentDelimiter
)

// Modifier bits in the order of TokenModifiers.
const (
	modDeclaration = 1 << 0
	modPrivate     = 1 << 1
)

type spanKey struct{ start, end int }

type exactToken struct {
	kind int
	mods uint32
}

type semanticToken struct {
	span diag.Span
	kind int
	mods uint32
}

// SemanticTokens returns the LSP delta-encoded semantic tokens of src.
//
// The scanner classifies every visible lexical unit: comments (line, block,
// doc and their delimiters), keywords by role, punctuation, operators, typed
// numbers, string delimiters/content/escapes/raw and multiline strings, and
// format string interpolation braces. Expressions inside { ... } are scanned by
// the same code path and receive the same semantic types as code outside the
// string. The syntax tree supplies finer roles for declarations, parameters,
// calls, fields, methods, map keys, tags, and named arguments.
func SemanticTokens(src *diag.Source, file *ast.File) []uint32 {
	if src == nil {
		return []uint32{}
	}
	exact := map[spanKey]exactToken{}
	var typeSpans []diag.Span
	collectExact(src, file, check.Builtins(), exact, &typeSpans)
	e := &semanticScanner{
		src:       src,
		exact:     exact,
		typeSpans: typeSpans,
	}
	e.scanCode(0, len(src.Text))
	sort.SliceStable(e.tokens, func(i, j int) bool {
		if e.tokens[i].span.StartByte != e.tokens[j].span.StartByte {
			return e.tokens[i].span.StartByte < e.tokens[j].span.StartByte
		}
		return e.tokens[i].span.EndByte < e.tokens[j].span.EndByte
	})
	data := make([]uint32, 0, len(e.tokens)*5)
	var prevLine, prevChar uint32
	for _, tok := range e.tokens {
		r := src.Range(tok.span)
		if r.Start.Line != r.End.Line || r.End.Character <= r.Start.Character {
			continue
		}
		deltaLine := r.Start.Line - prevLine
		deltaStart := r.Start.Character
		if deltaLine == 0 {
			deltaStart = r.Start.Character - prevChar
		}
		data = append(data, deltaLine, deltaStart, r.End.Character-r.Start.Character, uint32(tok.kind), tok.mods)
		prevLine, prevChar = r.Start.Line, r.Start.Character
	}
	return data
}

func collectExact(src *diag.Source, file *ast.File, builtins map[string]bool, exact map[spanKey]exactToken, typeSpans *[]diag.Span) {
	if file == nil {
		return
	}
	addExact := func(span diag.Span, kind int, mods uint32) {
		if span.EndByte <= span.StartByte || span.StartByte < 0 || span.EndByte > len(src.Text) {
			return
		}
		key := spanKey{span.StartByte, span.EndByte}
		if _, exists := exact[key]; exists {
			return
		}
		exact[key] = exactToken{kind: kind, mods: mods}
	}
	addType := func(span diag.Span) {
		if span.EndByte > span.StartByte {
			*typeSpans = append(*typeSpans, span)
		}
	}
	var addDecorator func(ast.Expr)
	addDecorator = func(e ast.Expr) {
		switch x := e.(type) {
		case *ast.Ident:
			addExact(x.Span(), tokDecorator, 0)
		case *ast.Call:
			addDecorator(x.Fn)
		}
	}
	var addParams func(ast.Params)
	addParams = func(p ast.Params) {
		for _, item := range p.Items {
			addParamPattern(item, addExact, addType)
		}
		if p.Rest != nil {
			addExact(p.Rest.Span(), tokParameter, modDeclaration)
			if p.Rest.Type != "" {
				addType(p.Rest.TypeSpan)
			}
		}
		if p.Kw != nil {
			addExact(p.Kw.Span(), tokParameter, modDeclaration)
			if p.Kw.Type != "" {
				addType(p.Kw.TypeSpan)
			}
		}
	}

	check.Walk(file, func(n ast.Node) bool {
		switch x := n.(type) {
		case *ast.Fun:
			if x.IsOp {
				addExact(x.NameSpan, tokOperator, modDeclaration)
			} else {
				addExact(x.NameSpan, tokFunction, modDeclaration)
			}
			for _, d := range x.Decorators {
				addDecorator(d)
			}
			for i := range x.Clauses {
				cl := &x.Clauses[i]
				addType(cl.ResultSpan)
				addParams(cl.Params)
			}
		case *ast.Mod:
			addExact(x.NameSpan, tokNamespace, modDeclaration)
		case *ast.ActorDecl:
			addExact(x.NameSpan, tokFunction, modDeclaration)
			addParams(x.Params)
		case *ast.EffectDecl:
			addExact(x.NameSpan, tokNamespace, modDeclaration)
		case *ast.EffectOp:
			addExact(x.NameSpan, tokFunction, modDeclaration)
			addParams(x.Params)
			if x.Result != "" {
				addType(x.ResultSpan)
			}
		case *ast.HandleExpr:
			addExact(x.EffectSpan, tokNamespace, 0)
		case *ast.HandlerClause:
			addExact(x.OpSpan, tokMethod, 0)
			for _, p := range x.Params {
				addParamPattern(p, addExact, addType)
			}
		case *ast.ActorState:
			addExact(x.NameSpan, tokVariable, modDeclaration)
			if x.Type != "" {
				addType(x.TypeSpan)
			}
		case *ast.TagExpr:
			sp := x.Span()
			start := sp.StartByte
			if x.Name != "" && start >= 0 && start+1+len(x.Name) <= len(src.Text) && src.Text[start] == '@' {
				addExact(src.Span(start, start+1+len(x.Name)), tokTag, 0)
			}
		case *ast.SpawnExpr:
			if x.Name != "" {
				addExact(x.NameSpan, tokNamespace, 0)
			}
		case *ast.Decl:
			addExact(x.NameSpan, tokVariable, modDeclaration)
			if x.Type != "" {
				addType(x.TypeSpan)
			}
			for _, d := range x.Decorators {
				addDecorator(d)
			}
		case *ast.TypeAlias:
			addExact(x.NameSpan, tokType, modDeclaration)
			if x.Type != "" {
				addType(x.TypeSpan)
			}
		case *ast.Closure:
			addParams(x.Params)
		case *ast.PVar:
			if x.Type != "" {
				addType(x.TypeSpan)
			}
			if x.Name != "" && x.Name != "_" {
				addExact(x.Span(), tokVariable, modDeclaration)
			}
		case *ast.Call:
			if id, ok := x.Fn.(*ast.Ident); ok {
				switch {
				case id.Name == "Some" || id.Name == "Ok" || id.Name == "Err":
					addExact(id.Span(), tokTag, 0)
				case builtins[id.Name]:
					addExact(id.Span(), tokBuiltinFunction, 0)
				default:
					addExact(id.Span(), tokFunction, 0)
				}
			}
		case *ast.DotCall:
			addExact(x.NameSpan, tokMethod, 0)
		case *ast.Field:
			addExact(x.NameSpan, tokProperty, 0)
		case *ast.Atom:
			kind := tokMapKey
			sp := x.Span()
			if sp.StartByte >= 0 && sp.StartByte < len(src.Text) && src.Text[sp.StartByte] == '@' {
				kind = tokAtom
			}
			addExact(sp, kind, 0)
		case *ast.PTag:
			sp := x.Span()
			if x.Name != "" && sp.StartByte+len(x.Name) <= sp.EndByte {
				addExact(src.Span(sp.StartByte, sp.StartByte+len(x.Name)), tokTag, 0)
			}
		case *ast.MapLit:
			markMapType(src, x.Span(), addExact)
		case *ast.PMap:
			markMapType(src, x.Span(), addExact)
		case *ast.Arg:
			if x.Kind == ast.ArgNamed {
				start := x.Span().StartByte
				end := start + len(x.Name)
				if end <= x.Span().EndByte {
					addExact(src.Span(start, end), tokNamedArgument, 0)
				}
			}
		case *ast.Ident:
			if x.Name == "None" {
				addExact(x.Span(), tokBuiltinConstant, 0)
			}
		case *ast.UseItem:
			kind := tokFunction
			if strings.HasPrefix(x.Name, "$") || x.Name != "" && x.Name[0] >= 'A' && x.Name[0] <= 'Z' {
				kind = tokNamespace
			}
			addExact(x.NameSpan, kind, 0)
		case *ast.Labeled:
			addExact(x.NameSpan, tokLabel, modDeclaration)
		case *ast.Break:
			if x.Label != "" {
				addExact(x.LabelSpan, tokLabel, 0)
			}
		case *ast.TField:
			sp := x.Span()
			start := sp.EndByte - len(x.Name)
			if x.Name != "" && start >= sp.StartByte {
				addExact(src.Span(start, sp.EndByte), tokProperty, 0)
			}
		}
		return true
	})
}

func markMapType(src *diag.Source, span diag.Span, addExact func(diag.Span, int, uint32)) {
	start := span.StartByte
	if start < 0 || start >= len(src.Text) || !isWordStart(src.Text[start]) {
		return
	}
	end := start
	for end < len(src.Text) && isWordPart(src.Text[end]) {
		end++
	}
	if end < len(src.Text) && src.Text[end] == '%' {
		addExact(src.Span(start, end), tokType, 0)
	}
}

func addParamPattern(p ast.Pattern, addExact func(diag.Span, int, uint32), addType func(diag.Span)) {
	switch x := p.(type) {
	case *ast.PVar:
		addExact(x.Span(), tokParameter, modDeclaration)
		if x.Type != "" {
			addType(x.TypeSpan)
		}
	case *ast.PSeq:
		for _, item := range x.Items {
			addParamPattern(item, addExact, addType)
		}
		addParamPattern(x.Rest, addExact, addType)
	case *ast.PPrefix:
		addParamPattern(x.Rest, addExact, addType)
	case *ast.PTag:
		for _, item := range x.Items {
			addParamPattern(item, addExact, addType)
		}
	case *ast.PMap:
		for _, item := range x.Items {
			addParamPattern(item, addExact, addType)
		}
	}
}

// semanticScanner walks the source text once, including strings and comments.
type semanticScanner struct {
	src       *diag.Source
	exact     map[spanKey]exactToken
	typeSpans []diag.Span
	tokens    []semanticToken
}

func (e *semanticScanner) inType(span diag.Span) bool {
	for _, ts := range e.typeSpans {
		if ts.StartByte <= span.StartByte && span.EndByte <= ts.EndByte {
			return true
		}
	}
	return false
}

func (e *semanticScanner) addByteSpan(start, end int, kind int) {
	if end > start {
		e.add(e.src.Span(start, end), kind, 0)
	}
}

// add splits a token across lines because LSP semantic tokens are line based.
func (e *semanticScanner) add(span diag.Span, kind int, mods uint32) {
	text := e.src.Text
	start, end := span.StartByte, span.EndByte
	if start < 0 || end > len(text) || end <= start {
		return
	}
	for start < end {
		segEnd := end
		if nl := strings.IndexByte(text[start:end], '\n'); nl >= 0 {
			segEnd = start + nl
		}
		emitEnd := segEnd
		if emitEnd > start && text[emitEnd-1] == '\r' {
			emitEnd--
		}
		if emitEnd > start {
			sp := e.src.Span(start, emitEnd)
			r := e.src.Range(sp)
			if r.Start.Line == r.End.Line && r.End.Character > r.Start.Character {
				e.tokens = append(e.tokens, semanticToken{span: sp, kind: kind, mods: mods})
			}
		}
		if segEnd >= end {
			break
		}
		start = segEnd + 1
	}
}

func (e *semanticScanner) scanCode(start, end int) {
	s := e.src.Text
	if end > len(s) {
		end = len(s)
	}
	i := start
	for i < end {
		c := s[i]
		if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
			i++
			continue
		}
		if strings.HasPrefix(s[i:end], "//") {
			lineEnd := i + 2
			for lineEnd < end && s[lineEnd] != '\n' {
				lineEnd++
			}
			e.addByteSpan(i, i+2, tokCommentDelimiter)
			e.addByteSpan(i+2, lineEnd, tokCommentLine)
			i = lineEnd
			continue
		}
		if strings.HasPrefix(s[i:end], "/*") {
			close := strings.Index(s[i+2:end], "*/")
			if close < 0 {
				e.addByteSpan(i, i+2, tokCommentDelimiter)
				e.addByteSpan(i+2, end, tokCommentBlock)
				return
			}
			bodyEnd := i + 2 + close
			e.addByteSpan(i, i+2, tokCommentDelimiter)
			e.addByteSpan(i+2, bodyEnd, tokCommentBlock)
			e.addByteSpan(bodyEnd, bodyEnd+2, tokCommentDelimiter)
			i = bodyEnd + 2
			continue
		}
		if strings.HasPrefix(s[i:end], "(*") && docCommentStart(s, i, end) {
			close := strings.Index(s[i+2:end], "*)")
			if close < 0 {
				e.addByteSpan(i, i+2, tokCommentDelimiter)
				e.addByteSpan(i+2, end, tokCommentDoc)
				return
			}
			bodyEnd := i + 2 + close
			e.addByteSpan(i, i+2, tokCommentDelimiter)
			e.addByteSpan(i+2, bodyEnd, tokCommentDoc)
			e.addByteSpan(bodyEnd, bodyEnd+2, tokCommentDelimiter)
			i = bodyEnd + 2
			continue
		}
		if c == '"' || c == '`' {
			next := e.scanString(i, end)
			if next <= i {
				next = i + 1
			}
			i = next
			continue
		}
		tokStart := i
		j := i
		fallback := tokOperator
		switch {
		case c >= '0' && c <= '9':
			j = scanNumberEnd(s, i, end)
			if strings.ContainsAny(s[tokStart:j], ".eE") {
				fallback = tokDecimal
			} else {
				fallback = tokInteger
			}
		case isWordStart(c) || (c == '@' || c == '$' || c == '\'') && i+1 < end && isWordStart(s[i+1]):
			j = scanWordEnd(s, i, end)
			fallback = tokVariable
		default:
			j = matchSymbolEnd(s, i, end)
			if j <= i {
				j = i + 1
			}
			fallback = semanticSymbolKind(s[i:j])
		}
		span := e.src.Span(tokStart, j)
		text := s[tokStart:j]
		kind, mods := fallback, uint32(0)
		if et, ok := e.exact[spanKey{tokStart, j}]; ok {
			kind, mods = et.kind, et.mods
		} else if wordToken(text) || strings.HasPrefix(text, "'") || strings.HasPrefix(text, "@") {
			kind = e.wordKind(text, span)
		}
		if strings.HasPrefix(text, "$") {
			mods |= modPrivate
		}
		e.add(span, kind, mods)
		i = j
	}
}

func (e *semanticScanner) wordKind(text string, span diag.Span) int {
	if strings.HasPrefix(text, "'") {
		return tokTypeParameter
	}
	if text == "_" {
		return tokWildcard
	}
	if strings.HasPrefix(text, "@") {
		return tokAtom
	}
	if e.inType(span) {
		return tokType
	}
	switch text {
	case "fun", "op", "mod", "use", "macro", "typedef":
		return tokKeywordDeclaration
	case "if", "elif", "else", "while", "loop", "for", "efor", "in", "match", "when", "select", "case", "default", "break", "return", "yield", "go":
		return tokKeywordControl
	case "and", "or", "not", "is":
		return tokKeywordOperator
	case "true", "false", "True", "False":
		return tokBoolean
	case "None":
		return tokBuiltinConstant
	case "Some", "Ok", "Err":
		return tokTag
	}
	if wordToken(text) && text[0] >= 'A' && text[0] <= 'Z' {
		return tokNamespace
	}
	return tokVariable
}

func (e *semanticScanner) scanString(start, end int) int {
	s := e.src.Text
	delim := 1
	raw := s[start] == '`'
	multiline := strings.HasPrefix(s[start:end], `"""`)
	if multiline {
		delim = 3
	}
	litEnd := findStringEnd(s, start, end)
	if litEnd <= start+delim {
		e.addByteSpan(start, litEnd, tokStringDelimiter)
		return litEnd
	}
	e.addByteSpan(start, start+delim, tokStringDelimiter)
	closing := litEnd - delim
	if closing < start+delim {
		closing = start + delim
	}
	if raw {
		e.addByteSpan(start+delim, closing, tokStringRaw)
		e.addByteSpan(closing, litEnd, tokStringDelimiter)
		return litEnd
	}
	textKind := tokString
	if multiline {
		textKind = tokStringMultiline
	}
	i := start + delim
	segStart := i
	flush := func(upto int) {
		if upto > segStart {
			e.addByteSpan(segStart, upto, textKind)
		}
	}
	for i < closing {
		c := s[i]
		if c == '\\' {
			flush(i)
			j := scanEscapeEnd(s, i, closing)
			e.addByteSpan(i, j, tokStringEscape)
			i = j
			segStart = i
			continue
		}
		if c == '{' || (c == '$' || c == '#') && i+1 < closing && s[i+1] == '{' {
			flush(i)
			open := i
			if c != '{' {
				e.addByteSpan(i, i+1, tokFormatStringPrefix)
				open = i + 1
			}
			e.addByteSpan(open, open+1, tokFormatStringBrace)
			closeIdx := findInterpolationEnd(s, open+1, closing)
			if closeIdx < 0 {
				closeIdx = closing
			}
			e.scanCode(open+1, closeIdx)
			if closeIdx < closing {
				e.addByteSpan(closeIdx, closeIdx+1, tokFormatStringBrace)
				i = closeIdx + 1
			} else {
				i = closeIdx
			}
			segStart = i
			continue
		}
		i++
	}
	flush(closing)
	e.addByteSpan(closing, litEnd, tokStringDelimiter)
	return litEnd
}

// findStringEnd returns the offset after the closing delimiter of the string
// starting at start. Escaped characters and interpolation braces (including
// nested strings inside them) do not close the literal.
func findStringEnd(s string, start, end int) int {
	if end > len(s) {
		end = len(s)
	}
	delim := s[start : start+1]
	if strings.HasPrefix(s[start:end], `"""`) {
		delim = `"""`
	}
	i := start + len(delim)
	depth := 0
	for i < end {
		if depth == 0 && strings.HasPrefix(s[i:end], delim) {
			return i + len(delim)
		}
		if delim == "`" {
			i++
			continue
		}
		switch s[i] {
		case '\\':
			i += 2
		case '{':
			depth++
			i++
		case '}':
			if depth > 0 {
				depth--
			}
			i++
		case '"', '`':
			if depth > 0 {
				j := findStringEnd(s, i, end)
				if j <= i {
					j = i + 1
				}
				i = j
				continue
			}
			i++
		default:
			i++
		}
	}
	return end
}

func findInterpolationEnd(s string, start, end int) int {
	depth := 1
	for i := start; i < end; {
		switch s[i] {
		case '"', '`':
			j := findStringEnd(s, i, end)
			if j <= i {
				j = i + 1
			}
			i = j
		case '{':
			depth++
			i++
		case '}':
			depth--
			if depth == 0 {
				return i
			}
			i++
		default:
			i++
		}
	}
	return -1
}

func scanEscapeEnd(s string, start, end int) int {
	j := start + 1
	if j >= end {
		return end
	}
	switch s[j] {
	case 'x':
		j += 3
	case 'u':
		j += 5
	case 'U':
		j += 9
	default:
		_, size := utf8.DecodeRuneInString(s[j:end])
		if size < 1 {
			size = 1
		}
		j += size
	}
	if j > end {
		j = end
	}
	return j
}

func docCommentStart(s string, start, end int) bool {
	if !strings.HasPrefix(s[start:end], "(*") {
		return false
	}
	if start+2 >= end || strings.ContainsAny(s[start+2:start+3], " \t\r\n") {
		return true
	}
	tail := s[start:end]
	close := strings.IndexByte(tail[2:], ')')
	return close > 0 && close+1 < len(tail) && tail[close+1] == '*'
}

func isWordStart(c byte) bool {
	return c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
}

func isWordPart(c byte) bool { return isWordStart(c) || c >= '0' && c <= '9' }

func scanWordEnd(s string, start, end int) int {
	j := start
	if j < end && (s[j] == '@' || s[j] == '$' || s[j] == '\'') {
		j++
	}
	if j >= end || !isWordStart(s[j]) {
		return start
	}
	j++
	for j < end && isWordPart(s[j]) {
		j++
	}
	return j
}

func scanNumberEnd(s string, start, end int) int {
	j := start
	for j < end && s[j] >= '0' && s[j] <= '9' {
		j++
	}
	if j+1 < end && s[j] == '.' && s[j+1] >= '0' && s[j+1] <= '9' {
		j++
		for j < end && s[j] >= '0' && s[j] <= '9' {
			j++
		}
	}
	if j < end && (s[j] == 'e' || s[j] == 'E') {
		k := j + 1
		if k < end && (s[k] == '+' || s[k] == '-') {
			k++
		}
		if k < end && s[k] >= '0' && s[k] <= '9' {
			j = k
			for j < end && s[j] >= '0' && s[j] <= '9' {
				j++
			}
		}
	}
	return j
}

var multiSymbols = []string{
	"...", "**=", "\\\\",
	":=", "=>", "..", "**", "==", "!=", ">=", "<=", "<>", "->", "<-", "::",
	"&&", "+=", "-=", "*=", "/=", "%=", "<<", ">>", "&=",
}

const singleSymbols = "-+*/%=!<>:;,.?&|^~#\\()[]{}"

func matchSymbolEnd(s string, start, end int) int {
	for _, sym := range multiSymbols {
		if len(sym) <= end-start && s[start:start+len(sym)] == sym {
			return start + len(sym)
		}
	}
	if strings.IndexByte(singleSymbols, s[start]) >= 0 {
		return start + 1
	}
	return start
}

func semanticSymbolKind(text string) int {
	switch text {
	case "(", ")", "[", "]", "{", "}":
		return tokPunctuationBracket
	case ",", ";", ":", ".", "...":
		return tokPunctuationDelimiter
	}
	return tokOperator
}

func numberToken(s string) bool {
	return s != "" && s[0] >= '0' && s[0] <= '9'
}

// wordToken reports whether a token can be an identifier-like word.
func wordToken(s string) bool {
	if s == "" {
		return false
	}
	c := s[0]
	return c == '_' || c == '$' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
}
