package build

import (
	"context"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"simp/internal/cinter"
	"simp/internal/compiler"
	"simp/internal/lower"
	"simp/internal/packages"
	"simp/internal/pipeline"
)

// D is private to the generated chunk. A unit can only name its direct imports.
type linker struct {
	g         *packages.Graph
	work, clx string
	bundle    bool
	loaded    map[packages.Dependency]string
	visiting  map[string]bool
	modules   map[string]map[string]string
	foreign   map[string]bool
	code      strings.Builder
	sources   []string
	archives  []string
	cnames    []string
	opts      BuildOptions
}

func (l *linker) dependency(d packages.Dependency) (string, error) {
	repo := d.Git
	d.Version = l.g.Versions[repo]
	if d.Kind == "simp" {
		d.Kind = ""
	}
	if l.visiting[repo] {
		return "", fmt.Errorf("package import cycle at %s", repo)
	}
	if v := l.loaded[d]; v != "" {
		return v, nil
	}
	dir := l.g.Dirs[repo]
	if dir == "" {
		return "", fmt.Errorf("unresolved module %s", repo)
	}
	id := fmt.Sprintf("simpdep%d", len(l.loaded)+1)
	v := "D[" + quote(id) + "]"
	l.loaded[d] = v
	l.modules[v] = map[string]string{}
	var expr string
	var err error
	switch d.Kind {
	case "lua":
		expr, err = packages.BuildLuaDependency(dir, d, l.work, id, l.bundle)
	case "c":
		if l.bundle && l.clx == "" {
			return "", fmt.Errorf("%s needs a shared library: use split build or --native", repo)
		}
		if l.clx == "" && l.g.Root.Target != "luajit" {
			return "", fmt.Errorf("%s needs LuaJIT FFI or --native", repo)
		}
		var flags []string
		expr, flags, err = cinter.BuildCDependency(dir, cinter.CSpec{Entry: d.Entry, CDef: d.CDef}, l.work, id, l.clx, l.opts.cflags()...)
		if len(flags) > 0 {
			l.archives = append(l.archives, flags[1])
		}
	default:
		l.visiting[repo] = true
		err = l.unit(filepath.Join(dir, "src", "lib.simp"), l.g.Packages[repo], v, id)
		delete(l.visiting, repo)
	}
	if err != nil {
		return "", fmt.Errorf("%s: %w", repo, err)
	}
	if expr != "" {
		l.foreign[v] = true
		fmt.Fprintf(&l.code, "%s = foreign(%s)\n", v, expr)
	}
	return v, nil
}

func (l *linker) unit(path string, m packages.Manifest, v, id string) error {
	var origins sourceMap
	src, err := origins.load(path, m)
	if err != nil {
		return err
	}
	imports := map[string]string{}
	for _, alias := range slices.Sorted(maps.Keys(m.Dependencies)) {
		dep, err := l.dependency(m.Dependencies[alias])
		if err != nil {
			return err
		}
		imports[alias] = dep
	}
	for _, alias := range slices.Sorted(maps.Keys(m.External)) {
		host := m.External[alias]
		if !packages.DependencyAlias.MatchString(alias) || !packages.LuaModuleName.MatchString(host) || imports[alias] != "" {
			return fmt.Errorf("invalid external %s = %q", alias, host)
		}
		key := "D[" + quote("host:"+host) + "]"
		imports[alias] = key
		l.foreign[key] = true
		l.modules[key] = map[string]string{}
		x := "_G"
		for _, name := range strings.Split(host, ".") {
			x += "[" + quote(name) + "]"
		}
		fmt.Fprintf(&l.code, "%s = foreign(assert(%s, %s))\n", key, x, quote("missing host API "+host))
	}
	res, err := pipeline.Run(path, src, pipeline.Options{
		Mode:       l.opts.mode(),
		StubUnused: l.opts.stubUnused,
		Env: lower.Env{
			Module:  v,
			Modules: l.modules,
			Foreign: l.foreign,
			Imports: imports,
		},
	})
	if err != nil {
		return origins.remap(src, err)
	}
	body := res.Lua
	l.sources = append(l.sources, src)
	l.cnames = append(l.cnames, res.CNames...)
	if v != "" {
		fmt.Fprintf(&l.code, "%s = {__module=true}\n", v)
	}
	if !l.bundle && v != "" {
		file := id + ".lua"
		if err := writeArtifact(filepath.Join(l.work, file), "return function(R,D)\n"+body+"\nend\n"); err != nil {
			return err
		}
		fmt.Fprintf(&l.code, "assert(loadfile(base .. %s))()(R,D)\n", quote(file))
	} else {
		fmt.Fprintf(&l.code, "do\n%s\nend\n", body)
	}
	return nil
}

func quote(s string) string { return strconv.Quote(s) }

func writeArtifact(path, code string) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".simp-output-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.WriteString(code)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}

func BuildProject(ctx context.Context, root, out string, bundle, native, locked bool) error {
	return BuildProjectWith(ctx, root, out, bundle, native, locked, DefaultBuildOptions())
}

func BuildProjectWith(ctx context.Context, root, out string, bundle, native, locked bool, opts BuildOptions) error {
	g, err := packages.ResolveWithTarget(ctx, root, locked, opts.luaTarget)
	if err != nil {
		return err
	}
	out, err = filepath.Abs(out)
	if err != nil {
		return err
	}
	l := linker{g: g, opts: opts, work: out, bundle: bundle || native, loaded: map[packages.Dependency]string{}, visiting: map[string]bool{g.Root.Module: true}, modules: map[string]map[string]string{}, foreign: map[string]bool{}}
	if l.bundle {
		l.work = filepath.Dir(out)
	}
	if err = os.MkdirAll(l.work, 0755); err != nil {
		return err
	}
	if native {
		l.clx, err = CLXPath()
		if err != nil {
			return err
		}
		l.work, err = os.MkdirTemp("", "simp-native-*")
		if err != nil {
			return err
		}
		defer os.RemoveAll(l.work)
	} else if !bundle {
		out = filepath.Join(out, "main.lua")
		l.code.WriteString("local base=debug.getinfo(1,'S').source:match('^@(.*/)') or './'\n")
	}
	l.code.WriteString(`local D={}
local function foreign(t)
    assert(type(t)=='table','module must export a table')
    return setmetatable({__module=true},{__index=t})
end
`)
	if err = l.unit(root, g.Root, "", "main"); err != nil {
		return err
	}
	joined := strings.Join(l.sources, "\n")
	if !native {
		if len(l.cnames) > 0 && g.Root.Target != "luajit" {
			return fmt.Errorf("C calls need target luajit (FFI) or --native, not %s", g.Root.Target)
		}
		prelude, err := cinter.JitPrelude(joined, l.cnames)
		if err != nil {
			return err
		}
		return writeArtifact(out, compiler.WithRuntime(prelude, l.code.String()))
	}
	bridge, flags, err := cinter.NativeArgs(l.clx, l.work, joined, l.cnames, opts.cflags()...)
	if err != nil {
		return err
	}
	if len(flags) > 0 {
		l.archives = append(l.archives, flags[1])
	}
	if err = writeArtifact(filepath.Join(l.work, "main.lua"), compiler.WithRuntime(bridge, l.code.String())); err != nil {
		return err
	}
	args := []string{"main.lua", "-o", out}
	if len(l.archives) > 0 {
		args = append(args, "--modules", strings.Join(l.archives, ","))
	}
	args = append(args, opts.clxArgs()...)
	cmd := exec.CommandContext(ctx, l.clx, args...)
	return RunCLX(cmd, l.work)
}
