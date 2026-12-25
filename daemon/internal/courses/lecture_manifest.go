package courses

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log"
	"os"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const LectureManifestSchema = "coursive/lecture@1"

const LectureManifestByteLimit = 32 << 20

type LectureManifest struct {
	Order       *int                  `json:"order,omitempty"`
	Schema      string                `json:"schema"`
	ID          string                `json:"id"`
	CourseID    string                `json:"course_id"`
	CourseTitle string                `json:"course_title"`
	Title       string                `json:"title"`
	Date        string                `json:"date"`
	BeginAt     string                `json:"begin_at"`
	EndAt       string                `json:"end_at"`
	Lecturer    string                `json:"lecturer"`
	Room        string                `json:"room"`
	DurationS   int64                 `json:"duration_seconds"`
	Source      string                `json:"source,omitempty"`
	URL         string                `json:"source_url"`
	Files       []LectureManifestFile `json:"files"`
	Notes       []string              `json:"notes"`
	Timeline    *string               `json:"timeline,omitempty"`
	UpdatedAt   string                `json:"updated_at"`
}

type LectureManifestFile struct {
	Kind  string          `json:"kind"`
	Path  string          `json:"path"`
	Bytes int64           `json:"bytes"`
	Meta  json.RawMessage `json:"meta"`
}

func lectureManifestFiles(dir string, assets []store.Asset) []LectureManifestFile {
	files := make([]LectureManifestFile, 0, len(assets))
	for _, a := range assets {
		files = append(files, lectureManifestFileForAsset(dir, a))
	}
	return files
}

func lectureManifestFileForAsset(dir string, a store.Asset) LectureManifestFile {
	base := path.Dir(path.Dir(dir))
	rel := strings.TrimPrefix(a.Path, dir+"/")
	if !strings.HasPrefix(a.Path, dir+"/") && strings.HasPrefix(a.Path, base+"/materials/") {
		rel = strings.TrimPrefix(a.Path, base+"/")
	}
	return LectureManifestFile{Kind: a.Kind, Path: rel, Bytes: a.Bytes, Meta: a.Meta}
}

func newLectureManifest(course store.Course, lec store.Lecture, assets []store.Asset) LectureManifest {
	return LectureManifest{
		Schema: LectureManifestSchema, ID: lec.ID, CourseID: lec.CourseID, CourseTitle: course.Title,
		Title: lec.Title, Order: lec.Order, Date: lec.Date, BeginAt: canvas.UnixISO(lec.BeginAt), EndAt: canvas.UnixISO(lec.EndAt),
		Lecturer: lec.Lecturer, Room: lec.Room, DurationS: lec.DurationS, URL: lec.URL,
		Files: lectureManifestFiles(lec.Dir, assets), Notes: []string{}, UpdatedAt: time.Now().Format(time.RFC3339),
	}
}

func (l *Service) indexedLectureManifest(ctx context.Context, root *os.Root, course store.Course, lec store.Lecture, assets []store.Asset) (LectureManifest, error) {
	manifest := newLectureManifest(course, lec, assets)
	notes, err := l.Store.Notes(ctx, "", lec.ID)
	if err != nil {
		return manifest, err
	}
	for _, n := range notes {
		manifest.Notes = append(manifest.Notes, strings.TrimPrefix(n.Path, lec.Dir+"/"))
	}
	if _, err := root.Stat(lec.Dir + "/" + TimelineFilename); err == nil {
		timeline := TimelineFilename
		manifest.Timeline = &timeline
	} else if !errors.Is(err, os.ErrNotExist) {
		return manifest, err
	}
	return manifest, nil
}

func (l *Service) lectureManifestSnapshot(ctx context.Context, root *os.Root, lec store.Lecture) (LectureManifest, error) {
	course, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return LectureManifest{}, err
	}
	assets, err := l.Store.Assets(ctx, lec.ID)
	if err != nil {
		return LectureManifest{}, err
	}
	return l.indexedLectureManifest(ctx, root, course, lec, assets)
}

