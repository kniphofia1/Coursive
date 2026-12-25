package notion

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"maps"
	"os"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

var errPersistence = errors.New("无法保存 Notion 同步记录，请检查文件和磁盘空间")

func (s *Service) load() {
	s.once.Do(func() {
		s.writer = make(chan struct{}, 1)
		b, err := os.ReadFile(s.Path)
		if errors.Is(err, os.ErrNotExist) {
			return
		}
		var st state
		if err != nil || json.Unmarshal(b, &st) != nil {
			s.damaged = true
			slog.Warn("notion: unreadable sync record, preserving file")
			return
		}
		s.st = st
		if st.Token != "" {
			if token, err := vault.Unseal(st.Token); err == nil {
				s.token = token
			} else {
				slog.Warn("notion: saved credential unavailable")
			}
		}
	})
}

// One writer owns publication at a time. Readers retain the previous
// immutable snapshot during marshaling, fsync, and replacement.
func (s *Service) commit(ctx context.Context, change func(*state, *string) error) error {
	s.load()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case s.writer <- struct{}{}:
	}
	defer func() { <-s.writer }()
	if err := ctx.Err(); err != nil {
		return err
	}
	s.mu.Lock()
	next, token := s.st, s.token
	s.mu.Unlock()
	if err := change(&next, &token); err != nil {
		return err
	}
	if next.Token == "" {
		if err := os.Remove(s.Path); err != nil && !errors.Is(err, os.ErrNotExist) {
			return errPersistence
		}
		s.damaged = false
	} else {
		if s.damaged {
			return errPersistence
		}
		b, err := json.MarshalIndent(next, "", "  ")
		if err != nil || filecommit.WriteFile(s.Path, b, 0600) != nil {
			return errPersistence
		}
	}
	s.mu.Lock()
	changed := next.Token != s.st.Token || next.Parent != s.st.Parent || next.Token == ""
	var cancel context.CancelFunc
	if changed {
		next.version = s.st.version + 1
		cancel = s.cancel
	}
	s.st, s.token = next, token
	s.mu.Unlock()
	// A superseded round may still be returning from an HTTP request.
	// Cancel before admitting its next checkpoint.
	if cancel != nil {
		cancel()
	}
	return nil
}

func (s *Service) checkpoint(ctx context.Context, pages map[string]entry) error {
	return s.commit(ctx, func(next *state, _ *string) error {
		next.Pages = maps.Clone(pages)
		return nil
	})
}
