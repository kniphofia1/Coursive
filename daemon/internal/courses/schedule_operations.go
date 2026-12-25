package courses

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// ScheduleOperationResult identifies the row selected when the card settled.
type ScheduleOperationResult struct {
	ID        string
	Duplicate bool
	Created   bool
}

// The receipt hashes the caller's request independently of derived schedule
// fields and of later changes to the indexed row schema.
type scheduleOperationRequest struct {
	Kind, Title, Detail, DueDate, DueTime, CourseID, LectureID, Quote string
	TMs                                                               int64
}

func (l *Service) ScheduleOperationTarget(ctx context.Context, key string) (string, error) {
	op, err := vault.NewCreationOperation("schedule", key)
	if err != nil {
		return "", err
	}
	return l.creationTarget(ctx, op, l.checkVacantScheduleOperation)
}

// SaveScheduleOperation records the row created or matched for the card. A
// replay returns that ID even if the row was later edited or removed.
func (l *Service) SaveScheduleOperation(ctx context.Context, key string, input store.ScheduleItem, courseID string, external []store.ScheduleItem) (ScheduleOperationResult, error) {
	return l.saveScheduleOperation(ctx, key, input, courseID, external, false)
}

// SaveDeskScheduleOperation also records the exact row that the owner can undo.
func (l *Service) SaveDeskScheduleOperation(ctx context.Context, key string, input store.ScheduleItem, courseID string, external []store.ScheduleItem) (ScheduleOperationResult, error) {
	return l.saveScheduleOperation(ctx, key, input, courseID, external, true)
}

func (l *Service) saveScheduleOperation(ctx context.Context, key string, input store.ScheduleItem, courseID string, external []store.ScheduleItem, reversible bool) (ScheduleOperationResult, error) {
	op, err := vault.NewCreationOperation("schedule", key)
	if err != nil || input.Source != "agent" || input.ID != "" {
		return ScheduleOperationResult{}, canvas.ErrStudyInvalid
	}
	receipt, err := op.Receipt(scheduleOperationRequest{
		Kind: input.Kind, Title: input.Title, Detail: input.Detail, DueDate: input.DueDate, DueTime: input.DueTime,
		CourseID: input.CourseID, LectureID: input.LectureID, Quote: input.Quote, TMs: input.TMs,
	})
	if err != nil {
		return ScheduleOperationResult{}, err
	}
	replay := func(saved vault.CreationReceipt) (ScheduleOperationResult, error) {
		if saved.MatchedID != "" {
			return ScheduleOperationResult{ID: saved.MatchedID, Duplicate: true}, nil
		}
		return ScheduleOperationResult{ID: op.ID}, nil
	}
	result, published, err := applyCreation(ctx, l, op, receipt, replay, func(root *os.Root) (ScheduleOperationResult, error) {
		if err := l.checkVacantScheduleOperation(ctx, root, op.ID); err != nil {
			return ScheduleOperationResult{}, err
		}
		input.ID, input.CourseID = op.ID, courseID
		row, duplicate, err := l.createScheduleLocked(ctx, input, external, &receipt, reversible)
		return ScheduleOperationResult{ID: row.ID, Duplicate: duplicate}, err
	})
	result.Created = published && !result.Duplicate
	return result, err
}

func (l *Service) checkVacantScheduleOperation(ctx context.Context, root *os.Root, id string) error {
	if _, err := l.Store.ScheduleItem(ctx, id); err == nil {
		return vault.ErrCreationIncomplete
	} else if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	g, err := spaces.Open(root)
	if err != nil {
		return err
	}
	for _, s := range g.Spaces {
		for _, raw := range s.Schedule {
			var item store.ScheduleItem
			if err := json.Unmarshal(raw, &item); err != nil {
				return err
			}
			if item.ID == id {
				return vault.ErrCreationIncomplete
			}
		}
	}
	return nil
}

// UndoDeskScheduleOperation reads only a creation receipt issued for a reviewed
// addition. The mirror transaction rechecks the row before removing it.
func (l *Service) UndoDeskScheduleOperation(ctx context.Context, key string) (string, error) {
	op, err := vault.NewCreationOperation("schedule", key)
	if err != nil {
		return "", err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return "", err
	}
	defer root.Close()
	saved, err := op.Read(ctx, root)
	if err != nil {
		return "", err
	}
	if saved.MatchedID != "" || len(saved.ScheduleHash) != 64 {
		return "", canvas.ErrStudyConflict
	}
	row, err := l.Store.ScheduleItem(ctx, op.ID)
	if errors.Is(err, sql.ErrNoRows) {
		return op.ID, nil
	}
	if err != nil {
		return "", err
	}
	if scheduleRowHash(row) != saved.ScheduleHash {
		return "", canvas.ErrStudyConflict
	}
	err = l.DeleteScheduleItem(ctx, op.ID, &row)
	if errors.Is(err, store.ErrScheduleChanged) {
		return "", canvas.ErrStudyConflict
	}
	if errors.Is(err, sql.ErrNoRows) {
		return op.ID, nil
	}
	return op.ID, err
}

func scheduleRowHash(row store.ScheduleItem) string {
	row.CourseTitle, row.Lecture, row.URL = "", "", ""
	b, _ := json.Marshal(row)
	return vault.MaterialHash(b)
}
