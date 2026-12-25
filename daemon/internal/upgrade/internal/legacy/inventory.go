// Package legacy is private to the upgrade boundary. No runtime reader
// needs to know how a projected owner or a typed canvas used to be encoded.
package legacy

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

type File struct {
	Name string `json:"path"`
	Hash string `json:"sha256"`
	Size int64  `json:"size"`
}
type Board struct {
	pages          map[string]string
	captures       map[string]string
	cards, strokes map[string]bool
	Objects        map[string]string
	Canvas         spaces.Canvas
	Dir            string
	Lecture        string
}
type Tree struct {
	device         *os.Root
	external       map[string]bool
	noteStems      []string
	noteStemsReady bool
	Root           *os.Root
	Format         spaces.Format
	Files          []File
	Owners         map[string]*spaces.Space
	Boards         map[string]*Board
	Spaces         map[string]*spaces.Space
	Personal       *spaces.Space
	Links          spaces.LinkCodec
	Paths          map[string]spaces.Material
	Metadata       map[string]string
	// Unreadable holds canvas folders whose identity file is damaged or
	// repeats another folder's; their files are preserved, not converted.
	Unreadable map[string]bool
	detached   int
	// Repairs lists the defects in the old library that conversion fixed
	// instead of refusing it, in the order found.
	Repairs []Repair
}

// Repair is one kind of defect fixed during conversion: a duplicate course
// folder merged at Path, or Count links whose Missing target no longer exists.
type Repair struct {
	Kind    string `json:"kind"`
	Path    string `json:"path,omitempty"`
	Missing string `json:"missing,omitempty"`
	Count   int    `json:"count,omitempty"`
}
type identity struct {
	ID       string          `json:"id"`
	Title    string          `json:"title"`
	Course   string          `json:"course_id"`
	Packs    []string        `json:"pack_ids"`
	Pinned   bool            `json:"pinned"`
	Provider string          `json:"source"`
	Updated  json.RawMessage `json:"updated_at"`
	Created  int64           `json:"created_at"`
}

func (m identity) clock() int64 {
	var ms int64
	if json.Unmarshal(m.Updated, &ms) == nil {
		return ms
	}
	var stamp time.Time
	if json.Unmarshal(m.Updated, &stamp) == nil && !stamp.IsZero() {
		return stamp.UnixMilli()
	}
	return 0
}
func Scan(ctx context.Context, root *os.Root) ([]File, error) {
	return ScanProgress(ctx, root, nil)
}

func ScanProgress(ctx context.Context, root *os.Root, onFile func(int)) ([]File, error) {
	var files []File
	err := fs.WalkDir(root.FS(), ".", func(name string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		if d.IsDir() {
			switch d.Name() {
			case ".cache", ".study-cache", ".DS_Store":
				return fs.SkipDir
			case ".mirror-journal", ".vault-journal":
				entries, e := fs.ReadDir(root.FS(), name)
				if e != nil {
					return e
				}
				for _, item := range entries {
					if item.Name() != ".publish.lock" {
						return fmt.Errorf("unsettled journal %q", item.Name())
					}
				}
				return fs.SkipDir
			}
			return nil
		}
		if !d.Type().IsRegular() {
			return fmt.Errorf("unsupported link or device: %s", name)
		}
		// Lease files only coordinate the old app's workers, and the folder
		// marker is rewritten by v5 whenever it creates a folder.
		lease := path.Dir(name) == "." && strings.HasPrefix(name, ".") && strings.HasSuffix(name, ".lock")
		if d.Name() == ".DS_Store" || d.Name() == ".coursive-directory" || strings.HasSuffix(name, ".db-shm") || lease {
			return nil
		}
		hash, size, e := vault.Digest(ctx, root, name)
		if e != nil {
			return e
		}
		files = append(files, File{name, hash, size})
		if onFile != nil && (len(files) == 1 || len(files)%16 == 0) {
			onFile(len(files))
		}
		return nil
	})
	if err == nil && onFile != nil {
		onFile(len(files))
	}
	return files, err
}

func Discover(ctx context.Context, root *os.Root, libraryID string) (*Tree, error) {
	return DiscoverProgress(ctx, root, libraryID, nil)
}

