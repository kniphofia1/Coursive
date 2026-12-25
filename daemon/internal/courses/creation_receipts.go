package courses

import (
	"context"
	"errors"
	"os"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// applyCreation serializes lookup and publication against the mirror journal.
// Both callbacks run under the library write lock and must not reacquire it.
func applyCreation[T any](ctx context.Context, l *Service, op vault.CreationOperation, expected vault.CreationReceipt,
	replay func(vault.CreationReceipt) (T, error), publish func(*os.Root) (T, error),
) (T, bool, error) {
	var empty T
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return empty, false, err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return empty, false, err
	}
	defer root.Close()
	stored, err := op.Read(ctx, root)
	switch {
	case err == nil:
		if stored.Request != expected.Request {
			return empty, false, canvas.ErrStudyConflict
		}
		result, err := replay(stored)
		return result, false, err
	case !errors.Is(err, os.ErrNotExist):
		return empty, false, err
	}
	result, err := publish(root)
	return result, err == nil, err
}

// creationTarget resolves the exact resource recorded by a receipt. An empty
// ID means the card has not created or matched a resource.
func (l *Service) creationTarget(ctx context.Context, op vault.CreationOperation, checkVacant func(context.Context, *os.Root, string) error) (string, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return "", err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return "", err
	}
	defer root.Close()
	receipt, err := op.Read(ctx, root)
	if errors.Is(err, os.ErrNotExist) {
		return "", checkVacant(ctx, root, op.ID)
	}
	if err != nil {
		return "", err
	}
	if receipt.MatchedID != "" {
		return receipt.MatchedID, nil
	}
	return receipt.EntityID, nil
}
