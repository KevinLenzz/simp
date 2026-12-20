package cinter

import (
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"testing"
)

func TestDependencyPrototypes(t *testing.T) {
	_, names, err := dependencyPrototypes("int add(int,int);\nvoid reset(void); int add(int, int);")
	if err != nil || !slices.Equal(names, []string{"add", "reset"}) {
		t.Fatalf("names = %v, err = %v", names, err)
	}
	for _, bad := range []string{"", ";", "int f(int)", "int f(int);;", "int f(void,int);", "int f(int,...);", "char *f(void);", "int f(int x);", "int f(int); double f(int);", "int f(int); #include <x>;", "int f(int);`) cdef(`int g(int);"} {
		if _, _, err := dependencyPrototypes(bad); err == nil {
			t.Errorf("accepted %q", bad)
		}
	}
}

func TestBuildCDependency(t *testing.T) {
	for _, backend := range []string{"luajit", "clx"} {
		for _, declared := range []bool{true, false} {
			t.Run(backend, func(t *testing.T) {
				clx := ""
				if backend == "clx" {
					clx = os.Getenv("CLX")
					if clx == "" {
						t.Skip("CLX is not set")
					}
				} else if _, err := exec.LookPath("luajit"); err != nil {
					t.Skip("luajit not installed")
				}
				dir, out := t.TempDir(), t.TempDir()
				d := CSpec{Entry: "src/math.c"}
				if declared {
					d.CDef = "int add(int,int);\ndouble half(double);"
				}
				if err := os.Mkdir(filepath.Join(dir, "src"), 0700); err != nil {
					t.Fatal(err)
				}
				const source = `int add(int a,int b){return a+b;} double half(double x){return x/2;}`
				if err := os.WriteFile(filepath.Join(dir, d.Entry), []byte(source), 0600); err != nil {
					t.Fatal(err)
				}
				expr, args, err := BuildCDependency(dir, d, out, "simpdep1", clx)
				if err != nil {
					t.Fatal(err)
				}
				lua := "local a = " + expr + "\nlocal b = " + expr + `
assert(type(a) == 'table' and getmetatable(a) == nil)
assert(a.add(19,23) == 42 and b.half(5) == 2.5)
`
				main := filepath.Join(out, "main.lua")
				if err := os.WriteFile(main, []byte(lua), 0600); err != nil {
					t.Fatal(err)
				}
				cmd := exec.Command("luajit", main)
				if clx != "" {
					bin := filepath.Join(out, "demo")
					build := exec.Command(clx, append([]string{"main.lua", "-o", bin}, args...)...)
					build.Dir = out
					if log, err := build.CombinedOutput(); err != nil {
						t.Fatalf("clx: %v: %s", err, log)
					}
					cmd = exec.Command(bin)
				} else if len(args) != 0 {
					t.Fatalf("unexpected CLX args: %v", args)
				}
				cmd.Dir = dir
				if log, err := cmd.CombinedOutput(); err != nil {
					t.Fatalf("run: %v: %s", err, log)
				}
			})
		}
	}
}
