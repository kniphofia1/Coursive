package datasync

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/cloudsync"
)

// CloudJournal is device-local. No tokens, media bodies or open file paths
// enter a transfer receipt. The normal folder baseline still owns causality.
type CloudJournal interface {
	CloudReceipt(context.Context, string, string) (int64, string, error)
	QueueCloud(context.Context, string, string, map[string]int64) error
	AckCloud(context.Context, string, string, int64, string) error
}

// Keep only one verified bootstrap manifest in memory for the active target.
// It never replaces a fresh read of the marker or the migration routes.
type cloudBootstrap struct {
	hash string
	body []byte
}

type cloudRound struct {
	boot            cloudBootstrap
	library, target string
	journal         CloudJournal
	cursor          int64
	// Verified per-device manifests as observed at cursor. A lost or
	// inconsistent receipt requires a full head listing, never a deletion.
	heads map[string][]byte
}

type cloudDelta struct {
	Version  int
	Cursor   int64
	Heads    map[string]string
	Envelope json.RawMessage
	Inline   *cloudsync.InlineAppend
}

// The host holds an idle poll for 20 seconds. Give the first request
// and each continuation the same allowance for the response to arrive.
func (f *CloudTransport) waitChanges(ctx context.Context, after int64) (cloudDelta, error) {
	wait, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	return f.changes(wait, after, true)
}

func (f *CloudTransport) changes(ctx context.Context, after int64, wait bool) (cloudDelta, error) {
	var d cloudDelta
	p := fmt.Sprintf("changes?after=%d", after)
	if wait {
		p += "&wait=1"
		if f.pinCompression {
			p += "&inline=1"
		}
	}
	resp, err := f.request(ctx, "GET", p, nil, "")
	if err != nil {
		return d, err
	}
	defer resp.Body.Close()
	if json.NewDecoder(io.LimitReader(resp.Body, folderRecordLimit)).Decode(&d) != nil || d.Version != 1 || d.Cursor < after || d.Heads == nil || !bytes.Equal(d.Envelope, []byte("null")) {
		return d, errLineage
	}
	return d, nil
}

var cloudHeadName = regexp.MustCompile(`^devices/[0-9a-f]{1,64}[.]json$`)

func (s *Service) beginCloud(ctx context.Context, f *CloudTransport, library, target string) error {
	journal := s.Cloud
	r := &cloudRound{journal: journal, library: library, target: target, heads: map[string][]byte{}}
	// After a successful acknowledgement we already hold the exact bytes
	// persisted in the journal. The round may replace individual heads, so
	// keep its map private. Restarts and switches still verify the disk receipt.
	if journal != nil && f.pinCompression {
		s.mu.Lock()
		if s.cloudTarget == target && s.cloudLibrary == library && s.cloudCursor > 0 && s.cloudHeads != nil {
			r.heads = maps.Clone(s.cloudHeads)
			r.cursor = s.cloudCursor
		}
		s.mu.Unlock()
	}
	if journal != nil && r.cursor == 0 {
		cursor, receipt, err := journal.CloudReceipt(ctx, library, target)
		if err != nil {
			return err
		}
		digest, payload, found := strings.Cut(receipt, "\n")
		if found && cursor > 0 && digest == sum([]byte(fmt.Sprint(cursor, "\n", payload))) && json.Unmarshal([]byte(payload), &r.heads) == nil && r.heads != nil {
			r.cursor = cursor
		} else {
			r.heads = map[string][]byte{}
		}
	}
	delta, err := f.changes(ctx, r.cursor, false)
	if err != nil {
		return err
	}
	for p, tag := range delta.Heads {
		if p == "library.json" {
			if f.revisions[p] != tag {
				return ErrChanged
			}
			continue
		}
		if !cloudHeadName.MatchString(p) || len(tag) != 66 || tag[0] != '"' || tag[65] != '"' || !digestOK(tag[1:65]) {
			return errLineage
		}
		if old := r.heads[p]; old == nil || cloudTag(old) != tag {
			r.heads[p] = nil
		}
		f.revisions[p] = tag
	}
	for p, b := range r.heads {
		if b != nil {
			f.revisions[p] = cloudTag(b)
		}
	}
	r.cursor = delta.Cursor
	f.round = r
	return nil
}

// A wakeup can reconstruct a head before a full round. Only reuse those
// bytes when the independent changes response still names their exact tag.
// Neither this hint nor the bootstrap cache can advance a cursor.
func (s *Service) reusePinnedRecords(f *CloudTransport, marker folderMarker) {
	r := f.round
	r.boot.hash = marker.BootstrapManifest
	s.mu.Lock()
	target, boot, hint := s.cloudTarget, s.cloudBoot, s.cloudHint
	s.cloudHint = verifiedHead{}
	s.mu.Unlock()
	if target != r.target {
		return
	}
	if boot.hash == marker.BootstrapManifest {
		r.boot = boot
	}
	if hint.body != nil && f.revisions[hint.name] == cloudTag(hint.body) {
		r.heads[hint.name] = hint.body
	}
}

func cloudTag(b []byte) string { return `"` + sum(b) + `"` }

