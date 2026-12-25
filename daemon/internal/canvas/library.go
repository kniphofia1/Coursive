package canvas

import (
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"os"
	"path"
	"strings"
	"syscall"
)

// checkedLibraryDir verifies every component before using a library directory.
func CheckedLibraryDir(root *os.Root, rel string, create bool) error {
	if rel == "" || path.Clean(rel) != rel || strings.HasPrefix(rel, "/") || strings.Contains(rel, "\\") {
		return ErrStudyInvalid
	}
	parts := strings.Split(rel, "/")
	for i := range parts {
		if parts[i] == ".." || parts[i] == "." || parts[i] == "" {
			return ErrStudyInvalid
		}
		p := strings.Join(parts[:i+1], "/")
		st, e := root.Lstat(p)
		if os.IsNotExist(e) && create {
			e = vault.At(root).Mkdir(p, 0700)
			if e == nil || os.IsExist(e) {
				st, e = root.Lstat(p)
			}
		}
		if e != nil {
			return e
		}
		if !st.IsDir() || st.Mode()&os.ModeSymlink != 0 {
			return ErrStudyInvalid
		}
	}
	return nil
}

// openRootedRegularFile verifies that the opened handle matches the checked leaf.
// The caller enforces any narrower directory policy.
func OpenRootedRegularFile(root *os.Root, rel string) (*os.File, error) {
	st, err := root.Lstat(rel)
	if err != nil {
		return nil, err
	}
	if !st.Mode().IsRegular() {
		return nil, ErrStudyInvalid
	}
	f, err := vault.At(root).OpenFile(rel, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if errors.Is(err, os.ErrNotExist) {
		return nil, FileChanged(rel)
	}
	if err != nil {
		return nil, err
	}
	current, err := f.Stat()
	if err != nil || !current.Mode().IsRegular() || !os.SameFile(st, current) {
		f.Close()
		return nil, FileChanged(rel)
	}
	return f, nil
}
