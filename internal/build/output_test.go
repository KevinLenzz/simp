package build

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"simp/internal/testutil"
)

func TestOutputDefaults(t *testing.T) {
	root := testutil.Fixture(t, map[string]string{
		"simp.toml":          `module="github.com/example/demo"`,
		"src/main.simp":      "x := 1\n",
		"nested/simp.toml":   "module=\"github.com/example/sub\"\ntarget=\"lua5.4\"\n",
		"nested/a/test.simp": "x := 1\n", "nested/b/test.simp": "x := 2\n",
	})
	debug, release := DefaultBuildOptions(), BuildOptions{profile: "release"}
	if err := BuildInput(t.Context(), root, "", false, debug); err != nil {
		t.Fatal(err)
	}
	if err := ProjectCLI(t.Context(), []string{"--bundle", root}); err != nil {
		t.Fatal(err)
	}
	if err := ProjectCLI(t.Context(), []string{"--release", "--bundle", root}); err != nil {
		t.Fatal(err)
	}
	for _, file := range []string{"debug/split/main.lua", "debug/bundle/main.lua", "release/bundle/main.lua"} {
		if _, err := os.Stat(filepath.Join(root, "target", "luajit", filepath.FromSlash(file))); err != nil {
			t.Fatal(err)
		}
	}
	host := NativeTriple()
	got, err := ProjectOutput(root, false, true, debug)
	if err != nil || got != filepath.Join(root, "target", host, "debug", "demo") {
		t.Fatalf("native project: %q, %v", got, err)
	}
	if got, err = ProjectOutput(root, false, true, release); err != nil || got != filepath.Join(root, "target", host, "release", "demo") {
		t.Fatalf("release native project: %q, %v", got, err)
	}
	nested := filepath.Join(root, "nested")
	got, err = ProjectOutput(nested, false, false, debug)
	if err != nil || got != filepath.Join(nested, "target", "lua5.4", "debug", "split") {
		t.Fatalf("split: %q, %v", got, err)
	}
	for _, sub := range []string{"a", "b"} {
		file := filepath.Join(nested, sub, "test.simp")
		if err := BuildFileWith(file, "", false, debug); err != nil {
			t.Fatal(err)
		}
		if _, err := os.Stat(filepath.Join(nested, "target", "lua5.4", "debug", "single", sub, "test.lua")); err != nil {
			t.Fatal(err)
		}
		got, err := SingleOutput(file, true, release)
		if err != nil || got != filepath.Join(nested, "target", host, "release", "single", sub, "test") {
			t.Fatalf("native file: %q, %v", got, err)
		}
	}
	got, err = ProjectOutput(root, true, false, BuildOptions{profile: "debug", luaTarget: "lua5.5"})
	if err != nil || got != filepath.Join(root, "target", "lua5.5", "debug", "bundle", "main.lua") {
		t.Fatalf("target override: %q, %v", got, err)
	}
	if _, err := os.Stat(filepath.Join(root, "target", "lua5.5")); !os.IsNotExist(err) {
		t.Fatal("target override created output before building")
	}
	for _, bad := range [][4]any{{"debug", true, "", false}, {"fast", false, "", false}, {"", false, "lua5.1", false}, {"", false, "windows-amd64", true}} {
		if _, err := ParseBuildOptions(bad[0].(string), bad[1].(bool), bad[2].(string), bad[3].(bool)); err == nil {
			t.Errorf("accepted %v", bad)
		}
	}
	if o, err := ParseBuildOptions("", true, "", true); err != nil || o.profile != "release" {
		t.Errorf("release flag: %+v, %v", o, err)
	}
}

func TestStandaloneOutput(t *testing.T) {
	root := testutil.Fixture(t, map[string]string{"foo.bar.simp": "x := 1\n"})
	file := filepath.Join(root, "foo.bar.simp")
	explicit := filepath.Join(root, "custom")
	if err := BuildFile(file, explicit, false); err != nil {
		t.Fatal(err)
	}
	want, err := os.ReadFile(explicit)
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := os.CreateTemp(root, "stdout")
	if err != nil {
		t.Fatal(err)
	}
	defer stdout.Close()
	func() {
		old := os.Stdout
		defer func() { os.Stdout = old }()
		os.Stdout = stdout
		if err := BuildFile(file, "-", false); err != nil {
			t.Fatal(err)
		}
	}()
	got, err := os.ReadFile(stdout.Name())
	if err != nil || len(got) == 0 || string(got) != string(want) {
		t.Fatalf("unexpected stdout: %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, "target")); !os.IsNotExist(err) {
		t.Fatal("explicit output created target")
	}
	if err := BuildFile(file, "", false); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(root, "target", "luajit", "debug", "single", "foo.bar.lua")); err != nil {
		t.Fatal(err)
	}
}

func TestStandaloneOutputFromWorkingDirectory(t *testing.T) {
	root := testutil.Fixture(t, map[string]string{"a.simp": "x := 1\n", "b/a.simp": "x := 2\n"})
	t.Chdir(root)
	for _, rel := range []string{"a.simp", "b/a.simp"} {
		if err := BuildFile(rel, "", false); err != nil {
			t.Fatal(err)
		}
		want := filepath.Join(root, "target", "luajit", "debug", "single", filepath.FromSlash(strings.TrimSuffix(rel, ".simp")+".lua"))
		if _, err := os.Stat(want); err != nil {
			t.Fatalf("%s: %v", rel, err)
		}
	}
	if _, err := os.Stat(filepath.Join(root, "b", "target")); !os.IsNotExist(err) {
		t.Fatal("output written next to the source")
	}
}
