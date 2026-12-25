//go:build !windows

package datasync

import (
	"os"
	"syscall"
)

const changeTimeTicks = 1_000_000_000

// The inode change timestamp cannot be restored with Chtimes. The commit
// CAS needs a fresh observation, even when given the original scan's info.
func changeTime(name string, _ os.FileInfo) (int64, error) {
	info, err := os.Lstat(name)
	if err != nil {
		return 0, err
	}
	return statChangeTime(info.Sys().(*syscall.Stat_t)), nil
}

// Use the same stat result for all fields, including rooted exchange files.
func versionOf(_ *os.Root, _ string, info os.FileInfo) fileVersion {
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return fileVersion{}
	}
	return fileVersion{fileID{uint64(st.Dev), uint64(st.Ino)}, info.Size(), info.ModTime().UnixNano(), statChangeTime(st)}
}

type idleVersions struct{}

func (idleVersions) version(name string, info os.FileInfo) fileVersion {
	return versionOf(nil, name, info)
}
