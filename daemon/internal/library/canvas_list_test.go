package library

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestCanvasListPatchAndDelete(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	list := func() []canvas.CanvasSummary {
		t.Helper()
		v, e := l.ListCanvases(ctx, "", "", 0)
		if e != nil {
			t.Fatal(e)
		}
		return v
	}
	if v := list(); len(v) != 0 {
		t.Fatal("lecture without a saved canvas listed", v)
	}
	nb, e := l.CreateCanvas(ctx, "", []string{"os"})
	if e != nil || nb.Kind != "notebook" || nb.Title != canvas.UntitledCanvas || len(nb.PackIDs) != 1 || nb.PackIDs[0] != "os" || nb.ID == "" || nb.SpaceID == "" {
		t.Fatal(e, nb)
	}
	if _, e = l.CreateCanvas(ctx, "x", []string{"missing"}); !errors.Is(e, canvas.ErrStudyInvalid) {
		t.Fatal(e)
	}
	d, e := l.StudyCanvas(ctx, "one")
	if e != nil {
		t.Fatal(e)
	}
	d.Objects = append(d.Objects, canvas.StudyObject{ID: "c", Type: "text", Layer: "main", Text: "卡片", X: 1, Y: 1, W: 200, H: 100})
	if _, e = l.SaveStudyCanvas(ctx, "one", d); e != nil {
		t.Fatal(e)
	}
	if v := list(); len(v) != 2 {
		t.Fatal(v)
	}
	title, pinned := "复习", true
	lec, e := l.PatchCanvas(ctx, lectureBoard(t, l, "one"), canvas.CanvasPatch{Title: &title, Pinned: &pinned})
	if e != nil || lec.Title != "复习" || !lec.Pinned || lec.CardCount == 0 {
		t.Fatal(e, lec)
	}
	if v := list(); v[0].ID != lectureBoard(t, l, "one") {
		t.Fatal("pinned canvas not first", v)
	}
	if _, e = l.PatchCanvas(ctx, lectureBoard(t, l, "one"), canvas.CanvasPatch{PackIDs: &[]string{}}); !errors.Is(e, canvas.ErrStudyInvalid) {
		t.Fatal(e)
	}

	// Fields this version does not know survive a patch.
	raw := nb.ID
	rel := boardDir(t, l, raw) + "/canvas.json"
	b, e := os.ReadFile(l.Abs(rel))
	if e != nil {
		t.Fatal(e)
	}
	fields := map[string]any{}
	if e = json.Unmarshal(b, &fields); e != nil {
		t.Fatal(e)
	}
	fields["future"] = "kept"
	if b, e = json.Marshal(fields); e != nil {
		t.Fatal(e)
	}
	if e = os.WriteFile(l.Abs(rel), b, 0o600); e != nil {
		t.Fatal(e)
	}
	opened := int64(1)
	got, e := l.PatchCanvas(ctx, nb.ID, canvas.CanvasPatch{Pinned: &pinned, LastOpenedAt: &opened})
	if e != nil || !got.Pinned || got.LastOpenedAt == 0 {
		t.Fatal(e, got)
	}
	if b, _ = os.ReadFile(l.Abs(rel)); json.Unmarshal(b, &fields) != nil || fields["future"] != "kept" {
		t.Fatal(string(b))
	}
	if v := list(); v[0].ID != nb.ID {
		t.Fatal("recently opened pinned canvas not first", v)
	}

	if e = l.DeleteCanvas(ctx, lectureBoard(t, l, "one"), true); !errors.Is(e, canvas.ErrStudyConflict) {
		t.Fatal(e)
	}
	if e = l.DeleteCanvas(ctx, nb.ID, true); e != nil {
		t.Fatal(e)
	}
	if e = l.DeleteCanvas(ctx, lectureBoard(t, l, "one"), false); e != nil {
		t.Fatal(e)
	}
	if v := list(); len(v) != 0 {
		t.Fatal(v)
	}
	if _, e = l.Store.Lecture(ctx, "one"); e != nil {
		t.Fatal("lecture removed with its canvas", e)
	}
	if _, e = l.CanvasSummaryOf(ctx, "bad"); !errors.Is(e, os.ErrNotExist) {
		t.Fatal(e)
	}
}

