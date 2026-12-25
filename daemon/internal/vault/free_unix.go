//go:build darwin || linux

package vault

import (
	"golang.org/x/sys/unix"
	"os"
)

func Available(dir *os.Root) (uint64, error) {
	var st unix.Statfs_t
	err := unix.Statfs(dir.Name(), &st)
	return uint64(st.Bavail) * uint64(st.Bsize), err
}
