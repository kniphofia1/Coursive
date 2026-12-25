package vault

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Read one regular JSON file from the retained library root. A zero limit
// retains the full-file behavior of snapshots that have no format size cap.
func ReadLibraryJSON(ctx context.Context, root *os.Root, rel string, maxBytes int64, view any) ([]byte, error) {
	f, err := OpenFile(root, rel)
	if errors.Is(err, fs.ErrInvalid) {
		return nil, ErrInvalidRecord
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	before, err := f.Stat()
	if err != nil {
		return nil, err
	}
	raw, err := readBounded(ctx, f, maxBytes)
	if err != nil {
		return nil, err
	}
	current, err := root.Lstat(rel)
	if err != nil || !os.SameFile(before, current) || before.Size() != current.Size() || !before.ModTime().Equal(current.ModTime()) {
		return nil, fmt.Errorf("%w：%s", ErrRecordChanged, rel)
	}
	if err := json.Unmarshal(raw, view); err != nil {
		return nil, ErrInvalidRecord
	}
	return raw, nil
}

func WriteJSON(path string, v any) error {
	dir, err := os.OpenRoot(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer dir.Close()
	return WriteRootedJSON(dir, filepath.Base(path), v)
}

func WriteRootedJSON(dir *os.Root, name string, v any) error {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	return filecommit.Replace(dir, name, bytes.NewReader(append(b, '\n')), 0644)
}

var ErrInvalidRecord = errors.New("无效的数据记录")
var ErrRecordChanged = errors.New("资料已变化，请重新读取后再试")
var ErrRecordLimit = errors.New("数据记录超过限制")

func readBounded(ctx context.Context, f *os.File, limit int64) ([]byte, error) {
	var reader io.Reader = cancellable{ctx, f}
	if limit > 0 {
		reader = io.LimitReader(reader, limit+1)
	}
	b, err := io.ReadAll(reader)
	if limit > 0 && int64(len(b)) > limit {
		return nil, ErrRecordLimit
	}
	return b, err
}
