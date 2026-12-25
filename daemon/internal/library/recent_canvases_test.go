package library

import (
	"errors"
	"os"
	"reflect"
	"testing"
)

func TestRecentCanvasesUseRealVisitsAndPreservePriorPlayback(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	if _, err := l.Store.DB.Exec(`INSERT INTO playback(lecture_id,position_ms,duration_ms,speed,updated_at) VALUES('one',9000,72000,1,1660000000)`); err != nil {
		t.Fatal(err)
	}
	n, err := l.CreateNotebook(ctx, "调度草稿", "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = l.NotebookCanvas(ctx, n.ID, nil); err != nil {
		t.Fatal(err)
	}
	recent, err := l.RecentCanvases(ctx, 20)
	if err != nil || len(recent) != 1 || recent[0].OpenedAt != 1660000000000 || recent[0].Lecture.PositionMs != 9000 {
		t.Fatalf("legacy playback or background read: %+v %v", recent, err)
	}
	for i := 0; i < 2; i++ {
		if err = l.VisitCanvas(ctx, "notebook", n.ID); err != nil {
			t.Fatal(err)
		}
	}
	recent, err = l.RecentCanvases(ctx, 20)
	if err != nil || len(recent) != 2 || recent[0].Notebook == nil || !reflect.DeepEqual(*recent[0].Notebook, n) {
		t.Fatalf("mixed order: %+v %v", recent, err)
	}
	if err = l.VisitCanvas(ctx, "lecture", "missing"); !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	if err = l.VisitCanvas(ctx, "notebook", "../escape"); !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	if err = l.VisitCanvas(ctx, "lecture", "one"); err != nil {
		t.Fatal(err)
	}
	recent, err = l.RecentCanvases(ctx, 20)
	if err != nil || len(recent) != 2 {
		t.Fatal(recent, err)
	}
}
