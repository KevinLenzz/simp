// Package diag defines the diagnostics shared by the command line compiler and
// a future language server.
//
// A Diagnostic is the LSP structure from go.lsp.dev/protocol, so the terminal
// renderer and an editor's publishDiagnostics consume the same values. Parser,
// semantic checker and loader all append diagnostics instead of stopping at the
// first problem, which lets one compilation report every error it can find.
package diag

import (
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"

	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"
)

// Diagnostic is one problem found in a source file.
type Diagnostic = protocol.Diagnostic

// SourceName labels Simp diagnostics in editors.
const SourceName = "simp"

// Diagnostic codes are stable identifiers that editors can filter or link to.
const (
	CodeLex                 = "lex"
	CodeUnclosedDelimiter   = "unclosed-delimiter"
	CodeUnexpectedCloser    = "unexpected-closing-delimiter"
	CodeMismatchedDelimiter = "mismatched-delimiter"
	CodeInvalidPrefix       = "invalid-name-prefix"
	CodeUnterminatedString  = "unterminated-string"
	CodeUnterminatedComment = "unterminated-comment"
	CodeIndentation         = "inconsistent-indentation"
	CodeSyntax              = "syntax"
	CodeMacro               = "macro"
	CodeImport              = "import"
	CodeUndefined           = "undefined-variable"
	CodeUndeclaredAssign    = "undeclared-assignment"
	CodeUnknownModule       = "unknown-module"
	CodeUnknownMember       = "unknown-member"
	CodePrivateAccess       = "private-access"
	CodeNameCase            = "name-case"
	CodeBreakOutsideLoop    = "break-outside-loop"
	CodeUnknownLabel        = "unknown-label"
	CodeOutsideFunction     = "outside-function"
	CodeTypeParameter       = "undeclared-type-parameter"
	CodeBlockingCallback    = "blocking-callback"
	CodeUnsupportedKeyword  = "unsupported-keyword"
	CodeDuplicateDefinition = "duplicate-definition"
	CodeUnreachablePattern  = "unreachable-pattern"
	CodeNonExhaustive       = "non-exhaustive-match"
)

// Point is a zero-based row and byte column.
type Point struct {
	Row    uint32
	Column uint32
}

// Span is a source range: byte offsets together with their start and end points.
type Span struct {
	Start, End         Point
	StartByte, EndByte int
}

// Between returns the span from the start of a to the end of b.
func Between(a, b Span) Span {
	return Span{Start: a.Start, End: b.End, StartByte: a.StartByte, EndByte: b.EndByte}
}

// Source is a text with the line index needed to convert spans to LSP ranges.
type Source struct {
	Name   string
	Text   string
	starts []int
}

// NewSource indexes the line starts of text.
func NewSource(name, text string) *Source {
	s := &Source{Name: name, Text: text, starts: []int{0}}
	for i := 0; i < len(text); i++ {
		if text[i] == '\n' {
			s.starts = append(s.starts, i+1)
		}
	}
	return s
}

// Point returns the row and byte column of a byte offset.
func (s *Source) Point(off int) Point {
	if off < 0 {
		off = 0
	}
	if off > len(s.Text) {
		off = len(s.Text)
	}
	row := sort.SearchInts(s.starts, off+1) - 1
	return Point{Row: uint32(row), Column: uint32(off - s.starts[row])}
}

// Span builds a span from two byte offsets.
func (s *Source) Span(start, end int) Span {
	return Span{Start: s.Point(start), End: s.Point(end), StartByte: start, EndByte: end}
}

// Line returns the text of a zero-based row without its line break, its byte
// offset and whether the row exists.
func (s *Source) Line(row uint32) (text string, start int, ok bool) {
	if int(row) >= len(s.starts) {
		return "", 0, false
	}
	start = s.starts[row]
	end := len(s.Text)
	if int(row)+1 < len(s.starts) {
		end = s.starts[row+1] - 1
	}
	return strings.TrimSuffix(s.Text[start:end], "\r"), start, true
}

// Range converts a span to LSP positions: zero-based lines and UTF-16 columns.
func (s *Source) Range(span Span) protocol.Range {
	return protocol.Range{Start: s.position(span.Start), End: s.position(span.End)}
}

func (s *Source) position(p Point) protocol.Position {
	line, _, ok := s.Line(p.Row)
	if !ok {
		return protocol.Position{Line: p.Row, Character: p.Column}
	}
	col := int(p.Column)
	if col > len(line) {
		col = len(line)
	}
	return protocol.Position{Line: p.Row, Character: uint32(UTF16Len(line[:col]))}
}

