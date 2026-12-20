package build

import (
	"bytes"
	"context"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// examplesDir is the repository's examples tree, which lives above this package.
const examplesDir = "../../examples"

// Project sources include library modules that are not standalone programs.
func TestExamples(t *testing.T) {
	native := os.Getenv("CLX") != ""
	// Each clx invocation starts a C++ compiler. Bound peak memory even on large hosts.
	slots := make(chan struct{}, 4)
	count := 0
	err := filepath.WalkDir(examplesDir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		project := d.IsDir() && filepath.Dir(path) == filepath.Join(examplesDir, "projects")
		if !project && (d.IsDir() || filepath.Ext(path) != ".simp") {
			return nil
		}
		count++
		name := strings.TrimSuffix(path, ".simp")
		expected := name + ".stdout"
		if project {
			expected = filepath.Join(path, "expected.stdout")
		}
		t.Run(strings.TrimPrefix(filepath.ToSlash(name), examplesDir+"/"), func(t *testing.T) {
			t.Parallel()
			slots <- struct{}{}
			defer func() { <-slots }()
			want, err := os.ReadFile(expected)
			if err != nil {
				t.Fatal(err)
			}
			dir := t.TempDir()
			for _, backend := range []string{"luajit", "native"} {
				asBinary := backend == "native"
				if asBinary && !native {
					continue
				}
				t.Run(backend, func(t *testing.T) {
					out := filepath.Join(dir, "main.lua")
					if asBinary {
						out = filepath.Join(dir, "app")
					}
					if project {
						dest := out
						if !asBinary {
							dest = dir
						}
						if err := BuildProject(t.Context(), path, dest, asBinary, asBinary, true); err != nil {
							t.Fatal(err)
						}
					} else if err := BuildFile(path, out, asBinary); err != nil {
						t.Fatal(err)
					}
					ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
					defer cancel()
					cmd := exec.CommandContext(ctx, "luajit", out)
					if asBinary {
						cmd = exec.CommandContext(ctx, out)
					}
					cmd.Dir = dir
					var stderr bytes.Buffer
					cmd.Stderr = &stderr
					got, err := cmd.Output()
					if err != nil {
						t.Fatalf("%s: %v\n%s", cmd, err, stderr.String())
					}
					if !bytes.Equal(got, want) {
						t.Fatalf("stdout = %q, want %q (%s)", got, want, expected)
					}
				})
			}
		})
		if project {
			return filepath.SkipDir
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if count == 0 {
		t.Fatal("no examples discovered")
	}
}
