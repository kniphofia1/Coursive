package canvas

import (
	"context"
	"database/sql"
	"errors"
	"os"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type RecentCanvas struct {
	Kind     string         `json:"kind"`
	OpenedAt int64          `json:"opened_at"`
	Lecture  *store.Lecture `json:"lecture,omitempty"`
	Notebook *Notebook      `json:"notebook,omitempty"`
}

func (l *Service) canvasEntry(ctx context.Context, root *os.Root, kind, id string) (RecentCanvas, error) {
	entry := RecentCanvas{Kind: kind}
	switch kind {
	case "lecture":
		lecture, err := l.Store.Lecture(ctx, id)
		if errors.Is(err, sql.ErrNoRows) {
			return entry, os.ErrNotExist
		}
		entry.Lecture = &lecture
		return entry, err
	case "notebook":
		n, err := l.ReadNotebook(root, id)
		entry.Notebook = &n
		return entry, err
	default:
		return entry, ErrStudyInvalid
	}
}

func (l *Service) VisitCanvas(ctx context.Context, kind, id string) error {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	if _, err = l.canvasEntry(ctx, root, kind, id); err != nil {
		return err
	}
	canvas := id
	if kind == "lecture" {
		canvas, err = l.CanvasForLecture(ctx, id)
		if err != nil {
			return err
		}
	}
	return l.Store.VisitCanvas(ctx, kind, id, canvas)
}

func (l *Service) RecentCanvases(ctx context.Context, limit int) ([]RecentCanvas, error) {
	entries := []RecentCanvas{}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	visits, err := l.Store.CanvasVisits(ctx)
	if err != nil {
		return nil, err
	}
	for _, visit := range visits {
		if len(entries) >= limit {
			break
		}
		entry, err := l.canvasEntry(ctx, root, visit.Kind, visit.ID)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		entry.OpenedAt = visit.OpenedAt
		entries = append(entries, entry)
	}
	return entries, nil
}
