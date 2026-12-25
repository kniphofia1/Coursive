package library

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestMirrorFileBytesDistinguishesMissingEmptyAndOccupied(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	const name = "schedule.json"
	if b, err := courses.MirrorFileBytes(root, name); b != nil || err != nil {
		t.Fatalf("missing image = %v, %v", b, err)
	}
	if err := root.WriteFile(name, []byte{}, 0o600); err != nil {
		t.Fatal(err)
	}
	if b, err := courses.MirrorFileBytes(root, name); b == nil || len(b) != 0 || err != nil {
		t.Fatalf("empty image = %#v, %v", b, err)
	}
	if err := root.Remove(name); err != nil {
		t.Fatal(err)
	}
	if err := root.Mkdir(name, 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := courses.MirrorFileBytes(root, name); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatalf("occupied image = %v", err)
	}
}

func TestMirrorJournalRejectsLinkedPaths(t *testing.T) {
	t.Run("directory", func(t *testing.T) {
		l, _ := openLib(t)
		outside := t.TempDir()
		if err := os.Symlink(outside, l.Abs(courses.JournalDir)); err != nil {
			t.Skipf("cannot create symlink for fixture: %v", err)
		}
		if err := l.AddActivity(t.Context(), "report", "2026-10-13", "read", "", "", 60, 0); !errors.Is(err, canvas.ErrStudyInvalid) {
			t.Fatalf("activity used a linked journal directory: %v", err)
		}
		if entries, err := os.ReadDir(outside); err != nil || len(entries) != 0 {
			t.Fatalf("outside directory changed: %v, %v", entries, err)
		}
	})
	t.Run("file", func(t *testing.T) {
		l, _ := openLib(t)
		token := canvas.NewID()
		if err := os.Mkdir(l.Abs(courses.JournalDir), 0o700); err != nil {
			t.Fatal(err)
		}
		outside := filepath.Join(t.TempDir(), token+".json")
		body, err := json.Marshal(courses.Journal{Token: token})
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(outside, body, 0o600); err != nil {
			t.Fatal(err)
		}
		link := l.journalPath(token)
		if err := os.Symlink(outside, link); err != nil {
			t.Skipf("cannot create symlink for fixture: %v", err)
		}
		if _, err := l.Reindex(t.Context()); !errors.Is(err, canvas.ErrStudyInvalid) {
			t.Fatalf("reindex used a linked journal: %v", err)
		}
		if target, err := os.Readlink(link); err != nil || target != outside {
			t.Fatalf("linked journal changed: %q, %v", target, err)
		}
		if got, err := os.ReadFile(outside); err != nil || string(got) != string(body) {
			t.Fatalf("outside journal changed: %q, %v", got, err)
		}
	})
}

// pendingActivity starts a mirrored write of activity.json and stops before
// the index commits, as a crash would.
func pendingActivity(t *testing.T, l *Library, seconds int64) *courses.MirrorTx {
	t.Helper()
	m := l.BeginMirror()
	if err := m.PublishJSON(l.ActivityDir()+".json", map[string]any{"rows": []store.ActivityRow{{Day: "2026-10-13", Kind: "watch", Seconds: seconds}}}); err != nil {
		t.Fatal(err)
	}
	return m
}

func (l *Library) journalPath(token string) string {
	return filepath.Join(l.Root, courses.JournalDir, token+".json")
}

func journals(t *testing.T, l *Library) int {
	t.Helper()
	ents, _ := os.ReadDir(filepath.Join(l.Root, courses.JournalDir))
	count := 0
	for _, entry := range ents {
		if strings.HasSuffix(entry.Name(), ".json") || strings.HasSuffix(entry.Name(), ".conflict") {
			count++
		}
	}
	return count
}

