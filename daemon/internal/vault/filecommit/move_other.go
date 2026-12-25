//go:build !darwin && !linux && !windows

package filecommit

import (
	"errors"
	"os"
)

func renameExclusiveAt(*os.File, string, *os.File, string) error {
	return errors.ErrUnsupported
}

func linkExclusiveAt(*os.File, string, *os.File, string) error {
	return errors.ErrUnsupported
}
