package grammar

import (
	"fmt"
	"strings"
	"testing"

	ts "github.com/odvcencio/gotreesitter"
)

const incrementalProgram = `fun alpha(a, b)=
    if a < b:
        return a
    else:
        return b

fun beta(xs)=
    total := 0
    for x in xs:
        total = total + x
    return total

fun gamma(n)=
    i := 0
    while i < n:
        i = i + 1
    return i

print(alpha(1, 2), beta([1, 2, 3]), gamma(5))
`

func pointAt(src []byte, off int) ts.Point {
	row, col := 0, 0
	for i := 0; i < off && i < len(src); i++ {
		if src[i] == '\n' {
			row, col = row+1, 0
		} else {
			col++
		}
	}
	return ts.Point{Row: uint32(row), Column: uint32(col)}
}

// replace returns the edited source and the edit that turns old into it.
func replace(old []byte, start, end int, text string) ([]byte, ts.InputEdit) {
	edited := append(append(append([]byte{}, old[:start]...), text...), old[end:]...)
	return edited, ts.InputEdit{
		StartByte:   uint32(start),
		OldEndByte:  uint32(end),
		NewEndByte:  uint32(start + len(text)),
		StartPoint:  pointAt(old, start),
		OldEndPoint: pointAt(old, end),
		NewEndPoint: pointAt(edited, start+len(text)),
	}
}

// treeString serializes every node with its type and position.
func treeString(lang *ts.Language, n *ts.Node) string {
	var b strings.Builder
	var walk func(*ts.Node)
	walk = func(n *ts.Node) {
		fmt.Fprintf(&b, "(%s %d:%d-%d:%d", n.Type(lang), n.StartPoint().Row, n.StartPoint().Column, n.EndPoint().Row, n.EndPoint().Column)
		for i := 0; i < n.ChildCount(); i++ {
			b.WriteByte(' ')
			walk(n.Child(i))
		}
		b.WriteByte(')')
	}
	walk(n)
	return b.String()
}

type incrementalCase struct {
	name       string
	find       string
	replacable string // defaults to find
	text       string
}

func TestIncrementalMatchesFresh(t *testing.T) {
	lang := Language()
	base := []byte(incrementalProgram)
	cases := []incrementalCase{
		{"same length", "alpha(1, 2)", "alpha(1, 2)", "alpha(1, 9)"},
		{"inside block", "total = total + x", "total = total + x", "total = total + x * 2"},
		{"return value", "return b", "return b", "return b + 0"},
		{"new statement in block", "    i := 0\n", "    i := 0\n", "    i := 0\n    print(i)\n"},
		{"dedent a statement", "        total = total + x\n", "        total = total + x\n", "    total = total + x\n"},
		{"new top-level function", "fun beta(xs)=", "fun beta(xs)=", "fun delta()=\n    return 4\n\nfun beta(xs)="},
		{"delete a statement", "        i = i + 1\n", "        i = i + 1\n", ""},
		{"header comment", "", "", "// header\n"},
		{"new block", "    return i\n", "    return i\n", "    if i > 0:\n        return i\n    return 0\n"},
	}
	for _, gate := range []bool{true, false} {
		t.Run(fmt.Sprintf("frontierProof=%v", gate), func(t *testing.T) {
			prefixFrontierProof = gate
			defer func() { prefixFrontierProof = true }()
			reused := 0
			for _, tc := range cases {
				start := 0
				if tc.find != "" {
					start = strings.Index(incrementalProgram, tc.find)
					if start < 0 {
						t.Fatalf("%s: anchor not found", tc.name)
					}
				}
				end := start + len(tc.replacable)
				edited, edit := replace(base, start, end, tc.text)

				fresh, err := Parse(edited)
				if err != nil {
					t.Fatal(err)
				}
				old, err := Parse(base)
				if err != nil {
					t.Fatal(err)
				}
				previous := old.Copy()
				previous.Edit(edit)
				next, profile, err := NewParser().ParseIncrementalProfiled(edited, previous)
				if err != nil {
					t.Fatal(err)
				}
				want, got := treeString(lang, fresh.RootNode()), treeString(lang, next.RootNode())
				if want != got {
					t.Errorf("%s: incremental tree differs from a fresh parse\n fresh: %s\n  inc: %s", tc.name, want, got)
				}
				// Admission is the scanner's own claim: if the runtime does not
				// accept it, the two capability interfaces are not in effect.
				if profile.ReuseUnsupported && profile.ReuseUnsupportedReason == "external_scanner_unsupported" {
					t.Errorf("%s: scanner is not admitted for incremental reuse", tc.name)
				}
				if profile.ReusedSubtrees > 0 || profile.ReusedBytes > 0 {
					reused++
				}
				t.Logf("%-24s subtrees=%d bytes=%d route=%v rejectDirty=%d frontier=%d", tc.name,
					profile.ReusedSubtrees, profile.ReusedBytes, profile.OldTreeReuseRoute,
					profile.ReuseRejectDirty, profile.ReuseRejectFrontierProofUnavailable)
				old.Release()
				previous.Release()
				fresh.Release()
				next.Release()
			}
			// The remaining fallbacks come from the runtime's own gates
			// (fresh-result verification and prefix-frontier proofs), which
			// this test records rather than asserts.
			t.Logf("%d/%d edits reused part of the old tree", reused, len(cases))
		})
	}
}
