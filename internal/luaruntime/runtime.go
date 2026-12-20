// Package luaruntime holds the Lua sources embedded into every compiled program.
package luaruntime

import "embed"

//go:embed runtime.lua numbers.lua calls.lua stdlib.lua
var files embed.FS

// Chunks returns the runtime sources in load order.
func Chunks() []string {
	var out []string
	for _, name := range []string{"runtime.lua", "numbers.lua", "calls.lua", "stdlib.lua"} {
		data, err := files.ReadFile(name)
		if err != nil {
			panic(err)
		}
		out = append(out, string(data))
	}
	return append(out, luaBindings())
}
