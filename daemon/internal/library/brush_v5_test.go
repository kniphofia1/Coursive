package library

import (
	"encoding/json"
	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"os"
	"testing"
)

func TestPortableLibraryBrushWire(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	d, err := l.StudyCanvas(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	fixture, err := os.ReadFile("testdata/brush-v5.json")
	if err != nil {
		t.Fatal(err)
	}
	var stroke canvas.StudyStroke
	if err = json.Unmarshal(fixture, &stroke); err != nil {
		t.Fatal(err)
	}
	d.Strokes = []canvas.StudyStroke{stroke}
	d.Version = 2
	if _, err = l.SaveStudyCanvas(ctx, "one", d); err != nil {
		t.Fatal(err)
	}
	d, err = l.StudyCanvas(ctx, "one")
	if err != nil || len(d.Strokes) != 1 {
		t.Fatal(err)
	}
	b := d.Strokes[0].Brush
	if *b.TaperStart != .55 || *b.TaperEnd != .95 || *b.VelocityPressure != .72 || d.Strokes[0].Points[0][2] != .37 {
		t.Fatal(b)
	}
	*b.TaperEnd = 1.8
	*b.VelocityPressure = -1
	if _, err = l.SaveStudyCanvas(ctx, "one", d); err != nil {
		t.Fatal(err)
	}
	d, err = l.StudyCanvas(ctx, "one")
	if err != nil || *d.Strokes[0].Brush.TaperEnd != 1 || *d.Strokes[0].Brush.VelocityPressure != 0 {
		t.Fatal(err, d.Strokes)
	}
}
