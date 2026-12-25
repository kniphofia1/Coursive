package library

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestStudyContextSelectionTimesAndVisibility(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	imported, e := l.ImportStudyAsset(ctx, "one", "selection.md", strings.NewReader("前😀后选中内容\n不要把未选段送给模型"))
	if e != nil {
		t.Fatal(e)
	}
	d, _ := l.StudyCanvas(ctx, "one")
	d.Version = 2
	source := imported.Objects[0]
	source.ID = "selection"
	source.Title = "实验要求"
	d.Objects = append(d.Objects, source)
	hidden := source
	hidden.ID = "hidden"
	hidden.Layer = "hidden"
	hidden.Text = "不应读取的秘密课程内容"
	d.Objects = append(d.Objects, hidden)
	d.Layers = append(d.Layers, canvas.StudyLayer{ID: "hidden", Name: "隐藏"})
	d, e = l.SaveStudyCanvas(ctx, "one", d)
	if e != nil {
		t.Fatal(e)
	}
	e = l.Store.ReplaceSegments(ctx, "one", []store.Segment{{Idx: 0, StartMs: 0, EndMs: 5000, Text: "很久以前的讲解"}, {Idx: 1, StartMs: 512000, EndMs: 550000, Text: "缓存失效需读取主存"}})
	if e != nil {
		t.Fatal(e)
	}
	q := canvas.StudyContextRequest{Revision: d.Revision, Objects: []string{"selection"}, Selection: canvas.StudySelection{ObjectID: "selection", Start: 3, End: 6}, IncludeVideo: true, VideoMs: 530000}
	c, e := l.StudyContext(ctx, "one", q)
	if e != nil {
		t.Fatal(e)
	}
	if len(c.Sources) != 2 || c.Sources[0].Text != "后选中" || !strings.Contains(c.Sources[1].Text, "缓存失效") || strings.Contains(c.Sources[1].Text, "以前") {
		t.Fatalf("context: %+v", c)
	}
	a := c.Sources[0].Anchor
	if a.WorkspaceID != lectureBoard(t, l, "one") || a.SpaceID == "" || a.ObjectID != "selection" || a.Start != 3 || a.End != 6 || a.Fingerprint == "" {
		t.Fatal(a)
	}
	d.Camera.X += 900
	d.Camera.Z = 2
	d, e = l.SaveStudyCanvas(ctx, "one", d)
	if e != nil {
		t.Fatal(e)
	}
	q.Revision = d.Revision
	c2, e := l.StudyContext(ctx, "one", q)
	if e != nil || c2.Sources[0].Anchor.Fingerprint != a.Fingerprint {
		t.Fatal(e, c2)
	}
	q.Objects = []string{"hidden"}
	q.Selection = canvas.StudySelection{}
	if _, e = l.StudyContext(ctx, "one", q); !errors.Is(e, canvas.ErrStudyInvalid) {
		t.Fatal("hidden material exposed", e)
	}
	q.Objects = []string{"selection"}
	q.Selection = canvas.StudySelection{ObjectID: "selection", Start: 2, End: 3}
	if _, e = l.StudyContext(ctx, "one", q); !errors.Is(e, canvas.ErrStudyInvalid) {
		t.Fatal("split surrogate accepted", e)
	}
	q.Selection = canvas.StudySelection{ObjectID: "selection", Region: []float64{.1, .1, .3, .3}}
	c, e = l.StudyContext(ctx, "one", q)
	if e != nil || c.Sources[0].Text != "" || c.Sources[0].Availability != "vision_required" {
		t.Fatal("region leaked entire text", e, c)
	}
	q.Revision--
	if _, e = l.StudyContext(ctx, "one", q); !errors.Is(e, canvas.ErrStudyConflict) {
		t.Fatal("stale context accepted", e)
	}
}

