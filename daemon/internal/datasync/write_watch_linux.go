package datasync

import (
	"errors"
	"golang.org/x/sys/unix"
)

// On Linux (including Android), two edits within a scheduler tick can
// share a ctime. Observe writes between verification and the final stat.
// One nonblocking queue covers the entire group. Overflow is also dirty.
func watchWrites(changes []installation) (changed func() bool, closeWatch func(), err error) {
	fd := -1
	closeWatch = func() {
		if fd >= 0 {
			unix.Close(fd)
		}
	}
	for _, i := range changes {
		if i.old == nil {
			continue
		}
		if fd < 0 {
			fd, err = unix.InotifyInit1(unix.IN_NONBLOCK | unix.IN_CLOEXEC)
			if err != nil {
				return nil, nil, err
			}
		}
		_, err = unix.InotifyAddWatch(fd, i.dest, unix.IN_ATTRIB|unix.IN_DELETE_SELF|unix.IN_MODIFY|unix.IN_MOVE_SELF|unix.IN_DONT_FOLLOW)
		if err != nil {
			closeWatch()
			return nil, nil, err
		}
	}
	return func() bool {
		if fd < 0 {
			return false
		}
		var buf [4096]byte
		for {
			n, e := unix.Read(fd, buf[:])
			if errors.Is(e, unix.EINTR) {
				continue
			}
			return n > 0 || !errors.Is(e, unix.EAGAIN)
		}
	}, closeWatch, nil
}
