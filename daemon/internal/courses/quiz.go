package courses

import (
	"context"
	"database/sql"
	"errors"
	"io/fs"
	"os"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

const quizDir = "quizzes"

func (l *Service) QuizFile(q store.Quiz) string {
	g := l.Native.Snapshot()
	s, ok := g.Course(q.CourseID)
	if !ok {
		if b, bound := g.Canvases[q.CanvasID]; bound {
			s = g.Spaces[b.SpaceID]
		} else {
			s = g.Personal()
		}
	}
	return s.Dir() + "/" + quizDir + "/" + q.ID + ".json"
}

// SaveQuiz validates and stores a new set; the course comes from the lecture.
func (l *Service) SaveQuiz(ctx context.Context, q store.Quiz) (store.Quiz, error) {
	if err := l.prepareQuiz(ctx, &q); err != nil {
		return q, err
	}
	q.ID, q.CreatedAt = canvas.NewID(), time.Now().Unix()
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return q, err
	}
	m := l.BeginMirror()
	err := l.Store.PutQuizMirrored(ctx, m.Token(), q, l.QuizMirror(m))
	m.Finish(ctx, err)
	if err != nil {
		return q, err
	}
	return l.Store.Quiz(ctx, q.ID)
}

func (l *Service) prepareQuiz(ctx context.Context, q *store.Quiz) error {
	if err := store.ValidateQuiz(q); err != nil {
		return err
	}
	if q.LectureID != "" {
		lec, err := l.Store.Lecture(ctx, q.LectureID)
		if errors.Is(err, sql.ErrNoRows) {
			return store.QuizError("lecture_id 不存在")
		} else if err != nil {
			return err
		}
		q.CourseID = lec.CourseID
	}
	return nil
}

// AddQuizAttempt grades and records a finished attempt.
func (l *Service) AddQuizAttempt(ctx context.Context, quizID string, startedAt int64, answers []int) (store.QuizAttempt, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return store.QuizAttempt{}, err
	}
	q, err := l.Store.Quiz(ctx, quizID)
	if err != nil {
		return store.QuizAttempt{}, err
	}
	correct, err := store.Grade(q, answers)
	if err != nil {
		return store.QuizAttempt{}, err
	}
	now := time.Now().Unix()
	if startedAt <= 0 || startedAt > now {
		startedAt = now
	}
	a := store.QuizAttempt{ID: canvas.NewID(), QuizID: quizID, StartedAt: startedAt, FinishedAt: now, Answers: answers, Correct: correct, Total: len(answers)}
	m := l.BeginMirror()
	err = l.Store.PutQuizAttemptMirrored(ctx, m.Token(), q, a, l.QuizMirror(m))
	m.Finish(ctx, err)
	return a, err
}

// DeleteQuiz deletes the set, its attempts and its file copy together: if
// the file cannot be removed nothing is deleted (reindex would bring the set
// back), and if the index then does not commit the file is restored (see
// mirror.go).
func (l *Service) DeleteQuiz(ctx context.Context, id string) error {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return err
	}
	q, err := l.Store.Quiz(ctx, id)
	if err != nil {
		return err
	}
	m := l.BeginMirror()
	err = l.Store.DeleteQuizMirrored(ctx, m.Token(), id, func() error { return m.PublishJSON(l.QuizFile(q), nil) })
	m.Finish(ctx, err)
	return err
}

// quizMirror writes quizzes/<id>.json with the set and its attempts as part
// of m.
func (l *Service) QuizMirror(m *MirrorTx) store.QuizMirror {
	return func(q store.Quiz, attempts []store.QuizAttempt) error {
		return m.PublishJSON(l.QuizFile(q), quizSnapshot(q, attempts))
	}
}

func quizSnapshot(q store.Quiz, attempts []store.QuizAttempt) map[string]any {
	q.Best, q.Last, q.LectureTitle = nil, nil, ""
	q.Count, q.Attempts = len(q.Questions), len(attempts)
	return map[string]any{"schema": "coursive/quiz@1", "quiz": q, "attempts": attempts}
}

func (l *Service) reindexQuizzes(ctx context.Context) int {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return 0
	}
	defer root.Close()
	count := 0
	for _, s := range l.Native.Snapshot().Spaces {
		count += l.reindexQuizDir(ctx, root, s.Dir()+"/"+quizDir)
	}
	return count
}

func (l *Service) reindexQuizDir(ctx context.Context, root *os.Root, dir string) int {
	if err := canvas.CheckedLibraryDir(root, dir, false); err != nil {
		return 0
	}
	files, err := fs.ReadDir(root.FS(), dir)
	if err != nil {
		return 0
	}
	n := 0
	for _, entry := range files {
		if ctx.Err() != nil {
			break
		}
		id, isJSON := strings.CutSuffix(entry.Name(), ".json")
		if !isJSON || id == "" || !entry.Type().IsRegular() {
			continue
		}
		if l.restoreQuizFile(ctx, root, dir+"/"+entry.Name(), id) == nil {
			n++
		}
	}
	return n
}

func (l *Service) restoreQuizFile(ctx context.Context, root *os.Root, file, id string) error {
	var f struct {
		Quiz     store.Quiz          `json:"quiz"`
		Attempts []store.QuizAttempt `json:"attempts"`
	}
	if _, err := readLibraryManifest(ctx, root, file, &f); err != nil {
		return err
	}
	if f.Quiz.ID != id || store.ValidateQuiz(&f.Quiz) != nil {
		return canvas.ErrStudyInvalid
	}
	// Only attempts that belong to this set and grade to their stored
	// score; they replace whatever the index held for the set.
	var attempts []store.QuizAttempt
	for _, a := range f.Attempts {
		if store.CheckAttempt(f.Quiz, a) == nil {
			attempts = append(attempts, a)
		}
	}
	return l.Store.RestoreQuiz(ctx, f.Quiz, attempts)
}
