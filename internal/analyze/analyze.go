// Package analyze is the query layer of the compiler: a resident session that
// parses, checks and lowers files on demand and memoizes every result.
//
// The session is built on internal/db, a demand-driven red-green query engine.
// Each file is an input, and parsing, its interface, its diagnostics and its
// lowered Lua are queries. Editing a file re-runs only what depends on the
// change; a query whose result stays equal keeps its old revision, so a body
// edit that leaves a module's exports untouched does not re-check the files
// that import it (early cutoff).
package analyze

import (
	"sort"
	"strings"
	"sync"

	"simp/internal/ast"
	"simp/internal/check"
	"simp/internal/db"
	"simp/internal/diag"
	"simp/internal/lower"
	"simp/internal/parse"
	"simp/internal/syntax"
)

// fileInput is the value of one file input. Exists tells a closed file apart
// from an empty one.
type fileInput struct {
	Exists bool
	Text   string
}

// Parsed is the result of the parse query of one file.
type Parsed struct {
	// Source is the text the tree was built from. When the file used macros it
	// is the expanded text; otherwise it is the source that was opened.
	Source *diag.Source
	// File is the syntax tree, never nil.
	File *ast.File
	// Diags holds the parse diagnostics.
	Diags diag.List
}

// Lowered is the result of the lower query of one file.
type Lowered struct {
	Lua    string
	CNames []string
}

// Option configures a Session.
type Option func(*Session)

// WithResolver maps a module name used in a use declaration to the path of a
// file in the session.
func WithResolver(resolve func(name string) (path string, ok bool)) Option {
	return func(s *Session) {
		if resolve != nil {
			s.resolve = resolve
		}
	}
}

// WithOpaque marks module names whose members are not known, such as Lua and C
// dependencies. Explicit imports from them are accepted.
func WithOpaque(names ...string) Option {
	return func(s *Session) {
		for _, name := range names {
			s.opaque[name] = true
		}
	}
}

// WithBuiltins replaces the runtime builtin set.
func WithBuiltins(builtins map[string]bool) Option {
	return func(s *Session) {
		if builtins != nil {
			s.builtins = builtins
		}
	}
}

// Session is a resident compiler database: open files, parse and check them on
// demand, and keep every result memoized across edits.
type Session struct {
	db       *db.DB
	builtins map[string]bool
	resolve  func(name string) (path string, ok bool)

	opaqueMu sync.Mutex
	opaque   map[string]bool
}

// opaqueKey is the input that records the sorted set of opaque module names.
// Making it an input lets failed-dependency and manifest information invalidate
// only the diagnostics that read it.
const opaqueKey = "opaque-modules"

// New returns an empty session.
func New(opts ...Option) *Session {
	s := &Session{
		db:       db.New(),
		builtins: check.Globals(),
		opaque:   make(map[string]bool),
		resolve:  func(string) (string, bool) { return "", false },
	}
	for _, opt := range opts {
		if opt != nil {
			opt(s)
		}
	}
	s.syncOpaque()
	return s
}

// SetOpaque replaces the set of module names whose members are unknown.
func (s *Session) SetOpaque(names ...string) {
	s.opaqueMu.Lock()
	s.opaque = make(map[string]bool, len(names))
	for _, name := range names {
		s.opaque[name] = true
	}
	s.opaqueMu.Unlock()
	s.syncOpaque()
}

// AddOpaque adds module names whose members are unknown, such as the
// dependencies listed in a simp.toml discovered while serving a workspace.
func (s *Session) AddOpaque(names ...string) {
	s.opaqueMu.Lock()
	if s.opaque == nil {
		s.opaque = map[string]bool{}
	}
	for _, name := range names {
		s.opaque[name] = true
	}
	s.opaqueMu.Unlock()
	s.syncOpaque()
}

