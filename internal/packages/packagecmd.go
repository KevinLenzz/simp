package packages

import (
	"context"
	"crypto/sha256"
	"fmt"
	"github.com/pelletier/go-toml/v2"
	"golang.org/x/mod/semver"
	"io/fs"
	"os"
	"path/filepath"
	"strings"

	"simp/internal/cli"
	"simp/internal/syntax"
)

func Command(ctx context.Context, dir string, args []string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if len(args) == 0 {
		return fmt.Errorf("expected init, add, sync, tidy or vendor")
	}
	flags, err := cli.Parse(args[0], args[1:], os.Stdout)
	if err != nil {
		return err
	}
	args = append([]string{args[0]}, flags.Args...)
	path := filepath.Join(dir, "simp.toml")
	switch args[0] {
	case "init":
		if len(args) != 2 {
			return fmt.Errorf("usage: simp init MODULE")
		}
		module, err := ManifestRepo(args[1])
		if err != nil {
			return err
		}
		return writePackageManifest(path, map[string]any{"module": module}, true)
	case "sync":
		if len(args) != 1 {
			return fmt.Errorf("usage: simp sync [--locked]")
		}
		_, err = Resolve(ctx, dir, flags.Bool("locked"))
		return err
	case "vendor":
		if len(args) != 1 {
			return fmt.Errorf("usage: simp vendor")
		}
		graph, err := Resolve(ctx, dir, true)
		if err != nil {
			return err
		}
		return vendorPackages(ctx, dir, graph)
	case "add", "tidy":
		return editPackageDependencies(dir, path, args, flags)
	default:
		return fmt.Errorf("unknown package command %q", args[0])
	}
}

func editPackageDependencies(dir, path string, args []string, flags cli.Options) error {
	var alias string
	var dep Dependency
	if args[0] == "add" {
		dep.Kind, dep.Entry, dep.CDef = flags.Get("kind"), flags.Get("entry"), flags.Get("cdef")
		if len(flags.Args) != 1 && len(flags.Args) != 2 {
			return fmt.Errorf("usage: simp add [--kind KIND] [--entry FILE] [--cdef DECL] [Alias] REPO@v1.2.3")
		}
		repo, version, _ := strings.Cut(flags.Args[len(flags.Args)-1], "@")
		if version == "" || semver.Canonical(version) != version {
			return fmt.Errorf("expected REPO@v1.2.3")
		}
		repo, err := ManifestRepo(repo)
		if err != nil {
			return err
		}
		dep.Git, dep.Version = repo, version
		if err := checkDependency(dep); err != nil {
			return err
		}
		if len(flags.Args) == 2 {
			alias = flags.Args[0]
		} else {
			name := strings.TrimSuffix(filepath.Base(repo), ".git")
			for _, part := range strings.FieldsFunc(name, func(r rune) bool { return r == '-' || r == '.' || r == '_' }) {
				alias += strings.ToUpper(part[:1]) + part[1:]
			}
		}
		if !DependencyAlias.MatchString(alias) {
			return fmt.Errorf("invalid dependency alias %q; supply an uppercase identifier", alias)
		}
	} else if len(args) != 1 {
		return fmt.Errorf("usage: simp tidy")
	}
	m, err := ReadManifest(dir)
	if err != nil {
		return err
	}
	// Preserve other TOML fields, including ones not represented in Manifest.
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var doc map[string]any
	if err := toml.Unmarshal(data, &doc); err != nil {
		return err
	}
	deps, _ := doc["dependencies"].(map[string]any)
	if args[0] == "add" {
		if old, ok := m.Dependencies[alias]; ok && old.Git != dep.Git {
			return fmt.Errorf("alias %s already refers to %s", alias, old.Git)
		}
		if deps == nil {
			deps = map[string]any{}
			doc["dependencies"] = deps
		}
		deps[alias] = dep
	} else {
		used, err := packageUses(dir)
		if err != nil {
			return err
		}
		before := len(deps)
		for name := range deps {
			if !used[name] {
				delete(deps, name)
			}
		}
		if len(deps) == before {
			return nil
		}
		if len(deps) == 0 {
			delete(doc, "dependencies")
		}
	}
	return writePackageManifest(path, doc, false)
}

