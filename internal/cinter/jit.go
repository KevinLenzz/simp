package cinter

import "simp/internal/compiler"

// CompileJIT compiles a single unit for a LuaJIT host and declares the
// signatures of every C function it calls.
func CompileJIT(src string) (string, error) {
	code, names, err := compiler.CompileUnit(src)
	if err != nil {
		return "", err
	}
	prelude, err := JitPrelude(src, names)
	if err != nil {
		return "", err
	}
	return compiler.WithRuntime(prelude, code), nil
}
