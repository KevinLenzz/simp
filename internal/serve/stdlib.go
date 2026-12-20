package serve

import (
	"strings"

	"go.lsp.dev/protocol"
	"simp/internal/luaruntime"
)

type builtinSignature struct{ params, result string }

func standardFunction(container, name, params, result, doc string) *indexSymbol {
	return &indexSymbol{Name: name, Container: container, Kind: symBuiltin, Signature: &builtinSignature{params, result}, HasDoc: true, Doc: doc}
}

func (s *indexSymbol) signatureLabel() string {
	label := s.Name + "(" + s.Signature.params + ")"
	if s.Signature.result != "" {
		label += ": " + s.Signature.result
	}
	return label
}

func (s *indexSymbol) signatureHelp(active uint32) *protocol.SignatureHelp {
	sig := protocol.SignatureInformation{Label: s.signatureLabel(), Documentation: &protocol.MarkupContent{Kind: protocol.MarkupKindMarkdown, Value: s.Doc}}
	if s.Signature.params != "" {
		for _, p := range strings.Split(s.Signature.params, ", ") {
			sig.Parameters = append(sig.Parameters, protocol.ParameterInformation{Label: protocol.String(p)})
		}
		active = min(active, uint32(len(sig.Parameters)-1))
	} else {
		active = 0
	}
	return &protocol.SignatureHelp{Signatures: []protocol.SignatureInformation{sig}, ActiveParameter: protocol.NewNullable(active)}
}

func standardModule(name string) *indexSymbol {
	mod := &indexSymbol{Name: name, Kind: symModule, Container: "builtin", Opaque: true, Members: map[string]*indexSymbol{}}
	if name == "Lua" {
		for _, f := range luaruntime.LuaFunctions {
			lib := mod.Members[f.Library]
			if lib == nil {
				lib = &indexSymbol{Name: f.Library, Kind: symModule, Container: "Lua", Members: map[string]*indexSymbol{}}
				mod.Members[f.Library] = lib
			}
			lib.Members[f.Name] = standardFunction("Lua."+f.Library, f.Name, f.Params, f.Result, f.Doc)
		}
		return mod
	}
	// Keep this list to scalar functions and const char * inputs supported by cinter.
	for _, f := range []struct{ name, params, result, doc string }{
		{"abs", "x: Int", "Int", "Absolute value of a C int."},
		{"strlen", "s: Str", "Int", "Count bytes before the first NUL."},
		{"strcmp", "a: Str, b: Str", "Int", "Compare two NUL-terminated strings."},
		{"puts", "s: Str", "Int", "Write a string and newline to C stdout."},
		{"atoi", "s: Str", "Int", "Convert a decimal string to a C int."},
		{"sqrt", "x: Decimal", "Decimal", "Return the square root."},
		{"pow", "x: Decimal, y: Decimal", "Decimal", "Raise x to the power y."},
		{"fabs", "x: Decimal", "Decimal", "Return the absolute value."},
		{"floor", "x: Decimal", "Decimal", "Round down."},
		{"ceil", "x: Decimal", "Decimal", "Round up."},
		{"sin", "x: Decimal", "Decimal", "Sine in radians."},
		{"cos", "x: Decimal", "Decimal", "Cosine in radians."},
		{"tan", "x: Decimal", "Decimal", "Tangent in radians."},
		{"exp", "x: Decimal", "Decimal", "Return e raised to x."},
		{"log", "x: Decimal", "Decimal", "Return the natural logarithm."},
	} {
		mod.Members[f.name] = standardFunction("C", f.name, f.params, f.result, f.doc+" Requires LuaJIT or a native build.")
	}
	return mod
}
