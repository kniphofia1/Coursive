package courses

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func readCourseReceipt(root *os.Root, id string) (courseFileReceipt, []byte, error) {
	var r courseFileReceipt
	if !courseBatchID.MatchString(id) {
		return r, nil, canvas.ErrStudyInvalid
	}
	dir, err := root.Lstat(CourseBatchDir)
	if err != nil {
		return r, nil, err
	}
	if !dir.IsDir() || dir.Mode()&os.ModeSymlink != 0 {
		return r, nil, canvas.ErrStudyInvalid
	}
	rel := CourseReceiptPath(id)
	st, err := root.Lstat(rel)
	if err != nil {
		return r, nil, err
	}
	if !st.Mode().IsRegular() || st.Size() > 12<<20 {
		return r, nil, canvas.ErrStudyInvalid
	}
	b, err := root.ReadFile(rel)
	if err != nil {
		return r, nil, err
	}
	if err := json.Unmarshal(b, &r); err != nil || r.ID != id || len(r.Changes) == 0 || len(r.Changes) > 24 {
		return r, nil, canvas.ErrStudyInvalid
	}
	return r, b, nil
}

type courseFileManifest struct {
	Path          string
	Before, After []byte
}

// openCourseBatch runs with commits held. A receipt is authoritative only
// after journal recovery and only when the batch has no unresolved conflict.
func (l *Service) openCourseBatch(ctx context.Context, id string) (*os.Root, error) {
	if !courseBatchID.MatchString(id) {
		return nil, canvas.ErrStudyInvalid
	}
	if err := l.RecoverMirrors(ctx); err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	if err := checkCourseBatchConflict(root, id); err != nil {
		root.Close()
		return nil, err
	}
	return root, nil
}

func checkCourseBatchConflict(root *os.Root, id string) error {
	dir, err := openMirrorJournalDirectory(root, false)
	if err != nil || dir == nil {
		return err
	}
	defer dir.Close()
	entries, err := fs.ReadDir(dir.FS(), ".")
	if err != nil {
		return err
	}
	for _, entry := range entries {
		stem, retained := strings.CutSuffix(entry.Name(), ".conflict")
		if retained && (stem == id || strings.HasPrefix(stem, id+".")) {
			return canvas.FileChanged("文件已保留。请在资料库运行「从文件重建索引」，查看冲突路径并重试恢复")
		}
	}
	return nil
}

func (l *Service) CourseFileBatchState(ctx context.Context, id string) (string, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	root, err := l.openCourseBatch(context.WithoutCancel(ctx), id)
	if err != nil {
		return "", err
	}
	defer root.Close()
	r, _, err := readCourseReceipt(root, id)
	if err == nil {
		return r.State, nil
	}
	if !os.IsNotExist(err) {
		return "", err
	}
	if _, pending := l.pendingCourseBatches[id]; pending {
		return "pending", nil
	}
	return "missing", nil
}

