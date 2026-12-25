package spaces

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io/fs"
	"maps"
	"os"
	"path"
	"slices"
	"sync"
	"sync/atomic"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// Catalog publishes immutable snapshots. Readers pin one snapshot for a lookup.
// Content reads, hashing and staging happen before the publication lock.
type Catalog struct {
	publish sync.Mutex
	current atomic.Pointer[Graph]
}

func Load(root *os.Root) (*Catalog, error) {
	g, err := Open(root)
	if err != nil {
		return nil, err
	}
	c := new(Catalog)
	c.current.Store(g)
	return c, nil
}

// Initialize is for new libraries only. Callers must inspect the root before
// opening any index so that an existing unmarked library goes to the upgrader.
func Initialize(root *os.Root) (*Catalog, error) {
	var buf [16]byte
	if _, err := rand.Read(buf[:]); err != nil {
		return nil, err
	}
	return InitializeWithID(root, hex.EncodeToString(buf[:]))
}

// InitializeWithID bootstraps a blank replica of a known lineage. An existing
// marker always takes precedence and is never rewritten on open.
func InitializeWithID(root *os.Root, id string) (*Catalog, error) {
	if !validID(id) {
		return nil, ErrGraph
	}
	if _, e := root.Lstat(Marker); !errors.Is(e, fs.ErrNotExist) {
		return Load(root)
	}
	entries, err := fs.ReadDir(root.FS(), ".")
	if err != nil {
		return nil, err
	}
	for _, entry := range entries {
		switch entry.Name() {
		case ".DS_Store", "device.db", "device.db-wal", "device.db-shm", "learning.db", "learning.db-wal", "learning.db-shm", "library.db", "library.db-wal", "library.db-shm":
		default:
			return nil, ErrUnmarked
		}
	}
	f := Format{Version: Version, LibraryID: id}
	s := f.NewSpace("personal", "个人空间")
	if err = createSpace(root, s); err != nil {
		return nil, err
	}
	if err = Write(root, Marker, f); err != nil {
		return nil, err
	}
	return Load(root)
}

var ErrUnmarked = errors.New("unmarked library requires isolated upgrade")
var ErrChanged = errors.New("catalog changed while staging")

func (c *Catalog) Snapshot() *Graph { return c.current.Load() }

func (g *Graph) Personal() Space {
	return g.Spaces[g.Format.NewSpace("personal", "").ID]
}
func (g *Graph) Course(id string) (Space, bool) {
	if id == "" {
		return Space{}, false
	}
	for _, s := range g.Spaces {
		for _, source := range s.Sources {
			if source.CourseID == id && source.LectureID == "" {
				return s, true
			}
		}
	}
	return Space{}, false
}
func (g *Graph) Lecture(id string) (Canvas, bool) {
	if id == "" {
		return Canvas{}, false
	}
	for _, s := range g.Spaces {
		for _, source := range s.Sources {
			if source.LectureID == id {
				board, ok := g.Canvases[source.CanvasID]
				return board, ok
			}
		}
	}
	return Canvas{}, false
}

func (g *Graph) Source(board Canvas) (Source, bool) {
	for _, src := range g.Spaces[board.SpaceID].Sources {
		if src.CanvasID == board.ID && src.LectureID != "" {
			return src, true
		}
	}
	return Source{}, false
}

func createSpace(root *os.Root, s Space) error {
	for _, sub := range []string{"materials", "canvases", "conversations"} {
		dir, e := vault.Directory(root, s.Dir()+"/"+sub, true)
		if e != nil {
			return e
		}
		dir.Close()
	}
	return Write(root, s.Dir()+"/space.json", s)
}

func (c *Catalog) AddSpace(root *os.Root, s Space) (Space, error) {
	c.publish.Lock()
	defer c.publish.Unlock()
	g := c.Snapshot()
	if old, ok := g.Spaces[s.ID]; ok {
		return old, nil
	}
	if !validID(s.ID) || s.Key != DirectoryKey(g.Format.LibraryID, "space-key", s.ID, s.Title) || s.State != "active" || len(s.Materials) > 0 {
		return Space{}, ErrGraph
	}
	if err := createSpace(root, s); err != nil {
		return Space{}, err
	}
	c.putSpace(g, s)
	return s, nil
}

func (c *Catalog) putSpace(g *Graph, s Space) {
	next := *g
	next.Spaces = maps.Clone(g.Spaces)
	next.Spaces[s.ID] = s
	next.Materials = maps.Clone(g.Materials)
	for _, m := range g.Spaces[s.ID].Materials {
		delete(next.Materials, m.ID)
	}
	for _, m := range s.Materials {
		next.Materials[m.ID] = m
	}
	c.current.Store(&next)
}