func TestUnifiedSearchRanksCanvasCourseFirst(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	for _, q := range []string{"TLB", "地址"} {
		hits, e := l.UnifiedSearch(ctx, q, lectureBoard(t, l, "one"), "", 0)
		if e != nil || len(hits) == 0 || hits[0].Kind != "transcript" || hits[0].Tier != 3 || hits[0].LectureID != "one" {
			t.Fatal(q, e, hits)
		}
	}
	if hits, e := l.UnifiedSearch(ctx, "  ", "", "", 0); e != nil || len(hits) != 0 {
		t.Fatal(e, hits)
	}
	if _, e := l.UnifiedSearch(ctx, strings.Repeat("a", 1025), "", "", 0); !errors.Is(e, canvas.ErrStudyLimit) {
		t.Fatal(e)
	}
}

func TestUnifiedSearchFindsCardsNearestFirst(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	nb, e := l.CreateCanvas(ctx, "复习", []string{"os"})
	if e != nil {
		t.Fatal(e)
	}
	raw := nb.ID
	card := func(id, text string) canvas.StudyObject {
		return canvas.StudyObject{ID: id, Type: "text", Layer: "main", Text: text, X: 1, Y: 1, W: 200, H: 100}
	}
	d, e := l.NotebookCanvas(ctx, raw, nil)
	if e != nil {
		t.Fatal(e)
	}
	d.Objects = append(d.Objects, card("nb-card", "快表命中时跳过页表"))
	if d, e = l.NotebookCanvas(ctx, raw, &d); e != nil {
		t.Fatal(e)
	}
	lec, e := l.StudyCanvas(ctx, "one")
	if e != nil {
		t.Fatal(e)
	}
	lec.Objects = append(lec.Objects, card("lec-card", "快表就是 TLB"))
	if lec, e = l.SaveStudyCanvas(ctx, "one", lec); e != nil {
		t.Fatal(e)
	}
	cards := func(q, canvas string) []string {
		t.Helper()
		hits, e := l.UnifiedSearch(ctx, q, canvas, "", 0)
		if e != nil {
			t.Fatal(e)
		}
		var out []string
		for _, h := range hits {
			if h.Kind == "card" {
				out = append(out, fmt.Sprintf("%s/%s/%d", h.CanvasID, h.CardID, h.Tier))
			}
		}
		return out
	}
	if got := cards("快表", nb.ID); strings.Join(got, " ") != nb.ID+"/nb-card/1 "+lectureBoard(t, l, "one")+"/lec-card/2" {
		t.Fatal(got)
	}
	if got := cards("快表", ""); len(got) != 2 || !strings.HasSuffix(got[0], "/4") {
		t.Fatal(got)
	}
	// A save is seen at once, without a restart.
	lec.Objects[len(lec.Objects)-1].Text = "转换后备缓冲"
	if _, e = l.SaveStudyCanvas(ctx, "one", lec); e != nil {
		t.Fatal(e)
	}
	if got := cards("快表", lectureBoard(t, l, "one")); strings.Join(got, " ") != nb.ID+"/nb-card/2" {
		t.Fatal(got)
	}
	if got := cards("后备缓冲", lectureBoard(t, l, "one")); strings.Join(got, " ") != lectureBoard(t, l, "one")+"/lec-card/1" {
		t.Fatal(got)
	}
	if e = l.DeleteCanvas(ctx, nb.ID, false); e != nil {
		t.Fatal(e)
	}
	if got := cards("快表", ""); len(got) != 0 {
		t.Fatal(got)
	}
}
