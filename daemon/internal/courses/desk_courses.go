package courses

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

func (l *Service) CreateDeskLecture(ctx context.Context, operation, course, title, date string, order *int) (store.Lecture, error) {
	var lec store.Lecture
	if strings.TrimSpace(title) == "" || len([]rune(title)) > 200 || order != nil && (*order < 0 || *order > 100000) {
		return lec, canvas.ErrStudyInvalid
	}
	l.Commits.Lock()
	defer l.Commits.Unlock()
	c, e := l.Store.Course(ctx, course)
	if e != nil {
		return lec, e
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return lec, e
	}
	defer root.Close()
	if c.Dir == "" {
		c.Dir, e = l.ensureCourseLocked(ctx, c.ID)
		if e != nil {
			return lec, e
		}
	}
	if e = canvas.CheckedLibraryDir(root, c.Dir, false); e != nil {
		return lec, e
	}
	id := "local-" + vault.MaterialHash([]byte(operation))[:24]
	lec = store.Lecture{ID: id, CourseID: c.ID, Title: title, Date: date, Order: order, Lecturer: c.Teacher}
	space, ok := l.Native.Snapshot().Course(c.ID)
	if !ok {
		return lec, canvas.ErrStudyInvalid
	}
	canvas, e := l.sourceCanvas(ctx, space, c, lec)
	if e != nil {
		return lec, e
	}
	lec.Dir = canvas.SourceDir(space)
	if e = l.Store.AdoptLecture(ctx, lec); e != nil {
		return lec, e
	}
	return l.Store.Lecture(ctx, id)
}

// Binding files travel with the lecture. Their paths resolve inside its
// course materials directory, so they also work after a move or reindex.
func (l *Service) BindDeskLectureMaterials(ctx context.Context, r canvas.DeskFolderReceipt, kinds []string) ([]canvas.LectureAttachment, error) {
	l.Entities.Lock()
	defer l.Entities.Unlock()
	kind, id, err := l.ResolveCanvas(r.Canvas)
	ok := err == nil && kind == "lecture"
	if _, e := canvas.DeskReceiptName(r.ID); !ok || e != nil {
		return nil, canvas.ErrStudyInvalid
	}
	_, lec, _, e := l.EnsureLecture(ctx, id)
	if e != nil {
		return nil, e
	}
	items := []canvas.LectureAttachment{}
	for _, c := range r.Changes {
		if c.Op != "import" || (c.State != "applied" && c.State != "duplicate") {
			continue
		}
		k := "material"
		if len(items) < len(kinds) {
			k = kinds[len(items)]
		}
		items = append(items, canvas.LectureAttachment{Path: c.To, Kind: k})
	}
	if len(items) == 0 {
		return items, nil
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return nil, e
	}
	defer root.Close()
	dir := lec.Dir + "/lesson-materials"
	if e = canvas.CheckedLibraryDir(root, dir, true); e != nil {
		return nil, e
	}
	b, e := json.Marshal(items)
	if e != nil {
		return nil, e
	}
	file := dir + "/" + r.ID + ".json"
	if old, e := canvas.ReadCanvasJSON(root, file, 1<<20); e == nil {
		if !bytes.Equal(old, b) {
			return nil, canvas.ErrStudyConflict
		}
	} else if !errors.Is(e, os.ErrNotExist) {
		return nil, e
	} else if e = filecommit.PrivateBytes(root, file, b); e != nil {
		return nil, e
	}
	r.LectureLinks = items
	return items, l.SaveDeskReceipt(r)
}

func (l *Service) LectureAttachments(ctx context.Context, lec store.Lecture) ([]canvas.LectureAttachment, error) {
	items := []canvas.LectureAttachment{}
	if lec.Dir == "" {
		return items, nil
	}
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return nil, e
	}
	defer root.Close()
	dir := lec.Dir + "/lesson-materials"
	sub, e := canvas.OpenMaterialDirectory(root, dir)
	if errors.Is(e, os.ErrNotExist) {
		return items, nil
	}
	if e != nil {
		return nil, e
	}
	defer sub.Close()
	files, e := fs.ReadDir(sub.FS(), ".")
	if e != nil {
		return nil, e
	}
	seen := map[canvas.LectureAttachment]bool{}
	for _, f := range files {
		if _, err := canvas.DeskReceiptName(strings.TrimSuffix(f.Name(), ".json")); err != nil || !strings.HasSuffix(f.Name(), ".json") {
			continue
		}
		b, e := canvas.ReadCanvasJSON(sub, f.Name(), 1<<20)
		if e != nil {
			return nil, e
		}
		var entries []canvas.LectureAttachment
		if json.Unmarshal(b, &entries) != nil || len(entries) > 32 {
			return nil, canvas.ErrStudyInvalid
		}
		for _, item := range entries {
			if !canvas.ValidMaterialPath(item.Path, false) {
				return nil, canvas.ErrStudyInvalid
			}
			if !seen[item] {
				seen[item] = true
				items = append(items, item)
			}
		}
	}
	return items, nil
}
