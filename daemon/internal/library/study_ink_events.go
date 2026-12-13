package library

import (
	"slices"
	"sort"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

// A stroke may be chunked into segments. Count a gesture at most once
// per card, and account for partial erasure of a surviving stroke.
func inkChanges(old, next StudyDocument) []pluginfabric.InkSummary {
	if len(old.Strokes) == 0 && len(next.Strokes) == 0 {
		return nil
	}
	before := map[string]StudyStroke{}
	for _, s := range old.Strokes {
		before[s.ID] = s
	}
	type mark struct {
		card, gesture string
		erased        bool
	}
	changes := map[mark]bool{}
	record := func(d StudyDocument, s StudyStroke, erased bool) {
		card := s.Anchor
		if card == "" && len(s.Points) > 0 {
			// Plugin cards have no native ink anchor. Resolve only changed strokes.
			x, y := s.Points[0][0], s.Points[0][1]
			for i := len(d.PluginObjects) - 1; i >= 0; i-- {
				o := &d.PluginObjects[i]
				g := o.Geometry
				if x >= g.X && x <= g.X+g.W && y >= g.Y && y <= g.Y+g.H {
					card = o.ID
					break
				}
			}
		}
		if card == "" {
			return
		}
		key := s.Gesture
		if key == "" {
			key = s.ID
		}
		changes[mark{card, key, erased}] = true
	}
	for _, s := range next.Strokes {
		prior, exists := before[s.ID]
		delete(before, s.ID)
		switch {
		case !exists:
			record(next, s, false)
		case len(prior.Points) > len(s.Points):
			record(old, prior, true)
		case len(prior.Points) < len(s.Points) && slices.Equal(prior.Points, s.Points[:len(prior.Points)]):
			record(next, s, false)
		}
	}
	for _, s := range before {
		record(old, s, true)
	}
	stamp := time.Now().UnixMilli()
	totals := map[string]pluginfabric.InkSummary{}
	for change := range changes {
		c := totals[change.card]
		c.Card, c.LastActive = change.card, stamp
		if change.erased {
			c.Erased++
		} else {
			c.Added++
		}
		totals[change.card] = c
	}
	out := make([]pluginfabric.InkSummary, 0, len(totals))
	for _, v := range totals {
		out = append(out, v)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Card < out[j].Card })
	return out
}
