package courses

import (
	"bytes"
	"context"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// RemoveCourseware removes the requested original and its derived files.
func (l *Service) RemoveCourseware(ctx context.Context, lectureID, rel string) (int64, error) {
	if rel == "" {
		return 0, fileProblem("没有这个课件")
	}
	return l.removeCourseware(ctx, lectureID, rel, false)
}

func (l *Service) removeCourseware(ctx context.Context, lectureID, selected string, parsedOnly bool) (int64, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return 0, err
	}
	lec, err := l.Store.Lecture(ctx, lectureID)
	if err != nil {
		return 0, err
	}
	assets, err := l.Courseware(ctx, lectureID)
	if err != nil {
		return 0, err
	}
	if selected != "" {
		var match []store.Asset
		for _, a := range assets {
			if a.Path == selected {
				match = []store.Asset{a}
				break
			}
		}
		if len(match) == 0 {
			return 0, fileProblem("没有这个课件")
		}
		assets = match
	}
	if len(assets) == 0 {
		return 0, nil
	}
	course, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return 0, err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return 0, err
	}
	defer root.Close()

	parent := lec.Dir + "/courseware"
	var changes []store.CourseAssetChange
	var files []assetRemovalFile
	for _, a := range assets {
		if !canvas.HasCleanCoursePath(course, a.Path) || !strings.HasPrefix(a.Path, parent+"/") {
			return 0, canvas.ErrStudyInvalid
		}
		change := store.CourseAssetChange{Before: &a}
		if parsedOnly {
			after, err := coursewareWithParse(a, nil, "")
			if err != nil {
				return 0, err
			}
			if !bytes.Equal(a.Meta, after.Meta) {
				change.After = &after
				changes = append(changes, change)
			}
		} else {
			changes = append(changes, change)
			file, err := l.readAssetRemovalFile(root, a.Path, false)
			if err != nil {
				return 0, err
			}
			if file.info != nil {
				files = append(files, file)
			}
		}
		file, err := l.readAssetRemovalFile(root, canvas.ParsedDir(a.Path), true)
		if err != nil {
			return 0, err
		}
		if file.info != nil {
			files = append(files, file)
		}
	}
	if len(changes) == 0 && len(files) == 0 {
		return 0, nil
	}
	manifest, err := l.LectureAssetManifest(ctx, root, course, lec, changes, true)
	if err != nil {
		return 0, err
	}
	return l.commitAssetRemoval(ctx, root, parent, files, manifest, func(token string, publish func() error) error {
		return l.Store.CommitCourseFiles(ctx, token, changes, nil, publish)
	})
}
