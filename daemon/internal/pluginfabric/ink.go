package pluginfabric

import (
	"context"
	"crypto/rand"
	"time"
)

// InkSummary is the complete observer payload. Never include geometry,
// text, screenshots, file names or a transferable source capability.
type InkSummary struct {
	Card       string `json:"card_id"`
	Added      int    `json:"added"`
	Erased     int    `json:"erased"`
	LastActive int64  `json:"last_active_ms"`
}

type InkEvent struct {
	Schema  string       `json:"schema"`
	Trace   string       `json:"traceId"`
	Scope   string       `json:"scope"`
	Timeout int64        `json:"timeout_ms"`
	Cards   []InkSummary `json:"cards"`
}

// The observer lane is bounded and best effort. A slow or unavailable
// plugin cannot block a save or allocate one goroutine per stroke.
func InkBus(ctx context.Context, deliver func(context.Context, InkEvent)) func(string, []InkSummary) {
	queue := make(chan InkEvent, 16)
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case event := <-queue:
				if ctx.Err() != nil {
					return
				}
				deadline, cancel := context.WithTimeout(ctx, time.Duration(event.Timeout)*time.Millisecond)
				deliver(deadline, event)
				cancel()
			}
		}
	}()
	return func(scope string, cards []InkSummary) {
		if len(cards) == 0 || ctx.Err() != nil {
			return
		}
		event := InkEvent{"canvas.card.ink@1", rand.Text(), scope, 3000, cards}
		select {
		case queue <- event:
		default:
		}
	}
}
