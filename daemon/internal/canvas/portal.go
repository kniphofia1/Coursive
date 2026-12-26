package canvas

import (
	"context"
	"os"
	"strings"
)

type PortalPreview struct {
	Canvas  string `json:"canvas"`
	Title   string `json:"title"`
	Summary string `json:"summary"`
	Link    string `json:"link"`
	Cycle   bool   `json:"cycle,omitempty"`
}

// Resolve aliases and reference chains without sending a whole canvas, its
// materials, widget source or conversation to the caller.
func (l *Service) PreviewPortal(ctx context.Context, link string) (PortalPreview, error) {
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return PortalPreview{}, e
	}
	defer root.Close()
	seen := map[[2]string]bool{}
	for len(seen) < 16 {
		dest, e := l.Native.Snapshot().Resolve(root, link)
		if e != nil || dest.Kind != "canvas" || !ValidStudyID(dest.ObjectID) {
			return PortalPreview{}, os.ErrNotExist
		}
		key := [2]string{dest.CanvasID, dest.ObjectID}
		if seen[key] {
			return PortalPreview{Cycle: true}, nil
		}
		seen[key] = true
		release := l.Entities.Acquire(l.boardKey(dest.CanvasID))
		b, e := l.transferBoard(ctx, root, dest.CanvasID)
		release()
		if e != nil {
			return PortalPreview{}, e
		}
		c := deskCard(&b.StudyDocument, dest.ObjectID)
		if c == nil {
			return PortalPreview{}, os.ErrNotExist
		}
		if c.Portal != "" {
			link = c.Portal
			continue
		}
		title := c.HeaderTitle
		if title == "" {
			title = c.Title
		}
		text := []rune(strings.Join(strings.Fields(StudyText(*c)), " "))
		return PortalPreview{Canvas: b.title, Title: title, Summary: string(text[:min(len(text), 180)]), Link: dest.URI}, nil
	}
	return PortalPreview{Cycle: true}, nil
}
