package cinter

import (
	"os/exec"
	"strings"
	"testing"

	"simp/internal/compiler"
)

func TestBridgeDeclarations(t *testing.T) {
	prefix, args, err := NativeArgs("missing", "", `// cdef(expr)
print("cdef(foo)")`, nil)
	if err != nil || prefix != "" || len(args) != 0 {
		t.Fatalf("unexpected bridge: %q %v %v", prefix, args, err)
	}
	for _, src := range []string{`cdef(x)`, `cdef("int abs(int);" + x)`, `cdef("char *getenv(char *);")`, `cdef("int f(int,...);")`, `cdef("int foo(int); #include <stdio.h>;")`, `cdef("int f(int) {};")`, `cdef("int f(int); double f(int);")`, `cdef("int f(int);")` + "\n" + `cdef("int g(x);")`} {
		if _, err := bridgeSource(src); err == nil {
			t.Errorf("accepted %s", src)
		}
	}
	code, err := bridgeSource(`cdef("int puts(const char *);")`)
	if err != nil || !strings.Contains(code, "luaL_checkstring(L,1)") || !strings.Contains(code, "lua_pushinteger") {
		t.Fatalf("string parameter bridge: %v", err)
	}
}

func TestAutoCSignatures(t *testing.T) {
	requireScanClang(t)
	decls, err := CDeclarations(`print(C.abs(-12), C.pow(2, 3), C("sqrt", 4))
cdef("int abs(int);")`, []string{"abs", "pow", "sqrt"})
	if err != nil || len(decls) != 3 || strings.TrimSpace(decls[0]) != "int abs(int)" || !strings.Contains(decls[1], "double pow(double,double)") || !strings.Contains(decls[2], "double sqrt(double)") {
		t.Fatalf("declarations: %q, %v", decls, err)
	}
	for _, name := range []string{"definitely_not_a_c_function", "printf", "malloc"} {
		if got, err := CDeclarations("", []string{name}); err == nil {
			t.Errorf("accepted %s: %q", name, got)
		}
	}
	if _, _, err := compiler.CompileUnit("print(C(name))\n"); err == nil || !strings.Contains(err.Error(), "literal") {
		t.Errorf("dynamic C name: %v", err)
	}
	if _, names, err := compiler.CompileUnit("C := 1\nprint(C.abs(1))\n"); err != nil || len(names) != 0 {
		t.Errorf("shadowed C module: %q, %v", names, err)
	}
}

func TestAutoCLuaJIT(t *testing.T) {
	requireScanClang(t)
	code, err := CompileJIT("print(C.abs(-12), C.sqrt(16), C.strlen(\"abcd\"))\nC.puts(\"from C\")\n")
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("luajit", "-")
	cmd.Stdin = strings.NewReader(code)
	out, err := cmd.CombinedOutput()
	if err != nil || string(out) != "12 4 4\nfrom C\n" {
		t.Fatalf("luajit: %v, %q", err, out)
	}
}
