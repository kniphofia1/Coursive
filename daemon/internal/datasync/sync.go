package datasync

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"time"
)

func hashFile(p string) (string, error) {
	f, err := os.Open(p)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// Sync runs one round on the configured connection.
func (s *Service) Sync(ctx context.Context) (Result, error) {
	return s.sync(ctx, nil)
}

// admit, when supplied, checks automatic work under the transfer and settings locks.
func (s *Service) sync(ctx context.Context, admit func() bool) (Result, error) {
	if err := ctx.Err(); err != nil {
		return Result{}, err
	}
	if !s.controlAvailable() {
		return Result{}, ErrBusy
	}
	admitted := false
	var completed *Result
	defer func() {
		if !admitted {
			s.control.Unlock()
			return
		}
		s.mu.Lock()
		s.running, s.progress, s.roundCancel = false, nil, nil
		close(s.roundDone)
		s.roundDone = nil
		s.mu.Unlock()
		// A completion observer may immediately disconnect or start another
		// round. Release the old round before delivering the event.
		if completed != nil {
			s.publish("sync_done", struct {
				Result
				Targeted bool `json:"targeted"`
			}{*completed, true})
		}
	}()
	s.mu.Lock()
	s.loadLocked()
	if s.switchCancel != nil {
		s.mu.Unlock()
		return Result{}, ErrBusy
	}
	if admit != nil && (s.indexPausedLocked() || !admit()) {
		s.mu.Unlock()
		return Result{}, nil
	}
	if !s.cfg.configured() {
		s.mu.Unlock()
		return Result{}, ErrNotConfigured
	}
	checkRoots, rootErr := s.Roots.retainIdentity()
	if rootErr != nil {
		s.mu.Unlock()
		return Result{}, rootErr
	}
	if admit == nil && !s.cfg.FullLibrary {
		next := s.cfg
		next.FullLibrary = true
		if err := s.persistConfigLocked(next); err != nil {
			s.mu.Unlock()
			return Result{}, err
		}
		s.cfg = next
	}
	// A manual recovery must allow one subsequent automatic admission.
	recovering := s.indexPausedLocked()
	if admit != nil && s.cfg.Kind == "cloud" && s.cfg.PendingSave && s.dirtyCanvas != "" && !recovering {
		ctx = context.WithValue(ctx, scanHint{}, s.dirtyCanvas)
	}
	generation := s.saveGeneration
	epoch := s.epoch
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	s.roundCancel = cancel
	s.idle = nil
	s.restoreIdle = false
	s.running = true
	s.roundDone = make(chan struct{})
	admitted = true
	s.indexRemaining = syncIndexTimeout
	s.mu.Unlock()
	s.control.Unlock()
	s.setProgress(&Progress{Step: "连接同步资料库"})
	res, err := s.transfer(ctx, admit != nil)
	if err != nil || res.Downloaded != 0 || res.Deleted != 0 || res.Partial || res.ConflictDir != "" {
		s.burst = nil
	}
	res.At = time.Now().UnixMilli()
	if err != nil {
		res.Error = err.Error()
		res.Rebind = errors.Is(err, errBridge)
	}
	s.mu.Lock()
	if recovering || epoch != s.epoch || err != nil || ctx.Err() != nil || generation != s.saveGeneration ||
		!res.converged() || s.pendingRefreshLocked() != (RefreshScope{}) {
		s.idle = nil
	}
	if epoch != s.epoch {
		s.cfg.PendingSave = true
		if checkRoots() == nil {
			s.saveLocked()
		}
		s.mu.Unlock()
		completed = &Result{Partial: true}
		return *completed, context.Canceled
	}
	if s.pendingRefreshLocked() != (RefreshScope{}) {
		if s.indexPausedLocked() && res.Error == "" {
			res.Error = "资料库索引多次超时，已暂停自动同步。请手动同步以重试索引。"
		} else {
			res.Errors = append(res.Errors, "已接收的资料或会话尚未刷新，下一次同步会重试")
		}
		res.Partial = true
	}
	if err == nil && !res.Partial && generation == s.saveGeneration {
		s.cfg.PendingSave = false
		s.cancelPendingSyncLocked()
	}
	if err == nil && !res.Partial {
		res.Phase = "complete"
	} else if res.Waiting > 0 && err == nil {
		res.Phase = "waiting"
	}
	s.cfg.Last = &res
	// Do not recreate a private root that disappeared during the round.
	if checkRoots() == nil {
		s.saveLocked()
	}
	s.mu.Unlock()
	if err == nil && ctx.Err() == nil && !res.Partial && res.Error == "" && len(res.Errors) == 0 && res.ConflictDir == "" && checkRoots() == nil {
		s.mu.Lock()
		clean := generation == s.saveGeneration && !s.cfg.PendingSave
		s.mu.Unlock()
		if clean {
			if e := s.sweepAttachments(time.Now()); e != nil {
				slog.Warn("attachment collection deferred", "error", e)
			}
		}
	}
	completed = &res
	return res, err
}

func keptPath(root, p string) string {
	return filepath.Join(root, filepath.FromSlash(strings.TrimPrefix(p, "library/")))
}

// Keep the normal status and gate cleanup path after an unexpected background failure.
func (s *Service) transfer(ctx context.Context, automatic bool) (res Result, err error) {
	if automatic {
		defer func() {
			if recover() != nil {
				res.Partial = true
				err = errors.New("自动同步意外中断，请检查同步目录后重试")
			}
		}()
	}
	return s.syncFolder(ctx)
}
