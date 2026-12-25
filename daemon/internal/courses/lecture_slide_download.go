package courses

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const SlideDirectory = "slides"

const SlideIndexName = "index.json"

const slideInventorySchema = "coursive/slides@1"

type SlideDownload struct {
	Name      string
	TSec      int64
	IsKey     bool
	RemoteURL string
}

type SlideDownloadTarget struct {
	Destination string
	CachedBytes int64
}

type SlideInventory struct {
	Schema    string               `json:"schema"`
	LectureID string               `json:"lecture_id"`
	Items     []SlideInventoryItem `json:"items"`
}

type SlideInventoryItem struct {
	Idx   int    `json:"idx"`
	TSec  *int64 `json:"t_sec"`
	File  string `json:"file"`
	IsKey bool   `json:"is_key"`
}

type pendingSlideDownload struct {
	Dir      string
	oldDir   os.FileInfo
	OldIndex []byte
	cached   []os.FileInfo
	targets  []SlideDownloadTarget
	Mirror   *MirrorTx
	Lease    *os.File
}

func (l *Service) DownloadSlides(ctx context.Context, lectureID string, inputs []SlideDownload, fetch func([]SlideDownloadTarget) error) error {
	if len(inputs) == 0 {
		return fileProblem("该节次没有 PPT 快照")
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	pending, err := l.BeginSlideDownload(ctx, root, lectureID, inputs)
	if err != nil {
		return err
	}
	defer pending.Lease.Close()
	err = fetch(pending.targets)
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err == nil {
		err = l.publishSlideDownload(ctx, root, lectureID, inputs, pending)
	}
	pending.Mirror.Finish(ctx, err)
	return err
}

func (l *Service) BeginSlideDownload(ctx context.Context, root *os.Root, lectureID string, inputs []SlideDownload) (pendingSlideDownload, error) {
	var pending pendingSlideDownload
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return pending, err
	}
	course, lec, dir, err := l.ensureLectureLocked(ctx, lectureID)
	if err != nil {
		return pending, err
	}
	if !canvas.HasCleanCoursePath(course, dir) || path.Dir(dir) != course.Dir+"/materials" {
		return pending, canvas.ErrStudyInvalid
	}
	if err := canvas.CheckedStudyDir(root, dir, false); err != nil {
		return pending, err
	}
	pending.Dir = lec.Dir + "/" + SlideDirectory
	pending.oldDir, err = root.Lstat(pending.Dir)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return pending, err
	}
	if pending.oldDir != nil {
		if !pending.oldDir.IsDir() {
			return pending, canvas.ErrStudyInvalid
		}
		pending.OldIndex, err = MirrorFileBytes(root, pending.Dir+"/"+SlideIndexName)
		if err != nil {
			return pending, err
		}
	}
	pending.cached = make([]os.FileInfo, len(inputs))
	pending.targets = make([]SlideDownloadTarget, len(inputs))
	seen := make(map[string]bool)
	for i, input := range inputs {
		if !validSlideName(input.Name) || seen[input.Name] {
			return pending, canvas.ErrStudyInvalid
		}
		seen[input.Name] = true
		rel := pending.Dir + "/" + input.Name
		info, err := slideFile(root, rel)
		if err != nil {
			return pending, err
		}
		if info != nil && info.Size() > 0 {
			pending.cached[i] = info
			pending.targets[i].CachedBytes = info.Size()
		}
	}
	pending.Mirror, pending.Lease, err = l.BeginCoursewareStage(ctx, root, dir, slideDownloadStage)
	if err != nil {
		return pending, err
	}
	stage := pending.Mirror.J.CoursewareStage
	for _, child := range []string{stage + "/downloads", stage + "/output"} {
		if err := vault.At(root).Mkdir(child, 0700); err != nil {
			pending.Mirror.Finish(ctx, err)
			pending.Lease.Close()
			return pending, err
		}
	}
	for i, input := range inputs {
		pending.targets[i].Destination = l.Abs(stage + "/downloads/" + input.Name)
	}
	return pending, nil
}

func validSlideName(name string) bool {
	return canvasfiles.PortablePath(name) && path.Base(name) == name && !strings.HasPrefix(name, ".")
}

func slideFile(root *os.Root, rel string) (os.FileInfo, error) {
	info, err := root.Lstat(rel)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err == nil && !info.Mode().IsRegular() {
		return nil, canvas.FileChanged(rel)
	}
	return info, err
}

