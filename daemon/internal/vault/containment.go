package vault

import (
	"errors"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
)

// A name such as "notes...pdf" is ordinary. Only a whole ".." component leaves
// its folder, in either slash style.
func parentStep(p string) bool {
	return slices.Contains(strings.FieldsFunc(p, func(r rune) bool { return r == '/' || r == '\\' }), "..")
}

// ValidRelative accepts slash-separated paths supplied by a client or package.
// Check the original spelling before any operation that could discard a component.
func ValidRelative(rel string) bool {
	return !parentStep(rel) && validLeaf(rel) && filepath.IsLocal(filepath.FromSlash(rel))
}

func ValidSegment(name string) bool {
	return ValidRelative(name) && !strings.Contains(name, "/")
}

// ExternalPath validates a user selection before normalization. The selection
// itself can be outside the library. Descendants must use the retained root.
func ExternalPath(raw string) (string, error) {
	if raw == "" || parentStep(raw) || strings.ContainsRune(raw, 0) {
		return "", fs.ErrInvalid
	}
	return filepath.Abs(raw)
}

// OpenExternalRoot follows links on the way to the selection. Homes and course
// disks are often reached through one, and on Android the folders above the
// app cannot be opened at all. Nothing below the root can leave it.
func OpenExternalRoot(raw string) (*os.Root, error) {
	abs, err := ExternalPath(raw)
	if err != nil {
		return nil, err
	}
	return os.OpenRoot(abs)
}

// StatDirectory follows links up to the selected folder, including a
// volume root. Capture identity while the directory is open.
func StatDirectory(name string) (fs.FileInfo, error) {
	root, err := OpenExternalRoot(name)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	return root.Stat(".")
}

// RootPath returns the real location of an open root, for overlap checks.
func RootPath(root *os.Root) (string, error) {
	name, err := filepath.EvalSymlinks(root.Name())
	if err != nil {
		return "", err
	}
	here, err := StatDirectory(name)
	if err != nil {
		return "", err
	}
	opened, err := root.Stat(".")
	if err != nil {
		return "", err
	}
	if !os.SameFile(here, opened) {
		return "", fs.ErrInvalid
	}
	return name, nil
}

// ExternalParent opens the containing directory of a single external entry.
// In particular a volume root cannot be treated as a removable leaf.
func ExternalParent(raw string) (*os.Root, string, error) {
	abs, err := ExternalPath(raw)
	if err != nil {
		return nil, "", err
	}
	dir, name := filepath.Dir(abs), filepath.Base(abs)
	if !filepath.IsLocal(name) || filepath.Join(dir, name) != abs {
		return nil, "", fs.ErrInvalid
	}
	root, err := os.OpenRoot(dir)
	return root, name, err
}

func LstatExternal(raw string) (fs.FileInfo, error) {
	parent, name, err := ExternalParent(raw)
	if err != nil {
		return nil, err
	}
	defer parent.Close()
	return parent.Lstat(name)
}

// OpenSelected opens a regular file below a folder the learner chose. Its names
// come from their own disk, so they may hold characters the library refuses.
func OpenSelected(root *os.Root, rel string) (*os.File, error) {
	if !fs.ValidPath(rel) {
		return nil, fs.ErrInvalid
	}
	dir, err := root.OpenRoot(filepath.FromSlash(path.Dir(rel)))
	if err != nil {
		return nil, err
	}
	defer dir.Close()
	return openRegular(dir, path.Base(rel))
}

func OpenExternalFile(raw string) (*os.File, error) {
	dir, name, err := ExternalParent(raw)
	if err != nil {
		return nil, err
	}
	defer dir.Close()
	return openRegular(dir, name)
}

func ReadExternalFile(raw string) ([]byte, error) {
	f, err := OpenExternalFile(raw)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return io.ReadAll(f)
}

func PublishExternal(raw string, data []byte) error {
	dir, name, err := ExternalParent(raw)
	if err != nil {
		return err
	}
	defer dir.Close()
	return Publish(dir, name, data)
}

// Open each component independently so even an in-tree link cannot redirect
// writes to a sibling. Verify identity across the Lstat/OpenRoot pair.
func directory(root *os.Root, rel string, create bool, mode fs.FileMode) (*os.Root, error) {
	if !fs.ValidPath(rel) || strings.ContainsAny(rel, "\\:\x00") {
		return nil, fs.ErrInvalid
	}
	current, err := root.OpenRoot(".")
	if err != nil || rel == "." {
		return current, err
	}
	for _, component := range strings.Split(rel, "/") {
		info, e := current.Lstat(component)
		if create && errors.Is(e, fs.ErrNotExist) {
			if e = current.Mkdir(component, mode); e == nil || errors.Is(e, fs.ErrExist) {
				info, e = current.Lstat(component)
			}
		}
		if e == nil && !info.IsDir() {
			e = fs.ErrInvalid
		}
		if e != nil {
			current.Close()
			return nil, e
		}
		next, e := current.OpenRoot(component)
		current.Close()
		if e != nil {
			return nil, e
		}
		opened, e := next.Stat(".")
		if e != nil || !os.SameFile(info, opened) {
			next.Close()
			return nil, fs.ErrInvalid
		}
		current = next
	}
	return current, nil
}
