package packages

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/pelletier/go-toml/v2"
	"golang.org/x/mod/semver"
	"golang.org/x/sync/errgroup"
)

type Graph struct {
	Root     Manifest
	Dirs     map[string]string
	Packages map[string]Manifest
	Versions map[string]string
}

// simp.lock is canonical indented JSON (LF terminated). Format 1 records the
// SHA-256 of the normalized root manifest (TOML), the selected version per
// repository, and tree hashes indexed by repository then version. Even losing
// versions contribute requirements, so frozen builds must authenticate them too.
type resolutionLock struct {
	Format   int                          `json:"format"`
	Root     string                       `json:"root"`
	Selected map[string]string            `json:"selected"`
	Hashes   map[string]map[string]string `json:"hashes"`
}

// Workspace members override only reachable repositories. Explicit replacements
// take precedence. Never interpret local overrides from a dependency.
func localModules(dir string, root Manifest) (map[string]string, error) {
	local := map[string]string{}
	for _, member := range root.Workspace.Members {
		path := filepath.Join(dir, member)
		m, err := ReadManifest(path)
		if err != nil {
			return nil, err
		}
		if _, ok := local[m.Module]; ok || m.Module == root.Module {
			return nil, fmt.Errorf("duplicate workspace module %s", m.Module)
		}
		local[m.Module] = path
	}
	for repo, p := range root.Replace {
		local[repo] = filepath.Join(dir, p)
	}
	return local, nil
}

type resolvedModule struct {
	dir, hash string
	manifest  Manifest
}

func loadRequirement(ctx context.Context, d Dependency, local, expected, target string) (resolvedModule, error) {
	var r resolvedModule
	var err error
	if local != "" {
		r.dir = local
		r.hash, err = TreeHash(local)
	} else {
		r.dir, r.hash, err = FetchModule(ctx, d.Git, d.Version, expected)
	}
	if err != nil {
		return r, err
	}
	if r.hash == "" || expected != "" && expected != r.hash {
		return r, fmt.Errorf("tree hash mismatch")
	}
	if d.Kind == "lua" || d.Kind == "c" {
		r.manifest = Manifest{Module: d.Git}
		return r, nil
	}
	m, err := ReadManifest(r.dir)
	if err != nil {
		return r, err
	}
	if m.Module != d.Git {
		return r, fmt.Errorf("module identity mismatch: got %s", m.Module)
	}
	if len(m.Targets) > 0 && !slices.Contains(m.Targets, target) {
		return r, fmt.Errorf("unsupported target %s", target)
	}
	if local == "" && !strings.HasPrefix(d.Git, "file://") {
		for _, child := range m.Dependencies {
			if strings.HasPrefix(child.Git, "file://") {
				return r, fmt.Errorf("remote module cannot require local file repository")
			}
		}
	}
	r.manifest = m
	return r, nil
}

func Resolve(ctx context.Context, dir string, locked bool) (*Graph, error) {
	return ResolveWithTarget(ctx, dir, locked, "")
}

