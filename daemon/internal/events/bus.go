// Package events fans out daemon events to SSE subscribers.
package events

import (
	"encoding/json"
	"slices"
	"sync"
)

type Event struct {
	Type string `json:"type"`
	Data any    `json:"data"`
}

type Bus struct {
	mu   sync.Mutex
	subs []chan []byte
}

func New() *Bus { return &Bus{} }

func (b *Bus) Publish(typ string, data any) {
	// Order the empty check with Subscribe. An overlapping first subscriber
	// receives events admitted after registration. Encoding runs unlocked.
	b.mu.Lock()
	empty := len(b.subs) == 0
	b.mu.Unlock()
	if empty {
		return
	}
	msg, err := json.Marshal(Event{Type: typ, Data: data})
	if err != nil {
		return
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	for _, ch := range b.subs {
		select {
		case ch <- msg:
		default: // slow subscriber: drop rather than block the daemon
		}
	}
}

func (b *Bus) Subscribe() (chan []byte, func()) {
	ch := make(chan []byte, 256)
	b.mu.Lock()
	b.subs = append(b.subs, ch)
	b.mu.Unlock()
	return ch, func() {
		b.mu.Lock()
		if i := slices.Index(b.subs, ch); i >= 0 {
			b.subs = slices.Delete(b.subs, i, i+1)
		}
		b.mu.Unlock()
	}
}
