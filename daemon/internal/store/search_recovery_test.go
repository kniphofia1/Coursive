package store

import (
	"errors"
	"fmt"
	"path/filepath"
	"testing"
)

func openSearchFixture(t testing.TB) *Store {
	t.Helper()
	s, err := Open(filepath.Join(t.TempDir(), "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	if err := s.UpsertCourse(t.Context(), Course{ID: "c", Title: "course"}); err != nil {
		t.Fatal(err)
	}
	if err := s.UpsertLectures(t.Context(), []Lecture{{ID: "l", CourseID: "c", Title: "lesson"}}); err != nil {
		t.Fatal(err)
	}
	return s
}

func TestInterruptedTranscriptRollsBackFTS(t *testing.T) {
	s := openSearchFixture(t)
	ctx := t.Context()
	if err := s.ReplaceSegments(ctx, "l", []Segment{{Text: "original"}}); err != nil {
		t.Fatal(err)
	}
	failure := errors.New("publication interrupted")
	if err := s.ReplaceTranscript(ctx, "tx", "l", []Segment{{Text: "replacement"}}, nil, func() error { return failure }); !errors.Is(err, failure) {
		t.Fatal(err)
	}
	if ok, err := s.MirrorCommitted(ctx, "tx"); ok || err != nil {
		t.Fatalf("transaction marker survived: %v", err)
	}
	for query, want := range map[string]int{"original": 1, "replacement": 0, "_": 0, "%": 0} {
		if hits, err := s.Search(ctx, query, "c", 10); err != nil || len(hits) != want {
			t.Errorf("search %q: %v %v", query, hits, err)
		}
	}
}

func BenchmarkTranscriptSearch(b *testing.B) {
	s := openSearchFixture(b)
	segs := make([]Segment, 1024)
	for i := range segs {
		segs[i] = Segment{Idx: i, StartMs: int64(100 * i), Text: fmt.Sprintf("lesson content section %04d", i)}
	}
	if err := s.ReplaceSegments(b.Context(), "l", segs); err != nil {
		b.Fatal(err)
	}
	for b.Loop() {
		hits, err := s.Search(b.Context(), "content", "c", 20)
		if err != nil || len(hits) != 20 {
			b.Fatalf("%d: %v", len(hits), err)
		}
	}
}
