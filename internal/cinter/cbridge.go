package cinter

import (
	"fmt"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"simp/internal/syntax"
)

const bridgeLua = `
do
    local lib = require('simp_cbridge')
    R.cdef = function() end
    local function call(name,...)
        local f=assert(lib[name],'unknown C function: '..name)
        return f(R.cargs(...))
    end
    R.C = setmetatable({}, {
        __index=function(_,name) return function(...) return call(name,...) end end,
        __call=function(_,name,...) return call(name,...) end
    })
end
`

var prototype = regexp.MustCompile(`^([a-z ]+\*?) ([A-Za-z_][A-Za-z_0-9]*) *\(([^()]*)\)$`)

func scalarAPI(t string) string {
	switch t {
	case "char", "signed char", "unsigned char", "short", "unsigned short", "int", "unsigned", "unsigned int", "long", "unsigned long", "long long", "unsigned long long":
		return "integer"
	case "float", "double":
		return "number"
	case "const char *":
		return "string"
	}
	return ""
}

// scannedDecls splits scanner output, where every declaration ends with ';'.
func scannedDecls(s string) []string {
	var out []string
	for _, d := range strings.Split(s, ";") {
		if strings.TrimSpace(d) != "" {
			out = append(out, d)
		}
	}
	return out
}

type cSignature struct {
	result, name string
	params       []string
}

// parseCPrototype accepts the declaration spelling shared by cdef literals,
// scanned C sources and scanned system headers. Parameters carry no names.
func ParseCSignature(raw string) (cSignature, error) {
	decl := strings.Join(strings.Fields(raw), " ")
	decl = strings.Join(strings.Fields(strings.ReplaceAll(decl, "*", "* ")), " ")
	m := prototype.FindStringSubmatch(decl)
	if m == nil || (scalarAPI(m[1]) == "" && m[1] != "void") {
		return cSignature{}, fmt.Errorf("unsupported declaration %q", raw)
	}
	d := cSignature{result: m[1], name: m[2]}
	params := strings.TrimSpace(m[3])
	if params != "" && params != "void" {
		for _, param := range strings.Split(params, ",") {
			typ := strings.TrimSpace(param)
			if scalarAPI(typ) == "" {
				return cSignature{}, fmt.Errorf("unsupported parameter %q", typ)
			}
			d.params = append(d.params, typ)
		}
	}
	return d, nil
}

func (d cSignature) signature() string {
	return d.result + "(" + strings.Join(d.params, ",") + ")"
}

// bridgeCode wraps declarations as Lua C API functions. Empty input is not an error.
func bridgeCode(decls []string) (code string, names []string, err error) {
	seen := map[string]string{}
	var wrappers, entries strings.Builder
	for _, raw := range decls {
		d, err := ParseCSignature(raw)
		if err != nil {
			return "", nil, err
		}
		if old, ok := seen[d.name]; ok {
			if old != d.signature() {
				return "", nil, fmt.Errorf("conflicting declarations for %s", d.name)
			}
			continue
		}
		n := len(seen)
		seen[d.name] = d.signature()
		names = append(names, d.name)
		var values []string
		for j, typ := range d.params {
			if scalarAPI(typ) == "string" {
				values = append(values, fmt.Sprintf("luaL_checkstring(L,%d)", j+1))
			} else {
				values = append(values, fmt.Sprintf("(%s)luaL_check%s(L,%d)", typ, scalarAPI(typ), j+1))
			}
		}
		types := d.params
		if len(types) == 0 {
			types = []string{"void"}
		}
		// Keep external symbols out of the C preprocessor and wrapper namespace.
		fmt.Fprintf(&wrappers, "extern %s target%d(%s) __asm__(\"%s\");\n", d.result, n, strings.Join(types, ","), d.name)
		fmt.Fprintf(&wrappers, "static int wrap%d(lua_State *L) {\n if (lua_gettop(L)!=%d) return luaL_error(L,\"wrong argument count for %s\");\n", n, len(values), d.name)
		call := fmt.Sprintf("target%d(%s)", n, strings.Join(values, ","))
		if d.result == "void" {
			fmt.Fprintf(&wrappers, " %s; return 0;\n}\n", call)
		} else {
			fmt.Fprintf(&wrappers, " lua_push%s(L,%s); return 1;\n}\n", scalarAPI(d.result), call)
		}
		fmt.Fprintf(&entries, " lua_pushcfunction(L,wrap%d); lua_setfield(L,-2,\"%s\");\n", n, d.name)
	}
	if len(seen) == 0 {
		return "", nil, nil
	}
	return "#include <lua.h>\n#include <lauxlib.h>\n" + wrappers.String() + "int luaopen_simp_cbridge(lua_State *L) {\n lua_newtable(L);\n" + entries.String() + " return 1;\n}\n", names, nil
}