func TestJournalRecoveryPrunesOnlyAbandonedPublicationTemps(t *testing.T) {
	l, _ := openLib(t)
	dir, err := l.OpenMirrorJournal(true)
	if err != nil {
		t.Fatal(err)
	}
	defer dir.Close()
	temp := ".publish-" + rand.Text() + ".tmp"
	for _, name := range []string{temp, "manual.tmp", "retained.conflict"} {
		if err := dir.WriteFile(name, []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	lease, err := courses.AcquireLibraryLease(dir, courses.JournalPublicationLease)
	if err != nil || lease == nil {
		t.Fatalf("take publication lease: %v", err)
	}
	defer lease.Close()
	if err := l.RecoverMirrors(t.Context()); err != nil {
		t.Fatal(err)
	}
	if _, err := dir.Lstat(temp); err != nil {
		t.Fatalf("active publication was removed: %v", err)
	}
	if err := lease.Close(); err != nil {
		t.Fatal(err)
	}
	if err := l.RecoverMirrors(t.Context()); err != nil {
		t.Fatal(err)
	}
	if _, err := dir.Lstat(temp); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("abandoned publication remained: %v", err)
	}
	for _, name := range []string{"manual.tmp", "retained.conflict"} {
		if data, err := dir.ReadFile(name); err != nil || string(data) != "fixture" {
			t.Fatalf("recovery changed %s: %q %v", name, data, err)
		}
	}
}

func TestMirrorFailedCommitRestoresFile(t *testing.T) {
	ctx := context.Background()
	l, _ := openLib(t)
	path := filepath.Join(l.Root, l.ActivityDir()+".json")
	if err := l.AddActivity(ctx, "", "2026-10-13", "watch", "", "", 300, 0); err != nil {
		t.Fatal(err)
	}
	before, _ := os.ReadFile(path)
	m := pendingActivity(t, l, 999)
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	m.Finish(canceled, context.Canceled) // publication happened, but its token never committed
	if after, _ := os.ReadFile(path); string(after) != string(before) {
		t.Fatalf("previous file not restored:\n%s", after)
	}
	if n := journals(t, l); n != 0 {
		t.Fatalf("%d journal(s) left", n)
	}
}

func TestMirrorRecoveryAfterCrash(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	path := filepath.Join(l.Root, l.ActivityDir()+".json")
	if err := l.AddActivity(ctx, "", "2026-10-13", "watch", "", "", 300, 0); err != nil {
		t.Fatal(err)
	}
	before, _ := os.ReadFile(path)

	// Crash before the commit: reopening restores the previous file.
	pendingActivity(t, l, 999)
	if _, err := Open(l.Root, st); err != nil {
		t.Fatal(err)
	}
	if after, _ := os.ReadFile(path); string(after) != string(before) {
		t.Fatalf("uncommitted file kept:\n%s", after)
	}

	// Crash after the commit: the new file stays and the token is dropped.
	m := pendingActivity(t, l, 777)
	if _, err := st.DB.Exec(`INSERT INTO mirror_commits(token, at) VALUES(?, ?)`, m.Token(), time.Now().Unix()); err != nil {
		t.Fatal(err)
	}
	committed, _ := os.ReadFile(path)
	if _, err := Open(l.Root, st); err != nil {
		t.Fatal(err)
	}
	if after, _ := os.ReadFile(path); string(after) != string(committed) {
		t.Fatalf("committed file replaced:\n%s", after)
	}
	if ok, _ := st.MirrorCommitted(ctx, m.Token()); ok || journals(t, l) != 0 {
		t.Fatalf("journal or token left after recovery")
	}
}

func TestLegacyMirrorRestoresTopLevelAndNestedFiles(t *testing.T) {
	l, _ := openLib(t)
	ctx := t.Context()
	if err := os.Mkdir(l.Abs("quizzes"), 0700); err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"schedule.json", "quizzes/new.json"} {
		if err := os.WriteFile(l.Abs(rel), []byte("uncommitted"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	m := l.BeginMirror()
	m.J.Entries = []courses.JournalEntry{{Path: "schedule.json", Existed: true, Old: []byte("previous")}, {Path: "quizzes/new.json"}}
	if err := m.Save(); err != nil {
		t.Fatal(err)
	}
	if err := l.RecoverMirrors(ctx); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(l.Abs("schedule.json")); string(data) != "previous" || err != nil {
		t.Fatalf("schedule restored as %q, %v", data, err)
	}
	if _, err := os.Stat(l.Abs("quizzes/new.json")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("uncommitted file: %v", err)
	}
}

func TestJournalPathValidation(t *testing.T) {
	for _, name := range []string{"", ".", "courses//lesson/notes.md", "courses\\lesson\\notes.md"} {
		if courses.JournalPathValid(name) {
			t.Errorf("accepted nonportable journal name %q", name)
		}
	}
	if !courses.JournalPathValid("courses/lesson/week..1.md") {
		t.Fatal("portable name containing dots rejected")
	}
}

func TestReindexIgnoresUnfinishedMirror(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	if err := l.AddActivity(ctx, "", "2026-10-13", "watch", "", "", 300, 0); err != nil {
		t.Fatal(err)
	}
	pendingActivity(t, l, 999) // left by a crash; the index never saw it
	st.DB.Exec(`DELETE FROM activity`)
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if rows, _ := st.ActivityRows(ctx); len(rows) != 1 || rows[0].Seconds != 300 {
		t.Fatalf("rows = %+v", rows)
	}
}

func TestReindexWaitsForMirroredWrites(t *testing.T) {
	ctx := context.Background()
	l, _ := openLib(t)
	l.Commits.Lock() // a write in progress
	done := make(chan struct{})
	go func() {
		l.Reindex(ctx)
		close(done)
	}()
	select {
	case <-done:
		t.Fatal("Reindex ran during a mirrored write")
	case <-time.After(50 * time.Millisecond):
	}
	l.Commits.Unlock()
	<-done
}

func TestAmbiguousMoveRetainsBothFilesAndRecoversOtherWrites(t *testing.T) {
	l, _ := openLib(t)
	ctx := context.Background()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if err := root.MkdirAll("courses/c/courseware", 0700); err != nil {
		t.Fatal(err)
	}
	if err := root.WriteFile("courses/c/courseware/old.pdf", []byte("classroom"), 0600); err != nil {
		t.Fatal(err)
	}
	m := l.BeginMirror()
	m.J.BatchID = canvas.NewID()
	if err := m.Move(root, "courses/c/courseware/old.pdf", "courses/c/courseware/new.pdf"); err != nil {
		t.Fatal(err)
	}
	if err := root.WriteFile("courses/c/courseware/old.pdf", []byte("peer edit"), 0600); err != nil {
		t.Fatal(err)
	}
	separate := l.BeginMirror()
	if err := separate.ReplaceRooted(root, "courses/c/temporary.md", nil, []byte("pending")); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		if err := l.RecoverMirrors(ctx); err != nil {
			t.Fatal(err)
		}
	}
	for name, want := range map[string]string{"courses/c/courseware/old.pdf": "peer edit", "courses/c/courseware/new.pdf": "classroom"} {
		if b, e := root.ReadFile(name); e != nil || string(b) != want {
			t.Fatalf("%s: %q %v", name, b, e)
		}
	}
	if _, err := root.Stat("courses/c/temporary.md"); !os.IsNotExist(err) {
		t.Fatal("unrelated rollback", err)
	}
	if _, err := root.Stat(courses.JournalDir + "/" + m.J.BatchID + "." + m.Token() + ".conflict"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.CommitCourseFileBatch(ctx, m.J.BatchID, false); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatal(err)
	}
}

func TestRootedRollbackAfterPartialLink(t *testing.T) {
	l, _ := openLib(t)
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	const oldName, newName = "courses/demo/original.md", "courses/demo/copy.md"
	if err := root.MkdirAll("courses/demo", 0700); err != nil {
		t.Fatal(err)
	}
	if err := root.WriteFile(oldName, []byte("before"), 0600); err != nil {
		t.Fatal(err)
	}
	m := l.BeginMirror()
	if err := m.ReplaceRooted(root, oldName, []byte("before"), []byte("updated")); err != nil {
		t.Fatal(err)
	}
	if err := m.Record(courses.JournalEntry{Path: oldName, MoveTo: newName}); err != nil {
		t.Fatal(err)
	}
	if err := root.Link(oldName, newName); err != nil {
		t.Fatal(err)
	}
	if err := l.RecoverMirrors(context.Background()); err != nil {
		t.Fatal(err)
	}
	if b, err := root.ReadFile(oldName); err != nil || string(b) != "before" {
		t.Fatal(string(b), err)
	}
	if _, err := root.Stat(newName); !os.IsNotExist(err) {
		t.Fatal("duplicate link survived", err)
	}
}

func TestRootedRollbackKeepsAnIndependentEdit(t *testing.T) {
	l, st := openLib(t)
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	const rel = "spaces/.source.md"
	if err := root.WriteFile(rel, []byte("original"), 0600); err != nil {
		t.Fatal(err)
	}
	m := l.BeginMirror()
	if err := m.ReplaceRooted(root, rel, []byte("original"), []byte("uncommitted")); err != nil {
		t.Fatal(err)
	}
	if err := root.WriteFile(rel, []byte("peer edit"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := Open(l.Root, st); err != nil {
		t.Fatal(err)
	}
	got, err := root.ReadFile(rel)
	if err != nil || string(got) != "peer edit" {
		t.Fatalf("recovery replaced peer text: %q, %v", got, err)
	}
	if _, err := root.Stat(courses.JournalDir + "/" + m.Token() + ".conflict"); err != nil {
		t.Fatal(err)
	}
}

func TestRootedRecoveryReadsEarlierJournalAndDistinguishesEmptyFiles(t *testing.T) {
	l, _ := openLib(t)
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	const rel = "spaces/.empty.md"
	if err := root.WriteFile(rel, nil, 0600); err != nil {
		t.Fatal(err)
	}
	// Pre-fingerprint journals can contain an empty pre-image with no Old field.
	old := l.BeginMirror()
	if err := old.Record(courses.JournalEntry{Path: rel, Existed: true, Rooted: true}); err != nil {
		t.Fatal(err)
	}
	if err := root.WriteFile(rel, []byte("interrupted"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := l.RecoverMirrors(context.Background()); err != nil {
		t.Fatal(err)
	}
	empty, err := root.ReadFile(rel)
	if err != nil || len(empty) != 0 {
		t.Fatalf("lost empty file: %q %v", empty, err)
	}
	m := l.BeginMirror()
	if err := m.ReplaceRooted(root, rel, empty, []byte("draft")); err != nil {
		t.Fatal(err)
	}
	if err := root.Remove(rel); err != nil {
		t.Fatal(err)
	}
	if err := l.RecoverMirrors(context.Background()); err != nil {
		t.Fatal(err)
	}
	if _, err := root.Stat(rel); !os.IsNotExist(err) {
		t.Fatalf("recreated independently deleted file: %v", err)
	}
	if _, err := root.Stat(courses.JournalDir + "/" + m.Token() + ".conflict"); err != nil {
		t.Fatal(err)
	}
}

// A deferred foreign key passes the statement and rejects the completed
// transaction after the file callback has run.
func rejectMirrorCommit(t *testing.T, db *sql.DB, trigger string) func() {
	t.Helper()
	_, err := db.Exec(`CREATE TABLE rejects_commit(id TEXT REFERENCES mirror_commits(token) DEFERRABLE INITIALLY DEFERRED);
CREATE TRIGGER reject_mirror AFTER ` + trigger + ` BEGIN INSERT INTO rejects_commit VALUES('missing'); END`)
	if err != nil {
		t.Fatal(err)
	}
	return func() {
		t.Helper()
		if _, err := db.Exec("DROP TRIGGER reject_mirror; DROP TABLE rejects_commit"); err != nil {
			t.Fatal(err)
		}
	}
}

func requireMirrorCommitFailure(t *testing.T, err error) {
	t.Helper()
	if err == nil || !strings.Contains(err.Error(), "FOREIGN KEY constraint failed") {
		t.Fatalf("expected the deferred constraint to reject commit, got %v", err)
	}
}

func TestUnsettledCommittedJournalKeepsItsOldMarker(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	m := pendingActivity(t, l, 777)
	if _, err := st.DB.Exec("INSERT INTO mirror_commits(token, at) VALUES(?, ?)", m.Token(), time.Now().Add(-8*24*time.Hour).Unix()); err != nil {
		t.Fatal(err)
	}
	path := l.Abs(l.ActivityDir() + ".json")
	committed, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	// A later write can finish while an earlier one awaits startup recovery.
	if err := l.AddActivity(ctx, "", "2026-10-14", "read", "", "", 60, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := Open(l.Root, st); err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(path)
	if err != nil || string(got) != string(committed) {
		t.Fatalf("committed file was rolled back: %q, %v", got, err)
	}
	if kept, err := st.MirrorCommitted(ctx, m.Token()); err != nil || kept || journals(t, l) != 0 {
		t.Fatalf("recovered journal or marker remains: %t, %v", kept, err)
	}
}

func TestReopeningPrunesOldOrphanMarkersAfterRecovery(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	if _, err := st.DB.Exec("INSERT INTO mirror_commits(token, at) VALUES(?, ?), (?, ?)", "old", time.Now().Add(-8*24*time.Hour).Unix(), "recent", time.Now().Unix()); err != nil {
		t.Fatal(err)
	}
	dir := l.Abs(courses.JournalDir)
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	broken := l.journalPath("unreadable")
	if err := os.WriteFile(broken, []byte("{"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := Open(l.Root, st); err != nil {
		t.Fatal(err)
	}
	if kept, err := st.MirrorCommitted(ctx, "old"); err != nil || !kept {
		t.Fatalf("pruned a marker before recovery succeeded: %t, %v", kept, err)
	}
	if err := os.Remove(broken); err != nil {
		t.Fatal(err)
	}
	if _, err := Open(l.Root, st); err != nil {
		t.Fatal(err)
	}
	for token, want := range map[string]bool{"old": false, "recent": true} {
		if kept, err := st.MirrorCommitted(ctx, token); err != nil || kept != want {
			t.Fatalf("marker %s remains=%t, want=%t, %v", token, kept, want, err)
		}
	}
}

func TestFailedJournalRemovalRetainsCommitMarker(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	const token = "committed"
	if _, err := st.DB.Exec("INSERT INTO mirror_commits(token, at) VALUES(?, ?)", token, time.Now().Unix()); err != nil {
		t.Fatal(err)
	}
	// A nonempty directory makes removal fail without filesystem-mode assumptions.
	if err := os.MkdirAll(filepath.Join(l.journalPath(token), "child"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := l.SettleMirror(ctx, courses.Journal{Token: token}, true); err == nil {
		t.Fatal("cleanup unexpectedly succeeded")
	}
	if committed, err := st.MirrorCommitted(ctx, token); err != nil || !committed {
		t.Fatalf("marker removed before its journal: %t, %v", committed, err)
	}
}

func TestLegacyJournalRecoveryFollowedByActivityPublication(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	if err := l.AddActivity(ctx, "r1", "2026-10-13", "watch", "", "", 120, 0); err != nil {
		t.Fatal(err)
	}
	rel := l.ActivityDir() + "/2026.json"
	before, err := os.ReadFile(l.Abs(rel))
	if err != nil {
		t.Fatal(err)
	}
	old := l.BeginMirror()
	if err := old.Record(courses.JournalEntry{Path: rel, Existed: true, Old: before}); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(l.Abs(rel), []byte(`{"rows":[]}`), 0600); err != nil {
		t.Fatal(err)
	}
	reopened, err := Open(l.Root, st)
	if err != nil {
		t.Fatal(err)
	}
	restored, err := os.ReadFile(l.Abs(rel))
	if err != nil || string(restored) != string(before) {
		t.Fatalf("legacy journal was not restored: %q, %v", restored, err)
	}
	if err := reopened.AddActivity(ctx, "r2", "2026-10-13", "watch", "", "", 30, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := st.DB.Exec("DELETE FROM activity"); err != nil {
		t.Fatal(err)
	}
	if _, err := reopened.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	rows, err := st.ActivityRows(ctx)
	if err != nil || len(rows) != 1 || rows[0].Seconds != 150 || journals(t, reopened) != 0 {
		t.Fatalf("activity did not survive publication and rebuild: %+v, %v", rows, err)
	}
}
