//go:build darwin || linux

package canvas

import (
	"fmt"
	"os"

	"golang.org/x/sys/unix"
)

func deskSourceOpenFlags() int { return os.O_RDONLY | unix.O_NOFOLLOW | unix.O_NONBLOCK }

func deskReparse(info os.FileInfo) bool { return info.Mode()&os.ModeSymlink != 0 }

func deskFileIdentity(f *os.File) (string, error) {
	var st unix.Stat_t
	if err := unix.Fstat(int(f.Fd()), &st); err != nil {
		return "", err
	}
	return fmt.Sprintf("%x.%x", st.Dev, st.Ino), nil
}

func singleDeskSource(f *os.File) bool {
	var st unix.Stat_t
	return unix.Fstat(int(f.Fd()), &st) == nil && st.Nlink == 1
}
