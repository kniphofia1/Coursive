// Package locations checks folders that a learner chooses for the library and
// for recordings.
package locations

import (
	"crypto/rand"
	"errors"
	"log/slog"
	"os"
	"path/filepath"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

var (
	ErrNotFolder = errors.New("请选择本机上已有的普通文件夹")
	ErrReadOnly  = errors.New("无法写入所选文件夹，请检查权限或另选一个")
	ErrOverlaps  = errors.New("所选文件夹不能与资料库、录像、同步或私有数据文件夹重叠")
)

// Within resolves a chosen folder and names Coursive's own folder inside it.
// Choosing Coursive's folder itself means the same place.
func Within(chosen, name string) (string, error) {
	if !filepath.IsAbs(chosen) || !vault.ValidSegment(name) {
		return "", ErrNotFolder
	}
	chosen, err := vault.ExternalPath(chosen)
	if err != nil {
		return "", ErrNotFolder
	}
	if filepath.Base(chosen) == name {
		chosen = filepath.Dir(chosen)
	}
	parent, err := vault.OpenExternalRoot(chosen)
	if err != nil {
		return "", ErrNotFolder
	}
	defer parent.Close()
	real, err := vault.RootPath(parent)
	if err != nil {
		return "", ErrNotFolder
	}
	return filepath.Join(real, name), nil
}

// Separate refuses a folder that contains, equals or lies in another one.
func Separate(folder string, others ...string) error {
	for _, other := range others {
		if other == "" {
			continue
		}
		if real, err := filepath.EvalSymlinks(other); err == nil {
			other = real
		}
		if inside(other, folder) || inside(folder, other) {
			return ErrOverlaps
		}
	}
	return nil
}

func inside(outer, inner string) bool {
	rel, err := filepath.Rel(outer, inner)
	if err != nil {
		return false
	}
	if filepath.IsLocal(rel) {
		return true
	}
	// Case-insensitive and aliased names can hide the same folder.
	a, err := vault.StatDirectory(outer)
	if err != nil {
		return false
	}
	for dir := inner; ; dir = filepath.Dir(dir) {
		if b, err := vault.StatDirectory(dir); err == nil && os.SameFile(a, b) {
			return true
		}
		if dir == filepath.Dir(dir) {
			return false
		}
	}
}

// ProbeRecordings writes, syncs and publishes a small file the way a download
// does, then removes it.
func ProbeRecordings(root *os.Root) error {
	part := ".coursive-check-" + rand.Text()
	done := part + ".done"
	defer root.Remove(part)
	f, err := root.OpenFile(part, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err == nil {
		_, err = f.WriteString("coursive")
		err = errors.Join(err, f.Sync(), f.Close())
	}
	if err == nil {
		err = filecommit.MoveFree(root, part, done)
	}
	if err == nil {
		err = root.Remove(done)
	}
	if err != nil {
		slog.Warn("recording folder check", "err", err)
		return ErrReadOnly
	}
	return nil
}
