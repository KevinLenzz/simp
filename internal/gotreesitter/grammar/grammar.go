// Package grammar defines the Simp language as a gotreesitter grammar: a Go
// DSL description, an indentation scanner written in Go, and the entry points
// that produce syntax trees with source positions.
//
// The package is optional and isolated: the compiler frontend is the Go lexer
// and parser in internal/syntax and internal/parse. This grammar is kept as an
// experimental syntax definition (for example to export grammar.json or to
// explore editor highlight queries) and is not imported by the compiler.
//
// The grammar declares three external tokens (_newline, _indent, _dedent).
// The scanner in scanner.go produces them from the indentation of each line,
// the way Python's scanner does, and certifies its state so that incremental
// parses can reuse subtrees instead of reparsing the whole file.
package grammar

import (
	g "github.com/odvcencio/gotreesitter/grammargen"
)

// Grammar returns the Simp grammar. The first rule defined is the start rule.
func Grammar() *g.Grammar {
	gr := g.NewGrammar("simp")
	gr.SetExternals(g.Sym("_newline"), g.Sym("_indent"), g.Sym("_dedent"))
	gr.SetWord("identifier")

	expr := g.Sym("_expression")
	name := g.Choice(g.Sym("identifier"), g.Sym("private_identifier"))
	// commaList is one or more items with optional trailing comma.
	commaList := func(rule *g.Rule) *g.Rule {
		return g.Seq(rule, g.Repeat(g.Seq(g.Str(","), rule)), g.Optional(g.Str(",")))
	}

	gr.Define("source_file", g.Repeat(g.Sym("_statement")))

	// ---- tokens ----
	gr.Define("identifier", g.Pat(`[a-zA-Z_][a-zA-Z_0-9]*`))
	gr.Define("private_identifier", g.Pat(`\$[a-zA-Z_][a-zA-Z_0-9]*`))
	gr.Define("atom", g.Pat(`@[a-zA-Z_][a-zA-Z_0-9]*`))
	gr.Define("type_var", g.Pat(`'[a-zA-Z_][a-zA-Z_0-9]*`))
	gr.Define("number", g.Pat(`[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?`))
	gr.Define("boolean", g.Choice(g.Str("true"), g.Str("false"), g.Str("True"), g.Str("False")))
	gr.Define("raw_string", g.Token(g.Pat("`[^`]*`")))
	// A doc comment is (* ... *). It never swallows a parameter list such as
	// (*args, **kwargs): the text before the first ")" must end with "*".
	gr.Define("doc_comment", g.Token(g.Pat(`\(\*(?:[ \t\r\n][\s\S]*?\*\)|[^)]*\*\))`)))
	gr.Define("line_comment", g.Token(g.Pat(`//[^\n]*`)))
	gr.Define("block_comment", g.Token(g.Pat(`/\*[^*]*\*+([^/*][^*]*\*+)*/`)))
	gr.Define("string_content", g.ImmToken(g.Pat(`([^"\\{]|\\[\s\S])+`)))

	// Newlines are extras: when the scanner does not produce a _newline token
	// (inside brackets, after an operator, inside a closure body) the lexer
	// skips them. Comments are extras; the scanner skips comment-only lines.
	gr.SetExtras(g.Pat(`[ \t\r\n]`), g.Sym("line_comment"), g.Sym("block_comment"), g.Sym("doc_comment"))

	// ---- statements ----
	gr.Define("_block", g.Seq(g.Sym("_newline"), g.Sym("_indent"), g.Repeat1(g.Sym("_statement")), g.Sym("_dedent")))

	gr.Define("_statement", g.Choice(
		g.Seq(g.Sym("_simple_statement"), g.Optional(g.Sym("_newline"))),
		g.Sym("_compound_statement"),
	))
	gr.Define("_simple_statement", g.Choice(
		g.Sym("var_decl"),
		g.Sym("typed_var_decl"),
		g.Sym("assignment"),
		g.Sym("return_stmt"),
		g.Sym("yield_stmt"),
		g.Sym("send_stmt"),
		g.Sym("break_stmt"),
		g.Sym("use_decl"),
		g.Sym("typedef_decl"),
		g.Sym("expr_stmt"),
	))
	gr.Define("_compound_statement", g.Choice(
		g.Sym("decorated_statement"),
		g.Sym("fun_decl"),
		g.Sym("op_decl"),
		g.Sym("mod_decl"),
		g.Sym("actor_decl"),
		g.Sym("effect_decl"),
		g.Sym("if_stmt"),
		g.Sym("while_stmt"),
		g.Sym("loop_stmt"),
		g.Sym("for_stmt"),
		g.Sym("match_stmt"),
		g.Sym("labeled_block"),
	))

	gr.Define("var_decl", g.Seq(g.Field("pattern", g.Sym("_pattern_list")), g.Str(":="), g.Field("value", g.Sym("value_expression"))))
	gr.Define("typed_var_decl", g.Seq(
		g.Field("name", name), g.Str(":"), g.Field("type", g.Sym("_type")), g.Str("="), g.Field("value", g.Sym("value_expression")),
	))
	gr.Define("assignment", g.Seq(g.Field("target", expr), g.Str("="), g.Field("value", g.Sym("value_expression"))))
	gr.Define("return_stmt", g.Seq(g.Str("return"), g.Optional(g.Field("value", g.Sym("value_expression")))))
	gr.Define("yield_stmt", g.Seq(g.Str("yield"), g.Field("value", expr)))
	gr.Define("send_stmt", g.Seq(g.Field("channel", expr), g.Str("<-"), g.Field("value", expr)))
	gr.Define("break_stmt", g.Seq(g.Str("break"), g.Optional(g.Field("value", g.Sym("value_expression")))))
	gr.Define("typedef_decl", g.Seq(g.Str("typedef"), g.Field("name", g.Sym("identifier")), g.Repeat(g.Sym("type_var")), g.Str("="), g.Field("type", g.Sym("_type"))))
	gr.Define("expr_stmt", g.Field("expression", expr))

	gr.Define("use_decl", g.Seq(g.Str("use"), g.Field("path", g.Sym("use_item"))))
	gr.Define("use_item", g.Seq(
		g.Field("name", g.Sym("identifier")),
		g.Optional(g.Choice(
			g.Str("..."),
			g.Seq(g.Str("."), g.Choice(g.Sym("use_item"), g.Sym("use_group"))),
		)),
	))
	gr.Define("use_group", g.Seq(g.Str("{"), commaList(g.Sym("use_item")), g.Str("}")))

	gr.Define("mod_decl", g.Seq(g.Str("mod"), g.Field("name", name), g.Str(":"), g.Field("body", g.Sym("_block"))))

	gr.Define("actor_decl", g.Seq(
		g.Str("actor"), g.Field("name", g.Sym("identifier")), g.Optional(g.Sym("parameter_list")),
		g.Str(":"), g.Sym("_newline"), g.Sym("_indent"),
		g.Repeat1(g.Sym("actor_member")), g.Sym("_dedent"),
	))
	gr.Define("actor_member", g.Choice(g.Sym("actor_state"), g.Sym("actor_handler")))
	gr.Define("actor_state", g.Seq(
		g.Str("state"), g.Field("name", g.Sym("identifier")),
		g.Optional(g.Seq(g.Str(":"), g.Field("type", g.Sym("_type")))),
		g.Choice(g.Str("="), g.Str(":=")), g.Field("value", g.Sym("value_expression")), g.Sym("_newline"),
	))
	gr.Define("actor_handler", g.Seq(
		g.Str("on"), g.Field("pattern", g.Sym("_pattern_list")),
		g.Optional(g.Seq(g.Str("when"), g.Field("guard", expr))),
		g.Str(":"), g.Field("body", g.Sym("_block")),
	))
	gr.Define("effect_decl", g.Seq(
		g.Str("effect"), g.Field("name", g.Sym("identifier")), g.Str(":"),
		g.Sym("_newline"), g.Sym("_indent"), g.Repeat1(g.Sym("effect_op")), g.Sym("_dedent"),
	))
	gr.Define("effect_op", g.Seq(
		g.Field("name", g.Sym("identifier")), g.Field("parameters", g.Sym("parameter_list")),
		g.Optional(g.Seq(g.Str(":"), g.Field("result", g.Sym("_type")))), g.Sym("_newline"),
	))
	gr.Define("effect_row", g.Seq(
		g.Str("<"),
		g.Optional(g.Seq(
			g.Sym("identifier"),
			g.Repeat(g.Seq(g.Str(","), g.Sym("identifier"))),
			g.Optional(g.Seq(g.Str("|"), g.Choice(g.Sym("identifier"), g.Sym("type_var")))),
		)),
		g.Str(">"),
	))

	gr.Define("fun_decl", g.Seq(
		g.Str("fun"), g.Field("name", g.Sym("identifier")), g.Repeat(g.Field("generic", g.Sym("type_var"))),
		g.Field("parameters", g.Sym("parameter_list")),
		g.Optional(g.Seq(g.Str(":"), g.Optional(g.Sym("effect_row")), g.Optional(g.Field("return_type", g.Sym("_type"))))),
		g.Optional(g.Seq(g.Str("when"), g.Field("guard", expr))),
		g.Str("="), g.Field("body", g.Sym("_block")),
	))
	gr.Define("op_decl", g.Seq(
		g.Str("op"), g.Field("operator", g.Sym("_operator")),
		g.Field("parameters", g.Sym("parameter_list")),
		g.Optional(g.Seq(g.Str(":"), g.Optional(g.Sym("effect_row")), g.Optional(g.Field("return_type", g.Sym("_type"))))),
		g.Optional(g.Seq(g.Str("when"), g.Field("guard", expr))),
		g.Str("="), g.Field("body", g.Sym("_block")),
	))
	gr.Define("_operator", g.Choice(
		g.Str("+"), g.Str("-"), g.Str("*"), g.Str("/"), g.Str("%"), g.Str("**"),
		g.Str("=="), g.Str("!="), g.Str("<"), g.Str("<="), g.Str(">"), g.Str(">="),
		g.Str(".."), g.Str("|"), g.Str("&"), g.Str("^"), g.Str("<<"), g.Str(">>"),
	))

	gr.Define("decorator", g.Seq(g.Field("name", g.Sym("atom")), g.Optional(g.Field("arguments", g.Sym("argument_list")))))
	gr.Define("decorated_statement", g.Seq(
		g.Repeat1(g.Seq(g.Sym("decorator"), g.Sym("_newline"))),
		g.Choice(g.Sym("fun_decl"), g.Sym("op_decl"), g.Seq(g.Sym("var_decl"), g.Sym("_newline"))),
	))

	gr.Define("if_stmt", g.Seq(
		g.Str("if"), g.Field("condition", expr), g.Str(":"), g.Field("consequence", g.Sym("_block")),
		g.Repeat(g.Field("alternative", g.Sym("elif_clause"))),
		g.Optional(g.Field("alternative", g.Sym("else_clause"))),
	))
	gr.Define("elif_clause", g.Seq(g.Str("elif"), g.Field("condition", expr), g.Str(":"), g.Field("body", g.Sym("_block"))))
	gr.Define("else_clause", g.Seq(g.Str("else"), g.Str(":"), g.Field("body", g.Sym("_block"))))
	gr.Define("while_stmt", g.Seq(g.Str("while"), g.Field("condition", expr), g.Str(":"), g.Field("body", g.Sym("_block"))))
	gr.Define("loop_stmt", g.Seq(g.Str("loop"), g.Str(":"), g.Field("body", g.Sym("_block"))))
	gr.Define("for_stmt", g.Seq(
		g.Choice(g.Str("for"), g.Str("efor")), g.Field("pattern", g.Sym("_pattern_list")), g.Str("in"),
		g.Field("iter", expr), g.Str(":"), g.Field("body", g.Sym("_block")),
	))
	gr.Define("if_expression", g.Seq(
		g.Str("if"), g.Field("condition", expr), g.Str(":"), g.Field("consequence", g.Choice(g.Sym("_block"), g.Sym("value_expression"))),
		g.Repeat(g.Seq(g.Str("elif"), expr, g.Str(":"), g.Field("body", g.Choice(g.Sym("_block"), g.Sym("value_expression"))))),
		g.Optional(g.Seq(g.Str("else"), g.Str(":"), g.Field("alternative", g.Choice(g.Sym("_block"), g.Sym("value_expression"))))),
	))
	gr.Define("match_expression", g.Seq(
		g.Str("match"), g.Field("subject", expr), g.Repeat(g.Seq(g.Str(","), g.Field("subject", expr))),
		g.Str(":"), g.Sym("_newline"), g.Sym("_indent"), g.Repeat1(g.Sym("match_value_arm")), g.Sym("_dedent"),
	))
	gr.Define("match_value_arm", g.Seq(
		g.Field("pattern", g.Sym("_pattern_list")),
		g.Optional(g.Seq(g.Str("when"), g.Field("guard", expr))),
		g.Str("=>"),
		g.Choice(g.Sym("_block"), g.Seq(g.Sym("value_expression"), g.Sym("_newline"))),
	))
	gr.Define("loop_expression", g.Choice(
		g.Seq(g.Str("loop"), g.Str(":"), g.Field("body", g.Sym("_block"))),
		g.Seq(g.Str("while"), g.Field("condition", expr), g.Str(":"), g.Field("body", g.Sym("_block"))),
		g.Seq(g.Choice(g.Str("for"), g.Str("efor")), g.Field("pattern", g.Sym("_pattern_list")), g.Str("in"), g.Field("iter", expr), g.Str(":"), g.Field("body", g.Sym("_block"))),
	))
	gr.Define("handle_clause", g.Seq(
		g.Field("operation", g.Sym("identifier")), g.Field("parameters", g.Sym("parameter_list")),
		g.Optional(g.Seq(g.Str("when"), g.Field("guard", expr))),
		g.Str("=>"),
		g.Choice(g.Sym("_block"), g.Seq(expr, g.Sym("_newline"))),
	))
	gr.Define("handle_expression", g.Seq(
		g.Str("handle"), g.Field("effect", g.Sym("identifier")), g.Str(":"),
		g.Sym("_newline"), g.Sym("_indent"), g.Repeat1(g.Sym("handle_clause")), g.Sym("_dedent"),
		g.Str("do"), g.Str(":"), g.Field("body", g.Choice(g.Sym("_block"), expr)),
	))
	gr.Define("value_expression", g.Choice(g.Sym("if_expression"), g.Sym("match_expression"), g.Sym("loop_expression"), expr))

	gr.Define("match_stmt", g.Seq(
		g.Str("match"), g.Field("subject", expr), g.Repeat(g.Seq(g.Str(","), g.Field("subject", expr))),
		g.Str(":"), g.Sym("_newline"), g.Sym("_indent"), g.Repeat1(g.Sym("match_arm")), g.Sym("_dedent"),
	))
	gr.Define("match_arm", g.Seq(
		g.Field("pattern", g.Sym("_pattern_list")),
		g.Optional(g.Seq(g.Str("when"), g.Field("guard", expr))),
		g.Str("=>"),
		g.Choice(
			g.Seq(g.Sym("_newline"), g.Sym("_indent"), g.Repeat1(g.Sym("_statement")), g.Sym("_dedent")),
			g.Seq(g.Sym("_simple_statement"), g.Sym("_newline")),
			g.Sym("_compound_statement"),
		),
	))

	gr.Define("labeled_block", g.Seq(g.Field("name", g.Sym("identifier")), g.Str(":"), g.Field("body", g.Sym("_block"))))

	// ---- parameters, patterns and types ----
	gr.Define("parameter_list", g.Seq(g.Str("("), g.Optional(commaList(g.Sym("_param"))), g.Str(")")))
	gr.Define("_param", g.Choice(
		g.Seq(g.Field("pattern", g.Sym("pattern")), g.Optional(g.Seq(g.Str(":"), g.Field("type", g.Sym("_type")))), g.Optional(g.Seq(g.Str("\\\\"), g.Field("default", expr)))),
		g.Seq(g.Str("*"), g.Field("name", g.Sym("identifier")), g.Optional(g.Seq(g.Str(":"), g.Field("type", g.Sym("_type"))))),
		g.Seq(g.Str("**"), g.Field("name", g.Sym("identifier")), g.Optional(g.Seq(g.Str(":"), g.Field("type", g.Sym("_type"))))),
	))
	// A closure parameter ends at the closing bar, so its type cannot contain
	// a top-level union: write (Int|Str) there.
	gr.Define("_closure_param_list", commaList(g.Sym("_closure_param")))
	gr.Define("_closure_param", g.Choice(
		g.Seq(g.Field("pattern", g.Sym("pattern")), g.Optional(g.Seq(g.Str(":"), g.Field("type", g.Sym("_type_term"))))),
		g.Seq(g.Str("*"), g.Field("name", g.Sym("identifier")), g.Optional(g.Seq(g.Str(":"), g.Field("type", g.Sym("_type_term"))))),
		g.Seq(g.Str("**"), g.Field("name", g.Sym("identifier")), g.Optional(g.Seq(g.Str(":"), g.Field("type", g.Sym("_type_term"))))),
	))
	// A pattern is one of a fixed set of forms, never a binary or unary
	// expression, so "for x in y" and closure parameters do not compete with
	// the operators. Nested elements are expressions and are validated when
	// the tree is converted.
	gr.Define("pattern", g.Choice(
		g.Sym("identifier"), g.Sym("private_identifier"), g.Sym("atom"), g.Sym("number"), g.Sym("boolean"),
		g.Sym("string"), g.Sym("multiline_string"), g.Sym("raw_string"),
		g.Sym("list_pattern"), g.Sym("string_prefix_pattern"), g.Sym("tuple_expression"), g.Sym("parenthesized_expression"),
		g.Sym("pattern_map"), g.Sym("pattern_typed_map"), g.Sym("call_expression"),
		g.Sym("signed_number_pattern"), g.Sym("pin_expression"),
	))
	gr.Define("list_pattern", g.Seq(
		g.Str("["),
		g.Optional(g.Seq(
			g.Sym("pattern"), g.Repeat(g.Seq(g.Str(","), g.Sym("pattern"))),
			g.Optional(g.Seq(g.Str("|"), g.Sym("pattern"))),
		)),
		g.Str("]"),
	))
	gr.Define("string_prefix_pattern", g.Seq(
		g.Choice(g.Sym("string"), g.Sym("multiline_string"), g.Sym("raw_string")),
		g.Choice(g.Str("<>"), g.Str("+"), g.Str("..")),
		g.Field("rest", g.Sym("pattern")),
	))
	patternMapEntries := func() *g.Rule { return g.Optional(commaList(g.Sym("pattern_map_entry"))) }
	gr.Define("pattern_map", g.Seq(g.Str("{"), patternMapEntries(), g.Str("}")))
	gr.Define("pattern_typed_map", g.Seq(
		g.Field("type", g.Sym("identifier")), g.ImmToken(g.Seq(g.Str("%"), g.Str("{"))), patternMapEntries(), g.Str("}"),
	))
	gr.Define("pattern_map_entry", g.Choice(
		g.Seq(g.Field("key", g.Sym("_pattern_map_key")), g.Str(":"), g.Field("value", g.Sym("pattern"))),
		g.Field("key", g.Sym("atom")),
	))
	gr.Define("_pattern_map_key", g.Choice(g.Seq(g.Str("["), g.Field("key", expr), g.Str("]")), g.Field("key", expr)))
	gr.Define("signed_number_pattern", g.Seq(g.Choice(g.Str("-"), g.Str("+")), g.Field("value", g.Sym("number"))))
	gr.Define("pin_expression", g.Seq(g.Str("^"), g.Field("name", g.Sym("identifier"))))
	gr.Define("_pattern_list", g.Seq(g.Sym("pattern"), g.Repeat(g.Seq(g.Str(","), g.Sym("pattern")))))

	gr.Define("_type", g.Seq(g.Sym("_type_term"), g.Repeat(g.Seq(g.Str("|"), g.Sym("_type_term")))))
	// Apostrophes introduce arguments; parentheses group compound arguments.
	gr.Define("_type_term", g.Seq(
		g.Choice(g.Sym("identifier"), g.Sym("type_var")),
		g.Repeat(g.Choice(g.Sym("type_var"), g.Seq(g.Str("'"), g.Str("("), g.Sym("_type"), g.Str(")")))),
		g.Optional(g.Sym("map_requirements")), g.Optional(g.Str("?")),
	))
	keyType := g.Choice(g.Sym("atom"), g.Sym("string"), g.Sym("type_var"))
	gr.Define("map_requirements", g.Seq(g.Str("%"), g.Str("{"), keyType, g.Repeat(g.Seq(g.Str(","), keyType)), g.Str("}")))

	// ---- expressions ----
	binary := func(prec int, ops ...*g.Rule) []*g.Rule {
		rules := make([]*g.Rule, 0, len(ops))
		for _, op := range ops {
			rules = append(rules, g.PrecLeft(prec, g.Seq(g.Field("left", expr), g.Field("operator", op), g.Field("right", expr))))
		}
		return rules
	}
	gr.Define("binary_expression", g.Choice(
		g.Choice(binary(1, g.Str("or"), g.Str("||"))...),
		g.Choice(binary(2, g.Str("and"), g.Str("&&"))...),
		g.Choice(binary(4,
			g.Str("=="), g.Str("!="), g.Str("<"), g.Str("<="), g.Str(">"), g.Str(">="),
			g.Str("in"), g.Str("is"), g.Seq(g.Str("not"), g.Str("in")), g.Seq(g.Str("is"), g.Str("not")),
		)...),
		g.Choice(binary(5, g.Str("|"))...),
		g.Choice(binary(6, g.Str("^"))...),
		g.Choice(binary(7, g.Str("&"))...),
		g.Choice(binary(8, g.Str("<<"), g.Str(">>"))...),
		g.Choice(binary(9, g.Str("+"), g.Str("-"), g.Str(".."))...),
		g.Choice(binary(10, g.Str("*"), g.Str("/"), g.Str("%"))...),
		g.PrecRight(12, g.Seq(g.Field("left", expr), g.Field("operator", g.Str("**")), g.Field("right", expr))),
	))
	gr.Define("unary_expression", g.Prec(11, g.Seq(
		g.Field("operator", g.Choice(g.Str("-"), g.Str("+"), g.Str("!"))),
		g.Field("operand", expr),
	)))
	// not binds looser than comparisons and arithmetic but tighter than and
	// and or, the way the handwritten reference parser does.
	gr.Define("not_expression", g.Prec(3, g.Seq(
		g.Field("operator", g.Str("not")),
		g.Field("operand", expr),
	)))
	gr.Define("call_expression", g.PrecLeft(14, g.Seq(g.Field("function", expr), g.Field("arguments", g.Sym("argument_list")))))
	gr.Define("index_expression", g.PrecLeft(14, g.Seq(g.Field("object", expr), g.Str("["), g.Field("index", expr), g.Str("]"))))
	gr.Define("dot_call_expression", g.PrecLeft(14, g.Seq(
		g.Field("object", expr), g.Str("."), g.Field("name", g.Sym("identifier")), g.Field("arguments", g.Sym("argument_list")),
	)))
	gr.Define("field_expression", g.PrecLeft(14, g.Seq(g.Field("object", expr), g.Str("."), g.Field("name", g.Sym("identifier")))))
	gr.Define("propagate_expression", g.PrecLeft(14, g.Seq(g.Field("value", expr), g.Str("?"))))
	gr.Define("receive_expression", g.Prec(13, g.Seq(g.Str("<-"), g.Field("channel", expr))))
	gr.Define("spawn_expression", g.Prec(13, g.Seq(
		g.Str("spawn"), g.Field("actor", expr),
		g.Optional(g.Seq(g.Str("as"), g.Field("name", g.Sym("atom")))),
	)))

	gr.Define("_expression", g.Choice(
		g.Sym("binary_expression"),
		g.Sym("unary_expression"),
		g.Sym("not_expression"),
		g.Sym("call_expression"),
		g.Sym("index_expression"),
		g.Sym("dot_call_expression"),
		g.Sym("field_expression"),
		g.Sym("propagate_expression"),
		g.Sym("receive_expression"),
		g.Sym("spawn_expression"),
		g.Sym("identifier"),
		g.Sym("private_identifier"),
		g.Sym("atom"),
		g.Sym("number"),
		g.Sym("boolean"),
		g.Sym("string"),
		g.Sym("multiline_string"),
		g.Sym("raw_string"),
		g.Sym("list"),
		g.Sym("tuple_expression"),
		g.Sym("parenthesized_expression"),
		g.Sym("map"),
		g.Sym("typed_map"),
		g.Sym("closure"),
	))

	gr.Define("argument_list", g.Seq(g.Str("("), g.Optional(commaList(g.Sym("_argument"))), g.Str(")")))
	gr.Define("_argument", g.Choice(
		g.Seq(g.Str("*"), g.Field("value", g.Sym("value_expression"))),
		g.Seq(g.Str("**"), g.Field("value", g.Sym("value_expression"))),
		g.Seq(g.Field("name", g.Sym("identifier")), g.Str("="), g.Field("value", g.Sym("value_expression"))),
		g.Field("value", g.Sym("value_expression")),
	))

	gr.Define("list", g.Seq(g.Str("["), g.Optional(commaList(g.Sym("value_expression"))), g.Str("]")))
	gr.Define("tuple_expression", g.Seq(
		g.Str("("),
		g.Optional(g.Seq(g.Sym("value_expression"), g.Repeat1(g.Seq(g.Str(","), g.Sym("value_expression"))), g.Optional(g.Str(",")))),
		g.Str(")"),
	))
	gr.Define("parenthesized_expression", g.Seq(g.Str("("), g.Field("value", g.Sym("value_expression")), g.Str(")")))

	mapEntries := func() *g.Rule { return g.Optional(commaList(g.Sym("map_entry"))) }
	gr.Define("map", g.Seq(g.Str("{"), mapEntries(), g.Str("}")))
	// Type%{...} starts with one immediate token, so it never competes with
	// the modulo operator: "a % b" and "a %{...}" are different tokens.
	gr.Define("typed_map", g.Seq(
		g.Field("type", g.Sym("identifier")), g.ImmToken(g.Seq(g.Str("%"), g.Str("{"))), mapEntries(), g.Str("}"),
	))
	gr.Define("map_entry", g.Choice(
		g.Seq(g.Field("key", g.Sym("_map_key")), g.Str(":"), g.Field("value", g.Sym("value_expression"))),
		g.Field("key", g.Sym("atom")),
	))
	gr.Define("_map_key", g.Choice(g.Seq(g.Str("["), g.Field("key", expr), g.Str("]")), g.Field("key", expr)))

	gr.Define("closure", g.Seq(
		g.Str("|"), g.Optional(g.Sym("_closure_param_list")), g.Str("|"),
		g.Str("{"), g.Optional(g.Sym("_closure_body")), g.Str("}"),
	))
	gr.Define("_closure_body", g.Seq(
		g.Repeat(g.Seq(g.Sym("_closure_stmt"), g.Str(";"))),
		g.Optional(g.Sym("_closure_stmt")),
		g.Optional(g.Str(";")),
	))
	gr.Define("_closure_stmt", g.Choice(
		g.Seq(g.Repeat1(g.Sym("decorator")), g.Sym("var_decl")),
		g.Sym("var_decl"),
		g.Sym("typed_var_decl"),
		g.Sym("assignment"),
		g.Sym("return_stmt"),
		g.Sym("yield_stmt"),
		g.Sym("send_stmt"),
		g.Sym("if_expression"),
		g.Sym("match_expression"),
		g.Sym("loop_expression"),
		g.Sym("expr_stmt"),
	))

	// ---- strings ----
	gr.Define("string", g.Seq(
		g.Str(`"`), g.Repeat(g.Choice(g.Sym("string_content"), g.Sym("interpolation"))), g.ImmToken(g.Str(`"`)),
	))
	gr.Define("multiline_string", g.Seq(
		g.Str(`"""`), g.Repeat(g.Choice(g.Sym("string_content"), g.Sym("interpolation"))), g.ImmToken(g.Str(`"""`)),
	))
	gr.Define("interpolation", g.Seq(g.Str("{"), g.Field("value", expr), g.Str("}")))

	return gr
}