func (l *Service) CommitCourseFileBatch(ctx context.Context, id string, undo bool) (CourseFileBatch, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	ctx = context.WithoutCancel(ctx)
	root, err := l.openCourseBatch(ctx, id)
	if err != nil {
		return CourseFileBatch{}, err
	}
	defer root.Close()
	if err := PruneCourseReceipts(root, time.Now()); err != nil {
		return CourseFileBatch{}, err
	}
	r, pending := l.pendingCourseBatches[id]
	var previous []byte
	if !pending {
		r, previous, err = readCourseReceipt(root, id)
		if os.IsNotExist(err) {
			return r.CourseFileBatch, canvas.FileChanged("批次已失效，请重新预览")
		}
		if err != nil {
			return r.CourseFileBatch, err
		}
	}
	want, result := "pending", "applied"
	if undo {
		want, result = "applied", "undone"
	}
	if r.State == result {
		return r.CourseFileBatch, nil
	}
	if r.State != want || (!undo && time.Since(time.Unix(r.Created, 0)) > time.Hour) {
		return r.CourseFileBatch, canvas.FileChanged("整理批次")
	}
	course, err := l.Store.Course(ctx, r.CourseID)
	if err != nil {
		return r.CourseFileBatch, err
	}
	changes := slices.Clone(r.Changes)
	if undo {
		for i := range changes {
			c := &changes[i]
			c.From, c.To = c.To, c.From
			c.BeforeAsset, c.AfterAsset = c.AfterAsset, c.BeforeAsset
			c.Version, c.AfterVersion = c.AfterVersion, c.Version
			c.OldBody, c.NewBody = c.NewBody, c.OldBody
			c.OldText, c.NewText = c.NewText, c.OldText
			if c.AfterAsset != nil {
				// Keep links created during the interval before undo.
				a := *c.AfterAsset
				metadata, _, err := coursewareMetadataWithFormerPath(a.Meta, c.From, c.To)
				if err != nil {
					return r.CourseFileBatch, err
				}
				a.Meta, err = json.Marshal(metadata)
				if err != nil {
					return r.CourseFileBatch, err
				}
				c.AfterAsset = &a
			}
		}
	}
	jobs, err := l.Store.Jobs(ctx, "queued", "running", "paused")
	if err != nil {
		return r.CourseFileBatch, err
	}
	for _, job := range jobs {
		if slices.Contains(r.Lectures, job.LectureID) && job.Kind == "parse" {
			return r.CourseFileBatch, fmt.Errorf("%w：请等该节课件解析完成后重试", canvas.ErrStudyConflict)
		}
	}
	var assets []store.CourseAssetChange
	var notes []store.CourseNoteChange
	for _, c := range changes {
		if err := l.checkCourseFileChange(ctx, root, course, c); err != nil {
			return r.CourseFileBatch, err
		}
		if c.BeforeAsset != nil || c.AfterAsset != nil {
			assets = append(assets, store.CourseAssetChange{Before: c.BeforeAsset, After: c.AfterAsset})
		}
		if c.NoteID != "" {
			notes = append(notes, store.CourseNoteChange{ID: c.NoteID, Path: c.From, Before: c.OldBody, After: c.NewBody})
		}
	}
	manifests, err := l.courseFileManifests(ctx, root, course, r.Lectures, assets)
	if err != nil {
		return r.CourseFileBatch, err
	}
	for _, c := range changes {
		if err := canvas.CheckedStudyDir(root, path.Dir(c.To), true); err != nil {
			return r.CourseFileBatch, err
		}
	}
	if err := EnsureReceiptDir(root); err != nil {
		return r.CourseFileBatch, err
	}
	r.State = result
	receipt, err := json.Marshal(r)
	if err != nil {
		return r.CourseFileBatch, err
	}
	mirror := l.BeginMirror()
	mirror.J.BatchID = id
	err = l.Store.CommitCourseFiles(ctx, mirror.Token(), assets, notes, func() error {
		for _, c := range changes {
			hash, _, err := canvas.CourseFileVersion(ctx, root, c.From)
			if err != nil || hash != c.Version {
				return canvas.FileChanged(c.From)
			}
			if c.From == c.To {
				if err := mirror.ReplaceRooted(root, c.From, c.OldText, c.NewText); err != nil {
					return err
				}
				continue
			}
			if err := mirror.Move(root, c.From, c.To); err != nil {
				return err
			}
			if c.ParseTree {
				if err := mirror.Move(root, canvas.ParsedDir(c.From), canvas.ParsedDir(c.To)); err != nil {
					return err
				}
			}
		}
		for _, m := range manifests {
			if b, err := root.ReadFile(m.Path); err != nil || vault.MaterialHash(b) != vault.MaterialHash(m.Before) {
				return canvas.FileChanged(m.Path)
			}
			if err := mirror.ReplaceRooted(root, m.Path, m.Before, m.After); err != nil {
				return err
			}
		}
		return mirror.ReplaceRooted(root, CourseReceiptPath(id), previous, receipt)
	})
	mirror.Finish(ctx, err)
	if err != nil {
		r.State = want
	} else {
		delete(l.pendingCourseBatches, id)
	}
	return r.CourseFileBatch, err
}

func (l *Service) checkCourseFileChange(ctx context.Context, root *os.Root, course store.Course, c courseFileChange) error {
	if !canvas.HasCleanCoursePath(course, c.From) || !canvas.HasCleanCoursePath(course, c.To) {
		return canvas.ErrStudyInvalid
	}
	hash, _, err := canvas.CourseFileVersion(ctx, root, c.From)
	if err != nil || hash != c.Version {
		return canvas.FileChanged(c.From)
	}
	if c.From == c.To {
		return nil
	}
	for _, a := range []*store.Asset{c.BeforeAsset, c.AfterAsset} {
		if a == nil {
			continue
		}
		lecture, err := l.Store.Lecture(ctx, a.LectureID)
		if err != nil || lecture.CourseID != course.ID || !strings.HasPrefix(a.Path, lecture.Dir+"/courseware/") ||
			(a == c.BeforeAsset && a.Path != c.From) || (a == c.AfterAsset && a.Path != c.To) {
			return canvas.FileChanged(a.Path)
		}
	}
	if c.BeforeAsset != nil {
		current, err := l.CoursewareAt(ctx, c.BeforeAsset.LectureID, c.From)
		if err != nil || !sameCoursewareMetadata(current.Meta, c.BeforeAsset.Meta) {
			return canvas.FileChanged(c.From)
		}
		info, err := root.Lstat(canvas.ParsedDir(c.From))
		if c.ParseTree {
			if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
				return canvas.FileChanged(c.From)
			}
		} else if !os.IsNotExist(err) {
			return canvas.FileChanged(c.From)
		}
	}
	if err := vacantCoursePath(root, c.To); err != nil {
		return err
	}
	if err := vacantCoursePath(root, canvas.ParsedDir(c.To)); err != nil {
		return err
	}
	alias, err := l.Store.CoursewareAlias(ctx, c.To)
	if err == nil && (c.BeforeAsset == nil || alias.Path != c.BeforeAsset.Path) {
		return canvas.FileChanged(c.To)
	}
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	return nil
}

