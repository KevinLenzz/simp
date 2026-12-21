package serve

import (
	"io/fs"
	"os"
	"path/filepath"
	"sort"

	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"

	"simp/internal/packages"
)

// initializeWorkspace loads the projects the client opened as workspace
// folders. Projects nested below a workspace root are discovered lazily when
// one of their files is opened.
func (s *Server) initializeWorkspace(raw []byte) {
	var p protocol.InitializeParams
	if err := protocol.Unmarshal(raw, &p); err != nil {
		return
	}
	var roots []uri.URI
	if folders, ok := p.WorkspaceFolders.Get(); ok {
		for _, folder := range folders {
			if folder.URI.IsFile() {
				roots = append(roots, folder.URI)
			}
		}
	}
	if len(roots) == 0 && p.RootURI != nil && p.RootURI.IsFile() {
		roots = append(roots, *p.RootURI)
	}
	if len(roots) == 0 {
		if rootPath, ok := p.RootPath.Get(); ok && rootPath != "" {
			roots = append(roots, uri.File(rootPath))
		}
	}
	for _, root := range roots {
		dir := root.FsPath()
		if project, ok := findProjectRoot(dir); ok {
			s.loadProject(project)
			continue
		}
		// A workspace folder may contain several projects, for example a
		// monorepo root with project directories below it.
		for _, project := range discoverProjects(dir) {
			s.loadProject(project)
		}
	}
}

// discoverProjects finds simp.toml directories below root, skipping build and
// dependency output. A project directory itself is not searched further.
func discoverProjects(root string) []string {
	var roots []string
	_ = filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if !d.IsDir() {
			return nil
		}
		switch d.Name() {
		case "target", "packages", "vendor", "node_modules", ".git":
			return filepath.SkipDir
		}
		if info, err := os.Stat(filepath.Join(path, "simp.toml")); err == nil && !info.IsDir() {
			roots = append(roots, path)
			return filepath.SkipDir
		}
		return nil
	})
	sort.Strings(roots)
	return roots
}

// loadProjectForFile discovers the project containing path and loads its
// sources, so opening main.simp alone still resolves sibling modules. It
// returns the newly loaded root, or "" when the project was already loaded.
func (s *Server) loadProjectForFile(path string) string {
	if dir, ok := findProjectRoot(path); ok && s.loadProject(dir) {
		return dir
	}
	return ""
}

// findProjectRoot walks up from path to the nearest directory with a simp.toml.
func findProjectRoot(path string) (string, bool) {
	dir := filepath.Clean(path)
	if info, err := os.Stat(dir); err == nil && !info.IsDir() {
		dir = filepath.Dir(dir)
	}
	for {
		info, err := os.Stat(filepath.Join(dir, "simp.toml"))
		if err == nil && !info.IsDir() {
			return dir, true
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return "", false
		}
		dir = parent
	}
}

// loadProject reads the sources of a project once and registers its modules.
// Files that are already open in the editor keep their editor text. It reports
// whether the project was loaded by this call.
func (s *Server) loadProject(root string) bool {
	root = filepath.Clean(root)
	if s.projects[root] {
		return false
	}
	s.projects[root] = true
	s.projectOrder = append(s.projectOrder, root)
	if m, err := packages.ReadManifest(root); err == nil {
		s.addOpaque(manifestAliases(m)...)
	}
	files := projectSourceFiles(root)
	sort.Strings(files)
	for _, path := range files {
		path = filepath.Clean(path)
		s.workspace[path] = true
		s.fileRoot[path] = root
		if _, open := s.docs[path]; !open {
			data, err := os.ReadFile(path)
			if err != nil {
				continue
			}
			s.session.SetFile(path, string(data))
		}
		name := moduleName(path)
		if name == "" || name == "main" || name == "lib" {
			continue
		}
		if _, exists := s.modules[name]; !exists {
			s.modules[name] = path
		}
	}
	return true
}

// projectSourceFiles mirrors the sources simp build and simp check load: every
// .simp below src/ (plus lib.simp), or the top-level .simp files without src/.
func projectSourceFiles(root string) []string {
	var out []string
	src := filepath.Join(root, "src")
	if info, err := os.Stat(src); err == nil && info.IsDir() {
		out = walkSimpFiles(src)
		lib := filepath.Join(root, "lib.simp")
		if info, err := os.Stat(lib); err == nil && !info.IsDir() {
			out = append(out, lib)
		}
		if len(out) > 0 {
			return out
		}
	}
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	for _, entry := range entries {
		if !entry.IsDir() && filepath.Ext(entry.Name()) == ".simp" {
			out = append(out, filepath.Join(root, entry.Name()))
		}
	}
	return out
}

func walkSimpFiles(root string) []string {
	var out []string
	_ = filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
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
	return out
}

func manifestAliases(m packages.Manifest) []string {
	names := make([]string, 0, len(m.Dependencies)+len(m.External))
	for alias := range m.Dependencies {
		names = append(names, alias)
	}
	for alias := range m.External {
		names = append(names, alias)
	}
	sort.Strings(names)
	return names
}

func (s *Server) addOpaque(names ...string) {
	added := false
	for _, name := range names {
		if name == "" || s.opaque[name] {
			continue
		}
		s.opaque[name] = true
		added = true
	}
	if added {
		s.session.AddOpaque(names...)
	}
}

// resolveModule maps a use root to a project module, preferring modules loaded
// from disk and falling back to open documents that are not saved yet.
func (s *Server) resolveModule(name string) (string, bool) {
	if path, ok := s.modules[name]; ok {
		return path, true
	}
	var matches []string
	for path := range s.docs {
		if moduleName(path) == name {
			matches = append(matches, path)
		}
	}
	if len(matches) == 0 {
		return "", false
	}
	sort.Strings(matches)
	return matches[0], true
}

// indexPaths returns every file the navigation index covers: open documents
// and project files loaded from disk.
func (s *Server) indexPaths() []string {
	seen := make(map[string]bool, len(s.docs)+len(s.workspace))
	for path := range s.docs {
		seen[path] = true
	}
	for path := range s.workspace {
		seen[path] = true
	}
	paths := make([]string, 0, len(seen))
	for path := range seen {
		paths = append(paths, path)
	}
	sort.Strings(paths)
	return paths
}
