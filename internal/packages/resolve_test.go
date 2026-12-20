package packages

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func putResolveFile(t *testing.T, root, name, text string) {
	t.Helper()
	path := filepath.Join(root, name)
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0644); err != nil {
		t.Fatal(err)
	}
}

func TestResolveRawRepos(t *testing.T) {
	dir := t.TempDir()
	const repo = "https://gitlab.com/Team/LuaKit"
	const root = `module="github.com/x/root"
[replace]
"https://gitlab.com/Team/LuaKit.git"="lua"
"github.com/x/native"="native"
[dependencies]
Lua={git="https://gitlab.com/Team/LuaKit.git",version="v1.0.0",kind="lua",entry="src/lib.lua"}
Native={git="github.com/x/native",version="v1.0.0",kind="c",entry="a.c",cdef="int one(void); int two(int);"}
`
	putResolveFile(t, dir, "simp.toml", root)
	putResolveFile(t, dir, "lua/src/lib.lua", "return {}")
	putResolveFile(t, dir, "native/a.c", "int one(void){return 1;} int two(int x){return x;}")
	for _, locked := range []bool{false, true} {
		g, err := Resolve(t.Context(), dir, locked)
		if err != nil {
			t.Fatal(err)
		}
		if g.Packages[repo].Module != repo || g.Packages["github.com/x/native"].Module != "github.com/x/native" || g.Root.Dependencies["Native"].CDef == "" {
			t.Fatalf("unexpected raw graph: %+v", g)
		}
	}
	for _, extra := range []string{
		`Other={git="https://gitlab.com/Team/LuaKit",version="v1.0.0",kind="lua",entry="missing.lua"}`,
		`Other={git="https://gitlab.com/Team/LuaKit",version="v2.0.0",kind="simp"}`,
		`Other={git="https://gitlab.com/Team/LuaKit",version="v1.0.0",kind="lua",entry="dir.lua"}`,
	} {
		putResolveFile(t, dir, "lua/dir.lua/file", "test")
		putResolveFile(t, dir, "simp.toml", root+extra)
		if _, err := Resolve(t.Context(), dir, false); err == nil {
			t.Errorf("accepted %s", extra)
		}
	}
}

func TestCheckDependency(t *testing.T) {
	for _, d := range []Dependency{{}, {Kind: "simp"}, {Kind: "lua", Entry: "src/a.lua"}, {Kind: "c", Entry: "lib.c", CDef: "int f(int);"}} {
		if err := checkDependency(d); err != nil {
			t.Error(err)
		}
	}
	for _, d := range []Dependency{{Kind: "other"}, {Entry: "a.lua"}, {Kind: "lua"}, {Kind: "lua", Entry: "a.lua", CDef: "int f();"}, {Kind: "c", Entry: "a.c", CDef: "no;"}, {Kind: "c", Entry: "a.lua", CDef: "int f();"}} {
		if checkDependency(d) == nil {
			t.Errorf("accepted %+v", d)
		}
	}
	for _, entry := range []string{"/a.lua", "../a.lua", "a/../b.lua", "a//b.lua", `a\b.lua`, "C:/a.lua", ".git/a.lua", "src/vendor/a.lua", "dist/a.lua", "simp.lock/a.lua", "a.c"} {
		if checkDependency(Dependency{Kind: "lua", Entry: entry}) == nil {
			t.Errorf("accepted %q", entry)
		}
	}
}

func TestResolveLocalMVS(t *testing.T) {
	dir := t.TempDir()
	putResolveFile(t, dir, "simp.toml", `module="github.com/x/root"
target="lua5.4"
[workspace]
members=["b"]
[dependencies]
A={git="https://github.com/x/a.git", version="v1.10.0"}
B={git="github.com/x/b", version="v1.0.0"}
[replace]
"github.com/x/a"="./a"
`)
	putResolveFile(t, dir, "b/simp.toml", `module="github.com/x/b"
[dependencies]
Other={git="github.com/x/a",version="v1.9.0"}
[replace]
"github.com/x/a"="missing"
`)
	putResolveFile(t, dir, "a/simp.toml", `module="github.com/x/a"
targets=["luajit","lua5.4"]
[dependencies]
B={git="github.com/x/b",version="v1.0.0"}
`)
	lockPath := filepath.Join(dir, "simp.lock")
	read := func() []byte {
		t.Helper()
		b, err := os.ReadFile(lockPath)
		if err != nil {
			t.Fatal(err)
		}
		return b
	}
	if _, err := Resolve(t.Context(), dir, true); err == nil {
		t.Fatal("accepted missing lock")
	}
	var first []byte
	for _, locked := range []bool{false, false, true} {
		g, err := Resolve(t.Context(), dir, locked)
		if err != nil {
			t.Fatal(err)
		}
		if len(g.Packages) != 2 || g.Versions["github.com/x/a"] != "v1.10.0" || g.Dirs["github.com/x/b"] != filepath.Join(dir, "b") {
			t.Fatalf("unexpected graph: %+v", g)
		}
		if first == nil {
			first = read()
		} else if !bytes.Equal(first, read()) {
			t.Fatal("unstable lock")
		}
	}
	var lock resolutionLock
	if err := json.Unmarshal(first, &lock); err != nil {
		t.Fatal(err)
	}
	if lock.Hashes["github.com/x/a"]["v1.9.0"] == "" {
		t.Fatal("missing superseded version")
	}
	lock.Selected["github.com/x/extra"] = "v1.0.0"
	extra, err := json.MarshalIndent(lock, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	putResolveFile(t, dir, "simp.lock", string(extra)+"\n")
	if _, err := Resolve(t.Context(), dir, true); err == nil {
		t.Fatal("accepted extra module")
	}
	putResolveFile(t, dir, "simp.lock", string(first))
	putResolveFile(t, dir, "a/src/lib.simp", "changed")
	if _, err := Resolve(t.Context(), dir, true); err == nil {
		t.Fatal("accepted changed tree")
	}
	if !bytes.Equal(first, read()) {
		t.Fatal("frozen resolution rewrote lock")
	}
}

func TestResolveRejectInvalid(t *testing.T) {
	for _, tc := range []struct{ name, alias, version, module, target string }{
		{"alias", "bad", "v1.0.0", "a", "lua5.5"},
		{"version", "A", "main", "a", "lua5.5"},
		{"identity", "A", "v1.0.0", "other", "lua5.5"},
		{"compatibility", "A", "v1.0.0", "a", "lua5.4"},
		{"unknown target", "A", "v1.0.0", "a", "lua5.3"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			putResolveFile(t, dir, "simp.toml", `module="github.com/x/root"
target="lua5.5"
[dependencies]
`+tc.alias+`={git="github.com/x/a",version="`+tc.version+`"}
[replace]
"github.com/x/a"="a"`)
			putResolveFile(t, dir, "a/simp.toml", `module="github.com/x/`+tc.module+`"
targets=["`+tc.target+`"]`)
			if _, err := Resolve(t.Context(), dir, false); err == nil {
				t.Fatal("invalid graph accepted")
			}
			if _, err := os.Stat(filepath.Join(dir, "simp.lock")); !os.IsNotExist(err) {
				t.Fatal("unexpected lock", err)
			}
		})
	}
}
