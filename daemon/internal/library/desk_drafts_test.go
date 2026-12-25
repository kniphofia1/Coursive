package library

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestDeskDraft20CardsSurvivesEditsAndRepeatedActions(t *testing.T) {
	l, _ := newTestLibrary(t)
	n, e := l.CreateNotebook(t.Context(), "草稿验收", "")
	if e != nil {
		t.Fatal(e)
	}
	ctx := canvas.StandaloneContext(t.Context(), n.ID)
	d, e := l.StudyCanvas(ctx, n.ID)
	if e != nil {
		t.Fatal(e)
	}
	for i := 0; i < 20; i++ {
		d.Objects = append(d.Objects, canvas.StudyObject{ID: fmt.Sprintf("card-%d", i), Type: "text", Layer: "main", W: 320, H: 160, X: float64(i) * 100, Y: 300, Text: "学生原文"})
	}
	d, e = l.NotebookCanvas(ctx, n.ID, &d)
	if e != nil {
		t.Fatal(e)
	}
	proposal := canvas.DeskDraft{Base: d.BaseHash, Title: "整理二十张卡"}
	for _, c := range d.Objects {
		x, y := c.X+20, c.Y+500
		proposal.Operations = append(proposal.Operations, canvas.DeskOperation{Op: "move", ID: c.ID, X: &x, Y: &y})
	}
	x, y := 14., 54.
	proposal.Operations = append(proposal.Operations, canvas.DeskOperation{Op: "add", ID: "outline", X: &x, Y: &y, Layer: "main", Title: "复习提纲"}, canvas.DeskOperation{Op: "connect", ID: "edge", From: "outline", To: "card-6"})
	task := "10000000000000000000000000000001"
	discard := "10000000000000000000000000000002"
	for _, target := range []string{discard, task, task} {
		if _, e = l.StageDeskDraft(ctx, n.ID, target, proposal); e != nil {
			t.Fatal(e)
		}
	}
	if _, e = l.DecideDeskDraft(ctx, n.ID, discard, "discarded"); e != nil {
		t.Fatal(e)
	}
	d, e = l.StudyCanvas(ctx, n.ID)
	if e != nil || len(d.Objects) != 20 || d.Objects[0].Y != 300 {
		t.Fatalf("pending stage changed document %v", e)
	}
	for range 2 {
		if _, e = l.DecideDeskDraft(ctx, n.ID, task, "accepted"); e != nil {
			t.Fatal(e)
		}
	}
	d, e = l.StudyCanvas(ctx, n.ID)
	if e != nil || len(d.Objects) != 21 || len(d.Connections) != 1 {
		t.Fatalf("duplicate or missing batch %v", e)
	}
	d.Objects[0].Y = 1000
	d.Objects[1].Text = "学生刚写的批注"
	d.Strokes = append(d.Strokes, canvas.StudyStroke{ID: "hand", Layer: "main", Anchor: "outline", Tool: "pen", Width: 2, Points: [][3]float64{{1, 3, .55}, {2, 8, .75}}})
	ink, _ := json.Marshal(d.Strokes)
	d, e = l.NotebookCanvas(ctx, n.ID, &d)
	if e != nil {
		t.Fatal(e)
	}
	state, e := l.DecideDeskDraft(ctx, n.ID, task, "undone")
	if e != nil || len(state.Retained) != 2 {
		t.Fatalf("undo %+v %v", state, e)
	}
	d, e = l.StudyCanvas(ctx, n.ID)
	if e != nil {
		t.Fatal(e)
	}
	if d.Objects[0].Y != 1000 || d.Objects[1].Y != 300 || d.Objects[1].Text != "学生刚写的批注" || len(d.Objects) != 21 || len(d.Connections) != 0 {
		t.Fatal("undo altered later editing")
	}
	after, _ := json.Marshal(d.Strokes)
	if !reflect.DeepEqual(ink, after) {
		t.Fatal("ink changed")
	}
	if _, e = l.DecideDeskDraft(ctx, n.ID, task, "accepted"); !errors.Is(e, canvas.ErrStudyConflict) {
		t.Fatal("accepted an undone task", e)
	}
}

