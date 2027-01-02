package datasync

import (
	"context"
	"path/filepath"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

// Limit shortcuts to a short burst of explicit, already committed canvas
// writes. Manual rounds, remote wakeups and ambiguous writes always walk.
// A stale path still has to pass the normal source and installation CAS.
type burst struct {
	scope folderScope
	at    time.Time
	files []File
}
type scanHint struct{}

func (s *Service) CanvasSaved(ctx context.Context, dir string) {
	parts := strings.Split(dir, "/")
	if len(parts) != 4 || parts[0] != "spaces" || !spaces.IsDirectoryKey(parts[1]) || parts[2] != "canvases" || !spaces.IsDirectoryKey(parts[3]) {
		s.Soon(ctx)
		return
	}
	s.soon(ctx, dir)
}

func (s *Service) scanWorking(ctx context.Context, cache *folderCache) ([]File, error) {
	if cache == nil || s.seed != nil {
		return s.Roots.ScanLibrary(true)
	}
	hint, _ := ctx.Value(scanHint{}).(string)
	previous := s.burst
	if hint != "" && previous != nil && previous.scope == cache.Scope && time.Since(previous.at) < 15*time.Second {
		dir := filepath.Join(s.Roots.Library, filepath.FromSlash(hint))
		if err := safeWorkingPath(dir, s.Roots.Library); err != nil {
			return nil, err
		}
		if info, err := workingStat(s.Roots.Library, dir); err == nil && info.IsDir() {
			fresh, err := s.Roots.scanLibrary(hint, true)
			if err != nil {
				return nil, err
			}
			prefix := "library/" + hint + "/"
			merged := make([]File, 0, len(previous.files))
			for _, f := range previous.files {
				if !strings.HasPrefix(f.Path, prefix) {
					merged = append(merged, f)
				}
			}
			merged = append(merged, fresh...)
			s.burst = &burst{cache.Scope, previous.at, merged}
			return merged, nil
		}
	}
	files, err := s.Roots.ScanLibrary(true)
	if err == nil {
		s.burst = &burst{cache.Scope, time.Now(), files}
	}
	return files, err
}
