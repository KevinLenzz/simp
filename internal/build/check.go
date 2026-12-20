package build

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"go.lsp.dev/protocol"

	"simp/internal/analyze"
	"simp/internal/cli"
	"simp/internal/diag"
	"simp/internal/packages"
)

// ErrDiagnostics reports that a command produced error diagnostics, without
// printing anything itself: the command already rendered them.
var ErrDiagnostics = errors.New("diagnostics")

// CheckCLI implements `simp check [--json] [file|project]`.
func CheckCLI(args []string, stdout, stderr io.Writer) error {
	flags, err := cli.Parse("check", args, stdout)
	if err != nil {
		return err
	}
	if len(flags.Args) > 1 {
		return fmt.Errorf("usage: simp check [--json] [file|project]")
	}
	input := "."
	if len(flags.Args) == 1 {
		input = flags.Args[0]
	}
	report, err := checkInput(input)
	if err != nil {
		return err
	}
	if flags.Bool("json") {
		payload, err := protocol.Marshal(report)
		if err != nil {
			return err
		}
		if _, err := stdout.Write(append(payload, '\n')); err != nil {
			return err
		}
	} else {
		r := diag.NewRenderer(stdout)
		for _, f := range report {
			if len(f.Diagnostics) == 0 {
				continue
			}
			r.RenderFile(&diag.File{
				Source:      diag.NewSource(f.File, f.text),
				Diagnostics: f.Diagnostics,
			})
			fmt.Fprintln(stdout)
		}
	}
	for _, f := range report {
		if f.Diagnostics.HasErrors() {
			return ErrDiagnostics
		}
	}
	return nil
}

// checkReport is one file of a check result. The text is kept out of the JSON
// encoding; encoding/json ignores unexported fields.
type checkReport struct {
	File        string    `json:"file"`
	Diagnostics diag.List `json:"diagnostics"`
	text        string
}

// checkInput checks a single file or every source of a directory.
func checkInput(input string) ([]checkReport, error) {
	info, err := os.Stat(input)
	if err != nil {
		return nil, err
	}
	var (
		opened   []string
		reported []string
		opaque   []string
		root     string
		manifest packages.Manifest
	)
	if info.IsDir() {
		root = input
		manifest, err = packages.ReadManifest(root)
		if err != nil && !os.IsNotExist(err) {
			return nil, err
		}
		reported, err = projectSources(root)
		if err != nil {
			return nil, err
		}
		opened = reported
	} else {
		file, manifestRoot, m, found, err := locateSource(input)
		if err != nil {
			return nil, err
		}
		if found {
			root, manifest = manifestRoot, m
			reported = []string{file}
			opened = append(opened, file)
			sources, err := projectSources(root)
			if err != nil {
				return nil, err
			}
			opened = append(opened, sources...)
		} else {
			root = filepath.Dir(file)
			reported = []string{file}
			siblings, err := sourceFiles(root, false)
			if err != nil {
				return nil, err
			}
			opened = append([]string{file}, siblings...)
		}
	}
	if len(reported) == 0 {
		return nil, fmt.Errorf("no .simp sources found in %s", input)
	}
	opened = uniquePaths(opened)
	for alias := range manifest.Dependencies {
		opaque = append(opaque, alias)
	}
	for alias := range manifest.External {
		opaque = append(opaque, alias)
	}
	modules := moduleIndex(opened)
	session := analyze.New(
		analyze.WithOpaque(opaque...),
		analyze.WithResolver(func(name string) (string, bool) {
			path, ok := modules[name]
			return path, ok
		}),
	)
	texts := make(map[string]string, len(opened))
	for _, path := range opened {
		data, err := os.ReadFile(path)
		if err != nil {
			return nil, err
		}
		texts[path] = string(data)
		session.SetFile(path, string(data))
	}
	sort.Strings(reported)
	report := make([]checkReport, 0, len(reported))
	for _, path := range reported {
		diags := session.Diagnostics(path)
		report = append(report, checkReport{File: path, Diagnostics: diags, text: texts[path]})
	}
	return report, nil
}

// projectSources returns the Simp sources of a project: everything below src,
// or the top-level sources when there is no src directory.
func projectSources(root string) ([]string, error) {
	src := filepath.Join(root, "src")
	if info, err := os.Stat(src); err == nil && info.IsDir() {
		files, err := sourceFiles(src, true)
		if err != nil {
			return nil, err
		}
		lib := filepath.Join(root, "lib.simp")
		if _, err := os.Stat(lib); err == nil {
			files = append(files, lib)
		}
		if len(files) > 0 {
			return files, nil
		}
	}
	return sourceFiles(root, false)
}

// sourceFiles lists .simp files in dir. Recursive walks skip build output and
// dependency directories.
func sourceFiles(dir string, recursive bool) ([]string, error) {
	var out []string
	if !recursive {
		entries, err := os.ReadDir(dir)
		if err != nil {
			return nil, err
		}
		for _, e := range entries {
			if e.IsDir() || filepath.Ext(e.Name()) != ".simp" {
				continue
			}
			out = append(out, filepath.Join(dir, e.Name()))
		}
		return out, nil
	}
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			switch d.Name() {
			case "target", "packages", "vendor", "node_modules", ".git":
				return filepath.SkipDir
			}
			return nil
		}
		if filepath.Ext(path) == ".simp" {
			out = append(out, path)
		}
		return nil
	})
	return out, err
}

func uniquePaths(paths []string) []string {
	seen := map[string]bool{}
	out := paths[:0]
	for _, p := range paths {
		if p == "" || seen[p] {
			continue
		}
		seen[p] = true
		out = append(out, p)
	}
	return out
}

// moduleIndex maps the module name of each source file to its path. A file
// Foo.simp or Foo/mod.simp declares the module Foo.
func moduleIndex(paths []string) map[string]string {
	out := map[string]string{}
	for _, p := range paths {
		base := filepath.Base(p)
		name := strings.TrimSuffix(base, filepath.Ext(base))
		if base == "mod.simp" {
			name = filepath.Base(filepath.Dir(p))
		}
		if name == "" || name == "main" || name == "lib" {
			continue
		}
		if _, ok := out[name]; !ok {
			out[name] = p
		}
	}
	return out
}
