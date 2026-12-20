package cinter

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func requireScanClang(t *testing.T) {
	t.Helper()
	if os.Getenv("CLANG") == "" {
		if _, err := exec.LookPath("clang"); err != nil {
			t.Skip("clang unavailable")
		}
	}
}

func TestScanCEntry(t *testing.T) {
	requireScanClang(t)
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "api.h"), []byte(`typedef unsigned long Count;
int included(int x){return x;}
int another(void){return 0;}
static int local(int);
#define DEFINE(n) int n(void){return 42;}
`), 0600); err != nil {
		t.Fatal(err)
	}
	entry := filepath.Join(dir, "entry.c")
	if err := os.WriteFile(entry, []byte(`#include "api.h"
typedef Count Total;
int declared(double);
int local(int x){return x;}
static void ignored(int *p){}
const Total twice(volatile Count n){return n+n;}
void reset(void){}
DEFINE(answer)
`), 0600); err != nil {
		t.Fatal(err)
	}
	got, err := ScanCEntry(entry)
	if err != nil || got != "unsigned long twice(unsigned long); void reset(void); int answer(void);" {
		t.Fatalf("%q: %v", got, err)
	}
	if _, _, err := dependencyPrototypes(got); err != nil {
		t.Fatal(err)
	}
}

func TestScanCUnsafe(t *testing.T) {
	requireScanClang(t)
	entry := filepath.Join(t.TempDir(), "bad.c")
	for _, src := range []string{
		`int bad(int n,...){return n;}`, `char *bad(void){return 0;}`, `int bad(char *s){return 0;}`,
		`typedef char *Buf; int bad(const Buf s){return 0;}`, `int bad(int (*cb)(int)){return 1;}`,
		`long double bad(void){return 1;}`, `int bad(`, `static int bad(void){return 0;}`,
	} {
		if err := os.WriteFile(entry, []byte(src), 0600); err != nil {
			t.Fatal(err)
		}
		if got, err := ScanCEntry(entry); err == nil || got != "" {
			t.Errorf("accepted %s: %q", src, got)
		}
	}
}

func TestScanSystemC(t *testing.T) {
	requireScanClang(t)
	got, err := ScanSystemC([]string{"abs", "pow", "sqrt", "rand", "abs", "isalpha", "puts", "strlen"})
	if err != nil {
		t.Fatal(err)
	}
	const prefix = "int abs(int); double pow(double,double); double sqrt(double); int rand(void); int isalpha(int); int puts(const char *); "
	if !strings.HasPrefix(got, prefix) || !strings.HasSuffix(got, " strlen(const char *);") || scalarAPI(strings.TrimSuffix(strings.TrimPrefix(got, prefix), " strlen(const char *);")) != "integer" {
		t.Fatal(got)
	}
	for _, name := range []string{"sq r", "sqr", "printf", "malloc"} {
		if got, err := ScanSystemC([]string{"abs", name}); err == nil || got != "" {
			t.Errorf("accepted %s: %q", name, got)
		}
	}
	t.Setenv("CLANG", filepath.Join(t.TempDir(), "missing-clang"))
	if _, err := ScanSystemC([]string{"abs"}); err == nil {
		t.Fatal("ignored CLANG override")
	}
}
