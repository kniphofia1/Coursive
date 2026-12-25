package library

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestScheduleCommitFailureRestoresSnapshot(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	item := store.ScheduleItem{ID: "exam", Source: "user", Kind: "exam", Title: "考试", DueDate: "2026-12-05"}
	if err := l.SaveScheduleItem(ctx, item, nil); err != nil {
		t.Fatal(err)
	}
	prior, err := st.ScheduleItem(ctx, item.ID)
	if err != nil {
		t.Fatal(err)
	}
	file := l.Abs(l.Native.Snapshot().Personal().Dir() + "/space.json")
	before, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	allowCommit := rejectMirrorCommit(t, st.DB, "DELETE ON schedule")
	requireMirrorCommitFailure(t, l.DeleteScheduleItem(ctx, item.ID, nil))
	after, err := os.ReadFile(file)
	if err != nil || string(after) != string(before) || journals(t, l) != 0 {
		t.Fatalf("failed delete changed snapshot: %q, %v", after, err)
	}
	if kept, err := st.ScheduleItem(ctx, item.ID); err != nil || kept != prior {
		t.Fatalf("failed delete changed index: %+v, %v", kept, err)
	}
	allowCommit()
	if err := l.DeleteScheduleItem(ctx, item.ID, nil); err != nil {
		t.Fatal(err)
	}
	if n, err := l.Reindex(ctx); err != nil || n != 0 {
		t.Fatalf("delete left an item in the snapshot: %d, %v", n, err)
	}
	if _, err := st.ScheduleItem(ctx, item.ID); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("deleted item was restored: %v", err)
	}
}

func TestScheduleReindexRestoresOnlyLibrarySnapshot(t *testing.T) {
	ctx := t.Context()
	l, st := openLib(t)
	item := store.ScheduleItem{ID: "exam", Source: "user", Kind: "exam", Title: "考试", DueDate: "2026-12-05"}
	if err := l.SaveScheduleItem(ctx, item, nil); err != nil {
		t.Fatal(err)
	}
	clearIndex := func() {
		t.Helper()
		if _, err := st.DB.Exec(`DELETE FROM schedule`); err != nil {
			t.Fatal(err)
		}
	}
	clearIndex()
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if got, err := st.ScheduleItem(ctx, item.ID); err != nil || got.Title != item.Title {
		t.Fatalf("regular snapshot did not rebuild the schedule: %+v, %v", got, err)
	}

	snapshot := l.Abs(l.Native.Snapshot().Personal().Dir() + "/space.json")
	outside := filepath.Join(t.TempDir(), "space.json")
	body, err := os.ReadFile(snapshot)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(outside, body, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(snapshot); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, snapshot); err != nil {
		t.Skipf("cannot create symlink for fixture: %v", err)
	}
	clearIndex()
	if _, err := l.Reindex(ctx); err == nil {
		t.Fatal("accepted symlinked space manifest")
	}
	if _, err := st.ScheduleItem(ctx, item.ID); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("outside snapshot was imported: %v", err)
	}
}

func TestScheduleAgentDuplicateKeepsLMSOrdering(t *testing.T) {
	l, st := openLib(t)
	ctx := t.Context()
	local := store.ScheduleItem{ID: "local", Source: "user", Kind: "homework", Title: "课堂练习", CourseID: "course", DueDate: "2026-12-05", DueTime: "18:00"}
	if err := st.PutScheduleItem(ctx, local); err != nil {
		t.Fatal(err)
	}
	external := local
	external.ID, external.Source, external.DueTime, external.URL = "assignment", "lms", "", "https://lms.example/assignment"
	proposed := local
	proposed.ID, proposed.Source, proposed.Title = "proposed", "agent", "课堂，练习"
	result, duplicate, err := l.CreateScheduleItem(ctx, proposed, []store.ScheduleItem{external})
	if err != nil || !duplicate || result != external {
		t.Fatalf("earlier imported assignment did not win: %+v, %t, %v", result, duplicate, err)
	}
	if _, err := os.Stat(l.Abs("schedule.json")); !os.IsNotExist(err) || journals(t, l) != 0 {
		t.Fatalf("matching a readonly assignment published files: %v", err)
	}
}
