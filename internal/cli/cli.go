// Package cli shares option definitions between Simp's parser and help pages.
package cli

import (
	"flag"
	"fmt"
	"io"
	"strconv"
	"strings"
)

type option struct{ short, long, value, description string }
type command struct {
	name, usage, description string
	options                  []option
	examples                 []string
}

var compileOptions = []option{
	{"o", "output", "PATH", "Write to PATH. Use - for Lua on stdout."},
	{"n", "native", "", "Build a native executable with clx."},
	{"r", "release", "", "Use the optimized release profile."},
	{"p", "profile", "NAME", "Select debug (default) or release."},
	{"t", "target", "TARGET", "Select luajit, lua5.4, lua5.5 or the native host."},
	{"s", "strict", "", "Stop on compilation errors (default)."},
	{"d", "defer-errors", "", "Raise errors when affected code runs."},
	{"u", "stub-unused", "", "Replace unreachable functions with panic stubs."},
}
var locked = option{"l", "locked", "", "Require an up-to-date simp.lock."}
var help = option{"h", "help", "", "Show this help page."}
var commands = []command{
	{"", "[options] <file.simp|project>", "Compile Simp to Lua or a native executable.", compileOptions,
		[]string{"simp -o hello.lua hello.simp", "simp build --native --release", "simp help build"}},
	{"build", "[options] [directory]", "Build a project in the current or specified directory.",
		append([]option{{"b", "bundle", "", "Bundle Lua and its dependencies into one file."}, locked}, compileOptions...),
		[]string{"simp build", "simp build -b -o app.lua", "simp build -n -r", "simp build -d --target lua5.5"}},
	{"check", "[options] [file|project]", "Check sources without generating code.",
		[]option{{"j", "json", "", "Write diagnostics as JSON."}}, []string{"simp check", "simp check -j src/main.simp"}},
	{"serve", "[options]", "Start the language server over standard I/O.",
		[]option{{"", "stdio", "", "Use standard input and output (default)."}}, []string{"simp serve --stdio"}},
	{"init", "<module>", "Create a simp.toml manifest.", nil, []string{"simp init github.com/example/hello"}},
	{"add", "[options] [alias] <repo@version>", "Add a versioned dependency.", []option{
		{"k", "kind", "KIND", "Select simp (default), lua or c."},
		{"e", "entry", "FILE", "Set the entry file relative to the repository."},
		{"c", "cdef", "DECL", "Supply C declarations instead of scanning the entry."},
	}, []string{"simp add github.com/example/tools@v1.0.0"}},
	{"sync", "[options]", "Resolve dependencies and update simp.lock.", []option{locked}, []string{"simp sync --locked"}},
	{"tidy", "", "Remove unused dependencies.", nil, nil},
	{"vendor", "", "Copy locked dependencies into vendor/.", nil, nil},
}

func lookup(name string) *command {
	for i := range commands {
		if commands[i].name == name {
			return &commands[i]
		}
	}
	return nil
}

type Options struct {
	Args   []string
	values map[string]string
}

func (o Options) Get(name string) string { return o.values[name] }
func (o Options) Bool(name string) bool  { return o.Get(name) == "true" }

// Parse distinguishes -x from --long; Go's flag parser accepts both spellings
// for every flag. A lone dash is a value and -- ends option processing.
func Parse(name string, args []string, stdout io.Writer) (Options, error) {
	o := Options{values: map[string]string{}}
	cmd := lookup(name)
	if cmd == nil {
		return o, fmt.Errorf("unknown command %q", name)
	}
	opts := cmd.flags()
	for i := 0; i < len(args); i++ {
		arg := args[i]
		if arg == "--" {
			o.Args = append(o.Args, args[i+1:]...)
			break
		}
		if arg == "-" || !strings.HasPrefix(arg, "-") {
			o.Args = append(o.Args, arg)
			continue
		}
		key, value, hasValue := strings.Cut(arg, "=")
		var found *option
		for j, f := range opts {
			if key == "--"+f.long || f.short != "" && key == "-"+f.short {
				found = &opts[j]
				break
			}
			if key == "-"+f.long {
				return o, fmt.Errorf("use --%s instead of %s", f.long, key)
			}
			if f.short != "" && key == "--"+f.short {
				return o, fmt.Errorf("use -%s or --%s", f.short, f.long)
			}
		}
		if found == nil {
			return o, fmt.Errorf("unknown option %q; see '%s --help'", key, cmd.invocation())
		}
		if found.long == "help" && !hasValue {
			return o, Help(stdout, name)
		}
		if found.value == "" {
			if hasValue {
				b, err := strconv.ParseBool(value)
				if err != nil || found.long == "help" {
					return o, fmt.Errorf("invalid value for %s: %q", key, value)
				}
				value = strconv.FormatBool(b)
			} else {
				value = "true"
			}
		} else if !hasValue {
			i++
			if i == len(args) || strings.HasPrefix(args[i], "-") && args[i] != "-" {
				return o, fmt.Errorf("%s requires %s", key, found.value)
			}
			value = args[i]
		}
		o.values[found.long] = value
	}
	return o, nil
}

func (c *command) flags() []option    { return append(c.options[:len(c.options):len(c.options)], help) }
func (c *command) invocation() string { return strings.TrimSpace("simp " + c.name) }

// Help returns ErrHelp so no command runs after printing its page.
func Help(w io.Writer, name string) error {
	cmd := lookup(name)
	if cmd == nil {
		return fmt.Errorf("unknown command %q; see 'simp --help'", name)
	}
	render(w, cmd)
	return flag.ErrHelp
}