// UpdateSpace applies a small metadata patch to the newest committed version.
// The callback must not block or perform I/O.
func (c *Catalog) UpdateSpace(root *os.Root, id string, patch func(*Space) error) error {
	c.publish.Lock()
	defer c.publish.Unlock()
	g := c.Snapshot()
	s, ok := g.Spaces[id]
	if !ok {
		return fs.ErrNotExist
	}
	s.Sources = slices.Clone(s.Sources)
	s.Materials = slices.Clone(s.Materials)
	s.Capabilities = slices.Clone(s.Capabilities)
	s.Schedule = slices.Clone(s.Schedule)
	if err := patch(&s); err != nil {
		return err
	}
	if s.ID != id || s.Key != g.Spaces[id].Key || !slices.Contains([]string{"active", "archived", "trashed"}, s.State) {
		return ErrGraph
	}
	for _, src := range s.Sources {
		if src.CanvasID != "" && g.Canvases[src.CanvasID].SpaceID != id {
			return ErrGraph
		}
	}
	if err := Write(root, s.Dir()+"/space.json", s); err != nil {
		return err
	}
	c.putSpace(g, s)
	return nil
}

// PublishCanvas installs a fully populated hidden sibling with one rename.
// A blank stage creates an empty canvas with its metadata only.
func (c *Catalog) PublishCanvas(root *os.Root, board Canvas, stage string) error {
	c.publish.Lock()
	defer c.publish.Unlock()
	g := c.Snapshot()
	s, ok := g.Spaces[board.SpaceID]
	if !ok || !validID(board.ID) || board.Key != DirectoryKey(g.Format.LibraryID, "canvas", board.ID, board.Title) {
		return ErrGraph
	}
	if _, ok := g.Canvases[board.ID]; ok {
		return fs.ErrExist
	}
	for _, id := range board.LinkedSpaces {
		if _, ok := g.Spaces[id]; !ok {
			return ErrGraph
		}
	}
	final := board.Dir(s)
	if _, err := root.Lstat(final); !errors.Is(err, fs.ErrNotExist) {
		return errors.Join(fs.ErrExist, err)
	}
	if stage == "" {
		stage = path.Dir(final) + "/.stage-" + board.Key
	}
	if path.Dir(stage) != path.Dir(final) || !fs.ValidPath(stage) || path.Base(stage)[0] != '.' {
		return ErrGraph
	}
	if err := Write(root, stage+"/canvas.json", board); err != nil {
		return err
	}
	if err := vault.At(root).Rename(stage, final); err != nil {
		return err
	}
	c.putCanvas(g, board)
	return nil
}

func (c *Catalog) putCanvas(g *Graph, b Canvas) {
	next := *g
	next.Canvases = maps.Clone(g.Canvases)
	next.Canvases[b.ID] = b
	c.current.Store(&next)
}
func (c *Catalog) UpdateCanvas(root *os.Root, id string, patch func(*Canvas) error) error {
	c.publish.Lock()
	defer c.publish.Unlock()
	g := c.Snapshot()
	board, ok := g.Canvases[id]
	if !ok {
		return fs.ErrNotExist
	}
	board.LinkedSpaces = slices.Clone(board.LinkedSpaces)
	board.Revisions = maps.Clone(board.Revisions)
	if err := patch(&board); err != nil {
		return err
	}
	before := g.Canvases[id]
	if board.ID != id || board.SpaceID != before.SpaceID || board.Key != before.Key {
		return ErrGraph
	}
	for _, link := range board.LinkedSpaces {
		if _, ok := g.Spaces[link]; !ok {
			return ErrGraph
		}
	}
	rel := board.Dir(g.Spaces[board.SpaceID]) + "/canvas.json"
	var fields map[string]json.RawMessage
	if err := Read(root, rel, &fields); err != nil {
		return err
	}
	base, err := json.Marshal(before)
	if err != nil {
		return err
	}
	var known map[string]json.RawMessage
	if err = json.Unmarshal(base, &known); err != nil {
		return err
	}
	for key := range known {
		delete(fields, key)
	}
	raw, err := json.Marshal(board)
	if err != nil {
		return err
	}
	if err = json.Unmarshal(raw, &fields); err != nil {
		return err
	}
	if err := Write(root, rel, fields); err != nil {
		return err
	}
	c.putCanvas(g, board)
	return nil
}

