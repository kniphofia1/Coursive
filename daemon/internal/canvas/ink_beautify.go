package canvas

import (
	"slices"
	"strings"
)

// Each independently selectable block has a single source set. Never store
// replacement samples or model-provided page coordinates.
type InkBeautifyGroup struct {
	ID              string            `json:"id"`
	LayerID         string            `json:"layerId"`
	Space           string            `json:"space"`
	SourceStrokeIDs []string          `json:"sourceStrokeIds"`
	Mode            string            `json:"mode"`
	FontFamily      string            `json:"fontFamily"`
	Original        bool              `json:"original,omitempty"`
	Blocks          []InkBeautifyItem `json:"blocks"`
}
type InkBeautifyItem struct {
	Kind       string    `json:"kind"`
	Bounds     []float64 `json:"bounds"`
	Color      uint32    `json:"color"`
	LineHeight float64   `json:"lineHeight"`
	Text       string    `json:"text,omitempty"`
	Uncertain  []string  `json:"uncertainSpans,omitempty"`
	Shape      string    `json:"shape,omitempty"`
	Sketch     bool      `json:"sketch,omitempty"`
}

func validInkPresentation(d StudyDocument) bool {
	if len(d.InkBeautify) == 0 {
		return true
	}
	if d.Version != StudyInkFormat || len(d.InkBeautify) > len(d.Strokes) {
		return false
	}
	strokes := map[string]StudyStroke{}
	for _, s := range d.Strokes {
		strokes[s.ID] = s
	}
	groups := map[string]bool{}
	for _, g := range d.InkBeautify {
		if !ValidStudyID(g.ID) || groups[g.ID] || len(g.SourceStrokeIDs) == 0 || len(g.SourceStrokeIDs) > 1500 || len(g.Blocks) != 1 ||
			!slices.Contains([]string{"aligned_ink", "handwriting_font", "clean_print"}, g.Mode) ||
			!slices.Contains([]string{"lxgw", "caveat", "excalifont"}, g.FontFamily) {
			return false
		}
		groups[g.ID] = true
		first := strokes[g.SourceStrokeIDs[0]]
		b := g.Blocks[0]
		if len(b.Bounds) != 4 || b.Bounds[0] >= b.Bounds[2] || b.Bounds[1] >= b.Bounds[3] || b.Color != first.Color || !finite(b.LineHeight) || b.LineHeight <= 0 || b.LineHeight > 1e7 {
			return false
		}
		for _, v := range b.Bounds {
			if !finite(v) || v < -1e7 || v > 1e7 {
				return false
			}
		}
		switch b.Kind {
		case "math", "text":
			if strings.TrimSpace(b.Text) == "" && g.Mode != "aligned_ink" || len(b.Text) > 8192 || b.Shape != "" {
				return false
			}
		case "shape":
			if !slices.Contains([]string{"line", "arrow", "rectangle", "ellipse", "circle"}, b.Shape) || b.Text != "" {
				return false
			}
		case "keep_raw":
			if b.Shape != "" || b.Text != "" {
				return false
			}
		default:
			return false
		}
		if len(b.Uncertain) > 64 {
			return false
		}
		for _, v := range b.Uncertain {
			if v == "" || len(v) > 256 || !strings.Contains(b.Text, v) {
				return false
			}
		}
		for _, id := range g.SourceStrokeIDs {
			s, ok := strokes[id]
			space := s.Space
			if space == "" {
				space = "world"
			}
			if !ok || s.Layer != g.LayerID || space != g.Space || s.Page != first.Page || s.Anchor != first.Anchor || s.Color != b.Color || s.Tool != "pen" {
				return false
			}
			delete(strokes, id)
		}
	}
	return true
}

func transferPresentation(src StudyDocument, dst *StudyDocument, ink map[string]string, layer string, dx, dy float64) {
	for _, g := range src.InkBeautify {
		ids := make([]string, 0, len(g.SourceStrokeIDs))
		for _, id := range g.SourceStrokeIDs {
			if ink[id] != "" {
				ids = append(ids, ink[id])
			}
		}
		if len(ids) != len(g.SourceStrokeIDs) {
			continue
		}
		g.ID, g.LayerID, g.SourceStrokeIDs = StudyID(), layer, ids
		if g.Space == "world" {
			g.Blocks = slices.Clone(g.Blocks)
			b := slices.Clone(g.Blocks[0].Bounds)
			b[0] += dx
			b[1] += dy
			b[2] += dx
			b[3] += dy
			g.Blocks[0].Bounds = b
		}
		dst.Version = StudyInkFormat
		dst.InkBeautify = append(dst.InkBeautify, g)
	}
}
