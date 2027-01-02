package datasync

import (
	"encoding/binary"
	"os"
	"path/filepath"
	"unsafe"

	"golang.org/x/sys/windows"
)

const changeTimeTicks = 10_000_000

// FILE_BASIC_INFO must have native alignment. A byte array on the stack
// can otherwise fail with ERROR_NOACCESS. ChangeTime also changes when a
// writer restores LastWriteTime.
type fileBasicInfo struct {
	CreationTime   int64
	LastAccessTime int64
	LastWriteTime  int64
	ChangeTime     int64
	FileAttributes uint32
	_              uint32
}

func changeTime(base, name string) (int64, error) {
	dir, err := workingParent(base, name, false)
	if err != nil {
		return 0, err
	}
	defer dir.Close()
	f, err := dir.Open(filepath.Base(name))
	if err != nil {
		return 0, err
	}
	defer f.Close()
	return handleChangeTime(f)
}

func handleChangeTime(f *os.File) (int64, error) {
	var info fileBasicInfo
	err := windows.GetFileInformationByHandleEx(windows.Handle(f.Fd()), windows.FileBasicInfo, (*byte)(unsafe.Pointer(&info)), uint32(unsafe.Sizeof(info)))
	return info.ChangeTime, err
}

// Use the authorized root for exchange handles. A filesystem without
// ChangeTime or a stable file index cannot supply a reusable version.
func versionOf(root *os.Root, name string, info os.FileInfo) fileVersion {
	open := os.Open
	if root != nil {
		open = root.Open
	}
	f, err := open(name)
	if err != nil {
		return fileVersion{}
	}
	defer f.Close()
	pinned, err := f.Stat()
	if err != nil || !sameRevision(info, pinned) {
		return fileVersion{}
	}
	var id windows.ByHandleFileInformation
	if windows.GetFileInformationByHandle(windows.Handle(f.Fd()), &id) != nil {
		return fileVersion{}
	}
	at, err := handleChangeTime(f)
	if err != nil {
		return fileVersion{}
	}
	return fileVersion{fileID{uint64(id.VolumeSerialNumber), uint64(id.FileIndexHigh)<<32 | uint64(id.FileIndexLow)}, info.Size(), info.ModTime().UnixNano(), at}
}

// Read one directory at a time during discovery. Keep handle-based
// observations for transfer, rooted exchange access and the commit CAS.
type idleVersions struct {
	dir     string
	entries map[string]fileVersion
}

func (v *idleVersions) version(name string, info os.FileInfo) fileVersion {
	dir, base := filepath.Split(name)
	if v.dir != dir {
		v.dir, v.entries = dir, directoryVersions(dir)
	}
	if got, ok := v.entries[base]; ok {
		if got.Size != info.Size() || got.Mtime != info.ModTime().UnixNano() {
			return fileVersion{}
		}
		return got
	}
	return versionOf(nil, name, info)
}

// FILE_ID_BOTH_DIR_INFO layout and enumeration contract:
// https://learn.microsoft.com/windows/win32/api/winbase/ns-winbase-file_id_both_dir_info
func directoryVersions(dir string) map[string]fileVersion {
	f, err := os.Open(filepath.Clean(dir))
	if err != nil {
		return nil
	}
	defer f.Close()
	h := windows.Handle(f.Fd())
	var volume windows.ByHandleFileInformation
	if windows.GetFileInformationByHandle(h, &volume) != nil {
		return nil
	}
	out := make(map[string]fileVersion)
	var buf [64 << 10]byte
	const header = 104
	for {
		err = windows.GetFileInformationByHandleEx(h, windows.FileIdBothDirectoryInfo, &buf[0], uint32(len(buf)))
		if err == windows.ERROR_NO_MORE_FILES {
			return out
		}
		if err != nil {
			return nil
		}
		for entry := buf[:]; ; {
			if len(entry) < header {
				return nil
			}
			u32 := binary.LittleEndian.Uint32
			u64 := binary.LittleEndian.Uint64
			n := u32(entry[60:])
			if n == 0 || n%2 != 0 || n > uint32(len(entry)-header) {
				return nil
			}
			if u32(entry[56:])&(windows.FILE_ATTRIBUTE_DIRECTORY|windows.FILE_ATTRIBUTE_REPARSE_POINT) == 0 {
				name := windows.UTF16ToString(unsafe.Slice((*uint16)(unsafe.Pointer(&entry[header])), n/2))
				mtime := windows.Filetime{LowDateTime: u32(entry[24:]), HighDateTime: u32(entry[28:])}
				out[name] = fileVersion{fileID{uint64(volume.VolumeSerialNumber), u64(entry[96:])}, int64(u64(entry[40:])), mtime.Nanoseconds(), int64(u64(entry[32:]))}
			}
			next := u32(entry)
			if next == 0 {
				break
			}
			if next < header+n || next%8 != 0 || next > uint32(len(entry)) {
				return nil
			}
			entry = entry[next:]
		}
	}
}
