package canvas

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

const DeskFileLimit int64 = 128 << 20

const deskBatchLimit int64 = 256 << 20

type DeskImportSource struct {
	Path   string
	Size   int64
	SHA256 string
	stamp  materialStamp
}

func underDeskRoot(name, root string) bool {
	if root == "" {
		return false
	}
	// Credential locations on common Windows and macOS volumes are case insensitive.
	name, root = strings.ToLower(filepath.Clean(name)), strings.ToLower(filepath.Clean(root))
	rel, err := filepath.Rel(root, name)
	return err == nil && (rel == "." || filepath.IsLocal(rel))
}

func AllowedDeskSource(name string, privateRoots []string) bool {
	if !filepath.IsAbs(name) || name != filepath.Clean(name) || strings.HasPrefix(filepath.ToSlash(name), "//") {
		return false
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return false
	}
	roots := []string{"/etc", "/private/etc", "/dev", "/proc", "/sys", "/System", "/Library/Keychains", "/private/var/db", "/var/db"}
	for _, rel := range []string{".ssh", ".gnupg", ".aws", ".kube", ".local/share/coursive", "Library/Keychains", "Library/Application Support/Coursive", "Library/Containers/com.apple.keychainaccess", "AppData/Roaming/Microsoft/Credentials", "AppData/Local/Microsoft/Credentials", "AppData/Local/Microsoft/Vault", "AppData/Roaming/Microsoft/Protect", "AppData/Roaming/gnupg"} {
		roots = append(roots, filepath.Join(home, filepath.FromSlash(rel)))
	}
	for _, key := range []string{"SystemRoot", "WINDIR"} {
		if v := os.Getenv(key); v != "" {
			roots = append(roots, v)
		}
	}
	for _, key := range []string{"APPDATA", "LOCALAPPDATA", "PROGRAMDATA"} {
		if v := os.Getenv(key); v != "" {
			for _, rel := range []string{"Coursive", "Microsoft/Credentials", "Microsoft/Protect", "Microsoft/Vault", "Microsoft/Crypto"} {
				roots = append(roots, filepath.Join(v, rel))
			}
		}
	}
	roots = append(roots, privateRoots...)
	for _, root := range roots {
		if underDeskRoot(name, root) {
			return false
		}
		if canonical, err := filepath.EvalSymlinks(root); err == nil && underDeskRoot(name, canonical) {
			return false
		}
	}
	ext := strings.ToLower(filepath.Ext(name))
	switch ext {
	case ".pdf", ".doc", ".docx", ".ppt", ".pptx", ".md", ".markdown", ".txt", ".csv", ".png", ".jpg", ".jpeg", ".webp", ".gif", ".mp4", ".mov", ".m4v", ".webm", ".mkv", ".mp3", ".wav", ".m4a", ".ogg", ".vtt", ".srt":
		return ValidMaterialPath(filepath.Base(name), false)
	}
	return false
}

// Pin each parent and the final handle. Both the identity observed before open
// and the canonical path must still match after the handle is acquired.
func openDeskSource(name string, roots []string) (*os.File, materialStamp, error) {
	bad := func() (*os.File, materialStamp, error) { return nil, materialStamp{}, ErrStudyInvalid }
	if !AllowedDeskSource(name, roots) {
		return bad()
	}
	volume := filepath.VolumeName(name)
	parent, err := os.OpenRoot(volume + string(filepath.Separator))
	if err != nil {
		return bad()
	}
	defer func() { parent.Close() }()
	parts := strings.Split(strings.TrimPrefix(filepath.ToSlash(strings.TrimPrefix(name, volume)), "/"), "/")
	for _, part := range parts[:len(parts)-1] {
		info, e := parent.Lstat(part)
		if e != nil || !info.IsDir() || deskReparse(info) {
			return bad()
		}
		sub, e := parent.OpenRoot(part)
		if e != nil {
			return bad()
		}
		id, e := sub.Stat(".")
		if e != nil || !os.SameFile(info, id) {
			sub.Close()
			return bad()
		}
		parent.Close()
		parent = sub
	}
	leaf := parts[len(parts)-1]
	info, e := parent.Lstat(leaf)
	if e != nil || !info.Mode().IsRegular() || deskReparse(info) {
		return bad()
	}
	f, e := vault.At(parent).OpenFile(leaf, deskSourceOpenFlags(), 0)
	if e != nil {
		return bad()
	}
	stamp, e := statMaterial(f)
	live, le := os.Lstat(name)
	real, re := filepath.EvalSymlinks(name)
	if e != nil || le != nil || re != nil || filepath.Clean(real) != name || !singleDeskSource(f) || !stamp.info.Mode().IsRegular() || !os.SameFile(stamp.info, info) || !os.SameFile(live, info) {
		f.Close()
		return bad()
	}
	return f, stamp, nil
}

func BoundedDeskCopy(ctx context.Context, dst io.Writer, src io.Reader, size int64) (string, error) {
	if size < 0 || size > DeskFileLimit {
		return "", ErrStudyLimit
	}
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(dst, h), io.LimitReader(LocalUploadReader{ctx, src}, size+1))
	if err != nil {
		return "", err
	}
	if n != size {
		return "", ErrStudyConflict
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func PlanDeskImport(ctx context.Context, paths, privateRoots []string) ([]DeskImportSource, error) {
	if len(paths) == 0 || len(paths) > 32 {
		return nil, ErrStudyLimit
	}
	var sources []DeskImportSource
	var total int64
	for i, name := range paths {
		f, stamp, err := openDeskSource(name, privateRoots)
		if err != nil {
			return nil, fmt.Errorf("%w：第 %d 个输入不是可导入的资料", ErrStudyInvalid, i+1)
		}
		size := stamp.info.Size()
		total += size
		if size > DeskFileLimit || total > deskBatchLimit {
			f.Close()
			return nil, ErrStudyLimit
		}
		hash, err := BoundedDeskCopy(ctx, io.Discard, f, size)
		after, e := statMaterial(f)
		f.Close()
		if err != nil || e != nil || !stamp.same(after) {
			return nil, fmt.Errorf("%w：第 %d 个输入已变更", ErrStudyConflict, i+1)
		}
		sources = append(sources, DeskImportSource{name, size, hash, stamp})
	}
	return sources, nil
}
