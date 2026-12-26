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
	"time"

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
	head         verifiedHead
	dir, owner   string
	files        []string
	stateChanged bool
}

const maxAppendParts = 48

// Reconstitute the peer's exact v5 manifest from an acknowledged head.
// Even a valid hash for a single object does not prove membership.
func verifyAppend(previous []byte, tag, library string, patch *cloudsync.InlineAppend) *canvasAppend {
	if len(previous) == 0 || patch.Prior != cloudTag(previous) || len(patch.Added) == 0 || len(patch.Added) > maxAppendParts {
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
	out.stateChanged = !bytes.Equal(m.State, patch.State)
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

// A sequence is private to a single watch. The durable cursor stays put
// until the normal round checks all objects and merges the clocks.
type appendSequence struct {
	epoch         uint64
	target        string
	cursor, after int64
	prior         verifiedHead
	installed     []string
	singleWriter  bool
}

// A second writer may continue the sequence only by returning every part
// created since the last receipt. A further handoff needs reconciliation:
// we keep just one verified head, so cannot prove an earlier writer's next edit.
func (seq *appendSequence) advance(cursor int64, edit *canvasAppend, handoff bool) {
	seq.after, seq.prior = cursor, edit.head
	if handoff || len(seq.installed)+len(edit.files) >= maxAppendParts {
		seq.singleWriter = true
		seq.installed = nil
	} else if !seq.singleWriter {
		seq.installed = append(seq.installed, edit.files...)
	}
}

// During an edit burst, avoid making the next immutable change wait behind
// a full round trip for every object in the library. A gap, a mutable edit,
// a state change or an independent writer returns immediately to reconciliation.
// Never hold a local or transfer lock across the next long poll.
func (s *Service) followAppends(ctx context.Context, transport *CloudTransport, d cloudDelta, seq appendSequence) {
	burst, stop := context.WithTimeout(ctx, time.Minute)
	defer stop()
	for s.receiveAppend(burst, d, &seq) {
		if s.Cloud == nil || burst.Err() != nil {
			return
		}
		next, err := transport.waitChanges(burst, seq.after)
		if err != nil || next.Inline == nil {
			return
		}
		d = next
	}
}

func (s *Service) receiveAppend(ctx context.Context, d cloudDelta, seq *appendSequence) bool {
	patch := d.Inline
	if patch == nil || patch.Before != seq.after || d.Cursor <= seq.after || len(d.Heads) != 1 || !cloudHeadName.MatchString(patch.Name) {
		return false
	}
	handoff := seq.after != seq.cursor && seq.prior.name != patch.Name
	if handoff && (seq.singleWriter || len(seq.installed) == 0) {
		return false
	}
	if !s.controlAvailable() {
		return false
	}
	defer s.control.Unlock()
	current := func() bool {
		return ctx.Err() == nil && s.epoch == seq.epoch && s.cloudCursor == seq.cursor &&
			s.cloudTarget == seq.target && s.cfg.targetID() == seq.target && s.cfg.Auto &&
			!s.cfg.PendingSave && s.switchCancel == nil && s.pendingRefreshLocked() == (RefreshScope{})
	}
	s.mu.Lock()
	if !current() || patch.Name == "devices/"+s.cfg.DeviceID+".json" {
		s.mu.Unlock()
		return false
	}
	previous := s.cloudHeads[patch.Name]
	if seq.after != seq.cursor && !handoff {
		previous = seq.prior.body
	}
	s.mu.Unlock()
	check, err := s.Roots.retainIdentity()
	if err != nil {
		return false
	}
	library, err := s.Roots.archiveLibraryID()
	if err != nil || library == "" {
		return false
	}
	changes := verifyAppend(previous, d.Heads[patch.Name], library, patch)
	if changes == nil {
		return false
	}
	// The hash in each path was verified against the incoming body above.
	// Re-read each echo from disk under the local lock before creating files.
	existing := map[string]string{}
	if handoff {
		if changes.stateChanged {
			return false
		}
		for _, p := range seq.installed {
			if _, repeated := patch.Added[p]; !repeated {
				return false
			}
			existing[p] = strings.TrimSuffix(path.Base(p), path.Ext(p))
		}
	}
	s.mu.Lock()
	owner := s.cfg.Base[localPath(changes.dir+"/canvas.json")]
	ok := current() && owner.Deleted == 0 && owner.Hash == changes.owner
	for _, p := range changes.files {
		if entry, known := s.cfg.Base[localPath(p)]; known {
			hash := strings.TrimSuffix(path.Base(p), path.Ext(p))
			if entry.Deleted != 0 || entry.Hash != hash || entry.Size != int64(len(patch.Objects[hash])) {
				ok = false
			}
			existing[p] = entry.Hash
		}
	}
	if len(existing) == len(changes.files) {
		ok = false
	}
	if ok {
		s.cloudHint = changes.head
	}
	s.mu.Unlock()
	if !ok || !s.local.TryLock() {
		return false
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
		fresh := changes.files[:0]
		for _, p := range changes.files {
			rel := strings.TrimPrefix(p, changes.dir+"/")
			if safeWorkingPath(filepath.Join(dir, filepath.FromSlash(rel)), s.Roots.Library) != nil {
				return ErrChanged
			}
			st, statErr := root.Lstat(rel)
			if hash, known := existing[p]; known {
				if statErr != nil || !st.Mode().IsRegular() || st.Size() != int64(len(patch.Objects[hash])) {
					return ErrChanged
				}
				if got, _, err := vault.Digest(ctx, root, rel); err != nil || got != hash {
					return ErrChanged
				}
				continue
			}
			if !errors.Is(statErr, os.ErrNotExist) {
				return ErrChanged
			}
			fresh = append(fresh, p)
		}
		changes.files = fresh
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
		err = apply()
	} else {
		err = s.ApplyFiles(apply)
	}
	s.local.Unlock()
	if len(arrived.paths) == 0 {
		return false
	}
	s.burst = nil
	s.recordArrivals(arrived, check)
	if check() != nil {
		return false
	}
	pending := s.refreshFiles(ctx, RefreshScope{}, syncIndexTimeout)
	if err != nil || len(arrived.paths) != len(changes.files) || pending != (RefreshScope{}) || changes.stateChanged {
		return false
	}
	seq.advance(d.Cursor, changes, handoff)
	return true
}
