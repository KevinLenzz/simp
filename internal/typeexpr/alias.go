package typeexpr

import "strings"

// Alias is a typedef declaration. Params are full quote-prefixed tokens such
// as "'T", and Body is the token form of the aliased type.
type Alias struct {
	Params []string
	Body   []string
}

// Tokens splits a compact annotation string back into type tokens.
func Tokens(s string) []string { return token.FindAllString(s, -1) }

// ExpandTokens replaces alias names in a type token stream. It works on
// tokens rather than formatted types so quoted generic variables and grouped
// arguments keep their exact meaning.
func ExpandTokens(tokens []string, aliases map[string]Alias) []string {
	return ExpandTokensVars(tokens, aliases, nil)
}

// ExpandTokensVars is ExpandTokens while leaving quoted type variables in vars
// untouched (for example the 'T of a generic function).
func ExpandTokensVars(tokens []string, aliases map[string]Alias, vars map[string]bool) []string {
	if len(aliases) == 0 {
		return tokens
	}
	return expandTokens(tokens, aliases, vars, 0)
}

func expandTokens(tokens []string, aliases map[string]Alias, vars map[string]bool, depth int) []string {
	if depth > 32 {
		return tokens
	}
	var out []string
	for i := 0; i < len(tokens); {
		tok := tokens[i]
		if tok == "'" && i+1 < len(tokens) && tokens[i+1] == "(" {
			inner, next := groupTokens(tokens, i+1)
			out = append(out, "'", "(")
			out = append(out, expandTokens(inner, aliases, vars, depth+1)...)
			out = append(out, ")")
			i = next
			continue
		}
		if strings.HasPrefix(tok, "'") && len(tok) > 1 {
			name := tok[1:]
			if !vars[name] {
				if alias, ok := aliases[name]; ok && len(alias.Params) == 0 {
					body := expandTokens(alias.Body, aliases, vars, depth+1)
					out = append(out, quoteArgument(body)...)
					i++
					continue
				}
			}
			out = append(out, tok)
			i++
			continue
		}
		if alias, ok := aliases[tok]; ok && len(alias.Params) > 0 {
			args, next := aliasArgs(tokens, i+1, len(alias.Params))
			if len(args) == len(alias.Params) {
				subst := map[string][]string{}
				for n, p := range alias.Params {
					subst[p] = expandTokens(args[n], aliases, vars, depth+1)
				}
				var body []string
				for _, b := range alias.Body {
					if rep, ok := subst[b]; ok {
						body = append(body, rep...)
					} else {
						body = append(body, b)
					}
				}
				body = expandTokens(body, aliases, vars, depth+1)
				out = append(out, body...)
				i = next
				continue
			}
		}
		if alias, ok := aliases[tok]; ok && len(alias.Params) == 0 {
			out = append(out, expandTokens(alias.Body, aliases, vars, depth+1)...)
			i++
			continue
		}
		if tok == "(" {
			inner, next := groupTokens(tokens, i)
			out = append(out, "(")
			out = append(out, expandTokens(inner, aliases, vars, depth+1)...)
			out = append(out, ")")
			i = next
			continue
		}
		out = append(out, tok)
		i++
	}
	return out
}

func groupTokens(tokens []string, open int) ([]string, int) {
	if open >= len(tokens) || tokens[open] != "(" {
		return nil, open
	}
	depth := 0
	for i := open; i < len(tokens); i++ {
		switch tokens[i] {
		case "(", "'":
			if tokens[i] == "'" {
				continue
			}
			depth++
		case ")":
			depth--
			if depth == 0 {
				return tokens[open+1 : i], i + 1
			}
		}
	}
	return tokens[open+1:], len(tokens)
}

func aliasArgs(tokens []string, start, count int) ([][]string, int) {
	var args [][]string
	i := start
	for len(args) < count && i < len(tokens) {
		if tokens[i] == "'" && i+1 < len(tokens) && tokens[i+1] == "(" {
			inner, next := groupTokens(tokens, i+1)
			arg := append([]string{"'", "("}, inner...)
			arg = append(arg, ")")
			args = append(args, arg)
			i = next
			continue
		}
		if strings.HasPrefix(tokens[i], "'") && len(tokens[i]) > 1 {
			args = append(args, []string{tokens[i]})
			i++
			continue
		}
		// A standalone term argument is accepted defensively.
		if tokens[i] == "(" {
			inner, next := groupTokens(tokens, i)
			arg := append([]string{"("}, inner...)
			arg = append(arg, ")")
			args = append(args, arg)
			i = next
			continue
		}
		if isNameToken(tokens[i]) {
			arg := []string{tokens[i]}
			i++
			for i < len(tokens) && strings.HasPrefix(tokens[i], "'") {
				arg = append(arg, tokens[i])
				i++
			}
			args = append(args, arg)
			continue
		}
		break
	}
	return args, i
}

func isNameToken(s string) bool {
	if s == "" {
		return false
	}
	c := s[0]
	return c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
}

func quoteArgument(body []string) []string {
	if len(body) == 0 {
		return nil
	}
	// A union or a tuple-like compound argument needs grouping after the quote.
	compound := false
	depth := 0
	for _, t := range body {
		switch t {
		case "(", "[":
			depth++
		case ")", "]":
			depth--
		case "|":
			if depth == 0 {
				compound = true
			}
		}
	}
	if compound || body[0] == "(" {
		out := []string{"'", "("}
		out = append(out, body...)
		return append(out, ")")
	}
	if strings.HasPrefix(body[0], "'") {
		// A body that is already quoted (for example a type variable alias)
		// keeps its own quote rather than gaining a doubled one.
		return body
	}
	return append([]string{"'" + body[0]}, body[1:]...)
}