func (l *Service) publishSlideDownload(ctx context.Context, root *os.Root, lectureID string, inputs []SlideDownload, pending pendingSlideDownload) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	lec, err := l.Store.Lecture(ctx, lectureID)
	if err != nil {
		return err
	}
	if lec.Dir+"/"+SlideDirectory != pending.Dir || canvas.CheckedStudyDir(root, lec.Dir, false) != nil {
		return canvas.FileChanged(pending.Dir)
	}
	dir, err := root.Lstat(pending.Dir)
	if pending.oldDir == nil {
		if !errors.Is(err, os.ErrNotExist) {
			return canvas.FileChanged(pending.Dir)
		}
	} else if err != nil || !os.SameFile(pending.oldDir, dir) {
		return canvas.FileChanged(pending.Dir)
	}
	course, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return err
	}
	if !canvas.HasCleanCoursePath(course, lec.Dir) || path.Dir(lec.Dir) != course.Dir+"/materials" {
		return canvas.ErrStudyInvalid
	}

	mirror := pending.Mirror
	stage := mirror.J.CoursewareStage
	output := stage + "/output"
	inventory := SlideInventory{Schema: slideInventorySchema, LectureID: lectureID, Items: []SlideInventoryItem{}}
	slides := make([]store.Slide, 0, len(inputs))
	var ready []string
	var size int64
	for i, input := range inputs {
		row := store.Slide{Idx: i + 1, TSec: input.TSec, IsKey: input.IsKey, RemoteURL: input.RemoteURL}
		rel := pending.Dir + "/" + input.Name
		if expected := pending.cached[i]; expected != nil {
			got, err := slideFile(root, rel)
			if err != nil || got == nil || !os.SameFile(expected, got) || expected.Size() != got.Size() {
				return canvas.FileChanged(rel)
			}
			row.Path, size = rel, size+got.Size()
		} else {
			src := stage + "/downloads/" + input.Name
			info, err := slideFile(root, src)
			if err != nil {
				return err
			}
			if info != nil && info.Size() > 0 {
				if err := vault.At(root).Rename(src, output+"/"+input.Name); err != nil {
					return err
				}
				ready = append(ready, input.Name)
				row.Path, size = rel, size+info.Size()
			}
		}
		slides = append(slides, row)
		if row.Path != "" {
			inventory.Items = append(inventory.Items, SlideInventoryItem{Idx: row.Idx, TSec: &row.TSec, IsKey: row.IsKey, File: input.Name})
		}
	}
	if len(inventory.Items) == 0 {
		return fileProblem("没有下载到 PPT 快照")
	}
	index, err := json.MarshalIndent(inventory, "", "  ")
	if err != nil {
		return err
	}
	after := store.Asset{LectureID: lectureID, Kind: "slides", Path: pending.Dir, Bytes: size}
	after.Meta, _ = json.Marshal(map[string]int{"count": len(inventory.Items), "failed": len(inputs) - len(inventory.Items)})
	changes := []store.CourseAssetChange{{After: &after}}
	if current, err := l.Store.AssetAt(ctx, lectureID, "slides", pending.Dir); err == nil {
		changes[0].Before = &current
	} else if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	manifest, err := l.LectureAssetManifest(ctx, root, course, lec, changes, true)
	if err != nil {
		return err
	}
	if pending.oldDir == nil {
		if err := filecommit.PrivateBytes(root, output+"/"+SlideIndexName, index); err != nil {
			return err
		}
	}
	return l.Store.CommitSlideDownload(ctx, mirror.Token(), after, slides, func() error {
		if pending.oldDir == nil {
			if err := mirror.Move(root, output, pending.Dir); err != nil {
				return err
			}
		} else {
			for _, name := range ready {
				if err := mirror.PublishArtifactFile(root, output+"/"+name, pending.Dir+"/"+name, true, nil); err != nil {
					return err
				}
			}
			if err := mirror.ReplaceRooted(root, pending.Dir+"/"+SlideIndexName, pending.OldIndex, index); err != nil {
				return err
			}
		}
		if err := syncDir(l.Abs(pending.Dir)); err != nil {
			return err
		}
		if pending.oldDir == nil {
			if err := syncDir(l.Abs(lec.Dir)); err != nil {
				return err
			}
		}
		return mirror.ReplaceRooted(root, manifest.Path, manifest.Before, manifest.After)
	})
}
