package library

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func openLib(t *testing.T) (*Library, *store.Store) {
	t.Helper()
	root := t.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	l, err := Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	return l, st
}

func TestActivitySurvivesReindex(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	if err := l.AddActivity(ctx, "", "2026-10-13", "watch", "C1", "L1", 300, 0); err != nil {
		t.Fatal(err)
	}
	if err := l.AddActivity(ctx, "", "2026-10-14", "ask", "", "", 0, 2); err != nil {
		t.Fatal(err)
	}
	want, _ := st.ActivityRows(ctx)

	st.DB.Exec(`DELETE FROM activity`)
	// Reindexing twice must not double the totals.
	for range 2 {
		if _, err := l.Reindex(ctx); err != nil {
			t.Fatal(err)
		}
	}
	got, _ := st.ActivityRows(ctx)
	if len(got) != 2 || got[0] != want[0] || got[1] != want[1] {
		t.Fatalf("rows = %+v, want %+v", got, want)
	}

	// An older file copy never lowers newer totals.
	st.AddActivity(ctx, "2026-10-13", "watch", "C1", "L1", 60, 0)
	l.Reindex(ctx)
	if got, _ := st.ActivityRows(ctx); got[0].Seconds != 360 {
		t.Fatalf("reindex lowered totals: %+v", got)
	}
}

