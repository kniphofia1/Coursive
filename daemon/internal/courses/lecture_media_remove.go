package courses

import (
	"context"
	"errors"
	"maps"
	"os"
	"path"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func (l *Service) removeLectureMedia(ctx context.Context, lectureID, kind string) (int64, error) {
	// Hash before entering publication. A user replacement does not belong
	// to the download, even if its filename and length still match.
	preserved := map[string]bool{}
	if kind == "video" {
		g := l.Native.Snapshot()
		if b, ok := g.Lecture(lectureID); ok {
			s := g.Spaces[b.SpaceID]
			root, e := os.OpenRoot(l.Root)
			if e != nil {
				return 0, e
			}
			defer root.Close()
			assets, e := l.Store.Assets(ctx, lectureID)
			if e != nil {
				return 0, e
			}
			for _, asset := range assets {
				if asset.Kind != "video" {
					continue
				}
				rel := strings.TrimPrefix(asset.Path, s.Dir()+"/")
				m, e := g.ResolveMaterial(b.ID, rel)
				if e != nil {
					continue
				}
				hash, n, e := vault.Digest(ctx, root, asset.Path)
				if errors.Is(e, os.ErrNotExist) {
					continue
				}
				if e != nil {
					return 0, e
				}
				if n != m.Size || hash != m.Hash {
					preserved[asset.Path] = true
				}
			}
		}
	}
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return 0, err
	}
	lec, err := l.Store.Lecture(ctx, lectureID)
	if err != nil {
		return 0, err
	}
	if lec.Dir == "" {
		return 0, l.Store.CommitMediaRemoval(ctx, "", lectureID, kind, nil)
	}
	course, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return 0, err
	}
	if !canvas.HasCleanCoursePath(course, lec.Dir) || path.Dir(lec.Dir) != course.Dir+"/materials" {
		return 0, canvas.ErrStudyInvalid
	}
	assets, err := l.Store.Assets(ctx, lectureID)
	if err != nil {
		return 0, err
	}
	var changes []store.CourseAssetChange
	paths := make(map[string]struct{})
	if kind == "slides" {
		paths[lec.Dir+"/"+SlideDirectory] = struct{}{}
	} else {
		if _, busy := l.artifactDownloads[lec.Dir+"/"+DownloadedVideoFilename]; busy {
			return 0, canvas.FileChanged(lec.Dir + "/" + DownloadedVideoFilename)
		}
		// A canceled download can have a checkpoint before any asset is registered,
		// and a synced lecture can hold the standard file without one.
		paths[lec.Dir+"/"+DownloadedVideoFilename] = struct{}{}
		paths[lec.Dir+"/"+DownloadedVideoFilename+".part"] = struct{}{}
		paths[lec.Dir+"/"+DownloadedVideoFilename+".part.json"] = struct{}{}
	}
	for _, asset := range assets {
		if asset.Kind != kind {
			continue
		}
		if !canvas.HasCleanCoursePath(course, asset.Path) || !strings.HasPrefix(asset.Path, course.Dir+"/materials/") {
			return 0, canvas.ErrStudyInvalid
		}
		changes = append(changes, store.CourseAssetChange{Before: &asset})
		paths[asset.Path] = struct{}{}
		if kind == "video" {
			paths[asset.Path+".part"] = struct{}{}
			paths[asset.Path+".part.json"] = struct{}{}
		}
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return 0, err
	}
	defer root.Close()
	if err := canvas.CheckedStudyDir(root, lec.Dir, false); errors.Is(err, os.ErrNotExist) {
		return 0, l.Store.CommitMediaRemoval(ctx, "", lectureID, kind, nil)
	} else if err != nil {
		return 0, err
	}
	if kind == "slides" {
		lease, err := acquireArtifactLease(root, slideDownloadStage, lec.Dir)
		if err != nil {
			return 0, err
		}
		if lease == nil {
			return 0, canvas.FileChanged(lec.Dir + "/" + SlideDirectory)
		}
		defer lease.Close()
	}
	for name := range preserved {
		delete(paths, name)
	}
	files, err := l.lectureMediaRemovalFiles(root, lec.Dir, paths, kind == "slides")
	if err != nil {
		return 0, err
	}
	if kind == "slides" {
		for _, file := range files {
			// The standard slide directory may exist before its index is rebuilt.
			changes = append(changes, store.CourseAssetChange{Before: &store.Asset{
				LectureID: lectureID, Kind: kind, Path: file.path,
			}})
		}
	}
	manifest, err := l.LectureAssetManifest(ctx, root, course, lec, changes, true)
	if err != nil {
		return 0, err
	}
	return l.commitAssetRemoval(ctx, root, lec.Dir, files, manifest, func(token string, publish func() error) error {
		return l.Store.CommitMediaRemoval(ctx, token, lectureID, kind, publish)
	})
}

func (l *Service) lectureMediaRemovalFiles(root *os.Root, dir string, paths map[string]struct{}, slides bool) ([]assetRemovalFile, error) {
	var files []assetRemovalFile
	covered := make(map[string]bool)
nextPath:
	for _, rel := range slices.Sorted(maps.Keys(paths)) {
		if slides {
			for p := path.Dir(rel); p != dir && p != "." && p != "/"; p = path.Dir(p) {
				if covered[p] {
					continue nextPath // The whole slide tree will move as one unit.
				}
			}
		}
		file, err := l.readAssetRemovalFile(root, rel, slides)
		if err != nil {
			return nil, err
		}
		if file.info != nil {
			files = append(files, file)
			covered[rel] = slides
		}
	}
	return files, nil
}
