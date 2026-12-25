package bootstrap

import (
	"context"
	"encoding/json"
	"errors"
	"os"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Save only the library selection. Other versions may own additional fields.
// A damaged selection must never silently start a different library.
func selectLibrary(ctx context.Context, opts Options) (string, error) {
	dir, err := os.OpenRoot(opts.DataDir)
	if err != nil {
		return "", err
	}
	defer dir.Close()
	const name = "config.json"
	fields := make(map[string]json.RawMessage)
	if _, err = vault.ReadLibraryJSON(ctx, dir, name, 0, &fields); err != nil && !errors.Is(err, os.ErrNotExist) {
		return "", err
	}
	if fields == nil {
		return "", vault.ErrInvalidRecord
	}
	var selected string
	if raw, ok := fields["library_root"]; ok {
		var stored *string
		if json.Unmarshal(raw, &stored) != nil || stored == nil {
			return "", vault.ErrInvalidRecord
		}
		selected = *stored
	}
	if opts.Library != "" {
		selected = opts.Library
	}
	if selected == "" {
		selected = opts.DefaultLibrary
	}
	fields["library_root"], err = json.Marshal(selected)
	if err != nil {
		return "", err
	}
	data, err := json.MarshalIndent(fields, "", "  ")
	if err != nil {
		return "", err
	}
	if err = filecommit.PrivateBytes(dir, name, data); err != nil {
		return "", err
	}
	return selected, nil
}
