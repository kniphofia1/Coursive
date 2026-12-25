package library

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func TestQuizMirrorSurvivesReindex(t *testing.T) {
	ctx := context.Background()
	root := filepath.Join(t.TempDir(), "Coursive [OS]")
	if err := os.Mkdir(root, 0o700); err != nil {
		t.Fatal(err)
	}
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	l, err := Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	in := store.Quiz{Title: "自测", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}, Answer: 0},
	}}
	if _, err := l.SaveQuiz(ctx, store.Quiz{Title: "x", LectureID: "missing", Questions: in.Questions}); err == nil {
		t.Fatal("unknown lecture accepted")
	}
	q, err := l.SaveQuiz(ctx, in)
	if err != nil {
		t.Fatal(err)
	}
	a, err := l.AddQuizAttempt(ctx, q.ID, 0, []int{0})
	if err != nil || a.Correct != 1 {
		t.Fatalf("attempt = %+v, %v", a, err)
	}

	st.DB.Exec(`DELETE FROM quizzes`)
	st.DB.Exec(`DELETE FROM quiz_attempts`)
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	got, err := st.Quiz(ctx, q.ID)
	if err != nil || got.Title != "自测" || got.Attempts != 1 || got.Best.Correct != 1 {
		t.Fatalf("after reindex: %+v, %v", got, err)
	}

	if err := l.DeleteQuiz(ctx, q.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(l.Abs(l.QuizFile(q))); !os.IsNotExist(err) {
		t.Fatal("mirror kept after delete")
	}
}

func TestQuizReindexIgnoresSymlinkOutsideLibrary(t *testing.T) {
	l, st := openLib(t)
	ctx := t.Context()
	quiz, err := l.SaveQuiz(ctx, store.Quiz{Title: "本地练习", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}, Answer: 0},
	}})
	if err != nil {
		t.Fatal(err)
	}
	foreign := quiz
	foreign.ID = "outside"
	document, err := json.Marshal(map[string]any{"quiz": foreign})
	if err != nil {
		t.Fatal(err)
	}
	outside := filepath.Join(t.TempDir(), "outside.json")
	if err := os.WriteFile(outside, document, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, l.Abs(l.QuizFile(foreign))); err != nil {
		t.Skipf("cannot create symlink for fixture: %v", err)
	}
	if _, err := st.DB.Exec(`DELETE FROM quizzes`); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := st.Quiz(ctx, quiz.ID); err != nil {
		t.Fatalf("regular quiz did not survive rebuild: %v", err)
	}
	if _, err := st.Quiz(ctx, foreign.ID); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("quiz outside library was adopted: %v", err)
	}
}

func TestQuizDeleteKeepsSetWhenMirrorStays(t *testing.T) {
	ctx := context.Background()
	l, _ := openLib(t)
	q, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}, Answer: 0},
	}})
	if err != nil {
		t.Fatal(err)
	}
	// A non-empty directory in place of the mirror cannot be removed.
	p := l.Abs(l.QuizFile(q))
	os.Remove(p)
	os.MkdirAll(filepath.Join(p, "x"), 0o755)
	if err := l.DeleteQuiz(ctx, q.ID); err == nil {
		t.Fatal("delete reported success with the mirror left on disk")
	}
	if _, err := l.Store.Quiz(ctx, q.ID); err != nil {
		t.Fatalf("set dropped from the index: %v", err)
	}
}