func encodeLectureManifest(manifest any) ([]byte, error) {
	data, err := json.MarshalIndent(manifest, "", "  ")
	if err != nil {
		return nil, err
	}
	if len(data) >= LectureManifestByteLimit {
		return nil, canvas.ErrStudyLimit
	}
	return append(data, '\n'), nil
}

func readLibraryManifest(ctx context.Context, root *os.Root, rel string, view any) ([]byte, error) {
	data, err := vault.ReadLibraryJSON(ctx, root, rel, LectureManifestByteLimit, view)
	switch {
	case errors.Is(err, vault.ErrRecordLimit):
		return nil, canvas.ErrStudyLimit
	case errors.Is(err, vault.ErrInvalidRecord):
		return nil, canvas.ErrStudyInvalid
	case errors.Is(err, vault.ErrRecordChanged):
		return nil, canvas.FileChanged(rel)
	}
	return data, err
}

func readLectureManifestFields(ctx context.Context, root *os.Root, lec store.Lecture) (map[string]json.RawMessage, []byte, error) {
	rel := lec.Dir + "/lecture.json"
	if !canvas.IsStudyDir(path.Dir(rel)) {
		return nil, nil, canvas.ErrStudyInvalid
	}
	var fields map[string]json.RawMessage
	raw, err := readLibraryManifest(ctx, root, rel, &fields)
	if err != nil {
		return nil, nil, err
	}
	var id, courseID string
	if json.Unmarshal(fields["id"], &id) != nil ||
		json.Unmarshal(fields["course_id"], &courseID) != nil || id != lec.ID || courseID != lec.CourseID {
		return nil, nil, canvas.ErrStudyInvalid
	}
	return fields, raw, nil
}

// A missing manifest's first image also belongs to the pending transaction.
func (l *Service) LectureAssetManifest(ctx context.Context, root *os.Root, course store.Course, lec store.Lecture, changes []store.CourseAssetChange, create bool) (courseFileManifest, error) {
	result := courseFileManifest{Path: lec.Dir + "/lecture.json"}
	fields, raw, err := readLectureManifestFields(ctx, root, lec)
	if err != nil && !(create && errors.Is(err, os.ErrNotExist)) {
		return result, err
	}
	result.Before = raw
	if fields == nil {
		indexed, err := l.Store.Assets(ctx, lec.ID)
		if err != nil {
			return result, err
		}
		manifest, err := l.indexedLectureManifest(ctx, root, course, lec, indexed)
		if err != nil {
			return result, err
		}
		snapshot, err := json.Marshal(manifest)
		if err != nil {
			return result, err
		}
		if err := json.Unmarshal(snapshot, &fields); err != nil {
			return result, err
		}
	}
	var files []json.RawMessage
	if raw, ok := fields["files"]; ok && json.Unmarshal(raw, &files) != nil {
		return result, canvas.ErrStudyInvalid
	}
	if files == nil {
		// Legacy manifests without a file list have no independent declarations.
		indexed, err := l.Store.Assets(ctx, lec.ID)
		if err != nil {
			return result, err
		}
		files = make([]json.RawMessage, 0, len(indexed))
		for _, asset := range indexed {
			raw, err := json.Marshal(lectureManifestFileForAsset(lec.Dir, asset))
			if err != nil {
				return result, err
			}
			files = append(files, raw)
		}
	}
	files, err = applyLectureAssetChanges(lec, files, changes)
	if err != nil {
		return result, err
	}
	for _, change := range changes {
		if a := change.After; a != nil && a.LectureID == lec.ID && a.Kind == "video" && lec.DurationS > 0 {
			fields["duration_seconds"], _ = json.Marshal(lec.DurationS)
			break
		}
	}
	fields["files"], err = json.Marshal(files)
	if err != nil {
		return result, err
	}
	result.After, err = encodeLectureManifest(fields)
	return result, err
}