func TestUndoAddedNoteAfterReaderRoundTrip(t *testing.T) {
	x, y := 100.0, 200.0
	op := canvas.DeskOperation{Op: "add", ID: "demo-note", Layer: "main", X: &x, Y: &y, Title: "随堂题", Text: "单核能否并发？"}
	for _, edited := range []bool{false, true} {
		card := canvas.DeskNote(op)
		card.PageAspect = .75
		if edited {
			card.Text += "我的回答"
		}
		doc := canvas.StudyDocument{Objects: []canvas.StudyObject{card}, Layers: []canvas.StudyLayer{{ID: "main", Visible: true}}}
		kept, err := canvas.UndoDeskChanges(&doc, canvas.DeskDraft{Operations: []canvas.DeskOperation{op}})
		if err != nil || (len(kept) != 0) != edited || (len(doc.Objects) != 0) != edited {
			t.Fatalf("edited=%t remaining=%d retained=%v err=%v", edited, len(doc.Objects), kept, err)
		}
	}
}

func TestDeskHistoryListsDecisionsFromTheLatest(t *testing.T) {
	l, _ := newTestLibrary(t)
	n, e := l.CreateNotebook(t.Context(), "整理记录", "")
	if e != nil {
		t.Fatal(e)
	}
	ctx := canvas.StandaloneContext(t.Context(), n.ID)
	d, e := l.StudyCanvas(ctx, n.ID)
	if e != nil {
		t.Fatal(e)
	}
	d.Objects = append(d.Objects, canvas.StudyObject{ID: "card", Type: "text", Layer: "main", W: 320, H: 160, Text: "原文"})
	if d, e = l.NotebookCanvas(ctx, n.ID, &d); e != nil {
		t.Fatal(e)
	}
	stage := func(task string, x float64) {
		y := 0.
		if _, e := l.StageDeskDraft(ctx, n.ID, task, canvas.DeskDraft{Base: d.BaseHash, Title: task[:2], Operations: []canvas.DeskOperation{{Op: "move", ID: "card", X: &x, Y: &y}}}); e != nil {
			t.Fatal(e)
		}
	}
	first, second, dropped, pending := "a0000000000000000000000000000000", "b0000000000000000000000000000000", "c0000000000000000000000000000000", "d0000000000000000000000000000000"
	stage(first, 10)
	if _, e = l.DecideDeskDraft(ctx, n.ID, first, "accepted"); e != nil {
		t.Fatal(e)
	}
	if _, e = l.DecideDeskDraft(ctx, n.ID, first, "undone"); e != nil {
		t.Fatal(e)
	}
	if d, e = l.StudyCanvas(ctx, n.ID); e != nil {
		t.Fatal(e)
	}
	stage(second, 20)
	stage(dropped, 30)
	if _, e = l.DecideDeskDraft(ctx, n.ID, dropped, "discarded"); e != nil {
		t.Fatal(e)
	}
	if _, e = l.DecideDeskDraft(ctx, n.ID, second, "accepted"); e != nil {
		t.Fatal(e)
	}
	if d, e = l.StudyCanvas(ctx, n.ID); e != nil {
		t.Fatal(e)
	}
	stage(pending, 40)
	list, e := l.DeskDrafts(ctx, n.ID)
	if e != nil {
		t.Fatal(e)
	}
	var got []string
	for _, draft := range list {
		got = append(got, draft.Decision.State)
		if draft.Decision.State != "pending" && draft.Decision.At == 0 {
			t.Fatal("decision without time", draft.Decision)
		}
	}
	// Decisions made within the same second fall back to ID order.
	if fmt.Sprint(got) != "[pending accepted undone]" && fmt.Sprint(got) != "[pending undone accepted]" {
		t.Fatal(got)
	}
	if list[0].ID != pending {
		t.Fatal(list[0].ID)
	}
}

