package build

import (
	"context"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"runtime"
	"strings"

	"simp/internal/packages"
	"simp/internal/pipeline"
)

func NativeTriple() string { return runtime.GOOS + "-" + runtime.GOARCH }

// BuildOptions selects one output directory: a Lua version for Lua output, the
// host platform for clx output, and a profile for both.
type BuildOptions struct {
	profile     string
	luaTarget   string
	deferErrors bool
	stubUnused  bool
}

// DeferErrors selects the backend mode that lowers erroneous clauses and
// statements to runtime panic stubs instead of rejecting the build.
func (o BuildOptions) DeferErrors(on bool) BuildOptions {
	o.deferErrors = on
	return o
}

// StubUnused selects stubbing of functions the checker reports unreachable.
func (o BuildOptions) StubUnused(on bool) BuildOptions {
	o.stubUnused = on
	return o
}

func (o BuildOptions) mode() pipeline.Mode {
	if o.deferErrors {
		return pipeline.ModeDeferErrors
	}
	return pipeline.ModeStrict
}

func DefaultBuildOptions() BuildOptions { return BuildOptions{profile: "debug"} }

func ParseBuildOptions(profile string, release bool, target string, native bool) (BuildOptions, error) {
	if release {
		if profile != "" && profile != "release" {
			return BuildOptions{}, fmt.Errorf("--release conflicts with --profile %s", profile)
		}
		profile = "release"
	}
	if profile == "" {
		profile = "debug"
	}
	if profile != "debug" && profile != "release" {
		return BuildOptions{}, fmt.Errorf("invalid profile %q: use debug or release", profile)
	}
	o := BuildOptions{profile: profile}
	if target == "" {
		return o, nil
	}
	if native {
		if target != NativeTriple() {
			return o, fmt.Errorf("native cross-compilation to %s is not supported: clx builds for %s", target, NativeTriple())
		}
		return o, nil
	}
	if err := packages.ValidLuaTarget(target); err != nil {
		return o, err
	}
	o.luaTarget = target
	return o, nil
}

func (o BuildOptions) cflags() []string {
	if o.profile == "release" {
		return []string{"-O2"}
	}
	return []string{"-O0", "-g"}
}

func (o BuildOptions) clxArgs() []string {
	if o.profile == "release" {
		return []string{"--fast"}
	}
	return []string{"--debug"}
}

func LuaTargetOf(m packages.Manifest, o BuildOptions) string {
	switch {
	case o.luaTarget != "":
		return o.luaTarget
	case m.Target != "":
		return m.Target
	}
	return "luajit"
}

func axisDir(root string, native bool, o BuildOptions, m packages.Manifest) (string, error) {
	if native {
		return filepath.Join(root, "target", NativeTriple(), o.profile), nil
	}
	target := LuaTargetOf(m, o)
	if err := packages.ValidLuaTarget(target); err != nil {
		return "", err
	}
	return filepath.Join(root, "target", target, o.profile), nil
}

func ProjectOutput(root string, bundle, native bool, o BuildOptions) (string, error) {
	m, err := packages.ReadManifest(root)
	if err != nil {
		return "", err
	}
	dir, err := axisDir(root, native, o, m)
	if err != nil {
		return "", err
	}
	if native {
		name := path.Base(m.Module)
		if !filepath.IsLocal(name) || name == "." || filepath.Base(name) != name {
			return "", fmt.Errorf("invalid project name %q", name)
		}
		return filepath.Join(dir, name), nil
	}
	if bundle {
		return filepath.Join(dir, "bundle", "main.lua"), nil
	}
	// BuildProject appends main.lua alongside the split dependencies.
	return filepath.Join(dir, "split"), nil
}

func BuildProjectOutput(ctx context.Context, root, out string, bundle, native, locked bool, o BuildOptions) error {
	if out == "-" {
		if native {
			return fmt.Errorf("-o - requires Lua output")
		}
		tmp, err := os.MkdirTemp("", "simp-bundle-*")
		if err != nil {
			return err
		}
		defer os.RemoveAll(tmp)
		file := filepath.Join(tmp, "main.lua")
		if err := BuildProjectWith(ctx, root, file, true, false, locked, o); err != nil {
			return err
		}
		lua, err := os.ReadFile(file)
		if err != nil {
			return err
		}
		_, err = os.Stdout.Write(lua)
		return err
	}
	if out == "" {
		var err error
		out, err = ProjectOutput(root, bundle, native, o)
		if err != nil {
			return err
		}
	}
	return BuildProjectWith(ctx, root, out, bundle, native, locked, o)
}

func BuildInput(ctx context.Context, input, out string, native bool, o BuildOptions) error {
	if out == "" {
		info, err := os.Stat(input)
		if err != nil {
			return err
		}
		if info.IsDir() {
			if _, err := os.Stat(filepath.Join(input, "simp.toml")); err == nil {
				return BuildProjectOutput(ctx, input, "", false, native, false, o)
			} else if !os.IsNotExist(err) {
				return err
			}
		}
	}
	return BuildFileWith(input, out, native, o)
}

// locateSource finds the source file and the nearest project root above it.
func locateSource(input string) (file, root string, m packages.Manifest, found bool, err error) {
	file, err = filepath.Abs(input)
	if err != nil {
		return "", "", m, false, err
	}
	info, err := os.Stat(file)
	if err != nil {
		return "", "", m, false, err
	}
	if info.IsDir() {
		file = filepath.Join(file, "src", "main.simp")
		if _, err := os.Stat(file); os.IsNotExist(err) {
			file = filepath.Join(filepath.Dir(file), "lib.simp")
		}
	}
	root = filepath.Dir(file)
	for dir := root; ; {
		manifest, err := packages.ReadManifest(dir)
		if err == nil {
			return file, dir, manifest, true, nil
		}
		if !os.IsNotExist(err) {
			return "", "", m, false, err
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return file, root, m, false, nil
}

// outputRoot mirrors rustc for standalone files: the current directory when it
// contains the source, otherwise the directory next to the source.
func outputRoot(file, manifestRoot string, found bool) (string, error) {
	if found {
		return manifestRoot, nil
	}
	cwd, err := os.Getwd()
	if err != nil {
		return "", err
	}
	if rel, err := filepath.Rel(cwd, file); err == nil && filepath.IsLocal(rel) {
		return cwd, nil
	}
	return filepath.Dir(file), nil
}

func SingleOutput(input string, native bool, o BuildOptions) (string, error) {
	file, manifestRoot, m, found, err := locateSource(input)
	if err != nil {
		return "", err
	}
	root, err := outputRoot(file, manifestRoot, found)
	if err != nil {
		return "", err
	}
	rel, err := filepath.Rel(root, file)
	if err != nil {
		return "", err
	}
	stem := strings.TrimSuffix(filepath.Base(rel), filepath.Ext(rel))
	if !native {
		stem += ".lua"
	}
	if !filepath.IsLocal(stem) || stem == "." {
		return "", fmt.Errorf("invalid output name for %q", input)
	}
	dir, err := axisDir(root, native, o, m)
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "single", filepath.Dir(rel), stem), nil
}