func DiscoverProgress(ctx context.Context, root *os.Root, libraryID string, onFile func(int)) (*Tree, error) {
	if libraryID == "" {
		return nil, errors.New("missing library lineage")
	}
	files, err := ScanProgress(ctx, root, onFile)
	if err != nil {
		return nil, err
	}
	f := spaces.Format{Version: spaces.Version, LibraryID: libraryID}
	home := f.NewSpace("personal", "个人空间")
	t := &Tree{Root: root, Format: f, Files: files, Owners: map[string]*spaces.Space{}, Boards: map[string]*Board{}, Spaces: map[string]*spaces.Space{"space:personal": &home}, Personal: &home, Links: spaces.LinkCodec{Aliases: map[string]string{}}, Paths: map[string]spaces.Material{}, Metadata: map[string]string{}, Unreadable: map[string]bool{}}
	var ownership struct{ States, Owners map[string]string }
	const owner = "spaces/ownership.json"
	if err := spaces.Read(root, owner, &ownership); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	t.Metadata[owner] = spaces.AliasesFile
	t.Links.Aliases["space/space:personal"] = spaces.URI("space", home.ID)
	for _, file := range files {
		if file.Name == spaces.Marker {
			return nil, errors.New("source already has a format marker")
		}
		if !strings.HasPrefix(file.Name, "courses/") || path.Base(file.Name) != "course.json" || strings.Count(file.Name, "/") != 2 {
			continue
		}
		var c identity
		if err := spaces.Read(root, file.Name, &c); err != nil {
			return nil, err
		}
		key := "course:" + c.ID
		if c.ID == "" {
			return nil, fmt.Errorf("invalid course identity %q", c.ID)
		}
		// A course re-added or re-synced into a second folder keeps its ID.
		// Both folders describe one course, so they become one Space.
		if prior := t.Spaces[key]; prior != nil {
			var raw json.RawMessage
			if err := spaces.Read(root, file.Name, &raw); err != nil {
				return nil, err
			}
			prior.Sources = append(prior.Sources, spaces.Source{CourseID: c.ID, Provider: c.Provider, Metadata: raw})
			t.Owners[path.Dir(file.Name)] = prior
			t.Metadata[file.Name] = prior.Dir() + "/space.json"
			t.Repairs = append(t.Repairs, Repair{Kind: "course_merged", Path: path.Dir(file.Name)})
			continue
		}
		s := f.NewSpace(key, c.Title)
		s.Capabilities = []string{"course", "schedule"}
		state := ownership.States[key]
		if state != "" {
			s.State = state
		}
		if err := spaces.Read(root, file.Name, &s.Course); err != nil {
			return nil, err
		}
		dest := &s
		if state == "dissolved" {
			dest = &home
		}
		dest.Sources = append(dest.Sources, spaces.Source{CourseID: c.ID, Provider: c.Provider, Metadata: s.Course})
		t.Spaces[key] = dest
		t.Owners[path.Dir(file.Name)] = dest
		t.Metadata[file.Name] = dest.Dir() + "/space.json"
		for _, k := range []string{"course/" + c.ID, "space/" + key} {
			t.Links.Aliases[k] = spaces.URI("space", dest.ID)
		}
	}
	canvasFile := func(name string) (dir string, notebook bool, ok bool) {
		dir, base := path.Dir(name), path.Base(name)
		notebook = base == "notebook.json" && strings.HasPrefix(dir, "notebooks/") && strings.Count(dir, "/") == 1
		lecture := base == "lecture.json" && (t.Owners[path.Dir(dir)] != nil || strings.HasPrefix(dir, "lectures/"))
		return dir, notebook, lecture || notebook
	}
	readIdentity := func(name string, notebook bool) (identity, string, error) {
		var m identity
		if err := spaces.Read(root, name, &m); err != nil && !malformed(err) {
			return m, "", err
		}
		if m.ID == "" {
			return m, "", nil
		}
		if notebook {
			return m, "nb:" + m.ID, nil
		}
		return m, "lec:" + m.ID, nil
	}
	// A folder copied by a sync conflict repeats its ID. The copy holding
	// the most files keeps it, the first by name among equals.
	weight := map[string]int{}
	for _, file := range files {
		for dir := path.Dir(file.Name); dir != "."; dir = path.Dir(dir) {
			weight[dir]++
		}
	}
	keeper := map[string]string{}
	for _, file := range files {
		dir, notebook, ok := canvasFile(file.Name)
		if !ok {
			continue
		}
		_, id, err := readIdentity(file.Name, notebook)
		if err != nil {
			return nil, err
		}
		if held, taken := keeper[id]; id != "" && (!taken || weight[dir] > weight[held]) {
			keeper[id] = dir
		}
	}
	for _, file := range files {
		dir, notebook, ok := canvasFile(file.Name)
		if !ok {
			continue
		}
		m, id, err := readIdentity(file.Name, notebook)
		if err != nil {
			return nil, err
		}
		// A half-written identity, or the other copy of a repeated one: its
		// folder is preserved byte for byte instead of refusing the library.
		if id == "" || keeper[id] != dir {
			t.Unreadable[dir] = true
			t.Repairs = append(t.Repairs, Repair{Kind: "canvas_preserved", Path: dir})
			continue
		}
		if m.Course == "" && len(m.Packs) > 0 {
			m.Course = m.Packs[0]
		}
		key := "course:" + m.Course
		if notebook && ownership.Owners[id] != "" {
			key = ownership.Owners[id]
		}
		s := t.Spaces[key]
		if s == nil {
			s = &home
		}
		b := &Board{Canvas: f.NewCanvas(*s, id, m.Title), Dir: dir}
		b.Canvas.Created, b.Canvas.Updated, b.Canvas.Pinned = m.Created, m.clock(), m.Pinned
		if notebook {
			t.Links.Aliases["notebook/"+m.ID] = spaces.URI("canvas", id)
			for _, pack := range m.Packs {
				if target := t.Spaces["course:"+pack]; target != nil && target != s && !slices.Contains(b.Canvas.LinkedSpaces, target.ID) {
					b.Canvas.LinkedSpaces = append(b.Canvas.LinkedSpaces, target.ID)
				}
			}
		} else {
			b.Lecture = m.ID
			var raw json.RawMessage
			if err := spaces.Read(root, file.Name, &raw); err != nil {
				return nil, err
			}
			s.Sources = append(s.Sources, spaces.Source{CourseID: m.Course, LectureID: m.ID, CanvasID: id, Provider: m.Provider, Metadata: raw})
			t.Links.Aliases["canvas/"+m.ID] = spaces.URI("canvas", id)
			meta := dir + "/canvas-meta.json"
			var extra identity
			if e := spaces.Read(root, meta, &extra); e == nil {
				if extra.ID != "" && extra.ID != id {
					return nil, fmt.Errorf("conflicting identity in %s", meta)
				}
				if extra.Title != "" {
					b.Canvas.Title = extra.Title
					b.Canvas.Key = spaces.DirectoryKey(f.LibraryID, "canvas", id, extra.Title)
				}
				b.Canvas.Pinned = extra.Pinned
				b.Canvas.Updated = max(b.Canvas.Updated, extra.clock())
				t.Metadata[meta] = b.Canvas.Dir(*s) + "/canvas.json"
			} else if !errors.Is(e, fs.ErrNotExist) {
				return nil, e
			}
		}
		t.Metadata[file.Name] = b.Canvas.Dir(*s) + "/canvas.json"
		t.Boards[dir] = b
		t.Owners[dir] = s
	}
	if len(t.Owners) == 0 && len(files) == 0 {
		return nil, errors.New("empty legacy tree")
	}
	return t, nil
}

// malformed reports a record that is not the JSON it should be, as opposed
// to one that cannot be read at all.
func malformed(err error) bool {
	var syntax *json.SyntaxError
	var kind *json.UnmarshalTypeError
	return errors.As(err, &syntax) || errors.As(err, &kind)
}

// unreadable reports a file inside a preserved canvas folder.
func (t *Tree) unreadable(name string) bool {
	for dir := path.Dir(name); dir != "."; dir = path.Dir(dir) {
		if t.Unreadable[dir] {
			return true
		}
	}
	return false
}

func (t *Tree) Owner(name string) (*spaces.Space, *Board) {
	for dir := path.Dir(name); dir != "."; dir = path.Dir(dir) {
		if s := t.Owners[dir]; s != nil {
			return s, t.Boards[dir]
		}
	}
	return t.Personal, nil
}

func (t *Tree) DistinctSpaces() []*spaces.Space {
	out := []*spaces.Space{t.Personal}
	for _, s := range t.Spaces {
		if s != t.Personal {
			out = append(out, s)
		}
	}
	slices.SortFunc(out, func(a, b *spaces.Space) int { return strings.Compare(a.ID, b.ID) })
	return out
}
