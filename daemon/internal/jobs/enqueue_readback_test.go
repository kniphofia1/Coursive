package jobs

import (
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestEnqueueDoesNotAnnounceAnUnreadableJob(t *testing.T) {
	st, err := store.Open(filepath.Join(t.TempDir(), "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	st.DB.SetMaxOpenConns(1)
	ctx := t.Context()
	if err := st.UpsertCourse(ctx, store.Course{ID: "c", Title: "course"}); err != nil {
		t.Fatal(err)
	}
	if err := st.UpsertLectures(ctx, []store.Lecture{{ID: "lesson", CourseID: "c", Title: "one"}}); err != nil {
		t.Fatal(err)
	}
	if _, err := st.DB.ExecContext(ctx, `CREATE TEMP TRIGGER corrupt_progress AFTER INSERT ON jobs BEGIN UPDATE jobs SET progress='damaged' WHERE id=new.id; END`); err != nil {
		t.Fatal(err)
	}
	bus := events.New()
	ch, stop := bus.Subscribe()
	defer stop()
	m := New(st, nil, nil, nil, nil, bus)
	for range 2 {
		jobs, err := m.Enqueue(ctx, "lesson", []string{"video"})
		if err == nil || len(jobs) > 0 || len(ch) > 0 {
			t.Fatal("announced a job with unreadable progress")
		}
	}
}
