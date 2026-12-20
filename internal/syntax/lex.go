package syntax

import (
	"strings"
	"unicode/utf8"

	"simp/internal/diag"
)

// Token is one lexed token with its source position.
type Token struct {
	Text string
	Span diag.Span
	// Doc is the (* ... *) comment attached to a fun token. HasDoc tells an
	// empty comment apart from no comment.
	Doc    string
	HasDoc bool
}

// lexError is a lexical error and the byte offset where it was detected.
type lexError struct {
	at  int
	msg string
}

// lexMask hides strings and comments from the token scanner. The returned
// buffer has the same length as src: literals start with a quote marker and
// have their body blanked, comments are blanked except for their newlines,
// and everything else is kept.
func lexMask(src string) ([]byte, map[int]int, *lexError) {
	return maskSource(src, nil)
}

func maskSource(src string, docs map[int]string) ([]byte, map[int]int, *lexError) {
	buf := []byte(src)
	ends := make(map[int]int)
	for i := 0; i < len(src); {
		start := i
		literal := false
		switch {
		case strings.HasPrefix(src[i:], "//"):
			for i < len(src) && src[i] != '\n' {
				i++
			}
		case strings.HasPrefix(src[i:], "/*"), docStart(src[i:]):
			close := "*/"
			if src[i] == '(' {
				close = "*)"
			}
			n := strings.Index(src[i+2:], close)
			if n < 0 {
				return nil, nil, &lexError{i, "unterminated comment"}
			}
			i += n + 4
			if docs != nil && close == "*)" {
				line := strings.LastIndexByte(src[:start], '\n') + 1
				tail, next, ok := strings.Cut(src[i:], "\n")
				if ok && strings.TrimSpace(src[line:start]) == "" && strings.TrimSpace(tail) == "" {
					next = strings.TrimLeft(next, " \t")
					docs[len(src)-len(next)] = strings.TrimSpace(src[start+2 : i-2])
				}
			}
		case src[i] == '"' || src[i] == '`':
			literal = true
			end, ok := quoteEnd(src, i)
			if !ok {
				return nil, nil, &lexError{i, "unterminated string"}
			}
			i = end
			ends[start] = i
			buf[start] = '"'
			start++
		default:
			i++
			continue
		}
		for j := start; j < i; j++ {
			if literal {
				buf[j] = ' '
			} else if buf[j] != '\n' {
				// Comment body: whitespace that doesn't count toward indentation.
				buf[j] = '\r'
			}
		}
	}
	return buf, ends, nil
}

func docStart(s string) bool {
	if !strings.HasPrefix(s, "(*") {
		return false
	}
	if len(s) == 2 || strings.ContainsAny(s[2:3], " \t\r\n") {
		return true
	}
	// A compact doc must close before the end of a possible argument list.
	end := strings.IndexByte(s[2:], ')')
	return end > 0 && s[end+1] == '*'
}

// quoteEnd returns the offset after the literal starting at start.
func quoteEnd(s string, start int) (int, bool) {
	delim := s[start : start+1]
	if strings.HasPrefix(s[start:], `"""`) {
		delim = `"""`
	}
	depth := 0
	for i := start + len(delim); i < len(s); i++ {
		if depth == 0 && strings.HasPrefix(s[i:], delim) {
			return i + len(delim), true
		}
		if delim == "`" {
			continue
		}
		switch s[i] {
		case '\\':
			i++
		case '{':
			if depth > 0 || s[i-1] == '$' || s[i-1] == '#' {
				depth++
			}
		case '}':
			if depth > 0 {
				depth--
			}
		case '"', '`':
			if depth > 0 {
				end, ok := quoteEnd(s, i)
				if !ok {
					return 0, false
				}
				i = end - 1
			}
		}
	}
	return 0, false
}

// QuoteEnd returns the offset after the literal starting at start. The literal
// must be terminated, which is guaranteed for the tokens produced by Tokens.
func QuoteEnd(s string, start int) int {
	end, ok := quoteEnd(s, start)
	if !ok {
		panic("unterminated string")
	}
	return end
}

// lexByte reports whether the scanner can start a token with c.
func lexByte(c byte) bool {
	switch {
	case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9':
		return true
	}
	return strings.IndexByte("_@$' \t\r\n-+*/%=!<>:;,.?&|^~#\\\"()[]{}", c) >= 0
}

