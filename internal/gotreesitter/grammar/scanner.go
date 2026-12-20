package grammar

import (
	"encoding/binary"

	ts "github.com/odvcencio/gotreesitter"
)

// External token indexes, in the order of Grammar's SetExternals.
const (
	tokNewline = iota
	tokIndent
	tokDedent
	tokCount
)

const (
	// TabWidth is the number of indentation columns a tab occupies.
	TabWidth = 4
	// maxLevels bounds the indentation stack so that every reachable state
	// fits in the runtime's 4096-byte checkpoint buffer.
	maxLevels = 1023
)

// State is the complete scanner state: the stack of indentation widths.
// Indents[0] is the root level 0. Nothing else influences a later Scan, so
// this struct is exactly what a checkpoint has to capture.
type State struct {
	Indents []uint32
}

// Scanner produces the _newline, _indent and _dedent tokens from the
// indentation of each line.
//
// Tokens are zero-width at the position where Scan starts; the newline and the
// indentation after it are skipped, and the parser reads them again on the
// next call. That keeps the state down to the indentation stack: every call
// re-measures the line it is on.
type Scanner struct {
	syms [tokCount]ts.Symbol
}

// NewScanner binds a scanner to the external symbols of a generated language.
func NewScanner(lang *ts.Language) *Scanner {
	s := &Scanner{}
	for i := 0; i < tokCount && i < len(lang.ExternalSymbols); i++ {
		s.syms[i] = lang.ExternalSymbols[i]
	}
	return s
}

func (s *Scanner) Create() any { return &State{Indents: []uint32{0}} }

func (s *Scanner) Destroy(any) {}

// Checkpoint layout: version (1 byte), level count (2 bytes, little endian),
// then one width per level (4 bytes, little endian). The layout is fixed and
// carries its own length, so two different states never encode to the same
// bytes and no encoding is a prefix of another.
const (
	checkpointVersion = 1
	checkpointHeader  = 3
	checkpointEntry   = 4
)

// Serialize writes the complete state. The initial state has a non-empty
// encoding, which the checkpoint store needs to tell it apart from an absent
// checkpoint. Zero is returned only for a state the scanner never creates.
func (s *Scanner) Serialize(payload any, buf []byte) int {
	st := payload.(*State)
	n := len(st.Indents)
	if n == 0 || n > maxLevels || checkpointHeader+n*checkpointEntry > len(buf) {
		return 0
	}
	buf[0] = checkpointVersion
	binary.LittleEndian.PutUint16(buf[1:], uint16(n))
	for i, width := range st.Indents {
		binary.LittleEndian.PutUint32(buf[checkpointHeader+i*checkpointEntry:], width)
	}
	return checkpointHeader + n*checkpointEntry
}

// Deserialize restores a state written by Serialize. An empty or malformed
// snapshot resets the scanner, which is the initial state.
func (s *Scanner) Deserialize(payload any, buf []byte) {
	st := payload.(*State)
	if len(buf) < checkpointHeader || buf[0] != checkpointVersion {
		st.Indents = []uint32{0}
		return
	}
	n := int(binary.LittleEndian.Uint16(buf[1:]))
	if n == 0 || n > maxLevels || len(buf) != checkpointHeader+n*checkpointEntry {
		st.Indents = []uint32{0}
		return
	}
	indents := make([]uint32, n)
	for i := range indents {
		indents[i] = binary.LittleEndian.Uint32(buf[checkpointHeader+i*checkpointEntry:])
	}
	st.Indents = indents
}

// SupportsIncrementalReuse certifies that the serialized state is everything a
// later Scan depends on, so a reused subtree can be authenticated by comparing
// the live state with the checkpoint recorded at its boundary.
func (s *Scanner) SupportsIncrementalReuse() bool { return true }

// UsesExternalScannerCheckpoints certifies that every non-empty serialization
// is a complete, collision-free encoding of the state.
func (s *Scanner) UsesExternalScannerCheckpoints() bool { return true }

