package spaces

import (
	"errors"
	"io/fs"
	"maps"
	"os"
	"path"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func (g *Graph) Conversation(boardID, id string) (Conversation, string, error) {
	b, ok := g.Canvases[boardID]
	if !ok || !validID(id) {
		return Conversation{}, "", ErrGraph
	}
	s := g.Spaces[b.SpaceID]
	conv := Conversation{ID: id, SpaceID: s.ID, CanvasID: b.ID, Kind: "canvas"}
	if existing, ok := g.Conversations[conv.Key(g.Format)]; ok && existing != conv {
		return Conversation{}, "", ErrGraph
	}
	return conv, conv.Dir(g.Format, s), nil
}

func (c *Catalog) WriteTree(root *os.Root, conv Conversation, data []byte) error {
	c.publish.Lock()
	defer c.publish.Unlock()
	g := c.Snapshot()
	expected, dir, err := g.Conversation(conv.CanvasID, conv.ID)
	if err != nil || expected != conv {
		return ErrGraph
	}
	key := conv.Key(g.Format)
	if _, ok := g.Conversations[key]; ok {
		return vault.Publish(root, dir+"/tree.json", data)
	}
	if _, err := root.Lstat(dir); !errors.Is(err, fs.ErrNotExist) {
		return errors.Join(err, fs.ErrExist)
	}
	stage := path.Dir(dir) + "/.chat-" + key
	staging, err := vault.Directory(root, stage, true)
	if err != nil {
		return err
	}
	// Flush the two independent files together. Close the staging directory
	// only after both writes return, before making the conversation visible.
	metadata := make(chan error, 1)
	go func() { metadata <- Write(staging, "conversation.json", conv) }()
	treeErr := vault.Publish(staging, "tree.json", data)
	metaErr := <-metadata
	if err := errors.Join(treeErr, metaErr, staging.Close()); err != nil {
		return err
	}
	if err := vault.At(root).Rename(stage, dir); err != nil {
		return err
	}
	next := *g
	next.Conversations = maps.Clone(g.Conversations)
	next.Conversations[key] = conv
	c.current.Store(&next)
	return nil
}

func (g *Graph) WalkTrees(boardID string, visit func(Conversation, string) error) error {
	b, ok := g.Canvases[boardID]
	if !ok {
		return fs.ErrNotExist
	}
	s := g.Spaces[b.SpaceID]
	for _, conv := range g.Conversations {
		if conv.CanvasID != boardID || conv.Kind != "canvas" {
			continue
		}
		if err := visit(conv, conv.Dir(g.Format, s)+"/tree.json"); err != nil {
			return err
		}
	}
	return nil
}

// RemoveBoard detaches a board and its conversations before cleaning up any
// data. Shared material originals remain in the owning space.
func (c *Catalog) RemoveBoard(root *os.Root, id string) (err error) {
	c.publish.Lock()
	defer c.publish.Unlock()
	g := c.Snapshot()
	b, ok := g.Canvases[id]
	if !ok {
		return fs.ErrNotExist
	}
	if _, bound := g.Source(b); bound {
		return ErrGraph
	}
	owner := g.Spaces[b.SpaceID]
	stage := owner.Dir() + "/.remove-" + b.Key
	if err = vault.At(root).Mkdir(stage, 0700); err != nil {
		return err
	}
	next := *g
	next.Canvases = maps.Clone(g.Canvases)
	next.Conversations = maps.Clone(g.Conversations)
	delete(next.Canvases, id)
	moves := [][2]string{{b.Dir(owner), stage + "/board"}}
	for k, chat := range g.Conversations {
		if chat.CanvasID == id {
			moves = append(moves, [2]string{chat.Dir(g.Format, owner), stage + "/" + k})
			delete(next.Conversations, k)
		}
	}
	for i, m := range moves {
		if err = vault.At(root).Rename(m[0], m[1]); err != nil {
			for j := i - 1; j >= 0; j-- {
				err = errors.Join(err, vault.At(root).Rename(moves[j][1], moves[j][0]))
			}
			return errors.Join(err, vault.At(root).Remove(stage))
		}
	}
	c.current.Store(&next)
	return vault.At(root).RemoveAll(stage)
}
