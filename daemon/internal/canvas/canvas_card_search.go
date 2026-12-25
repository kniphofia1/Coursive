package canvas

import (
	"context"
	"fmt"
	"os"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// cardText is the searchable text of one card, lower-cased alongside.
type cardText struct {
	id, title, body, lower string
}

// canvasCards caches a canvas's card text until its files change. Canvas
// files arrive by sync as well as by saves, so the key is read from disk.
type canvasCards struct {
	key   string
	cards []cardText
}

func canvasCardsKey(root *os.Root, ref canvasRef) string {
	var b strings.Builder
	for _, rel := range []string{canvasfiles.Directory + "/changes"} {
		if st, err := root.Lstat(ref.Dir + "/" + rel); err == nil {
			fmt.Fprintf(&b, "%d/%d;", st.ModTime().UnixNano(), st.Size())
		} else {
			b.WriteString("-;")
		}
	}
	return b.String()
}

func readCanvasCards(root *os.Root, ref canvasRef) ([]cardText, error) {
	d, err := ReadStudy(root, ref.Dir)
	if err != nil {
		return nil, err
	}
	cards := make([]cardText, 0, len(d.Objects)+len(d.PluginObjects))
	add := func(id, title, body string) {
		if strings.TrimSpace(title+body) != "" {
			cards = append(cards, cardText{id, title, body, strings.ToLower(title + "\n" + body)})
		}
	}
	for _, o := range d.Objects {
		add(o.ID, o.Title, StudyText(o))
	}
	for _, o := range d.PluginObjects {
		add(o.ID, o.Content.Title, o.Content.Text)
	}
	return cards, nil
}

// searchCanvasCards matches card titles and text. Cards on canvas come first
// (tier 1), then cards on canvases of pack (tier 2), then the rest (tier 4).
func (l *Service) searchCanvasCards(ctx context.Context, q, canvas, pack string, scoped bool) ([]store.UnifiedHit, error) {
	ids, err := l.CanvasIDs(ctx, "")
	if err != nil {
		return nil, err
	}
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	refs, err := l.canvasRefsLocked(ctx, root, ids)
	if err != nil {
		return nil, err
	}
	lower := strings.ToLower(q)
	live := make(map[string]canvasCards, len(refs))
	hits := []store.UnifiedHit{}
	for _, ref := range refs {
		if scoped && ref.id != canvas {
			continue
		}
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		key := canvasCardsKey(root, ref)
		c, ok := l.cardCache[ref.id]
		if !ok || c.key != key {
			cards, err := readCanvasCards(root, ref)
			if skippedCanvas(err) {
				continue
			}
			if err != nil {
				return nil, err
			}
			c = canvasCards{key, cards}
		}
		live[ref.id] = c
		tier := 4
		if ref.id == canvas {
			tier = 1
		} else if pack != "" && slices.Contains(ref.packs, pack) {
			tier = 2
		}
		for _, card := range c.cards {
			at := strings.Index(card.lower, lower)
			if at < 0 {
				continue
			}
			title := card.title
			if title == "" {
				title = ref.title
			}
			// Offsets count runes; the lowered text keeps the original's runes.
			body := []rune(card.title + "\n" + card.body)
			pos := min(len([]rune(card.lower[:at])), len(body))
			snippet := strings.TrimSpace(string(body[max(0, pos-32):min(len(body), pos+148)]))
			hits = append(hits, store.UnifiedHit{Kind: "card", Tier: tier, CanvasID: ref.id, CanvasTitle: ref.title, CardID: card.id, PackID: ref.course, LectureID: lectureOf(ref), Title: title, Snippet: snippet})
		}
	}
	if !scoped {
		l.cardCache = live
	}
	return hits, nil
}

func lectureOf(ref canvasRef) string {
	if ref.kind == "lecture" {
		return ref.raw
	}
	return ""
}
