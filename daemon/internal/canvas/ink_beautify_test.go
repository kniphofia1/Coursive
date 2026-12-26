package canvas

import (
	"encoding/json"
	"testing"
)

func TestInkPresentationOwnsExactlyOneSourceSet(t *testing.T) {
	d := EmptyStudy()
	d.Version = 10
	d.Strokes = []StudyStroke{{ID: "ink", Layer: "main", Tool: "pen", Width: 2, Points: [][3]float64{{0, 0, 1}}}}
	d.InkBeautify = []InkBeautifyGroup{{ID: "review", LayerID: "main", Space: "world", SourceStrokeIDs: []string{"ink"}, Mode: "handwriting_font", FontFamily: "lxgw", Blocks: []InkBeautifyItem{{Kind: "math", Bounds: []float64{-2, -2, 2, 2}, LineHeight: 4, Text: "-x_i^2", Uncertain: []string{"-", "_", "^"}}}}}
	raw, err := json.Marshal(d)
	if err != nil {
		t.Fatal(err)
	}
	var next StudyDocument
	if err = json.Unmarshal(raw, &next); err != nil || !validInkPresentation(next) || next.InkBeautify[0].Blocks[0].Text != "-x_i^2" {
		t.Fatal(err)
	}
	for _, change := range []func(*StudyDocument){
		func(x *StudyDocument) { x.Version = 9 }, func(x *StudyDocument) { x.Strokes = nil }, func(x *StudyDocument) { x.InkBeautify[0].SourceStrokeIDs = []string{"ink", "ink"} }, func(x *StudyDocument) { x.Strokes[0].Tool = "highlighter" }, func(x *StudyDocument) { x.InkBeautify[0].Space = "md_doc_local" }, func(x *StudyDocument) { x.InkBeautify[0].Blocks[0].Bounds = nil },
	} {
		var x StudyDocument
		if err := json.Unmarshal(raw, &x); err != nil {
			t.Fatal(err)
		}
		change(&x)
		if validInkPresentation(x) {
			t.Fatal("invalid binding accepted")
		}
	}
}
