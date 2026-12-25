//go:build windows

package canvas

import (
	"fmt"
	"os"
	"syscall"

	"golang.org/x/sys/windows"
)

func deskSourceOpenFlags() int { return os.O_RDONLY }
func deskReparse(info os.FileInfo) bool {
	attrs, ok := info.Sys().(*syscall.Win32FileAttributeData)
	return !ok || attrs.FileAttributes&syscall.FILE_ATTRIBUTE_REPARSE_POINT != 0
}

func deskFileIdentity(f *os.File) (string, error) {
	var st windows.ByHandleFileInformation
	if e := windows.GetFileInformationByHandle(windows.Handle(f.Fd()), &st); e != nil {
		return "", e
	}
	return fmt.Sprintf("%x.%x.%x", st.VolumeSerialNumber, st.FileIndexHigh, st.FileIndexLow), nil
}
func singleDeskSource(f *os.File) bool {
	var st windows.ByHandleFileInformation
	return windows.GetFileInformationByHandle(windows.Handle(f.Fd()), &st) == nil && st.NumberOfLinks == 1
}
