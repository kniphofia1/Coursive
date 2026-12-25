//go:build !windows

package datasync

import (
	"os"

	"golang.org/x/sys/unix"
)

func lockSnapshot(f *os.File) error {
	return unix.Flock(int(f.Fd()), unix.LOCK_EX|unix.LOCK_NB)
}
