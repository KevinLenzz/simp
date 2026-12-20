package syntax

import (
	"slices"
	"sort"

	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"
	"simp/internal/diag"
)

type macroEdit struct{ from, to, start, end int }
type expansionTrace struct {
	compact string // input after dropping macro definitions
	lines   []uint32
	calls   []macroEdit
}

// OriginalDiagnostics maps generated expressions to their invocation and
// untouched text to its exact original columns. Only replay macro expansion
// for diagnostics, leaving the common successful build path unchanged.
func OriginalDiagnostics(text string, expanded *diag.Source, ds diag.List) diag.List {
	if len(ds) == 0 || expanded.Text == text {
		return ds
	}
	var trace expansionTrace
	if _, err := expand(text, &trace); err != nil || len(trace.lines) == 0 {
		return ds
	}
	compact := diag.NewSource(expanded.Name, trace.compact)
	position := func(p protocol.Position, end bool) protocol.Position {
		_, base, _ := expanded.Line(p.Line)
		off := base + expanded.ByteColumn(p.Line, p.Character)
		n := sort.Search(len(trace.calls), func(i int) bool {
			return trace.calls[i].from > off || end && trace.calls[i].from == off
		})
		if n > 0 {
			edit := trace.calls[n-1]
			switch {
			case off >= edit.to:
				off += edit.end - edit.to
			case end:
				off = edit.end
			default:
				off = edit.start
			}
		}
		pos := compact.Range(compact.Span(off, off)).Start
		pos.Line = trace.lines[min(int(pos.Line), len(trace.lines)-1)]
		return pos
	}
	translate := func(r protocol.Range) protocol.Range {
		start := position(r.Start, false)
		end := start
		if r.End != r.Start {
			end = position(r.End, true)
		}
		return protocol.Range{Start: start, End: end}
	}
	out := slices.Clone(ds)
	for i := range out {
		d := &out[i]
		d.Range = translate(d.Range)
		d.RelatedInformation = slices.Clone(d.RelatedInformation)
		for j := range d.RelatedInformation {
			loc := &d.RelatedInformation[j].Location
			if loc.URI == uri.File(expanded.Name) {
				loc.Range = translate(loc.Range)
			}
		}
	}
	return out
}
