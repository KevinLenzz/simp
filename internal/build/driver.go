package build

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"

	"simp/internal/cinter"
	"simp/internal/cli"
	"simp/internal/compiler"
	"simp/internal/packages"
	"simp/internal/pipeline"
)

// ErrUsage marks a command line that needs the usage text and exit status 2.
var ErrUsage = errors.New("usage")

func ProjectCLI(ctx context.Context, args []string) error {
	flags, err := cli.Parse("build", args, os.Stdout)
	if err != nil {
		return err
	}
	if len(flags.Args) > 1 {
		return fmt.Errorf("usage: simp build [options] [directory]")
	}
	root := "."
	if len(flags.Args) == 1 {
		root = flags.Args[0]
	}
	opts, err := compileOptions(flags)
	if err != nil {
		return err
	}
	return BuildProjectOutput(ctx, root, flags.Get("output"), flags.Bool("bundle"), flags.Bool("native"), flags.Bool("locked"), opts)
}

// SingleFileCLI implements `simp [flags] file.simp|project`.
func SingleFileCLI(args []string) error {
	flags, err := cli.Parse("", args, os.Stdout)
	if err != nil {
		return err
	}
	if len(flags.Args) != 1 {
		cli.Help(os.Stderr, "")
		return ErrUsage
	}
	opts, err := compileOptions(flags)
	if err != nil {
		return err
	}
	return BuildInput(context.Background(), flags.Args[0], flags.Get("output"), flags.Bool("native"), opts)
}

func compileOptions(flags cli.Options) (BuildOptions, error) {
	if flags.Bool("strict") && flags.Bool("defer-errors") {
		return BuildOptions{}, fmt.Errorf("--strict conflicts with --defer-errors")
	}
	opts, err := ParseBuildOptions(flags.Get("profile"), flags.Bool("release"), flags.Get("target"), flags.Bool("native"))
	return opts.DeferErrors(flags.Bool("defer-errors")).StubUnused(flags.Bool("stub-unused")), err
}

// clx uses the input stem (usually main) for C++ and object files in the
// system temp directory. Isolate those files as well as the working directory.
func RunCLX(cmd *exec.Cmd, work string) error {
	dir, err := filepath.Abs(work)
	if err != nil {
		return err
	}
	cmd.Dir = dir
	cmd.Env = append(cmd.Environ(), "TMPDIR="+dir, "TEMP="+dir, "TMP="+dir)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	return cmd.Run()
}

func CLXPath() (string, error) {
	name := os.Getenv("CLX")
	if name == "" {
		name = "clx"
	}
	path, err := exec.LookPath(name)
	if err != nil {
		return "", err
	}
	return filepath.Abs(path)
}
func BuildFile(path, out string, native bool) error {
	return BuildFileWith(path, out, native, DefaultBuildOptions())
}

func BuildFileWith(path, out string, native bool, opts BuildOptions) error {
	var origins sourceMap
	src, err := origins.load(path, packages.Manifest{})
	if err != nil {
		return err
	}
	if out == "" {
		out, err = SingleOutput(path, native, opts)
		if err != nil {
			return err
		}
		if err := os.MkdirAll(filepath.Dir(out), 0755); err != nil {
			return err
		}
	} else if native && out == "-" {
		return fmt.Errorf("-o - requires Lua output")
	}
	res, err := pipeline.Run(path, src, pipeline.Options{Mode: opts.mode(), StubUnused: opts.stubUnused})
	if err != nil {
		return origins.remap(src, err)
	}
	code, names := res.Lua, res.CNames
	if !native {
		if len(names) > 0 {
			_, _, m, _, err := locateSource(path)
			if err != nil {
				return err
			}
			if target := LuaTargetOf(m, opts); target != "luajit" {
				return fmt.Errorf("C calls need target luajit (FFI) or --native, not %s", target)
			}
		}
		prelude, err := cinter.JitPrelude(src, names)
		if err != nil {
			return fmt.Errorf("%s: %w", path, err)
		}
		lua := compiler.WithRuntime(prelude, code)
		if out == "-" {
			_, err = os.Stdout.WriteString(lua)
			return err
		}
		return os.WriteFile(out, []byte(lua), 0644)
	}
	dir, err := os.MkdirTemp("", "simp-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)

	clx, err := CLXPath()
	if err != nil {
		return err
	}
	out, err = filepath.Abs(out)
	if err != nil {
		return err
	}
	bridge, args, err := cinter.NativeArgs(clx, dir, src, names, opts.cflags()...)
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(dir, "main.lua"), []byte(compiler.WithRuntime(bridge, code)), 0600); err != nil {
		return err
	}
	cmd := exec.Command(clx, append(append([]string{"main.lua", "-o", out}, args...), opts.clxArgs()...)...)
	if err := RunCLX(cmd, dir); err != nil {
		return fmt.Errorf("%s: %w", clx, err)
	}
	return nil
}
