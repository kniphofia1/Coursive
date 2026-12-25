package legacy

import (
	"context"
	"errors"
	"io/fs"
	"os"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// Device input is deliberately narrow. Do not enumerate the data directory,
// which also holds credentials, provider caches and connection settings.
func DeviceFiles(ctx context.Context, device *os.Root) ([]File, error) {
	if device == nil {
		return nil, nil
	}
	const dir = "agent/sessions"
	d, err := vault.Directory(device, dir, false)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer d.Close()
	var files []File
	add := func(name string) error {
		hash, size, e := vault.Digest(ctx, device, name)
		if e != nil {
			return e
		}
		files = append(files, File{Name: name, Hash: hash, Size: size})
		return nil
	}
	if err = fs.WalkDir(d.FS(), ".", func(name string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err = ctx.Err(); err != nil {
			return err
		}
		if entry.IsDir() {
			return nil
		}
		if !entry.Type().IsRegular() {
			return fs.ErrInvalid
		}
		if !strings.HasSuffix(name, ".jsonl") {
			return nil
		}
		return add(dir + "/" + name)
	}); err != nil {
		return nil, err
	}
	if len(files) > 0 {
		if err = add("agent/sessions-meta.json"); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return nil, err
		}
	}
	return files, nil
}

func (t *Tree) AttachDevice(ctx context.Context, d *os.Root) error {
	files, err := DeviceFiles(ctx, d)
	if err != nil {
		return err
	}
	t.device = d
	t.external = map[string]bool{}
	source := make(map[string]File, len(t.Files))
	for _, f := range t.Files {
		source[f.Name] = f
	}
	for _, f := range files {
		if existing, ok := source[f.Name]; ok {
			if existing != f {
				return errors.New("ambiguous assistant session input")
			}
			continue
		}
		t.Files = append(t.Files, f)
		t.external[f.Name] = true
	}
	return nil
}

// IsDeviceInputPath reports whether name is one of the narrow paths
// DeviceFiles may attach from the device data directory.
func IsDeviceInputPath(name string) bool {
	return name == "agent/sessions-meta.json" ||
		(strings.HasPrefix(name, "agent/sessions/") && strings.HasSuffix(name, ".jsonl"))
}

func (t *Tree) IsExternal(name string) bool {
	return t.external[name]
}

func (t *Tree) Source(name string) *os.Root {
	if t.external[name] {
		return t.device
	}
	return t.Root
}

func (t *Tree) CheckInputs(ctx context.Context) error {
	return t.CheckInputsProgress(ctx, nil)
}

func (t *Tree) CheckInputsProgress(ctx context.Context, onFile func(int)) error {
	files, err := ScanProgress(ctx, t.Root, onFile)
	if err != nil {
		return err
	}
	check := Tree{Root: t.Root, Files: files}
	if err = check.AttachDevice(ctx, t.device); err != nil {
		return err
	}
	if !slices.Equal(check.Files, t.Files) {
		return spaces.ErrGraph
	}
	return nil
}
