package canvas

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path"
	"regexp"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// Notebook requests carry their scope through context resolution and media jobs.
// A lecture with the same identifier still resolves through the lecture catalog.
type notebookContextKey struct{}

func StandaloneContext(ctx context.Context, id string) context.Context {
	return context.WithValue(ctx, notebookContextKey{}, id)
}

func IsStandalone(ctx context.Context, id string) bool {
	v, ok := ctx.Value(notebookContextKey{}).(string)
	return ok && id != "" && v == id
}

// Notebook identifies an independently opened vector canvas. CourseID is optional.
type Notebook struct {
	SchemaVersion int      `json:"schemaVersion,omitempty"`
	ID            string   `json:"id"`
	Title         string   `json:"title"`
	CourseID      string   `json:"course_id"`
	PackIDs       []string `json:"pack_ids,omitempty"`
	Pinned        bool     `json:"pinned,omitempty"`
	UpdatedAt     int64    `json:"updated_at,omitempty"`
}

var NotebookID = regexp.MustCompile("^[0-9a-f]{32}$")

func (l *Service) ReadNotebook(root *os.Root, id string) (Notebook, error) {
	ref, e := l.CanvasRefLocked(context.Background(), root, id)
	if e != nil {
		return Notebook{}, e
	}
	if ref.kind != "notebook" {
		return Notebook{}, ErrStudyInvalid
	}
	return Notebook{ID: id, Title: ref.title, CourseID: ref.course, PackIDs: ref.packs, Pinned: ref.pinned, UpdatedAt: ref.metaUpdated, SchemaVersion: canvasfiles.SchemaVersion}, nil
}

func (l *Service) CreateNotebook(ctx context.Context, title, courseID string) (Notebook, error) {
	var packs []string
	if courseID != "" {
		packs = []string{courseID}
	}
	return l.createNotebook(ctx, title, packs)
}

func (l *Service) createNotebook(ctx context.Context, title string, packs []string) (Notebook, error) {
	return l.createNotebookID(ctx, StudyID(), title, packs)
}

func (l *Service) createNotebookID(ctx context.Context, id, title string, packs []string) (Notebook, error) {
	l.Entities.Lock()
	defer l.Entities.Unlock()
	title = strings.TrimSpace(title)
	n := Notebook{ID: id, Title: title, PackIDs: packs}
	if len(packs) > 0 {
		n.CourseID = packs[0]
	}
	if title == "" || len(title) > 512 {
		return n, ErrStudyInvalid
	}
	if err := l.validateCanvasCourses(ctx, packs); err != nil {
		return n, err
	}
	r, err := os.OpenRoot(l.Root)
	if err != nil {
		return n, err
	}
	defer r.Close()
	if old, e := l.ReadNotebook(r, id); e == nil {
		if old.Title != n.Title || !slices.Equal(old.PackIDs, packs) {
			return n, ErrStudyConflict
		}
		return old, nil
	} else if !errors.Is(e, os.ErrNotExist) {
		return n, e
	}
	links, err := l.linkCourses(ctx, packs)
	if err != nil {
		return n, err
	}
	g := l.Native.Snapshot()
	owner := g.Personal()
	if len(links) > 0 {
		owner = g.Spaces[links[0]]
		links = links[1:]
	}
	c := g.Format.NewCanvas(owner, id, title)
	c.LinkedSpaces = links
	selected := slices.Clone(packs)
	c.PackIDs = &selected
	c.Created = time.Now().Unix()
	c.Updated = c.Created
	n.UpdatedAt = c.Updated
	dir := path.Dir(c.Dir(owner)) + "/.new-" + StudyID()
	if err = CheckedStudyDir(r, dir, true); err != nil {
		return n, err
	}
	defer vault.At(r).RemoveAll(dir)
	d := EmptyStudy()
	d.Objects = []StudyObject{}
	d.Camera.Z = 1
	b, err := json.Marshal(d)
	if err != nil {
		return n, err
	}
	board, err := r.OpenRoot(dir)
	if err != nil {
		return n, err
	}
	_, err = canvasfiles.SaveCurrent(board, "", b)
	board.Close()
	if err != nil {
		return n, err
	}
	n.SchemaVersion = canvasfiles.SchemaVersion
	err = l.Native.PublishCanvas(r, c, dir)
	if err == nil {
		l.published(r, c.ID, &d)
	}
	return n, err
}

func (l *Service) Notebooks(courseID string) ([]Notebook, error) {
	out := []Notebook{}
	r, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	defer r.Close()
	g := l.Native.Snapshot()
	for _, b := range g.Canvases {
		if _, ok := g.Source(b); ok {
			continue
		}
		n, e := l.ReadNotebook(r, b.ID)
		if errors.Is(e, os.ErrNotExist) {
			continue
		}
		if e != nil {
			return nil, e
		}
		if courseID == "" || slices.Contains(n.PackIDs, courseID) {
			out = append(out, n)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out, nil
}

func (l *Service) NotebookCanvas(ctx context.Context, id string, next *StudyDocument) (StudyDocument, error) {
	defer l.Entities.Acquire(l.boardKey(id))()
	r, dir, e := l.notebookRoot(id)
	if e != nil {
		return StudyDocument{}, e
	}
	defer r.Close()
	_, e = r.Lstat(dir + "/" + canvasfiles.Directory)
	if e != nil {
		return StudyDocument{}, e
	}
	if next == nil {
		d, e := ReadStudy(r, dir)
		d.Camera.Z = 1
		return d, e
	}
	return l.SaveStudy(ctx, r, dir, "", *next)
}

func (l *Service) notebookRoot(id string) (*os.Root, string, error) {
	g := l.Native.Snapshot()
	b, ok := g.Canvases[id]
	if !ok {
		return nil, "", os.ErrNotExist
	}
	if _, bound := g.Source(b); bound {
		return nil, "", ErrStudyInvalid
	}
	return l.boardRoot(b)
}
