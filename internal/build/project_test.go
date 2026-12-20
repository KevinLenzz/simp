package build

import (
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"simp/internal/packages"
	"simp/internal/testutil"
)

func projectRepo(t *testing.T, files map[string]string) string {
	t.Helper()
	dir := testutil.Fixture(t, files)
	repo := (&url.URL{Scheme: "file", Path: dir}).String()
	if deps, ok := files["simp.toml"]; ok {
		testutil.PutFile(t, dir, "simp.toml", fmt.Sprintf("module=%q\n%s", repo, deps))
	}
	git := func(args ...string) {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), "git", args...)
		cmd.Dir = dir
		cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + dir, "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null"}
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
	}
	git("init", "--template=", ".")
	git("add", ".")
	git("-c", "user.name=Test", "-c", "user.email=test@example.org", "commit", "-m", "initial")
	git("tag", "v1.0.0")
	return repo
}

func projectLuaDep(t *testing.T) string {
	t.Helper()
	repo := projectRepo(t, map[string]string{
		"lib.lua": `local helper = require("helper")
return {fn = function(x) return helper(x) end}`,
		"helper.lua": `return function(x) return x * 2 end`,
	})
	return fmt.Sprintf(`LuaKit={git=%q,version="v1.0.0",kind="lua",entry="lib.lua"}
`, repo)
}

func projectSimpDep(t *testing.T) string {
	t.Helper()
	leaf := projectRepo(t, map[string]string{
		"simp.toml": "",
		"src/lib.simp": `fun inc(x:Int)=
    return x + 1
`,
	})
	lib := projectRepo(t, map[string]string{
		"simp.toml": fmt.Sprintf(`[dependencies]
Leaf={git=%q,version="v1.0.0"}
`, leaf),
		"src/lib.simp": `use Leaf.inc
fun twice(x:Int)=
    return inc(inc(x))
`,
	})
	return fmt.Sprintf(`Lib={git=%q,version="v1.0.0"}
`, lib)
}

func resolvedProject(t *testing.T, deps, main string) string {
	t.Helper()
	t.Setenv("SIMP_CACHE", t.TempDir())
	root := testutil.Fixture(t, map[string]string{
		"simp.toml": `module="github.com/x/root"
[dependencies]
` + deps,
		"src/main.simp": main,
	})
	if _, err := packages.Resolve(t.Context(), root, false); err != nil {
		t.Fatalf("resolve: %v", err)
	}
	return root
}

func runProject(t *testing.T, dir, want, program string, args ...string) {
	t.Helper()
	cmd := exec.CommandContext(t.Context(), program, args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil || string(out) != want {
		t.Fatalf("%s: %v, output %q, want %q", cmd, err, out, want)
	}
}

func TestProjectDependencies(t *testing.T) {
	c := projectRepo(t, map[string]string{"math.c": `int add(int a, int b) { return a + b; }`})
	deps := projectLuaDep(t) + projectSimpDep(t) + fmt.Sprintf(`Native={git=%q,version="v1.0.0",kind="c",entry="math.c"}
`, c)
	root := resolvedProject(t, deps, `use LuaKit
use Native.add
use Lib.twice
print(LuaKit.fn(6))
print(add(20, 22))
print(twice(5))
`)
	const want = "12\n42\n7\n"
	t.Run("split", func(t *testing.T) {
		out := filepath.Join(t.TempDir(), "dist")
		if err := BuildProject(t.Context(), root, out, false, false, false); err != nil {
			t.Fatal(err)
		}
		runProject(t, out, want, "luajit", "main.lua")
	})
	t.Run("reject C in Lua bundle", func(t *testing.T) {
		out := filepath.Join(t.TempDir(), "main.lua")
		if err := BuildProject(t.Context(), root, out, true, false, false); err == nil {
			t.Fatal("accepted C dependency in non-native bundle")
		}
	})
	t.Run("native", func(t *testing.T) {
		if os.Getenv("CLX") == "" {
			t.Skip("CLX is not set")
		}
		out := filepath.Join(t.TempDir(), "app")
		if err := BuildProject(t.Context(), root, out, true, true, false); err != nil {
			t.Fatal(err)
		}
		runProject(t, t.TempDir(), want, out)
	})
}

func TestProjectLuaBundle(t *testing.T) {
	root := resolvedProject(t, projectLuaDep(t), "use LuaKit.fn\nprint(fn(21))\n")
	out := filepath.Join(t.TempDir(), "bundle.lua")
	if err := BuildProject(t.Context(), root, out, true, false, false); err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	if err := os.Rename(out, filepath.Join(dir, "main.lua")); err != nil {
		t.Fatal(err)
	}
	runProject(t, dir, "42\n", "luajit", "main.lua")
}

func TestProjectPhantomImport(t *testing.T) {
	root := resolvedProject(t, projectSimpDep(t), `use Lib.twice
use Leaf.inc
print(inc(twice(5)))
`)
	out := filepath.Join(t.TempDir(), "dist")
	if err := BuildProject(t.Context(), root, out, false, false, false); err == nil {
		t.Fatal("root imported Leaf despite only Lib declaring it")
	}
}