func (s *Session) syncOpaque() {
	s.opaqueMu.Lock()
	names := make([]string, 0, len(s.opaque))
	for name := range s.opaque {
		names = append(names, name)
	}
	s.opaqueMu.Unlock()
	sort.Strings(names)
	s.db.SetInput(opaqueKey, strings.Join(names, "\x00"))
}

func (s *Session) opaqueSet(c *db.Ctx) map[string]bool {
	raw := db.Input[string](c, opaqueKey)
	out := map[string]bool{}
	for _, name := range strings.Split(raw, "\x00") {
		if name != "" {
			out[name] = true
		}
	}
	return out
}

func inputKey(path string) string   { return "input:" + path }
func (s *Session) Revision() uint64 { return uint64(s.db.Revision()) }
func parseKey(path string) string   { return "parse:" + path }
func ifaceKey(path string) string   { return "iface:" + path }
func diagKey(path string) string    { return "diag:" + path }
func luaKey(path string) string     { return "lua:" + path }

// SetFile opens path with text, or replaces its text. Identical text does not
// advance the revision.
func (s *Session) SetFile(path, text string) {
	s.db.SetInput(inputKey(path), fileInput{Exists: true, Text: text})
}

// CloseFile closes path: its queries become empty until it is opened again.
func (s *Session) CloseFile(path string) {
	s.db.SetInput(inputKey(path), fileInput{})
}

// Text returns the current text of path, or "" when it is closed.
func (s *Session) Text(path string) string {
	return db.Run(s.db, "text:"+path, func(c *db.Ctx) string {
		return db.Input[fileInput](c, inputKey(path)).Text
	})
}

// Parse returns the syntax tree of path, parsing it only when the file or one
// of its inputs changed.
func (s *Session) Parse(path string) *Parsed {
	return db.Run(s.db, parseKey(path), func(c *db.Ctx) *Parsed {
		return s.parseQuery(c, path)
	})
}

func (s *Session) parseQuery(c *db.Ctx, path string) *Parsed {
	in := db.Input[fileInput](c, inputKey(path))
	if !in.Exists {
		return &Parsed{Source: diag.NewSource(path, ""), File: &ast.File{}}
	}
	src := diag.NewSource(path, in.Text)
	esrc, file, diags := parse.ParseUnit(src)
	// Retain navigation and exports while the user is typing a call. The
	// diagnostic remains on the real opener; this tree is for analysis only.
	if len(diags) > 0 && len(file.Stmts) == 0 {
		if recovered := syntax.RecoverDelimiters(esrc, diags); recovered != nil {
			file, _ = parse.File(esrc, recovered)
		}
	}
	if file == nil {
		file = &ast.File{}
	}
	return &Parsed{Source: esrc, File: file, Diags: diags}
}

func (s *Session) parseIn(c *db.Ctx, path string) *Parsed {
	return db.Query(c, parseKey(path), func(c *db.Ctx) *Parsed {
		return s.parseQuery(c, path)
	})
}

// Interface returns the exports of path. It depends on the parse of the file
// only and never on the files it imports.
func (s *Session) Interface(path string) *check.Interface {
	return db.Run(s.db, ifaceKey(path), func(c *db.Ctx) *check.Interface {
		return s.ifaceQuery(c, path)
	})
}

func (s *Session) ifaceQuery(c *db.Ctx, path string) *check.Interface {
	p := s.parseIn(c, path)
	if len(p.File.Stmts) == 0 && p.Diags.HasErrors() {
		// An unusable dependency cannot tell us which exports are missing.
		return nil
	}
	iface := check.InterfaceOf(p.File)
	if iface == nil {
		return &check.Interface{Members: map[string]*check.Symbol{}}
	}
	return iface
}

func (s *Session) ifaceIn(c *db.Ctx, path string) *check.Interface {
	return db.Query(c, ifaceKey(path), func(c *db.Ctx) *check.Interface {
		return s.ifaceQuery(c, path)
	})
}

