package courses

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"slices"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func (l *Service) QuizOperationCreated(ctx context.Context, operation string) (bool, error) {
	op, err := vault.NewCreationOperation("quiz", operation)
	if err != nil {
		return false, err
	}
	id, err := l.creationTarget(ctx, op, l.checkVacantQuizOperation)
	if err != nil || id == "" {
		return false, err
	}
	_, err = l.quizCreationItem(ctx, id)
	return err == nil, err
}

// SaveQuizOperation publishes a stable quiz and its receipt in the same
// mirror transaction. Duplicate requests return the existing set and attempts.
func (l *Service) SaveQuizOperation(ctx context.Context, operation string, q store.Quiz) (store.Quiz, bool, error) {
	var result store.Quiz
	op, err := vault.NewCreationOperation("quiz", operation)
	id := op.ID
	if err != nil || q.Source != "agent" {
		return result, false, canvas.ErrStudyInvalid
	}
	if err = l.prepareQuiz(ctx, &q); err != nil {
		return result, false, err
	}
	receipt, err := op.Receipt(store.Quiz{
		CanvasID: q.CanvasID, Source: q.Source, Title: q.Title, CourseID: q.CourseID, LectureID: q.LectureID,
		Difficulty: q.Difficulty, Questions: q.Questions,
	})
	if err != nil {
		return result, false, err
	}
	replay := func(saved vault.CreationReceipt) (store.Quiz, error) {
		return l.quizCreationItem(ctx, saved.EntityID)
	}
	return applyCreation(ctx, l, op, receipt, replay, func(root *os.Root) (store.Quiz, error) {
		if err := l.checkVacantQuizOperation(ctx, root, id); err != nil {
			return store.Quiz{}, err
		}
		q.ID, q.CreatedAt = id, time.Now().Unix()
		m := l.BeginMirror()
		err := l.Store.PutQuizMirrored(ctx, m.Token(), q, func(saved store.Quiz, attempts []store.QuizAttempt) error {
			if err := m.writeJSON(l.QuizFile(saved), quizSnapshot(saved, attempts), true); err != nil {
				return err
			}
			return m.writeJSON(op.Path(), receipt, true)
		})
		m.Finish(ctx, err)
		if err != nil {
			return store.Quiz{}, err
		}
		return l.Store.Quiz(ctx, id)
	})
}

func (l *Service) quizCreationItem(ctx context.Context, id string) (store.Quiz, error) {
	saved, err := l.Store.Quiz(ctx, id)
	if errors.Is(err, sql.ErrNoRows) {
		err = vault.ErrCreationUnavailable
	}
	return saved, err
}

func (l *Service) checkVacantQuizOperation(ctx context.Context, root *os.Root, id string) error {
	for _, s := range l.Native.Snapshot().Spaces {
		if _, err := root.Lstat(s.Dir() + "/" + quizDir + "/" + id + ".json"); err == nil {
			return vault.ErrCreationIncomplete
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	if _, err := l.Store.Quiz(ctx, id); err == nil {
		return vault.ErrCreationIncomplete
	} else if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	return nil
}

// UndoDeskQuiz removes only the quiz created by this operation. The study
// lock protects practice references and the mirror lock serializes attempts.
func (l *Service) UndoDeskQuiz(ctx context.Context, operation, id string) (bool, error) {
	op, e := vault.NewCreationOperation("quiz", operation)
	if e != nil || op.ID != id {
		return false, canvas.ErrStudyInvalid
	}
	l.Entities.Lock()
	defer l.Entities.Unlock()
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if e = l.RecoverMirrors(ctx); e != nil {
		return false, e
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return false, e
	}
	defer root.Close()
	saved, e := op.Read(ctx, root)
	if e != nil {
		return false, e
	}
	q, e := l.Store.Quiz(ctx, id)
	if errors.Is(e, sql.ErrNoRows) {
		return true, nil
	}
	if e != nil {
		return false, e
	}
	expected, e := op.Receipt(store.Quiz{CanvasID: q.CanvasID, Source: q.Source, Title: q.Title, CourseID: q.CourseID, LectureID: q.LectureID, Difficulty: q.Difficulty, Questions: q.Questions})
	if e != nil {
		return false, e
	}
	if expected.Request != saved.Request || q.Attempts != 0 {
		return false, nil
	}
	ids, e := l.CanvasIDs(ctx, "")
	if e != nil {
		return false, e
	}
	for _, canvas := range ids {
		ref, e := l.CanvasRefLocked(ctx, root, canvas)
		if e != nil {
			return false, e
		}
		exists, e := board.HasCanvas(root, ref.Dir)
		if e != nil {
			return false, e
		}
		if !exists {
			continue
		}
		d, e := board.ReadStudy(root, ref.Dir)
		if e != nil {
			return false, e
		}
		if slices.ContainsFunc(d.Objects, func(o board.StudyObject) bool { return o.Type == "practice" && o.DocumentID == id }) {
			return false, nil
		}
	}
	// Keep a recovery copy. The conditional SQL deletion never touches attempts.
	m := l.BeginMirror()
	e = l.Store.RemoveUnansweredQuiz(ctx, m.Token(), id, func() error {
		if e := m.writeJSON(".desk-actions/"+id+".quiz-backup", quizSnapshot(q, nil), true); e != nil {
			return e
		}
		return m.PublishJSON(l.QuizFile(q), nil)
	})
	m.Finish(ctx, e)
	if errors.Is(e, sql.ErrNoRows) {
		return false, nil
	}
	return e == nil, e
}