func TestQuizReindexSkipsBadAttempts(t *testing.T) {
	ctx := context.Background()
	l, _ := openLib(t)
	q, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}, Answer: 0},
	}})
	if err != nil {
		t.Fatal(err)
	}
	good := store.QuizAttempt{ID: "a1", QuizID: q.ID, StartedAt: 1, FinishedAt: 2, Answers: []int{0}, Correct: 1, Total: 1}
	bad := []store.QuizAttempt{
		{ID: "b1", QuizID: "other", StartedAt: 1, FinishedAt: 2, Answers: []int{0}, Correct: 1, Total: 1},
		{ID: "b2", QuizID: q.ID, StartedAt: 1, FinishedAt: 2, Answers: []int{0, 1}, Correct: 1, Total: 2},
		{ID: "b3", QuizID: q.ID, StartedAt: 1, FinishedAt: 2, Answers: []int{5}, Correct: 0, Total: 1},
		{ID: "b4", QuizID: q.ID, StartedAt: 1, FinishedAt: 2, Answers: []int{1}, Correct: 1, Total: 1},
		{ID: "", QuizID: q.ID, StartedAt: 1, FinishedAt: 2, Answers: []int{0}, Correct: 1, Total: 1},
	}
	stored, _ := l.Store.Quiz(ctx, q.ID)
	stored.Best, stored.Last, stored.LectureTitle = nil, nil, ""
	vault.WriteJSON(l.Abs(l.QuizFile(q)), map[string]any{"schema": "coursive/quiz@1", "quiz": stored, "attempts": append([]store.QuizAttempt{good}, bad...)})
	l.Store.DB.Exec(`DELETE FROM quizzes`)
	l.Store.DB.Exec(`DELETE FROM quiz_attempts`)
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	got, err := l.Store.QuizAttempts(ctx, q.ID)
	if err != nil || len(got) != 1 || got[0].ID != "a1" {
		t.Fatalf("attempts after reindex = %+v, %v", got, err)
	}
}

func TestQuizNotKeptWhenMirrorFails(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	qs := []store.QuizQuestion{{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}, Answer: 0}}
	// A file where the quizzes folder goes makes the mirror fail.
	os.WriteFile(l.Abs(l.Native.Snapshot().Personal().Dir()+"/quizzes"), []byte("x"), 0o644)
	if _, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: qs}); err == nil {
		t.Fatal("save reported success without its file")
	}
	if list, _ := st.Quizzes(ctx, "", ""); len(list) != 0 {
		t.Fatalf("set kept without its file: %+v", list)
	}
	os.Remove(l.Abs(l.Native.Snapshot().Personal().Dir() + "/quizzes"))

	q, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: qs})
	if err != nil {
		t.Fatal(err)
	}
	// An unreadable mirror (a directory) makes the attempt's rewrite fail.
	p := l.Abs(l.QuizFile(q))
	os.Remove(p)
	os.MkdirAll(filepath.Join(p, "x"), 0o755)
	if _, err := l.AddQuizAttempt(ctx, q.ID, 0, []int{0}); err == nil {
		t.Fatal("attempt reported success without its file")
	}
	if a, _ := st.QuizAttempts(ctx, q.ID); len(a) != 0 {
		t.Fatalf("attempt kept without its file: %+v", a)
	}
}

func TestQuizAttemptAfterDeleteKeepsItDeleted(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	q, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}, Answer: 0},
	}})
	if err != nil {
		t.Fatal(err)
	}
	full, _ := st.Quiz(ctx, q.ID) // read before a concurrent delete commits
	if err := l.DeleteQuiz(ctx, q.ID); err != nil {
		t.Fatal(err)
	}
	m := l.BeginMirror()
	a := store.QuizAttempt{ID: canvas.NewID(), QuizID: q.ID, StartedAt: 1, FinishedAt: 2, Answers: []int{0}, Correct: 1, Total: 1}
	err = st.PutQuizAttemptMirrored(ctx, m.Token(), full, a, l.QuizMirror(m))
	m.Finish(ctx, err)
	if !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("attempt on a deleted set: %v", err)
	}
	if _, err := os.Stat(l.Abs(l.QuizFile(q))); !os.IsNotExist(err) {
		t.Fatal("deleted set's file written back")
	}
	var n int
	st.DB.QueryRow(`SELECT count(*) FROM quiz_attempts`).Scan(&n)
	if n != 0 {
		t.Fatalf("%d orphan attempt(s)", n)
	}
}

