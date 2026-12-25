package library

import (
	"context"
	"database/sql"
	"path/filepath"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// A deadline that lands in the tail phases must fail the reindex. Those phases
// only report a zero count, so a cancelled tail would otherwise return
// success and consume the pending save against a stale index.
func TestReindexReportsCancellationInTailPhases(t *testing.T) {
	l, _ := newTestLibrary(t)
	// The tail imports the schedule snapshot, so it has work to do.
	if e := l.SaveScheduleItem(t.Context(), store.ScheduleItem{ID: "due", Title: "Exam", Source: "user", Kind: "exam", DueDate: "2026-01-01"}, nil); e != nil {
		t.Fatal(e)
	}
	// The tail's first store write waits for this lock. The front phases only
	// read, so holding it puts the deadline inside the tail.
	other, err := sql.Open("sqlite", "file:"+filepath.Join(l.Root, "library.db")+"?_pragma=journal_mode(WAL)&_pragma=busy_timeout(5000)")
	if err != nil {
		t.Fatal(err)
	}
	defer other.Close()
	lock, err := other.Begin()
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Rollback()
	if _, err := lock.Exec(`INSERT INTO meta(key,value) VALUES('tail-lock','1') ON CONFLICT(key) DO UPDATE SET value=excluded.value`); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		_, err := l.Reindex(ctx)
		done <- err
	}()
	select {
	case err := <-done:
		t.Fatalf("reindex returned before the locked tail write: %v", err)
	case <-time.After(200 * time.Millisecond):
	}
	cancel()
	lock.Rollback()
	if err := <-done; err == nil {
		t.Fatal("a cancelled tail reported a successful reindex")
	}
}
