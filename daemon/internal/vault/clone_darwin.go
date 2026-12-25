package vault

import (
	"errors"
	"os"

	"golang.org/x/sys/unix"
)

func cloneMedia(in *os.File, dir *os.Root, name string) (bool, error) {
	d, err := dir.Open(".")
	if err != nil {
		return false, err
	}
	defer d.Close()
	err = unix.Fclonefileat(int(in.Fd()), int(d.Fd()), name, 0)
	if errors.Is(err, unix.EXDEV) || errors.Is(err, unix.ENOTSUP) || errors.Is(err, unix.ENOSYS) || errors.Is(err, unix.EINVAL) {
		return false, nil
	}
	return err == nil, err
}

func CanClone(src, dst *os.Root) bool {
	var a, b unix.Statfs_t
	return unix.Statfs(src.Name(), &a) == nil && unix.Statfs(dst.Name(), &b) == nil && a.Fsid == b.Fsid && unix.ByteSliceToString(a.Fstypename[:]) == "apfs"
}
