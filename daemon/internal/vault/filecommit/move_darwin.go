package filecommit

import (
	"errors"
	"os"

	"golang.org/x/sys/unix"
)

func renameExclusiveAt(source *os.File, from string, destination *os.File, to string) error {
	err := unix.RenameatxNp(int(source.Fd()), from, int(destination.Fd()), to, unix.RENAME_EXCL)
	if err == unix.ENOTSUP || err == unix.EOPNOTSUPP || err == unix.ENOSYS {
		return errors.ErrUnsupported
	}
	return err
}
