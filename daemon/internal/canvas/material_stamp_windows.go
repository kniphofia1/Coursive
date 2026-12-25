package canvas

import (
	"os"
	"unsafe"

	"golang.org/x/sys/windows"
)

func materialChangeTime(f *os.File) (int64, bool) {
	// FILE_BASIC_INFO holds creation, access, write and change times, then attributes.
	var info struct {
		Creation, Access, Write, Change int64
		Attributes, Padding             uint32
	}
	err := windows.GetFileInformationByHandleEx(windows.Handle(f.Fd()), windows.FileBasicInfo, (*byte)(unsafe.Pointer(&info)), uint32(unsafe.Sizeof(info)))
	return info.Change, err == nil
}
