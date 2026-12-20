package typeexpr

import (
	"slices"
	"testing"
)

func TestExpandAliases(t *testing.T) {
	aliases := map[string]Alias{
		"UserId":  {Body: Tokens("Int")},
		"Numbers": {Body: Tokens("Int|Decimal")},
		"Box":     {Params: []string{"'T"}, Body: Tokens("List'T")},
	}
	for _, tc := range []struct {
		name   string
		tokens []string
		vars   map[string]bool
		want   []string
	}{
		{"simple", []string{"UserId"}, nil, []string{"Int"}},
		{"quoted", []string{"List", "'UserId"}, nil, []string{"List", "'Int"}},
		{"union quoted", []string{"List", "'Numbers"}, nil, []string{"List", "'", "(", "Int", "|", "Decimal", ")"}},
		{"generic", []string{"Box", "'UserId"}, nil, []string{"List", "'Int"}},
		{"generic group", []string{"Box", "'", "(", "Int", "|", "Str", ")"}, nil, []string{"List", "'", "(", "Int", "|", "Str", ")"}},
		{"type variable untouched", []string{"List", "'UserId"}, map[string]bool{"UserId": true}, []string{"List", "'UserId"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := ExpandTokensVars(tc.tokens, aliases, tc.vars); !slices.Equal(got, tc.want) {
				t.Fatalf("got %q want %q", got, tc.want)
			}
		})
	}
}

func TestMultipleGenericMapKeys(t *testing.T) {
	ts := Tokens(`Book%{@id,"name",'K,'V}`)
	i := 0
	peek := func() string {
		if i >= len(ts) {
			return ""
		}
		return ts[i]
	}
	next := func() string {
		v := peek()
		if i < len(ts) {
			i++
		}
		return v
	}
	typ, err := Read(peek, next)
	if err != nil {
		t.Fatal(err)
	}
	if len(typ.Keys) != 4 || typ.Keys[2] != "'K" || typ.Keys[3] != "'V" {
		t.Fatalf("keys = %q", typ.Keys)
	}
	encoded := Encode(`Book%{@id,"name",'K,'V}`, []string{"'K", "'V"})
	if encoded == "" {
		t.Fatal("empty encoded type")
	}
}
