package datasync

import (
	"context"
	"errors"
	"log/slog"
	"time"
)

const (
	pollInterval    = 5 * time.Second
	webdavInterval  = 30 * time.Minute
	webdavSaveDelay = 12 * time.Second
	folderSaveDelay = 2 * time.Second
)

type pendingSync struct {
	timer *time.Timer
}

// Run polls the current connection after startup.
func (s *Service) Run(ctx context.Context) {
	s.cleanSnapshots()
	s.cleanImports(24 * time.Hour)
	s.mu.Lock()
	s.loadLocked()
	startup := 20 * time.Second
	if s.cfg.Kind == "cloud" {
		startup = 250 * time.Millisecond
	}
	dirty := s.cfg.PendingSave
	s.mu.Unlock()
	if dirty {
		s.runAutomaticSync(ctx, nil)
	}
	select {
	case <-ctx.Done():
		return
	case <-time.After(startup):
	}
	// Count from completion. A ticker can leave the next poll ready while
	// a slow transfer is still holding the operation gate.
	delay := pollInterval
	for {
		if s.runAutomaticSync(ctx, nil) {
			delay = min(2*delay, time.Minute)
		} else {
			delay = pollInterval
		}
		// The folder polling interval limits retries, not the lifetime of
		// a healthy change request. The host holds that request for 20s.
		started := time.Now()
		if delay != pollInterval || !s.waitCloud(ctx) {
			select {
			case <-ctx.Done():
				return
			case <-time.After(delay - time.Since(started)):
			}
		}
		if ctx.Err() != nil {
			return
		}
	}
}

// Soon coalesces local saves into one automatic round.
func (s *Service) Soon(ctx context.Context) { s.soon(ctx, "") }
func (s *Service) soon(ctx context.Context, dir string) {
	if ctx.Err() != nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	if !s.cfg.PendingSave {
		s.dirtyCanvas = dir
	} else if dir != s.dirtyCanvas {
		s.dirtyCanvas = ""
	}
	s.saveGeneration++
	if !s.cfg.PendingSave {
		s.cfg.PendingSave = true
		s.saveLocked()
	}
	if !s.cfg.FullLibrary || !s.cfg.Auto || !s.cfg.configured() {
		return
	}
	s.cancelPendingSyncLocked()
	delay := webdavSaveDelay
	if s.cfg.URL == "" || s.cfg.Kind == "cloud" {
		delay = folderSaveDelay
	}
	if s.cfg.Kind == "cloud" {
		delay = 250 * time.Millisecond
	}
	pending := &pendingSync{}
	s.pendingSync = pending
	s.scheduleSyncLocked(ctx, pending, delay)
}

func (s *Service) cancelPendingSyncLocked() {
	if s.pendingSync != nil {
		s.pendingSync.timer.Stop()
		s.pendingSync = nil
	}
}

func (s *Service) cancelWatchLocked() {
	if s.watchCancel != nil {
		s.watchCancel()
	}
}

func (s *Service) resetAutomaticSyncLocked() {
	s.cancelWatchLocked()
	s.cancelPendingSyncLocked()
	s.idle = nil
	s.restoreIdle = false
	s.lastPoll = time.Time{}
	s.lastResume = time.Time{}
	s.cloudHeads = nil
	s.cloudBoot = cloudBootstrap{}
	s.cloudHint = verifiedHead{}
}

func (s *Service) scheduleSyncLocked(ctx context.Context, pending *pendingSync, delay time.Duration) {
	pending.timer = time.AfterFunc(delay, func() {
		job := func() { s.runAutomaticSync(ctx, pending) }
		if s.Launch != nil {
			s.Launch(job)
		} else {
			job()
		}
	})
}

func (s *Service) automaticSyncDueLocked(pending *pendingSync) bool {
	if !s.cfg.FullLibrary || !s.cfg.Auto || !s.cfg.configured() || s.indexPausedLocked() {
		return false
	}
	if pending != nil {
		return pending == s.pendingSync
	}
	if s.cfg.Kind == "cloud" && s.cloudTarget != s.cfg.targetID() {
		return true
	}
	return s.cfg.PendingSave && s.pendingSync == nil || s.cfg.URL == "" || time.Since(s.lastPoll) >= webdavInterval
}

// Admission rechecks the pending work inside the transfer gate.
func (s *Service) admitAutomaticSyncLocked(pending *pendingSync) bool {
	if !s.automaticSyncDueLocked(pending) {
		return false
	}
	if pending != nil {
		s.pendingSync = nil
	} else {
		s.lastPoll = time.Now()
	}
	return true
}

// runAutomaticSync reports whether the next poll should back off. Busy
// work stays due and explicit saves keep their independent debounce.
func (s *Service) runAutomaticSync(ctx context.Context, pending *pendingSync) bool {
	s.mu.Lock()
	s.loadLocked()
	due := s.automaticSyncDueLocked(pending)
	s.mu.Unlock()
	if !due || pending == nil && s.folderUnchanged(ctx) {
		return false
	}
	round, cancel := context.WithTimeout(ctx, 2*time.Hour)
	defer cancel()
	result, err := s.sync(round, func() bool { return s.admitAutomaticSyncLocked(pending) })
	if errors.Is(err, ErrBusy) {
		if pending != nil {
			s.mu.Lock()
			if s.pendingSync == pending && ctx.Err() == nil {
				s.scheduleSyncLocked(ctx, pending, 250*time.Millisecond)
			}
			s.mu.Unlock()
		}
		return false
	}
	if err != nil && ctx.Err() == nil {
		slog.Warn("automatic sync", "err", err)
	}
	return err != nil || result.Partial
}

// Resume coalesces foreground refreshes.
func (s *Service) Resume(ctx context.Context) (Result, error) {
	if s.folderUnchanged(ctx) {
		return Result{}, nil
	}
	return s.sync(ctx, func() bool {
		cooldown := s.cfg.URL != "" || (s.idle == nil && !s.cfg.PendingSave && s.pendingRefreshLocked() == (RefreshScope{}))
		if !s.cfg.FullLibrary || !s.cfg.Auto || !s.cfg.configured() || cooldown && time.Since(s.lastResume) < 20*time.Second {
			return false
		}
		s.lastResume = time.Now()
		return true
	})
}

// Flush marks work durable before a background transfer can be admitted.
func (s *Service) MarkPending() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	if !s.cfg.FullLibrary || !s.cfg.Auto || !s.cfg.configured() {
		return nil
	}
	s.saveGeneration++
	next := s.cfg
	s.dirtyCanvas = ""
	next.PendingSave = true
	if err := s.persistConfigLocked(next); err != nil {
		return err
	}
	s.cfg = next
	return nil
}
func (s *Service) Flush(ctx context.Context) (Result, error) {
	return s.sync(ctx, func() bool { return s.cfg.FullLibrary && s.cfg.Auto && s.cfg.PendingSave })
}

func (s *Service) StopTimers() { s.mu.Lock(); defer s.mu.Unlock(); s.cancelPendingSyncLocked() }
