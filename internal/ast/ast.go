// Package ast defines the syntax tree the parser produces and the semantic
// checker and code generator consume.
//
// Every node carries the source span taken from the lexer token positions, so
// any node can be turned into an LSP range. The parser never
// stops at the first syntax error: it records a diagnostic and leaves an
// ErrorExpr or ErrorStmt placeholder where it could not build a node. The
// checker likewise records diagnostics and keeps walking. Only the backend
// decides whether diagnostics block code generation.
package ast

import "simp/internal/diag"

// Node is implemented by every node in the tree.
type Node interface{ Span() diag.Span }

// Base carries the span shared by all nodes.
type Base struct{ S diag.Span }

// Span returns the source range the node covers.
func (b Base) Span() diag.Span { return b.S }

// ExprBase marks expression nodes.
type ExprBase struct{ Base }

func (ExprBase) expr() {}

// StmtBase marks statement nodes.
type StmtBase struct{ Base }

func (StmtBase) stmt() {}

// PatternBase marks pattern nodes.
type PatternBase struct{ Base }

func (PatternBase) pattern() {}

// TargetBase marks assignment target nodes.
type TargetBase struct{ Base }

func (TargetBase) target() {}

// Expr, Stmt, Pattern and Target are the node categories. Use type switches
// on the concrete types below to traverse them.
type (
	Expr interface {
		Node
		expr()
	}
	Stmt interface {
		Node
		stmt()
	}
	Pattern interface {
		Node
		pattern()
	}
	Target interface {
		Node
		target()
	}
)

// ExprAt, StmtAt, PatternAt and TargetAt build the embedded base of a node.
func ExprAt(s diag.Span) ExprBase       { return ExprBase{Base{S: s}} }
func StmtAt(s diag.Span) StmtBase       { return StmtBase{Base{S: s}} }
func PatternAt(s diag.Span) PatternBase { return PatternBase{Base{S: s}} }
func TargetAt(s diag.Span) TargetBase   { return TargetBase{Base{S: s}} }

// File is one parsed source unit.
type File struct {
	Base
	Stmts []Stmt
}

// ---- expressions ----

// Ident is a variable, function or module name.
type Ident struct {
	ExprBase
	Name string
}

// Atom is an @name literal.
type Atom struct {
	ExprBase
	Name string
}

// Number is an integer or decimal literal, kept as written.
type Number struct {
	ExprBase
	Text string
}

// Bool is true or false.
type Bool struct {
	ExprBase
	Value bool
}

// StrPart is one piece of a string: literal text or an interpolated expression.
type StrPart struct {
	Base
	Text string
	Expr Expr
}

// Str is a double-quoted string with interpolation, or a raw backtick string.
type Str struct {
	ExprBase
	Parts []StrPart
	Raw   bool
}

// List is [a, b, c].
type List struct {
	ExprBase
	Items []Expr
}

// Tuple is (a, b, c). A parenthesized single expression is not a tuple.
type Tuple struct {
	ExprBase
	Items []Expr
}

// MapEntry is one key: value pair of a map literal.
type MapEntry struct {
	Base
	Key   Expr
	Value Expr
}

// MapLit is {k: v} or Type%{k: v}. Type is empty for an anonymous map.
type MapLit struct {
	ExprBase
	Type    string
	Entries []MapEntry
}

// Unary is -x, +x, not x or !x.
type Unary struct {
	ExprBase
	Op string
	X  Expr
}

// Binary is a binary operation. Op is the source spelling with && and ||
// normalized to and and or. Negate marks "not in" and "is not".
type Binary struct {
	ExprBase
	Op     string
	L, R   Expr
	Negate bool
}

// ArgKind tells how an argument is passed.
type ArgKind int

const (
	ArgPos ArgKind = iota
	ArgSpread
	ArgKwSpread
	ArgNamed
)

// Arg is one call argument. Name is set only for ArgNamed.
type Arg struct {
	Base
	Kind  ArgKind
	Name  string
	Value Expr
}

// Call is f(a, b).
type Call struct {
	ExprBase
	Fn   Expr
	Args []Arg
}

// DotCall is recv.name(args). It is resolved later as a module member call,
// a field call or a first-argument call.
type DotCall struct {
	ExprBase
	Recv     Expr
	Name     string
	NameSpan diag.Span
	Args     []Arg
}

// Field is recv.name without a call.
type Field struct {
	ExprBase
	Recv     Expr
	Name     string
	NameSpan diag.Span
}

// Index is recv[key].
type Index struct {
	ExprBase
	Recv Expr
	Key  Expr
}

// TagExpr is @name(args...), a tagged value such as @add(5). A bare @name
// without arguments stays an Atom.
type TagExpr struct {
	ExprBase
	Name string
	Args []Arg
}