func TestVersionedDeskNotesRestartAndReaderFixture(t *testing.T) {
	l, _ := newTestLibrary(t)
	n, e := l.CreateNotebook(t.Context(), "Markdown receipt", "")
	if e != nil {
		t.Fatal(e)
	}
	ctx := canvas.StandaloneContext(t.Context(), n.ID)
	d, e := l.StudyCanvas(ctx, n.ID)
	if e != nil {
		t.Fatal(e)
	}
	x, y := 80., 80.
	plainX := 840.
	lesson := "# Unit one\n\n**Important**\n\n> Measured evidence\n\n## Review\n\n" + strings.Repeat("A paragraph for reading.\n\n", 28) + "End of the handout."
	op := canvas.DeskOperation{Op: "add", ID: "handout", Layer: "main", X: &x, Y: &y, Title: "Handout", Text: lesson}
	plain := canvas.DeskOperation{Op: "add", ID: "plain", Layer: "main", X: &plainX, Y: &y, Title: "Plain", Text: "**literal**", Format: "text"}
	p := canvas.DeskDraft{Title: "Review", Base: d.BaseHash, Operations: []canvas.DeskOperation{op, plain}}
	task := "0123456789abcdef0123456789abcdef"
	saved, e := l.StageDeskDraft(ctx, n.ID, task, p)
	if e != nil || saved.Operations[0].Format != "markdown" {
		t.Fatal(saved, e)
	}
	restart := reopenNative(t, l)
	if _, e = restart.StageDeskDraft(ctx, n.ID, task, p); e != nil {
		t.Fatal("retry", e)
	}
	if _, e = restart.DecideDeskDraft(ctx, n.ID, task, "accepted"); e != nil {
		t.Fatal(e)
	}
	d, e = restart.StudyCanvas(ctx, n.ID)
	if e != nil || len(d.Objects) != 2 || d.Objects[0].W != 600 || d.Objects[0].H != 850 || d.Objects[1].Format != "text" {
		t.Fatal(d.Objects, e)
	}
	fixturePath := "../../../docs/specs/fixtures/desk-markdown-accepted.json"
	// Normalize the revision-dependent digest and decision time in this cross-language fixture.
	fixture := d
	fixture.BaseHash = ""
	fixture.DeskDecisions = slices.Clone(d.DeskDecisions)
	fixture.DeskDecisions[0].At = 0
	data, e := json.MarshalIndent(fixture, "", "  ")
	if e != nil {
		t.Fatal(e)
	}
	data = append(data, '\n')
	if target := os.Getenv("COURSIVE_CAPTURE_DESK_FIXTURE"); target != "" {
		if e = os.WriteFile(target, data, 0600); e != nil {
			t.Fatal(e)
		}
	} else {
		got, e := os.ReadFile(fixturePath)
		if e != nil || !bytes.Equal(got, data) {
			t.Fatalf("accepted fixture drift: %v", e)
		}
	}
	d.Objects[0].PageAspect = .75
	d.Objects[1].Text = "learner"
	if _, e = restart.NotebookCanvas(ctx, n.ID, &d); e != nil {
		t.Fatal(e)
	}
	undo, e := restart.DecideDeskDraft(ctx, n.ID, task, "undone")
	if e != nil || !slices.Equal(undo.Retained, []string{"plain"}) {
		t.Fatal(undo, e)
	}
	for _, test := range []struct {
		body string
		w    float64
	}{{"## Short", 480}, {strings.Repeat("😀", 800), 480}, {strings.Repeat("😀", 801), 560}, {"# First\n## Second", 560}, {"```\n# fake\n## headings\n```", 480}} {
		sample := canvas.DeskDraft{Operations: []canvas.DeskOperation{{Op: "add", Text: test.body}}}
		if e := canvas.NormalizeDeskOperations(&sample, 1); e != nil || sample.Operations[0].Width != test.w {
			t.Fatal(test.w, e)
		}
	}
}