// RequiresIncrementalPrefixFrontierProof asks the parser to prove the old
// reduction frontier when an edit changes length or positions before the
// second top-level sibling. The indentation stack depends on that frontier, so
// an unprovable edit falls back to a fresh parse instead of reusing.
func (s *Scanner) RequiresIncrementalPrefixFrontierProof() bool { return prefixFrontierProof }

// prefixFrontierProof is a variable so tests can measure reuse with and
// without the gate.
var prefixFrontierProof = true

// PreservesStateOnScanFailure reports that a failed Scan leaves the state
// untouched: the stack is only changed right before a token is returned.
func (s *Scanner) PreservesStateOnScanFailure() bool { return true }

// Scan recognizes one external token. It consumes newlines, indentation and
// comment-only lines as skipped bytes, then compares the indentation of the
// first code line with the stack.
func (s *Scanner) Scan(payload any, lx *ts.ExternalLexer, valid []bool) bool {
	st := payload.(*State)
	isValid := func(i int) bool { return i < len(valid) && valid[i] }

	lx.MarkEnd()

	foundEOL := false
	measuring := false
	var width uint32
	for {
		switch lx.Lookahead() {
		case ' ', '\t':
			if measuring {
				if lx.Lookahead() == '\t' {
					width += TabWidth
				} else {
					width++
				}
			}
			lx.Advance(true)
		case '\r':
			lx.Advance(true)
		case '\n':
			foundEOL, measuring, width = true, true, 0
			lx.Advance(true)
		case '/':
			if !foundEOL || !skipSlashComment(lx) {
				return false
			}
			measuring = false
		case '(':
			if !foundEOL {
				return false
			}
			if !skipDocComment(lx) {
				// The line starts with a parenthesized expression, not a
				// doc comment: decide on the indentation measured so far.
				goto decide
			}
			measuring = false
		default:
			if lx.EOF() {
				foundEOL, width = true, 0
			}
			goto decide
		}
	}

decide:
	if !foundEOL {
		return false
	}
	top := st.Indents[len(st.Indents)-1]
	if width > top && isValid(tokIndent) {
		if len(st.Indents) >= maxLevels || width == ^uint32(0) && top == width {
			return false
		}
		st.Indents = append(st.Indents, width)
		lx.SetResultSymbol(s.syms[tokIndent])
		return true
	}
	if width < top && isValid(tokDedent) {
		st.Indents = st.Indents[:len(st.Indents)-1]
		lx.SetResultSymbol(s.syms[tokDedent])
		return true
	}
	if isValid(tokNewline) {
		lx.SetResultSymbol(s.syms[tokNewline])
		return true
	}
	return false
}

// skipSlashComment consumes a // or /* */ comment. The first slash is the
// lookahead; it is consumed before the second character is known.
func skipSlashComment(lx *ts.ExternalLexer) bool {
	lx.Advance(true)
	switch lx.Lookahead() {
	case '/':
		for !lx.EOF() && lx.Lookahead() != '\n' {
			lx.Advance(true)
		}
		return true
	case '*':
		lx.Advance(true)
		for !lx.EOF() {
			if lx.Lookahead() == '*' {
				lx.Advance(true)
				if lx.Lookahead() == '/' {
					lx.Advance(true)
					return true
				}
				continue
			}
			lx.Advance(true)
		}
		return false
	}
	return false
}

// skipDocComment consumes a (* ... *) doc comment. A parameter list such as
// (*args, **kwargs) is not a comment: either the third character is
// whitespace, or the first ")" is preceded by "*".
func skipDocComment(lx *ts.ExternalLexer) bool {
	lx.Advance(true)
	if lx.Lookahead() != '*' {
		return false
	}
	lx.Advance(true)
	compact := lx.Lookahead() != ' ' && lx.Lookahead() != '\t' && lx.Lookahead() != '\r' && lx.Lookahead() != '\n' && !lx.EOF()
	for !lx.EOF() {
		switch lx.Lookahead() {
		case '*':
			lx.Advance(true)
			if lx.Lookahead() == ')' {
				lx.Advance(true)
				return true
			}
		case ')':
			if !compact || !lx.HasPreviousBytes("*") {
				return false
			}
			lx.Advance(true)
			return true
		default:
			lx.Advance(true)
		}
	}
	return false
}