func packageUses(dir string) (map[string]bool, error) {
	used := map[string]bool{}
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			if path != dir {
				if d.Name() == "vendor" || d.Name() == "dist" || d.Name() == "target" || strings.HasPrefix(d.Name(), ".") {
					return filepath.SkipDir
				}
				if _, err := os.Stat(filepath.Join(path, "simp.toml")); err == nil {
					return filepath.SkipDir
				} else if !os.IsNotExist(err) {
					return err
				}
			}
			return nil
		}
		if filepath.Ext(path) != ".simp" {
			return nil
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		mask, err := syntax.MaskedSource(string(data))
		if err != nil {
			return fmt.Errorf("%s: %w", path, err)
		}
		for _, line := range syntax.ModuleLine.FindAllStringSubmatch(mask, -1) {
			if line[1] == "use" {
				used[line[2]] = true
			}
		}
		return nil
	})
	return used, err
}

func writePackageManifest(path string, doc map[string]any, create bool) error {
	data, err := toml.Marshal(doc)
	if err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".simp-toml-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if create {
		return os.Link(f.Name(), path)
	}
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() {
		return fmt.Errorf("refusing to replace non-regular %s", path)
	}
	if err := os.Chmod(f.Name(), info.Mode().Perm()); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}

type vendorSnapshot struct {
	Dir     string            `toml:"dir"`
	Version string            `toml:"version"`
	Files   map[string]string `toml:"sha256"`
}

func vendorPackages(ctx context.Context, dir string, g *Graph) error {
	dest := filepath.Join(dir, "vendor")
	if _, err := os.Lstat(dest); err == nil {
		return fmt.Errorf("refusing to overwrite existing %s", dest)
	} else if !os.IsNotExist(err) {
		return err
	}
	stage, err := os.MkdirTemp(dir, ".simp-vendor-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	index := map[string]vendorSnapshot{}
	for repo, src := range g.Dirs {
		// Repository keys can be absolute file URLs, never filesystem paths.
		name := fmt.Sprintf("%x", sha256.Sum256([]byte(repo)))
		snap := vendorSnapshot{name, g.Versions[repo], map[string]string{}}
		if err := copyPackageSnapshot(ctx, src, filepath.Join(stage, name), snap.Files); err != nil {
			return fmt.Errorf("vendor %s: %w", repo, err)
		}
		index[repo] = snap
	}
	data, err := toml.Marshal(map[string]any{"packages": index})
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(stage, "index.toml"), data, 0644); err != nil {
		return err
	}
	return os.Rename(stage, dest)
}

func copyPackageSnapshot(ctx context.Context, src, dest string, hashes map[string]string) error {
	root, err := os.OpenRoot(src)
	if err != nil {
		return err
	}
	defer root.Close()
	return fs.WalkDir(root.FS(), ".", func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		if cacheIgnored(d.Name()) || strings.HasPrefix(d.Name(), ".simp-vendor-") {
			if d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		out := filepath.Join(dest, path)
		if d.IsDir() {
			return os.Mkdir(out, 0755)
		}
		if !d.Type().IsRegular() {
			return fmt.Errorf("unsupported snapshot entry %s", path)
		}
		data, err := root.ReadFile(path)
		if err != nil {
			return err
		}
		sum := sha256.Sum256(data)
		if err := os.WriteFile(out, data, 0644); err != nil {
			return err
		}
		copied, err := os.ReadFile(out)
		if err != nil {
			return err
		}
		if sha256.Sum256(copied) != sum {
			return fmt.Errorf("snapshot verification failed: %s", path)
		}
		hashes[path] = fmt.Sprintf("%x", sum)
		return nil
	})
}