// Delimiters in comments and strings have already been masked.
func delimiterErrors(source *diag.Source, buf []byte) diag.List {
	const opens, closes = "([{", ")]}"
	var stack []int
	var errors diag.List
	for i, c := range buf {
		switch c {
		case '(', '[', '{':
			stack = append(stack, i)
		case ')', ']', '}':
			if len(stack) == 0 {
				errors = append(errors, diag.Errorf(source, source.Span(i, i+1), diag.CodeUnexpectedCloser,
					"unexpected %q: no matching %q", c, opens[strings.IndexByte(closes, c)]))
				continue
			}
			at := stack[len(stack)-1]
			stack = stack[:len(stack)-1]
			want := closes[strings.IndexByte(opens, buf[at])]
			if c != want {
				d := diag.Errorf(source, source.Span(i, i+1), diag.CodeMismatchedDelimiter,
					"expected %q to close %q, found %q", want, buf[at], c)
				errors = append(errors, diag.WithRelated(d, source, source.Span(at, at+1), "opening delimiter here"))
			}
		}
	}
	for _, at := range stack {
		open := buf[at]
		errors = append(errors, diag.Errorf(source, source.Span(at, at+1), diag.CodeUnclosedDelimiter,
			"unclosed %q: missing %q", open, closes[strings.IndexByte(opens, open)]))
	}
	return errors
}

// multiSymbols are the tokens of more than one character, longest first so
// that the scanner takes the longest match.
var multiSymbols = []string{
	"...", "**=", "\\\\",
	":=", "=>", "..", "**", "==", "!=", ">=", "<=", "<>", "->", "<-", "::",
	"&&", "+=", "-=", "*=", "/=", "%=", "<<", ">>", "&=",
}

const singleSymbols = "-+*/%=!<>:;,.?&|^~#\\()[]{}"

func isDigit(c byte) bool { return c >= '0' && c <= '9' }

func isWordStart(c byte) bool {
	return c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
}

func isWordPart(c byte) bool { return isWordStart(c) || isDigit(c) }

// scanNumber matches [0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)? at i and returns the
// offset after the number.
func scanNumber(buf []byte, i int) int {
	j := i
	for j < len(buf) && isDigit(buf[j]) {
		j++
	}
	if j == i {
		return i
	}
	if j+1 < len(buf) && buf[j] == '.' && isDigit(buf[j+1]) {
		j++
		for j < len(buf) && isDigit(buf[j]) {
			j++
		}
	}
	if j < len(buf) && (buf[j] == 'e' || buf[j] == 'E') {
		k := j + 1
		if k < len(buf) && (buf[k] == '+' || buf[k] == '-') {
			k++
		}
		if k < len(buf) && isDigit(buf[k]) {
			j = k
			for j < len(buf) && isDigit(buf[j]) {
				j++
			}
		}
	}
	return j
}

// scanWord matches [@$']?[a-zA-Z_][a-zA-Z_0-9]* at i and returns the offset
// after the word, or i when there is no word.
func scanWord(buf []byte, i int) int {
	j := i
	if j < len(buf) && (buf[j] == '@' || buf[j] == '$' || buf[j] == '\'') {
		j++
	}
	if j >= len(buf) || !isWordStart(buf[j]) {
		return i
	}
	j++
	for j < len(buf) && isWordPart(buf[j]) {
		j++
	}
	return j
}

// matchSymbol returns the offset after the symbol at i, or i when there is no
// symbol there.
func matchSymbol(buf []byte, i int) int {
	for _, sym := range multiSymbols {
		if len(sym) <= len(buf)-i && string(buf[i:i+len(sym)]) == sym {
			return i + len(sym)
		}
	}
	if strings.IndexByte(singleSymbols, buf[i]) >= 0 {
		return i + 1
	}
	return i
}

