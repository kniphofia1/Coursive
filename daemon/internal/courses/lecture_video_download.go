package courses

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// The downloader reserves this destination and its checkpoint suffixes.
const DownloadedVideoFilename = "video.mp4"

type LectureVideoMetadata struct {
	Stream    string `json:"stream"`
	DurationS int64  `json:"duration"`
	Thumb     string `json:"-"`
}

// DownloadVideo keeps transfer IO outside the library lock. The downloader
// presents a closed part or an existing recording for publication.
func (l *Service) DownloadVideo(ctx context.Context, lectureID string, metadata LectureVideoMetadata, fetch func(dest string, publish func(ready string) error) error) error {
	rel, err := l.reserveVideoDownload(ctx, lectureID)
	if err != nil {
		return err
	}
	defer l.releaseArtifactDownload(rel)
	dest := l.Abs(rel)
	err = fetch(dest, func(ready string) error {
		switch ready {
		case dest:
			return l.publishVideoDownload(ctx, lectureID, rel, rel, metadata)
		case dest + ".part":
			return l.publishVideoDownload(ctx, lectureID, rel, rel+".part", metadata)
		default:
			return canvas.ErrStudyInvalid
		}
	})
	if err != nil {
		return err
	}
	return l.PublishDownloadedMaterial(ctx, lectureID, rel, true)
}

func (l *Service) reserveVideoDownload(ctx context.Context, id string) (string, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return "", err
	}
	course, lec, dir, err := l.ensureLectureLocked(ctx, id)
	if err != nil {
		return "", err
	}
	if !canvas.HasCleanCoursePath(course, lec.Dir) || path.Dir(lec.Dir) != course.Dir+"/materials" {
		return "", canvas.ErrStudyInvalid
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return "", err
	}
	defer root.Close()
	if err := canvas.CheckedStudyDir(root, dir, false); err != nil {
		return "", err
	}
	rel := dir + "/" + DownloadedVideoFilename
	for _, p := range []string{rel, rel + ".part", rel + ".part.json"} {
		if info, err := root.Lstat(p); err == nil {
			if !info.Mode().IsRegular() {
				return "", canvas.FileChanged(p)
			}
		} else if !errors.Is(err, os.ErrNotExist) {
			return "", err
		}
	}
	return rel, l.reserveArtifactDownloadLocked(rel)
}

func (l *Service) publishVideoDownload(ctx context.Context, id, rel, ready string, metadata LectureVideoMetadata) error {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return err
	}
	lec, err := l.Store.Lecture(ctx, id)
	if err != nil {
		return err
	}
	course, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return err
	}
	if rel != lec.Dir+"/"+DownloadedVideoFilename || !canvas.HasCleanCoursePath(course, rel) || path.Dir(lec.Dir) != course.Dir+"/materials" {
		return canvas.FileChanged(rel)
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	f, err := canvas.CourseFileOpen(root, ready)
	if err != nil {
		return err
	}
	info, err := f.Stat()
	f.Close()
	if err != nil {
		return err
	}
	if info.Size() == 0 {
		return fileProblem("下载的录像为空")
	}
	var before *store.Asset
	current, err := l.Store.AssetAt(ctx, id, "video", rel)
	if err == nil {
		before = &current
	} else if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	after := store.Asset{LectureID: id, Kind: "video", Path: rel, Bytes: info.Size()}
	if ready == rel && before != nil {
		after.Meta, err = cachedVideoMetadata(before.Meta, metadata)
	} else {
		after.Meta, err = json.Marshal(metadata)
	}
	if err != nil {
		return err
	}
	durationBefore, thumbBefore := lec.DurationS, lec.Thumb
	if metadata.DurationS > 0 {
		lec.DurationS = metadata.DurationS
	}
	changes := []store.CourseAssetChange{{Before: before, After: &after}}
	manifest, err := l.LectureAssetManifest(ctx, root, course, lec, changes, true)
	if err != nil {
		return err
	}
	if ready == rel && before != nil && before.Bytes == after.Bytes && bytes.Equal(before.Meta, after.Meta) &&
		lec.DurationS == durationBefore && (metadata.Thumb == "" || metadata.Thumb == thumbBefore) &&
		bytes.Equal(manifest.Before, manifest.After) {
		return nil
	}
	mirror := l.BeginMirror()
	err = l.Store.CommitVideoDownload(ctx, mirror.Token(), after, metadata.DurationS, metadata.Thumb, func() error {
		current, err := root.Lstat(ready)
		if err != nil || !os.SameFile(info, current) {
			return canvas.FileChanged(ready)
		}
		if err := mirror.PublishArtifactFile(root, ready, rel, true, nil); err != nil {
			return err
		}
		return mirror.ReplaceRooted(root, manifest.Path, manifest.Before, manifest.After)
	})
	mirror.Finish(ctx, err)
	return err
}

func cachedVideoMetadata(raw json.RawMessage, fallback LectureVideoMetadata) (json.RawMessage, error) {
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil || fields == nil {
		return nil, canvas.ErrStudyInvalid
	}
	var recorded LectureVideoMetadata
	if err := json.Unmarshal(raw, &recorded); err != nil {
		return nil, canvas.ErrStudyInvalid
	}
	if recorded.Stream == "" {
		fields["stream"], _ = json.Marshal(fallback.Stream)
	}
	if fallback.DurationS > 0 || recorded.DurationS <= 0 {
		fields["duration"], _ = json.Marshal(fallback.DurationS)
	}
	return json.Marshal(fields)
}
