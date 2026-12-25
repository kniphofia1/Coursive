package courses

import (
	"encoding/json"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type lectureFileAddress struct {
	kind string
	path string
}

// The portable inventory can describe files that have yet to reach this index.
// Each operation owns only the addresses named by its committed changes.
func applyLectureAssetChanges(lecture store.Lecture, files []json.RawMessage, changes []store.CourseAssetChange) ([]json.RawMessage, error) {
	address := func(a *store.Asset) lectureFileAddress {
		file := lectureManifestFileForAsset(lecture.Dir, *a)
		return lectureFileAddress{kind: file.Kind, path: file.Path}
	}
	pending := make(map[lectureFileAddress]*store.Asset, len(changes))
	for _, change := range changes {
		if a := change.Before; a != nil && a.LectureID == lecture.ID {
			pending[address(a)] = nil
		}
		if a := change.After; a != nil && a.LectureID == lecture.ID {
			pending[address(a)] = a
		}
	}
	out := make([]json.RawMessage, 0, len(files))
	seen := make(map[lectureFileAddress]bool, len(files))
	for _, raw := range files {
		var file LectureManifestFile
		if json.Unmarshal(raw, &file) != nil || file.Kind == "" || !canvasfiles.PortablePath(file.Path) {
			return nil, canvas.ErrStudyInvalid
		}
		key := lectureFileAddress{kind: file.Kind, path: file.Path}
		if seen[key] {
			return nil, canvas.ErrStudyInvalid
		}
		seen[key] = true
		asset, touched := pending[key]
		if !touched {
			out = append(out, raw)
			continue
		}
		delete(pending, key)
		if asset == nil {
			continue
		}
		record, err := encodeLectureAsset(raw, lectureManifestFileForAsset(lecture.Dir, *asset))
		if err != nil {
			return nil, err
		}
		out = append(out, record)
	}
	// New addresses follow the caller's operation order.
	for _, change := range changes {
		if change.After == nil || change.After.LectureID != lecture.ID {
			continue
		}
		key := address(change.After)
		if asset := pending[key]; asset != nil {
			record, err := json.Marshal(lectureManifestFileForAsset(lecture.Dir, *asset))
			if err != nil {
				return nil, err
			}
			out = append(out, record)
			delete(pending, key)
		}
	}
	return out, nil
}

func encodeLectureAsset(raw json.RawMessage, asset LectureManifestFile) (json.RawMessage, error) {
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil {
		return nil, err
	}
	owned, err := json.Marshal(asset)
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(owned, &fields); err != nil {
		return nil, err
	}
	return json.Marshal(fields)
}
