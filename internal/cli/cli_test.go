package cli

import (
	"bytes"
	"flag"
	"io"
	"strings"
	"testing"
)

func TestHelpAndAliases(t *testing.T) {
	for _, c := range commands {
		var page bytes.Buffer
		if _, err := Parse(c.name, []string{"-h"}, &page); err != flag.ErrHelp || strings.Contains(page.String(), "\x1b") {
			t.Fatalf("%s: %v, %q", c.name, err, page.String())
		}
		for _, f := range c.options {
			keys := []string{"--" + f.long}
			if f.short != "" {
				keys = append(keys, "-"+f.short)
			}
			for _, key := range keys {
				args, want := []string{key}, "true"
				if f.value != "" {
					args, want = append(args, "value"), "value"
				}
				got, err := Parse(c.name, args, io.Discard)
				if err != nil || got.Get(f.long) != want || !strings.Contains(page.String(), key) {
					t.Errorf("%s %s: %v %v", c.name, key, got, err)
				}
			}
		}
	}
}

func TestOptionSpelling(t *testing.T) {
	for _, bad := range []string{"-defer-errors", "--d", "--output", "--unknown"} {
		if _, err := Parse("build", []string{bad}, io.Discard); err == nil {
			t.Errorf("accepted %s", bad)
		}
	}
	o, err := Parse("", []string{"-d", "--output=-", "--", "-file.simp"}, io.Discard)
	if err != nil || !o.Bool("defer-errors") || o.Get("output") != "-" || len(o.Args) != 1 || o.Args[0] != "-file.simp" {
		t.Fatal(o, err)
	}
}
