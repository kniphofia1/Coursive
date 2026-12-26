package canvas

import (
	"bytes"
	"encoding/json"
	"os"
	"testing"
)

func TestAnchorRoundTrip(t *testing.T) {
	original := []byte(`{"version":9,"objects":[{"id":"q","anchor_links":[{"id":"e","source":{"kind":"text","card":"q","start":0,"end":2,"quote":"🌱","later":42},"target":{"kind":"card","card":"t"},"relation":"define","preview":"meaning","future":true}]}]}`)
	var d StudyDocument
	if e := json.Unmarshal(original, &d); e != nil {
		t.Fatal(e)
	}
	links := d.Objects[0].Links()
	if len(links) != 1 {
		t.Fatal(links)
	}
	l := links[0].Source
	moved, ok := l.Relocate("a🌱")
	if !ok || moved.Start != 1 || moved.End != 3 {
		t.Fatal(moved)
	}
	if _, ok = l.Relocate("x🌱🌱"); ok {
		t.Fatal("ambiguous")
	}
	l.End = 1
	l.Quote = ""
	if _, ok = l.Relocate("🌱"); ok {
		t.Fatal("split surrogate")
	}
	b, e := json.Marshal(d)
	if e != nil || !bytes.Contains(b, []byte(`"future":true`)) || !bytes.Contains(b, []byte(`"later":42`)) {
		t.Fatal(string(b), e)
	}
}

func TestStudyAnchorVersionFloor(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	for _, term := range []bool{true, false} {
		d := EmptyStudy()
		c := StudyObject{ID: "q", Type: "text", Layer: "main", W: 280, H: 180, Text: "source"}
		if term {
			c.TermScope, c.TermSlug = "course", "sample"
		} else {
			c.AnchorLinks = []json.RawMessage{json.RawMessage(`{"id":"link","future":true}`)}
		}
		d.Objects = []StudyObject{c}
		for v := 3; v < StudyAnchorFormat; v++ {
			d.Version = v
			if err := ValidateStudy(d, root, "fixture", true); err == nil {
				t.Fatalf("v%d accepted anchor data (term=%v)", v, term)
			}
		}
		d.Version = 9
		if err := ValidateStudy(d, root, "fixture", true); err != nil {
			t.Fatal(err)
		}
		next := d
		next.Objects = []StudyObject{c}
		next.Objects[0].AnchorLinks = nil
		next.Objects[0].TermScope, next.Objects[0].TermSlug = "", ""
		next.Objects[0].X = 91
		preserveOmittedAnchors(&next, d)
		if !next.Objects[0].hasAnchorData() || next.Objects[0].X != 91 {
			t.Fatal("legacy edit erased metadata or lost its placement")
		}
	}
}

func TestPaperReadingMarksAndInkSurviveTransfer(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	d := EmptyStudy()
	d.Version = StudyInkFormat
	orig := StudyObject{ID: "x", Type: "text", Format: "markdown", Text: "hello", PaperWidth: 760, W: 300, H: 240, Layer: "main",
		ReadingMarks: []json.RawMessage{json.RawMessage(`{"style":"blue","anchor":{"kind":"text","objectId":"x","canvasId":"a","quote":"hello","end":5},"future":true}`)}}
	target := orig
	target.ID = "y"
	remapReadingMarks(&target, "b")
	d.Objects = []StudyObject{orig, target}
	d.Strokes = []StudyStroke{{ID: "s", Layer: "main", Space: "md_doc_local", Anchor: "y", Width: 2, Tool: "pen", Points: [][3]float64{{10, 2000, .5}}}}
	if err := ValidateStudy(d, root, "fixture", true); err != nil {
		t.Fatal(err)
	}
	var raw struct {
		Anchor StudyAnchor
		Future bool
	}
	if json.Unmarshal(target.ReadingMarks[0], &raw) != nil || raw.Anchor.WorkspaceID != "b" || !raw.Future {
		t.Fatal("transfer lost reading metadata")
	}
	d.Version = 9
	if ValidateStudy(d, root, "fixture", true) == nil {
		t.Fatal("v9 accepted local ink")
	}
}

func TestSpatialInkAndRemoteLocatorGrants(t *testing.T) {
	d := EmptyStudy()
	d.Objects = []StudyObject{{ID: "card", Type: "text", Layer: "main", W: 300, H: 140}}
	d.Strokes = []StudyStroke{{ID: "s", Layer: "main", Width: 3, Tool: "pen", Points: [][3]float64{{1, 2, .8}}}}
	op := DeskOperation{ID: "link", Op: "link_anchor", Relation: "compare", Preview: "Compare", Source: &Locator{Kind: "ink", Card: "s", StrokeIDs: []string{"s"}}, Target: &Locator{Kind: "card", Card: "card"}}
	if err := planAnchor(&d, op, true); err != nil {
		t.Fatal(err)
	}
	if len(d.Connections) != 1 || len(d.Objects) != 1 || !undoAnchor(&d, op) || len(d.Connections) != 0 {
		t.Fatal("expected just one reversible spatial edge")
	}
	op.Source = op.Target
	op.Target = &Locator{CanvasID: "nb:remote", Card: "remote", Kind: "pdf", Page: 2, Region: []float64{.1, .1, .3, .3}}
	if err := planAnchor(&d, op, true); err != nil {
		t.Fatal(err)
	}
	if len(d.Objects[0].Links()) != 1 || !undoAnchor(&d, op) {
		t.Fatal("remote locator")
	}
	op.Source.CanvasID = "nb:foreign"
	if planAnchor(&d, op, true) == nil {
		t.Fatal("foreign mutation")
	}
}
