package server

import (
	"errors"
	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
	"os"
	"path/filepath"
	"testing"
)

func TestMoveGraphAndSplitUndo(t *testing.T) {
	f := newAppFixture(t)
	ctx := t.Context()
	l := f.server.Lib.Boards
	src, e := l.CreateCanvas(ctx, "Source", nil)
	if e != nil {
		t.Fatal(e)
	}
	dst, e := l.CreateCanvas(ctx, "Target", nil)
	if e != nil {
		t.Fatal(e)
	}
	load := func(id string) board.StudyDocument {
		d, e := l.NotebookCanvas(ctx, id, nil)
		if e != nil {
			t.Fatal(e)
		}
		return d
	}
	save := func(id string, d board.StudyDocument) board.StudyDocument {
		d, e := l.NotebookCanvas(ctx, id, &d)
		if e != nil {
			t.Fatal(e)
		}
		return d
	}
	d := load(src.ID)
	d.Version = 9
	for i, id := range []string{"group", "a", "b"} {
		c := board.StudyObject{ID: id, Type: "text", Layer: "main", Title: id, X: float64(i) * 300, Y: 100, W: 220, H: 160}
		if i == 0 {
			c.Section = &board.StudySection{Color: 0xff00ff}
		} else {
			c.SectionID = "group"
		}
		d.Objects = append(d.Objects, c)
	}
	d.Connections = []board.StudyConnection{{ID: "edge", From: "a", To: "b"}}
	d.Strokes = []board.StudyStroke{{ID: "ink", Anchor: "a", Layer: "main", Width: 2, Tool: "pen", Color: 0xff001122, Points: [][3]float64{{320, 120, 1}}}}
	d = save(src.ID, d)
	q := board.TransferRequest{Source: src.ID, SourceBase: d.BaseHash, Target: dst.ID, Cards: []string{"group"}}
	path := "/api/canvases/" + src.ID + "/transfer"
	send := func(q board.TransferRequest) map[string]any {
		return f.call("POST", path, f.server.Token, q, 200).(map[string]any)
	}
	undo := func(result map[string]any) { send(board.TransferRequest{Undo: result["receipt"].(string)}) }
	for _, move := range []bool{false, true} {
		q.Move = move
		q.SourceBase = load(src.ID).BaseHash
		receipt := send(q)
		from, to := load(src.ID), load(dst.ID)
		if (len(from.Objects) == 0) != move || len(to.Objects) != 3 || len(to.Strokes) != 1 || len(to.Connections) != 1 {
			t.Fatal(from, to)
		}
		a, b := to.Objects[1], to.Objects[2]
		if a.ID == "a" || a.SectionID != to.Objects[0].ID || b.SectionID != a.SectionID || b.X-a.X != 300 || to.Connections[0].From != a.ID || to.Connections[0].To != b.ID || to.Strokes[0].Anchor != a.ID || to.Strokes[0].Points[0][0] != a.X+20 {
			t.Fatal(to)
		}
		undo(receipt)
		if len(load(dst.ID).Objects) != 0 || len(load(src.ID).Objects) != 3 {
			t.Fatal("undo")
		}
	}
	q.Target, q.Child, q.SourceBase = "", "Child", load(src.ID).BaseHash
	result := send(q)
	child := result["target"].(string)
	if d := load(src.ID); len(d.Objects) != 1 || d.Objects[0].Portal == "" || len(load(child).Objects) != 3 {
		t.Fatal(d)
	}
	undo(result)
	if len(load(src.ID).Objects) != 3 {
		t.Fatal("split undo")
	}
	if _, e = l.CanvasSummaryOf(ctx, child); e == nil {
		t.Fatal("child still published")
	}
	q.Target, q.Child = dst.ID, ""
	q.SourceBase = load(src.ID).BaseHash
	q.TargetBase = "changed"
	if _, err := l.Transfer(ctx, src.ID, q); !errors.Is(err, board.ErrStudyConflict) || len(load(src.ID).Objects) != 3 {
		t.Fatal("lost source on conflict", err)
	}
	q.TargetBase = ""
	// Simulate loss of access to the source precisely after the destination
	// publishes its ink, before the removal starts.
	g := l.Native.Snapshot()
	b := g.Canvases[src.ID]
	original := filepath.Join(l.Root, b.Dir(g.Spaces[b.SpaceID]))
	publish := l.PublishInk
	l.PublishInk = func(_ string, _ []pluginfabric.InkSummary) {
		if e := os.Rename(original, original+".offline"); e != nil {
			t.Error(e)
		}
	}
	interrupted, err := l.Transfer(ctx, src.ID, q)
	l.PublishInk = publish
	if err != nil || !interrupted.Retained {
		t.Fatal(interrupted, err)
	}
	if e := os.Rename(original+".offline", original); e != nil {
		t.Fatal(e)
	}
	if len(load(src.ID).Objects) != 3 || len(load(dst.ID).Objects) != 3 {
		t.Fatal("interruption lost data")
	}
	send(board.TransferRequest{Undo: interrupted.Receipt})
	result = send(q)
	next := load(dst.ID)
	next.Objects[1].Title = "Edited elsewhere"
	save(dst.ID, next)
	if _, e = l.Transfer(ctx, dst.ID, board.TransferRequest{Undo: result["receipt"].(string)}); !errors.Is(e, board.ErrStudyConflict) || load(dst.ID).Objects[1].Title != "Edited elsewhere" {
		t.Fatal("undo overwrote another edit", e)
	}
}

func TestPortalLivePreviewAndCycle(t *testing.T) {
	f := newAppFixture(t)
	l := f.server.Lib.Boards
	ctx := t.Context()
	src, e := l.CreateCanvas(ctx, "Notes", nil)
	if e != nil {
		t.Fatal(e)
	}
	d, e := l.NotebookCanvas(ctx, src.ID, nil)
	if e != nil {
		t.Fatal(e)
	}
	link := "coursive://canvas/" + src.ID + "/"
	d.Objects = []board.StudyObject{
		{ID: "a", Type: "text", Layer: "main", W: 240, H: 160, Portal: link + "b"},
		{ID: "b", Type: "text", Layer: "main", W: 240, H: 160, Title: "Second", Text: "initial value"},
	}
	save := func() {
		d, e = l.NotebookCanvas(ctx, src.ID, &d)
		if e != nil {
			t.Fatal(e)
		}
	}
	save()
	preview := func() board.PortalPreview {
		v, e := l.PreviewPortal(ctx, "coursive-app://canvas/"+src.ID+"/a")
		if e != nil {
			t.Fatal(e)
		}
		return v
	}
	if v := preview(); v.Title != "Second" || v.Summary != "initial value" || v.Canvas != "Notes" {
		t.Fatal(v)
	}
	d.Objects[1].HeaderTitle = "Updated"
	save()
	if v := preview(); v.Title != "Updated" {
		t.Fatal(v)
	}
	d.Objects[1].Portal = link + "a"
	save()
	if v := preview(); !v.Cycle {
		t.Fatal(v)
	}
	d.Objects = d.Objects[:1]
	save()
	if _, err := l.PreviewPortal(ctx, link+"a"); err == nil {
		t.Fatal("removed source still resolves")
	}
}
