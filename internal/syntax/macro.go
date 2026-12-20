package syntax

import (
	"fmt"
	"go/ast"
	goparser "go/parser"
	"go/token"
	"regexp"
	"strconv"
	"strings"
)

var macroHeader = regexp.MustCompile(`^macro[ \t]+([a-zA-Z_]\w*)[ \t]*\(([^()]*)\)[ \t]*=$`)
var macroName = regexp.MustCompile(`^[a-zA-Z_]\w*$`)

type macroDef struct {
	params []string
	rest   string
	body   []string
}
type macroEngine struct {
	defs      map[string]macroDef
	budget    int
	trace     *expansionTrace
	callStart int
}

// macroMask keeps byte offsets and newlines intact. A quote marker distinguishes
// a literal from whitespace when finding block boundaries.
func macroMask(s string) string {
	b := []byte(s)
	for i := 0; i < len(s); {
		start := i
		q := s[i]
		literal := false
		switch {
		case q == '#' || strings.HasPrefix(s[i:], "//"):
			for i < len(s) && s[i] != '\n' {
				i++
			}
		case strings.HasPrefix(s[i:], "/*"):
			i += 2
			for i < len(s) && !strings.HasPrefix(s[i:], "*/") {
				i++
			}
			if i < len(s) {
				i += 2
			}
		case q == '"' || q == '\'' || q == '`':
			literal = true
			i++
			for i < len(s) {
				c := s[i]
				i++
				if c == q {
					break
				}
				if c == '\\' && q != '`' && i < len(s) {
					i++
				}
			}
		default:
			i++
			continue
		}
		for j := start; j < i; j++ {
			if b[j] != '\n' {
				b[j] = ' '
			}
		}
		if literal {
			b[start] = '"'
		}
	}
	return string(b)
}

func macroIndent(s string) string { return s[:len(s)-len(strings.TrimLeft(s, " \t"))] }

// Expand collects definitions first so forward references work. Only registered
// names followed by parentheses are rewritten in ordinary source.
func Expand(src string) (string, error) {
	return expand(src, nil)
}

func expand(src string, trace *expansionTrace) (string, error) {
	m := macroEngine{defs: map[string]macroDef{}, budget: 8 << 20, trace: trace, callStart: -1}
	lines := strings.SplitAfter(src, "\n")
	mask := strings.SplitAfter(macroMask(src), "\n")
	var out strings.Builder
	for i := 0; i < len(lines); {
		text := strings.TrimSpace(mask[i])
		h := macroHeader.FindStringSubmatch(text)
		if h == nil {
			if strings.HasPrefix(text, "macro ") || strings.HasPrefix(text, "macro\t") {
				return "", fmt.Errorf("line %d: invalid macro definition", i+1)
			}
			if trace != nil {
				trace.lines = append(trace.lines, uint32(i))
			}
			out.WriteString(lines[i])
			i++
			continue
		}
		name := h[1]
		if _, ok := m.defs[name]; ok {
			return "", fmt.Errorf("line %d: duplicate macro %s", i+1, name)
		}
		var d macroDef
		seen := map[string]bool{}
		if strings.TrimSpace(h[2]) != "" {
			args := strings.Split(h[2], ",")
			for j, a := range args {
				a = strings.TrimSpace(a)
				p := strings.TrimPrefix(a, "*")
				if !macroName.MatchString(p) || seen[p] || a != p && j != len(args)-1 {
					return "", fmt.Errorf("line %d: %s: invalid parameter %q", i+1, name, a)
				}
				seen[p] = true
				if a != p {
					d.rest = p
				} else {
					d.params = append(d.params, p)
				}
			}
		}
		base := macroIndent(lines[i])
		i++
		start := i
		last := i
		prefix := ""
		for i < len(lines) {
			if strings.TrimSpace(mask[i]) != "" {
				indent := macroIndent(lines[i])
				if len(indent) <= len(base) {
					break
				}
				if prefix == "" {
					prefix = indent
				}
				if !strings.HasPrefix(indent, prefix) {
					return "", fmt.Errorf("line %d: inconsistent macro indentation", i+1)
				}
				last = i + 1
			} else if strings.TrimSpace(lines[i]) != "" && (strings.HasPrefix(lines[i], prefix) && prefix != "" || len(macroIndent(lines[i])) > len(base)) {
				last = i + 1
			}
			i++
		}
		if prefix == "" {
			return "", fmt.Errorf("line %d: %s: expected indented body", start, name)
		}
		for _, l := range lines[start:last] {
			d.body = append(d.body, strings.TrimPrefix(l, prefix))
		}
		m.defs[name] = d
		i = last
	}
	if trace != nil {
		trace.compact = out.String()
	}
	result, err := m.calls(out.String(), 0)
	if err != nil && m.callStart >= 0 {
		row := strings.Count(out.String()[:m.callStart], "\n")
		// Only replay definition removal on a failed macro invocation.
		if trace == nil {
			return expand(src, &expansionTrace{})
		}
		if row < len(trace.lines) {
			return "", fmt.Errorf("line %d: %w", trace.lines[row]+1, err)
		}
	}
	return result, err
}

