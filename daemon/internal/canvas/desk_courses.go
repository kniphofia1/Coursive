package canvas

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

type LectureAttachment struct {
	Path string `json:"path"`
	Kind string `json:"kind"`
}

func (l *Service) undoLectureLinks(ctx context.Context, r DeskFolderReceipt) error {
	if len(r.LectureLinks) == 0 {
		return nil
	}
	_, raw, e := l.ResolveCanvas(r.Canvas)
	if e != nil {
		return e
	}
	lec, e := l.Store.Lecture(ctx, raw)
	if e != nil {
		return e
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return e
	}
	defer root.Close()
	file := lec.Dir + "/lesson-materials/" + r.ID + ".json"
	b, e := ReadCanvasJSON(root, file, 1<<20)
	if errors.Is(e, os.ErrNotExist) {
		return nil
	}
	if e != nil {
		return e
	}
	original, _ := json.Marshal(r.LectureLinks)
	if !bytes.Equal(b, original) {
		return nil
	}
	kept := []LectureAttachment{}
	for _, item := range r.LectureLinks {
		for _, c := range r.Changes {
			if c.Op == "import" && c.To == item.Path && c.State == "retained" {
				kept = append(kept, item)
				break
			}
		}
	}
	if len(kept) > 0 {
		next, _ := json.Marshal(kept)
		return filecommit.PrivateBytes(root, file, next)
	}
	dir := ".desk-actions/archived-links"
	if e = CheckedLibraryDir(root, dir, true); e != nil {
		return e
	}
	return MoveVacantCourseFile(root, file, path.Join(dir, r.ID+".json"))
}
