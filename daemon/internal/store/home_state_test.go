package store

import (
	"path/filepath"
	"testing"
	"time"
)

func TestPortableHomeStateLegacyClocksAndClears(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	ctx := t.Context()
	if err := s.UpsertCourse(ctx, Course{ID: "c"}); err != nil {
		t.Fatal(err)
	}
	sec := time.Now().Unix() - 30
	if _, err := s.DB.Exec(`INSERT INTO canvas_visits VALUES('opaque-old','notebook','old',?)`, sec); err != nil {
		t.Fatal(err)
	}
	if _, err := s.DB.Exec(`UPDATE courses SET pinned=1,alias='Old' WHERE id='c'`); err != nil {
		t.Fatal(err)
	}
	state, err := s.ExportUserState(ctx)
	if err != nil || len(state.CanvasVisits) != 1 || state.CanvasVisits[0].OpenedAt != sec*1000 || state.CoursePrefs["c"].UpdatedAt != 1 {
		t.Fatal(state, err)
	}
	merge := func(v UserState, want bool) {
		t.Helper()
		changed, err := s.MergeUserState(ctx, v)
		if err != nil || changed != want {
			t.Fatalf("changed %v expected %v: %v", changed, want, err)
		}
	}
	newer := sec*1000 + 2
	merge(UserState{CanvasVisits: []CanvasVisit{{"opaque-valid", "lecture", "valid", sec}, {"opaque-old", "notebook", "old", newer}}, CoursePrefs: map[string]CoursePref{"c": {UpdatedAt: newer}, "online-only": {Alias: "Skip", UpdatedAt: newer}}}, true)
	merge(state, false)
	invalid := UserState{CanvasVisits: []CanvasVisit{{"opaque-id", "invalid", "id", sec}, {"opaque-../bad", "lecture", "../bad", sec}, {"opaque-", "notebook", "", sec}, {"opaque-future", "lecture", "future", time.Now().Add(48 * time.Hour).UnixMilli()}}, CoursePrefs: map[string]CoursePref{"c": {Color: "#ZZ0000", UpdatedAt: newer + 1}}}
	merge(invalid, false)
	state, err = s.ExportUserState(ctx)
	if err != nil || len(state.CanvasVisits) != 2 || state.CanvasVisits[0].Kind != "lecture" || state.CanvasVisits[1].OpenedAt != newer || state.CoursePrefs["c"].Pinned || state.CoursePrefs["c"].Alias != "" {
		t.Fatal(state, err)
	}
	merge(state, false)
	if err := s.PatchCourse(ctx, "c", map[string]any{"alias": "bad\nalias"}); err == nil {
		t.Fatal("control character accepted")
	}
}