// Tokens lexes a source into positioned tokens. Strings and comments are
// masked, the remaining text is scanned into words, numbers and symbols, and
// newline, INDENT and DEDENT tokens are synthesized where the line structure
// changes. Lexical problems are returned as diagnostics, and a source with any
// of them has no usable token stream.
func Tokens(source *diag.Source) (toks []Token, diags []diag.Diagnostic) {
	src := source.Text
	byOffset := make(map[int]string)
	buf, ends, lerr := maskSource(src, byOffset)
	if lerr != nil {
		at := lerr.at
		close := src[at : at+1]
		code := diag.CodeUnterminatedString
		switch {
		case strings.HasPrefix(src[at:], "/*"):
			close, code = "*/", diag.CodeUnterminatedComment
		case strings.HasPrefix(src[at:], "(*"):
			close, code = "*)", diag.CodeUnterminatedComment
		case strings.HasPrefix(src[at:], `"""`):
			close = `"""`
		}
		return nil, []diag.Diagnostic{diag.Errorf(source, source.Span(at, at+len(close)), code, "%s: missing %q", lerr.msg, close)}
	}
	if len(strings.Trim(string(buf), " \t\r\n")) == 0 {
		return nil, nil
	}
	// Outside literals and comments only these bytes are valid.
	for i := 0; i < len(buf); {
		c := buf[i]
		if c == '\\' {
			if i+1 < len(buf) && buf[i+1] == '\\' {
				i += 2
				continue
			}
			diags = append(diags, diag.Errorf(source, source.Span(i, i+1), diag.CodeLex, "unexpected character %q", `\`))
			i++
			continue
		}
		if !lexByte(c) {
			r, size := utf8.DecodeRune(buf[i:])
			diags = append(diags, diag.Errorf(source, source.Span(i, i+size), diag.CodeLex, "unexpected character %q", string(r)))
			i += size
			continue
		}
		i++
	}
	diags = append(diags, delimiterErrors(source, buf)...)
	if len(diags) > 0 {
		diag.List(diags).Sort()
		return nil, diags
	}

	var out []Token
	synth := func(text string, span diag.Span) { out = append(out, Token{Text: text, Span: span}) }
	lastSpan := func() diag.Span {
		if len(out) == 0 {
			return diag.Span{}
		}
		s := out[len(out)-1].Span
		return diag.Span{Start: s.End, End: s.End, StartByte: s.EndByte, EndByte: s.EndByte}
	}
	levels := []int{0}
	// indent emits INDENT and DEDENT only when the width matches a level, so a
	// misaligned line never corrupts the token stream.
	indent := func(width int, at diag.Span) bool {
		lv := append([]int(nil), levels...)
		var marks []string
		if width > lv[len(lv)-1] {
			lv = append(lv, width)
			marks = append(marks, "INDENT")
		}
		for width < lv[len(lv)-1] {
			lv = lv[:len(lv)-1]
			marks = append(marks, "DEDENT")
		}
		if width != lv[len(lv)-1] {
			return false
		}
		levels = lv
		for _, mark := range marks {
			synth(mark, at)
		}
		return true
	}

	last, pipes := 0, 0
	var pending, doc string
	var hasDoc, documented, skipping bool
	depth := 0
	adjustDepth := func(text string) {
		switch text {
		case "(", "[", "{":
			depth++
		case ")", "]", "}":
			if depth > 0 {
				depth--
			}
		}
	}

	i := 0
	for i < len(buf) {
		for i < len(buf) && (buf[i] == ' ' || buf[i] == '\t' || buf[i] == '\r' || buf[i] == '\n') {
			i++
		}
		if i >= len(buf) {
			break
		}
		start := i
		end := i
		switch {
		case buf[i] == '"' && ends[i] != 0:
			end = ends[i]
		case isDigit(buf[i]):
			end = scanNumber(buf, i)
		case buf[i] == '\'' && i+1 < len(buf) && buf[i+1] == '(':
			end = i + 1
		default:
			end = scanWord(buf, i)
			if end == i {
				end = matchSymbol(buf, i)
			}
		}
		if end == i {
			return nil, []diag.Diagnostic{diag.Errorf(source, source.Span(i, i+1), diag.CodeInvalidPrefix, "expected an identifier after %q", buf[i])}
		}
		tok := src[start:end]
		i = end

		gap := string(buf[last:start])
		if tokDepth := depth; tokDepth == 0 && (last == 0 || strings.Contains(gap, "\n")) {
			continued := tok == "{" && pipes >= 2 && pipes%2 == 0 && len(out) > 0 && out[len(out)-1].Text == "|"
			if !continued {
				if last != 0 {
					synth("\n", lastSpan())
				}
				skipping = false
				lineStart := last + strings.LastIndexByte(gap, '\n') + 1
				at := source.Span(lineStart, lineStart)
				width := 0
				for _, c := range buf[lineStart:start] {
					if c == '\t' {
						width += 4
					} else if c == ' ' {
						width++
					} else {
						break
					}
				}
				if !indent(width, at) {
					diags = append(diags, diag.Errorf(source, source.Span(lineStart, start), diag.CodeIndentation, "inconsistent indentation: width %d, expected one of %v", width, levels))
					skipping = true
					last = end
					adjustDepth(tok)
					continue
				}
				if text, ok := byOffset[start]; ok {
					pending, documented = text, true
				} else if strings.Count(gap, "\n") > 1 {
					documented = false
				}
				pipes = 0
			}
		}
		if skipping {
			last = end
			adjustDepth(tok)
			continue
		}
		if depth == 0 && documented {
			if tok == "fun" {
				doc, hasDoc = pending, true
			}
			documented = strings.HasPrefix(tok, "@") ||
				tok == "(" && len(out) > 0 && strings.HasPrefix(out[len(out)-1].Text, "@")
		}
		if depth == 0 && tok == "|" {
			pipes++
		}
		span := source.Span(start, end)
		out = append(out, Token{Text: tok, Span: span, Doc: doc, HasDoc: hasDoc})
		doc, hasDoc = "", false
		last = end
		adjustDepth(tok)
	}
	synth("\n", lastSpan())
	indent(0, lastSpan())
	if len(diags) > 0 {
		return nil, diags
	}
	return out, nil
}

// RecoverDelimiters creates a best-effort token stream for editor queries.
// Replace wrong closers in place and append missing ones after any trailing
// comment. Never let a synthetic token point beyond the original document.
func RecoverDelimiters(src *diag.Source, ds diag.List) []Token {
	const opens, closes = "([{", ")]}"
	buf := []byte(src.Text)
	var missing []byte
	for _, d := range ds {
		p := d.Range.Start
		_, start, ok := src.Line(p.Line)
		at := start + src.ByteColumn(p.Line, p.Character)
		if !ok || at >= len(src.Text) {
			return nil
		}
		switch diag.CodeOf(d) {
		case diag.CodeUnclosedDelimiter:
			i := strings.IndexByte(opens, buf[at])
			if i < 0 {
				return nil
			}
			missing = append(missing, closes[i])
		case diag.CodeUnexpectedCloser:
			buf[at] = ' '
		case diag.CodeMismatchedDelimiter:
			if len(d.RelatedInformation) == 0 {
				return nil
			}
			pos := d.RelatedInformation[0].Location.Range.Start
			line, _, _ := src.Line(pos.Line)
			col := src.ByteColumn(pos.Line, pos.Character)
			if col >= len(line) {
				return nil
			}
			i := strings.IndexByte(opens, line[col])
			if i < 0 {
				return nil
			}
			buf[at] = closes[i]
		default:
			return nil
		}
	}
	if len(missing) > 0 {
		buf = append(buf, '\n')
		for i := len(missing) - 1; i >= 0; i-- {
			buf = append(buf, missing[i])
		}
	}
	toks, _ := Tokens(diag.NewSource(src.Name, string(buf)))
	end := len(src.Text)
	for i := len(toks) - 1; i >= 0 && toks[i].Span.EndByte > end; i-- {
		toks[i].Span = src.Span(end, end)
	}
	return toks
}

// Lex returns the token texts without positions.
func Lex(src string) []string {
	texts, _ := LexWithDocs(src)
	return texts
}

// LexWithDocs returns the token texts and the doc comment of every fun token,
// keyed by token index.
func LexWithDocs(src string) ([]string, map[int]string) {
	toks, diags := Tokens(diag.NewSource("", src))
	if len(diags) > 0 {
		panic("lex: " + diag.MessageOf(diags[0]))
	}
	texts := make([]string, len(toks))
	docs := make(map[int]string)
	for i, t := range toks {
		texts[i] = t.Text
		if t.HasDoc {
			docs[i] = t.Doc
		}
	}
	return texts, docs
}
