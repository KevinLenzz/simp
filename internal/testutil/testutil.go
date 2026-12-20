// Package testutil holds fixtures shared by the package tests.
package testutil

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// Fixture writes files into a new temporary directory and returns its path.
func Fixture(t *testing.T, files map[string]string) string {
	t.Helper()
	dir := t.TempDir()
	for name, src := range files {
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(src), 0600); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

// PutFile writes one file below root, creating parent directories.
func PutFile(t *testing.T, root, name, text string) {
	t.Helper()
	path := filepath.Join(root, name)
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0644); err != nil {
		t.Fatal(err)
	}
}

// RequireClang skips the test when clang is unavailable.
func RequireClang(t *testing.T) {
	t.Helper()
	if os.Getenv("CLANG") == "" {
		if _, err := exec.LookPath("clang"); err != nil {
			t.Skip("clang unavailable")
		}
	}
}
