package packages

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"io/fs"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/gofrs/flock"
	"golang.org/x/mod/semver"
)

func moduleURL(repo string) (string, error) {
	if strings.HasPrefix(repo, "github.com/") && strings.Count(repo, "/") == 2 {
		repo = "https://" + repo
	}
	u, err := url.Parse(repo)
	if err != nil || u.User != nil || strings.ContainsAny(repo, "?#\\\r\n\x00") || strings.ContainsAny(u.Path, "\\\r\n\x00") {
		return "", fmt.Errorf("invalid module URL")
	}
	switch {
	case strings.HasPrefix(repo, "https://") && u.Hostname() != "" && strings.HasPrefix(u.Path, "/"):
	case strings.HasPrefix(repo, "file:///") && u.Host == "" && filepath.IsAbs(u.Path):
	default:
		return "", fmt.Errorf("unsupported module URL")
	}
	for _, part := range strings.Split(u.Path[1:], "/") {
		if part == "" || part == "." || part == ".." {
			return "", fmt.Errorf("invalid module path")
		}
	}
	return repo, nil
}

func cacheIgnored(name string) bool {
	switch name {
	case ".git", "simp.lock", "vendor", "dist", "target":
		return true
	}
	return false
}

func TreeHash(dir string) (string, error) {
	return hashModuleTree(context.Background(), dir)
}

func hashModuleTree(ctx context.Context, dir string) (string, error) {
	var paths []string
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		if path == dir && !d.IsDir() {
			return fmt.Errorf("not a module directory: %s", path)
		}
		if !d.IsDir() && !d.Type().IsRegular() {
			return fmt.Errorf("unsafe module file: %s", path)
		}
		if path != dir && cacheIgnored(d.Name()) {
			if d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if d.IsDir() {
			return nil
		}
		rel, err := filepath.Rel(dir, path)
		if err != nil {
			return err
		}
		paths = append(paths, filepath.ToSlash(rel))
		return nil
	})
	if err != nil {
		return "", err
	}
	sort.Strings(paths)
	h := sha256.New()
	for _, path := range paths {
		if err := ctx.Err(); err != nil {
			return "", err
		}
		f, err := os.Open(filepath.Join(dir, path))
		if err != nil {
			return "", err
		}
		// Fixed-width content digests and NUL-terminated paths make records unambiguous.
		content := sha256.New()
		_, err = io.Copy(content, f)
		f.Close()
		if err != nil {
			return "", err
		}
		io.WriteString(h, path+"\x00")
		h.Write(content.Sum(nil))
	}
	return fmt.Sprintf("%x", h.Sum(nil)), nil
}

func FetchModule(ctx context.Context, repo, version, expected string) (dir, hash string, err error) {
	remote, err := moduleURL(repo)
	if err != nil {
		return "", "", err
	}
	if version == "" || semver.Canonical(version) != version {
		return "", "", fmt.Errorf("invalid module version %q", version)
	}
	root := os.Getenv("SIMP_CACHE")
	if root == "" {
		base, err := os.UserCacheDir()
		if err != nil {
			return "", "", err
		}
		root = filepath.Join(base, "simp", "mod")
	}
	root, err = filepath.Abs(root)
	if err != nil {
		return "", "", err
	}
	if err := os.MkdirAll(root, 0700); err != nil {
		return "", "", err
	}
	entry := filepath.Join(root, fmt.Sprintf("%x", sha256.Sum256([]byte(remote+"\x00"+version))))
	lock := flock.New(entry + ".lock")
	ok, err := lock.TryLockContext(ctx, 25*time.Millisecond)
	if err != nil {
		return "", "", err
	}
	if !ok {
		return "", "", fmt.Errorf("failed to lock module cache")
	}
	defer lock.Unlock()

	info, err := os.Lstat(entry)
	missing := os.IsNotExist(err)
	work := entry
	if missing {
		tmp, err := os.MkdirTemp(root, ".fetch-")
		if err != nil {
			return "", "", err
		}
		defer os.RemoveAll(tmp)
		work = filepath.Join(tmp, "entry")
		if err := exportModule(ctx, tmp, remote, version, filepath.Join(work, "src")); err != nil {
			return "", "", err
		}
	} else if err != nil {
		return "", "", err
	} else if !info.IsDir() {
		return "", "", fmt.Errorf("invalid module cache entry")
	}

	hash, err = hashModuleTree(ctx, filepath.Join(work, "src"))
	if err != nil {
		return "", "", err
	}
	if expected != "" && expected != hash {
		return "", "", fmt.Errorf("module hash mismatch: expected %s, got %s", expected, hash)
	}
	stamp := filepath.Join(work, "sha256")
	if missing {
		if err := os.WriteFile(stamp, []byte(hash), 0444); err != nil {
			return "", "", err
		}
		if err := ctx.Err(); err != nil {
			return "", "", err
		}
		if err := os.Rename(work, entry); err != nil {
			return "", "", err
		}
	} else {
		st, err := os.Lstat(stamp)
		if err != nil || !st.Mode().IsRegular() || st.Size() != int64(len(hash)) {
			return "", "", fmt.Errorf("invalid cache hash file")
		}
		stored, err := os.ReadFile(stamp)
		if err != nil {
			return "", "", err
		}
		if string(stored) != hash {
			return "", "", fmt.Errorf("corrupt module cache: hash mismatch")
		}
	}
	return filepath.Join(entry, "src"), hash, nil
}