// explicitCDefs collects declarations still written by hand with cdef("...").
func explicitCDefs(src string) (decls []string, err error) {
	if !strings.Contains(src, "cdef") {
		return nil, nil
	}
	defer func() {
		if v := recover(); v != nil {
			decls = nil
			if msg, ok := v.(string); ok {
				err = fmt.Errorf("cdef: %s", msg)
				return
			}
			panic(v)
		}
	}()
	src, err = syntax.Expand(src)
	if err != nil {
		return nil, err
	}
	tokens := syntax.Lex(src)
	for i, t := range tokens {
		if t != "cdef" || (i > 0 && tokens[i-1] == ".") {
			continue
		}
		if i+3 >= len(tokens) || tokens[i+1] != "(" || tokens[i+3] != ")" {
			return nil, fmt.Errorf("cdef: expected one literal argument")
		}
		lit := tokens[i+2]
		if len(lit) < 2 || (lit[0] != '"' && lit[0] != '`') {
			return nil, fmt.Errorf("cdef: expected literal declaration")
		}
		body, ok := strings.CutSuffix(strings.TrimSpace(lit[1:len(lit)-1]), ";")
		if !ok {
			return nil, fmt.Errorf("cdef: expected terminating semicolon")
		}
		decls = append(decls, strings.Split(body, ";")...)
	}
	return decls, nil
}

func bridgeSource(src string) (string, error) {
	decls, err := explicitCDefs(src)
	if err != nil {
		return "", err
	}
	code, _, err := bridgeCode(decls)
	return code, err
}

func undeclaredCNames(decls, auto []string) ([]string, error) {
	covered := make(map[string]bool)
	for _, raw := range decls {
		d, err := ParseCSignature(raw)
		if err != nil {
			return nil, fmt.Errorf("cdef: %w", err)
		}
		covered[d.name] = true
	}
	var missing []string
	for _, name := range auto {
		if !covered[name] {
			missing = append(missing, name)
		}
	}
	return missing, nil
}

// CDeclarations merges hand-written declarations with signatures read from the
// system headers for every C function the program calls without declaring it.
func CDeclarations(src string, auto []string) ([]string, error) {
	decls, err := explicitCDefs(src)
	if err != nil {
		return nil, err
	}
	missing, err := undeclaredCNames(decls, auto)
	if err != nil || len(missing) == 0 {
		return decls, err
	}
	scanned, err := ScanSystemC(missing)
	if err != nil {
		return nil, err
	}
	return append(decls, scannedDecls(scanned)...), nil
}

// JitPrelude declares only the signatures that cdef did not already provide.
func JitPrelude(src string, auto []string) (string, error) {
	decls, err := explicitCDefs(src)
	if err != nil {
		return "", err
	}
	missing, err := undeclaredCNames(decls, auto)
	if err != nil || len(missing) == 0 {
		return "", err
	}
	scanned, err := ScanSystemC(missing)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("do\nlocal ok,ffi=pcall(require,'ffi')\nassert(ok,'C calls need LuaJIT FFI or a native build')\nffi.cdef(%q)\nend\n", scanned), nil
}

// Run clx with dir as its working directory so --modules finds the archive.
func NativeArgs(clx, dir, src string, auto []string, cflags ...string) (prefix string, args []string, err error) {
	decls, err := CDeclarations(src, auto)
	if err != nil {
		return "", nil, err
	}
	code, _, err := bridgeCode(decls)
	if err != nil || code == "" {
		return "", nil, err
	}
	path, err := exec.LookPath(clx)
	if err != nil {
		return "", nil, err
	}
	path, err = filepath.Abs(path)
	if err != nil {
		return "", nil, err
	}
	path, err = filepath.EvalSymlinks(path)
	if err != nil {
		return "", nil, err
	}
	include := filepath.Join(filepath.Dir(path), "..", "include")
	cc := exec.Command("cc", append(append([]string{}, cflags...), "-I", include, "-x", "c", "-c", "-", "-o", "simp_cbridge.o")...)
	cc.Stdin = strings.NewReader(code)
	ar := exec.Command("ar", "rcs", "simp_cbridge.a", "simp_cbridge.o")
	for _, cmd := range []*exec.Cmd{cc, ar} {
		cmd.Dir = dir
		if out, e := cmd.CombinedOutput(); e != nil {
			return "", nil, fmt.Errorf("cdef: %s: %w: %s", cmd, e, out)
		}
	}
	return bridgeLua, []string{"--modules", "simp_cbridge"}, nil
}
