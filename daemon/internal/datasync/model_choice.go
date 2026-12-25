package datasync

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const assistantPrefsRelative = "agent/assistant.json"

// The assistant normally migrates its own choice. A transfer can arrive before
// its first start, including on a fresh device with no choice. Save that state
// before installing any peer's legacy assistant.json or applying a deletion.
func (r Roots) preserveModelChoice() error {
	dir := filepath.Join(r.Data, "agent")
	dest := filepath.Join(dir, "model-choice.json")
	if err := safeWorkingPath(dest, r.Data); err != nil {
		return err
	}
	if st, err := os.Stat(dest); err == nil {
		if !st.Mode().IsRegular() {
			return errors.New("设备模型配置不是常规文件")
		}
		return nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	legacy := filepath.Join(r.Data, filepath.FromSlash(assistantPrefsRelative))
	if err := safeWorkingPath(legacy, r.Data); err != nil {
		return err
	}
	old := map[string]json.RawMessage{}
	if err := ReadFolderIndex(legacy, &old); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	choice := map[string]json.RawMessage{"version": json.RawMessage("1")}
	for _, field := range []string{"provider", "model", "vision"} {
		if value, ok := old[field]; ok {
			choice[field] = value
		}
	}
	data, err := json.Marshal(choice)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	err = filecommit.Create(root, "model-choice.json", bytes.NewReader(data), 0600)
	if errors.Is(err, os.ErrExist) {
		return nil // the host published its own choice first
	}
	return err
}
