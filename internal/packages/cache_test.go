package packages

import (
	"context"
	"errors"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

func cacheFile(t *testing.T, dir, name, data string) {
	t.Helper()
	path := filepath.Join(dir, name)
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
}

func taggedCacheRepo(t *testing.T, link bool) (string, string) {
	t.Helper()
	t.Setenv("SIMP_CACHE", t.TempDir())
	dir := t.TempDir()
	git := func(args ...string) {
		cmd := exec.Command("git", args...)
		cmd.Dir = dir
		cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + dir, "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null"}
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, out)
		}
	}
	git("init", "--template=", ".")
	cacheFile(t, dir, "lib/a b", "abc\x00def\n")
	cacheFile(t, dir, "empty", "")
	cacheFile(t, dir, "vendor/skip", "skip")
	if link {
		if err := os.Symlink("../outside", filepath.Join(dir, "link")); err != nil {
			t.Fatal(err)
		}
	}
	git("add", ".")
	git("-c", "user.name=Test", "-c", "user.email=test@example.org", "commit", "-m", "initial")
	git("tag", "v1.2.3")
	return (&url.URL{Scheme: "file", Path: dir}).String(), dir
}

func TestModuleCacheConcurrent(t *testing.T) {
	repo, source := taggedCacheRepo(t, false)
	ctx := t.Context()
	if _, _, err := FetchModule(ctx, repo, "v1.2.3", strings.Repeat("0", 64)); err == nil {
		t.Fatal("accepted wrong hash")
	}
	want, err := TreeHash(source)
	if err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	dirs := make([]string, 10)
	for i := range dirs {
		wg.Go(func() {
			dir, hash, err := FetchModule(ctx, repo, "v1.2.3", want)
			if err != nil || hash != want {
				t.Errorf("fetch: %q %v", hash, err)
			}
			dirs[i] = dir
		})
	}
	wg.Wait()
	if t.Failed() {
		return
	}
	for _, dir := range dirs {
		if dir != dirs[0] {
			t.Fatal("different cache directories")
		}
	}
	if err := os.RemoveAll(source); err != nil {
		t.Fatal(err)
	}
	if _, _, err := FetchModule(ctx, repo, "v1.2.3", want); err != nil {
		t.Fatal(err)
	}
	if _, _, err := FetchModule(ctx, repo, "v1.2.3", "wrong"); err == nil {
		t.Fatal("ignored lock on hit")
	}
	if err := os.Remove(filepath.Join(dirs[0], "empty")); err != nil {
		t.Fatal(err)
	}
	if _, _, err := FetchModule(ctx, repo, "v1.2.3", ""); err == nil || !strings.Contains(err.Error(), "hash mismatch") {
		t.Fatalf("corrupt hit: %v", err)
	}
}

func TestModuleCacheSafety(t *testing.T) {
	repo, source := taggedCacheRepo(t, true)
	if _, err := TreeHash(source); err == nil {
		t.Fatal("hashed symlink")
	}
	if _, _, err := FetchModule(t.Context(), repo, "v1.2.3", ""); err == nil || !strings.Contains(err.Error(), "unsafe git entry") {
		t.Fatalf("symlink: %v", err)
	}
	for _, bad := range []string{"https://user:pass@host/path", "file:relative", "file://host/path", "http://host/path", "github.com/a/../b", "-x", "https://host/path?token=x"} {
		if _, err := moduleURL(bad); err == nil {
			t.Errorf("accepted %q", bad)
		}
	}
	for _, v := range []string{"", "v1", "v01.2.3", "HEAD", "v1.2.3+meta"} {
		if _, _, err := FetchModule(t.Context(), repo, v, ""); err == nil || !strings.Contains(err.Error(), "invalid module version") {
			t.Errorf("version %q: %v", v, err)
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, _, err := FetchModule(ctx, repo, "v1.2.3", ""); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}

func TestModuleTreeHash(t *testing.T) {
	d := t.TempDir()
	cacheFile(t, d, "a/b", "c")
	h, err := TreeHash(d)
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{".git/config", "simp.lock", "a/vendor/x", "dist/out"} {
		cacheFile(t, d, name, "ignored")
	}
	if got, err := TreeHash(d); err != nil || got != h {
		t.Fatalf("ignored paths: %s %v", got, err)
	}
	cacheFile(t, d, "a/b", "changed")
	if got, err := TreeHash(d); err != nil || got == h {
		t.Fatalf("content change: %s %v", got, err)
	}
}
