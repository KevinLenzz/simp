package build

import (
	"fmt"
	"strings"

	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"

	"simp/internal/diag"
	"simp/internal/syntax"
)

// One entry per physical line of the linked unit, before macro expansion.
// Indentation is measured in UTF-16 units, as are diagnostic columns.
type sourceMap []lineOrigin
type lineOrigin struct {
	file         *diag.Source
	line, indent uint32
}

func (m *sourceMap) appendFile(path, text string) {
	if m == nil {
		return
	}
	file := diag.NewSource(path, text)
	count := strings.Count(text, "\n") + 1
	for i := 0; i < count; i++ {
		*m = append(*m, lineOrigin{file, uint32(i), 0})
	}
}

func (m *sourceMap) appendModule(path, text, mask string) {
	if m == nil {
		return
	}
	file := diag.NewSource(path, text)
	*m = append(*m, lineOrigin{file: file}) // synthetic mod header
	line := uint32(0)
	for i := 0; i < len(text); i++ {
		if i == 0 || text[i-1] == '\n' {
			indent := uint32(4)
			// The loader never indents a continuation inside a literal.
			if i > 0 && mask[i-1] != '\n' {
				indent = 0
			}
			*m = append(*m, lineOrigin{file, line, indent})
			line++
		}
	}
}

func lexicalError(path, text string, cause error) error {
	src := diag.NewSource(path, text)
	if _, ds := syntax.Tokens(src); len(ds) > 0 {
		return &diag.Error{Files: []*diag.File{{Source: src, Diagnostics: ds}}}
	}
	return fmt.Errorf("%s: %w", path, cause)
}

func (m sourceMap) position(p protocol.Position) (*diag.Source, protocol.Position) {
	o := m[min(int(p.Line), len(m)-1)]
	p.Line = o.line
	p.Character -= min(p.Character, o.indent)
	return o.file, p
}

func (m sourceMap) location(r protocol.Range) (*diag.Source, protocol.Range) {
	file, start := m.position(r.Start)
	last, end := m.position(r.End)
	if last != file || end.Line < start.Line || end.Line == start.Line && end.Character < start.Character {
		end = start
	}
	return file, protocol.Range{Start: start, End: end}
}

// Keep lowering and checking in linked coordinates. Translate both the
// primary diagnostic and its notes only at the reporting boundary.
func (m sourceMap) remap(text string, err error) error {
	de, ok := diag.AsError(err)
	if !ok || len(m) == 0 {
		return err
	}
	out := &diag.Error{}
	files := make(map[*diag.Source]*diag.File)
	for _, unit := range de.Files {
		for _, d := range syntax.OriginalDiagnostics(text, unit.Source, unit.Diagnostics) {
			src, r := m.location(d.Range)
			d.Range = r
			for i := range d.RelatedInformation {
				loc := &d.RelatedInformation[i].Location
				if loc.URI == uri.File(unit.Source.Name) {
					other, span := m.location(loc.Range)
					loc.URI, loc.Range = uri.File(other.Name), span
				}
			}
			if files[src] == nil {
				files[src] = &diag.File{Source: src}
				out.Files = append(out.Files, files[src])
			}
			files[src].Diagnostics = append(files[src].Diagnostics, d)
		}
	}
	return out
}