// ForgetCanvas is called after a successful detach. A late deletion must
// never discard a replacement at the same logical identity.
func (c *Catalog) ForgetCanvas(id string) {
	c.publish.Lock()
	defer c.publish.Unlock()
	g := c.Snapshot()
	next := *g
	next.Canvases = maps.Clone(g.Canvases)
	delete(next.Canvases, id)
	c.current.Store(&next)
}

// Refresh performs all disk traversal before publishing the new snapshot.
// A concurrent metadata commit forces a retry instead of discarding its work.
func (c *Catalog) Refresh(root *os.Root) error {
	before := c.Snapshot()
	next, err := Open(root)
	if err != nil {
		return err
	}
	if next.Format != before.Format {
		return ErrGraph
	}
	c.publish.Lock()
	defer c.publish.Unlock()
	if !c.current.CompareAndSwap(before, next) {
		return ErrChanged
	}
	return nil
}

// PrepareSchedules holds structural publication until the caller's journal
// settles. The returned completion must always run, including failed writes.
func (c *Catalog) PrepareSchedules(items map[string][]json.RawMessage, write func(string, any) error) (func(bool), error) {
	c.publish.Lock()
	g := c.Snapshot()
	next := *g
	next.Spaces = maps.Clone(g.Spaces)
	finish := func(commit bool) {
		if commit {
			c.current.Store(&next)
		}
		c.publish.Unlock()
	}
	for _, id := range slices.Sorted(maps.Keys(g.Spaces)) {
		s := g.Spaces[id]
		if len(items[id]) == 0 && len(s.Schedule) == 0 {
			continue
		}
		s.Schedule = items[id]
		if err := write(s.Dir()+"/space.json", s); err != nil {
			return finish, err
		}
		next.Spaces[id] = s
	}
	return finish, nil
}

// PrepareRemoval binds catalog withdrawal to the same disk journal as its
// originals. Interrupted uncommitted removals restore both records.
func (c *Catalog) PrepareRemoval(paths map[string]bool, write func(string, any) error) (func(bool), error) {
	c.publish.Lock()
	g := c.Snapshot()
	next := *g
	next.Spaces = maps.Clone(g.Spaces)
	next.Materials = maps.Clone(g.Materials)
	finish := func(ok bool) {
		if ok {
			c.current.Store(&next)
		}
		c.publish.Unlock()
	}
	for _, s := range g.Spaces {
		after := slices.DeleteFunc(slices.Clone(s.Materials), func(m Material) bool {
			if !paths[s.Dir()+"/"+m.Path] {
				return false
			}
			delete(next.Materials, m.ID)
			return true
		})
		if len(after) == len(s.Materials) {
			continue
		}
		s.Materials = after
		if err := write(s.Dir()+"/space.json", s); err != nil {
			return finish, err
		}
		next.Spaces[s.ID] = s
	}
	return finish, nil
}

// PrepareDetach holds publication until a creation undo and its index update
// settle. A lecture owns both its materials directory and its blank canvas.
func (c *Catalog) PrepareDetach(kind, id string, write func(string, any) error, archiveBoard func(string) error) (func(bool), error) {
	c.publish.Lock()
	g := c.Snapshot()
	next := *g
	finish := func(commit bool) {
		if commit {
			c.current.Store(&next)
		}
		c.publish.Unlock()
	}
	next.Spaces = maps.Clone(g.Spaces)
	next.Canvases = maps.Clone(g.Canvases)
	switch kind {
	case "course":
		owner, ok := g.Course(id)
		if !ok {
			return finish, ErrChanged
		}
		delete(next.Spaces, owner.ID)
	case "lecture":
		b, ok := g.Lecture(id)
		if !ok {
			return finish, ErrChanged
		}
		for _, chat := range g.Conversations {
			if chat.CanvasID == b.ID {
				return finish, ErrChanged
			}
		}
		owner := g.Spaces[b.SpaceID]
		if err := archiveBoard(b.Dir(owner)); err != nil {
			return finish, err
		}
		owner.Sources = slices.DeleteFunc(slices.Clone(owner.Sources), func(src Source) bool { return src.LectureID == id })
		if err := write(owner.Dir()+"/space.json", owner); err != nil {
			return finish, err
		}
		next.Spaces[owner.ID] = owner
		delete(next.Canvases, b.ID)
	case "canvas":
		for _, chat := range g.Conversations {
			if chat.CanvasID == id {
				return finish, ErrChanged
			}
		}
		delete(next.Canvases, id)
	default:
		return finish, ErrChanged
	}
	return finish, nil
}
