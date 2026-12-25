package datasync

import (
	"context"
	"errors"
	"slices"
)

var ErrSessionOwner = errors.New("会话已绑定其他工作区")

func (s *Service) CanvasSessions(canvas string) ([]string, error) {
	meta, _, err := s.readSessionIndex()
	if err != nil {
		return nil, err
	}
	ids := []string{}
	for id, entry := range meta {
		if entry["kind"] == "canvas" && entry["canvas_id"] == canvas {
			ids = append(ids, id)
		}
	}
	slices.Sort(ids)
	return ids, nil
}

func (s *Service) BindCanvasSession(ctx context.Context, canvas, course, id string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	// The index is published atomically. An existing binding is a read;
	// creations and course changes recheck ownership inside the write gate.
	meta, _, err := s.readSessionIndex()
	if err != nil {
		return err
	}
	entry := meta[id]
	if entry["kind"] == "canvas" && entry["canvas_id"] == canvas && (course == "" || entry["course_id"] == course) {
		return nil
	}
	return s.WaitForLibraryWrite(ctx, func() error {
		meta, _, err := s.readSessionIndex()
		if err != nil {
			return err
		}
		if entry, ok := meta[id]; ok {
			if entry["kind"] != "canvas" || entry["canvas_id"] != canvas {
				return ErrSessionOwner
			}
			// A detached canvas no longer supplies a course, but its existing
			// session still belongs to the course's sync set.
			if course == "" || entry["course_id"] == course {
				return nil
			}
			entry["course_id"] = course
		} else {
			entry := map[string]any{"kind": "canvas", "canvas_id": canvas}
			if course != "" {
				entry["course_id"] = course
			}
			meta[id] = entry
		}
		return s.writeSessionIndex(meta)
	})
}
