package packages

import (
	"bytes"
	"fmt"
	"github.com/pelletier/go-toml/v2"
	"golang.org/x/mod/semver"
	"io/fs"
	"maps"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"simp/internal/cinter"
)

type Manifest struct {
	Module       string                `toml:"module"`
	Target       string                `toml:"target"`
	Targets      []string              `toml:"targets"`
	Dependencies map[string]Dependency `toml:"dependencies"`
	Replace      map[string]string     `toml:"replace"`
	Workspace    Workspace             `toml:"workspace"`
	External     map[string]string     `toml:"external"`
}
type Workspace struct {
	Members []string `toml:"members"`
}
type Dependency struct {
	Git     string `toml:"git"`
	Version string `toml:"version"`
	Kind    string `toml:"kind,omitempty"`
	Entry   string `toml:"entry,omitempty"`
	CDef    string `toml:"cdef,omitempty"`
}

func ValidLuaTarget(t string) error {
	switch t {
	case "luajit", "lua5.4", "lua5.5":
		return nil
	}
	return fmt.Errorf("invalid Lua target %q", t)
}

var githubModule = regexp.MustCompile(`^github\.com/[a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+$`)
var DependencyAlias = regexp.MustCompile(`^[A-Z][a-zA-Z0-9_]*$`)

func checkDependency(d Dependency) error {
	switch d.Kind {
	case "", "simp":
		if d.Entry != "" || d.CDef != "" {
			return fmt.Errorf("simp dependencies cannot specify entry or cdef")
		}
		return nil
	case "lua":
		if d.CDef != "" {
			return fmt.Errorf("lua dependencies cannot specify cdef")
		}
	case "c":
		// cdef is optional: build time reads the signatures from the entry file.
		if d.CDef != "" {
			declarations, ok := strings.CutSuffix(strings.TrimSpace(d.CDef), ";")
			if !ok {
				return fmt.Errorf("c dependency cdef must end with a semicolon")
			}
			for decl := range strings.SplitSeq(declarations, ";") {
				if _, err := cinter.ParseCSignature(decl); err != nil {
					return fmt.Errorf("invalid cdef prototype %q", decl)
				}
			}
		}
	default:
		return fmt.Errorf("unknown dependency kind %q", d.Kind)
	}
	if !fs.ValidPath(d.Entry) || strings.ContainsAny(d.Entry, "\\:\x00\r\n") || path.Ext(d.Entry) != "."+d.Kind {
		return fmt.Errorf("expected safe relative .%s entry, got %q", d.Kind, d.Entry)
	}
	for part := range strings.SplitSeq(d.Entry, "/") {
		if cacheIgnored(part) {
			return fmt.Errorf("entry %q excluded from module hash", d.Entry)
		}
	}
	return nil
}

func ManifestRepo(s string) (string, error) {
	if strings.HasPrefix(s, "file:///") {
		u, err := url.Parse(s)
		if err == nil && filepath.IsAbs(u.Path) && !strings.ContainsRune(u.Path, 0) {
			canonical := (&url.URL{Scheme: "file", Path: filepath.Clean(u.Path)}).String()
			if canonical == s {
				return s, nil
			}
		}
	} else {
		repo := strings.TrimSuffix(strings.TrimSuffix(s, "/"), ".git")
		if strings.HasPrefix(repo, "https://") {
			u, err := url.Parse(repo)
			if err != nil || u.Hostname() == "" || u.User != nil || strings.ContainsAny(repo, "?#%\\") || strings.Count(u.Path, "/") < 2 || path.Clean(u.Path) != u.Path {
				return "", fmt.Errorf("invalid module repository %q", s)
			}
			if !strings.EqualFold(u.Host, "github.com") {
				return repo, nil
			}
			repo = "github.com" + u.Path
		}
		if githubModule.MatchString(repo) && filepath.Clean(repo) == repo {
			return strings.ToLower(repo), nil
		}
	}
	return "", fmt.Errorf("invalid module repository %q", s)
}

func ReadManifest(dir string) (Manifest, error) {
	path := filepath.Join(dir, "simp.toml")
	data, err := os.ReadFile(path)
	if err != nil {
		return Manifest{}, err
	}
	var m Manifest
	if err = toml.NewDecoder(bytes.NewReader(data)).DisallowUnknownFields().Decode(&m); err == nil {
		err = m.validate()
	}
	if err != nil {
		return Manifest{}, fmt.Errorf("%s: %w", path, err)
	}
	return m, nil
}

func (m *Manifest) validate() error {
	repo, err := ManifestRepo(m.Module)
	if err != nil {
		return err
	}
	m.Module = repo
	targets := m.Targets
	if m.Target != "" {
		targets = append(slices.Clone(targets), m.Target)
	}
	for _, t := range targets {
		if err := ValidLuaTarget(t); err != nil {
			return err
		}
	}
	for _, alias := range slices.Sorted(maps.Keys(m.Dependencies)) {
		if !DependencyAlias.MatchString(alias) {
			return fmt.Errorf("expected uppercase dependency alias, got %q", alias)
		}
		d := m.Dependencies[alias]
		d.Git, err = ManifestRepo(d.Git)
		if err != nil {
			return fmt.Errorf("%s: %w", alias, err)
		}
		if d.Version == "" || semver.Canonical(d.Version) != d.Version {
			return fmt.Errorf("%s: invalid version %q", alias, d.Version)
		}
		if err := checkDependency(d); err != nil {
			return fmt.Errorf("%s: %w", alias, err)
		}
		m.Dependencies[alias] = d
	}
	replacements := make(map[string]string)
	for _, key := range slices.Sorted(maps.Keys(m.Replace)) {
		repo, err := ManifestRepo(key)
		if err != nil {
			return err
		}
		if _, ok := replacements[repo]; ok {
			return fmt.Errorf("duplicate replacement for %s", repo)
		}
		replacements[repo] = m.Replace[key]
	}
	m.Replace = replacements
	for _, p := range slices.Concat(m.Workspace.Members, slices.Collect(maps.Values(replacements))) {
		if p == "" || filepath.IsAbs(p) {
			return fmt.Errorf("expected relative directory, got %q", p)
		}
	}
	return nil
}
