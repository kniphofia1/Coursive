package courses

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

type assetRemovalFile struct {
	path string
	info os.FileInfo
	size int64
}

// The caller holds commits. SQLite's token is the single commit point for the
// staged files, the lecture manifest and the rows changed by commit.
func (l *Service) commitAssetRemoval(ctx context.Context, root *os.Root, parent string, files []assetRemovalFile, manifest courseFileManifest, commit func(string, func() error) error) (int64, error) {
	var mirror *MirrorTx
	var err error
	if len(files) != 0 {
		var lease *os.File
		mirror, lease, err = l.BeginCoursewareStage(ctx, root, parent, RemoveArtifactStage)
		if err != nil {
			return 0, err
		}
		defer lease.Close()
	} else {
		mirror = l.BeginMirror()
	}
	err = commit(mirror.Token(), func() error {
		for i, f := range files {
			current, err := root.Lstat(f.path)
			if err != nil || !os.SameFile(f.info, current) {
				return canvas.FileChanged(f.path)
			}
			to := fmt.Sprintf("%s/item-%d", mirror.J.CoursewareStage, i)
			if err := mirror.Move(root, f.path, to); err != nil {
				return err
			}
		}
		if err := mirror.ReplaceRooted(root, manifest.Path, manifest.Before, manifest.After); err != nil {
			return err
		}
		paths := map[string]bool{}
		for _, f := range files {
			paths[f.path] = true
		}
		mirror.catalogCommit, err = l.Native.PrepareRemoval(paths, mirror.PublishJSON)
		return err
	})
	if err != nil {
		mirror.Finish(ctx, err)
		return 0, err
	}
	if mirror.catalogCommit != nil {
		defer mirror.catalogCommit(true)
	}
	// Account for freed bytes after the owned scratch has been removed.
	if err := l.SettleMirror(context.WithoutCancel(ctx), mirror.J, true); err != nil {
		return 0, err
	}
	var freed int64
	for _, f := range files {
		freed += f.size
	}
	return freed, nil
}

func (l *Service) readAssetRemovalFile(root *os.Root, rel string, directory bool) (assetRemovalFile, error) {
	var file assetRemovalFile
	if err := canvas.CheckedStudyDir(root, path.Dir(rel), false); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return file, nil
		}
		return file, err
	}
	info, err := root.Lstat(rel)
	switch {
	case os.IsNotExist(err):
		return file, nil
	case err != nil:
		return file, err
	case directory && !info.IsDir(), !directory && !info.Mode().IsRegular():
		return file, canvas.FileChanged(rel)
	}
	file = assetRemovalFile{path: rel, info: info}
	if !directory {
		file.size = info.Size()
		return file, nil
	}
	err = l.Commits.Outside(func() error {
		return fs.WalkDir(root.FS(), rel, func(_ string, entry fs.DirEntry, err error) error {
			if err != nil || !entry.Type().IsRegular() {
				return err
			}
			info, err := entry.Info()
			if err == nil {
				file.size += info.Size()
			}
			return err
		})
	})
	if err == nil {
		current, e := root.Lstat(rel)
		if e != nil || !os.SameFile(info, current) || !info.ModTime().Equal(current.ModTime()) {
			return file, canvas.FileChanged(rel)
		}
	}
	return file, err
}
