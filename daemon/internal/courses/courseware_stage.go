package courses

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
	"path"
	"regexp"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

type coursewareStageKind string

const (
	ParseCoursewareStage  coursewareStageKind = "parse"
	UploadCoursewareStage coursewareStageKind = "upload"
	RemoveArtifactStage   coursewareStageKind = "remove"
	slideDownloadStage    coursewareStageKind = "slides"
)

var coursewareStageKinds = [...]coursewareStageKind{ParseCoursewareStage, UploadCoursewareStage, RemoveArtifactStage}

// The lock file stays in place so every process acquires the same lock.
// A nil file with no error means a worker or recovery holds it.
func acquireArtifactLease(root *os.Root, kind coursewareStageKind, parent string) (*os.File, error) {
	leasePath := ".courseware-" + string(kind) + ".lock"
	if kind == slideDownloadStage {
		leasePath = fmt.Sprintf(".slides-download-%x.lock", sha256.Sum256([]byte(parent)))
	}
	return AcquireLibraryLease(root, leasePath)
}

func AcquireLibraryLease(root *os.Root, leasePath string) (*os.File, error) {
	info, err := root.Lstat(leasePath)
	if err == nil && !info.Mode().IsRegular() {
		return nil, canvas.ErrStudyInvalid
	}
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	f, err := vault.At(root).OpenFile(leasePath, os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return nil, err
	}
	locked, err := lockLibraryLease(f)
	if !locked {
		f.Close()
		return nil, err
	}
	info, err = root.Lstat(leasePath)
	if err == nil {
		var held os.FileInfo
		held, err = f.Stat()
		if err == nil && (!info.Mode().IsRegular() || !os.SameFile(info, held)) {
			err = canvas.ErrStudyConflict
		}
	}
	if err != nil {
		f.Close()
		return nil, err
	}
	return f, nil
}

func (kind coursewareStageKind) StagePath(parent, id string) string {
	return path.Join(parent, "."+string(kind)+"-"+id+".tmp")
}

// Keep the existing courseware_stage wire field for journals from older builds.
// Media can reserve scratch directly inside the lecture directory.
func coursewareStageFor(j Journal) (coursewareStageKind, error) {
	parent := path.Dir(j.CoursewareStage)
	if coursewareStageID.MatchString(j.Token) && strings.HasPrefix(parent, "spaces/") {
		lectureDir := strings.Count(parent, "/") == 3 && path.Base(path.Dir(parent)) == "materials" && canvasfiles.PortablePath(parent)
		if lectureDir && slideDownloadStage.StagePath(parent, j.Token) == j.CoursewareStage {
			return slideDownloadStage, nil
		}
		for _, kind := range coursewareStageKinds {
			courseware := strings.Contains(parent+"/", "/courseware/")
			lectureRemoval := kind == RemoveArtifactStage && lectureDir
			if (courseware || lectureRemoval) && kind.StagePath(parent, j.Token) == j.CoursewareStage {
				return kind, nil
			}
		}
	}
	return "", fmt.Errorf("%w: invalid artifact stage in journal %s", canvas.ErrStudyInvalid, j.Token)
}

var coursewareStageID = regexp.MustCompile(`^[0-9]{8}-[0-9a-f]{12}$`)

// beginCoursewareStage reserves scratch before any payload is written. The
// caller holds commits and keeps the returned lease through settlement.
func (l *Service) BeginCoursewareStage(ctx context.Context, root *os.Root, parent string, kind coursewareStageKind) (*MirrorTx, *os.File, error) {
	if err := ctx.Err(); err != nil {
		return nil, nil, err
	}
	mirror := l.BeginMirror()
	mirror.J.CoursewareStage = kind.StagePath(parent, mirror.Token())
	if _, err := coursewareStageFor(mirror.J); err != nil {
		return nil, nil, err
	}
	lease, err := acquireArtifactLease(root, kind, parent)
	if err != nil {
		return nil, nil, err
	}
	if lease == nil {
		return nil, nil, fmt.Errorf("%w：另一项资料操作正在进行，请稍后重试", canvas.ErrStudyConflict)
	}
	if err = ctx.Err(); err == nil {
		err = vacantCoursePath(root, mirror.J.CoursewareStage)
	}
	if err == nil {
		err = mirror.Save()
	}
	if err != nil {
		lease.Close()
		return nil, nil, err
	}
	if err := vault.At(root).Mkdir(mirror.J.CoursewareStage, 0o700); err != nil {
		err = errors.Join(err, l.dropJournal(context.WithoutCancel(ctx), mirror.Token()))
		lease.Close()
		return nil, nil, err
	}
	return mirror, lease, nil
}

func (l *Service) DiscardCoursewareStage(stage string) error {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := canvas.CheckedStudyDir(root, path.Dir(stage), false); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		return err
	}
	info, err := root.Lstat(stage)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if !info.IsDir() {
		return canvas.ErrStudyInvalid
	}
	return vault.At(root).RemoveAll(stage)
}

// The initial read can predate a publisher's final journal update.
func (l *Service) recoverCoursewareMirror(ctx context.Context, journals *os.Root, discovered Journal) error {
	kind, err := coursewareStageFor(discovered)
	if err != nil {
		return err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	lease, err := acquireArtifactLease(root, kind, path.Dir(discovered.CoursewareStage))
	if err != nil || lease == nil {
		return err
	}
	defer lease.Close()
	j, err := readMirrorJournal(journals, discovered.Token)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if j.CoursewareStage != discovered.CoursewareStage {
		return canvas.ErrStudyConflict
	}
	return l.recoverMirror(ctx, journals, j)
}