func TestStudyKnowledgeAndBrushPersistence(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	d, _ := l.StudyCanvas(ctx, "one")
	d.Version = 2
	d.Objects = append(d.Objects, canvas.StudyObject{ID: "generated", Type: "practice", Layer: "main", X: 900, W: 520, H: 440, Title: "练习", Generation: "run-id", Blocks: []canvas.StudyBlock{{Type: "exercise", Text: "缓存命中和失效的路径有何不同？", Hint: "访问层级", Answer: "失效需访问下一层。"}}, Sources: []canvas.StudyAnchor{{ID: "video", WorkspaceID: "one", ObjectID: "lecture", Kind: "video", TimeStartMs: 512000, TimeEndMs: 550000}}})
	d.Connections = []canvas.StudyConnection{{ID: "link", From: "lecture", To: "generated", Label: "讲解依据"}}
	d.Strokes = []canvas.StudyStroke{{ID: "s", Gesture: "gesture", Layer: "main", Tool: "pen", Width: 3, Color: 0xff111111, Points: [][3]float64{{1, 2, .5}}, Brush: &canvas.StudyBrush{Family: "pencil", Opacity: .6, Pressure: .8, Smoothing: .2}}}
	d, e := l.SaveStudyCanvas(ctx, "one", d)
	if e != nil {
		t.Fatal(e)
	}
	restored, e := l.StudyCanvas(ctx, "one")
	if e != nil || restored.Version != 2 || restored.Objects[1].Blocks[0].Answer == "" || restored.Objects[1].Sources[0].TimeStartMs != 512000 || len(restored.Connections) != 1 || restored.Strokes[0].Brush.Family != "pencil" || restored.Strokes[0].Gesture != "gesture" {
		t.Fatal(e, restored)
	}
	restored.Connections[0].To = "missing"
	if _, e = l.SaveStudyCanvas(ctx, "one", restored); !errors.Is(e, canvas.ErrStudyInvalid) {
		t.Fatal("dangling relation accepted", e)
	}
	restored.Connections = d.Connections
	restored.Strokes[0].Brush.Opacity = 3
	if _, e = l.SaveStudyCanvas(ctx, "one", restored); !errors.Is(e, canvas.ErrStudyInvalid) {
		t.Fatal("invalid brush accepted", e)
	}
}

func TestStudyRegionSpanUTF16(t *testing.T) {
	// "学习 😀 go" in UTF-16: 学0 习1 space2 😀3-4 space5 g6 o7.
	text := "学习 😀 go"
	boxes := []canvas.StudyTextBox{
		{Start: 0, End: 2, X: .1, Y: .1, W: .2, H: .1},
		{Start: 3, End: 5, X: .35, Y: .1, W: .1, H: .1},
		{Start: 6, End: 8, X: .1, Y: .3, W: .2, H: .1},
	}
	start, end, ok := canvas.StudyRegionSpan(boxes, []float64{.3, .05, .2, .2})
	if !ok || start != 3 || end != 5 {
		t.Fatal("emoji box", start, end, ok)
	}
	if got, e := canvas.StudySlice(text, start, end); e != nil || got != "😀" {
		t.Fatal(got, e)
	}
	// Both lines are covered, so the span reads across them in order.
	start, end, ok = canvas.StudyRegionSpan(boxes, []float64{.05, .05, .5, .4})
	if got, _ := canvas.StudySlice(text, start, end); !ok || got != text {
		t.Fatal("cross-line", got)
	}
	// A word less than half inside the region is left out.
	if _, _, ok = canvas.StudyRegionSpan(boxes, []float64{.25, .05, .08, .2}); ok {
		t.Fatal("partial word selected")
	}
	if _, _, ok = canvas.StudyRegionSpan(boxes, nil); ok {
		t.Fatal("no region")
	}
}

func TestStudyInkAnchorRetainsOnlyNormalizedStrokeCrop(t *testing.T) {
	a := canvas.StudyAnchor{ID: "selected-ink", Kind: "ink", StrokeIDs: []string{"stroke-a"}, InkRegion: []float64{0.1, 0.2, 0.3, 0.4}}
	if !canvas.ValidStudyAnchor(a) {
		t.Fatal("valid stroke crop rejected")
	}
	a.InkRegion[2] = 1.0
	if canvas.ValidStudyAnchor(a) {
		t.Fatal("out-of-bounds stroke crop accepted")
	}
	a.InkRegion = nil
	if !canvas.ValidStudyAnchor(a) {
		t.Fatal("legacy whole-stroke anchor rejected")
	}
}

