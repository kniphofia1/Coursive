//go:build darwin || linux

package canvas

import (
	"os"

	"golang.org/x/sys/unix"
)

// Change time also detects an in-place rewrite followed by a restored mtime.
func materialChangeTime(f *os.File) (int64, bool) {
	var st unix.Stat_t
	if err := unix.Fstat(int(f.Fd()), &st); err != nil {
		return 0, false
	}
	return st.Ctim.Nano(), true
}
