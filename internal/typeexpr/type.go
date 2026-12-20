// Package typeexpr shares Simp's annotation grammar between both parsers,
// runtime code generation and editor inference.
package typeexpr

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"
)

type Type struct {
	Name string
	Args []Type
	Keys []string
}

var name = regexp.MustCompile(`^[A-Za-z_]\w*$`)
var token = regexp.MustCompile(`"(?:\\.|[^"\\])*"|['@]?\w+|\S`)

// Read consumes one term, leaving a top-level union or closure bar to the caller.
func Read(peek, next func() string) (Type, error) {
	var term func(string, int) (Type, error)
	term = func(n string, depth int) (Type, error) {
		if depth > 64 {
			return Type{}, fmt.Errorf("type nesting exceeds 64 levels")
		}
		t := Type{Name: n}
		if !name.MatchString(strings.TrimPrefix(n, "'")) {
			return t, fmt.Errorf("expected type, got %q", n)
		}
		if peek() == "[" || peek() == "<" {
			return t, fmt.Errorf("use apostrophes for type arguments, e.g. List'Book")
		}
		unary := n == "List" || n == "Option" || n == "Iterable" || n == "Iterator"
		for strings.HasPrefix(peek(), "'") {
			a := next()
			var child Type
			if a == "'" {
				if peek() != "(" {
					return t, fmt.Errorf("expected '(' after apostrophe")
				}
				next()
				for {
					if peek() == "" {
						return t, fmt.Errorf("missing type argument")
					}
					part, err := term(next(), depth+1)
					if err != nil {
						return t, err
					}
					if peek() != "|" && child.Name == "" {
						child = part
						break
					}
					child.Name = "|"
					child.Args = append(child.Args, part)
					if peek() != "|" {
						break
					}
					next()
				}
				if peek() != ")" {
					return t, fmt.Errorf("expected ')' after type argument")
				}
				next()
			} else if unary {
				sub, err := term(a[1:], depth+1)
				if err != nil {
					return t, err
				}
				child = sub
			} else {
				child.Name = a[1:]
			}
			t.Args = append(t.Args, child)
			if unary {
				break
			}
		}
		if peek() == "%" {
			if len(t.Args) > 0 {
				return t, fmt.Errorf("map key requirements cannot follow type arguments")
			}
			next()
			if peek() != "{" {
				return t, fmt.Errorf("expected '{' after %% in map type")
			}
			next()
			seen := map[string]bool{}
			for {
				k := peek()
				switch {
				case strings.HasPrefix(k, "@"):
				case strings.HasPrefix(k, `"`):
					if _, err := strconv.Unquote(k); err != nil {
						return t, fmt.Errorf("invalid string key %s", k)
					}
				case strings.HasPrefix(k, "'") && len(k) > 1:
				default:
					return t, fmt.Errorf("expected atom, string or generic map key, got %q", k)
				}
				if seen[k] {
					return t, fmt.Errorf("duplicate map key requirement %s", k)
				}
				seen[k] = true
				t.Keys = append(t.Keys, next())
				if peek() != "," {
					break
				}
				next()
			}
			if peek() != "}" {
				return t, fmt.Errorf("expected '}' after required map keys")
			}
			next()
		}
		if peek() == "?" {
			next()
			t.Name += "?"
		}
		return t, nil
	}
	if peek() == "" {
		return Type{}, fmt.Errorf("expected type")
	}
	return term(next(), 0)
}

// Parse reads the compact token text stored on an AST annotation.
func Parse(s string) Type {
	ts := token.FindAllString(s, -1)
	peek := func() string {
		if len(ts) == 0 {
			return ""
		}
		return ts[0]
	}
	next := func() string {
		v := peek()
		if len(ts) > 0 {
			ts = ts[1:]
		}
		return v
	}
	var parts []Type
	for {
		t, err := Read(peek, next)
		if err != nil {
			return Type{Name: s}
		}
		parts = append(parts, t)
		if peek() != "|" {
			break
		}
		next()
	}
	if len(parts) == 1 {
		return parts[0]
	}
	return Type{Name: "|", Args: parts}
}

// Encode produces the runtime's private type descriptor. Quoted keys are
// encoded as bytes so delimiters and whitespace never change their meaning.
func Encode(s string, vars []string) string {
	if !strings.ContainsAny(s, "'%") {
		return s
	}
	var encode func(Type, bool) string
	encode = func(t Type, arg bool) string {
		n := t.Name
		if arg {
			for _, v := range vars {
				if v == "'"+n {
					return v
				}
			}
		}
		if len(t.Keys) > 0 {
			keys := append([]string(nil), t.Keys...)
			for i, k := range keys {
				if k[0] == '"' {
					v, _ := strconv.Unquote(k)
					keys[i] = fmt.Sprintf("s%x", v)
				}
			}
			return n + "%{" + strings.Join(keys, ",") + "}"
		}
		if len(t.Args) == 0 {
			return n
		}
		args := make([]string, len(t.Args))
		for i, a := range t.Args {
			args[i] = encode(a, true)
		}
		if n == "|" {
			return strings.Join(args, "|")
		}
		return n + "[" + strings.Join(args, ",") + "]"
	}
	return encode(Parse(s), false)
}