func TestQuizReindexReplacesAttempts(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	q, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}, Answer: 0},
	}})
	if err != nil {
		t.Fatal(err)
	}
	keep, _ := l.AddQuizAttempt(ctx, q.ID, 0, []int{0})
	if _, err := l.AddQuizAttempt(ctx, q.ID, 0, []int{1}); err != nil {
		t.Fatal(err)
	}
	// The file is edited to hold only the first attempt.
	full, _ := st.Quiz(ctx, q.ID)
	full.Best, full.Last, full.LectureTitle = nil, nil, ""
	vault.WriteJSON(l.Abs(l.QuizFile(q)), map[string]any{"quiz": full, "attempts": []store.QuizAttempt{keep}})
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	got, _ := st.Quiz(ctx, q.ID)
	if got.Attempts != 1 || got.Best.Correct != 1 {
		t.Fatalf("after reindex: attempts %d, best %+v", got.Attempts, got.Best)
	}
}

func TestQuizDeleteInterruptedIsRestored(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	q, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}, Answer: 0},
	}})
	if err != nil {
		t.Fatal(err)
	}
	before, _ := os.ReadFile(l.Abs(l.QuizFile(q)))
	m := l.BeginMirror()
	if err := m.PublishJSON(l.QuizFile(q), nil); err != nil { // crash before the delete commits
		t.Fatal(err)
	}
	if _, err := Open(l.Root, st); err != nil {
		t.Fatal(err)
	}
	if after, _ := os.ReadFile(l.Abs(l.QuizFile(q))); string(after) != string(before) {
		t.Fatal("file of a set still in the index not restored")
	}
}

func TestQuizAttemptsAreCapped(t *testing.T) {
	ctx := context.Background()
	l, st := openLib(t)
	q, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}, Answer: 0},
	}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := l.AddQuizAttempt(ctx, q.ID, 0, []int{0}); err != nil {
		t.Fatal(err)
	}
	for range store.MaxAttempts + 10 {
		if _, err := l.AddQuizAttempt(ctx, q.ID, 0, []int{1}); err != nil {
			t.Fatal(err)
		}
	}
	got, err := st.Quiz(ctx, q.ID)
	if err != nil || got.Attempts != store.MaxAttempts || got.Best.Correct != 1 {
		t.Fatalf("after %d attempts: %d kept, best %+v, %v", store.MaxAttempts+11, got.Attempts, got.Best, err)
	}
	b, _ := os.ReadFile(l.Abs(l.QuizFile(q)))
	var f struct{ Attempts []store.QuizAttempt }
	if json.Unmarshal(b, &f) != nil || len(f.Attempts) != store.MaxAttempts {
		t.Fatalf("mirror holds %d attempts", len(f.Attempts))
	}
}

func TestQuizDeleteCommitFailureKeepsAttemptsAndOriginalFile(t *testing.T) {
	l, st := openLib(t)
	ctx := context.Background()
	q, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}, Answer: 0},
	}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := l.AddQuizAttempt(ctx, q.ID, 0, []int{0}); err != nil {
		t.Fatal(err)
	}
	path := l.Abs(l.QuizFile(q))
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	allowCommit := rejectMirrorCommit(t, st.DB, "DELETE ON quizzes")
	requireMirrorCommitFailure(t, l.DeleteQuiz(ctx, q.ID))
	after, err := os.ReadFile(path)
	if err != nil || string(after) != string(before) {
		t.Fatalf("quiz file changed: %q, %v", after, err)
	}
	kept, err := st.Quiz(ctx, q.ID)
	if err != nil || kept.Attempts != 1 {
		t.Fatalf("quiz or attempts lost: %+v, %v", kept, err)
	}
	allowCommit()
	if err := l.DeleteQuiz(ctx, q.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := st.Quiz(ctx, q.ID); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("quiz remains indexed: %v", err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("quiz file remains: %v", err)
	}
}

func TestQuizDeleteWithMissingFileClearsIndexAndMarker(t *testing.T) {
	l, st := openLib(t)
	ctx := context.Background()
	q, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(l.Abs(l.QuizFile(q))); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(l.Abs(l.Native.Snapshot().Personal().Dir() + "/quizzes")); err != nil {
		t.Fatal(err)
	}
	if err := l.DeleteQuiz(ctx, q.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := st.Quiz(ctx, q.ID); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("quiz remains indexed: %v", err)
	}
	var markers int
	if err := st.DB.QueryRow("SELECT COUNT(*) FROM mirror_commits").Scan(&markers); err != nil || markers != 0 || journals(t, l) != 0 {
		t.Fatalf("delete left %d markers or pending journals: %v", markers, err)
	}
}

