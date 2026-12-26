package server

import (
	"math"
	"slices"
	"strings"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

type inkBox struct {
	X      float64 `json:"x"`
	Y      float64 `json:"y"`
	Width  float64 `json:"width"`
	Height float64 `json:"height"`
	Layer  string  `json:"layer"`
}

func (b inkBox) union(v inkBox) inkBox {
	x, y := min(b.X, v.X), min(b.Y, v.Y)
	return inkBox{x, y, max(b.X+b.Width, v.X+v.Width) - x, max(b.Y+b.Height, v.Y+v.Height) - y, b.Layer}
}

type deskVisibility struct {
	layers map[string]bool
	cards  map[string]board.StudyObject
}

func visibleDesk(d board.StudyDocument) deskVisibility {
	v := deskVisibility{map[string]bool{}, map[string]board.StudyObject{}}
	for _, l := range d.Layers {
		v.layers[l.ID] = l.Visible
	}
	for _, o := range d.Objects {
		if v.layers[o.Layer] {
			v.cards[o.ID] = o
		}
	}
	return v
}
func (v deskVisibility) stroke(s board.StudyStroke) bool {
	if !v.layers[s.Layer] || len(s.Points) == 0 {
		return false
	}
	if s.Anchor == "" {
		return true
	}
	c, ok := v.cards[s.Anchor]
	return ok && !c.Collapsed && (s.Page == 0 || s.Page == c.Page)
}

// Merge nearby strokes on each visible layer. At the cap, fold further strokes
// into the nearest box of that layer, preserving a conservative avoidance area.
func deskInkBounds(d board.StudyDocument) []inkBox {
	v := visibleDesk(d)
	out := []inkBox{}
	for _, s := range d.Strokes {
		if !v.stroke(s) || s.Space == "pdf_page_norm" || s.Space == "md_doc_local" {
			continue
		}
		left, right := s.Points[0][0], s.Points[0][0]
		top, bottom := s.Points[0][1], s.Points[0][1]
		for _, p := range s.Points[1:] {
			left = min(left, p[0])
			right = max(right, p[0])
			top = min(top, p[1])
			bottom = max(bottom, p[1])
		}
		b := inkBox{left - s.Width, top - s.Width, right - left + 2*s.Width, bottom - top + 2*s.Width, s.Layer}
		closest, dist := -1, math.Inf(1)
		for i := 0; i < len(out); i++ {
			o := out[i]
			if o.Layer != b.Layer {
				continue
			}
			dx := max(0, o.X-b.X-b.Width, b.X-o.X-o.Width)
			dy := max(0, o.Y-b.Y-b.Height, b.Y-o.Y-o.Height)
			gap := math.Hypot(dx, dy)
			if gap < dist {
				closest, dist = i, gap
			}
		}
		if closest >= 0 && (dist <= 24 || len(out) >= 128) {
			out[closest] = out[closest].union(b)
		} else {
			out = append(out, b)
		}
	}
	return out
}

func deskAnnotations(d board.StudyDocument) []map[string]any {
	v := visibleDesk(d)
	hiddenCards := map[string]bool{}
	for _, card := range d.Objects {
		if !v.layers[card.Layer] {
			hiddenCards[card.ID] = true
		}
	}
	out := []map[string]any{}
	for _, c := range d.Objects {
		if !v.layers[c.Layer] {
			continue
		}
		kind := ""
		switch {
		case c.Type == "text" && (c.Generation == "markdown-annotation" || c.Generation == "pdf-annotation"):
			kind = "passageNote"
		case c.Type == "text" && strings.HasPrefix(c.Generation, "canvas-turn:"), c.Type == "conversation" && (c.Generation == "markdown-aside" || c.Generation == "selection-aside"):
			kind = "derivedAsideCard"
		}
		if kind == "" {
			continue
		}
		anchors := []map[string]any{}
		for _, a := range c.Sources {
			if hiddenCards[a.ObjectID] {
				continue
			}
			source, ok := v.cards[a.ObjectID]
			state := "unavailable"
			if ok {
				state = "linked"
				if a.Quote != "" && source.Text != "" && !strings.Contains(source.Text, a.Quote) {
					state = "changed"
				}
			}
			anchors = append(anchors, map[string]any{"id": a.ID, "object_id": a.ObjectID, "kind": a.Kind, "page": a.Page, "start": a.Start, "end": a.End, "status": state, "quote": a.Quote})
		}
		out = append(out, map[string]any{"card_id": c.ID, "kind": kind, "text": c.Text, "anchors": anchors, "highlight": kind == "passageNote"})
	}
	for _, s := range d.Strokes {
		if v.stroke(s) && s.Tool == "highlighter" {
			status := "canvas"
			if s.Anchor != "" {
				status = "linked"
			}
			out = append(out, map[string]any{"kind": "highlight", "id": s.ID, "card_id": s.Anchor, "page": s.Page, "layer": s.Layer, "status": status})
		}
	}
	return out
}

func (s *Server) deskCanvasMap(d board.StudyDocument, g deskGrant, offset int, query string) map[string]any {
	v := visibleDesk(d)
	cards := []map[string]any{}
	page := map[string]bool{}
	n := 0
	attached := map[string]bool{}
	for _, stroke := range d.Strokes {
		if stroke.Anchor != "" && v.stroke(stroke) {
			attached[stroke.Anchor] = true
		}
	}
	for _, c := range d.Objects {
		if !v.layers[c.Layer] {
			continue
		}
		if query != "" && !strings.Contains(strings.ToLower(c.HeaderTitle+" "+c.Title+" "+c.Type), query) {
			continue
		}
		n++
		if n <= offset || len(cards) >= 80 {
			continue
		}
		title := c.HeaderTitle
		if title == "" {
			title = c.Title
		}
		summary := c.Text
		if c.Type == "widget" {
			summary = board.StudyText(c)
		}
		excerpt := []rune(strings.TrimSpace(summary))
		if len(excerpt) > 100 {
			excerpt = excerpt[:100]
		}
		page[c.ID] = true
		cards = append(cards, map[string]any{"id": c.ID, "type": c.Type, "layer": c.Layer, "title": title, "summary": string(excerpt), "x": c.X, "y": c.Y, "w": c.W, "h": c.H, "rotation": c.Rotation, "anchored_ink": attached[c.ID], "section": c.Section, "section_id": c.SectionID, "portal": c.Portal, "locked": c.PositionLocked, "page": c.Page, "page_count": c.PageCount})
		if c.TermScope != "" {
			cards[len(cards)-1]["term_scope"] = c.TermScope
			cards[len(cards)-1]["term_slug"] = c.TermSlug
		}
	}
	links := []board.AnchorLink{}
	for _, c := range d.Objects {
		if _, ok := v.cards[c.ID]; !ok {
			continue
		}
		for _, a := range c.Links() {
			if _, ok := v.cards[a.Target.Card]; (ok || a.Target.CanvasID != "") && a.Source.CanvasID == "" && (page[c.ID] || page[a.Target.Card]) && len(links) < 256 {
				// Discovery returns coordinates, not excerpts or evidence.
				a.Source.Quote, a.Target.Quote = "", ""
				links = append(links, a)
			}
		}
	}
	visibleInk := map[string]bool{}
	for _, stroke := range d.Strokes {
		if v.stroke(stroke) {
			visibleInk[stroke.ID] = true
		}
	}
	edges := []board.StudyConnection{}
	for _, edge := range d.Connections {
		_, fromVisible := v.cards[edge.From]
		_, toVisible := v.cards[edge.To]
		if (fromVisible || visibleInk[edge.From]) && (toVisible || visibleInk[edge.To]) && (page[edge.From] || page[edge.To] || visibleInk[edge.From] && visibleInk[edge.To]) {
			if edge.AnchorLink != nil {
				a := *edge.AnchorLink
				a.Source.Quote, a.Target.Quote = "", ""
				edge.AnchorLink = &a
				if len(links) < 256 {
					links = append(links, a)
				}
			}
			edges = append(edges, edge)
		}
	}
	return map[string]any{"canvas_id": s.canvasForDesk(g.Kind, g.ID), "ink_bounds": deskInkBounds(d), "base": d.BaseHash, "revision": d.Revision, "layers": slices.DeleteFunc(slices.Clone(d.Layers), func(l board.StudyLayer) bool { return !l.Visible }), "cards": cards, "connections": edges, "anchor_links": links, "total": n, "selection_image": g.Image != ""}
}
