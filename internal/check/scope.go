package check

// Scope is one lexical scope: a hash map of names to symbols plus a link to
// the scope that encloses it. Build scopes with NewScope; the zero value
// holds no names and has no parent.
type Scope struct {
	parent *Scope
	syms   map[string]*Symbol
	depth  int
}

// NewScope returns a scope nested in parent. A nil parent makes a root scope,
// whose depth is 0.
func NewScope(parent *Scope) *Scope {
	s := &Scope{parent: parent, syms: make(map[string]*Symbol)}
	if parent != nil {
		s.depth = parent.depth + 1
	}
	return s
}

// Lookup walks the chain from s outwards and returns the first symbol bound
// to name.
func (s *Scope) Lookup(name string) (*Symbol, bool) {
	for cur := s; cur != nil; cur = cur.parent {
		if sym, ok := cur.syms[name]; ok {
			return sym, true
		}
	}
	return nil, false
}

// LookupLocal returns the symbol s itself binds to name.
func (s *Scope) LookupLocal(name string) (*Symbol, bool) {
	if s == nil {
		return nil, false
	}
	sym, ok := s.syms[name]
	return sym, ok
}

// Declare binds sym in s and returns the symbol the name was bound to before,
// or nil when s did not bind it.
func (s *Scope) Declare(sym *Symbol) *Symbol {
	if s == nil || sym == nil {
		return nil
	}
	prev := s.syms[sym.Name]
	s.syms[sym.Name] = sym
	return prev
}

// Parent returns the scope that encloses s, or nil for a root scope.
func (s *Scope) Parent() *Scope {
	if s == nil {
		return nil
	}
	return s.parent
}

// Depth returns how many scopes enclose s: a root scope has depth 0.
func (s *Scope) Depth() int {
	if s == nil {
		return 0
	}
	return s.depth
}
