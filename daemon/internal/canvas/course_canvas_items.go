package canvas

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path"
	"slices"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// CourseCanvasItems refers to entries in one course's catalog and materials root.
type CourseCanvasItems struct {
	Course   string   `json:"course_id"`
	Lectures []string `json:"lecture_ids"`
	Files    []string `json:"files"`
}

func courseItemID(course, kind, item string) string {
	sum := sha256.Sum256([]byte(course + "\x00" + kind + "\x00" + item))
	return fmt.Sprintf("course-%x", sum[:16])
}

func (l *Service) PlaceCourseItems(ctx context.Context, id string, items CourseCanvasItems) (ids []string, err error) {
	total := len(items.Files) + len(items.Lectures)
	if total == 0 || total > 128 || items.Course == "" {
		return nil, ErrStudyInvalid
	}
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	ref, err := l.CanvasRefLocked(ctx, root, id)
	if err != nil {
		return nil, err
	}
	if ref.kind == "lecture" && ref.course != items.Course {
		return nil, ErrStudyInvalid
	}
	if _, err = l.Store.Course(ctx, items.Course); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrStudyInvalid
		}
		return nil, err
	}
	doc, err := ReadStudy(root, ref.Dir)
	if err != nil {
		return nil, err
	}
	layer := ""
	for _, v := range doc.Layers {
		if v.Visible && !v.Locked {
			layer = v.ID
			break
		}
	}
	if layer == "" {
		return nil, ErrStudyConflict
	}
	seen := map[string]bool{}
	y := float64(24)
	for _, v := range doc.Objects {
		seen[v.ID] = true
		y = max(y, v.Y+v.H+32)
	}
	initial := len(doc.Objects)
	add := func(card StudyObject, key string) {
		card.ID, card.Layer, card.X, card.Y = key, layer, 24, y
		y += card.H + 32
		doc.Objects = append(doc.Objects, card)
		seen[key] = true
	}
	var batches []string
	defer func() {
		if err != nil {
			for _, batch := range batches {
				err = errors.Join(err, vault.At(root).RemoveAll(batch))
			}
		}
	}()
	for _, lecID := range items.Lectures {
		lec, e := l.Store.Lecture(ctx, lecID)
		if errors.Is(e, sql.ErrNoRows) || e == nil && (lec.CourseID != items.Course || !ValidStudyID(lec.ID)) {
			return nil, ErrStudyInvalid
		}
		if e != nil {
			return nil, e
		}
		key := courseItemID(items.Course, "lecture", lecID)
		ids = append(ids, key)
		if !seen[key] {
			add(StudyObject{Type: "video", Generation: "desk-lecture", DocumentID: lec.ID, Title: lec.Title, W: 640, H: 400}, key)
		}
	}
	if len(items.Files) > 0 {
		space, ok := l.Native.Snapshot().Course(items.Course)
		if !ok {
			return nil, ErrStudyInvalid
		}
		source, _, e := l.OpenCanvasFolderRoot(ctx, space.ID, false)
		if e != nil {
			return nil, e
		}
		defer source.Close()
		for _, rel := range items.Files {
			if !ValidMaterialPath(rel, false) {
				return nil, ErrStudyInvalid
			}
			key := courseItemID(items.Course, "file", rel)
			ids = append(ids, key)
			if seen[key] {
				continue
			}
			card, e := l.importCourseFile(ctx, root, ref.Dir, source, rel, &batches)
			if e != nil {
				return nil, e
			}
			add(card, key)
		}
	}
	var previous []byte
	meta := ref.Dir + "/canvas.json"
	if !slices.Contains(ref.packs, items.Course) {
		packs := append(slices.Clone(ref.packs), items.Course)
		if len(packs) > 32 {
			return nil, ErrStudyLimit
		}
		previous, err = root.ReadFile(meta)
		if err != nil {
			return nil, err
		}
		if err = l.writeCanvasMeta(ctx, root, ref, CanvasPatch{PackIDs: &packs}, "", ref.course); err != nil {
			return nil, err
		}
	}
	if initial != len(doc.Objects) {
		lecture := ""
		if ref.kind == "lecture" {
			lecture = ref.raw
		}
		if _, err = l.SaveStudy(ctx, root, ref.Dir, lecture, doc); err != nil {
			if previous != nil {
				err = errors.Join(err, filecommit.PrivateBytes(root, meta, previous), l.Native.Refresh(root))
			}
			return nil, err
		}
	} else if previous != nil {
		l.published(root, ref.id, &doc)
	}
	return ids, nil
}

func (l *Service) importCourseFile(ctx context.Context, root *os.Root, dir string, source *os.Root, rel string, batches *[]string) (StudyObject, error) {
	f, err := openRegularPath(source, rel)
	if err != nil {
		return StudyObject{}, err
	}
	defer f.Close()
	before, err := f.Stat()
	if err != nil {
		return StudyObject{}, err
	}
	result, err := l.importStudyAssetAt(ctx, root, dir, path.Base(rel), f, true, batches)
	if err != nil {
		return StudyObject{}, err
	}
	after, err := f.Stat()
	if err != nil {
		return StudyObject{}, err
	}
	if len(result.Objects) != 1 || after.Size() != before.Size() || !after.ModTime().Equal(before.ModTime()) {
		return StudyObject{}, ErrStudyConflict
	}
	return result.Objects[0], nil
}
