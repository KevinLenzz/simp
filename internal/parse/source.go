package parse

import (
	"strconv"
	"strings"

	"simp/internal/ast"
	"simp/internal/diag"
	"simp/internal/syntax"
)

// ParseUnit expands the macros of src, lexes the result and parses it. It
// returns the source the tree was actually built from: when a macro call was
// expanded this is the expanded text, otherwise it is src itself. A macro error
// is reported with diag.CodeMacro. The file is never nil.
func ParseUnit(src *diag.Source) (*diag.Source, *ast.File, diag.List) {
	if src == nil {
		src = diag.NewSource("", "")
	}
	expanded, err := syntax.Expand(src.Text)
	if err != nil {
		msg := err.Error()
		if strings.HasPrefix(msg, "line ") {
			_, msg, _ = strings.Cut(msg, ": ")
		}
		return src, &ast.File{}, diag.List{diag.Errorf(src, macroErrorSpan(src, err), diag.CodeMacro, "%s", msg)}
	}
	esrc := src
	if expanded != src.Text {
		esrc = diag.NewSource(src.Name, expanded)
	}
	toks, diags := syntax.Tokens(esrc)
	if len(diags) > 0 {
		return esrc, &ast.File{}, diags
	}
	file, diags := File(esrc, toks)
	if file == nil {
		file = &ast.File{}
	}
	return esrc, file, diags
}

// macroErrorSpan points at the line a macro error names, when its message
// starts with "line N: ", and falls back to the start of the file.
func macroErrorSpan(src *diag.Source, err error) diag.Span {
	msg := err.Error()
	rest, ok := strings.CutPrefix(msg, "line ")
	if !ok {
		return src.Span(0, 0)
	}
	digits := 0
	for digits < len(rest) && rest[digits] >= '0' && rest[digits] <= '9' {
		digits++
	}
	if digits == 0 || digits >= len(rest) || rest[digits] != ':' {
		return src.Span(0, 0)
	}
	n, convErr := strconv.Atoi(rest[:digits])
	if convErr != nil || n < 1 {
		return src.Span(0, 0)
	}
	if line, start, ok := src.Line(uint32(n - 1)); ok {
		return src.Span(start+len(line)-len(strings.TrimLeft(line, " \t")), start+len(line))
	}
	return src.Span(0, 0)
}

// Source expands the macros of src, parses it and returns the syntax tree. The
// returned file is never nil.
func Source(src *diag.Source) (*ast.File, diag.List) {
	_, file, diags := ParseUnit(src)
	return file, diags
}
