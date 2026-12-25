package courses

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

type courseMeta struct {
	Description string          `json:"description,omitempty"`
	ID          string          `json:"id"`
	Title       string          `json:"title"`
	Alias       string          `json:"alias"`
	Teacher     string          `json:"teacher"`
	Teachers    json.RawMessage `json:"teachers"`
	College     string          `json:"college"`
	Term        string          `json:"term"`
	Source      string          `json:"source"`
	URL         string          `json:"source_url"`
}

func isoUnix(s string) int64 {
	if t, err := time.Parse(time.RFC3339, s); err == nil {
		return t.Unix()
	}
	return 0
}

// DiscoverCourseFolders checks external identities without crawling any media.
func (l *Service) DiscoverCourseFolders(ctx context.Context, courses []store.Course) (bool, error) {
	known := map[string]string{}
	for _, c := range courses {
		known[c.ID] = c.Dir
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return false, e
	}
	defer root.Close()
	g, e := spaces.Open(root)
	if e != nil {
		return false, e
	}
	for _, s := range g.Spaces {
		for _, src := range s.Sources {
			if known[src.CourseID] != s.Dir() {
				_, e := l.Reindex(ctx)
				return e == nil, e
			}
		}
	}
	return false, ctx.Err()
}

func (l *Service) reindexLectures(ctx context.Context, selected *sourceSelection) (int, error) {
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return 0, e
	}
	defer root.Close()
	if selected == nil {
		if e = l.Native.Refresh(root); e != nil {
			return 0, e
		}
	}
	g := l.Native.Snapshot()
	count := 0
	for _, s := range g.Spaces {
		if selected != nil && !selected.spaces[s.ID] {
			continue
		}
		for _, src := range s.Sources {
			if src.LectureID != "" {
				continue
			}
			var course store.Course
			if e = json.Unmarshal(src.Metadata, &course); e != nil {
				return count, e
			}
			if course.ID != src.CourseID {
				return count, spaces.ErrGraph
			}
			if course.URL == "" {
				var m courseMeta
				if e = json.Unmarshal(src.Metadata, &m); e != nil {
					return count, e
				}
				course.URL = m.URL
			}
			course.Dir = s.Dir()
			if e = l.Store.AdoptCourse(ctx, course); e != nil {
				return count, e
			}
			if e = l.Store.SetCourseDir(ctx, course.ID, s.Dir()); e != nil {
				return count, e
			}
		}
		for _, src := range s.Sources {
			if src.LectureID == "" || selected != nil && !selected.lectures[src.LectureID] {
				continue
			}
			if e = ctx.Err(); e != nil {
				return count, e
			}
			dir := g.Canvases[src.CanvasID].SourceDir(s)
			var lm LectureManifest
			if _, e := readLibraryManifest(ctx, root, dir+"/lecture.json", &lm); e != nil || lm.ID != src.LectureID || lm.CourseID != src.CourseID {
				lm = LectureManifest{}
				if e := json.Unmarshal(src.Metadata, &lm); e != nil {
					return count, e
				}
			}
			if lm.ID != src.LectureID || lm.CourseID != src.CourseID {
				return count, spaces.ErrGraph
			}
			lec := store.Lecture{ID: lm.ID, CourseID: lm.CourseID, Title: lm.Title, Order: lm.Order, Date: lm.Date, BeginAt: isoUnix(lm.BeginAt), EndAt: isoUnix(lm.EndAt), Lecturer: lm.Lecturer, Room: lm.Room, URL: lm.URL, HasPlayback: lm.DurationS > 0, DurationS: lm.DurationS, Dir: dir}
			if e = l.Store.AdoptLecture(ctx, lec); e != nil {
				return count, e
			}
			if e = l.Store.SetLectureDir(ctx, lec.ID, dir); e != nil {
				return count, e
			}
			lec, e = l.Store.Lecture(ctx, lec.ID)
			if e != nil {
				return count, e
			}
			n, e := l.reindexLectureAssets(ctx, root, lec, lm.Files)
			if e != nil {
				return count, e
			}
			count += n
			// Unedited imported lectures store their timeline directly in the
			// Space inventory. A later local manifest supersedes that binding.
			if lm.Timeline != nil && strings.HasPrefix(*lm.Timeline, "materials/") {
				if !canvasfiles.PortablePath(*lm.Timeline) {
					return count, spaces.ErrGraph
				}
				raw, err := MirrorFileBytes(root, sourceAssetPath(dir, *lm.Timeline))
				if err != nil {
					return count, err
				}
				if chapters := ParseTimeline(string(raw)); len(chapters) > 0 {
					if err = l.Store.ReplaceTimeline(ctx, lec.ID, chapters); err != nil {
						return count, err
					}
				}
			}
		}
	}
	return count, nil
}