// SpawnExpr is spawn Actor(args...) optionally followed by as @name. Target is
// the call expression naming the actor definition and its constructor
// arguments, or a plain actor definition expression.
type SpawnExpr struct {
	ExprBase
	Target   Expr
	Name     string
	NameSpan diag.Span
}

// HandlerClause is one operation clause of a handle expression. Its body's
// last expression is the value used to resume the handled operation; abort(v)
// escapes the handler instead.
type HandlerClause struct {
	Base
	Op     string
	OpSpan diag.Span
	Params []Pattern
	Guard  Expr
	Body   []Stmt
}

// HandleExpr handles an algebraic effect: handle Effect: clauses do: body.
type HandleExpr struct {
	ExprBase
	Effect     string
	EffectSpan diag.Span
	Clauses    []HandlerClause
	Body       []Stmt
}

// Propagate is x?, which returns early on Err or None.
type Propagate struct {
	ExprBase
	X Expr
}

// Closure is |params|{stmt; stmt; expr}. The last expression is the value.
type Closure struct {
	ExprBase
	Params Params
	Body   []Stmt
}

// ErrorExpr is the placeholder left where an expression could not be parsed.
type ErrorExpr struct {
	ExprBase
	Code    string
	Message string
}

// ---- patterns ----

// PWild is _.
type PWild struct{ PatternBase }

// PVar binds a name. Type is the optional annotation source, TypeSpan its range.
type PVar struct {
	PatternBase
	Name     string
	Type     string
	TypeSpan diag.Span
}

// PLit matches a literal or a pinned variable. Value is an expression: a
// literal, or an Ident for ^x and $x.
type PLit struct {
	PatternBase
	Value Expr
}

// PSeq matches a List or Tuple. Rest is the optional tail after | in a list.
type PSeq struct {
	PatternBase
	Kind  string // "List" or "Tuple"
	Items []Pattern
	Rest  Pattern
	Type  string
}

// PPrefix matches a string starting with Prefix and binds the remainder to Rest.
type PPrefix struct {
	PatternBase
	Prefix Expr
	Rest   Pattern
	Type   string
}

// PTag matches a tagged value such as Some(x) or b(c).
type PTag struct {
	PatternBase
	Name  string
	Items []Pattern
	Type  string
}

// PMap matches a map by its keys. Type is empty for an anonymous map.
type PMap struct {
	PatternBase
	Type  string
	Keys  []Expr
	Items []Pattern
}

// Params is a parameter list. Rest is *args and Kw is **kwargs. Defaults is
// parallel to Items; trailing entries may hold default value expressions.
type Params struct {
	Base
	Items    []Pattern
	Rest     *PVar
	Kw       *PVar
	Defaults []Expr
}

// MinArgs returns the smallest positional arity accepted by the parameter
// list before optional keyword arguments are considered.
func (p Params) MinArgs() int {
	for i, d := range p.Defaults {
		if d != nil {
			return i
		}
	}
	return len(p.Items)
}

// MaxArgs returns the largest positional arity accepted by the parameter list.
func (p Params) MaxArgs() int { return len(p.Items) }

// ---- statements ----

// Decl is x := v, x:T = v or x:T = {...}. Decorators apply to the value.
type Decl struct {
	StmtBase
	Name       string
	NameSpan   diag.Span
	Type       string
	TypeSpan   diag.Span
	Value      Expr
	Decorators []Expr
}

// Destructure is [a, b] := v or a, b := v.
type Destructure struct {
	StmtBase
	Pattern Pattern
	Value   Expr
}

// Assign is target = v.
type Assign struct {
	StmtBase
	Target Target
	Value  Expr
}

// TIdent is a plain variable as an assignment target.
type TIdent struct {
	TargetBase
	Name string
}

// TIndex is recv[key] as an assignment target.
type TIndex struct {
	TargetBase
	Recv Target
	Key  Expr
}

// TField is recv.name as an assignment target.
type TField struct {
	TargetBase
	Recv Target
	Name string
}

// ExprStmt is an expression evaluated for its effect. ImplicitReturn marks the
// last expression of a closure, whose value is returned.
type ExprStmt struct {
	StmtBase
	X              Expr
	ImplicitReturn bool
}

// Return is return [v]. Value is nil for a bare return.
type Return struct {
	StmtBase
	Value Expr
}

// Yield is yield v.
type Yield struct {
	StmtBase
	Value Expr
}

// Send is target <- value, an actor message send.
type Send struct {
	StmtBase
	Ch    Expr
	Value Expr
}

// Elif is one elif branch.
type Elif struct {
	Base
	Cond Expr
	Body []Stmt
}

