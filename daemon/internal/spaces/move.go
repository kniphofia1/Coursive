package spaces

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// MoveCanvas stages a new copy of the entire history and its conversations.
// Other boards may share the source material, so no originals are unlinked.
// The caller holds the board write lease. Install compares the structural
// generation again before publishing any files.
func (c *Catalog) MoveCanvas(ctx context.Context, root *os.Root, id, target string, links []string) error {
	g := c.Snapshot()
	before, ok := g.Canvases[id]
	dest := g.Spaces[target]
	if !ok || dest.State != "active" {
		return ErrGraph
	}
	if _, bound := g.Source(before); bound {
		return ErrGraph
	}
	if before.SpaceID == target {
		return nil
	}
	from := g.Spaces[before.SpaceID]
	after := before
	after.SpaceID = target
	after.LinkedSpaces = slices.Clone(links)
	stage := dest.Dir() + "/.incoming/move-" + before.Key
	parent, e := vault.Directory(root, path.Dir(stage), true)
	if e != nil {
		return e
	}
	defer parent.Close()
	if err := vault.At(parent).Mkdir(path.Base(stage), 0700); err != nil {
		return err
	}
	defer vault.At(root).RemoveAll(stage)
	in := Installation{Base: g, Board: after, Stage: stage, NewFiles: map[string]Material{}, replaces: from.ID}
	m := relocation{paths: NewMaterialPaths(dest), ctx: ctx, root: root, in: &in, from: from, to: dest, refs: map[string]Material{}, moved: map[string]Material{}}
	for _, f := range from.Materials {
		m.refs[f.Path] = f
		m.refs[f.ID] = f
	}
	if e = m.copyTree(before.Dir(from), stage+"/board", "canvas.json"); e != nil {
		return e
	}
	if e = Write(root, stage+"/board/canvas.json", in.Board); e != nil {
		return e
	}
	for key, conv := range g.Conversations {
		if conv.CanvasID != id {
			continue
		}
		dir := stage + "/chats/" + key
		if e = m.copyTree(conv.Dir(g.Format, from), dir, "conversation.json"); e != nil {
			return e
		}
		conv.SpaceID = target
		if e = Write(root, dir+"/conversation.json", conv); e != nil {
			return e
		}
		in.Chats = append(in.Chats, conv)
	}
	return c.Install(ctx, root, in)
}

type relocation struct {
	paths       MaterialPaths
	ctx         context.Context
	root        *os.Root
	in          *Installation
	from, to    Space
	refs, moved map[string]Material
}

func (m *relocation) material(orig Material) (Material, error) {
	if next, ok := m.moved[orig.Hash]; ok {
		return next, nil
	}
	for _, next := range m.to.Materials {
		if next.Hash != orig.Hash {
			continue
		}
		digest, size, err := vault.Digest(m.ctx, m.root, m.to.Dir()+"/"+next.Path)
		if err != nil {
			return Material{}, err
		}
		if digest != orig.Hash || size != orig.Size {
			return Material{}, ErrChanged
		}
		m.moved[orig.Hash] = next
		return next, nil
	}
	id := Key(m.in.Base.Format.LibraryID, "material-content", m.to.ID+"/"+orig.Hash)
	next := Material{ID: id, SpaceID: m.to.ID, Hash: orig.Hash, Size: orig.Size, Path: m.paths.Allocate("", path.Base(orig.Path), orig.Hash)}
	blob := m.in.Stage + "/assets/" + id
	if err := vault.Stage(m.ctx, m.root, m.from.Dir()+"/"+orig.Path, m.root, blob, false); err != nil {
		return Material{}, err
	}
	hash, n, err := vault.Digest(m.ctx, m.root, blob)
	if err != nil {
		return Material{}, err
	}
	if hash != orig.Hash || n != orig.Size {
		return Material{}, ErrChanged
	}
	m.in.NewFiles[blob] = next
	m.moved[hash] = next
	return next, nil
}
func (m *relocation) relocate(v any) error {
	switch node := v.(type) {
	case []any:
		for _, v := range node {
			if e := m.relocate(v); e != nil {
				return e
			}
		}
	case map[string]any:
		for k, v := range node {
			str, ok := v.(string)
			if !ok {
				if err := m.relocate(v); err != nil {
					return err
				}
				continue
			}
			switch k {
			case "spaceId":
				if str == m.from.ID {
					node[k] = m.to.ID
				}
			case "source", "path", "document_id", "materialId", "original_path", "original", "representation", "course_path":
				if f, exists := m.refs[str]; exists {
					next, e := m.material(f)
					if e != nil {
						return e
					}
					if str == f.ID {
						node[k] = next.ID
					} else {
						node[k] = next.Path
					}
				}
			}
		}
	}
	return nil
}
func (m *relocation) rewrite(key string, raw []byte) ([]byte, error) {
	if strings.HasPrefix(key, "bodies/") || strings.HasPrefix(key, "ink/") || strings.HasPrefix(key, "orders/") {
		return raw, nil
	}
	var value any
	d := json.NewDecoder(bytes.NewReader(raw))
	d.UseNumber()
	if err := d.Decode(&value); err != nil {
		return nil, err
	}
	if err := m.relocate(value); err != nil {
		return nil, err
	}
	return json.Marshal(value)
}

func (m *relocation) copyTree(dir, out, meta string) error {
	return fs.WalkDir(m.root.FS(), dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err = m.ctx.Err(); err != nil {
			return err
		}
		rel := strings.TrimPrefix(p, dir+"/")
		if p == dir || rel == meta {
			return nil
		}
		if d.Type()&fs.ModeSymlink != 0 {
			return ErrGraph
		}
		if d.IsDir() {
			if rel == canvasfiles.Directory {
				src, e := vault.Directory(m.root, p, false)
				if e != nil {
					return e
				}
				defer src.Close()
				dst, e := vault.Directory(m.root, out+"/"+rel, true)
				if e != nil {
					return e
				}
				defer dst.Close()
				entries, e := fs.ReadDir(src.FS(), ".")
				if e != nil {
					return e
				}
				if len(entries) == 0 {
					return fs.SkipDir
				}
				aliases, e := canvasfiles.Repack(m.ctx, src, dst, m.rewrite)
				if e != nil {
					return e
				}
				for old, previous := range m.in.Board.Revisions {
					if next, ok := aliases[previous]; ok {
						aliases[old] = next
					}
				}
				m.in.Board.Revisions = aliases
				return fs.SkipDir
			}
			return nil
		}
		if !d.Type().IsRegular() || !fs.ValidPath(rel) {
			return ErrGraph
		}
		to := out + "/" + rel
		if rel == "tree.json" || (strings.HasPrefix(rel, "study-drafts/") || strings.HasPrefix(rel, "drafts/")) && path.Ext(rel) == ".json" {
			raw, e := m.root.ReadFile(p)
			if e != nil {
				return e
			}
			raw, e = m.rewrite(rel, raw)
			if e != nil {
				return e
			}
			parent, e := vault.Directory(m.root, path.Dir(to), true)
			if e != nil {
				return e
			}
			return errors.Join(parent.Close(), vault.Publish(m.root, to, raw))
		}
		return vault.Stage(m.ctx, m.root, p, m.root, to, false)
	})
}
