package vault

import (
	"io/fs"
	"os"
	"path"
)

// PruneEmpty removes directories only. Never unlink a file that replaces a
// directory between inspection and removal. A concurrent writer wins.
func PruneEmpty(root *os.Root, rel string) bool {
	if rel == "." || !fs.ValidPath(rel) {
		return false
	}
	parent, err := Directory(root, path.Dir(rel), false)
	if err != nil {
		return false
	}
	defer parent.Close()
	base := path.Base(rel)
	info, err := parent.Lstat(base)
	if os.IsNotExist(err) {
		return true
	}
	return err == nil && info.IsDir() && removeDirectory(parent, base) == nil
}

// PruneShell accepts only a tree of directories, including hidden entries.
// A missing child is harmless if another reader already pruned it.
func PruneShell(root *os.Root, rel string) bool {
	d, err := Directory(root, rel, false)
	if err != nil {
		return os.IsNotExist(err)
	}
	entries, err := fs.ReadDir(d.FS(), ".")
	if err != nil {
		d.Close()
		return false
	}
	for _, e := range entries {
		if !e.IsDir() || !PruneShell(d, e.Name()) {
			d.Close()
			return false
		}
	}
	d.Close()
	return PruneEmpty(root, rel)
}
