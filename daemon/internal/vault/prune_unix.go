//go:build unix

package vault

import (
	"golang.org/x/sys/unix"
	"os"
)

func removeDirectory(parent *os.Root, leaf string) error {
	dir, err := parent.Open(".")
	if err != nil {
		return err
	}
	defer dir.Close()
	return unix.Unlinkat(int(dir.Fd()), leaf, unix.AT_REMOVEDIR)
}