func TestLegacyDeskNotePendingAndAcceptedRemainUndoable(t *testing.T) {
	for _, edited := range []string{"", "ink", "text"} {
		t.Run("legacy-"+edited, func(t *testing.T) {
			l, _ := newTestLibrary(t)
			n, e := l.CreateNotebook(t.Context(), "Historical", "")
			if e != nil {
				t.Fatal(e)
			}
			ctx := canvas.StandaloneContext(t.Context(), n.ID)
			d, e := l.StudyCanvas(ctx, n.ID)
			if e != nil {
				t.Fatal(e)
			}
			x, y := 0., 0.
			task := "00112233445566778899aabbccddeeff"
			legacy := canvas.DeskDraft{ID: task, Title: "Old", Base: d.BaseHash, Operations: []canvas.DeskOperation{{Op: "add", ID: "old", Title: "Old", Layer: "main", Text: "# literal", X: &x, Y: &y}}}
			root, dir, e := l.StudyRoot(ctx, n.ID)
			if e != nil {
				t.Fatal(e)
			}
			if e = canvas.CheckedStudyDir(root, dir+"/study-drafts", true); e != nil {
				t.Fatal(e)
			}
			raw, _ := json.Marshal(legacy)
			if e = root.WriteFile(dir+"/study-drafts/"+task+".json", raw, 0600); e != nil {
				t.Fatal(e)
			}
			root.Close()
			if _, e = l.StageDeskDraft(ctx, n.ID, task, legacy); e != nil {
				t.Fatal(e)
			}
			if _, e = l.DecideDeskDraft(ctx, n.ID, task, "accepted"); e != nil {
				t.Fatal(e)
			}
			l = reopenNative(t, l)
			d, e = l.StudyCanvas(ctx, n.ID)
			if e != nil || d.Objects[0].Format != "" || d.Objects[0].W != 360 || d.Objects[0].H != 180 {
				t.Fatal(d.Objects, e)
			}
			if edited == "text" {
				d.Objects[0].Text += " learner"
			} else if edited == "ink" {
				d.Strokes = []canvas.StudyStroke{{ID: "s", Layer: "main", Anchor: "old", Tool: "pen", Width: 1, Points: [][3]float64{{0, 0, .5}}}}
			}
			if _, e = l.NotebookCanvas(ctx, n.ID, &d); e != nil {
				t.Fatal(e)
			}
			res, e := l.DecideDeskDraft(ctx, n.ID, task, "undone")
			if e != nil || slices.Contains(res.Retained, "old") != (edited != "") {
				t.Fatal(res, e)
			}
		})
	}
}

func TestRequestedDeskCardSize(t *testing.T) {
	width, height := 940.5, 700.
	below, above := 239., 1801.
	for _, tt := range []struct {
		name         string
		op           canvas.DeskOperation
		wantW, wantH float64
		invalid      bool
	}{
		{"short", canvas.DeskOperation{Op: "add", Text: strings.Repeat("字", 300)}, 380, 260, false},
		{"long", canvas.DeskOperation{Op: "add", Text: strings.Repeat("字", 301)}, 600, 850, false},
		{"six lines", canvas.DeskOperation{Op: "add", Text: strings.Repeat("a\n", 5) + "b"}, 600, 850, false},
		{"plain", canvas.DeskOperation{Op: "add", Format: "text", Text: strings.Repeat("字", 301)}, 380, 260, false},
		{"partial", canvas.DeskOperation{Op: "add", RequestedWidth: &width}, width, 260, false},
		{"explicit", canvas.DeskOperation{Op: "add", RequestedWidth: &width, RequestedHeight: &height}, width, height, false},
		{"too narrow", canvas.DeskOperation{Op: "add", RequestedWidth: &below}, 0, 0, true},
		{"too tall", canvas.DeskOperation{Op: "add", RequestedHeight: &above}, 0, 0, true},
		{"other operation", canvas.DeskOperation{Op: "move", RequestedWidth: &width}, 0, 0, true},
	} {
		t.Run(tt.name, func(t *testing.T) {
			d := canvas.DeskDraft{Operations: []canvas.DeskOperation{tt.op}}
			err := canvas.NormalizeDeskOperations(&d, 2)
			if tt.invalid {
				if !errors.Is(err, canvas.ErrStudyInvalid) {
					t.Fatal(err)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			zero := 0.
			d.Operations[0].X, d.Operations[0].Y = &zero, &zero
			card := canvas.DeskNote(d.Operations[0])
			if card.W != tt.wantW || card.H != tt.wantH {
				t.Fatalf("size %v × %v", card.W, card.H)
			}
		})
	}
}
