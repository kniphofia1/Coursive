package canvas

import (
	"errors"
	"os"
)

// OpenRootedDirectory retains the checked directory and rejects a link
// even if its target is inside the parent root.
func OpenRootedDirectory(root *os.Root, rel string) (*os.Root, error) {
	before, err := root.Lstat(rel)
	if err != nil {
		return nil, err
	}
	if !before.IsDir() || before.Mode()&os.ModeSymlink != 0 {
		return nil, ErrStudyInvalid
	}
	dir, err := root.OpenRoot(rel)
	if errors.Is(err, os.ErrNotExist) {
		return nil, FileChanged(rel)
	}
	if err != nil {
		return nil, err
	}
	actual, err := dir.Stat(".")
	if err != nil || !os.SameFile(before, actual) {
		dir.Close()
		return nil, FileChanged(rel)
	}
	return dir, nil
}
