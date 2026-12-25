package library

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

func TestInkSummaryOnCommittedCardGesturesOnly(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	book, e := l.CreateNotebook(ctx, "paper", "")
	if e != nil {
		t.Fatal(e)
	}
	d, e := l.NotebookCanvas(ctx, book.ID, nil)
	if e != nil {
		t.Fatal(e)
	}
	d.Objects = []canvas.StudyObject{{ID: "notes", Type: "text", Layer: "main", W: 300, H: 200, Text: "private contents"}}
	var events [][]pluginfabric.InkSummary
	l.PublishInk = func(scope string, cards []pluginfabric.InkSummary) {
		if strings.Contains(scope, book.ID) {
			t.Error("raw workspace id")
		}
		events = append(events, cards)
	}
	for _, id := range []string{"chunk1", "chunk2"} {
		d.Strokes = append(d.Strokes, canvas.StudyStroke{ID: id, Gesture: "privategesture", Anchor: "notes", Tool: "pen", Width: 2, Layer: "main", Points: [][3]float64{{13, 16, 1}, {23, 26, 1}}})
	}
	saved, e := l.NotebookCanvas(ctx, book.ID, &d)
	if e != nil || len(events) != 1 || events[0][0].Added != 1 || events[0][0].LastActive <= 0 {
		t.Fatal(e, events)
	}
	if _, e = l.NotebookCanvas(ctx, book.ID, &d); e == nil || len(events) != 1 {
		t.Fatal("conflict emitted event")
	}
	saved.Strokes = nil
	if _, e = l.NotebookCanvas(ctx, book.ID, &saved); e != nil || len(events) != 2 || events[1][0].Erased != 1 {
		t.Fatal(e, events)
	}
	b, _ := json.Marshal(events)
	if strings.Contains(string(b), "private") || strings.Contains(string(b), "points") {
		t.Fatal("ink detail leaked")
	}
}

func TestInkOnPluginGeometryAndPartialErase(t *testing.T) {
	d := canvas.StudyDocument{PluginObjects: []pluginfabric.CanvasObject{{ID: "deck", Geometry: pluginfabric.CanvasGeometry{X: 10, Y: 10, W: 90, H: 50}}}}
	d.Strokes = []canvas.StudyStroke{{ID: "s", Points: [][3]float64{{11, 15, 1}, {16, 16, 1}}}}
	delta := canvas.InkChanges(canvas.StudyDocument{}, d)
	if len(delta) != 1 || delta[0].Card != "deck" || delta[0].Added != 1 {
		t.Fatal(delta)
	}
	next := d
	next.Strokes = []canvas.StudyStroke{{ID: "s", Points: d.Strokes[0].Points[:1]}}
	if delta = canvas.InkChanges(d, next); len(delta) != 1 || delta[0].Erased != 1 || delta[0].Added != 0 {
		t.Fatal(delta)
	}
	if len(canvas.InkChanges(next, next)) != 0 {
		t.Fatal("repeat save emitted")
	}
}
