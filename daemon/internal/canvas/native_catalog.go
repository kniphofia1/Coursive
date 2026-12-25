package canvas

import (
	"context"
	"os"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

func (l *Service) CanvasForLecture(ctx context.Context, id string) (string, error) {
	g := l.Native.Snapshot()
	if b, ok := g.Lecture(id); ok {
		return b.ID, nil
	}
	if _, _, _, err := l.courses.EnsureLecture(ctx, id); err != nil {
		return "", err
	}
	b, ok := l.Native.Snapshot().Lecture(id)
	if !ok {
		return "", os.ErrNotExist
	}
	return b.ID, nil
}

// ResolveCanvas resolves external course associations solely from persisted
// metadata. An unbound canvas uses its complete opaque ID as its lookup key.
func (l *Service) ResolveCanvas(id string) (kind, raw string, err error) {
	if id == "" || len(id) > 1024 || strings.ContainsAny(id, "\x00\r\n") {
		return "", "", ErrStudyInvalid
	}
	g := l.Native.Snapshot()
	b, ok := g.Canvases[id]
	if !ok {
		return "", "", os.ErrNotExist
	}
	if src, ok := g.Source(b); ok {
		return "lecture", src.LectureID, nil
	}
	return "notebook", b.ID, nil
}

func canvasPacks(g *spaces.Graph, b spaces.Canvas) []string {
	if b.PackIDs != nil {
		return slices.Clone(*b.PackIDs)
	}
	ids := []string{}
	for _, sid := range append([]string{b.SpaceID}, b.LinkedSpaces...) {
		s := g.Spaces[sid]
		if len(s.Course) == 0 {
			continue
		}
		for _, src := range s.Sources {
			if src.LectureID == "" && !slices.Contains(ids, src.CourseID) {
				ids = append(ids, src.CourseID)
			}
		}
	}
	return ids
}

func (l *Service) CanvasRefLocked(ctx context.Context, root *os.Root, id string) (canvasRef, error) {
	if err := ctx.Err(); err != nil {
		return canvasRef{}, err
	}
	g := l.Native.Snapshot()
	b, ok := g.Canvases[id]
	if !ok {
		return canvasRef{}, os.ErrNotExist
	}
	s := g.Spaces[b.SpaceID]
	ref := canvasRef{id: b.ID, space: s.ID, kind: "notebook", raw: b.ID, Dir: b.Dir(s), title: b.Title, packs: canvasPacks(g, b), pinned: b.Pinned, metaUpdated: b.Updated}
	if len(ref.packs) > 0 {
		ref.course = ref.packs[0]
	}
	if src, ok := g.Source(b); ok {
		ref.kind, ref.raw, ref.course = "lecture", src.LectureID, src.CourseID
	}
	if err := CheckedStudyDir(root, ref.Dir, false); err != nil {
		return canvasRef{}, err
	}
	var check spaces.Canvas
	if err := spaces.Read(root, ref.Dir+"/canvas.json", &check); err != nil {
		return canvasRef{}, err
	}
	if check.ID != id || check.SpaceID != s.ID || check.Key != b.Key {
		return canvasRef{}, ErrStudyConflict
	}
	return ref, nil
}

func (l *Service) linkCourses(ctx context.Context, packs []string) ([]string, error) {
	var out []string
	for _, id := range packs {
		s, ok := l.Native.Snapshot().Course(id)
		if !ok {
			if _, err := l.courses.EnsureCourse(ctx, id); err != nil {
				return nil, err
			}
			s, ok = l.Native.Snapshot().Course(id)
			if !ok {
				return nil, ErrStudyInvalid
			}
		}
		if !slices.Contains(out, s.ID) {
			out = append(out, s.ID)
		}
	}
	return out, nil
}
