package library

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/media"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type fixtureVideoDuration struct{ media.MediaProvider }

func (fixtureVideoDuration) Duration(context.Context, string, bool) (float64, error) { return 60, nil }

func BenchmarkLocalVideoRetry(b *testing.B) {
	ctx := b.Context()
	root := b.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		b.Fatal(err)
	}
	defer st.Close()
	lib, err := Open(root, st)
	if err != nil {
		b.Fatal(err)
	}
	lib.Boards.Media = fixtureVideoDuration{}
	course, err := lib.CreateLocalCourse(ctx, "topics", "")
	if err != nil {
		b.Fatal(err)
	}
	video, err := lib.ImportLocalVideo(ctx, course.ID, "lesson.mp4", strings.NewReader("mock"))
	if err != nil {
		b.Fatal(err)
	}
	lessons := make([]store.Lecture, 150)
	for i := range lessons {
		lessons[i] = store.Lecture{ID: fmt.Sprintf("later-%d", i), Title: "other", CourseID: course.ID, BeginAt: 100}
	}
	if err := st.UpsertLectures(ctx, lessons); err != nil {
		b.Fatal(err)
	}
	for b.Loop() {
		retry, err := lib.ImportLocalVideo(ctx, course.ID, "lesson.mp4", strings.NewReader("mock"))
		if err != nil || retry.ID != video.ID {
			b.Fatalf("retry changed identity: %s %v", retry.ID, err)
		}
	}
}

type countingDuration struct {
	fixtureVideoDuration
	calls int
}

func (d *countingDuration) Duration(context.Context, string, bool) (float64, error) {
	d.calls++
	return 60, nil
}
func TestVideoRetryUsesPublishedIdentityBeforeProbing(t *testing.T) {
	lib, ctx := newTestLibrary(t)
	d := &countingDuration{}
	lib.Boards.Media = d
	course, err := lib.CreateLocalCourse(ctx, "topics", "")
	if err != nil {
		t.Fatal(err)
	}
	send := func(input string) store.Lecture {
		lesson, err := lib.ImportLocalVideo(ctx, course.ID, "clip.mp4", strings.NewReader(input))
		if err != nil {
			t.Fatal(err)
		}
		return lesson
	}
	first := send("abcd")
	if retry := send("abcd"); retry.ID != first.ID || d.calls != 1 {
		t.Errorf("repeat issued %d probes", d.calls)
	}
	if another := send("efgh"); another.ID == first.ID || d.calls != 2 {
		t.Fatalf("different upload did not get an independent probe and lesson: %d", d.calls)
	}
}

func TestVideoRetryChecksPublishedBytes(t *testing.T) {
	lib, ctx := newTestLibrary(t)
	lib.Boards.Media = fixtureVideoDuration{}
	course, err := lib.CreateLocalCourse(ctx, "topics", "")
	if err != nil {
		t.Fatal(err)
	}
	send := func() store.Lecture {
		lec, err := lib.ImportLocalVideo(ctx, course.ID, "clip.mp4", strings.NewReader("abcd"))
		if err != nil {
			t.Fatal(err)
		}
		return lec
	}
	first := send()
	file := lib.Abs(first.Dir + "/video.mp4")
	if err := os.WriteFile(file, []byte("edit"), 0600); err != nil {
		t.Fatal(err)
	}
	next := send()
	if next.ID == first.ID {
		t.Fatal("the indexed digest accepted a different file of the same length")
	}
	for path, want := range map[string]string{file: "edit", lib.Abs(next.Dir + "/video.mp4"): "abcd"} {
		if got, err := os.ReadFile(path); err != nil || string(got) != want {
			t.Fatalf("lost %s: %q %v", want, got, err)
		}
	}
	if got := send(); got.ID != next.ID {
		t.Fatal("a verified retry created a third lecture")
	}
}

type simultaneousProbes struct {
	fixtureVideoDuration
	arrived chan struct{}
	release chan struct{}
}

func (p simultaneousProbes) Duration(ctx context.Context, _ string, _ bool) (float64, error) {
	p.arrived <- struct{}{}
	select {
	case <-p.release:
		return 60, nil
	case <-ctx.Done():
		return 0, ctx.Err()
	}
}

func TestVideoRetryDuringConcurrentPublication(t *testing.T) {
	lib, ctx := newTestLibrary(t)
	p := simultaneousProbes{arrived: make(chan struct{}, 2), release: make(chan struct{})}
	lib.Boards.Media = p
	course, err := lib.CreateLocalCourse(ctx, "topics", "")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	type result struct {
		lesson store.Lecture
		err    error
	}
	results := make(chan result, 2)
	for range 2 {
		go func() {
			lesson, err := lib.ImportLocalVideo(ctx, course.ID, "clip.mp4", strings.NewReader("abcd"))
			results <- result{lesson, err}
		}()
	}
	for range 2 {
		select {
		case <-p.arrived:
		case r := <-results:
			t.Fatalf("import completed before probe: %v", r)
		}
	}
	close(p.release)
	first, second := <-results, <-results
	if first.err != nil || second.err != nil || first.lesson.ID == "" || first.lesson.ID != second.lesson.ID {
		t.Fatalf("race created distinct videos: %v %v", first, second)
	}
}
