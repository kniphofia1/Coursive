package export

import (
	"errors"
	"io/fs"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/vault"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

// OpenPath creates and pins each directory under the user's chosen
// export root. The returned handle belongs to the caller.
func OpenPath(root *os.Root, rel string) (*os.Root, error) {
	if !fs.ValidPath(rel) || rel == "." || strings.Contains(rel, "\\") {
		return nil, canvas.ErrStudyInvalid
	}
	dir, err := root.OpenRoot(".")
	if err != nil {
		return nil, err
	}
	for _, part := range strings.Split(rel, "/") {
		if err := vault.At(dir).Mkdir(part, 0o755); err != nil && !errors.Is(err, fs.ErrExist) {
			dir.Close()
			return nil, err
		}
		next, err := canvas.OpenRootedDirectory(dir, part)
		dir.Close()
		if errors.Is(err, os.ErrNotExist) {
			return nil, canvas.FileChanged(rel)
		}
		if err != nil {
			return nil, err
		}
		dir = next
	}
	return dir, nil
}
