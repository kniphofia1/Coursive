//go:build darwin || linux

package filecommit

import (
	"errors"
	"os"

	"golang.org/x/sys/unix"
)

func linkExclusiveAt(source *os.File, from string, destination *os.File, to string) error {
	err := unix.Linkat(int(source.Fd()), from, int(destination.Fd()), to, 0)
	if err == unix.EXDEV || err == unix.EMLINK || err == unix.ENOTSUP || err == unix.EOPNOTSUPP || err == unix.ENOSYS ||
		err == unix.EPERM || err == unix.EACCES {
		return errors.ErrUnsupported
	}
	return err
}
