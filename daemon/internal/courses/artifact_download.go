package courses

import (
	"errors"
	"os"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func (l *Service) reserveArtifactDownloadLocked(rel string) error {
	if _, busy := l.artifactDownloads[rel]; busy {
		return canvas.FileChanged(rel)
	}
	if l.artifactDownloads == nil {
		l.artifactDownloads = make(map[string]struct{})
	}
	l.artifactDownloads[rel] = struct{}{}
	return nil
}

func (l *Service) releaseArtifactDownload(rel string) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	delete(l.artifactDownloads, rel)
}

// A cached original stays in place. A new original may replace only a known
// empty placeholder, with both operations recorded for rollback.
func (m *MirrorTx) PublishArtifactFile(root *os.Root, ready, destination string, replaceEmpty bool, rollbackHash *string) error {
	if ready == destination {
		return nil
	}
	existing, err := root.Lstat(destination)
	switch {
	case err == nil:
		if !replaceEmpty || !existing.Mode().IsRegular() || existing.Size() != 0 {
			return canvas.FileChanged(destination)
		}
		if err := m.ReplaceRooted(root, destination, []byte{}, nil); err != nil {
			return err
		}
	case !errors.Is(err, os.ErrNotExist):
		return err
	}
	return m.MoveWithRollbackHash(root, ready, destination, rollbackHash)
}
