package server

import (
	"context"
	"errors"
	"testing"
	"testing/synctest"

	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
)

func TestCancelledCourseRefreshDoesNotPublish(t *testing.T) {
	s := &Server{Bus: events.New(), Sources: &sources.Registry{}}
	observer, stop := s.Bus.Subscribe()
	defer stop()
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if err := s.syncCourses(ctx); !errors.Is(err, context.Canceled) {
		t.Errorf("got %v", err)
	}
	select {
	case <-observer:
		t.Fatal("announced an abandoned refresh")
	default:
	}
}

func TestWaitingCourseRefreshCancelsDuringActiveRound(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s := &Server{Bus: events.New(), Sources: &sources.Registry{}, courseDone: make(chan struct{})}
		ctx, cancel := context.WithCancel(t.Context())
		done := make(chan error, 1)
		go func() { done <- s.syncCourses(ctx) }()
		synctest.Wait()
		cancel()
		synctest.Wait()
		select {
		case err := <-done:
			if !errors.Is(err, context.Canceled) {
				t.Errorf("got %v", err)
			}
		default:
			t.Error("waiting request did not stop")
		}
		close(s.courseDone)
	})
}
