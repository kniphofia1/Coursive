package canvas

import (
	"math"
	"strings"
	"testing"
)

func TestFormationClearance(t *testing.T) {
	cards := []LayoutBox{{ID: "a", W: 720, H: 140}, {ID: "b", W: 380, H: 850}, {ID: "c", W: 600, H: 420}, {ID: "d", W: 450, H: 320}}
	wall := visualBox(StudyObject{ID: "locked", X: -60, Y: -40, W: 72, H: 240, Rotation: math.Pi / 4})
	for _, mode := range []string{"grid", "flow", "vertical", "compare", "workbench"} {
		r, err := SolveLayout(LayoutRequest{LayoutHint: LayoutHint{Mode: mode}, Items: cards, Obstacles: []LayoutBox{wall}})
		if err != nil {
			t.Fatal(err)
		}
		prior := []LayoutBox{wall}
		for _, c := range cards {
			c.X, c.Y = r[c.ID].X, r[c.ID].Y
			for _, b := range prior {
				if min(c.X+c.W, b.X+b.W) > max(c.X, b.X) && min(c.Y+c.H, b.Y+b.H) > max(c.Y, b.Y) {
					t.Fatal(mode, c, b)
				}
			}
			prior = append(prior, c)
		}
		a, b, c, d := r["a"], r["b"], r["c"], r["d"]
		if mode == "workbench" && (a.Y >= b.Y || b.X >= c.X || b.Y != c.Y || d.Y <= b.Y+850) || mode == "compare" && (a.X != c.X || b.X != d.X) || mode == "flow" && a.Y != d.Y || mode == "vertical" && a.X != d.X {
			t.Fatal(mode, r)
		}
	}
}

func TestLayoutDraftUsesMaterializedSize(t *testing.T) {
	d := StudyDocument{Layers: []StudyLayer{{ID: "l", Visible: true}}, Objects: []StudyObject{{ID: "a", Layer: "l", W: 240, H: 360, PositionLocked: true}}}
	hint := &LayoutHint{Anchor: "a", Mode: "flow"}
	draft := DeskDraft{Operations: []DeskOperation{{Op: "add", ID: "1", Text: strings.Repeat("a", 450), Layout: hint}, {Op: "add", ID: "2", Layout: hint}}}
	if err := NormalizeDeskOperations(&draft, 2); err != nil {
		t.Fatal(err)
	}
	if err := layoutDraft(d, draft.Operations); err != nil {
		t.Fatal(err)
	}
	a, b := DeskNote(draft.Operations[0]), DeskNote(draft.Operations[1])
	if a.X != 240+gutter || b.X != a.X+a.W+gutter || a.W != 600 {
		t.Fatal(a, b)
	}
	hint.Anchor = "absent"
	draft.Operations[0].X, draft.Operations[0].Y = nil, nil
	if err := layoutDraft(d, draft.Operations[:1]); err == nil {
		t.Fatal("unknown anchor accepted")
	}
}
