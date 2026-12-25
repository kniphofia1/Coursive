package spaces

import (
	"context"
	"errors"
	"io/fs"
	"os"
	"path"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// ResolveMaterial confines space-relative references to the owning space.
// An identical filename in a linked space conveys no access.
func (g *Graph) ResolveMaterial(boardID, rel string) (Material, error) {
	b, ok := g.Canvases[boardID]
	if !ok {
		return Material{}, fs.ErrNotExist
	}
	for _, m := range g.Spaces[b.SpaceID].Materials {
		if m.Path == rel {
			return m, nil
		}
	}
	return Material{}, fs.ErrNotExist
}

func (g *Graph) OpenMaterial(root *os.Root, boardID, rel string) (*os.File, error) {
	m, err := g.ResolveMaterial(boardID, rel)
	if err != nil {
		return nil, err
	}
	return vault.OpenFile(root, g.Spaces[m.SpaceID].Dir()+"/"+m.Path)
}

// AdoptMaterial takes a private file staged on this volume. The bytes are
// never exposed at a canvas path. Identical content reuses the first entry.
// Callers own cleanup of the staging tree, including any unconsumed file.
func (c *Catalog) AdoptMaterial(ctx context.Context, root *os.Root, spaceID, stage, filename, expected string) (Material, error) {
	if !fs.ValidPath(stage) || !fs.ValidPath(filename) || path.Base(filename) != filename || filename == "." || len(filename) > 220 || strings.ContainsAny(filename, "<>:\"|?*\\\x00") || strings.TrimRight(filename, " .") != filename {
		return Material{}, fs.ErrInvalid
	}
	g := c.Snapshot()
	s, ok := g.Spaces[spaceID]
	if !ok || !strings.HasPrefix(stage, s.Dir()+"/.incoming/") {
		return Material{}, fs.ErrInvalid
	}
	digest, size, err := vault.Digest(ctx, root, stage)
	if err != nil {
		return Material{}, err
	}
	if expected != "" && digest != expected {
		return Material{}, ErrChanged
	}
	id := Key(g.Format.LibraryID, "material-content", spaceID+"/"+digest)
	m := Material{ID: id, SpaceID: spaceID, Hash: digest, Size: size}
	for {
		snapshot := c.Snapshot()
		s, ok = snapshot.Spaces[spaceID]
		if !ok {
			return Material{}, fs.ErrNotExist
		}
		var existing Material
		for _, v := range s.Materials {
			if v.Hash == digest && v.Size == size {
				existing = v
				break
			}
		}
		if existing.ID != "" {
			current, n, e := vault.Digest(ctx, root, s.Dir()+"/"+existing.Path)
			if e != nil {
				return Material{}, e
			}
			if current != digest || n != size {
				return Material{}, ErrChanged
			}
			if c.Snapshot().Materials[existing.ID] != existing {
				continue
			}
			return existing, nil
		}
		m.Path = NewMaterialPaths(s).Allocate("", filename, digest)
		err = c.publishMaterial(ctx, root, snapshot, m, stage)
		if errors.Is(err, ErrChanged) {
			continue
		}
		return m, err
	}
}
func (c *Catalog) publishMaterial(ctx context.Context, root *os.Root, g *Graph, m Material, stage string) error {
	c.publish.Lock()
	defer c.publish.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	if c.Snapshot() != g {
		return ErrChanged
	}
	s := g.Spaces[m.SpaceID]
	final := s.Dir() + "/" + m.Path
	dir, err := vault.Directory(root, path.Dir(final), true)
	if err != nil {
		return err
	}
	defer dir.Close()
	if _, err := root.Lstat(final); !errors.Is(err, fs.ErrNotExist) {
		return errors.Join(fs.ErrExist, err)
	}
	if err := vault.At(root).Rename(stage, final); err != nil {
		return err
	}
	if err := vault.Sync(dir); err != nil {
		return errors.Join(err, vault.At(root).Rename(final, stage))
	}
	s.Materials = append(s.Materials[:len(s.Materials):len(s.Materials)], m)
	if err := Write(root, s.Dir()+"/space.json", s); err != nil {
		return errors.Join(err, vault.At(root).Rename(final, stage))
	}
	c.putSpace(g, s)
	return nil
}
