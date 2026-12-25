package datasync

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const taskIndexRelative = "agent/tasks.json"
const TaskIndexLimit = folderRecordLimit

var (
	ErrTaskIndexChanged = errors.New("定时任务已从其他设备更新，请重新操作")
	ErrTaskIndexInvalid = errors.New("定时任务清单格式无效")
)

// PublishTaskIndex compares the snapshot Node used with the current file.
// Sync and restore use the same gate and cannot replace the file between
// comparison and publication. An empty expected digest means no file exists.
func (s *Service) PublishTaskIndex(ctx context.Context, expected string, data []byte) error {
	var envelope struct {
		Schema string          `json:"schema"`
		Tasks  json.RawMessage `json:"tasks"`
	}
	if int64(len(data)) > TaskIndexLimit || json.Unmarshal(data, &envelope) != nil || envelope.Schema != "coursive/tasks@1" {
		return ErrTaskIndexInvalid
	}
	tasks := bytes.TrimSpace(envelope.Tasks)
	if len(tasks) == 0 || tasks[0] != '[' {
		return ErrTaskIndexInvalid
	}
	return s.WaitForLibraryWrite(ctx, func() error {
		path := filepath.Join(s.Roots.Data, filepath.FromSlash(taskIndexRelative))
		if err := safeWorkingPath(path, s.Roots.Data); err != nil {
			return err
		}
		current, err := hashFile(path)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		if current != expected {
			return ErrTaskIndexChanged
		}
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			return err
		}
		return filecommit.WriteFile(path, data, 0600)
	})
}