func TestQuizPublicationRefusesLinkedFolder(t *testing.T) {
	l, st := openLib(t)
	external := t.TempDir()
	if err := os.Symlink(external, l.Abs(l.Native.Snapshot().Personal().Dir()+"/quizzes")); err != nil {
		t.Skipf("filesystem cannot create a directory link: %v", err)
	}
	ctx := context.Background()
	if _, err := l.SaveQuiz(ctx, store.Quiz{Title: "自测", Questions: []store.QuizQuestion{
		{Stem: "1+1=?", Options: []store.QuizOption{{Text: "2"}, {Text: "3"}}},
	}}); err == nil {
		t.Fatal("quiz save accepted a linked folder")
	}
	if items, err := st.Quizzes(ctx, "", ""); err != nil || len(items) != 0 {
		t.Fatalf("quiz remains indexed: %+v, %v", items, err)
	}
	if files, err := os.ReadDir(external); err != nil || len(files) != 0 {
		t.Fatalf("quiz was written to the linked folder: %v, %v", files, err)
	}
}

func TestQuizOperationReceiptRollsBackAndSurvivesDeletion(t *testing.T) {
	l, st := openLib(t)
	ctx := t.Context()
	const operation = "quizcard123"
	in := store.Quiz{Title: "操作系统练习", Source: "agent", Questions: []store.QuizQuestion{
		{Stem: "示例？", Ref: "coursive://lecture/one?t=0", Options: []store.QuizOption{{Text: "对", Rationale: "成立"}, {Text: "错", Rationale: "不成立"}}, Answer: 0},
	}}
	op, err := vault.NewCreationOperation("quiz", operation)
	id := op.ID
	if err != nil {
		t.Fatal(err)
	}
	allowCommit := rejectMirrorCommit(t, st.DB, "INSERT ON quizzes")
	_, _, err = l.SaveQuizOperation(ctx, operation, in)
	requireMirrorCommitFailure(t, err)
	for _, rel := range []string{l.QuizFile(store.Quiz{ID: id}), op.Path()} {
		if _, err := os.Stat(l.Abs(rel)); !os.IsNotExist(err) {
			t.Fatalf("rejected commit left %s: %v", rel, err)
		}
	}
	allowCommit()
	q, created, err := l.SaveQuizOperation(ctx, operation, in)
	if err != nil || !created || q.ID != id {
		t.Fatalf("create: %+v %t %v", q, created, err)
	}
	if _, err := l.AddQuizAttempt(ctx, id, 0, []int{0}); err != nil {
		t.Fatal(err)
	}
	if _, err := st.DB.Exec(`DELETE FROM quizzes`); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	replayed, created, err := l.SaveQuizOperation(ctx, operation, in)
	if err != nil || created || replayed.ID != id || replayed.Attempts != 1 {
		t.Fatalf("retry after reindex did not reuse quiz: %+v %t %v", replayed, created, err)
	}
	changed := in
	changed.Title = "另一套题"
	if _, _, err := l.SaveQuizOperation(ctx, operation, changed); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatalf("changed payload reused identity: %v", err)
	}
	if err := l.DeleteQuiz(ctx, id); err != nil {
		t.Fatal(err)
	}
	if available, err := l.QuizOperationCreated(ctx, operation); !errors.Is(err, vault.ErrCreationUnavailable) || available {
		t.Fatalf("deleted quiz reported available: %t %v", available, err)
	}
	if _, _, err := l.SaveQuizOperation(ctx, operation, in); !errors.Is(err, vault.ErrCreationUnavailable) {
		t.Fatalf("deleted quiz retried: %v", err)
	}
	if _, err := st.Quiz(ctx, id); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("deleted quiz returned: %v", err)
	}
}
