package server

import (
	"context"
	"errors"
	"net/http/httptest"
	"testing"
	"testing/synctest"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/events"
)

type eventRecorder struct {
	*httptest.ResponseRecorder
	deadline time.Time
	broken   bool
}

func (w *eventRecorder) SetWriteDeadline(d time.Time) error { w.deadline = d; return nil }
func (w *eventRecorder) FlushError() error {
	if !w.deadline.After(time.Now()) {
		return errors.New("unbounded write")
	}
	if w.broken {
		return errors.New("lost client")
	}
	w.Flush()
	return nil
}
func TestStreamEventsReleasesBrokenSubscribers(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		bus := events.New()
		recorder := &eventRecorder{ResponseRecorder: httptest.NewRecorder()}
		done := make(chan struct{})
		go func() {
			defer close(done)
			StreamEvents(recorder, httptest.NewRequestWithContext(ctx, "GET", "/api/events", nil), bus, func() map[string]any { return map[string]any{"id": "test"} })
		}()
		synctest.Wait()
		if !recorder.Flushed || recorder.Body.String() != "data: {\"data\":{\"id\":\"test\"},\"type\":\"hello\"}\n\n" {
			t.Fatalf("unexpected hello %q", recorder.Body.String())
		}
		if !recorder.deadline.IsZero() {
			t.Fatal("deadline persisted between writes")
		}
		recorder.broken = true
		bus.Publish("progress", 1)
		synctest.Wait()
		select {
		case <-done:
		default:
			t.Error("kept streaming after flush failed")
		}
	})
}
