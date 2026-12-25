package vault

import (
	"os"
	"path/filepath"
	"syscall"
)

func removeDirectory(parent *os.Root, leaf string) error {
	return syscall.Rmdir(filepath.Join(parent.Name(), leaf))
}
