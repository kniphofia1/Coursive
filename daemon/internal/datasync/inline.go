package datasync

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/cloudsync"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// An immutable canvas change can arrive with the wakeup, ahead of the
// library-wide reconciliation. Mutable records, owners, media, tombstones
// and conflicted paths always require the ordinary round.
var immutablePart = regexp.MustCompile(`^(changes|board/state|orders/(?:cards|ink|edges|plugins|decisions)|(?:cards|ink|edges|plugins|decisions|bodies)/[0-9a-f]{64})/([0-9a-f]{64})\.(json|md)$`)

type verifiedHead struct {
	name string
	body []byte
}

type canvasAppend struct {
	head       verifiedHead
	dir, owner string
	files      []string
}

// Reconstitute the peer's exact v5 manifest from an acknowledged head.
// Even a valid hash for a single object does not prove membership.
func verifyAppend(previous []byte, tag, library string, patch *cloudsync.InlineAppend) *canvasAppend {
	if len(previous) == 0 || patch.Prior != cloudTag(previous) || len(patch.Added) == 0 || len(patch.Added) > 48 {
		return nil
	}
	var m manifestFields
	if json.Unmarshal(previous, &m) != nil || m.Format != folderFormat || m.Version != folderVersion || m.Library != library || patch.Name != "devices/"+m.Device+".json" || m.Files == nil {
		return nil
	}
	out := &canvasAppend{}
	budget := 256 << 10
	hasChange := false
	for p, raw := range patch.Added {
		dir, part, ok := strings.Cut(p, "/study-parts/")
		if !ok || strings.Count(dir, "/") != 3 || !strings.HasPrefix(dir, "spaces/") || !strings.Contains(dir, "/canvases/") || !portablePath(p) || !libraryFile(p, true) {
			return nil
		}
		if out.dir == "" {
			out.dir = dir
		}
		if out.dir != dir {
			return nil
		}
		if _, exists := m.Files[p]; exists {
			return nil
		}
		match := immutablePart.FindStringSubmatch(part)
		if match == nil || (match[3] == "md") != strings.HasPrefix(part, "bodies/") {
			return nil
		}
		var e folderEntry
		if json.Unmarshal(raw, &e) != nil || e.Deleted != 0 || len(e.Frontier) != 0 || validateClocks(e) != nil || e.Hash != match[2] {
			return nil
		}
		body := patch.Objects[e.Hash]
		budget -= len(body) + len(raw) + len(p)
		if budget < 0 || len(body) == 0 || int64(len(body)) != e.Size || sum(body) != e.Hash || match[3] == "json" && !json.Valid(body) {
			return nil
		}
		m.Files[p] = e
		if match[1] == "changes" {
			hasChange = true
		}
		out.files = append(out.files, p)
	}
	owner := m.Files[out.dir+"/canvas.json"]
	if !hasChange || !digestOK(owner.Hash) || owner.Deleted != 0 || len(owner.Frontier) > 0 {
		return nil
	}
	out.owner = owner.Hash
	m.State = patch.State
	encoded, err := json.Marshal(m)
	if err != nil || cloudTag(encoded) != tag {
		return nil
	}
	out.head = verifiedHead{patch.Name, encoded}
	// Readers can recover from an incomplete tail. Publish referenced blobs first.
	sort.Slice(out.files, func(i, j int) bool {
		return !strings.Contains(out.files[i], "/study-parts/changes/") && strings.Contains(out.files[j], "/study-parts/changes/")
	})
	return out
}

func (s *Service) receiveAppend(ctx context.Context, d cloudDelta, epoch uint64, cursor int64, target string) {
	patch := d.Inline
	if patch == nil || patch.Before != cursor || len(d.Heads) != 1 || !cloudHeadName.MatchString(patch.Name) || !s.controlAvailable() {
		return
	}
	defer s.control.Unlock()
	current := func() bool {
		return ctx.Err() == nil && s.epoch == epoch && s.cloudCursor == cursor &&
			s.cloudTarget == target && s.cfg.targetID() == target && s.cfg.Auto &&
			!s.cfg.PendingSave && s.switchCancel == nil && s.pendingRefreshLocked() == (RefreshScope{})
	}
	s.mu.Lock()
	if !current() || patch.Name == "devices/"+s.cfg.DeviceID+".json" {
		s.mu.Unlock()
		return
	}
	previous := s.cloudHeads[patch.Name]
	s.mu.Unlock()
	check, err := s.Roots.retainIdentity()
	if err != nil {
		return
	}
	library, err := s.Roots.archiveLibraryID()
	if err != nil || library == "" {
		return
	}
	changes := verifyAppend(previous, d.Heads[patch.Name], library, patch)
	if changes == nil {
		return
	}
	s.mu.Lock()
	ok := current() && s.cfg.Base[localPath(changes.dir+"/canvas.json")].Hash == changes.owner
	for _, p := range changes.files {
		if _, known := s.cfg.Base[localPath(p)]; known {
			ok = false
		}
	}
	if ok {
		s.cloudHint = changes.head
	}
	s.mu.Unlock()
	if !ok || !s.local.TryLock() {
		return
	}
	arrived := installedFiles{paths: map[string]bool{}}
	apply := func() error {
		if check() != nil || ctx.Err() != nil {
			return ErrChanged
		}
		dir, err := portableDestination(s.Roots.Library, changes.dir)
		if err != nil || safeWorkingPath(dir, s.Roots.Library) != nil {
			return ErrChanged
		}
		root, err := os.OpenRoot(dir)
		if err != nil {
			return err
		}
		defer root.Close()
		got, _, err := vault.Digest(ctx, root, "canvas.json")
		if err != nil || got != changes.owner {
			return ErrChanged
		}
		for _, p := range changes.files {
			rel := strings.TrimPrefix(p, changes.dir+"/")
			if _, err := root.Lstat(rel); !errors.Is(err, os.ErrNotExist) {
				return ErrChanged
			}
			if safeWorkingPath(filepath.Join(dir, filepath.FromSlash(rel)), s.Roots.Library) != nil {
				return ErrChanged
			}
		}
		for _, p := range changes.files {
			rel := strings.TrimPrefix(p, changes.dir+"/")
			if err := vault.At(root).MkdirAll(path.Dir(rel), 0700); err != nil {
				return err
			}
			hash := strings.TrimSuffix(path.Base(rel), path.Ext(rel))
			if err := filecommit.Create(root, rel, bytes.NewReader(patch.Objects[hash]), 0600); err != nil {
				return err
			}
			arrived.recordFile(localPath(p))
			arrived.paths[p] = false
		}
		return nil
	}
	if s.ApplyFiles == nil {
		_ = apply()
	} else {
		_ = s.ApplyFiles(apply)
	}
	s.local.Unlock()
	if len(arrived.paths) > 0 {
		s.burst = nil
		s.recordArrivals(arrived, check)
		if check() == nil {
			s.refreshFiles(ctx, RefreshScope{}, syncIndexTimeout)
		}
	}
	// Never acknowledge a cursor or advance a baseline here. Failure, including
	// a partial append, falls through to the exact same verified round.
}
