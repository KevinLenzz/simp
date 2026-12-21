package serve

import (
	"context"
	"crypto/sha256"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strings"

	"go.lsp.dev/protocol"
	"go.lsp.dev/uri"

	"simp/internal/analyze"
	"simp/internal/diag"
)

// diagnosticStoreFormat versions .simp/cache/diagnostics.json. Format 4 maps each
// project-relative source file to the diagnostics of its last analysis.
const diagnosticStoreFormat = 4

// A trailing dot is the completion trigger. Keep the parser strict for builds
// and saved files, but don't underline the trigger in an open editor.
func editorDiagnostics(s *analyze.Session, path string) diag.List {
	ds := s.Diagnostics(path)
	if len(ds) == 0 {
		return ds
	}
	src := diag.NewSource(path, s.Text(path))
	out := make(diag.List, 0, len(ds))
	for _, d := range ds {
		if diag.MessageOf(d) == `expected field name, got "\n"` {
			p := d.Range.Start
			_, start, ok := src.Line(p.Line)
			if ok {
				chain, partial, dot := completionContext(src.Text, start+src.ByteColumn(p.Line, p.Character))
				if dot && partial == "" && len(chain) > 0 && (chain[0] == "Lua" || chain[0] == "C") {
					continue
				}
			}
		}
		out = append(out, d)
	}
	return out
}

type diagnosticStore struct {
	Format int                          `json:"format"`
	Files  map[string]storedDiagnostics `json:"files"`
}

type storedDiagnostics struct {
	Diagnostics []protocol.Diagnostic `json:"diagnostics"`
}

func diagnosticStorePath(root string) string {
	return filepath.Join(root, ".simp", "cache", "diagnostics.json")
}

// loadDiagnosticStore reads the project's diagnostic cache. A missing or
// unreadable store is treated as empty; the files are diagnosed again in the
// background and the store is rewritten.
func loadDiagnosticStore(root string) *diagnosticStore {
	store := &diagnosticStore{Format: diagnosticStoreFormat, Files: map[string]storedDiagnostics{}}
	data, err := os.ReadFile(diagnosticStorePath(root))
	if err != nil {
		return store
	}
	var loaded diagnosticStore
	if err := protocol.Unmarshal(data, &loaded); err != nil || loaded.Format != diagnosticStoreFormat {
		return store
	}
	for rel, entry := range loaded.Files {
		if entry.Diagnostics == nil {
			entry.Diagnostics = []protocol.Diagnostic{}
		}
		store.Files[rel] = entry
	}
	return store
}

func saveDiagnosticStore(root string, store *diagnosticStore) error {
	path := diagnosticStorePath(root)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	data, err := protocol.Marshal(store)
	if err != nil {
		return err
	}
	data = append(data, '\n')
	f, err := os.CreateTemp(filepath.Dir(path), ".diagnostics-*.json")
	if err != nil {
		return err
	}
	tmp := f.Name()
	defer os.Remove(tmp)
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// projectStore returns the in-memory cache of one project, loading it from disk
// on first use. All access happens on the server event loop.
func (s *Server) projectStore(root string) *diagnosticStore {
	root = filepath.Clean(root)
	if store, ok := s.stores[root]; ok {
		return store
	}
	store := loadDiagnosticStore(root)
	s.stores[root] = store
	return store
}

// recordDiagnostics updates one project file and persists the store before the
// caller publishes the diagnostics, so the disk cache is never behind the UI.
func (s *Server) recordDiagnostics(root, path string, diags []protocol.Diagnostic) {
	if root == "" {
		return
	}
	rel, err := filepath.Rel(root, path)
	if err != nil || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return
	}
	key := filepath.ToSlash(rel)
	if diags == nil {
		diags = []protocol.Diagnostic{}
	}
	store := s.projectStore(root)
	if old, ok := store.Files[key]; ok && reflect.DeepEqual(old.Diagnostics, diags) {
		return
	}
	copied := make([]protocol.Diagnostic, len(diags))
	copy(copied, diags)
	store.Files[key] = storedDiagnostics{Diagnostics: copied}
	_ = saveDiagnosticStore(root, store)
}

// ---- background diagnosis ----

type diagTarget struct {
	path string
}

type diagJob struct {
	root    string
	files   map[string]string
	modules map[string]string
	opaque  []string
	targets []diagTarget
}

type fileDiagnostics struct {
	path        string
	hash        [sha256.Size]byte
	diagnostics []protocol.Diagnostic
}

type diagResult struct {
	root  string
	files []fileDiagnostics
}

