package courses

import (
	"context"
	"encoding/json"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// CoursewareExts are the document types users can attach to a lecture.
var CoursewareExts = map[string]bool{
	".pdf": true, ".ppt": true, ".pptx": true, ".doc": true, ".docx": true,
	".xls": true, ".xlsx": true, ".png": true, ".jpg": true, ".jpeg": true, ".webp": true,
}

// Courseware lists a lecture's courseware files with their parse state.
func (l *Service) Courseware(ctx context.Context, lectureID string) ([]store.Asset, error) {
	as, err := l.Store.Assets(ctx, lectureID)
	if err != nil {
		return nil, err
	}
	out := []store.Asset{}
	for _, a := range as {
		if a.Kind == "courseware" {
			out = append(out, a)
		}
	}
	return out, nil
}

// SetParse records a parse result on a courseware asset.
func (l *Service) SetParse(ctx context.Context, a store.Asset, p *canvas.ParseInfo) error {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	return l.setParse(ctx, a, p, nil)
}

func (l *Service) setParse(ctx context.Context, a store.Asset, p *canvas.ParseInfo, publication *parsePublication) error {
	current, err := l.CoursewareAt(ctx, a.LectureID, a.Path)
	if err != nil {
		return err
	}
	var inputHash string
	if publication != nil {
		inputHash = publication.inputHash
	}
	updated, err := coursewareWithParse(current, p, inputHash)
	if err != nil {
		return err
	}
	lec, err := l.Store.Lecture(ctx, current.LectureID)
	if err != nil {
		return err
	}
	course, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	if !canvas.HasCleanCoursePath(course, lec.Dir) || !strings.HasPrefix(current.Path, lec.Dir+"/courseware/") {
		return canvas.ErrStudyInvalid
	}
	if publication != nil {
		hash, _, err := canvas.CourseFileVersion(ctx, root, current.Path)
		if err != nil {
			return err
		}
		if hash != publication.inputHash {
			return canvas.ErrCoursewareStale
		}
		if err := canvas.CheckedStudyDir(root, canvas.ParsedDir(current.Path), true); err != nil {
			return err
		}
	}
	changes := []store.CourseAssetChange{{Before: &current, After: &updated}}
	manifest, err := l.LectureAssetManifest(ctx, root, course, lec, changes, true)
	if err != nil {
		return err
	}
	var mirror *MirrorTx
	if publication == nil {
		mirror = l.BeginMirror()
	} else {
		mirror = publication.mirror
	}
	err = l.Store.CommitCourseFiles(ctx, mirror.Token(), changes, nil, func() error {
		if publication != nil {
			if err := mirror.Move(root, mirror.J.CoursewareStage+"/output", path.Dir(p.MD)); err != nil {
				return err
			}
		}
		return mirror.ReplaceRooted(root, manifest.Path, manifest.Before, manifest.After)
	})
	if publication == nil {
		mirror.Finish(ctx, err)
	}
	return err
}

func coursewareWithParse(a store.Asset, parse *canvas.ParseInfo, inputHash string) (store.Asset, error) {
	metadata, err := readCoursewareMetadata(a.Meta)
	if err != nil {
		return a, err
	}
	if parse == nil && inputHash == "" && metadata["parse"] == nil && metadata["parse_input_sha256"] == nil {
		return a, nil
	}
	if parse == nil {
		delete(metadata, "parse")
	} else {
		encoded, err := json.Marshal(parse)
		if err != nil {
			return a, err
		}
		metadata["parse"] = encoded
	}
	delete(metadata, "parse_input_sha256")
	if inputHash != "" {
		metadata["parse_input_sha256"], _ = json.Marshal(inputHash)
	}
	a.Meta, err = json.Marshal(metadata)
	return a, err
}

// OpenCourseImage serves unattended vision tools only regular image files in
// the courses tree. General media playback has its own authenticated surface.
func (l *Service) OpenCourseImage(rel string) (*os.File, error) {
	if !strings.HasPrefix(rel, "spaces/") || !fs.ValidPath(rel) || strings.ContainsAny(rel, "\\:") {
		return nil, canvas.ErrStudyInvalid
	}
	switch strings.ToLower(filepath.Ext(rel)) {
	case ".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif", ".bmp", ".tif", ".tiff":
	default:
		return nil, canvas.ErrStudyInvalid
	}
	dir, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	parts := strings.Split(rel, "/")
	for _, part := range parts[:len(parts)-1] {
		child, err := canvas.OpenRootedDirectory(dir, part)
		dir.Close()
		if err != nil {
			return nil, err
		}
		dir = child
	}
	defer dir.Close()
	return canvas.OpenRootedRegularFile(dir, parts[len(parts)-1])
}
