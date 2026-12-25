package server

import (
	"context"
	"errors"
	"net/http"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func creationOperationError(err error) error {
	switch {
	case errors.Is(err, vault.ErrCreationUnavailable):
		return apiError{http.StatusGone, err.Error()}
	case errors.Is(err, vault.ErrCreationIncomplete):
		return retryableAPIError{apiError{http.StatusConflict, err.Error()}}
	case errors.Is(err, canvas.ErrStudyConflict):
		return apiError{http.StatusConflict, "这张操作卡与原来的创建记录不一致"}
	case errors.Is(err, canvas.ErrStudyInvalid):
		return badRequest("操作卡或创建记录无效")
	default:
		return quizErr(err)
	}
}

func (s *Server) creationOperationStatus(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	var created bool
	var err error
	switch r.PathValue("kind") {
	case "note":
		created, err = s.Lib.Courses.NoteOperationCreated(ctx, id)
	case "quiz":
		created, err = s.Lib.Courses.QuizOperationCreated(ctx, id)
	case "schedule":
		var target string
		target, err = s.Lib.Courses.ScheduleOperationTarget(ctx, id)
		if err == nil && target != "" {
			_, err = s.scheduleCreationItem(ctx, target)
			created = err == nil
		}
	default:
		return nil, badRequest("不支持这种操作卡")
	}
	if err != nil {
		return nil, creationOperationError(err)
	}
	return map[string]bool{"created": created}, nil
}

func (s *Server) applyCreationOperation(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	switch r.PathValue("kind") {
	case "note":
		var input store.Note
		if err := decode(r, &input); err != nil {
			return nil, err
		}
		note, created, err := s.Lib.Courses.SaveNoteOperation(ctx, id, input)
		if err != nil {
			return nil, creationOperationError(err)
		}
		if created {
			s.notesChanged(note)
		}
		return note, nil
	case "quiz":
		var input store.Quiz
		if err := decode(r, &input); err != nil {
			return nil, err
		}
		quiz, created, err := s.Lib.Courses.SaveQuizOperation(ctx, id, input)
		if err != nil {
			return nil, creationOperationError(err)
		}
		if created {
			s.quizzesChanged(quiz.ID)
		}
		return quiz, nil
	case "schedule":
		input, err := readScheduleCreation(r)
		if err != nil {
			return nil, err
		}
		courseID, external := s.scheduleCreationInputs(ctx, input)
		result, err := s.Lib.Courses.SaveScheduleOperation(ctx, id, input, courseID, external)
		if err != nil {
			return nil, creationOperationError(err)
		}
		if result.Created {
			s.scheduleChanged(result.ID)
		}
		item, err := s.scheduleCreationItem(ctx, result.ID)
		if err != nil {
			return nil, creationOperationError(err)
		}
		return map[string]any{"item": item, "duplicate": result.Duplicate}, nil
	default:
		return nil, badRequest("不支持这种操作卡")
	}
}

func (s *Server) scheduleCreationItem(ctx context.Context, id string) (store.ScheduleItem, error) {
	item, err := s.scheduleItemByID(ctx, id)
	var apiErr apiError
	if errors.As(err, &apiErr) && apiErr.Code == http.StatusNotFound {
		err = vault.ErrCreationUnavailable
	}
	return item, err
}