// Diagnostics returns the parse and semantic diagnostics of path. It depends
// on the parse of path and on the interface of every module path imports, not
// on the bodies of those modules.
func (s *Session) Diagnostics(path string) diag.List {
	ds := db.Run(s.db, diagKey(path), func(c *db.Ctx) diag.List {
		return s.diagQuery(c, path)
	})
	if len(ds) == 0 {
		return ds
	}
	return syntax.OriginalDiagnostics(s.Text(path), s.Parse(path).Source, ds)
}

func (s *Session) diagQuery(c *db.Ctx, path string) diag.List {
	p := s.parseIn(c, path)
	env := check.Env{
		Builtins: s.builtins,
		Imports:  map[string]check.Import{},
	}
	local := localModules(p.File)
	opaque := s.opaqueSet(c)
	for _, root := range useRoots(p.File) {
		if local[root] {
			continue
		}
		if dep, ok := s.resolve(root); ok && dep != "" {
			env.Imports[root] = importOf(root, s.ifaceIn(c, dep))
			continue
		}
		if opaque[root] {
			env.Imports[root] = check.Import{Opaque: true}
		}
	}
	chk := check.New(p.Source, env)
	chk.Check(p.File)
	all := make(diag.List, 0, len(p.Diags)+len(chk.Diagnostics))
	all = append(all, p.Diags...)
	all = append(all, chk.Diagnostics...)
	all.Sort()
	return all
}

// Lower returns the Lua of path. Errors do not block lowering here: the
// erroneous clauses and statements become runtime panic stubs so the query can
// still answer while an editor shows an incomplete file.
func (s *Session) Lower(path string) Lowered {
	return db.Run(s.db, luaKey(path), func(c *db.Ctx) Lowered {
		return s.lowerQuery(c, path)
	})
}

func (s *Session) lowerQuery(c *db.Ctx, path string) Lowered {
	p := s.parseIn(c, path)
	diags := db.Query(c, diagKey(path), func(c *db.Ctx) diag.List {
		return s.diagQuery(c, path)
	})
	stubs := lower.PlanStubs(p.Source, p.File, diags)
	code, names := lower.Unit(p.Source, p.File, lower.Env{}, lower.Options{
		Tolerant: true,
		Stubs:    stubs,
	})
	return Lowered{Lua: code, CNames: names}
}

// Stats returns the number of memoized queries and evaluations since the last
// ResetStats.
func (s *Session) Stats() (memoized int, computed uint64) { return s.db.Stats() }

// ResetStats restarts the evaluation counter.
func (s *Session) ResetStats() { s.db.ResetStats() }

// importOf turns the interface of a resolved file into the import of a module
// name. When the file declares a module with the imported name, that module is
// the import; otherwise the whole file interface is.
func importOf(root string, iface *check.Interface) check.Import {
	if iface == nil {
		return check.Import{Opaque: true}
	}
	if sym, ok := iface.Members[root]; ok && sym.Kind == check.KindModule {
		members := sym.Members
		if members == nil {
			members = map[string]*check.Symbol{}
		}
		return check.Import{Iface: &check.Interface{Members: members}}
	}
	return check.Import{Iface: iface}
}

// localModules returns the names of modules declared in file.
func localModules(file *ast.File) map[string]bool {
	out := map[string]bool{}
	if file == nil {
		return out
	}
	check.Walk(file, func(n ast.Node) bool {
		if mod, ok := n.(*ast.Mod); ok {
			out[mod.Name] = true
		}
		return true
	})
	return out
}

// useRoots returns the root module names of every use statement in file, in
// first-use order.
func useRoots(file *ast.File) []string {
	var out []string
	seen := map[string]bool{}
	if file == nil {
		return out
	}
	check.Walk(file, func(n ast.Node) bool {
		use, ok := n.(*ast.Use)
		if !ok {
			return true
		}
		if !seen[use.Root.Name] {
			seen[use.Root.Name] = true
			out = append(out, use.Root.Name)
		}
		return true
	})
	return out
}
