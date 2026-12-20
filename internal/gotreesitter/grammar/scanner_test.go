package grammar

import (
	"bytes"
	"fmt"
	"math/rand"
	"testing"

	ts "github.com/odvcencio/gotreesitter"
)

func TestCheckpointRoundTrip(t *testing.T) {
	s := &Scanner{}
	buf := make([]byte, 4096)
	states := [][]uint32{{0}, {0, 4}, {0, 2, 8, 2}, {0, 1 << 31}, fullStack()}
	seen := map[string][]uint32{}
	for _, indents := range states {
		payload := &State{Indents: append([]uint32(nil), indents...)}
		n := s.Serialize(payload, buf)
		if n == 0 {
			t.Fatalf("state %v has no checkpoint", indents)
		}
		if n > len(buf) {
			t.Fatalf("state %v wrote %d bytes into a %d byte buffer", indents, n, len(buf))
		}
		encoded := string(buf[:n])
		if other, ok := seen[encoded]; ok {
			t.Fatalf("states %v and %v share the encoding %x", other, indents, encoded)
		}
		seen[encoded] = indents
		restored := s.Create().(*State)
		s.Deserialize(restored, buf[:n])
		if len(restored.Indents) != len(indents) {
			t.Fatalf("restored %v, want %v", restored.Indents, indents)
		}
		for i := range indents {
			if restored.Indents[i] != indents[i] {
				t.Fatalf("restored %v, want %v", restored.Indents, indents)
			}
		}
	}
}

// The initial state must have a non-empty encoding: zero means "absent".
func TestCheckpointInitialState(t *testing.T) {
	s := &Scanner{}
	buf := make([]byte, 4096)
	if n := s.Serialize(s.Create(), buf); n == 0 {
		t.Fatal("initial state serialized as absent")
	}
}

func fullStack() []uint32 {
	indents := make([]uint32, maxLevels)
	for i := range indents {
		indents[i] = uint32(i * 3)
	}
	return indents
}

func TestCheckpointInjective(t *testing.T) {
	s := &Scanner{}
	buf := make([]byte, 4096)
	rng := rand.New(rand.NewSource(1))
	seen := map[string]string{}
	for i := 0; i < 2000; i++ {
		depth := 1 + rng.Intn(40)
		indents := make([]uint32, depth)
		indents[0] = 0
		for j := 1; j < depth; j++ {
			indents[j] = indents[j-1] + uint32(rng.Intn(8))
		}
		n := s.Serialize(&State{Indents: indents}, buf)
		if n == 0 {
			t.Fatalf("state %v has no checkpoint", indents)
		}
		key := string(buf[:n])
		if other, ok := seen[key]; ok && other != fmt.Sprint(indents) {
			t.Fatalf("states %s and %v share an encoding", other, indents)
		}
		seen[key] = fmt.Sprint(indents)
	}
}

func TestCheckpointRejectsUnrepresentable(t *testing.T) {
	s := &Scanner{}
	small := make([]byte, 8)
	if n := s.Serialize(&State{Indents: []uint32{0, 4, 8}}, small); n != 0 {
		t.Fatalf("wrote %d bytes into an 8 byte buffer", n)
	}
	if n := s.Serialize(&State{Indents: nil}, make([]byte, 4096)); n != 0 {
		t.Fatalf("empty stack serialized as %d bytes", n)
	}
	tooDeep := make([]uint32, maxLevels+1)
	if n := s.Serialize(&State{Indents: tooDeep}, make([]byte, 8192)); n != 0 {
		t.Fatalf("oversized stack serialized as %d bytes", n)
	}
}

func TestDeserializeResetsOnGarbage(t *testing.T) {
	s := &Scanner{}
	st := &State{Indents: []uint32{0, 4, 8}}
	for _, buf := range [][]byte{nil, {}, {1}, {2, 0, 0}, append([]byte{1, 2, 0}, make([]byte, 4)...), {1, 1, 0, 0}} {
		s.Deserialize(st, buf)
		if len(st.Indents) != 1 || st.Indents[0] != 0 {
			t.Fatalf("garbage %x left state %v", buf, st.Indents)
		}
	}
}

// A failed scan must leave the state untouched, which is what
// PreservesStateOnScanFailure promises.
func TestScanFailureKeepsState(t *testing.T) {
	s := NewScanner(Language())
	st := &State{Indents: []uint32{0, 4}}
	before := append([]uint32(nil), st.Indents...)
	lx := &ts.ExternalLexer{}
	if s.Scan(st, lx, make([]bool, tokCount)) {
		t.Fatal("scan succeeded with no valid symbols")
	}
	if !bytes.Equal(uint32Bytes(before), uint32Bytes(st.Indents)) {
		t.Fatalf("state changed to %v", st.Indents)
	}
}

func uint32Bytes(v []uint32) []byte {
	out := make([]byte, 4*len(v))
	for i, x := range v {
		out[4*i] = byte(x)
		out[4*i+1] = byte(x >> 8)
		out[4*i+2] = byte(x >> 16)
		out[4*i+3] = byte(x >> 24)
	}
	return out
}