func TestActivityNotKeptWhenMirrorFails(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	// A directory where the file should be makes the write fail.
	if err := os.MkdirAll(filepath.Join(l.Root, l.ActivityDir(), "2026.json"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := l.AddActivity(ctx, "", "2026-10-13", "watch", "", "", 300, 0); err == nil {
		t.Fatal("mirror failure was not reported")
	}
	if rows, _ := st.ActivityRows(ctx); len(rows) != 0 {
		t.Fatalf("report kept without its mirror: %+v", rows)
	}
}

func TestActivityMirroredPerYear(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	for _, day := range []string{"2025-12-31", "2026-01-01"} {
		if err := l.AddActivity(ctx, "", day, "watch", "", "", 300, 0); err != nil {
			t.Fatal(err)
		}
	}
	old := filepath.Join(l.Root, l.ActivityDir(), "2025.json")
	past := time.Now().Add(-time.Hour).Truncate(time.Second)
	os.Chtimes(old, past, past)
	if err := l.AddActivity(ctx, "", "2026-01-02", "read", "", "", 60, 0); err != nil {
		t.Fatal(err)
	}
	if fi, err := os.Stat(old); err != nil || !fi.ModTime().Equal(past) {
		t.Fatalf("a 2026 report rewrote 2025.json: %v", err)
	}
	var f struct{ Rows []store.ActivityRow }
	b, _ := os.ReadFile(filepath.Join(l.Root, l.ActivityDir(), "2026.json"))
	if json.Unmarshal(b, &f) != nil || len(f.Rows) != 2 {
		t.Fatalf("2026.json rows = %+v", f.Rows)
	}

	// Reindex restores every year and the single file earlier versions wrote.
	vault.WriteJSON(l.Abs(l.ActivityDir()+".json"), map[string]any{"rows": []store.ActivityRow{{Day: "2024-05-01", Kind: "ask", Count: 3}}})
	st.DB.Exec(`DELETE FROM activity`)
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if rows, _ := st.ActivityRows(ctx); len(rows) != 4 {
		t.Fatalf("rows after reindex = %+v", rows)
	}
}

func TestActivityReindexSkipsInvalidRows(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	vault.WriteJSON(l.Abs(l.ActivityDir()+".json"), map[string]any{"rows": []store.ActivityRow{
		{Day: "2026-10-13", Kind: "watch", Seconds: 300},
		{Day: "2026-02-30", Kind: "watch", Seconds: 300},
		{Day: "0001-01-01", Kind: "read", Seconds: 60},
		{Day: "2026-10-13", Kind: "nap", Seconds: 60},
		{Day: "2026-10-13", Kind: "read", Seconds: -100},
	}})
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	rows, _ := st.ActivityRows(ctx)
	if len(rows) != 1 || rows[0].Seconds != 300 {
		t.Fatalf("rows = %+v", rows)
	}
	if _, err := st.ActivityStreak(ctx, time.Now()); err != nil {
		t.Fatalf("streak after reindex: %v", err)
	}
}

func TestActivityReindexKeepsTheDayCap(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	var rows []store.ActivityRow
	for i := range store.MaxDayBuckets + 20 {
		rows = append(rows, store.ActivityRow{Day: "2026-10-13", Kind: "read", CourseID: fmt.Sprintf("c%03d", i), Seconds: int64(i + 1)})
	}
	os.MkdirAll(filepath.Join(l.Root, l.ActivityDir()), 0o755)
	vault.WriteJSON(filepath.Join(l.Root, l.ActivityDir(), "2026.json"), map[string]any{"rows": rows})
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	got, _ := st.ActivityRows(ctx)
	if len(got) != store.MaxDayBuckets {
		t.Fatalf("restored %d buckets", len(got))
	}
	for _, r := range got {
		if r.Seconds <= 20 {
			t.Fatalf("kept a small bucket %+v over larger ones", r)
		}
	}
}

func TestActivityRefusesASymlinkedDirectory(t *testing.T) {
	ctx := context.Background()
	l, _ := openLib(t)
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(l.Root, l.ActivityDir())); err != nil {
		t.Fatal(err)
	}
	if err := l.AddActivity(ctx, "", "2026-10-13", "read", "", "", 60, 0); err == nil {
		t.Fatal("a symlinked activity directory was written through")
	}
	if ents, _ := os.ReadDir(outside); len(ents) != 0 {
		t.Fatalf("wrote outside the library: %v", ents)
	}
	target := filepath.Join(outside, "2026.json")
	if err := os.WriteFile(target, []byte(`{"rows":[{"day":"2026-10-13","kind":"read","seconds":60}]}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if n, err := l.Reindex(ctx); err != nil || n != 0 {
		t.Fatalf("reindex imported a snapshot through the linked directory: %d, %v", n, err)
	}
	os.Remove(filepath.Join(l.Root, l.ActivityDir()))
	os.Mkdir(filepath.Join(l.Root, l.ActivityDir()), 0o755)
	os.WriteFile(target, []byte("{}"), 0o644)
	os.Symlink(target, filepath.Join(l.Root, l.ActivityDir(), "2026.json"))
	if err := l.AddActivity(ctx, "", "2026-10-13", "read", "", "", 60, 0); err == nil {
		t.Fatal("a symlinked year file was written through")
	}
	if b, _ := os.ReadFile(target); string(b) != "{}" {
		t.Fatalf("outside file changed: %s", b)
	}
}

func TestActivityCommitFailureRestoresYearAndAllowsRetry(t *testing.T) {
	l, st := openLib(t)
	ctx := context.Background()
	add := func(id string, seconds int64) error {
		return l.AddActivity(ctx, id, "2026-10-13", "watch", "", "", seconds, 0)
	}
	if err := add("first", 120); err != nil {
		t.Fatal(err)
	}
	path := l.Abs(l.ActivityDir() + "/2026.json")
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	allowCommit := rejectMirrorCommit(t, st.DB, "UPDATE ON activity")
	requireMirrorCommitFailure(t, add("second", 30))
	after, err := os.ReadFile(path)
	if err != nil || string(after) != string(before) {
		t.Fatalf("activity file changed: %q, %v", after, err)
	}
	if rows, err := st.ActivityRows(ctx); err != nil || len(rows) != 1 || rows[0].Seconds != 120 {
		t.Fatalf("unexpected committed rows: %+v, %v", rows, err)
	}
	allowCommit()
	if err := add("second", 30); err != nil {
		t.Fatal(err)
	}
	past := time.Now().Add(-time.Hour).Truncate(time.Second)
	if err := os.Chtimes(path, past, past); err != nil {
		t.Fatal(err)
	}
	if err := add("second", 30); err != nil {
		t.Fatal(err)
	}
	if info, err := os.Stat(path); err != nil || !info.ModTime().Equal(past) {
		t.Fatalf("a duplicate report rewrote its year file: %v", err)
	}
	if rows, err := st.ActivityRows(ctx); err != nil || len(rows) != 1 || rows[0].Seconds != 150 {
		t.Fatalf("retry was lost or counted twice: %+v, %v", rows, err)
	}
}
