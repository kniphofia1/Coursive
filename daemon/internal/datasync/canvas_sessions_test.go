package datasync

import (
	"context"
	"errors"
	"os"
	"testing"
	"time"
)

func TestCanvasBindingDuringSync(t *testing.T) {
	s, _ := folderFixture(t)
	if err := s.BindCanvasSession(t.Context(), "canvas", "course", "thread"); err != nil {
		t.Fatal(err)
	}
	before, err := os.Stat(s.sessionIndexPath())
	if err != nil {
		t.Fatal(err)
	}
	if !s.control.TryLock() {
		t.Fatal("fixture gate")
	}
	func() {
		defer s.control.Unlock()
		ctx, cancel := context.WithTimeout(t.Context(), time.Second)
		defer cancel()
		for _, course := range []string{"course", ""} {
			if err := s.BindCanvasSession(ctx, "canvas", course, "thread"); err != nil {
				t.Fatal(err)
			}
		}
		after, err := os.Stat(s.sessionIndexPath())
		if err != nil || !os.SameFile(before, after) {
			t.Fatal("unchanged binding rewrote the index", err)
		}
		if err := s.BindCanvasSession(ctx, "canvas", "new-course", "thread"); err != nil {
			t.Fatal(err)
		}
	}()
	if err := s.BindCanvasSession(t.Context(), "other", "", "thread"); !errors.Is(err, ErrSessionOwner) {
		t.Fatal(err)
	}
	if err := s.BindCanvasSession(t.Context(), "canvas", "new-course", "thread"); err != nil {
		t.Fatal(err)
	}
	meta, _, err := s.readSessionIndex()
	if err != nil || meta["thread"]["course_id"] != "new-course" || len(meta) != 1 {
		t.Fatal(meta, err)
	}
}
