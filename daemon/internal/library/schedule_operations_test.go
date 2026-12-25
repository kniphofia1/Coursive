package library

import (
	"database/sql"
	"errors"
	"os"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func TestScheduleOperationRollsBackBothFilesWhenIndexCommitFails(t *testing.T) {
	l, st := openLib(t)
	ctx := t.Context()
	const key = "schedule001"
	input := store.ScheduleItem{Kind: "exam", Title: "考试", DueDate: "2026-12-05", Source: "agent"}
	op, err := vault.NewCreationOperation("schedule", key)
	if err != nil {
		t.Fatal(err)
	}
	allow := rejectMirrorCommit(t, st.DB, "INSERT ON schedule")
	_, err = l.SaveScheduleOperation(ctx, key, input, "", nil)
	requireMirrorCommitFailure(t, err)
	for _, path := range []string{"schedule.json", op.Path()} {
		if _, err := os.Stat(l.Abs(path)); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("failed operation left %s: %v", path, err)
		}
	}
	if _, err := st.ScheduleItem(ctx, op.ID); !errors.Is(err, sql.ErrNoRows) || journals(t, l) != 0 {
		t.Fatalf("failed operation left an indexed item or journal: %v", err)
	}
	allow()
	result, err := l.SaveScheduleOperation(ctx, key, input, "", nil)
	if err != nil || !result.Created || result.Duplicate || result.ID != op.ID {
		t.Fatalf("retry: %+v, %v", result, err)
	}
	if _, err := st.DB.ExecContext(ctx, "DELETE FROM schedule"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	found, err := l.SaveScheduleOperation(ctx, key, input, "", nil)
	if err != nil || found.Created || found.ID != op.ID {
		t.Fatalf("reindexed receipt: %+v, %v", found, err)
	}
}

func TestScheduleOperationWaitsForReceiptOfAnUnindexedItem(t *testing.T) {
	l, st := openLib(t)
	ctx := t.Context()
	const key = "schedule002"
	input := store.ScheduleItem{Kind: "exam", Title: "复习", DueDate: "2026-12-06", Source: "agent"}
	result, err := l.SaveScheduleOperation(ctx, key, input, "", nil)
	if err != nil {
		t.Fatal(err)
	}
	op, err := vault.NewCreationOperation("schedule", key)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(l.Abs(op.Path())); err != nil {
		t.Fatal(err)
	}
	if _, err := st.DB.ExecContext(ctx, "DELETE FROM schedule"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.ScheduleOperationTarget(ctx, key); !errors.Is(err, vault.ErrCreationIncomplete) {
		t.Fatalf("status accepted a partial sync: %v", err)
	}
	if _, err := l.SaveScheduleOperation(ctx, key, input, "", nil); !errors.Is(err, vault.ErrCreationIncomplete) {
		t.Fatalf("retry overwrote a partial sync: %v", err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := st.ScheduleItem(ctx, result.ID); err != nil {
		t.Fatalf("partial schedule item lost: %v", err)
	}
}
