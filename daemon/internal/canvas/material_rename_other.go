//go:build !darwin && !linux && !windows

package canvas

import (
	"errors"
	"os"
)

func renameMaterialExclusive(_ *os.File, _ string, _ *os.File, _ string) error {
	return errors.ErrUnsupported
}
