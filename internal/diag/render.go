package diag

import (
	"fmt"
	"io"
	"strings"

	"github.com/charmbracelet/lipgloss"
	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"
)

// Renderer prints diagnostics with the source lines they refer to, a wavy
// underline under the offending range and the message.
type Renderer struct {
	w      io.Writer
	styles styles
	wave   string
}

type styles struct {
	header map[protocol.DiagnosticSeverity]lipgloss.Style
	mark   map[protocol.DiagnosticSeverity]lipgloss.Style
	gutter lipgloss.Style
	code   lipgloss.Style
}

// Wave is the character repeated under the offending source range.
const Wave = "~"

// NewRenderer returns a renderer that writes to w. Colors are enabled only
// when w is a terminal, so redirected output stays plain text.
func NewRenderer(w io.Writer) *Renderer {
	r := lipgloss.NewRenderer(w)
	red, yellow, blue, gray := lipgloss.Color("1"), lipgloss.Color("3"), lipgloss.Color("4"), lipgloss.Color("8")
	return &Renderer{
		w: w,
		styles: styles{
			header: map[protocol.DiagnosticSeverity]lipgloss.Style{
				protocol.DiagnosticSeverityError:       r.NewStyle().Foreground(red).Bold(true),
				protocol.DiagnosticSeverityWarning:     r.NewStyle().Foreground(yellow).Bold(true),
				protocol.DiagnosticSeverityInformation: r.NewStyle().Foreground(blue).Bold(true),
				protocol.DiagnosticSeverityHint:        r.NewStyle().Foreground(gray).Bold(true),
			},
			mark: map[protocol.DiagnosticSeverity]lipgloss.Style{
				protocol.DiagnosticSeverityError:       r.NewStyle().Foreground(red),
				protocol.DiagnosticSeverityWarning:     r.NewStyle().Foreground(yellow),
				protocol.DiagnosticSeverityInformation: r.NewStyle().Foreground(blue),
				protocol.DiagnosticSeverityHint:        r.NewStyle().Foreground(gray),
			},
			gutter: r.NewStyle().Foreground(blue),
			code:   r.NewStyle().Faint(true),
		},
		wave: Wave,
	}
}

// RenderError prints the diagnostics carried by err and reports whether err
// was a diagnostics error. Other errors are left to the caller.
func (r *Renderer) RenderError(err error) bool {
	de, ok := AsError(err)
	if !ok {
		return false
	}
	for i, f := range de.Files {
		if i > 0 {
			fmt.Fprintln(r.w)
		}
		r.RenderFile(f)
	}
	return true
}

// RenderFile prints every diagnostic of one file, ordered by position.
func (r *Renderer) RenderFile(f *File) {
	ds := append(List(nil), f.Diagnostics...)
	ds.Sort()
	for i, d := range ds {
		if i > 0 {
			fmt.Fprintln(r.w)
		}
		r.render(f.Source, d)
	}
}

func (r *Renderer) render(src *Source, d Diagnostic) {
	severity := d.Severity
	if severity == 0 {
		severity = protocol.DiagnosticSeverityError
	}
	header, mark := r.styles.header[severity], r.styles.mark[severity]
	label := severityLabel(severity)
	if code := CodeOf(d); code != "" {
		label += r.styles.code.Render("[" + code + "]")
	}
	fmt.Fprintf(r.w, "%s: %s\n", header.Render(label), MessageOf(d))

	name := src.Name
	if name == "" {
		name = "<source>"
	}
	start, end := d.Range.Start, d.Range.End
	// The gutter is as wide as the largest line number in the excerpt.
	width := len(fmt.Sprint(max(start.Line, end.Line) + 1))
	pad := strings.Repeat(" ", width)
	fmt.Fprintf(r.w, "%s %s %s:%d:%d\n", pad, r.styles.gutter.Render("-->"), name, start.Line+1, start.Character+1)

	// Show the lines the range covers, at most three, and only lines that exist.
	first, last := start.Line, end.Line
	if end.Character == 0 && last > first {
		last--
	}
	if last > first+2 {
		last = first + 2
	}
	var lines []string
	for row := first; row <= last; row++ {
		text, _, ok := src.Line(row)
		if !ok {
			break
		}
		lines = append(lines, text)
	}
	if len(lines) == 0 {
		return
	}
	fmt.Fprintf(r.w, "%s%s %s\n", pad, strings.Repeat(" ", width), r.styles.gutter.Render("|"))
	for i, text := range lines {
		row := first + uint32(i)
		number := fmt.Sprintf("%*d", width, row+1)
		fmt.Fprintf(r.w, "%s%s %s %s\n", pad, r.styles.gutter.Render(number), r.styles.gutter.Render("|"), expandTabs(text))

		from, to := uint32(0), uint32(UTF16Len(text))
		if row == start.Line {
			from = start.Character
		}
		if row == end.Line {
			to = end.Character
		}
		under := displayWidth(text, src.ByteColumn(row, from))
		span := displayWidth(text, src.ByteColumn(row, to)) - under
		if span < 1 {
			span = 1
		}
		line := pad + strings.Repeat(" ", width) + " " + r.styles.gutter.Render("|") + " " + strings.Repeat(" ", under) + mark.Render(strings.Repeat(r.wave, span))
		if row == first+uint32(len(lines)-1) {
			line += " " + mark.Render(MessageOf(d))
		}
		fmt.Fprintln(r.w, line)
	}
	for _, rel := range d.RelatedInformation {
		loc := rel.Location
		name := string(loc.URI)
		switch {
		case loc.URI == uri.File(src.Name):
			name = src.Name
		case loc.URI.IsFile():
			if path := loc.URI.FsPath(); path != "" {
				name = path
			}
		}
		fmt.Fprintf(r.w, "%s %s %s (%s:%d:%d)\n", pad, r.styles.gutter.Render("="),
			rel.Message, name, loc.Range.Start.Line+1, loc.Range.Start.Character+1)
	}
}

func severityLabel(s protocol.DiagnosticSeverity) string {
	switch s {
	case protocol.DiagnosticSeverityWarning:
		return "warning"
	case protocol.DiagnosticSeverityInformation:
		return "info"
	case protocol.DiagnosticSeverityHint:
		return "hint"
	}
	return "error"
}

// expandTabs replaces tabs with four spaces so underlines line up.
func expandTabs(s string) string {
	return strings.ReplaceAll(s, "\t", "    ")
}

// displayWidth returns the terminal width of text[:col] with tabs expanded.
func displayWidth(text string, col int) int {
	if col > len(text) {
		col = len(text)
	}
	return lipgloss.Width(expandTabs(text[:col]))
}
