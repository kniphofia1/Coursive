package spaces

import (
	"context"
	"errors"
	"io/fs"
	"maps"
	"os"
	"path"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// Installation describes a private extraction. The caller has already
// verified every digest against the archive, including any reused material.
type Installation struct {
	Base     *Graph
	Board    Canvas
	Stage    string
	NewFiles map[string]Material
	Chats    []Conversation
	replaces string
}

func (c *Catalog) Install(ctx context.Context, root *os.Root, in Installation) (err error) {
	g, b := in.Base, in.Board
	s, ok := g.Spaces[b.SpaceID]
	if !ok || !validID(b.ID) || g.Canvases[b.ID].SpaceID != in.replaces || !matchesKey(b.Key, g.Format.LibraryID, "canvas", b.ID) ||
		!fs.ValidPath(in.Stage) || path.Dir(in.Stage) != s.Dir()+"/.incoming" {
		return ErrGraph
	}
	next := *g
	next.Spaces = maps.Clone(g.Spaces)
	next.Materials = maps.Clone(g.Materials)
	next.Conversations = maps.Clone(g.Conversations)
	next.Canvases = maps.Clone(g.Canvases)
	s.Materials = slices.Clone(s.Materials)
	type move struct{ from, to string }
	moves := []move{}
	if in.replaces != "" {
		before := g.Canvases[b.ID]
		if before.SpaceID == s.ID {
			return ErrGraph
		}
		old := g.Spaces[before.SpaceID]
		moves = append(moves, move{before.Dir(old), in.Stage + "/previous-board"})
		for key, chat := range g.Conversations {
			if chat.CanvasID == b.ID {
				moves = append(moves, move{chat.Dir(g.Format, old), in.Stage + "/previous-" + key})
				delete(next.Conversations, key)
			}
		}
	}
	occupied := NewMaterialPaths(s)
	for _, from := range slices.Sorted(maps.Keys(in.NewFiles)) {
		m := in.NewFiles[from]
		if !fs.ValidPath(from) || !strings.HasPrefix(from, in.Stage+"/assets/") || !fs.ValidPath(m.Path) ||
			m.SpaceID != s.ID || !validMaterialPath(m.Path) || !validHash(m.Hash) || occupied[folded(m.Path)].Path != "" || next.Materials[m.ID].ID != "" ||
			m.ID != Key(g.Format.LibraryID, "material-content", s.ID+"/"+m.Hash) {
			return ErrGraph
		}
		occupied[folded(m.Path)] = m
		s.Materials = append(s.Materials, m)
		next.Materials[m.ID] = m
		moves = append(moves, move{from, s.Dir() + "/" + m.Path})
	}
	for _, chat := range in.Chats {
		key := chat.Key(g.Format)
		if !validID(chat.ID) || chat.CanvasID != b.ID || chat.SpaceID != s.ID || chat.Kind != "canvas" || next.Conversations[key].ID != "" {
			return ErrGraph
		}
		next.Conversations[key] = chat
		moves = append(moves, move{in.Stage + "/chats/" + key, chat.Dir(g.Format, s)})
	}
	next.Spaces[s.ID] = s
	next.Canvases[b.ID] = b
	moves = append(moves, move{in.Stage + "/board", b.Dir(s)})
	c.publish.Lock()
	defer c.publish.Unlock()
	if g != c.Snapshot() {
		return ErrChanged
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	done := 0
	defer func() {
		if err == nil {
			return
		}
		for i := done - 1; i >= 0; i-- {
			err = errors.Join(err, vault.At(root).Rename(moves[i].to, moves[i].from))
		}
	}()
	for _, m := range moves {
		dir, e := vault.Directory(root, path.Dir(m.to), true)
		if e != nil {
			return e
		}
		dir.Close()
		if _, e := root.Lstat(m.to); !errors.Is(e, fs.ErrNotExist) {
			return errors.Join(fs.ErrExist, e)
		}
		if e := vault.At(root).Rename(m.from, m.to); e != nil {
			return e
		}
		done++
	}
	if len(in.NewFiles) > 0 {
		if err = Write(root, s.Dir()+"/space.json", s); err != nil {
			return err
		}
	}
	c.current.Store(&next)
	return nil
}