func macroWord(c byte) bool {
	return c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c >= 128
}
func macroArgs(src, mask string, open int) ([]string, int, error) {
	var args []string
	stack := []byte(")")
	start := open + 1
	for i := start; i < len(mask); i++ {
		c := mask[i]
		if k := strings.IndexByte("([{", c); k >= 0 {
			stack = append(stack, ")]}"[k])
			continue
		}
		if strings.ContainsRune(")]}", rune(c)) {
			if stack[len(stack)-1] != c {
				return nil, 0, fmt.Errorf("mismatched delimiter")
			}
			stack = stack[:len(stack)-1]
		} else if c != ',' || len(stack) != 1 {
			continue
		} else {
			arg := strings.TrimSpace(src[start:i])
			if arg == "" {
				return nil, 0, fmt.Errorf("empty argument")
			}
			args = append(args, arg)
			start = i + 1
			continue
		}
		if len(stack) == 0 {
			if strings.TrimSpace(mask[start:i]) != "" {
				args = append(args, strings.TrimSpace(src[start:i]))
			}
			return args, i + 1, nil
		}
	}
	return nil, 0, fmt.Errorf("unterminated call")
}

func (m *macroEngine) calls(src string, depth int) (string, error) {
	if depth > 64 {
		return "", fmt.Errorf("macro recursion limit exceeded")
	}
	mask := macroMask(src)
	var out strings.Builder
	last := 0
	for i := 0; i < len(mask); {
		if !macroWord(mask[i]) {
			i++
			continue
		}
		start := i
		for i < len(mask) && macroWord(mask[i]) {
			i++
		}
		name := src[start:i]
		d, ok := m.defs[name]
		if !ok || start > 0 && mask[start-1] == '.' {
			continue
		}
		for i < len(src) && (src[i] == ' ' || src[i] == '\t') {
			i++
		}
		if i == len(src) || src[i] != '(' {
			continue
		}
		if depth == 0 {
			m.callStart = start
		}
		args, end, err := macroArgs(src, mask, i)
		if err != nil {
			return "", fmt.Errorf("%s: %w", name, err)
		}
		if len(args) < len(d.params) || d.rest == "" && len(args) != len(d.params) {
			return "", fmt.Errorf("%s: wrong argument count", name)
		}
		env := macroEnv{}
		for j, p := range d.params {
			env[p] = args[j]
		}
		if d.rest != "" {
			env[d.rest] = args[len(d.params):]
		}
		var b strings.Builder
		if err := m.render(&b, d.body, env, 0); err != nil {
			return "", fmt.Errorf("%s: %w", name, err)
		}
		repl, err := m.calls(strings.TrimSuffix(strings.TrimSuffix(b.String(), "\n"), "\r"), depth+1)
		if err != nil {
			return "", err
		}
		indent := macroIndent(src[strings.LastIndexByte(src[:start], '\n')+1 : start])
		out.WriteString(src[last:start])
		from := out.Len()
		out.WriteString(strings.ReplaceAll(repl, "\n", "\n"+indent))
		if depth == 0 && m.trace != nil {
			m.trace.calls = append(m.trace.calls, macroEdit{from, out.Len(), start, end})
		}
		last = end
		i = end
	}
	out.WriteString(src[last:])
	return out.String(), nil
}

type macroEnv map[string]any

func (e macroEnv) eval(s string) (any, error) {
	x, err := goparser.ParseExpr(strings.TrimSpace(s))
	if err != nil {
		return nil, err
	}
	return e.value(x)
}
func macroTruth(v any) bool {
	switch x := v.(type) {
	case bool:
		return x
	case []string:
		return len(x) > 0
	default:
		return x != "" && x != "false" && x != "nil" && x != "0"
	}
}
func (e macroEnv) value(x ast.Expr) (any, error) {
	switch n := x.(type) {
	case *ast.Ident:
		if v, ok := e[n.Name]; ok {
			return v, nil
		}
		switch n.Name {
		case "true":
			return true, nil
		case "false", "nil":
			return false, nil
		}
		return nil, fmt.Errorf("unknown template name %s", n.Name)
	case *ast.BasicLit:
		if n.Kind == token.STRING || n.Kind == token.CHAR {
			return strconv.Unquote(n.Value)
		}
		if n.Kind == token.INT {
			return n.Value, nil
		}
	case *ast.ParenExpr:
		return e.value(n.X)
	case *ast.UnaryExpr:
		if n.Op == token.NOT {
			v, err := e.value(n.X)
			return !macroTruth(v), err
		}
	case *ast.BinaryExpr:
		a, err := e.value(n.X)
		if err != nil {
			return nil, err
		}
		if n.Op == token.LAND && !macroTruth(a) || n.Op == token.LOR && macroTruth(a) {
			return macroTruth(a), nil
		}
		b, err := e.value(n.Y)
		if err != nil {
			return nil, err
		}
		switch n.Op {
		case token.EQL:
			return fmt.Sprint(a) == fmt.Sprint(b), nil
		case token.NEQ:
			return fmt.Sprint(a) != fmt.Sprint(b), nil
		case token.LAND, token.LOR:
			return macroTruth(b), nil
		}
	}
	return nil, fmt.Errorf("unsupported macro expression")
}

