package grammar

import (
	"fmt"
	"sync"

	ts "github.com/odvcencio/gotreesitter"
	g "github.com/odvcencio/gotreesitter/grammargen"
)

var language = sync.OnceValue(func() *ts.Language {
	lang, err := g.GenerateLanguage(Grammar())
	if err != nil {
		panic("grammar: " + err.Error())
	}
	lang.ExternalScanner = NewScanner(lang)
	return lang
})

// Language returns the generated Simp language with its scanner attached.
func Language() *ts.Language { return language() }

// NewParser returns a parser for the Simp language.
func NewParser() *ts.Parser { return ts.NewParser(Language()) }

// Parse returns the syntax tree of src. The caller must release the tree.
func Parse(src []byte) (*ts.Tree, error) {
	tree, err := NewParser().Parse(src)
	if err != nil {
		return nil, fmt.Errorf("parse: %w", err)
	}
	return tree, nil
}
