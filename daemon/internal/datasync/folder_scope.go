package datasync

import (
	"errors"
	"fmt"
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
	entries, err := os.ReadDir(dir)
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

func safeWorkingPath(abs, root string) error {
	rel, e := filepath.Rel(root, abs)
	if e != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return errors.New("文件超出工作目录")
	}
	cur := root
	for _, part := range strings.Split(rel, string(filepath.Separator)) {
		cur = filepath.Join(cur, part)
		st, e := os.Lstat(cur)
		if os.IsNotExist(e) {
			continue
		}
		if e != nil {
			return e
		}
		if st.Mode()&os.ModeSymlink != 0 {
			return errors.New("同步目标不可包含符号链接")
		}
	}
	return nil
}
