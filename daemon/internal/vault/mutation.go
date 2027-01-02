package vault

import (
	"errors"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"
)

// At retains the caller's root. Check every ancestor and reject ambiguous
// platform paths before a staging or namespace change. Publication of final
// document bytes goes through Publish or the vault/filecommit package.
func At(root *os.Root) Mutations { return Mutations{root} }

type Mutations struct{ root *os.Root }

func validLeaf(name string) bool {
	return name != "." && fs.ValidPath(name) && !strings.ContainsAny(name, "\\:\x00")
}
func (m Mutations) parent(name string) (*os.Root, error) {
	if !validLeaf(name) {
		return nil, fs.ErrInvalid
	}
	return Directory(m.root, path.Dir(name), false)
}
func (m Mutations) Mkdir(name string, mode fs.FileMode) error {
	parent, err := m.parent(name)
	if err != nil {
		return err
	}
	defer parent.Close()
	return parent.Mkdir(path.Base(name), mode)
}
func (m Mutations) MkdirAll(name string, mode fs.FileMode) error {
	if mode != 0700 {
		return fs.ErrInvalid
	}
	d, err := Directory(m.root, name, true)
	if err != nil {
		return err
	}
	return d.Close()
}
func (m Mutations) OpenFile(name string, flags int, mode fs.FileMode) (*os.File, error) {
	d, err := m.parent(name)
	if err != nil {
		return nil, err
	}
	defer d.Close()
	leaf := path.Base(name)
	if flags&os.O_EXCL == 0 {
		info, e := d.Lstat(leaf)
		readonly := flags&(os.O_RDWR|os.O_WRONLY|os.O_CREATE|os.O_TRUNC|os.O_APPEND) == 0
		if e == nil && !info.Mode().IsRegular() && !(readonly && info.IsDir()) {
			return nil, fs.ErrInvalid
		}
		if e != nil && !errors.Is(e, fs.ErrNotExist) {
			return nil, e
		}
	}
	return d.OpenFile(leaf, flags, mode)
}
func (m Mutations) WriteFile(name string, data []byte, mode fs.FileMode) error {
	if mode != 0600 {
		return fs.ErrInvalid
	}
	return Publish(m.root, name, data)
}
func (m Mutations) Remove(name string) error {
	d, err := m.parent(name)
	if err != nil {
		return err
	}
	defer d.Close()
	return d.Remove(path.Base(name))
}
func (m Mutations) RemoveAll(name string) error {
	d, err := m.parent(name)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer d.Close()
	return d.RemoveAll(path.Base(name))
}
func (m Mutations) Rename(from, to string) error {
	a, err := m.parent(from)
	if err != nil {
		return err
	}
	defer a.Close()
	b, err := m.parent(to)
	if err != nil {
		return err
	}
	defer b.Close()
	item, err := a.Lstat(path.Base(from))
	if err != nil {
		return err
	}
	if !item.IsDir() && !item.Mode().IsRegular() {
		return fs.ErrInvalid
	}
	if path.Dir(from) == path.Dir(to) {
		return a.Rename(path.Base(from), path.Base(to))
	}
	return m.root.Rename(from, to)
}

func CreateRoot(name string, mode fs.FileMode) (*os.Root, error) {
	abs, err := ExternalPath(name)
	if err != nil {
		return nil, err
	}
	// Start at the selection itself. A sandbox may grant access to it but
	// deny access to its ancestors.
	for dir := abs; ; dir = filepath.Dir(dir) {
		root, err := os.OpenRoot(dir)
		if errors.Is(err, fs.ErrNotExist) && filepath.Dir(dir) != dir {
			continue
		}
		if err != nil || dir == abs {
			return root, err
		}
		defer root.Close()
		rel, err := filepath.Rel(dir, abs)
		prefix := strings.TrimSuffix(dir, string(filepath.Separator)) + string(filepath.Separator)
		if err != nil || !filepath.IsLocal(rel) || parentStep(rel) || !strings.HasPrefix(abs, prefix) {
			return nil, fs.ErrInvalid
		}
		if err = root.MkdirAll(rel, mode); err != nil {
			return nil, err
		}
		return root.OpenRoot(rel)
	}
}

// CreateInput pins a private renderer's working directory and never replaces
// an input or follows a link already occupying its name.
func CreateInput(folder, name string) (*os.File, error) {
	if !ValidSegment(name) {
		return nil, fs.ErrInvalid
	}
	root, err := OpenExternalRoot(folder)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	return At(root).OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
}

func WriteInput(folder, name string, data []byte) error {
	if !ValidSegment(name) {
		return fs.ErrInvalid
	}
	root, err := OpenExternalRoot(folder)
	if err != nil {
		return err
	}
	defer root.Close()
	return Publish(root, name, data)
}