// ByteColumn converts an LSP character offset on a row back to a byte column.
func (s *Source) ByteColumn(row, char uint32) int {
	line, _, ok := s.Line(row)
	if !ok {
		return int(char)
	}
	units := 0
	for i, r := range line {
		if units >= int(char) {
			return i
		}
		units += utf16Units(r)
	}
	return len(line)
}

// UTF16Len returns the length of s in UTF-16 code units.
func UTF16Len(s string) int {
	n := 0
	for _, r := range s {
		n += utf16Units(r)
	}
	return n
}

func utf16Units(r rune) int {
	if r >= 0x10000 {
		return 2
	}
	return 1
}

// New builds a diagnostic for a span of a source.
func New(src *Source, span Span, severity protocol.DiagnosticSeverity, code, message string) Diagnostic {
	return Diagnostic{
		Range:    src.Range(span),
		Severity: severity,
		Code:     protocol.String(code),
		Source:   protocol.NewOptional(SourceName),
		Message:  protocol.String(message),
	}
}

// Errorf builds an error diagnostic.
func Errorf(src *Source, span Span, code, format string, args ...any) Diagnostic {
	return New(src, span, protocol.DiagnosticSeverityError, code, fmt.Sprintf(format, args...))
}

// Warningf builds a warning diagnostic.
func Warningf(src *Source, span Span, code, format string, args ...any) Diagnostic {
	return New(src, span, protocol.DiagnosticSeverityWarning, code, fmt.Sprintf(format, args...))
}

// WithRelated attaches a secondary location, such as the first declaration.
func WithRelated(d Diagnostic, src *Source, span Span, message string) Diagnostic {
	d.RelatedInformation = append(d.RelatedInformation, protocol.DiagnosticRelatedInformation{
		Location: protocol.Location{URI: uri.File(src.Name), Range: src.Range(span)},
		Message:  message,
	})
	return d
}

// List holds the diagnostics of one source file.
type List []Diagnostic

// Sort orders diagnostics by position, then by severity and code.
func (l List) Sort() {
	sort.SliceStable(l, func(i, j int) bool {
		a, b := l[i], l[j]
		if a.Range.Start.Line != b.Range.Start.Line {
			return a.Range.Start.Line < b.Range.Start.Line
		}
		if a.Range.Start.Character != b.Range.Start.Character {
			return a.Range.Start.Character < b.Range.Start.Character
		}
		if a.Severity != b.Severity {
			return a.Severity < b.Severity
		}
		return CodeOf(a) < CodeOf(b)
	})
}

// HasErrors reports whether any diagnostic blocks compilation. An unset
// severity counts as an error, as LSP clients do.
func (l List) HasErrors() bool {
	for _, d := range l {
		if d.Severity == 0 || d.Severity == protocol.DiagnosticSeverityError {
			return true
		}
	}
	return false
}

// CodeOf returns the diagnostic code as text.
func CodeOf(d Diagnostic) string {
	switch code := d.Code.(type) {
	case protocol.String:
		return string(code)
	case protocol.Integer:
		return strconv.Itoa(int(code))
	}
	return ""
}

// MessageOf returns the diagnostic message as plain text.
func MessageOf(d Diagnostic) string {
	switch message := d.Message.(type) {
	case protocol.String:
		return string(message)
	case *protocol.MarkupContent:
		return message.Value
	}
	return ""
}

// File pairs a source with the diagnostics found in it.
type File struct {
	Source      *Source
	Diagnostics List
}

// Error reports that compilation stopped because of diagnostics.
type Error struct {
	Files []*File
}

// HasErrors reports whether any file has a diagnostic that blocks compilation.
func (e *Error) HasErrors() bool {
	for _, f := range e.Files {
		if f.Diagnostics.HasErrors() {
			return true
		}
	}
	return false
}

// Count returns the number of diagnostics across all files.
func (e *Error) Count() int {
	n := 0
	for _, f := range e.Files {
		n += len(f.Diagnostics)
	}
	return n
}

func (e *Error) Error() string {
	for _, f := range e.Files {
		f.Diagnostics.Sort()
		for _, d := range f.Diagnostics {
			if d.Severity == 0 || d.Severity == protocol.DiagnosticSeverityError {
				name := f.Source.Name
				if name == "" {
					name = "<source>"
				}
				return fmt.Sprintf("%s:%d:%d: %s", name, d.Range.Start.Line+1, d.Range.Start.Character+1, MessageOf(d))
			}
		}
	}
	if e.Count() == 0 {
		return "diagnostics"
	}
	return fmt.Sprintf("%d diagnostics", e.Count())
}

// AsError extracts diagnostics from an error chain.
func AsError(err error) (*Error, bool) {
	var de *Error
	if errors.As(err, &de) {
		return de, true
	}
	return nil, false
}
