package server

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"runtime"

	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/locations"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// The choice belongs to this device. Its database never syncs.
const recordingFolderSetting = "recordings.folder"

const recordingFolderName = "Coursive Recordings"

// iPadOS grants an outside folder only through a bookmark the app must renew.
const fixedRecordingFolder = runtime.GOOS == "ios"

type recordingLocation struct {
	Folder    string `json:"folder"` // empty when recordings go into the library
	Available bool   `json:"available"`
	Fixed     bool   `json:"fixed"` // this device cannot use another folder
	Count     int64  `json:"count"` // recordings outside the library
	Bytes     int64  `json:"bytes"`
}

func (s *Server) recordingPlace(ctx context.Context) (recordingLocation, error) {
	folder := s.Lib.Courses.RecordingFolder()
	out := recordingLocation{Folder: folder, Fixed: fixedRecordingFolder, Available: folder == "" || courses.FolderAvailable(folder)}
	var err error
	out.Count, out.Bytes, err = s.St.RecordingTotals(ctx)
	return out, err
}

func (s *Server) recordingLocation(_ http.ResponseWriter, r *http.Request) (any, error) {
	return s.recordingPlace(r.Context())
}

func (s *Server) setRecordingLocation(_ http.ResponseWriter, r *http.Request) (any, error) {
	var in struct {
		Folder *string `json:"folder"`
	}
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	if in.Folder == nil {
		return nil, badRequest("缺少文件夹")
	}
	folder := *in.Folder
	if folder != "" {
		if fixedRecordingFolder {
			return nil, badRequest("此设备的录像只能保存在资料库内")
		}
		var err error
		if folder, err = s.prepareRecordingFolder(folder); err != nil {
			return nil, badRequest(err.Error())
		}
	}
	value, err := json.Marshal(folder)
	if err != nil {
		return nil, err
	}
	if err := s.St.PutSettings(r.Context(), map[string]json.RawMessage{recordingFolderSetting: value}); err != nil {
		return nil, err
	}
	s.Lib.Courses.SetRecordingFolder(folder)
	return s.recordingPlace(r.Context())
}

func (s *Server) prepareRecordingFolder(chosen string) (string, error) {
	folder, err := locations.Within(chosen, recordingFolderName)
	if err != nil {
		return "", err
	}
	others := []string{s.Lib.Root}
	if s.Data != nil {
		others = append(others, s.Data.Roots.Data, s.Data.Status().LocalFolder)
	}
	if err := locations.Separate(folder, others...); err != nil {
		return "", err
	}
	parent, name, err := vault.ExternalParent(folder)
	if err != nil {
		return "", locations.ErrNotFolder
	}
	defer parent.Close()
	err = parent.Mkdir(name, 0o755)
	created := err == nil
	if err != nil && !errors.Is(err, os.ErrExist) {
		return "", err
	}
	root, err := vault.Directory(parent, name, false)
	if err != nil {
		return "", locations.ErrNotFolder
	}
	err = locations.ProbeRecordings(root)
	root.Close()
	if err != nil {
		if created {
			vault.PruneEmpty(parent, name)
		}
		return "", err
	}
	return folder, nil
}
