package canvas

import (
	"os"
	"unsafe"

	"golang.org/x/sys/windows"
)

// FileRenameInformation is relative to an already-open destination directory.
// Its zero replacement flag preserves a file created concurrently by Finder or sync.
// The ABI is exercised in golang.org/x/sys/windows TestNtCreateFileAndNtSetInformationFile.
func renameMaterialExclusive(src *os.File, from string, dst *os.File, to string) error {
	name, err := windows.NewNTUnicodeString(from)
	if err != nil {
		return err
	}
	attrs := windows.OBJECT_ATTRIBUTES{RootDirectory: windows.Handle(src.Fd()), ObjectName: name}
	attrs.Length = uint32(unsafe.Sizeof(attrs))
	var status windows.IO_STATUS_BLOCK
	var handle windows.Handle
	err = windows.NtCreateFile(&handle, windows.DELETE, &attrs, &status, nil, 0, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, windows.FILE_OPEN, windows.FILE_OPEN_REPARSE_POINT, 0, 0)
	if err != nil {
		return materialNTError(err)
	}
	defer windows.CloseHandle(handle)
	target, err := windows.UTF16FromString(to)
	if err != nil {
		return err
	}
	target = target[:len(target)-1]
	type renameInfo struct {
		Replace   uint32
		Parent    windows.Handle
		NameBytes uint32
		Name      [1]uint16
	}
	var header renameInfo
	size := int(unsafe.Offsetof(header.Name)) + len(target)*2
	buf := make([]byte, size)
	info := (*renameInfo)(unsafe.Pointer(&buf[0]))
	info.Parent = windows.Handle(dst.Fd())
	info.NameBytes = uint32(len(target) * 2)
	copy(unsafe.Slice(&info.Name[0], len(target)), target)
	return materialNTError(windows.NtSetInformationFile(handle, &status, &buf[0], uint32(size), windows.FileRenameInformation))
}

func materialNTError(err error) error {
	if status, ok := err.(windows.NTStatus); ok {
		return status.Errno()
	}
	return err
}