func (l *Service) lectureTimelineManifest(ctx context.Context, root *os.Root, lec store.Lecture, timeline string) (courseFileManifest, error) {
	result := courseFileManifest{Path: lec.Dir + "/lecture.json"}
	fields, raw, err := readLectureManifestFields(ctx, root, lec)
	if errors.Is(err, os.ErrNotExist) {
		manifest, err := l.lectureManifestSnapshot(ctx, root, lec)
		if err != nil {
			return result, err
		}
		manifest.Timeline = &timeline
		result.After, err = encodeLectureManifest(manifest)
		return result, err
	}
	if err != nil {
		return result, err
	}
	result.Before = raw
	fields["timeline"], _ = json.Marshal(timeline)
	result.After, err = encodeLectureManifest(fields)
	return result, err
}

// Update the portable note index after the Markdown and SQLite have committed.
// An unavailable manifest never turns a successful note edit into an error.
func (l *Service) updateLectureNotePaths(ctx context.Context, root *os.Root, lectureID, removed, added string) {
	if lectureID == "" {
		return
	}
	lec, err := l.Store.Lecture(ctx, lectureID)
	if err != nil || lec.Dir == "" || canvas.CheckedStudyDir(root, lec.Dir, false) != nil {
		return
	}
	fields, _, err := readLectureManifestFields(ctx, root, lec)
	rel := lec.Dir + "/lecture.json"
	if errors.Is(err, os.ErrNotExist) {
		if added == "" {
			return // A withdrawal does not initialize a manifest.
		}
		manifest, err := l.lectureManifestSnapshot(ctx, root, lec)
		if err != nil {
			return
		}
		data, err := encodeLectureManifest(manifest)
		if err != nil {
			return
		}
		if err := filecommit.Create(root, rel, bytes.NewReader(data), 0644); err != nil {
			log.Print("library: note saved, could not create portable lecture index")
		}
		return
	}
	if err != nil {
		return
	}
	var paths []string
	if declared, ok := fields["notes"]; ok && json.Unmarshal(declared, &paths) != nil {
		return
	}
	count := len(paths)
	if removed != "" {
		removed = strings.TrimPrefix(removed, lec.Dir+"/")
		paths = slices.DeleteFunc(paths, func(p string) bool { return p == removed })
	}
	changed := len(paths) != count
	if added != "" {
		added = strings.TrimPrefix(added, lec.Dir+"/")
		if !slices.Contains(paths, added) {
			paths = append(paths, added)
			changed = true
		}
	}
	if !changed {
		return
	}
	fields["notes"], _ = json.Marshal(paths)
	data, err := encodeLectureManifest(fields)
	if err == nil {
		err = filecommit.Replace(root, rel, bytes.NewReader(data), 0644)
	}
	if err != nil {
		log.Print("library: note saved, could not update portable lecture index")
	}
}

// WriteLectureJSON refreshes the portable index from committed library state.
func (l *Service) WriteLectureJSON(ctx context.Context, lectureID string) error {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return err
	}
	return l.writeLectureJSONLocked(ctx, lectureID)
}

// Callers already holding commits refresh only after their index commit settles.
func (l *Service) writeLectureJSONLocked(ctx context.Context, lectureID string) error {
	lec, err := l.Store.Lecture(ctx, lectureID)
	if err != nil || lec.Dir == "" {
		return err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := canvas.CheckedStudyDir(root, lec.Dir, false); err != nil {
		return err
	}
	fields, _, err := readLectureManifestFields(ctx, root, lec)
	if errors.Is(err, os.ErrNotExist) {
		fields = make(map[string]json.RawMessage)
	} else if err != nil {
		return err
	}

	manifest, err := l.lectureManifestSnapshot(ctx, root, lec)
	if err != nil {
		return err
	}
	owned, err := json.Marshal(manifest)
	if err != nil {
		return err
	}
	// Keep fields owned by other writers and retain the precision of their JSON.
	if err := json.Unmarshal(owned, &fields); err != nil {
		return err
	}
	after, err := encodeLectureManifest(fields)
	if err != nil {
		return err
	}
	return filecommit.Replace(root, lec.Dir+"/lecture.json", bytes.NewReader(after), 0644)
}

func lectureContainsAsset(dir, file string) bool {
	return canvasfiles.PortablePath(file) && strings.HasPrefix(file, dir+"/")
}