func (m *macroEngine) render(out *strings.Builder, lines []string, e macroEnv, depth int) error {
	if depth > 64 {
		return fmt.Errorf("template nesting limit exceeded")
	}
	pending := -1
	takeElse := false
	mask := strings.Split(macroMask(strings.Join(lines, "")), "\n")
	for i := 0; i < len(lines); {
		line := lines[i]
		code := mask[i]
		trim := strings.TrimSpace(code)
		i++
		m.budget -= len(line) + 1
		if m.budget < 0 {
			return fmt.Errorf("macro expansion limit exceeded")
		}
		if strings.HasPrefix(trim, "{%") {
			if !strings.HasSuffix(trim, "%}") {
				return fmt.Errorf("invalid directive")
			}
			base := macroIndent(line)
			tag := strings.TrimSpace(line[len(base)+2 : len(base)+len(trim)-2])
			first := i
			for i < len(lines) && (strings.TrimSpace(lines[i]) == "" || len(macroIndent(lines[i])) > len(base)) {
				i++
			}
			if i == first {
				return fmt.Errorf("expected indented block after %s", tag)
			}
			prefix := macroIndent(lines[first])
			var body []string
			for _, l := range lines[first:i] {
				if strings.TrimSpace(l) != "" && !strings.HasPrefix(l, prefix) {
					return fmt.Errorf("inconsistent block indentation")
				}
				body = append(body, base+strings.TrimPrefix(l, prefix))
			}
			switch {
			case strings.HasPrefix(tag, "if "):
				v, err := e.eval(tag[3:])
				if err != nil {
					return err
				}
				pending = i
				takeElse = !macroTruth(v)
				if !takeElse {
					if err := m.render(out, body, e, depth+1); err != nil {
						return err
					}
				}
			case tag == "else":
				if pending != first-1 {
					return fmt.Errorf("unexpected else")
				}
				if takeElse {
					if err := m.render(out, body, e, depth+1); err != nil {
						return err
					}
				}
			case strings.HasPrefix(tag, "for "):
				key, expr, ok := strings.Cut(tag[4:], " in ")
				key = strings.TrimSpace(key)
				if !ok || !macroName.MatchString(key) {
					return fmt.Errorf("invalid for directive")
				}
				v, err := e.eval(expr)
				if err != nil {
					return err
				}
				items, ok := v.([]string)
				if !ok {
					s := strings.TrimSpace(fmt.Sprint(v))
					if !strings.HasPrefix(s, "[") || !strings.HasSuffix(s, "]") {
						return fmt.Errorf("expected list")
					}
					s = "(" + s[1:len(s)-1] + ")"
					var end int
					items, end, err = macroArgs(s, macroMask(s), 0)
					if err != nil || end != len(s) {
						return fmt.Errorf("invalid list")
					}
				}
				old, exists := e[key]
				for _, item := range items {
					e[key] = item
					if err := m.render(out, body, e, depth+1); err != nil {
						return err
					}
				}
				if exists {
					e[key] = old
				} else {
					delete(e, key)
				}
			default:
				return fmt.Errorf("unknown directive %s", tag)
			}
			continue
		}
		pos := 0
		for {
			j := strings.Index(code[pos:], "{{")
			if j < 0 {
				break
			}
			j += pos
			k := strings.Index(code[j+2:], "}}")
			if k < 0 {
				return fmt.Errorf("unterminated interpolation")
			}
			k += j + 2
			v, err := e.eval(line[j+2 : k])
			if err != nil {
				return err
			}
			text := fmt.Sprint(v)
			m.budget -= len(text)
			if m.budget < 0 {
				return fmt.Errorf("macro expansion limit exceeded")
			}
			out.WriteString(line[pos:j])
			out.WriteString(text)
			pos = k + 2
		}
		out.WriteString(line[pos:])
	}
	return nil
}
