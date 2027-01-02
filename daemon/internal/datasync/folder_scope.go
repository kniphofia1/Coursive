package datasync

import (
	"errors"
	"fmt"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"io/fs"
	"os"
	"path/filepath"

	"regexp"
	"strings"
)

var tutorEventName = regexp.MustCompile("^[0-9a-f]{64}\\.json$")

// The roots are user-selected paths. Treat their names literally.
func folderPaths(root, rel, suffix string) ([]string, error) {
	dir := filepath.Join(root, rel)
	if err := safeWorkingPath(dir, root); err != nil {
		return nil, err
	}
	base, err := vault.OpenExternalRoot(root)
	if err != nil {
		return nil, err
	}
	defer base.Close()
	entries, err := fs.ReadDir(base.FS(), filepath.ToSlash(rel))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var paths []string
	for _, entry := range entries {
		if strings.HasSuffix(entry.Name(), suffix) {
			info, err := entry.Info()
			if err != nil {
				return nil, err
			}
			if !info.Mode().IsRegular() {
				return nil, fmt.Errorf("同步索引条目必须是常规文件：%s", entry.Name())
			}
			paths = append(paths, filepath.Join(dir, entry.Name()))
		}
	}
	return paths, nil
}

// Resolve working files from the library or private data root. Do not
// promote an intermediate directory (possibly a link) to a trusted root.
func workingParent(base, dst string, create bool) (*os.Root, error) {
	rel, err := filepath.Rel(base, dst)
	if err != nil || !vault.ValidRelative(filepath.ToSlash(rel)) {
		return nil, fs.ErrInvalid
	}
	root, err := vault.OpenExternalRoot(base)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	return vault.Directory(root, filepath.ToSlash(filepath.Dir(rel)), create)
}

func workingStat(base, dst string) (os.FileInfo, error) {
	dir, err := workingParent(base, dst, false)
	if err != nil {
		return nil, err
	}
	defer dir.Close()
	return dir.Lstat(filepath.Base(dst))
}

func safeWorkingPath(abs, root string) error {
	st, err := workingStat(root, abs)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err == nil && st.Mode()&os.ModeSymlink != 0 {
		return errors.New("同步目标不可包含符号链接")
	}
	return err
}
