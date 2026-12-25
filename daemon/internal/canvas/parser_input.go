package canvas

import (
	"context"
	"errors"
	"io"
	"os"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// The caller supplies an already-validated descriptor. Published snapshots
// never share mutable file data with the original.
func stageParserInput(ctx context.Context, source *os.File, dest *os.Root, name string) error {
	before, err := source.Stat()
	if err != nil {
		return err
	}
	if !before.Mode().IsRegular() || before.Size() > LocalVideoLimit {
		return ErrStudyLimit
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	{
		f, err := vault.At(dest).OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if err != nil {
			return err
		}
		read := io.NewSectionReader(source, 0, before.Size())
		n, err := io.Copy(f, LocalUploadReader{ctx, read})
		if err == nil && n != before.Size() {
			err = io.ErrUnexpectedEOF
		}
		if err == nil {
			err = f.Sync()
		}
		if err = errors.Join(err, f.Close()); err != nil {
			vault.At(dest).Remove(name)
			return err
		}
	}
	after, err := source.Stat()
	if err == nil && (before.Size() != after.Size() || !before.ModTime().Equal(after.ModTime())) {
		err = ErrStudyConflict
	}
	if err == nil {
		err = ctx.Err()
	}
	if err != nil {
		vault.At(dest).Remove(name)
	}
	return err
}
