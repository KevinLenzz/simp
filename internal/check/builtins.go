package check

import (
	"regexp"
	"sync"

	"simp/internal/ast"
	"simp/internal/luaruntime"
	"simp/internal/prelude"
)

// builtinPatterns match the definitions of the Lua runtime: a function
// declared as function R.name( and a value assigned as R.name = or R.name=.
// An assignment is only a definition when no comparison follows the =.
var builtinPatterns = []*regexp.Regexp{
	regexp.MustCompile(`function\s+R\.([A-Za-z_][A-Za-z_0-9]*)\s*\(`),
	regexp.MustCompile(`\bR\.([A-Za-z_][A-Za-z_0-9]*)\s*=[^=]`),
	regexp.MustCompile(`\bR\.([A-Za-z_][A-Za-z_0-9]*)\s*=\s*$`),
}

// builtinNames is the set of names the runtime defines, computed once.
var builtinNames = sync.OnceValue(func() map[string]bool {
	names := make(map[string]bool)
	for _, chunk := range luaruntime.Chunks() {
		for _, re := range builtinPatterns {
			for _, m := range re.FindAllStringSubmatch(chunk, -1) {
				names[m[1]] = true
			}
		}
	}
	// Runtime modules are names a unit can use as well.
	names["FunTools"] = true
	names["C"] = true
	return names
})

// Builtins returns the names the embedded Lua runtime defines: the R.name
// functions and values of its chunks plus the FunTools, Lua and C modules. The
// caller owns the returned map.
func Builtins() map[string]bool {
	out := make(map[string]bool, len(builtinNames()))
	for name := range builtinNames() {
		if prelude.Lookup(name) == nil {
			out[name] = true
		}
	}
	return out
}

// Globals includes the implicit library in addition to runtime primitives.
func Globals() map[string]bool {
	out := Builtins()
	prelude.Each(func(f *ast.Fun) { out[f.Name] = true })
	return out
}