// ResolveWithTarget lets a build choose another Lua version without editing the
// manifest. The lock still authenticates the manifest as written.
func ResolveWithTarget(ctx context.Context, dir string, locked bool, target string) (*Graph, error) {
	dir, err := filepath.Abs(dir)
	if err != nil {
		return nil, err
	}
	root, err := ReadManifest(dir)
	if err != nil {
		return nil, err
	}
	if root.Target == "" {
		root.Target = "luajit"
	}
	g := &Graph{root, map[string]string{}, map[string]Manifest{}, map[string]string{}}
	normalized, err := toml.Marshal(root)
	if err != nil {
		return nil, err
	}
	lock := resolutionLock{1, fmt.Sprintf("%x", sha256.Sum256(normalized)), g.Versions, map[string]map[string]string{}}
	if target != "" {
		if err := ValidLuaTarget(target); err != nil {
			return nil, err
		}
		root.Target = target
		g.Root = root
	}
	path := filepath.Join(dir, "simp.lock")
	var previous resolutionLock
	var frozen []byte
	if locked {
		frozen, err = os.ReadFile(path)
		if err != nil {
			return nil, err
		}
		if err = json.Unmarshal(frozen, &previous); err != nil {
			return nil, fmt.Errorf("simp.lock: %w", err)
		}
		if previous.Format != lock.Format || previous.Root != lock.Root {
			return nil, fmt.Errorf("simp.lock incompatible with root manifest")
		}
	}
	local, err := localModules(dir, root)
	if err != nil {
		return nil, err
	}
	// Fetch each (repo, version) once. Merge complete frontiers serially in
	// alias order so neither discovery nor MVS depends on worker completion order.
	type requirement struct{ repo, version string }
	seen := map[requirement]bool{}
	kinds := map[string]string{root.Module: "simp"}
	var entries []Dependency
	var pending []Dependency
	enqueue := func(m Manifest) error {
		for _, alias := range slices.Sorted(maps.Keys(m.Dependencies)) {
			d := m.Dependencies[alias]
			kind := d.Kind
			if kind == "" {
				kind = "simp"
			}
			if prev, ok := kinds[d.Git]; ok && prev != kind {
				return fmt.Errorf("mixed dependency kinds for %s: %s and %s", d.Git, prev, kind)
			}
			kinds[d.Git] = kind
			if kind != "simp" {
				entries = append(entries, d)
			}
			key := requirement{d.Git, d.Version}
			if d.Git != root.Module && !seen[key] {
				seen[key] = true
				pending = append(pending, d)
			}
		}
		return nil
	}
	if err := enqueue(root); err != nil {
		return nil, err
	}
	for len(pending) > 0 {
		batch := pending
		pending = nil
		results := make([]resolvedModule, len(batch))
		group, work := errgroup.WithContext(ctx)
		group.SetLimit(8)
		for i, d := range batch {
			group.Go(func() error {
				if err := work.Err(); err != nil {
					return err
				}
				expected := previous.Hashes[d.Git][d.Version]
				if locked && expected == "" {
					return fmt.Errorf("simp.lock missing %s@%s", d.Git, d.Version)
				}
				r, err := loadRequirement(work, d, local[d.Git], expected, root.Target)
				if err != nil {
					return fmt.Errorf("%s@%s: %w", d.Git, d.Version, err)
				}
				results[i] = r
				return nil
			})
		}
		if err := group.Wait(); err != nil {
			return nil, err
		}
		for i, d := range batch {
			r := results[i]
			repo := d.Git
			if lock.Hashes[repo] == nil {
				lock.Hashes[repo] = map[string]string{}
			}
			lock.Hashes[repo][d.Version] = r.hash
			current := g.Versions[repo]
			cmp := semver.Compare(d.Version, current)
			if cmp > 0 || cmp == 0 && d.Version > current {
				g.Versions[repo], g.Dirs[repo], g.Packages[repo] = d.Version, r.dir, r.manifest
			}
			if err := enqueue(r.manifest); err != nil {
				return nil, err
			}
		}
	}
	// Multiple aliases may use different files from the same selected checkout.
	for _, d := range entries {
		info, err := os.Lstat(filepath.Join(g.Dirs[d.Git], filepath.FromSlash(d.Entry)))
		if err != nil {
			return nil, fmt.Errorf("%s entry: %w", d.Git, err)
		}
		if !info.Mode().IsRegular() {
			return nil, fmt.Errorf("%s entry %q is not a regular file", d.Git, d.Entry)
		}
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	data, err := json.MarshalIndent(lock, "", "  ")
	if err != nil {
		return nil, err
	}
	data = append(data, '\n')
	if locked {
		if !slices.Equal(data, frozen) {
			return nil, fmt.Errorf("simp.lock differs from resolved graph")
		}
	} else if err := writeResolutionLock(path, data); err != nil {
		return nil, err
	}
	return g, nil
}

func writeResolutionLock(path string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".simp.lock-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(data)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}
