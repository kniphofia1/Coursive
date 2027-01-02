package datasync

import (
	"fmt"
	"github.com/walkerkiller/coursive/daemon/internal/portable"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"golang.org/x/text/cases"
	"golang.org/x/text/unicode/norm"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

func portablePath(p string) bool {
	if !validFolderPath(p) || !norm.NFC.IsNormalString(p) {
		return false
	}
	for _, part := range strings.Split(p, "/") {
		if !portable.ValidComponent(part) {
			return false
		}
	}
	return true
}

func validatePortableNames(paths map[string]bool) error {
	seen := map[string]string{}
	fold := cases.Fold()
	for p := range paths {
		if !portablePath(p) {
			return fmt.Errorf("跨设备路径无效：%s", p)
		}
		for rel := p; rel != ""; {
			key := fold.String(rel)
			// A previously checked parent has the same ancestors. Test
			// each file/parent collision below before taking this shortcut.
			if old := seen[key]; old == rel {
				break
			} else if old != "" {
				return fmt.Errorf("大小写重名：%s 和 %s", old, rel)
			}
			seen[key] = rel
			at := strings.LastIndexByte(rel, '/')
			if at < 0 {
				break
			}
			rel = rel[:at]
			if paths[rel] {
				return fmt.Errorf("文件和目录重名：%s", rel)
			}
		}
	}
	return nil
}

// Preserve the actual spelling of existing NFD parent directories on volumes
// that do not perform Unicode normalization themselves.
func portableDestination(root, rel string) (string, error) {
	if !vault.ValidRelative(rel) {
		return "", fs.ErrInvalid
	}
	base, err := vault.OpenExternalRoot(root)
	if err != nil {
		return "", err
	}
	defer base.Close()
	parts := strings.Split(rel, "/")
	dir := "."
	for i, name := range parts {
		dst := filepath.Join(dir, name)
		st, err := base.Lstat(dst)
		if err == nil {
			if st.Mode()&os.ModeSymlink != 0 {
				return "", fmt.Errorf("同步路径是符号链接：%s", dst)
			}
			dir = dst
			continue
		}
		if !os.IsNotExist(err) {
			return "", err
		}
		entries, err := fs.ReadDir(base.FS(), filepath.ToSlash(dir))
		if err != nil {
			return "", err
		}
		actual := ""
		for _, entry := range entries {
			if norm.NFC.String(entry.Name()) == name {
				if actual != "" || entry.Type()&os.ModeSymlink != 0 {
					return "", fmt.Errorf("同步路径重名或包含符号链接：%s", dst)
				}
				actual = entry.Name()
			}
		}
		if actual == "" {
			return filepath.Join(root, dir, filepath.FromSlash(strings.Join(parts[i:], "/"))), nil
		}
		dir = filepath.Join(dir, actual)
	}
	return filepath.Join(root, dir), nil
}
