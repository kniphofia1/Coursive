package server

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/events"
)

func (s *Server) events(w http.ResponseWriter, r *http.Request) {
	StreamEvents(w, r, s.Bus, func() map[string]any { return map[string]any{"sources": s.sourceState(), "agent": s.Agent.Status()} })
}

// StreamEvents binds a subscriber and its heartbeat to one HTTP response.
func StreamEvents(w http.ResponseWriter, r *http.Request, bus *events.Bus, snapshot func() map[string]any) {
	_, okf := w.(http.Flusher)
	if !okf {
		http.Error(w, "streaming unsupported", 500)
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("X-Accel-Buffering", "no")
	ch, unsub := bus.Subscribe()
	defer unsub()
	controller := http.NewResponseController(w)
	// Set the deadline only during a write. Waiting for the next event
	// must not expire an otherwise healthy connection.
	send := func(frame string) bool {
		if err := controller.SetWriteDeadline(time.Now().Add(10 * time.Second)); err == nil {
			defer controller.SetWriteDeadline(time.Time{})
		} else if !errors.Is(err, http.ErrNotSupported) {
			return false
		}
		if _, err := io.WriteString(w, frame); err != nil {
			return false
		}
		return controller.Flush() == nil
	}
	hello, err := json.Marshal(map[string]any{"type": "hello", "data": snapshot()})
	if err != nil {
		http.Error(w, "event snapshot unavailable", http.StatusInternalServerError)
		return
	}
	if !send("data: " + string(hello) + "\n\n") {
		return
	}
	ping := time.NewTicker(20 * time.Second)
	defer ping.Stop()
	for {
		select {
		case <-r.Context().Done():
			return
		case msg := <-ch:
			if !send("data: " + string(msg) + "\n\n") {
				return
			}
		case <-ping.C:
			if !send(": ping\n\n") {
				return
			}
		}
	}
}
