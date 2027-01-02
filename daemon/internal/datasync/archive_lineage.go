package datasync

import (
	"archive/zip"
	"encoding/json"
	"fmt"
	"os"
	"path"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"golang.org/x/text/unicode/norm"
)

func (r Roots) archiveLibraryID() (string, error) {
	root, err := os.OpenRoot(r.Library)
	if err != nil {
		return "", err
	}
	defer root.Close()
	f, err := spaces.Inspect(root)
	if os.IsNotExist(err) {
		return "", nil
	}
	return f.LibraryID, err
}

// Project the structural records before any restore writes, including the
// first ordinary file in the ZIP. Old v5 backups had no libraryId field.
// Their directory keys still have to match the destination's marker.
func (r Roots) checkArchive(files []*zip.File, m BackupManifest, mode string) error {
	foreign := fmt.Errorf("%w：备份与当前资料库的空间标识不匹配，请在原资料库或同一资料库的副本中恢复", ErrNotBackup)
	root, err := os.OpenRoot(r.Library)
	if err != nil {
		return err
	}
	defer root.Close()
	var records = map[string]*zip.File{}
	required := map[string]bool{}
	for _, f := range files {
		if !strings.HasPrefix(f.Name, "library/spaces/") {
			continue
		}
		if _, ok := r.Abs(f.Name); !ok {
			continue
		}
		name := norm.NFC.String(strings.TrimPrefix(f.Name, "library/"))
		parts := strings.Split(name, "/")
		required[parts[1]] = true
		if len(parts) == 3 && parts[2] == "space.json" || len(parts) == 5 && (parts[2] == "canvases" && parts[4] == "canvas.json" || parts[2] == "conversations" && parts[4] == "conversation.json") {
			if records[name] != nil || f.UncompressedSize64 > 64<<20 {
				return ErrNotBackup
			}
			records[name] = f
		}
	}
	if len(required) == 0 {
		return nil
	}
	current, err := spaces.Open(root)
	if err != nil {
		return err
	}
	if m.LibraryID != "" && m.LibraryID != current.Format.LibraryID {
		return foreign
	}
	children := map[string]map[string]bool{}
	add := func(dir string) {
		parent := path.Dir(dir)
		if children[parent] == nil {
			children[parent] = map[string]bool{}
		}
		children[parent][dir] = true
	}
	for _, s := range current.Spaces {
		add(s.Dir())
	}
	for _, c := range current.Canvases {
		add(c.Dir(current.Spaces[c.SpaceID]))
	}
	for _, c := range current.Conversations {
		add(c.Dir(current.Format, current.Spaces[c.SpaceID]))
	}
	for key := range required {
		add("spaces/" + key)
	}
	for name := range records {
		add(path.Dir(name))
	}
	walk := func(dir, leaf string, visit func(string) error) error {
		for child := range children[dir] {
			if err := visit(child + "/" + leaf); err != nil {
				return err
			}
		}
		return nil
	}
	read := func(name string, value any) error {
		f := records[name]
		if f != nil {
			if mode != "" {
				abs, _ := r.Abs(f.Name)
				v := compare(r.Library, abs, int64(f.UncompressedSize64), f.Modified)
				if v == vSame || mode == "merge" && v == vOlder {
					return spaces.Read(root, name, value)
				}
			}
			data, err := readZip(f, 64<<20)
			if err != nil {
				return err
			}
			return json.Unmarshal(data, value)
		}
		return spaces.Read(root, name, value)
	}
	if _, err = spaces.Validate(current.Format, read, walk); err != nil {
		return foreign
	}
	return nil
}
