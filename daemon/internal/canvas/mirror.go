package canvas

import (
	"errors"
	"os"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

func MoveVacantCourseFile(root *os.Root, from, to string) error {
	err := filecommit.MoveNew(root, from, to)
	if errors.Is(err, os.ErrExist) {
		return FileChanged(to)
	}
	return err
}
