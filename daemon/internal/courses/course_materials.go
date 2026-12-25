package courses

import (
	"context"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

// A completed transfer is already in its owning Space. Only its catalog
// record is published. No second video, receipt, or startup enrollment.
func (l *Service) PublishDownloadedMaterial(ctx context.Context, lecture, source string, video bool) error {
	g := l.Native.Snapshot()
	b, ok := g.Lecture(lecture)
	if !ok {
		return os.ErrNotExist
	}
	space := g.Spaces[b.SpaceID]
	if !strings.HasPrefix(source, b.SourceDir(space)+"/") {
		return canvas.ErrStudyInvalid
	}
	_, err := l.RegisterMaterial(ctx, space, strings.TrimPrefix(source, space.Dir()+"/"))
	return err
}

func (l *Service) PublishPlatformMaterial(ctx context.Context, course, source string) error {
	space, ok := l.Native.Snapshot().Course(course)
	if !ok || !strings.HasPrefix(source, space.Dir()+"/materials/") {
		return canvas.ErrStudyInvalid
	}
	_, err := l.RegisterMaterial(ctx, space, strings.TrimPrefix(source, space.Dir()+"/"))
	return err
}
