package courses

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func (l *Service) courseSpace(ctx context.Context, c store.Course) (spaces.Space, error) {
	g := l.Native.Snapshot()
	s, ok := g.Course(c.ID)
	if !ok {
		var err error
		s = g.Format.NewSpace("course:"+c.ID, c.Title)
		s.Capabilities = []string{"course", "schedule"}
		c.Dir = s.Dir()
		s.Course, err = json.Marshal(c)
		if err != nil {
			return spaces.Space{}, err
		}
		s.Sources = []spaces.Source{{CourseID: c.ID, Provider: c.Source, Metadata: s.Course}}
		root, err := os.OpenRoot(l.Root)
		if err != nil {
			return spaces.Space{}, err
		}
		defer root.Close()
		s, err = l.Native.AddSpace(root, s)
		if err != nil {
			return spaces.Space{}, err
		}
	}
	return s, l.Store.SetCourseDir(ctx, c.ID, s.Dir())
}

func (l *Service) sourceCanvas(ctx context.Context, s spaces.Space, c store.Course, x store.Lecture) (spaces.Canvas, error) {
	g := l.Native.Snapshot()
	b, ok := g.Lecture(x.ID)
	if ok {
		if b.SpaceID != s.ID {
			return b, canvas.ErrStudyConflict
		}
		dir := b.SourceDir(s)
		root, e := os.OpenRoot(l.Root)
		if e != nil {
			return b, e
		}
		defer root.Close()
		if e = canvas.CheckedLibraryDir(root, dir, true); e != nil {
			return b, e
		}
		return b, l.Store.SetLectureDir(ctx, x.ID, dir)
	}
	id := spaces.Key(g.Format.LibraryID, "lecture-canvas", x.ID)
	b = g.Format.NewCanvas(s, id, x.Title)
	b.Created = time.Now().Unix()
	b.Updated = b.Created
	x.Dir = b.SourceDir(s)
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return b, err
	}
	defer root.Close()
	m := newLectureManifest(c, x, nil)
	raw, err := json.Marshal(m)
	if err != nil {
		return b, err
	}
	if err = l.Native.PublishCanvas(root, b, ""); err != nil {
		if !errors.Is(err, os.ErrExist) || g.Canvases[id].SpaceID != s.ID {
			return b, err
		}
		b = g.Canvases[id]
	}
	if err = l.Native.UpdateSpace(root, s.ID, func(s *spaces.Space) error {
		s.Sources = append(s.Sources, spaces.Source{CourseID: c.ID, LectureID: x.ID, CanvasID: b.ID, Provider: c.Source, Metadata: raw})
		return nil
	}); err != nil {
		return b, err
	}
	if err = spaces.Write(root, x.Dir+"/lecture.json", m); err != nil {
		return b, err
	}
	return b, l.Store.SetLectureDir(ctx, x.ID, x.Dir)
}