func TestLassoSourcesBeyondTwelveAndWholeTextPaging(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	d, err := l.StudyCanvas(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	d.Version = 2
	var ids []string
	for i := 0; i < 27; i++ {
		id := fmt.Sprintf("card-%d", i)
		ids = append(ids, id)
		d.Objects = append(d.Objects, canvas.StudyObject{ID: id, Layer: "main", Type: "text", W: 160, H: 80, Text: strings.Repeat("a", 25000) + id})
	}
	d, err = l.SaveStudyCanvas(ctx, "one", d)
	if err != nil {
		t.Fatal(err)
	}
	q := canvas.StudyContextRequest{Objects: ids, Revision: d.Revision}
	selected, err := l.StudyContext(ctx, "one", q)
	if err != nil || len(selected.Sources) != 27 {
		t.Fatalf("sources %d: %v", len(selected.Sources), err)
	}
	for i, s := range selected.Sources {
		if s.Anchor.ObjectID != ids[i] || s.Text == "" || s.NextTextOffset == 0 {
			t.Fatal(s.ID, s.NextTextOffset)
		}
	}
	anchors := make([]canvas.StudyAnchor, 0, len(selected.Sources))
	for _, src := range selected.Sources {
		anchors = append(anchors, src.Anchor)
	}
	shot, err := l.SaveStudyAttachment(ctx, "one", bytes.NewReader(snapshotPNG(t)), canvas.StudySnapshotSelection{Bounds: []float64{0, 0, 100, 100}, Sources: anchors})
	if err != nil {
		t.Fatal(err)
	}
	reopened, _, err := l.StudyAttachment(ctx, "one", shot.ID)
	if err != nil || len(reopened.Selection.Sources) != len(ids) {
		t.Fatal(err, len(reopened.Selection.Sources))
	}
	q.Objects = []string{ids[12]}
	q.TextOffset = 24000
	page, err := l.StudyContext(ctx, "one", q)
	if err != nil || !strings.HasSuffix(page.Sources[0].Text, "card-12") || page.Sources[0].Anchor.Fingerprint != selected.Sources[12].Anchor.Fingerprint {
		t.Fatal(page, err)
	}
	thread, err := l.StudyConversation(ctx, "one", "question", nil)
	if err != nil {
		t.Fatal(err)
	}
	thread.Query = canvas.StudyContextRequest{Objects: ids, Revision: d.Revision}
	if _, err = l.StudyConversation(ctx, "one", "question", &thread); err != nil {
		t.Fatal(err)
	}
	saved, err := l.StudyConversation(ctx, "one", "question", nil)
	if err != nil || len(saved.Query.Objects) != len(ids) {
		t.Fatal(saved.Query, err)
	}
}

func TestBoundCanvasAsideReadsOnlyItsDisplayedAnswer(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	d, err := l.StudyCanvas(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	d.Version = 2
	aside := canvas.StudyObject{ID: "aside-card", Type: "conversation", ConversationID: "thread", Layer: "main", W: 440, H: 200, Generation: "selection-aside"}
	d.Objects = append(d.Objects, aside)
	d, err = l.SaveStudyCanvas(ctx, "one", d)
	if err != nil {
		t.Fatal(err)
	}
	thread, err := l.StudyConversation(ctx, "one", "thread", nil)
	if err != nil {
		t.Fatal(err)
	}
	thread.Draft = "unsent"
	thread.Turns = []canvas.StudyTurn{
		{ID: "old", Question: "old question", Answer: "old answer", State: "done"},
		{ID: "visible", Question: "current question", Answer: "current answer", State: "done"},
	}
	if _, err = l.StudyConversation(ctx, "one", "thread", &thread); err != nil {
		t.Fatal(err)
	}
	selected, err := l.StudyContext(ctx, "one", canvas.StudyContextRequest{Revision: d.Revision, Objects: []string{aside.ID}})
	if err != nil || len(selected.Sources) != 1 {
		t.Fatal(selected, err)
	}
	src := selected.Sources[0]
	if src.Text != "current question\ncurrent answer" || !canvas.ValidStudyAnchor(src.Anchor) {
		t.Fatal(src)
	}
}