func sourceAssetPath(dir, rel string) string {
	if strings.HasPrefix(rel, "materials/") {
		return path.Dir(path.Dir(dir)) + "/" + rel
	}
	return dir + "/" + rel
}

func (l *Service) reindexLectureAssets(ctx context.Context, root *os.Root, lecture store.Lecture, files []LectureManifestFile) (int, error) {
	// Only explicit inventories can withdraw a previous asset. Resolve old
	// directories before indexing a frame that may have moved to a new one.
	var declared map[string]string
	if files != nil && canvas.CheckedStudyDir(root, lecture.Dir, false) == nil {
		declared = make(map[string]string)
		for _, file := range files {
			fullPath := sourceAssetPath(lecture.Dir, file.Path)
			if !canvasfiles.PortablePath(file.Path) || file.Kind == "" || declared[fullPath] != "" {
				declared = nil
				break
			}
			declared[fullPath] = file.Kind
		}
	}
	if err := l.pruneMissingLectureAssets(ctx, root, lecture, declared); err != nil {
		return 0, err
	}

	count := 0
	var frames []store.Slide
	for _, file := range files {
		if file.Kind == "transcript" && file.Path == TranscriptSRT {
			continue // The SRT reader installs the segments with this asset.
		}
		if !canvasfiles.PortablePath(file.Path) {
			continue
		}
		asset := store.Asset{LectureID: lecture.ID, Kind: file.Kind, Path: sourceAssetPath(lecture.Dir, file.Path), Bytes: file.Bytes, Meta: file.Meta}
		// A migrated single frame may be relative to its lecture after
		// a manifest rewrite. Directory inventories still use index.json.
		if file.Kind == "slide" || file.Kind == "slides" && isFrame(root, asset.Path) {
			info, e := root.Lstat(asset.Path)
			if e != nil || !info.Mode().IsRegular() {
				continue
			}
			asset.Kind = "slides"
			asset.Bytes = info.Size()
			var frame store.Slide
			if len(file.Meta) > 0 {
				if e := json.Unmarshal(file.Meta, &frame); e != nil {
					return count, e
				}
			}
			if frame.Idx == 0 {
				frame.Idx = len(frames) + 1
			}
			frame.Path = asset.Path
			frames = append(frames, frame)
			if e := l.Store.PutAsset(ctx, asset); e != nil {
				return count, e
			}
			count++
			continue
		}
		if file.Kind == "slides" {
			frames, err := readSlideInventory(ctx, root, asset)
			if err != nil {
				continue
			}
			if err := l.Store.IndexSlideInventory(ctx, asset, frames); err != nil {
				return count, err
			}
			count++
			continue
		}
		if file.Kind == "video" || file.Kind == "transcript" {
			f, err := canvas.CourseFileOpen(root, asset.Path)
			if err != nil {
				continue
			}
			info, err := f.Stat()
			f.Close()
			if err != nil {
				continue
			}
			asset.Bytes = info.Size()
			if file.Kind == "transcript" && strings.EqualFold(path.Ext(asset.Path), ".srt") {
				reader, err := vault.OpenFile(root, asset.Path)
				if err != nil {
					return count, err
				}
				raw, err := io.ReadAll(io.LimitReader(reader, 32<<20+1))
				reader.Close()
				if err != nil {
					return count, err
				}
				if len(raw) > 32<<20 {
					return count, canvas.ErrStudyLimit
				}
				if err := l.Store.IndexTranscript(ctx, asset, ParseSRT(string(raw))); err != nil {
					return count, err
				}
				count++
				continue
			}
			if err := l.Store.PutAsset(ctx, asset); err != nil {
				return count, err
			}
			count++
			continue
		}
		if err := canvas.CheckedStudyDir(root, path.Dir(asset.Path), false); err != nil {
			continue
		}
		info, err := root.Lstat(asset.Path)
		if err != nil || (!info.Mode().IsRegular() && !info.IsDir()) {
			continue
		}
		if !info.IsDir() {
			asset.Bytes = info.Size()
		}
		if l.Store.PutAsset(ctx, asset) == nil {
			count++
		}
	}
	if len(frames) > 0 {
		return count, l.Store.ReplaceSlides(ctx, lecture.ID, frames)
	}
	return count, nil
}

// reindexLectureText reads the active lecture folder. Its pruning pass during
// manifest adoption handles confirmed withdrawals.
func (l *Service) reindexLectureText(ctx context.Context, selected *sourceSelection) (int, error) {
	dirs, err := l.Store.LectureDirectories(ctx)
	if err != nil || len(dirs) == 0 {
		return 0, err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return 0, err
	}
	defer root.Close()
	count := 0
	for _, folder := range dirs {
		if selected != nil && !selected.lectures[folder.ID] {
			continue
		}
		if err := ctx.Err(); err != nil {
			return count, err
		}
		rel := folder.Dir + "/lecture.json"
		if !canvas.IsStudyDir(path.Dir(rel)) {
			continue
		}
		var meta LectureManifest
		_, err := readLibraryManifest(ctx, root, rel, &meta)
		if err != nil || meta.ID != folder.ID || meta.CourseID != folder.CourseID {
			continue
		}
		written, err := l.reindexTranscript(ctx, root, folder.ID, folder.Dir, meta.Files)
		if err != nil {
			return count, err
		}
		if written {
			count++
		}
		written, err = l.reindexTimeline(ctx, root, folder.Dir, meta)
		if err != nil {
			return count, err
		}
		if written {
			count++
		}
	}
	return count, nil
}

