package build

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"simp/internal/packages"
	"simp/internal/syntax"
)

// LoadSource accepts a file or a project directory. src/lib.simp is a
// prelude for src/main.simp, or the entry itself in a library-only project.
// File imports are root-relative: use Foo.Bar and use Foo.{Bar,Baz} both
// load Foo.simp (fallback Foo/mod.simp). Compile resolves the remaining
// path, including nested inline modules. No package search or macro expansion.
func LoadSource(path string) (string, error) { return LoadWithImports(path, packages.Manifest{}) }
func LoadWithImports(path string, m packages.Manifest) (string, error) {
	return (*sourceMap)(nil).load(path, m)
}

func (origins *sourceMap) load(path string, m packages.Manifest) (string, error) {
	info, err := os.Stat(path)
	if err != nil {
		return "", err
	}
	if info.IsDir() {
		path = filepath.Join(path, "src", "main.simp")
		if _, err := os.Stat(path); os.IsNotExist(err) {
			path = filepath.Join(filepath.Dir(path), "lib.simp")
		}
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	dir := filepath.Dir(path)
	src := string(data)
	libPath := filepath.Join(dir, "lib.simp")
	var libText string
	var hasLib bool
	if filepath.Base(dir) == "src" && filepath.Base(path) == "main.simp" {
		lib, err := os.ReadFile(libPath)
		if err == nil {
			libText, hasLib = string(lib), true
			src = libText + "\n" + src
		} else if !os.IsNotExist(err) {
			return "", err
		}
	}
	// useDecl supplies FunTools directly from the runtime.
	l := sourceLoader{dir: dir, loaded: map[string]bool{"FunTools": true}, origins: origins}
	if hasLib {
		l.rootLib = libText
		l.mainOffset = len(libText) + 1
	}
	for name := range m.Dependencies {
		l.loaded[name] = true
	}
	for name := range m.External {
		l.loaded[name] = true
	}
	if err := l.visit(path, src, nil); err != nil {
		return "", err
	}
	if hasLib {
		origins.appendFile(libPath, libText)
	}
	origins.appendFile(path, src[l.mainOffset:])
	return l.prefix.String() + src, nil
}

type sourceLoader struct {
	dir        string
	loaded     map[string]bool
	prefix     strings.Builder
	origins    *sourceMap
	rootLib    string
	mainOffset int
}

func (l *sourceLoader) visit(path, src string, stack []string) error {
	mask, err := syntax.MaskedSource(src)
	if err != nil {
		if len(stack) == 0 && l.mainOffset > 0 {
			if _, libErr := syntax.MaskedSource(l.rootLib); libErr != nil {
				return lexicalError(filepath.Join(l.dir, "lib.simp"), l.rootLib, libErr)
			}
			src = src[l.mainOffset:]
		}
		return lexicalError(path, src, err)
	}
	lines := syntax.ModuleLine.FindAllStringSubmatch(mask, -1)
	inline := make(map[string]bool)
	for _, line := range lines {
		if line[1] == "mod" {
			inline[line[2]] = true
			if len(stack) == 0 {
				l.loaded[line[2]] = true
			}
		}
	}
	for _, line := range lines {
		name := line[2]
		if line[1] != "use" || inline[name] || l.loaded[name] {
			continue
		}
		if i := slices.Index(stack, name); i >= 0 {
			return fmt.Errorf("import cycle: %s", strings.Join(append(stack[i:], name), " -> "))
		}
		file := filepath.Join(l.dir, name+".simp")
		body, err := os.ReadFile(file)
		if os.IsNotExist(err) {
			alt := filepath.Join(l.dir, name, "mod.simp")
			if b, e := os.ReadFile(alt); !os.IsNotExist(e) {
				file, body, err = alt, b, e
			}
		}
		if err != nil {
			return fmt.Errorf("%s: use %s: not declared in this package or missing local module: %w", path, name, err)
		}
		if err := l.visit(file, string(body), append(stack, name)); err != nil {
			return err
		}
		l.loaded[name] = true
	}
	if len(stack) != 0 {
		l.origins.appendModule(path, src, mask)
		fmt.Fprintf(&l.prefix, "mod %s:\n", stack[len(stack)-1])
		// syntax.MaskedSource hides newlines inside literals, so indentation never
		// changes the contents of a multiline string.
		start := 0
		for i, c := range mask {
			if c == '\n' {
				l.prefix.WriteString("    " + src[start:i+1])
				start = i + 1
			}
		}
		if start < len(src) {
			l.prefix.WriteString("    " + src[start:] + "\n")
		}
	}
	return nil
}
