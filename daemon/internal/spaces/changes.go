package spaces

import (
	"errors"
	"io/fs"
	"os"
	"path"
	"strings"
)

// FileChanges is the receipt for published paths, relative to the library.
// True means the file was removed. Never infer removal from a missing peer.
type FileChanges map[string]bool

// ChangeSet uses portable entity IDs, never the human-readable directory keys.
type ChangeSet struct {
	Files                                               FileChanges
	Spaces, Canvases, Materials, Conversations, Deleted map[string]bool
}

func (f FileChanges) Resolve(before, after *Graph) ChangeSet {
	c := ChangeSet{f, map[string]bool{}, map[string]bool{}, map[string]bool{}, map[string]bool{}, map[string]bool{}}
	dirs := map[string]bool{}
	for p := range f {
		for d := path.Dir(p); d != "." && d != "/"; d = path.Dir(d) {
			dirs[d] = true
		}
	}
	for _, g := range []*Graph{before, after} {
		for id, s := range g.Spaces {
			if _, ok := f[s.Dir()+"/space.json"]; ok {
				c.Spaces[id] = true
				if after.Spaces[id].ID == "" {
					c.Deleted[id] = true
				}
			}
			for _, m := range s.Materials {
				if _, ok := f[s.Dir()+"/"+m.Path]; ok || before.Materials[m.ID] != after.Materials[m.ID] {
					c.Materials[m.ID] = true
					if after.Materials[m.ID].ID == "" {
						c.Deleted[m.ID] = true
					}
				}
			}
		}
		for id, b := range g.Canvases {
			if dirs[b.Dir(g.Spaces[b.SpaceID])] {
				c.Canvases[id] = true
				if after.Canvases[id].ID == "" {
					c.Deleted[id] = true
				}
			}
		}
		for key, t := range g.Conversations {
			if dirs[t.Dir(g.Format, g.Spaces[t.SpaceID])] {
				c.Conversations[t.ID] = true
				if after.Conversations[key].ID == "" {
					c.Deleted[t.ID] = true
				}
			}
		}
	}
	return c
}

// RefreshChanges reuses immutable structural records and the graph validator.
// Only changed structural files are read. A racing publication forces retry.
func (c *Catalog) RefreshChanges(root *os.Root, files FileChanges) (ChangeSet, error) {
	old := c.Snapshot()
	format, err := Inspect(root)
	if err != nil || format != old.Format {
		return ChangeSet{}, ErrGraph
	}
	records := map[string]any{}
	for _, s := range old.Spaces {
		records[s.Dir()+"/space.json"] = s
	}
	for _, b := range old.Canvases {
		records[b.Dir(old.Spaces[b.SpaceID])+"/canvas.json"] = b
	}
	for _, t := range old.Conversations {
		records[t.Dir(format, old.Spaces[t.SpaceID])+"/conversation.json"] = t
	}
	structural := false
	for p := range files {
		if !fs.ValidPath(p) || !strings.HasPrefix(p, "spaces/") {
			return ChangeSet{}, ErrGraph
		}
		parts := strings.Split(p, "/")
		if !(len(parts) == 3 && parts[2] == "space.json" || len(parts) == 5 && (parts[2] == "canvases" && parts[4] == "canvas.json" || parts[2] == "conversations" && parts[4] == "conversation.json")) {
			continue
		}
		structural = true
		// Re-read even a tombstone: a local writer may have recreated this entity.
		if _, err := root.Lstat(p); errors.Is(err, fs.ErrNotExist) {
			delete(records, p)
		} else if err != nil {
			return ChangeSet{}, err
		} else {
			records[p] = nil
		}
	}
	if !structural {
		return files.Resolve(old, old), nil
	}
	children := map[string][]string{}
	for p := range records {
		d := path.Dir(path.Dir(p))
		children[d] = append(children[d], p)
	}
	next, err := Validate(format, func(p string, v any) error {
		switch dst := v.(type) {
		case *Space:
			if x, ok := records[p].(Space); ok {
				*dst = x
				return nil
			}
		case *Canvas:
			if x, ok := records[p].(Canvas); ok {
				*dst = x
				return nil
			}
		case *Conversation:
			if x, ok := records[p].(Conversation); ok {
				*dst = x
				return nil
			}
		}
		return Read(root, p, v)
	}, func(d, leaf string, visit func(string) error) error {
		for _, p := range children[d] {
			if path.Base(p) != leaf {
				return ErrGraph
			}
			if err := visit(p); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return ChangeSet{}, err
	}
	delta := files.Resolve(old, next)
	c.publish.Lock()
	defer c.publish.Unlock()
	if !c.current.CompareAndSwap(old, next) {
		return ChangeSet{}, ErrChanged
	}
	return delta, nil
}
