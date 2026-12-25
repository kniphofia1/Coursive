package lms

import (
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"testing"
	"time"
)

func TestAssignmentReviewAndNoteConflicts(t *testing.T) {
	p := demo()
	s, _ := newService(t, p)
	ctx := t.Context()
	check := func(want string) string {
		t.Helper()
		view, e := s.ReviewAssignments(ctx, "")
		if e != nil || len(view.Changes) == 0 || view.Changes[0].Action != want {
			t.Fatal(view, e)
		}
		return view.Token
	}
	apply := func(want string) {
		t.Helper()
		if _, e := s.ReviewAssignments(ctx, check(want)); e != nil {
			t.Fatal(e)
		}
	}
	token := check("add")
	if len(s.Items()) > 0 {
		t.Fatal("preview wrote data")
	}
	apply("add")
	if !s.AutoLink([]Ref{{ID: "course-a", Title: "Physics"}}) {
		t.Fatal("fixture failed to link course")
	}
	if repeat, e := s.ReviewAssignments(ctx, token); e != nil || len(repeat.Changes) != 0 {
		t.Fatal(repeat, e)
	}
	apply("skip")
	id := s.Items()[0].ID
	if e := s.SetNote(id, "work in pairs"); e != nil {
		t.Fatal(e)
	}
	if e := s.SetDone(id, true, nil); e != nil {
		t.Fatal(e)
	}
	p.as["c1"][0].DueAt = at(7 * 24 * time.Hour)
	if _, e := s.ReviewAssignments(ctx, token); !errors.Is(e, ErrAssignmentChanged) {
		t.Fatal(e)
	}
	apply("update")
	if item := s.Items()[0]; item.ID != id || !item.Done || item.Note != "work in pairs" {
		t.Fatal(item)
	}
	p.as["c1"] = []sources.Assignment{}
	apply("conflict")
	if len(s.Items()) != 2 || s.Items()[0].Note == "" {
		t.Fatal(s.Items())
	}
	if e := s.Sync(ctx); e != nil || len(s.Items()) != 2 {
		t.Fatal(s.Items(), e)
	}
	if e := s.SetNote(id, ""); e != nil {
		t.Fatal(e)
	}
	apply("cancel")
	if len(s.Items()) != 1 {
		t.Fatal(s.Items())
	}
}