// Portable inventory updates and file deletions may arrive in either order.
// Retire derived rows when both confirm the withdrawal.
func (l *Service) pruneMissingLectureAssets(ctx context.Context, root *os.Root, lecture store.Lecture, declared map[string]string) error {
	assets, err := l.Store.Assets(ctx, lecture.ID)
	if err != nil {
		return err
	}
	dir := lecture.Dir
	keepTranscript := declared == nil
	for _, kind := range declared {
		keepTranscript = keepTranscript || kind == "transcript"
	}
	hasTranscript := lecture.Segments > 0
	for _, a := range assets {
		// A restored index can predate the current layout. Once bound to a
		// native lecture, only Space paths can refer to bytes.
		if strings.HasPrefix(dir, "spaces/") && !strings.HasPrefix(a.Path, "spaces/") {
			if err := l.Store.DeleteAsset(ctx, lecture.ID, a.Kind, a.Path); err != nil {
				return err
			}
			continue
		}
		switch a.Kind {
		case "courseware":
			if strings.HasPrefix(a.Path, dir+"/courseware/") && canvasfiles.PortablePath(a.Path) && missingLectureFile(root, a.Path) {
				l.Store.DeleteAsset(ctx, lecture.ID, a.Kind, a.Path)
			}
		case "slides":
			if declared == nil || declared[a.Path] != "" || !lectureContainsAsset(dir, a.Path) {
				continue
			}
			if missingLectureFile(root, a.Path+"/"+SlideIndexName) {
				if err := l.Store.ForgetSlideInventory(ctx, a); err != nil {
					return err
				}
			}
		case "video":
			if declared != nil && declared[a.Path] == "" && lectureContainsAsset(dir, a.Path) && missingLectureFile(root, a.Path) {
				if err := l.Store.DeleteAsset(ctx, lecture.ID, a.Kind, a.Path); err != nil {
					return err
				}
			}
		case "transcript":
			hasTranscript = true
			keepTranscript = keepTranscript || !lectureContainsAsset(dir, a.Path) || !missingLectureFile(root, a.Path)
		}
	}
	if hasTranscript && !keepTranscript &&
		missingLectureFile(root, dir+"/"+TranscriptSRT) && missingLectureFile(root, dir+"/"+TranscriptMarkdown) {
		return l.Store.ReplaceTranscript(ctx, "", lecture.ID, nil, nil, nil)
	}
	return nil
}

func missingLectureFile(root *os.Root, rel string) bool {
	if err := canvas.CheckedStudyDir(root, path.Dir(rel), false); err != nil {
		return errors.Is(err, os.ErrNotExist)
	}
	_, err := root.Lstat(rel)
	return errors.Is(err, os.ErrNotExist)
}

func isFrame(root *os.Root, name string) bool {
	info, err := root.Lstat(name)
	return err == nil && info.Mode().IsRegular()
}

func readSlideInventory(ctx context.Context, root *os.Root, asset store.Asset) ([]store.Slide, error) {
	if err := canvas.CheckedStudyDir(root, asset.Path, false); err != nil {
		return nil, err
	}
	raw, err := canvas.ReadBoundedStudyFile(ctx, root, asset.Path+"/"+SlideIndexName)
	if err != nil {
		return nil, err
	}
	var index SlideInventory
	if err := json.Unmarshal(raw, &index); err != nil || index.Items == nil ||
		(index.Schema != "" && index.Schema != slideInventorySchema) ||
		(index.LectureID != "" && index.LectureID != asset.LectureID) {
		return nil, canvas.ErrStudyInvalid
	}
	seenIdx := make(map[int]bool)
	slides := make([]store.Slide, 0, len(index.Items))
	for _, item := range index.Items {
		if item.Idx <= 0 || seenIdx[item.Idx] || item.TSec == nil || !validSlideName(item.File) {
			return nil, canvas.ErrStudyInvalid
		}
		seenIdx[item.Idx] = true
		frame := store.Slide{Idx: item.Idx, TSec: *item.TSec, IsKey: item.IsKey}
		rel := asset.Path + "/" + item.File
		file, err := slideFile(root, rel)
		if err != nil {
			return nil, err
		}
		if file != nil && file.Size() > 0 {
			frame.Path = rel
		}
		slides = append(slides, frame)
	}
	return slides, nil
}
