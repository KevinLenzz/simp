package packages

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func luaFixture(t *testing.T, dir, path, code string) {
	t.Helper()
	p := filepath.Join(dir, path)
	if err := os.MkdirAll(filepath.Dir(p), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(code), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestForeignLua(t *testing.T) {
	for _, bundle := range []bool{true, false} {
		repo, out := t.TempDir(), t.TempDir()
		luaFixture(t, repo, "src/start.lua", `-- require 'missing'
--[=[ require 'ignored' ]=]
local s=[==[ require('unused') ]==]
local a=require( -- local
 'a.b')
assert(a==require 'a.b.init')
assert(require [[leaf]]==42)
local outside='ffi'
assert(not pcall(require,outside))
assert(package==nil and _G.require==require)
math.abs=nil
return function() return a.n end`)
		luaFixture(t, repo, "a/b/init.lua", `runs=(runs or 0)+1; return {n=runs+require("leaf")}`)
		luaFixture(t, repo, "leaf.lua", "return 42")
		luaFixture(t, repo, "unused.lua", "UNREACHABLE")
		expr, err := BuildLuaDependency(repo, Dependency{Entry: "src/start.lua"}, out, "dep", bundle)
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(expr, "UNREACHABLE") || strings.Contains(expr, "loadstring") || bundle && strings.Contains(expr, "loadfile") {
			t.Fatal(expr)
		}
		luaFixture(t, out, "main.lua", `local path, req=package.path,require
local function build() return `+expr+` end
assert(build().default()==43 and build().default()==43)
assert(runs==nil and math.abs and require==req and package.path==path and package.loaded['a.b']==nil)`)
		moved := filepath.Join(t.TempDir(), "moved")
		if err := os.Rename(out, moved); err != nil {
			t.Fatal(err)
		}
		cmd := exec.Command("luajit", filepath.Join(moved, "main.lua"))
		cmd.Dir = t.TempDir()
		if data, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("bundle=%v: %v: %s", bundle, err, data)
		}
	}
}

func TestForeignLuaPaths(t *testing.T) {
	repo, out := t.TempDir(), t.TempDir()
	luaFixture(t, repo, "real/mod.lua", "return {}")
	if err := os.Symlink("real", filepath.Join(repo, "alias")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(repo, filepath.Join(out, "bad")); err != nil {
		t.Fatal(err)
	}
	for _, entry := range []string{"../real/mod.lua", "/real/mod.lua", "alias/mod.lua", "real/../real/mod.lua", `..\real\mod.lua`} {
		if _, err := packageLua(repo, entry, out, "lib", true); err == nil {
			t.Error(entry)
		}
	}
	for _, name := range []string{"../escape", "missing", "alias.mod", "a..b", "ffi"} {
		luaFixture(t, repo, "main.lua", "return require('"+name+"')")
		if _, err := packageLua(repo, "main.lua", out, "lib", true); err == nil {
			t.Error(name)
		}
	}
	for _, id := range []string{"bad", "../escape"} {
		if _, err := packageLua(repo, "real/mod.lua", out, id, false); err == nil {
			t.Error(id)
		}
	}
}

func TestForeignLuaTable(t *testing.T) {
	repo := t.TempDir()
	luaFixture(t, repo, "main.lua", `local m=require 'value'; return {answer=m}`)
	luaFixture(t, repo, "value.lua", `return 42`)
	luaFixture(t, repo, "value/init.lua", `error('wrong precedence')`)
	expr, err := BuildLuaDependency(repo, Dependency{Entry: "main.lua"}, "", "", true)
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("luajit", "-")
	cmd.Stdin = strings.NewReader("local exports=" + expr + "\nassert(exports.answer==42)")
	if data, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, data)
	}
}
