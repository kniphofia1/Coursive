package spaces

import (
	"encoding/hex"
	"io/fs"
	"path"
	"strconv"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/portable"
	"golang.org/x/text/cases"
	"golang.org/x/text/unicode/norm"
)

// DirectoryKey freezes the creation title. Renaming changes only display
// metadata, so a device with pending writes never needs to rebase paths.
func DirectoryKey(library, kind, id, title string) string {
	return portable.Component(title, strings.TrimSuffix(kind, "-key"), 32, 72) + "-" + Key(library, kind, id)[:12]
}

func IsDirectoryKey(k string) bool {
	i := len(k) - 13
	if i < 1 || i > 72 || k[i] != '-' || portable.Component(k[:i], "", 32, 72) != k[:i] {
		return false
	}
	_, err := hex.DecodeString(k[i+1:])
	return err == nil && k[i+1:] == strings.ToLower(k[i+1:])
}

func matchesKey(k, library, kind, id string) bool {
	return IsDirectoryKey(k) && strings.HasSuffix(k, Key(library, kind, id)[:12])
}

func folded(name string) string { return cases.Fold().String(norm.NFC.String(name)) }

// MaterialPaths reserves names for one Space, including pending writes.
// Callers allocate in source order and publish against the same snapshot.
type MaterialPaths map[string]Material

func NewMaterialPaths(s Space) MaterialPaths {
	paths := MaterialPaths{}
	for _, m := range s.Materials {
		paths[folded(m.Path)] = m
	}
	return paths
}

func validMaterialPath(name string) bool {
	if !strings.HasPrefix(name, "materials/") || !fs.ValidPath(name) || !norm.NFC.IsNormalString(name) {
		return false
	}
	for _, seg := range strings.Split(name, "/") {
		if strings.HasPrefix(seg, ".") || !portable.ValidComponent(seg) {
			return false
		}
	}
	return true
}

func (p MaterialPaths) Allocate(folder, name, hash string) string {
	leaf := portable.Filename(name)
	ext := path.Ext(leaf)
	if len(ext) > 24 {
		ext = ""
	}
	stem := strings.TrimSuffix(leaf, ext)
	switch strings.ToLower(leaf) {
	case "library.migrating", "library.v4.bak", "library.db", "device.db", "learning.db", "sync.json", "keys.json", "seal.key", "auth.json", "notes":
		stem = "_" + stem
	}
	for _, suffix := range []string{".db-shm", ".db-wal", ".part", ".part.json", ".tmp", ".moving"} {
		if strings.HasSuffix(strings.ToLower(leaf), suffix) {
			ext += ".asset"
			break
		}
	}
	dir := "materials/"
	if folder != "" {
		dir += folder + "/"
	}
	for n := 0; ; n++ {
		suffix := ""
		if n > 0 {
			suffix = "-" + hash[:12]
		}
		if n > 1 {
			suffix += "-" + strconv.Itoa(n)
		}
		rel := dir + stem + suffix + ext
		key := folded(rel)
		existing, ok := p[key]
		if !ok {
			p[key] = Material{Path: rel, Hash: hash}
			return rel
		}
		if existing.Hash == hash {
			return existing.Path
		}
	}
}
