package luaruntime

import (
	"fmt"
	"strings"
)

// LuaFunction describes the portable subset exposed through Lua.<library>.
// The editor and runtime use the same allowlist.
type LuaFunction struct {
	Library, Name, Params, Result, Doc string
}

var LuaFunctions = []LuaFunction{
	{"string", "len", "s: Str", "Int", "Return the length in bytes."},
	{"string", "lower", "s: Str", "Str", "Convert uppercase letters to lowercase."},
	{"string", "upper", "s: Str", "Str", "Convert lowercase letters to uppercase."},
	{"string", "reverse", "s: Str", "Str", "Reverse the bytes in a string."},
	{"string", "sub", "s: Str, first: Int, last: Int = -1", "Str", "Extract a substring using inclusive, one-based Lua byte indices."},
	{"string", "rep", "s: Str, n: Int", "Str", "Repeat a string n times."},
	{"string", "char", "*bytes: Int", "Str", "Build a string from byte values."},
	{"string", "format", "format: Str, *values: Any", "Str", "Format values with a Lua format string."},
	{"string", "find", "s: Str, pattern: Str, init: Int = 1", "Option'Int", "Find the first Lua-pattern match; returns its position or None."},
	{"string", "match", "s: Str, pattern: Str", "Option'Str", "Return the first Lua-pattern capture or None."},
	{"string", "gmatch", "s: Str, pattern: Str", "Iterator'Str", "Return an iterator over successive Lua-pattern matches."},
	{"string", "gsub", "s: Str, pattern: Str, replacement: Str", "Str", "Replace Lua-pattern matches and return the resulting string."},
	{"string", "byte", "s: Str, index: Int = 1", "Option'Int", "Return the byte value at the one-based index or None."},
	{"math", "abs", "x: Number", "Number", "Return the absolute value."},
	{"math", "ceil", "x: Number", "Int", "Round toward positive infinity."},
	{"math", "floor", "x: Number", "Int", "Round toward negative infinity."},
	{"math", "sqrt", "x: Number", "Decimal", "Return the square root."},
	{"math", "exp", "x: Number", "Decimal", "Return e raised to x."},
	{"math", "log", "x: Number", "Decimal", "Return the natural logarithm."},
	{"math", "sin", "x: Number", "Decimal", "Return the sine of an angle in radians."},
	{"math", "cos", "x: Number", "Decimal", "Return the cosine of an angle in radians."},
	{"math", "tan", "x: Number", "Decimal", "Return the tangent of an angle in radians."},
	{"math", "rad", "degrees: Number", "Decimal", "Convert degrees to radians."},
	{"math", "deg", "radians: Number", "Decimal", "Convert radians to degrees."},
	{"math", "min", "x: Number, *rest: Number", "Number", "Return the smallest argument."},
	{"math", "max", "x: Number, *rest: Number", "Number", "Return the largest argument."},
	{"math", "fmod", "x: Number, y: Number", "Decimal", "Return the remainder of x divided by y."},
	{"math", "modf", "x: Number", "Tuple'Int'Decimal", "Split x into integer and fractional parts."},
	{"math", "random", "", "Decimal", "Return a pseudo-random number in [0, 1)."},
	{"math", "randomseed", "seed: Int", "None", "Seed the pseudo-random generator."},
	{"table", "concat", "items: List'Str, separator: Str = \"\"", "Str", "Join a list of strings."},
	{"table", "insert", "items: Any, index: Int, value: Any", "None", "Insert a value into a Lua-style array."},
	{"table", "remove", "items: Any, index: Int", "Any", "Remove and return a value from a Lua-style array."},
	{"table", "sort", "items: Any", "None", "Sort a Lua-style array in place."},
	{"table", "pack", "*values: Any", "Any", "Pack values into a Lua table with a length field."},
	{"os", "clock", "", "Decimal", "Return CPU time in seconds."},
	{"os", "time", "", "Int", "Return the current system time."},
	{"os", "date", "format: Str = \"%c\"", "Any", "Format a date using Lua's os.date patterns."},
}

func luaBindings() string {
	var b strings.Builder
	b.WriteString(`
do
local unpack = table.unpack or unpack
local function wrap(lib,name)
    return function(...)
        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)
        local args = {...}
        for i=1,#args do
            local v=args[i]
            if type(v)=='table' and R.numeric(v) then
                args[i]=tonumber(R.numberKey(v))
            end
        end
        local result = fn(unpack(args))
        if result == nil then return R.None end
        return result
    end
end
R.Lua = {__module=true}
`)
	seen := map[string]bool{}
	for _, f := range LuaFunctions {
		if !seen[f.Library] {
			fmt.Fprintf(&b, "R.Lua.%s={__module=true}\n", f.Library)
			seen[f.Library] = true
		}
		if f.Library == "math" && f.Name == "modf" {
			fmt.Fprintf(&b, "R.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end\n")
			continue
		}
		fmt.Fprintf(&b, "R.Lua.%s.%s=wrap(%s,%q)\n", f.Library, f.Name, f.Library, f.Name)
	}
	return b.String() + "end\n"
}
