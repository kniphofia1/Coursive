package filecommit

import (
	"errors"
	"os"
	"unsafe"

	"golang.org/x/sys/windows"
)

// FILE_RENAME_INFORMATION and FILE_LINK_INFORMATION both take a leaf name
// when RootDirectory is supplied.
type namedFileInformation struct {
	ReplaceIfExists uint32
	RootDirectory   windows.Handle
	FileNameLength  uint32
	FileName        [256]uint16
}

func renameExclusiveAt(source *os.File, from string, destination *os.File, to string) error {
	return setNamedFileAt(source, from, destination, to, windows.DELETE, 0, windows.FileRenameInformation)
}

func linkExclusiveAt(source *os.File, from string, destination *os.File, to string) error {
	// The FILE_INFORMATION_CLASS enumeration uses 11 for FileLinkInformation.
	// https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/wdm/ne-wdm-_file_information_class
	const fileLinkInformation = 11
	err := setNamedFileAt(source, from, destination, to, windows.FILE_WRITE_ATTRIBUTES, windows.FILE_NON_DIRECTORY_FILE, fileLinkInformation)
	if err == windows.ERROR_NOT_SAME_DEVICE || err == windows.ERROR_TOO_MANY_LINKS ||
		err == windows.ERROR_ACCESS_DENIED || err == windows.ERROR_SHARING_VIOLATION {
		return errors.ErrUnsupported
	}
	return err
}

func setNamedFileAt(source *os.File, from string, destination *os.File, to string, access, options, class uint32) error {
	name, err := windows.UTF16FromString(to)
	if err != nil {
		return err
	}
	info := namedFileInformation{RootDirectory: windows.Handle(destination.Fd())}
	if len(name) > len(info.FileName) {
		return windows.ERROR_FILENAME_EXCED_RANGE
	}
	info.FileNameLength = uint32(2 * (len(name) - 1))
	copy(info.FileName[:], name)

	leaf, err := windows.NewNTUnicodeString(from)
	if err != nil {
		return err
	}
	attrs := windows.OBJECT_ATTRIBUTES{
		RootDirectory: windows.Handle(source.Fd()),
		ObjectName:    leaf,
		Attributes:    windows.OBJ_CASE_INSENSITIVE,
	}
	attrs.Length = uint32(unsafe.Sizeof(attrs))
	var handle windows.Handle
	var result windows.IO_STATUS_BLOCK
	err = windows.NtCreateFile(&handle, access|windows.SYNCHRONIZE, &attrs, &result, nil, 0,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, windows.FILE_OPEN,
		windows.FILE_OPEN_REPARSE_POINT|windows.FILE_SYNCHRONOUS_IO_NONALERT|windows.FILE_OPEN_FOR_BACKUP_INTENT|options, 0, 0)
	if err != nil {
		return moveWindowsError(err)
	}
	defer windows.CloseHandle(handle)
	err = windows.NtSetInformationFile(handle, &result, (*byte)(unsafe.Pointer(&info)), uint32(unsafe.Sizeof(info)), class)
	return moveWindowsError(err)
}

func moveWindowsError(err error) error {
	if status, ok := err.(windows.NTStatus); ok {
		err = status.Errno()
	}
	if err == windows.ERROR_NOT_SUPPORTED || err == windows.ERROR_INVALID_FUNCTION || err == windows.ERROR_CALL_NOT_IMPLEMENTED {
		return errors.ErrUnsupported
	}
	return err
}