// Read blobs rather than checking out a working tree: no filters, hooks, or submodules.
func exportModule(ctx context.Context, tmp, remote, version, dst string) error {
	protocol, _, _ := strings.Cut(remote, ":")
	git := func(args ...string) *exec.Cmd {
		cmd := exec.CommandContext(ctx, "git", append([]string{"-c", "core.hooksPath=/dev/null", "-c", "http.followRedirects=false"}, args...)...)
		cmd.Dir = tmp
		cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + tmp, "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_TERMINAL_PROMPT=0", "GIT_ALLOW_PROTOCOL=" + protocol, "GIT_NO_REPLACE_OBJECTS=1"}
		return cmd
	}
	run := func(args ...string) ([]byte, error) {
		out, err := git(args...).Output()
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		if err != nil {
			return nil, fmt.Errorf("git %s: %w", args[0], err)
		}
		return out, nil
	}
	if _, err := run("init", "--bare", "--template=", "."); err != nil {
		return err
	}
	if _, err := run("fetch", "--depth=1", "--no-tags", "--no-recurse-submodules", "--", remote, "refs/tags/"+version); err != nil {
		return err
	}
	listing, err := run("ls-tree", "-rz", "FETCH_HEAD^{commit}")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(dst, 0700); err != nil {
		return err
	}
	var requests bytes.Buffer
	var files []string
	for record := range bytes.SplitSeq(listing, []byte{0}) {
		if len(record) == 0 {
			continue
		}
		header, name, ok := strings.Cut(string(record), "\t")
		fields := strings.Fields(header)
		if !ok || len(fields) != 3 || (fields[0] != "100644" && fields[0] != "100755") || fields[1] != "blob" || !fs.ValidPath(name) || name == "." || strings.Contains(name, "\\") || !filepath.IsLocal(name) {
			return fmt.Errorf("unsafe git entry %q", name)
		}
		ignored := false
		for _, part := range strings.Split(name, "/") {
			if cacheIgnored(part) {
				ignored = true
				break
			}
		}
		if ignored {
			continue
		}
		files = append(files, filepath.Join(dst, name))
		fmt.Fprintln(&requests, fields[2])
	}
	cmd := git("cat-file", "--batch")
	cmd.Stdin = &requests
	pipe, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	r := bufio.NewReader(pipe)
	for _, path := range files {
		if err = writeModuleBlob(r, path); err != nil {
			pipe.Close()
			break
		}
	}
	waitErr := cmd.Wait()
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err != nil {
		return err
	}
	return waitErr
}

func writeModuleBlob(r *bufio.Reader, path string) error {
	line, err := r.ReadString('\n')
	if err != nil {
		return err
	}
	var oid string
	var size int64
	if _, err := fmt.Sscanf(line, "%s blob %d", &oid, &size); err != nil || size < 0 {
		return fmt.Errorf("invalid git blob header")
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0444)
	if err != nil {
		return err
	}
	_, err = io.CopyN(f, r, size)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if b, err := r.ReadByte(); err != nil || b != '\n' {
		return fmt.Errorf("invalid git blob terminator")
	}
	return nil
}
