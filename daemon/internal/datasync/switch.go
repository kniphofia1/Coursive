package datasync

import (
	"context"
	"errors"
	"time"
)

// Switching describes transient work. Only an atomically installed connection
// survives a restart. The previous one stays usable after a failed probe.
type Switching struct {
	Generation uint64 `json:"generation"`
	State      string `json:"state"`
	Error      string `json:"error,omitempty"`
}

// BeginSwitch admits a new generation without waiting for transport or the
// previous round's cleanup. A stale worker can never install its credentials.
func (s *Service) BeginSwitch(parent context.Context, in Settings) (Status, error) {
	if parent.Err() != nil {
		return Status{}, parent.Err()
	}
	if in.Kind != "off" && in.Kind != "folder" && in.Kind != "webdav" && in.Kind != "cloud" {
		return Status{}, errors.New("不支持的同步方式")
	}
	ctx, cancel := context.WithTimeout(parent, 2*time.Hour)
	s.mu.Lock()
	s.loadLocked()
	if in.Adopt && in.Pair != "" {
		if in.ConfirmGeneration != s.epoch || s.pairRetry == nil || s.pairRetry.Pair != in.Pair {
			s.mu.Unlock()
			cancel()
			return Status{}, ErrConfirmJoin
		}
		in = *s.pairRetry
		in.Pair = ""
		in.Adopt = true
	}
	s.pairRetry = nil
	s.cancelWatchLocked()
	if s.switchCancel != nil {
		s.switchCancel()
	}
	if s.roundCancel != nil {
		s.roundCancel()
	}
	s.epoch++
	epoch := s.epoch
	s.switchCancel = cancel
	s.switching = &Switching{Generation: epoch, State: "checking"}
	s.mu.Unlock()
	work := func() {
		defer cancel()
		err := s.switchConnection(ctx, in, epoch)
		if err == nil && !s.Status().Embedded {
			s.StopHost()
		}
		s.mu.Lock()
		if s.epoch != epoch {
			s.mu.Unlock()
			return
		}
		state := &Switching{Generation: epoch, State: "connected"}
		if err != nil {
			state.State = "failed"
			state.Error = err.Error()
			if errors.Is(err, ErrConfirmJoin) {
				state.State = "confirm_join"
			}
			if errors.Is(err, ErrIncomplete) || errors.Is(err, errMissingMarker) {
				state.State = "waiting"
			}
		}
		s.switching = state
		s.switchCancel = nil
		s.mu.Unlock()
		if err == nil && in.Kind != "off" {
			s.publish("sync_changed", map[string]string{"what": "folder"})
		}
		s.publish("sync_changed", state)
	}
	if s.Launch != nil {
		s.Launch(work)
	} else {
		go work()
	}
	return s.Status(), nil
}

func (s *Service) CancelSwitch(generation uint64) Status {
	s.mu.Lock()
	if s.epoch == generation && s.switchCancel != nil {
		s.epoch++
		s.switchCancel()
		s.switchCancel = nil
		s.switching = &Switching{Generation: generation, State: "cancelled"}
	}
	s.mu.Unlock()
	return s.Status()
}

func (s *Service) switchConnection(ctx context.Context, in Settings, epoch uint64) error {
	if err := s.control.acquire(ctx); err != nil {
		return err
	}
	defer s.control.Unlock()
	s.mu.Lock()
	done := s.roundDone
	s.mu.Unlock()
	if done != nil {
		select {
		case <-done:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	if in.Kind == "off" {
		s.mu.Lock()
		defer s.mu.Unlock()
		if ctx.Err() != nil || s.epoch != epoch {
			return context.Canceled
		}
		return s.disconnectLocked()
	}
	_, err := s.configureFolder(ctx, in, epoch)
	return err
}

func (s *Service) disconnectLocked() error {
	next := config{DeviceID: s.cfg.DeviceID, Folder: "Coursive", refreshState: s.cfg.refreshState, PendingSave: s.cfg.PendingSave}
	return s.installConnectionLocked(next, "")
}
