package library

import (
	"context"
	"errors"
	"os"
	"path"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestForkCardCopiesIntoANotebookWithItsOrigin(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	assets := boardDir(t, l, lectureBoard(t, l, lec.ID)) + "/study-assets/b1/"
	if err = os.MkdirAll(filepath.Join(l.Root, assets), 0o700); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(l.Root, assets, "figure.png"), []byte("picture"), 0o600); err != nil {
		t.Fatal(err)
	}
	page := canvas.StudyPDFCacheDir(boardDir(t, l, lectureBoard(t, l, lec.ID)), assets+"source.pdf") + "/page-1.png"
	if err = os.MkdirAll(filepath.Dir(filepath.Join(l.Root, page)), 0o700); err != nil {
		t.Fatal(err)
	}
	for rel, body := range map[string]string{assets + "source.pdf": "%PDF", page: "page"} {
		if err = os.WriteFile(filepath.Join(l.Root, rel), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err = l.Store.PutNote(ctx, store.Note{ID: "n1", CourseID: "os", LectureID: "one", Title: "笔记", Body: "页表笔记正文"}); err != nil {
		t.Fatal(err)
	}
	d, err := l.StudyCanvas(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	card := func(id, typ string) canvas.StudyObject {
		return canvas.StudyObject{ID: id, Type: typ, Layer: "main", Title: id, X: 10, Y: 20, W: 200, H: 100}
	}
	image, summary, linked, chat := card("figure", "image"), card("summary", "knowledge"), card("linked", "text"), card("chat", "conversation")
	image.Path = assets + "figure.png"
	summary.Blocks = []canvas.StudyBlock{{Type: "paragraph", Text: "要点"}}
	linked.Generation, linked.DocumentID = "linked-note", "n1"
	chat.ConversationID = "c1"
	doc := card("doc", "pdfdoc")
	doc.Source, doc.Path, doc.Page, doc.PageCount, doc.PageAspect = assets+"source.pdf", page, 1, 1, .75
	d.Objects = append(d.Objects, image, summary, linked, chat, doc)
	d.Strokes = []canvas.StudyStroke{{ID: "ink", Layer: "main", Anchor: "figure", Tool: "pen", Color: 0xff333333, Width: 2, Points: [][3]float64{{30, 40, .5}}, Gesture: "g1"}}
	if d, err = l.SaveStudyCanvas(ctx, "one", d); err != nil {
		t.Fatal(err)
	}
	if _, err = l.StudyConversation(ctx, "one", "c1", &canvas.StudyConversation{ID: "c1", Version: 2, Turns: []canvas.StudyTurn{{ID: "t1", Question: "什么是 TLB？", Answer: "地址翻译缓存。", State: "done"}}}); err != nil {
		t.Fatal(err)
	}
	nb, err := l.CreateCanvas(ctx, "Fork", nil)
	if err != nil {
		t.Fatal(err)
	}
	raw := nb.ID
	if _, err = l.ForkCard(ctx, lectureBoard(t, l, "one"), lectureBoard(t, l, "one"), "figure"); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal("fork onto its own canvas", err)
	}
	if _, err = l.ForkCard(ctx, nb.ID, lectureBoard(t, l, "one"), "missing"); !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	target, err := l.NotebookCanvas(ctx, raw, nil)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]canvas.StudyObject{}
	for _, id := range []string{"figure", "summary", "linked", "chat", "lecture", "doc"} {
		f, err := l.ForkCard(ctx, nb.ID, lectureBoard(t, l, "one"), id)
		if err != nil || len(f.Objects) != 1 {
			t.Fatal(id, f, err)
		}
		c := f.Objects[0]
		if c.ID == id || c.Origin == nil || *c.Origin != (canvas.StudyOrigin{CanvasID: lectureBoard(t, l, "one"), CardID: id, Revision: d.Revision, ForkedAt: c.Origin.ForkedAt}) {
			t.Fatal(id, c.ID, c.Origin)
		}
		if id == "figure" {
			if len(f.Strokes) != 1 || f.Strokes[0].Anchor != c.ID || f.Strokes[0].ID == "ink" || f.Strokes[0].Gesture == "g1" || f.Strokes[0].Points[0] != [3]float64{30, 40, .5} {
				t.Fatal(f.Strokes)
			}
			target.Strokes = append(target.Strokes, f.Strokes...)
		}
		got[id] = c
		target.Objects = append(target.Objects, c)
	}
	if b, err := os.ReadFile(l.Abs(got["figure"].Path)); err != nil || string(b) != "picture" || !strings.HasPrefix(got["figure"].Path, boardDir(t, l, raw)+"/study-assets/") {
		t.Fatal(got["figure"], err)
	}
	if c := got["doc"]; c.Type != "pdfdoc" || c.Source != path.Dir(got["doc"].Source)+"/source.pdf" || c.Path != "" {
		t.Fatal(c)
	}
	if b, err := os.ReadFile(l.Abs(got["doc"].Source)); err != nil || string(b) != "%PDF" {
		t.Fatal(err)
	}
	if c := got["summary"]; c.Type != "text" || c.Text != "要点" || c.Blocks != nil {
		t.Fatal(c)
	}
	if c := got["linked"]; c.Type != "text" || c.Text != "页表笔记正文" || c.Generation != "" {
		t.Fatal(c)
	}
	if c := got["chat"]; c.Type != "text" || c.ConversationID != "" || !strings.Contains(c.Text, "什么是 TLB？") || !strings.Contains(c.Text, "地址翻译缓存。") {
		t.Fatal(c)
	}
	if c := got["lecture"]; c.Type != "text" || c.Text != "[课程视频](coursive://lecture/one)" {
		t.Fatal(c)
	}
	saved, err := l.NotebookCanvas(ctx, raw, &target)
	if err != nil {
		t.Fatal(err)
	}
	if again, err := l.NotebookCanvas(ctx, raw, nil); err != nil || len(again.Objects) != len(saved.Objects) || again.Objects[0].Origin == nil {
		t.Fatal(again.Objects, err)
	}
	// A lecture canvas keeps what it can show.
	back, err := l.ForkCard(ctx, lectureBoard(t, l, "one"), nb.ID, got["summary"].ID)
	if err != nil || back.Objects[0].Origin.CanvasID != nb.ID {
		t.Fatal(back, err)
	}
	bad := saved
	bad.Objects[0].Origin = &canvas.StudyOrigin{CanvasID: "elsewhere", CardID: "x"}
	if _, err = l.NotebookCanvas(ctx, raw, &bad); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal(err)
	}
}