// If is if cond: ... with optional elif and else branches.
type If struct {
	StmtBase
	Cond    Expr
	Then    []Stmt
	Elifs   []Elif
	Else    []Stmt
	HasElse bool
}

// IfExpr is an if expression whose branches evaluate to their last expression.
type IfExpr struct {
	ExprBase
	Cond    Expr
	Then    []Stmt
	Elifs   []Elif
	Else    []Stmt
	HasElse bool
}

// While is while cond: ...
type While struct {
	StmtBase
	Cond Expr
	Body []Stmt
}

// Loop is loop: ...
type Loop struct {
	StmtBase
	Body []Stmt
}

// For is for pattern in iter: ...; Enumerate marks efor, which iterates
// enumerate(iter) to produce (index, value) tuples.
type For struct {
	StmtBase
	Pattern   Pattern
	Iter      Expr
	Body      []Stmt
	Enumerate bool
}

// MatchArm is one arm of a match. Discard marks the _ => _ arm. Guard is nil
// when the arm has no when clause.
type MatchArm struct {
	Base
	Pattern Pattern
	Guard   Expr
	Body    []Stmt
	Discard bool
}

// Match is match subject[, subject]: with pattern arms.
type Match struct {
	StmtBase
	Subjects []Expr
	Arms     []MatchArm
}

// MatchExpr is a value-producing match expression. Each arm's last evaluated
// expression is its result.
type MatchExpr struct {
	ExprBase
	Subjects []Expr
	Arms     []MatchArm
}

// Break is break, break label, or break value.
type Break struct {
	StmtBase
	Label     string
	LabelSpan diag.Span
	Value     Expr
}

// LoopExpr is a value-producing while/loop/for/efor expression. Break with a
// value supplies its result.
type LoopExpr struct {
	ExprBase
	Kind      string
	Cond      Expr
	Pattern   Pattern
	Iter      Expr
	Body      []Stmt
	Enumerate bool
}

// TypeAlias is typedef Name = Type, optionally with generic parameters.
type TypeAlias struct {
	StmtBase
	Name     string
	NameSpan diag.Span
	Generics []string
	Type     string
	TypeSpan diag.Span
}

// Labeled is label: followed by an indented block.
type Labeled struct {
	StmtBase
	Name     string
	NameSpan diag.Span
	Body     []Stmt
}

// Mod is mod Name: with a nested body.
type Mod struct {
	StmtBase
	Name     string
	NameSpan diag.Span
	Body     []Stmt
}

// UseItem is one name in a use path. All marks a trailing ...; Group holds the
// names of a {a, b} group; Next is the following dotted segment.
type UseItem struct {
	Base
	Name     string
	NameSpan diag.Span
	All      bool
	Group    []UseItem
	Next     *UseItem
}

// Use is use Root... or use Root.path.
type Use struct {
	StmtBase
	Root UseItem
}

// Clause is one parameter pattern of a function or operator, with its optional
// return type, when guard and body.
type Clause struct {
	Base
	Params      Params
	Effects     string
	EffectsSpan diag.Span
	Result      string
	ResultSpan  diag.Span
	Guard       Expr
	Body        []Stmt
}

// Fun is a function or operator declaration. Adjacent clauses of the same name
// form one Fun. Generics are the 'a type parameters.
type Fun struct {
	StmtBase
	Name       string
	NameSpan   diag.Span
	IsOp       bool
	Generics   []string
	Clauses    []Clause
	Decorators []Expr
	Doc        string
	HasDoc     bool
}

// EffectOp is one operation declared by an effect.
type EffectOp struct {
	Base
	Name       string
	NameSpan   diag.Span
	Params     Params
	Result     string
	ResultSpan diag.Span
}

// EffectDecl is effect Name: with operation signatures. It introduces the
// effect table Name and binds each operation name in the current scope.
type EffectDecl struct {
	StmtBase
	Name     string
	NameSpan diag.Span
	Ops      []EffectOp
}

// ActorState is one state field of an actor: state name [: Type] = value.
type ActorState struct {
	Base
	Name     string
	NameSpan diag.Span
	Type     string
	TypeSpan diag.Span
	Value    Expr
}

// ActorHandler is one message clause of an actor: on pattern [when guard]: body.
type ActorHandler struct {
	Base
	Pattern Pattern
	Guard   Expr
	Body    []Stmt
}

// ActorDecl is actor Name(params): with isolated state fields and message
// handlers. An actor declaration evaluates to an actor definition value.
type ActorDecl struct {
	StmtBase
	Name     string
	NameSpan diag.Span
	Params   Params
	States   []ActorState
	Handlers []ActorHandler
}

// ErrorStmt is the placeholder left where a statement could not be parsed.
type ErrorStmt struct {
	StmtBase
	Code    string
	Message string
}
