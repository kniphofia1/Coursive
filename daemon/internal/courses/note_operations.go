package courses

import (
	"context"
	"database/sql"
	"errors"
	"io/fs"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func (l *Service) NoteOperationCreated(ctx context.Context, key string) (bool, error) {
	op, err := vault.NewCreationOperation("note", key)
	if err != nil {
		return false, err
	}
	id, err := l.creationTarget(ctx, op, func(ctx context.Context, _ *os.Root, id string) error {
		return l.checkVacantNoteOperation(ctx, id)
	})
	if err != nil || id == "" {
		return false, err
	}
	_, err = l.noteCreationItem(ctx, id)
	return err == nil, err
}

// SaveNoteOperation replays a new assistant note by its confirmation card.
// Edits to existing notes continue to use their own expected body and title.
func (l *Service) SaveNoteOperation(ctx context.Context, key string, n store.Note) (store.Note, bool, error) {
	op, err := vault.NewCreationOperation("note", key)
	if err != nil || n.Source != "agent" || n.ID != "" || n.BaseBody != nil || n.BaseTitle != nil {
		return store.Note{}, false, canvas.ErrStudyInvalid
	}
	n.Title, n.Body = noteTitle(n.Title), noteBody(n.Body)
	receipt, err := op.Receipt(store.Note{
		Title: n.Title, Body: n.Body, Source: n.Source, CourseID: n.CourseID, LectureID: n.LectureID, Pinned: n.Pinned,
	})
	if err != nil {
		return store.Note{}, false, err
	}
	replay := func(saved vault.CreationReceipt) (store.Note, error) {
		return l.noteCreationItem(ctx, saved.EntityID)
	}
	return applyCreation(ctx, l, op, receipt, replay, func(root *os.Root) (store.Note, error) {
		n.ID, n.CreateOnly = op.ID, true
		return l.saveNoteLocked(ctx, root, n, &receipt)
	})
}

func (l *Service) noteCreationItem(ctx context.Context, id string) (store.Note, error) {
	saved, err := l.Store.Note(ctx, id)
	if errors.Is(err, sql.ErrNoRows) {
		err = vault.ErrCreationUnavailable
	}
	return saved, err
}

func (l *Service) checkVacantNoteOperation(ctx context.Context, id string) error {
	if _, err := l.Store.Note(ctx, id); err == nil {
		return vault.ErrCreationIncomplete
	} else if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	return nil
}

func CheckUnindexedNoteCreation(root *os.Root, dir, id string) error {
	files, err := fs.ReadDir(root.FS(), dir)
	if err != nil {
		return err
	}
	for _, file := range files {
		if strings.HasSuffix(file.Name(), "-"+id+".md") {
			return vault.ErrCreationIncomplete
		}
	}
	return nil
}
