package filecommit

import (
	"errors"
	"os"

	"golang.org/x/sys/unix"
)

func renameExclusiveAt(source *os.File, from string, destination *os.File, to string) error {
	err := unix.Renameat2(int(source.Fd()), from, int(destination.Fd()), to, unix.RENAME_NOREPLACE)
	// The inputs are file basenames and the only flag is RENAME_NOREPLACE.
	// EINVAL is also used when the filesystem does not support that flag.
	if err == unix.EINVAL || err == unix.EOPNOTSUPP || err == unix.ENOSYS {
		return errors.ErrUnsupported
	}
	return err
}
