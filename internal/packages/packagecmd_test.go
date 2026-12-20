package packages

import (
	"github.com/pelletier/go-toml/v2"
	"os"
	"path/filepath"
	"testing"

	"simp/internal/testutil"
)

func TestPackageCommandManifest(t *testing.T) {
	dir := testutil.Fixture(t, map[string]string{"src/main.simp": "pub use MyLib.foo\nx := `use Other.foo`\n", "vendor/lib.simp": "use Other.foo"})
	run := func(args ...string) error { return Command(t.Context(), dir, args) }
	for _, args := range [][]string{{"init", "github.com/example/app"}, {"add", "https://github.com/example/my-lib@v1.2.3"}, {"add", "Other", "github.com/example/tools@v2.0.0"}} {
		if err := run(args...); err != nil {
			t.Fatal(err)
		}
	}
	for _, args := range [][]string{{"init", "github.com/example/new"}, {"add", "bad", "github.com/example/lib@v1.0.0"}, {"add", "github.com/example/lib@latest"}, {"sync", "--bad"}, {"tidy", "extra"}} {
		if run(args...) == nil {
			t.Errorf("accepted %v", args)
		}
	}
	m, err := ReadManifest(dir)
	if err != nil || len(m.Dependencies) != 2 || m.Module != "github.com/example/app" {
		t.Fatalf("before tidy: %+v %v", m, err)
	}
	if err := run("tidy"); err != nil {
		t.Fatal(err)
	}
	m, err = ReadManifest(dir)
	if err != nil || len(m.Dependencies) != 1 || m.Dependencies["MyLib"] != (Dependency{Git: "github.com/example/my-lib", Version: "v1.2.3"}) {
		t.Fatalf("after tidy: %+v %v", m, err)
	}
}

func TestPackageCommandAddForeign(t *testing.T) {
	dir := t.TempDir()
	run := func(args ...string) error { return Command(t.Context(), dir, args) }
	const repo = "https://host/owner/name.git"
	const decl = "int add(int,int);"
	for _, args := range [][]string{
		{"init", "github.com/example/app"},
		{"add", "--kind", "lua", "--entry", "src/foo.lua", "Alias", repo + "@v1.0.0"},
		{"add", "--kind", "c", "--entry", "bar.c", "Scanned", "https://host/owner/scanned.git@v1.0.0"},
		{"add", "--kind", "c", "--entry", "foo.c", "--cdef", decl, "Native", "https://github.com/example/native.git@v1.2.3"},
	} {
		if err := run(args...); err != nil {
			t.Fatalf("%v: %v", args, err)
		}
	}
	m, err := ReadManifest(dir)
	if err != nil {
		t.Fatal(err)
	}
	for alias, want := range map[string]Dependency{
		"Alias":   {Git: "https://host/owner/name", Version: "v1.0.0", Kind: "lua", Entry: "src/foo.lua"},
		"Scanned": {Git: "https://host/owner/scanned", Version: "v1.0.0", Kind: "c", Entry: "bar.c"},
		"Native":  {Git: "github.com/example/native", Version: "v1.2.3", Kind: "c", Entry: "foo.c", CDef: decl},
	} {
		if got := m.Dependencies[alias]; got != want {
			t.Errorf("%s: got %+v, want %+v", alias, got, want)
		}
	}
	path := filepath.Join(dir, "simp.toml")
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{
		{"add", "--unknown", repo + "@v1.0.0"},
		{"add", "--entry"},
		{"add", "--kind", "invalid", repo + "@v1.0.0"},
		{"add", "--kind", "c", "--entry", "foo.c", "--cdef", "int f(int)", repo + "@v1.0.0"},
		{"add", "--kind", "lua", "--entry", "foo.lua", "--cdef", decl, repo + "@v1.0.0"},
		{"add", "--kind", "lua", "--entry", "../foo.lua", repo + "@v1.0.0"},
	} {
		if run(args...) == nil {
			t.Errorf("accepted %v", args)
		}
	}
	if after, err := os.ReadFile(path); err != nil || string(after) != string(before) {
		t.Fatalf("invalid add changed manifest: %v", err)
	}
}

func TestPackageCommandSync(t *testing.T) {
	dir := t.TempDir()
	for _, args := range [][]string{{"init", "github.com/example/app"}, {"sync"}, {"sync", "--locked"}} {
		if err := Command(t.Context(), dir, args); err != nil {
			t.Fatalf("%v: %v", args, err)
		}
	}
	if _, err := os.Stat(filepath.Join(dir, "simp.lock")); err != nil {
		t.Fatal(err)
	}
}

func TestPackageCommandVendor(t *testing.T) {
	dir := t.TempDir()
	src := testutil.Fixture(t, map[string]string{"src/lib.simp": "hello", ".git/config": "private"})
	repo := "file://" + src
	g := &Graph{Dirs: map[string]string{repo: src}, Versions: map[string]string{repo: "v1.0.0"}}
	if err := vendorPackages(t.Context(), dir, g); err != nil {
		t.Fatal(err)
	}
	if err := vendorPackages(t.Context(), dir, g); err == nil {
		t.Fatal("overwrote vendor")
	}
	data, err := os.ReadFile(filepath.Join(dir, "vendor", "index.toml"))
	if err != nil {
		t.Fatal(err)
	}
	var index struct {
		Packages map[string]vendorSnapshot `toml:"packages"`
	}
	if err := toml.Unmarshal(data, &index); err != nil {
		t.Fatal(err)
	}
	snap := index.Packages[repo]
	if snap.Version != "v1.0.0" || len(snap.Files) != 1 || len(snap.Files["src/lib.simp"]) != 64 {
		t.Fatalf("bad snapshot: %+v", snap)
	}
	b, err := os.ReadFile(filepath.Join(dir, "vendor", snap.Dir, "src/lib.simp"))
	if err != nil || string(b) != "hello" {
		t.Fatalf("snapshot: %s %v", b, err)
	}
}
