package export

import (
	"context"
	"io"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

// ExportCanvasBundle preserves the explicit private-copy/complete archive API.
// Interactive exports use ExportCanvasBundleMode and default to sharing notes.
func (l *Service) ExportCanvasBundle(ctx context.Context, id string, withMedia bool, w io.Writer) (string, error) {
	return l.ExportCanvasBundleAt(ctx, id, withMedia, w, -1, "")
}

func (l *Service) ExportCanvasBundleAt(ctx context.Context, id string, withMedia bool, w io.Writer, revision int64, base string) (string, error) {
	mode := canvas.PrivateCopy
	if withMedia {
		mode = canvas.OfflineArchive
	}
	return l.ExportCanvasBundleMode(ctx, id, mode, w, revision, base)
}

func (l *Service) ExportCanvasBundleMode(ctx context.Context, id, mode string, w io.Writer, revision int64, base string) (string, error) {
	if mode == "" {
		mode = canvas.ShareResults
	}
	snap, root, err := l.SnapshotBundle(ctx, id, mode)
	if err != nil {
		return "", err
	}
	defer root.Close()
	if (revision >= 0 && snap.Revision != revision) || (base != "" && snap.Base != base) {
		return "", canvas.ErrStudyConflict
	}
	return WriteBundle(ctx, w, snap.Title, mode, snap.Json, snap.Files)
}