// startProjectScan is called once per project after the client is ready. Files
// with a stored entry publish that entry immediately; files without one are
// diagnosed in the background so initialize never waits for the whole project.
func (s *Server) startProjectScan(root string) error {
	root = filepath.Clean(root)
	if s.scanned[root] {
		return nil
	}
	s.scanned[root] = true
	store := s.projectStore(root)
	files := projectSourceFiles(root)
	sort.Strings(files)
	keep := make(map[string]bool, len(files))
	var targets []diagTarget
	for _, path := range files {
		path = filepath.Clean(path)
		rel, err := filepath.Rel(root, path)
		if err != nil {
			continue
		}
		rel = filepath.ToSlash(rel)
		keep[rel] = true
		if _, open := s.docs[path]; open {
			// didOpen computes and stores the current diagnostics of open files.
			continue
		}
		if entry, ok := store.Files[rel]; ok {
			if err := s.notifyDiagnostics(uri.File(path), entry.Diagnostics); err != nil {
				return err
			}
			continue
		}
		targets = append(targets, diagTarget{path: path})
	}
	pruned := false
	for rel := range store.Files {
		if !keep[rel] {
			delete(store.Files, rel)
			pruned = true
		}
	}
	if pruned {
		_ = saveDiagnosticStore(root, store)
	}
	if len(targets) == 0 {
		return nil
	}
	s.scheduleBackground(root, files, targets)
	return nil
}

func (s *Server) scheduleBackground(root string, files []string, targets []diagTarget) {
	snapshot := make(map[string]string, len(files))
	modules := map[string]string{}
	for _, path := range files {
		path = filepath.Clean(path)
		snapshot[path] = s.session.Text(path)
		name := moduleName(path)
		if name == "" || name == "main" || name == "lib" {
			continue
		}
		if _, exists := modules[name]; !exists {
			modules[name] = path
		}
	}
	opaque := make([]string, 0, len(s.opaque))
	for name := range s.opaque {
		opaque = append(opaque, name)
	}
	sort.Strings(opaque)
	job := diagJob{root: root, files: snapshot, modules: modules, opaque: opaque, targets: targets}
	ctx := s.bgCtx
	if ctx == nil {
		ctx = context.Background()
	}
	go func() {
		res := computeDiagnosticsJob(job)
		select {
		case s.bgResults <- res:
		case <-ctx.Done():
		}
	}()
}

// computeDiagnosticsJob runs on the background worker with its own immutable
// snapshot and query session, so it never races with the server event loop.
func computeDiagnosticsJob(job diagJob) diagResult {
	session := analyze.New(
		analyze.WithOpaque(job.opaque...),
		analyze.WithResolver(func(name string) (string, bool) {
			path, ok := job.modules[name]
			return path, ok
		}),
	)
	paths := make([]string, 0, len(job.files))
	for path := range job.files {
		paths = append(paths, path)
	}
	sort.Strings(paths)
	for _, path := range paths {
		session.SetFile(path, job.files[path])
	}
	res := diagResult{root: job.root, files: make([]fileDiagnostics, 0, len(job.targets))}
	for _, target := range job.targets {
		diags := session.Diagnostics(target.path)
		out := make([]protocol.Diagnostic, len(diags))
		copy(out, diags)
		res.files = append(res.files, fileDiagnostics{
			path:        target.path,
			hash:        sha256.Sum256([]byte(job.files[target.path])),
			diagnostics: out,
		})
	}
	return res
}

// applyDiagnostics stores and publishes background results. A file that was
// opened while the job ran is skipped: its fresh didOpen result is newer.
func (s *Server) applyDiagnostics(res diagResult) error {
	store := s.projectStore(res.root)
	type publication struct {
		u     uri.URI
		diags []protocol.Diagnostic
	}
	var publishes []publication
	changed := false
	for _, file := range res.files {
		if _, open := s.docs[file.path]; open {
			continue
		}
		// A newer edit or didClose changed the session text while the job ran.
		if sha256.Sum256([]byte(s.session.Text(file.path))) != file.hash {
			continue
		}
		rel, err := filepath.Rel(res.root, file.path)
		if err != nil || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			continue
		}
		key := filepath.ToSlash(rel)
		diags := file.diagnostics
		if diags == nil {
			diags = []protocol.Diagnostic{}
		}
		if old, ok := store.Files[key]; ok && reflect.DeepEqual(old.Diagnostics, diags) {
			continue
		}
		copied := make([]protocol.Diagnostic, len(diags))
		copy(copied, diags)
		store.Files[key] = storedDiagnostics{Diagnostics: copied}
		changed = true
		publishes = append(publishes, publication{u: uri.File(file.path), diags: copied})
	}
	if changed {
		_ = saveDiagnosticStore(res.root, store)
	}
	for _, p := range publishes {
		if err := s.notifyDiagnostics(p.u, p.diags); err != nil {
			return err
		}
	}
	return nil
}

func (s *Server) notifyDiagnostics(u uri.URI, diags []protocol.Diagnostic) error {
	if diags == nil {
		diags = []protocol.Diagnostic{}
	}
	return s.notify(protocol.MethodTextDocumentPublishDiagnostics, &protocol.PublishDiagnosticsParams{
		URI:         u,
		Diagnostics: diags,
	})
}
