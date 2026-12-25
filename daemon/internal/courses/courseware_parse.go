package courses

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

type parsePublication struct {
	inputHash string
	mirror    *MirrorTx
}

// CoursewareNeedingParse selects missing or stale parses, never unverified user text.
func (l *Service) CoursewareNeedingParse(ctx context.Context, lecture string) ([]store.Asset, error) {
	assets, err := l.Courseware(ctx, lecture)
	if err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	var pending []store.Asset
	for _, a := range assets {
		f, _, err := canvas.CoursewareInfo(a).OpenParsedMarkdown(ctx, root, a.Path)
		switch {
		case err == nil:
			f.Close()
		case errors.Is(err, canvas.ErrCoursewareUnverified):
			continue
		case errors.Is(err, canvas.ErrCoursewareUnparsed), errors.Is(err, canvas.ErrCoursewareStale), errors.Is(err, os.ErrNotExist):
			pending = append(pending, a)
		default:
			return nil, err
		}
	}
	return pending, nil
}

// GenerateCourseware parses a private copy and attaches the resulting files to
// the registered courseware only while the original still matches that copy.
// changed reports a persisted success or failure that can refresh the lecture.
func (l *Service) GenerateCourseware(ctx context.Context, a store.Asset, limit int64, parse func(file, out string) (int, string, error)) (changed bool, err error) {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return false, err
	}
	defer root.Close()
	original, err := canvas.CourseFileOpen(root, a.Path)
	if err != nil {
		return false, err
	}
	defer original.Close()
	fi, err := original.Stat()
	if err != nil {
		return false, err
	}
	if limit <= 0 || fi.Size() > limit {
		return false, canvas.ErrStudyLimit
	}
	l.Commits.Lock()
	if err := l.RecoverMirrors(ctx); err != nil {
		l.Commits.Unlock()
		return false, err
	}
	mirror, lease, err := l.BeginCoursewareStage(ctx, root, path.Dir(a.Path), ParseCoursewareStage)
	l.Commits.Unlock()
	if err != nil {
		return false, err
	}
	defer lease.Close()
	id := mirror.Token()
	stage := mirror.J.CoursewareStage
	defer func() {
		if mirror != nil {
			l.Commits.Lock()
			defer l.Commits.Unlock()
			mirror.Finish(ctx, err)
		}
	}()
	publication := parsePublication{mirror: mirror}
	input := path.Join(stage, path.Base(a.Path))
	copyFile, err := vault.At(root).OpenFile(input, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return false, err
	}
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(copyFile, h), io.LimitReader(canvas.CourseFileReader{Ctx: ctx, File: original}, limit+1))
	closeErr := copyFile.Close()
	original.Close()
	if err = errors.Join(err, closeErr); err != nil {
		return false, err
	}
	if n > limit {
		return false, canvas.ErrStudyLimit
	}
	if err := ctx.Err(); err != nil {
		return false, err
	}
	publication.inputHash = fmt.Sprintf("%x", h.Sum(nil))
	staged := stage + "/output"
	pages, mode, parseErr := parse(l.Abs(input), l.Abs(staged))
	vault.At(root).Remove(input)
	if err := ctx.Err(); err != nil {
		return false, err
	}
	at := time.Now().Unix()
	if parseErr != nil {
		// Keep a previously finished result available by its historical path.
		if previous := canvas.CoursewareInfo(a).Parse; previous != nil && previous.State == "done" {
			return false, parseErr
		}
		if err := l.SetParse(ctx, a, &canvas.ParseInfo{State: "failed", Mode: mode, Error: parseErr.Error(), At: at}); err != nil {
			return false, fmt.Errorf("保存解析状态失败，%w", errors.Join(parseErr, err))
		}
		return true, parseErr
	}

	f, err := canvas.CourseFileOpen(root, staged+"/full.md")
	if err != nil {
		return false, err
	}
	f.Close()
	info := &canvas.ParseInfo{State: "done", Pages: pages, Mode: mode, At: at, MD: path.Join(canvas.ParsedDir(a.Path), id, "full.md")}
	l.Commits.Lock()
	defer l.Commits.Unlock()
	err = l.setParse(ctx, a, info, &publication)
	mirror.Finish(ctx, err)
	mirror = nil
	if err != nil {
		return false, fmt.Errorf("保存解析状态失败，%w", err)
	}
	return true, nil
}
