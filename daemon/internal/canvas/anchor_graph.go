package canvas

import (
	"encoding/json"
	"strings"
	"unicode/utf16"
	"unicode/utf8"
)

// Locator uses desk locate's UTF-16 offsets, one-based pages, normalized
// left/top/width/height and millisecond ranges. Quiz indexes are zero-based.
type Locator struct {
	StrokeIDs []string  `json:"stroke_ids,omitempty"`
	Kind      string    `json:"kind"`
	Card      string    `json:"card"`
	CanvasID  string    `json:"canvas_id,omitempty"`
	Quote     string    `json:"quote,omitempty"`
	Start     int       `json:"start"`
	End       int       `json:"end,omitempty"`
	Page      int       `json:"page,omitempty"`
	Region    []float64 `json:"region,omitempty"`
	From      int64     `json:"from_ms"`
	To        int64     `json:"to_ms,omitempty"`
	Item      *int      `json:"item_index,omitempty"`
}
type AnchorLink struct {
	ID       string  `json:"id"`
	Source   Locator `json:"source"`
	Target   Locator `json:"target"`
	Relation string  `json:"relation"`
	Preview  string  `json:"preview"`
}

func (l Locator) Valid() bool {
	if !ValidStudyID(l.Card) || len(l.CanvasID) > 1024 || len(l.Quote) > 4096 || strings.ContainsAny(l.CanvasID, "\x00\r\n") {
		return false
	}
	switch l.Kind {
	case "card":
		return true
	case "text":
		return l.Start >= 0 && l.End > l.Start
	case "image":
		return ValidRegion(l.Region, true)
	case "ink":
		if len(l.StrokeIDs) == 0 || len(l.StrokeIDs) > 512 || !ValidRegion(l.Region, true) {
			return false
		}
		for _, id := range l.StrokeIDs {
			if !ValidStudyID(id) {
				return false
			}
		}
		return true
	case "pdf":
		return l.Page > 0 && ValidRegion(l.Region, true)
	case "media":
		return l.From >= 0 && (l.To == 0 || l.To > l.From) && l.From <= 604800000 && l.To <= 604800000
	case "quiz_item":
		return l.Item != nil && *l.Item >= 0
	}
	return false
}

func (a AnchorLink) Valid() bool {
	if !ValidStudyID(a.ID) || !a.Source.Valid() || !a.Target.Valid() || strings.TrimSpace(a.Preview) == "" || strings.ContainsAny(a.Preview, "\r\n") || utf8.RuneCountInString(a.Preview) > 300 {
		return false
	}
	switch a.Relation {
	case "define", "evidence", "drill", "expand", "compare":
		return true
	}
	return false
}

// Relocate will not attach a citation to a different occurrence on a guess.
func (l Locator) Relocate(text string) (Locator, bool) {
	if !l.Valid() || l.Kind != "text" {
		return l, false
	}
	u := utf16.Encode([]rune(text))
	boundary := func(i int) bool {
		return i == 0 || i == len(u) || !utf16.IsSurrogate(rune(u[i-1])) || !utf16.IsSurrogate(rune(u[i])) || u[i-1] >= 0xdc00 || u[i] < 0xdc00
	}
	if l.End <= len(u) && boundary(l.Start) && boundary(l.End) && (l.Quote == "" || string(utf16.Decode(u[l.Start:l.End])) == l.Quote) {
		return l, true
	}
	if l.Quote == "" {
		return l, false
	}
	i := strings.Index(text, l.Quote)
	if i < 0 || strings.Contains(text[i+1:], l.Quote) {
		return l, false
	}
	l.Start = len(utf16.Encode([]rune(text[:i])))
	l.End = l.Start + len(utf16.Encode([]rune(l.Quote)))
	return l, true
}

func (o StudyObject) Links() []AnchorLink {
	var links []AnchorLink
	for _, raw := range o.AnchorLinks {
		var a AnchorLink
		if json.Unmarshal(raw, &a) == nil && a.Valid() && a.Source.Card == o.ID {
			links = append(links, a)
		}
	}
	return links
}

func ValidTerm(scope, slug string) bool {
	for _, part := range []string{scope, slug} {
		if !ValidStudyID(part) || part == "." || part == ".." || strings.TrimSpace(part) != part || strings.ContainsAny(part, "\r\n") {
			return false
		}
	}
	return true
}

func (o StudyObject) hasAnchorData() bool {
	return len(o.AnchorLinks) != 0 || o.TermScope != "" || o.TermSlug != ""
}

// Some v9 clients predate anchors. A normal edit from one of those clients
// omits the fields completely. Explicit link lists and desk undo are distinct.
func preserveOmittedAnchors(next *StudyDocument, old StudyDocument) {
	var prior map[string]StudyObject
	for _, card := range old.Objects {
		if card.hasAnchorData() {
			if prior == nil {
				prior = make(map[string]StudyObject)
			}
			prior[card.ID] = card
		}
	}
	if prior == nil {
		return
	}
	for i := range next.Objects {
		card := &next.Objects[i]
		saved, ok := prior[card.ID]
		if !ok || saved.Type != card.Type {
			continue
		}
		if card.AnchorLinks == nil {
			card.AnchorLinks = saved.AnchorLinks
		}
		if card.TermScope == "" && card.TermSlug == "" {
			card.TermScope, card.TermSlug = saved.TermScope, saved.TermSlug
		}
	}
}
