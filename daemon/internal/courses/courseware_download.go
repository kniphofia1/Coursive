package courses

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

// DownloadCourseware reserves the actual destination while fetch transfers
// bytes. Fetch calls publish with either the closed part or a cached original.
func (l *Service) DownloadCourseware(ctx context.Context, lecture, name, displayName string, fetch func(dest string, publish func(ready string) error) error) error {
	planned, err := l.reserveCoursewareDownload(ctx, lecture, name)
	if err != nil {
		return err
	}
	defer l.releaseArtifactDownload(planned.path)
	dest := l.Abs(planned.path)
	err = fetch(dest, func(ready string) error {
		source := planned.path
		if ready == dest+".part" {
			source += ".part"
		} else if ready != dest {
			return canvas.ErrStudyInvalid
		}
		l.Commits.Lock()
		defer l.Commits.Unlock()
		if err := l.RecoverMirrors(ctx); err != nil {
			return err
		}
		current, err := l.coursewareDownloadDestination(ctx, lecture, name)
		if err != nil {
			return err
		}
		if current.path != planned.path || current.lecture.ID != planned.lecture.ID ||
			(current.asset == nil) != (planned.asset == nil) ||
			(current.asset != nil && current.asset.CreatedAt != planned.asset.CreatedAt) {
			return canvas.FileChanged(planned.path)
		}
		root, err := os.OpenRoot(l.Root)
		if err != nil {
			return err
		}
		defer root.Close()
		mirror := l.BeginMirror()
		_, err = l.publishCoursewareOriginal(ctx, root, mirror, current, source, canvas.CoursewareMeta{Name: displayName}, nil)
		mirror.Finish(ctx, err)
		return err
	})
	if err != nil {
		return err
	}
	return l.PublishDownloadedMaterial(ctx, lecture, planned.path, false)
}

func (l *Service) reserveCoursewareDownload(ctx context.Context, lecture, name string) (coursewareDestination, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return coursewareDestination{}, err
	}
	if _, _, _, err := l.ensureLectureLocked(ctx, lecture); err != nil {
		return coursewareDestination{}, err
	}
	target, err := l.coursewareDownloadDestination(ctx, lecture, name)
	if err != nil {
		return target, err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return target, err
	}
	defer root.Close()
	if err := canvas.CheckedStudyDir(root, path.Dir(target.path), true); err != nil {
		return target, err
	}
	return target, l.reserveArtifactDownloadLocked(target.path)
}

func (l *Service) coursewareDownloadDestination(ctx context.Context, lecture, name string) (coursewareDestination, error) {
	var target coursewareDestination
	lec, err := l.Store.Lecture(ctx, lecture)
	if err != nil {
		return target, err
	}
	course, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return target, err
	}
	rel := lec.Dir + "/courseware/" + name
	if name == "" || path.Base(name) != name || !canvas.HasCleanCoursePath(course, rel) {
		return target, canvas.ErrStudyInvalid
	}
	target = coursewareDestination{course: course, lecture: lec, path: rel}
	a, err := l.Store.CoursewareAt(ctx, lecture, rel)
	if err == nil {
		target.asset = &a
		return target, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return target, err
	}
	a, err = l.formerCourseware(ctx, rel)
	if errors.Is(err, sql.ErrNoRows) {
		return target, nil
	}
	if err != nil {
		return target, err
	}
	owner, err := l.Store.Lecture(ctx, a.LectureID)
	if err != nil {
		return target, err
	}
	if owner.CourseID != course.ID {
		return target, canvas.ErrStudyInvalid
	}
	target.lecture, target.path, target.asset = owner, a.Path, &a
	return target, nil
}
