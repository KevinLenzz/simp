package cinter

import (
	"fmt"
	"os/exec"
	"path/filepath"
	"strings"
)

func dependencyPrototypes(cdef string) (string, []string, error) {
	if strings.ContainsAny(cdef, "`\"\\") {
		return "", nil, fmt.Errorf("invalid C dependency prototypes")
	}
	body, ok := strings.CutSuffix(strings.TrimSpace(cdef), ";")
	if !ok {
		return "", nil, fmt.Errorf("invalid C dependency prototypes")
	}
	return bridgeCode(strings.Split(body, ";"))
}

// dependencyDecls prefers a hand-written cdef and otherwise reads the
// externally linked definitions from the C entry file.
// CSpec describes one C source dependency: the entry translation unit and an
// optional hand-written declaration list that overrides scanning.
type CSpec struct {
	Entry string
	CDef  string
}

func dependencyDecls(dir string, d CSpec) ([]string, error) {
	if d.CDef != "" {
		body, ok := strings.CutSuffix(strings.TrimSpace(d.CDef), ";")
		if !ok || strings.ContainsAny(d.CDef, "`\"\\") {
			return nil, fmt.Errorf("invalid C dependency prototypes")
		}
		return strings.Split(body, ";"), nil
	}
	entry, err := filepath.Abs(filepath.Join(dir, d.Entry))
	if err != nil {
		return nil, err
	}
	scanned, err := ScanCEntry(entry)
	if err != nil {
		return nil, err
	}
	return scannedDecls(scanned), nil
}

func BuildCDependency(dir string, d CSpec, outDir, libID, clx string, cflags ...string) (luaExpr string, clxArgs []string, err error) {
	if !filepath.IsLocal(d.Entry) || filepath.Ext(d.Entry) != ".c" {
		return "", nil, fmt.Errorf("invalid C entry %q", d.Entry)
	}
	entry, err := filepath.Abs(filepath.Join(dir, d.Entry))
	if err != nil {
		return "", nil, err
	}
	decls, err := dependencyDecls(dir, d)
	if err != nil {
		return "", nil, err
	}
	code, names, err := bridgeCode(decls)
	if err != nil {
		return "", nil, err
	}
	if len(names) == 0 {
		return "", nil, fmt.Errorf("C dependency %s exports no functions", libID)
	}
	flags := append([]string{}, cflags...)
	run := func(cmd *exec.Cmd) error {
		cmd.Dir = outDir
		if out, err := cmd.CombinedOutput(); err != nil {
			return fmt.Errorf("C dependency %s: %s: %w: %s", libID, cmd, err, out)
		}
		return nil
	}
	if clx == "" {
		if err := run(exec.Command("cc", append(append([]string{}, flags...), "-fPIC", "-shared", entry, "-o", libID+".so")...)); err != nil {
			return "", nil, err
		}
		var lua strings.Builder
		fmt.Fprintf(&lua, `(function()
    local ffi = require('ffi')
    ffi.cdef(%q)
    local source = debug.getinfo(1,'S').source
    local dir = source:match('^@(.*/)') or './'
    local lib = ffi.load(dir .. '%s.so')
    local exports = {}
    local function call(f,...)
        if R and R.cargs then return f(R.cargs(...)) end
        return f(...)
    end
    local function cvalue(v)
        if type(v) ~= 'cdata' then return v end
        local digits = tostring(v):match('^(-?%%d+)LL$') or tostring(v):match('^(-?%%d+)ULL$')
        if digits and R and R.num then return R.num(digits) end
        return v
    end
`, strings.Join(strings.Fields(strings.Join(decls, ";")), " ")+";", libID)
		// Keep the library reachable even if only one exported function survives.
		for _, name := range names {
			fmt.Fprintf(&lua, "    exports[%q] = function(...) return cvalue(call(lib[%q],...)) end\n", name, name)
		}
		lua.WriteString("    return exports\nend)()")
		return lua.String(), nil, nil
	}

	path, err := filepath.EvalSymlinks(clx)
	if err != nil {
		return "", nil, err
	}
	include := filepath.Join(filepath.Dir(path), "..", "include")
	code = strings.Replace(code, "int luaopen_simp_cbridge(", "int luaopen_"+libID+"(", 1)
	bridge, obj := libID+"_bridge.o", libID+".o"
	cc := exec.Command("cc", append(append([]string{}, flags...), "-I", include, "-x", "c", "-c", "-", "-o", bridge)...)
	cc.Stdin = strings.NewReader(code)
	for _, cmd := range []*exec.Cmd{
		cc,
		exec.Command("cc", append(append([]string{}, flags...), "-c", entry, "-o", obj)...),
		exec.Command("ar", "rcs", libID+".a", bridge, obj),
	} {
		if err := run(cmd); err != nil {
			return "", nil, err
		}
	}
	wrapped := fmt.Sprintf("(function(t) local u={} for k,f in pairs(t) do u[k]=function(...) if R and R.cargs then return f(R.cargs(...)) end return f(...) end end return u end)(require('%s'))", libID)
	return wrapped, []string{"--modules", libID}, nil
}