func (l *Service) courseFileManifests(ctx context.Context, root *os.Root, course store.Course, lectures []string, changes []store.CourseAssetChange) ([]courseFileManifest, error) {
	out := make([]courseFileManifest, 0, len(lectures))
	for _, id := range lectures {
		lec, err := l.Store.Lecture(ctx, id)
		if err != nil || lec.CourseID != course.ID || !canvas.HasCleanCoursePath(course, lec.Dir) {
			return nil, canvas.ErrStudyInvalid
		}
		manifest, err := l.LectureAssetManifest(ctx, root, course, lec, changes, false)
		if errors.Is(err, os.ErrNotExist) {
			return nil, canvas.ErrStudyInvalid
		}
		if err != nil {
			return nil, err
		}
		out = append(out, manifest)
	}
	return out, nil
}

// FormerCourseware accepts an old path only while it still belongs to the
// course which owns the current indexed file.
func (l *Service) FormerCourseware(ctx context.Context, old string) (store.Asset, bool) {
	a, err := l.formerCourseware(ctx, old)
	return a, err == nil
}

func (l *Service) formerCourseware(ctx context.Context, old string) (store.Asset, error) {
	if !strings.HasPrefix(old, "spaces/") || path.Clean(old) != old || strings.Contains(old, "\\") {
		return store.Asset{}, canvas.ErrStudyInvalid
	}
	a, err := l.Store.CoursewareAlias(ctx, old)
	if err != nil {
		return store.Asset{}, err
	}
	lec, err := l.Store.Lecture(ctx, a.LectureID)
	if err != nil {
		return store.Asset{}, err
	}
	c, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return store.Asset{}, err
	}
	if !canvas.HasCleanCoursePath(c, old) || !canvas.HasCleanCoursePath(c, a.Path) ||
		!strings.HasPrefix(a.Path, lec.Dir+"/courseware/") || a.Path == old {
		return store.Asset{}, canvas.ErrStudyInvalid
	}
	return a, nil
}

func (l *Service) CurrentCoursewarePath(ctx context.Context, rel string) string {
	if !strings.HasPrefix(rel, "spaces/") || path.Clean(rel) != rel || strings.Contains(rel, "\\") {
		return rel
	}
	if _, err := os.Lstat(l.Abs(rel)); errors.Is(err, os.ErrNotExist) {
		if alias, ok := l.FormerCourseware(ctx, rel); ok {
			return alias.Path
		}
	}
	return rel
}

func (l *Service) FormerLectureCourseware(ctx context.Context, lecture, ref string) (store.Asset, bool) {
	from, err := l.Store.Lecture(ctx, lecture)
	if err != nil || from.Dir == "" || ref == "" {
		return store.Asset{}, false
	}
	paths := []string{ref}
	if path.Base(ref) == ref && !strings.Contains(ref, "\\") {
		ext := path.Ext(ref)
		name := canvas.Sanitize(strings.TrimSuffix(ref, ext), "课件") + strings.ToLower(ext)
		paths = []string{from.Dir + "/courseware/" + name, from.Dir + "/courseware/" + courseArchive + "/" + name}
	}
	for _, old := range paths {
		if a, ok := l.FormerCourseware(ctx, old); ok {
			to, err := l.Store.Lecture(ctx, a.LectureID)
			if err == nil && from.CourseID == to.CourseID {
				return a, true
			}
		}
	}
	return store.Asset{}, false
}

func (l *Service) OpenFormerCourseware(ctx context.Context, rel string) (*os.File, error) {
	old, suffix := rel, ""
	if asset, tail, parsed := strings.Cut(rel, ".parsed/"); parsed {
		old, suffix = asset, ".parsed/"+tail
	}
	a, ok := l.FormerCourseware(ctx, old)
	if !ok {
		return nil, os.ErrNotExist
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	target := a.Path + suffix
	if path.Clean(target) != target || strings.Contains(target, "\\") {
		return nil, canvas.ErrStudyInvalid
	}
	return canvas.CourseFileOpen(root, target)
}

// The receipt contains original note text. Retain the undo data for thirty
// days after the last committed transition, including for legacy receipts.
func PruneCourseReceipts(root *os.Root, now time.Time) error {
	dir, err := root.Lstat(CourseBatchDir)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if !dir.IsDir() || dir.Mode()&os.ModeSymlink != 0 {
		return canvas.ErrStudyInvalid
	}
	entries, err := root.Open(CourseBatchDir)
	if err != nil {
		return err
	}
	defer entries.Close()
	files, err := entries.ReadDir(-1)
	if err != nil {
		return err
	}
	for _, f := range files {
		id, ok := strings.CutSuffix(f.Name(), ".json")
		if !ok || !courseBatchID.MatchString(id) || !f.Type().IsRegular() {
			continue
		}
		st, err := f.Info()
		if err != nil {
			return err
		}
		if now.Sub(st.ModTime()) > 30*24*time.Hour {
			if err := vault.At(root).Remove(CourseReceiptPath(id)); err != nil && !os.IsNotExist(err) {
				return err
			}
		}
	}
	return nil
}
