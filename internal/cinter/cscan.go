package cinter

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
)

const cSystemHeaders = `#include <stdlib.h>
#include <math.h>
#include <ctype.h>
#include <time.h>
#include <stdio.h>
#include <string.h>
#include <inttypes.h>
#include <wchar.h>
#include <wctype.h>
`

var cIdentifier = regexp.MustCompile(`^[a-zA-Z_][a-zA-Z_0-9]*$`)

type cLocation struct {
	IncludedFrom *struct{}
	ExpansionLoc *cLocation
}

type cDecl struct {
	Kind, Name, StorageClass, MangledName string
	IsImplicit, Inline, Variadic          bool
	Loc                                   cLocation
	Type                                  struct{ QualType, DesugaredQualType string }
	Inner                                 []struct{ Kind string }
}

func ScanCEntry(entry string) (string, error) {
	if !filepath.IsAbs(entry) {
		return "", fmt.Errorf("C entry must be absolute: %q", entry)
	}
	return scanC(entry, nil)
}

func ScanSystemC(names []string) (string, error) {
	if len(names) == 0 {
		return "", fmt.Errorf("no system C functions requested")
	}
	for _, name := range names {
		if !cIdentifier.MatchString(name) {
			return "", fmt.Errorf("invalid C function name %q", name)
		}
	}
	return scanC("-", names)
}

var systemCAST struct {
	sync.Mutex
	compiler string
	decls    []cDecl
}

func clangDecls(entry string) ([]cDecl, error) {
	clang := os.Getenv("CLANG")
	if clang == "" {
		clang = "clang"
	}
	// Builtins can replace header typedefs with compiler-private type names.
	cmd := exec.Command(clang, "-x", "c", "-fno-builtin", "-Xclang", "-ast-dump=json", "-fsyntax-only", entry)
	if entry == "-" {
		systemCAST.Lock()
		defer systemCAST.Unlock()
		if systemCAST.compiler == cmd.Path && systemCAST.decls != nil {
			return systemCAST.decls, nil
		}
		cmd.Stdin = strings.NewReader(cSystemHeaders)
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	data, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("scan C %s: %w: %s", entry, err, strings.TrimSpace(stderr.String()))
	}
	var ast struct{ Inner []cDecl }
	if err := json.Unmarshal(data, &ast); err != nil {
		return nil, fmt.Errorf("clang AST: %w", err)
	}
	if entry == "-" {
		systemCAST.compiler, systemCAST.decls = cmd.Path, ast.Inner
	}
	return ast.Inner, nil
}

func scanC(entry string, names []string) (string, error) {
	decls, err := clangDecls(entry)
	if err != nil {
		return "", err
	}
	aliases := make(map[string]string)
	internal := make(map[string]bool)
	wanted := make(map[string]bool)
	for _, name := range names {
		wanted[name] = true
	}
	found := make(map[string]string)
	for _, d := range decls {
		if d.Kind == "TypedefDecl" {
			t := d.Type.DesugaredQualType
			if t == "" {
				t = d.Type.QualType
			}
			aliases[d.Name] = t
			continue
		}
		if d.Kind != "FunctionDecl" || d.IsImplicit {
			continue
		}
		// A later definition can inherit internal linkage without spelling static.
		if d.StorageClass == "static" {
			internal[d.Name] = true
		}
		if internal[d.Name] {
			continue
		}
		if entry == "-" {
			if !wanted[d.Name] {
				continue
			}
		} else {
			loc := d.Loc
			if loc.ExpansionLoc != nil {
				loc = *loc.ExpansionLoc
			}
			// Clang elides repeated file names, but not the include stack.
			if loc.IncludedFrom != nil || !cHasBody(d) {
				continue
			}
			names = append(names, d.Name)
		}
		decl, err := cPrototype(d, aliases)
		if err != nil {
			return "", fmt.Errorf("C function %s: %w", d.Name, err)
		}
		if old := found[d.Name]; old != "" && old != decl {
			return "", fmt.Errorf("conflicting C prototypes for %s", d.Name)
		}
		found[d.Name] = decl
	}
	if len(names) == 0 {
		return "", fmt.Errorf("no external C definitions in %s", entry)
	}
	var result []string
	for _, name := range names {
		decl, ok := found[name]
		if !ok {
			return "", fmt.Errorf("unknown system C function %s", name)
		}
		if decl != "" {
			result = append(result, decl)
			found[name] = ""
		}
	}
	return strings.Join(result, " "), nil
}

func cPrototype(d cDecl, aliases map[string]string) (string, error) {
	if d.Variadic {
		return "", fmt.Errorf("variadic functions are unsupported")
	}
	if !cIdentifier.MatchString(d.Name) || (d.MangledName != "" && d.MangledName != d.Name) || (d.Inline && d.StorageClass != "extern") {
		return "", fmt.Errorf("cannot establish external C linkage")
	}
	for _, child := range d.Inner {
		switch child.Kind {
		case "AsmLabelAttr", "VisibilityAttr", "OverloadableAttr", "TargetClonesAttr", "DLLImportAttr":
			return "", fmt.Errorf("unsupported %s", child.Kind)
		}
	}
	// Use the function type, not parameter spellings: old-style definitions
	// can have promoted ABI arguments. Only accept a flat parameter list.
	sig := d.Type.QualType
	ret, args, ok := strings.Cut(sig, "(")
	args, closed := strings.CutSuffix(args, ")")
	if !ok || !closed || strings.ContainsAny(args, "()") || (args == "" && !cHasBody(d)) {
		return "", fmt.Errorf("unsupported signature %q", sig)
	}
	result := cScanType(ret, aliases, false)
	if result == "" {
		return "", fmt.Errorf("unsupported return type %q", strings.TrimSpace(ret))
	}
	var params []string
	if args != "" && args != "void" {
		for _, arg := range strings.Split(args, ",") {
			t := cScanType(arg, aliases, true)
			if t == "" {
				return "", fmt.Errorf("unsupported parameter %q", strings.TrimSpace(arg))
			}
			params = append(params, t)
		}
	}
	if len(params) == 0 {
		params = append(params, "void")
	}
	return result + " " + d.Name + "(" + strings.Join(params, ",") + ");", nil
}

func cHasBody(d cDecl) bool {
	for _, child := range d.Inner {
		if child.Kind == "CompoundStmt" {
			return true
		}
	}
	return false
}

func cScanType(raw string, aliases map[string]string, input bool) string {
	for depth := 0; depth <= len(aliases); depth++ {
		base, suffix, pointer := strings.Cut(raw, "*")
		if pointer {
			if !input {
				return ""
			}
			for _, q := range strings.Fields(suffix) {
				if q != "const" && q != "volatile" && q != "restrict" && q != "__restrict" {
					return ""
				}
			}
			if strings.Join(strings.Fields(base), " ") == "const char" {
				return "const char *"
			}
			return ""
		}
		var words []string
		for _, word := range strings.Fields(base) {
			if word != "const" && word != "volatile" {
				words = append(words, word)
			}
		}
		t := strings.Join(words, " ")
		if scalarAPI(t) != "" || (!input && t == "void") {
			return t
		}
		next, ok := aliases[t]
		if !ok {
			return ""
		}
		raw = next
	}
	return ""
}