func (f *CloudTransport) fetchHead(ctx context.Context, p string) (io.ReadCloser, error) {
	b, exists := f.round.heads[p]
	if !exists {
		return nil, os.ErrNotExist
	}
	if b == nil {
		resp, err := f.request(ctx, "GET", p, nil, "")
		if err != nil {
			return nil, err
		}
		defer resp.Body.Close()
		b, err = io.ReadAll(io.LimitReader(resp.Body, folderRecordLimit+1))
		if err != nil {
			return nil, err
		}
		tag := resp.Header.Get("ETag")
		if int64(len(b)) > folderRecordLimit || cloudTag(b) != tag {
			return nil, ErrChanged
		}
		if tag != f.revisions[p] {
			if !f.pinCompression {
				return nil, ErrChanged
			}
			// A peer can publish between listing and reading its manifest.
			// Only extend the round if the next delta proves this exact body
			// was the sole change. Other peers may already have been merged.
			delta, err := f.changes(ctx, f.round.cursor, false)
			if err != nil {
				return nil, err
			}
			if delta.Cursor <= f.round.cursor || len(delta.Heads) != 1 || delta.Heads[p] != tag {
				return nil, ErrChanged
			}
			f.round.cursor = delta.Cursor
			f.revisions[p] = tag
		}
		f.round.heads[p] = b
	}
	return io.NopCloser(bytes.NewReader(b)), nil
}

// Only an uninterrupted CAS chain can extend our observed prefix. A peer
// may have published between GET changes and our PUT. Leave its cursor due.
func (f *CloudTransport) observe(p string, b []byte, before, after string) error {
	if f.revisions[p] != cloudTag(b) {
		return ErrChanged
	}
	if strings.HasPrefix(p, "devices/") {
		f.round.heads[p] = b
	}
	if fmt.Sprint(f.round.cursor) == before {
		next, err := strconv.ParseInt(after, 10, 64)
		if err != nil || next < f.round.cursor {
			return ErrChanged
		}
		f.round.cursor = next
	}
	return nil
}

func (f *CloudTransport) objects(ctx context.Context, local map[string]File, hashes map[string]string) (map[string]bool, error) {
	verified := map[string]bool{}
	missing := map[string]int64{}
	batch := map[string]int64{}
	flush := func() error {
		if len(batch) == 0 {
			return nil
		}
		b, _ := json.Marshal(batch)
		resp, err := f.request(ctx, "POST", "missing", bytes.NewReader(b), "")
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		var absent []string
		if json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&absent) != nil || absent == nil {
			return ErrChanged
		}
		for _, h := range absent {
			size, ok := batch[h]
			if !ok {
				return ErrChanged
			}
			missing[h] = size
			delete(batch, h)
		}
		for h := range batch {
			verified[h] = true
		}
		clear(batch)
		return nil
	}
	for p, file := range local {
		h := hashes[p]
		if _, ok := missing[h]; ok || verified[h] {
			continue
		}
		batch[h] = file.Size
		if len(batch) == 4096 {
			if err := flush(); err != nil {
				return nil, err
			}
		}
	}
	if err := flush(); err != nil {
		return nil, err
	}
	r := f.round
	if r.journal != nil {
		if err := r.journal.QueueCloud(ctx, r.library, r.target, missing); err != nil {
			return nil, err
		}
	}
	return verified, nil
}

func (s *Service) acknowledgeCloud(ctx context.Context, r *cloudRound) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if r.journal != nil {
		b, err := json.Marshal(r.heads)
		if err != nil {
			return err
		}
		h := sha256.New()
		fmt.Fprintf(h, "%d\n", r.cursor)
		h.Write(b)
		receipt := fmt.Sprintf("%x\n", h.Sum(nil)) + string(b)
		if err = r.journal.AckCloud(ctx, r.library, r.target, r.cursor, receipt); err != nil {
			return err
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if ctx.Err() == nil && s.cfg.targetID() == r.target {
		s.cloudCursor = r.cursor
		s.cloudLibrary = r.library
		s.cloudTarget = r.target
		s.cloudHeads = r.heads
		s.cloudBoot = r.boot
	}
	return ctx.Err()
}

// A wakeup always schedules a normal round. Recheck the generation even when
// the new connection happens to use the same endpoint (A to B to A).
func (s *Service) waitCloud(ctx context.Context) bool {
	s.mu.Lock()
	c, epoch, cursor := s.cfg, s.epoch, s.cloudCursor
	if c.Kind != "cloud" || c.URL == "" || !c.FullLibrary || !c.Auto || s.switchCancel != nil || s.indexPausedLocked() || s.cloudTarget != c.targetID() || s.watchCancel != nil {
		s.mu.Unlock()
		return false
	}
	if done := s.roundDone; done != nil {
		s.mu.Unlock()
		// A local save may have started while the previous watch was held.
		// Subscribe from its new cursor as soon as it finishes.
		select {
		case <-ctx.Done():
			return false
		case <-done:
			return true
		}
	}
	ctx, cancel := context.WithCancel(ctx)
	s.watchCancel = cancel
	s.mu.Unlock()
	defer func() {
		cancel()
		s.mu.Lock()
		s.watchCancel = nil
		s.mu.Unlock()
	}()
	f, err := s.folderStorage(c)
	if err != nil {
		return false
	}
	defer f.close()
	transport := f.Transport.(*CloudTransport)
	delta, err := transport.waitChanges(ctx, cursor)
	if err != nil || delta.Cursor <= cursor {
		return false
	}
	if delta.Inline != nil && c.TLSPin != "" {
		s.followAppends(ctx, transport, delta, appendSequence{epoch: epoch, target: c.targetID(), cursor: cursor, after: cursor})
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if ctx.Err() != nil || s.epoch != epoch || s.cfg.targetID() != c.targetID() || s.switchCancel != nil || !s.cfg.Auto {
		return false
	}
	if s.cloudCursor == cursor {
		s.lastPoll = time.Time{}
	}
	return true
}
