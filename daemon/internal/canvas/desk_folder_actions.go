package canvas

import (
	"cmp"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

type DeskFolderOp struct {
	Op   string `json:"op"`
	Path string `json:"path"`
	To   string `json:"to,omitempty"`
}

type DeskFolderChange struct {
	Op      string `json:"op"`
	From    string `json:"from,omitempty"`
	To      string `json:"to"`
	Version string `json:"version,omitempty"`
	State   string `json:"state"`
}

type DeskFolderReceipt struct {
	LectureLinks []LectureAttachment `json:"lecture_links,omitempty"`
	ID           string              `json:"id"`
	InputHash    string              `json:"input_hash,omitempty"`
	Canvas       string              `json:"canvas_id"`
	CreatedAt    int64               `json:"created_at,omitempty"`
	Complete     bool                `json:"complete"`
	Changes      []DeskFolderChange  `json:"changes"`
}

func ValidDeskFolderRequest(dir string, ops []DeskFolderOp) bool {
	if !ValidMaterialPath(dir, true) || len(ops) > 32 {
		return false
	}
	for _, op := range ops {
		if !ValidMaterialPath(op.Path, false) {
			return false
		}
		switch op.Op {
		case "mkdir":
			if op.To != "" {
				return false
			}
		case "rename", "move":
			if !ValidMaterialPath(op.To, false) || op.Path == op.To || strings.HasPrefix(op.To, op.Path+"/") || op.Op == "rename" && path.Dir(op.To) != path.Dir(op.Path) {
				return false
			}
		default:
			return false
		}
	}
	return true
}

func DeskReceiptName(id string) (string, error) {
	if len(id) < 16 || len(id) > 64 || strings.Trim(id, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-") != "" {
		return "", ErrStudyInvalid
	}
	return ".desk-actions/" + id + ".json", nil
}

func (l *Service) readDeskReceipt(id string) (DeskFolderReceipt, error) {
	var r DeskFolderReceipt
	name, e := DeskReceiptName(id)
	if e != nil {
		return r, e
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return r, e
	}
	defer root.Close()
	if e = CheckedLibraryDir(root, ".desk-actions", false); e != nil {
		return r, e
	}
	f, e := openRegularPath(root, name)
	if e != nil {
		return r, e
	}
	defer f.Close()
	e = json.NewDecoder(io.LimitReader(f, 1<<20)).Decode(&r)
	if e != nil || r.ID != id {
		return r, ErrStudyInvalid
	}
	for _, c := range r.Changes {
		if !ValidMaterialPath(c.To, false) || (c.From != "" && !ValidMaterialPath(c.From, false)) {
			return r, ErrStudyInvalid
		}
	}
	return r, nil
}

func (l *Service) SaveDeskReceipt(r DeskFolderReceipt) error {
	name, e := DeskReceiptName(r.ID)
	if e != nil {
		return e
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return e
	}
	defer root.Close()
	if e = CheckedLibraryDir(root, ".desk-actions", true); e != nil {
		return e
	}
	b, e := json.Marshal(r)
	if e != nil {
		return e
	}
	return filecommit.PrivateBytes(root, name, b)
}

func EntryFingerprint(ctx context.Context, dir *os.Root, name string) (string, error) {
	hash := sha256.New()
	e := fs.WalkDir(dir.FS(), name, func(p string, d fs.DirEntry, e error) error {
		if e != nil {
			return e
		}
		if e = ctx.Err(); e != nil {
			return e
		}
		st, e := dir.Lstat(p)
		if e != nil {
			return e
		}
		if deskReparse(st) || !st.IsDir() && !st.Mode().IsRegular() {
			return ErrStudyInvalid
		}
		rel := strings.TrimPrefix(p, name)
		item, e := vault.At(dir).OpenFile(p, deskSourceOpenFlags(), 0)
		if e != nil {
			return e
		}
		identity, e := deskFileIdentity(item)
		item.Close()
		if e != nil {
			return e
		}
		fmt.Fprintf(hash, "%q:%d:%s:", rel, st.Mode(), identity)
		if st.IsDir() {
			return nil
		}
		f, e := openRegularPath(dir, p)
		if e != nil {
			return e
		}
		defer f.Close()
		opened, e := f.Stat()
		if e != nil || !os.SameFile(st, opened) {
			return ErrStudyConflict
		}
		_, e = io.Copy(hash, LocalUploadReader{ctx, f})
		return e
	})
	return hex.EncodeToString(hash.Sum(nil)), e
}

func openDeskRecovery(root *os.Root, id string) (*os.Root, error) {
	parent := ".desk-recovery"
	for _, p := range []string{parent, parent + "/" + id} {
		if e := vault.At(root).Mkdir(p, 0700); e != nil && !errors.Is(e, os.ErrExist) {
			return nil, e
		}
		st, e := root.Lstat(p)
		if e != nil || !st.IsDir() || deskReparse(st) {
			return nil, ErrStudyInvalid
		}
	}
	return OpenMaterialDirectory(root, parent+"/"+id)
}

func sameDeskCopy(ctx context.Context, dir *os.Root, src DeskImportSource) (string, error) {
	f, e := dir.Open(".")
	if e != nil {
		return "", e
	}
	defer f.Close()
	items, e := f.ReadDir(-1)
	if e != nil {
		return "", e
	}
	for _, v := range items {
		if !v.Type().IsRegular() || !ValidMaterialPath(v.Name(), false) {
			continue
		}
		info, e := v.Info()
		if e != nil {
			return "", e
		}
		if info.Size() != src.Size {
			continue
		}
		file, e := openRegularPath(dir, v.Name())
		if e != nil {
			return "", e
		}
		sum, e := BoundedDeskCopy(ctx, io.Discard, file, src.Size)
		file.Close()
		if e != nil {
			return "", e
		}
		if sum == src.SHA256 {
			return v.Name(), nil
		}
	}
	return "", nil
}

func (l *Service) ApplyDeskFolder(ctx context.Context, canvas, id, subdir string, sources []DeskImportSource, ops []DeskFolderOp, private []string) (DeskFolderReceipt, error) {
	return l.ApplyDeskFolderRequest(ctx, canvas, id, "", subdir, sources, ops, private)
}

// Completed receipts are addressable only through a reauthorized canvas and the same request payload.
func (l *Service) CompletedDeskFolder(canvas, id, hash string) (DeskFolderReceipt, bool, error) {
	l.Entities.Lock()
	defer l.Entities.Unlock()
	r, e := l.readDeskReceipt(id)
	if errors.Is(e, os.ErrNotExist) {
		return DeskFolderReceipt{}, false, nil
	}
	if e != nil {
		return DeskFolderReceipt{}, false, e
	}
	if r.Canvas != canvas || r.InputHash != hash {
		return DeskFolderReceipt{}, false, ErrStudyConflict
	}
	return r, r.Complete, nil
}

func (l *Service) ApplyDeskFolderRequest(ctx context.Context, canvas, id, hash, subdir string, sources []DeskImportSource, ops []DeskFolderOp, private []string) (DeskFolderReceipt, error) {
	l.Entities.Lock()
	defer l.Entities.Unlock()
	receipt, err := l.readDeskReceipt(id)
	if err == nil && (receipt.Canvas != canvas || receipt.InputHash != hash) {
		return DeskFolderReceipt{}, ErrStudyConflict
	}
	if err == nil && receipt.Complete {
		return receipt, nil
	}
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return receipt, err
	}
	if !ValidDeskFolderRequest(subdir, ops) || len(sources)+len(ops) == 0 || len(sources) > 32 {
		return receipt, ErrStudyInvalid
	}
	if receipt.ID == "" {
		receipt = DeskFolderReceipt{ID: id, Canvas: canvas, InputHash: hash, CreatedAt: time.Now().UnixMicro(), Changes: []DeskFolderChange{}}
	}
	if receipt.Canvas != canvas {
		return receipt, ErrStudyConflict
	}
	root, _, err := l.canvasFolderRoot(ctx, canvas)
	if err != nil {
		return receipt, err
	}
	defer root.Close()
	recovery, err := openDeskRecovery(root, id)
	if err != nil {
		return receipt, err
	}
	defer recovery.Close()
	// A crash can occur between the exclusive rename and its receipt update.
	for i, c := range receipt.Changes {
		if c.State == "conflict" {
			return receipt, ErrStudyConflict
		}
		if c.State != "prepared" {
			continue
		}
		sum, e := EntryFingerprint(ctx, root, c.To)
		if e != nil || sum != c.Version {
			return receipt, ErrStudyConflict
		}
		receipt.Changes[i].State = "applied"
		if e = l.SaveDeskReceipt(receipt); e != nil {
			return receipt, e
		}
	}
	commit := func(c DeskFolderChange, src *os.Root, from string, dst *os.Root, to string) error {
		live, _, err := l.OpenCanvasFolderRoot(ctx, canvas, false)
		if err != nil {
			return err
		}
		defer live.Close()
		current, err := OpenMaterialDirectory(live, path.Dir(c.To))
		if err != nil {
			return err
		}
		defer current.Close()
		then, err := dst.Stat(".")
		if err != nil {
			return err
		}
		now, err := current.Stat(".")
		if err != nil || !os.SameFile(then, now) {
			return ErrStudyConflict
		}
		index := len(receipt.Changes)
		receipt.Changes = append(receipt.Changes, c)
		if e := l.SaveDeskReceipt(receipt); e != nil {
			return e
		}
		if e := moveMaterialEntry(src, from, dst, to); e != nil {
			receipt.Changes[index].State = "conflict"
			if save := l.SaveDeskReceipt(receipt); save != nil {
				return save
			}
			return folderConflict(e)
		}
		receipt.Changes[index].State = "applied"
		return l.SaveDeskReceipt(receipt)
	}
	// Publish each missing prefix by the same exclusive, journaled rename as
	// an explicit mkdir. Existing directories acquire no undo ownership.
	directoryChanges := 0
	if len(sources) > 0 && subdir != "" {
		parent := ""
		for _, leaf := range strings.Split(subdir, "/") {
			target := path.Join(parent, leaf)
			dir, e := OpenMaterialDirectory(root, target)
			if e == nil {
				dir.Close()
			} else if errors.Is(e, os.ErrNotExist) {
				dst, e := OpenMaterialDirectory(root, parent)
				if e != nil {
					return receipt, e
				}
				e = createDeskDirectory(ctx, recovery, dst, target, commit)
				dst.Close()
				if e != nil {
					return receipt, e
				}
			} else {
				return receipt, e
			}
			parent = target
		}
		for _, change := range receipt.Changes {
			if change.Op != "mkdir" || !(change.To == subdir || strings.HasPrefix(subdir, change.To+"/")) {
				break
			}
			directoryChanges++
		}
	}
	for i, src := range sources {
		if directoryChanges+i < len(receipt.Changes) {
			continue
		}
		e := func() error {
			f, current, e := openDeskSource(src.Path, private)
			if e != nil {
				return ErrStudyConflict
			}
			defer f.Close()
			if !current.same(src.stamp) {
				return ErrStudyConflict
			}
			dir, e := OpenMaterialDirectory(root, subdir)
			if e != nil {
				return e
			}
			defer dir.Close()
			staged := "file-" + StudyID()
			tmp, e := vault.At(recovery).OpenFile(staged, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
			if e != nil {
				return e
			}
			defer vault.At(recovery).Remove(staged)
			sum, e := BoundedDeskCopy(ctx, tmp, f, src.Size)
			if e == nil {
				e = tmp.Sync()
			}
			e = errors.Join(e, tmp.Close())
			if e != nil {
				return e
			}
			after, e := statMaterial(f)
			if e != nil || !current.same(after) || sum != src.SHA256 {
				return ErrStudyConflict
			}
			again, check, e := openDeskSource(src.Path, private)
			if e != nil {
				return ErrStudyConflict
			}
			again.Close()
			if !current.same(check) {
				return ErrStudyConflict
			}
			dup, e := sameDeskCopy(ctx, dir, src)
			if e != nil {
				return e
			}
			if dup != "" {
				vault.At(recovery).Remove(staged)
				receipt.Changes = append(receipt.Changes, DeskFolderChange{Op: "import", To: path.Join(subdir, dup), State: "duplicate"})
				return l.SaveDeskReceipt(receipt)
			}
			version, e := EntryFingerprint(ctx, recovery, staged)
			if e != nil {
				return e
			}
			to := filepath.Base(src.Path)
			c := DeskFolderChange{Op: "import", To: path.Join(subdir, to), Version: version, State: "prepared"}
			return commit(c, recovery, staged, dir, to)
		}()
		if e != nil {
			return receipt, e
		}
	}
	for i, op := range ops {
		if directoryChanges+len(sources)+i < len(receipt.Changes) {
			continue
		}
		e := func() error {
			var from string
			var src *os.Root
			to := op.To
			if op.Op == "mkdir" {
				dst, e := OpenMaterialDirectory(root, path.Dir(op.Path))
				if e != nil {
					return e
				}
				defer dst.Close()
				return createDeskDirectory(ctx, recovery, dst, op.Path, commit)
			}
			src, e := OpenMaterialDirectory(root, path.Dir(op.Path))
			if e != nil {
				return e
			}
			defer src.Close()
			from = path.Base(op.Path)
			dst, e := OpenMaterialDirectory(root, path.Dir(to))
			if e != nil {
				return e
			}
			defer dst.Close()
			version, e := EntryFingerprint(ctx, src, from)
			if e != nil {
				return e
			}
			c := DeskFolderChange{Op: op.Op, To: to, Version: version, State: "prepared"}
			if op.Op != "mkdir" {
				c.From = op.Path
			}
			return commit(c, src, from, dst, path.Base(to))
		}()
		if e != nil {
			return receipt, e
		}
	}
	receipt.Complete = true
	return receipt, l.SaveDeskReceipt(receipt)
}

type deskCommit func(DeskFolderChange, *os.Root, string, *os.Root, string) error

func createDeskDirectory(ctx context.Context, recovery, dst *os.Root, target string, commit deskCommit) error {
	staged := "dir-" + StudyID()
	if e := vault.At(recovery).Mkdir(staged, 0700); e != nil {
		return e
	}
	defer vault.At(recovery).Remove(staged)
	marker := path.Join(staged, MaterialDirectoryMarker)
	if e := vault.At(recovery).WriteFile(marker, nil, 0600); e != nil {
		return e
	}
	defer vault.At(recovery).Remove(marker)
	version, e := EntryFingerprint(ctx, recovery, staged)
	if e != nil {
		return e
	}
	return commit(DeskFolderChange{Op: "mkdir", To: target, Version: version, State: "prepared"}, recovery, staged, dst, path.Base(target))
}

// Undo never overwrites an occupied name. Imports and newly made directories
// move into a private recovery directory; their originals are never opened.
func (l *Service) UndoDeskFolder(ctx context.Context, id string) (DeskFolderReceipt, error) {
	l.Entities.Lock()
	defer l.Entities.Unlock()
	r, e := l.readDeskReceipt(id)
	if e != nil {
		return r, e
	}
	root, _, e := l.OpenCanvasFolderRoot(ctx, r.Canvas, false)
	if e != nil {
		return r, e
	}
	defer root.Close()
	recovery, e := openDeskRecovery(root, id)
	if e != nil {
		return r, e
	}
	defer recovery.Close()
	for i, c := range slices.Backward(r.Changes) {
		if c.State != "applied" && c.State != "prepared" {
			continue
		}
		e := func() error {
			src, e := OpenMaterialDirectory(root, path.Dir(c.To))
			if e != nil {
				return e
			}
			defer src.Close()
			leaf := path.Base(c.To)
			hash, e := EntryFingerprint(ctx, src, leaf)
			if e != nil || hash != c.Version {
				return ErrStudyConflict
			}
			if c.From == "" {
				return moveMaterialEntry(src, leaf, recovery, fmt.Sprintf("undone-%d", i))
			}
			dst, e := OpenMaterialDirectory(root, path.Dir(c.From))
			if e != nil {
				return e
			}
			defer dst.Close()
			return moveMaterialEntry(src, leaf, dst, path.Base(c.From))
		}()
		if e != nil {
			r.Changes[i].State = "retained"
		} else {
			r.Changes[i].State = "undone"
		}
		if e = l.SaveDeskReceipt(r); e != nil {
			return r, e
		}
	}
	return r, l.undoLectureLinks(ctx, r)
}

// DeskFolderHistory recovers reversible receipts for a canvas after a missed
// event or process restart. Only names and timestamps cross the owner route.
type DeskUndoItem struct {
	ID string `json:"request_id"`
	At int64  `json:"created_at"`
}

func (l *Service) DeskFolderHistory(ctx context.Context, canvas string) ([]DeskUndoItem, error) {
	l.Entities.Lock()
	defer l.Entities.Unlock()
	items := []DeskUndoItem{}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return nil, e
	}
	defer root.Close()
	dir, e := OpenMaterialDirectory(root, ".desk-actions")
	if errors.Is(e, os.ErrNotExist) {
		return items, nil
	}
	if e != nil {
		return nil, e
	}
	defer dir.Close()
	entries, e := fs.ReadDir(dir.FS(), ".")
	if e != nil {
		return nil, e
	}
	for _, entry := range entries {
		if e := ctx.Err(); e != nil {
			return nil, e
		}
		id, ok := strings.CutSuffix(entry.Name(), ".json")
		if !ok || !entry.Type().IsRegular() {
			continue
		}
		r, e := l.readDeskReceipt(id)
		if e != nil || r.Canvas != canvas {
			continue
		}
		for _, c := range r.Changes {
			if c.State == "applied" {
				items = append(items, DeskUndoItem{id, r.CreatedAt})
				break
			}
		}
	}
	slices.SortFunc(items, func(a, b DeskUndoItem) int { return cmp.Compare(a.At, b.At) })
	return items[max(0, len(items)-40):], nil
}

func (l *Service) UndoDeskTranscript(ctx context.Context, canvas, rel, version, receipt string) (bool, error) {
	if !ValidMaterialPath(rel, false) || !strings.HasSuffix(rel, ".srt") || !strings.HasPrefix(receipt, "receipt-") || !ValidMaterialPath(receipt, false) {
		return false, ErrStudyInvalid
	}
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, _, e := l.OpenCanvasFolderRoot(ctx, canvas, false)
	if e != nil {
		return false, e
	}
	defer root.Close()
	dir, e := OpenMaterialDirectory(root, path.Dir(rel))
	if errors.Is(e, os.ErrNotExist) {
		return true, nil
	}
	if e != nil {
		return false, e
	}
	defer dir.Close()
	name := path.Base(rel)
	actual, e := EntryFingerprint(ctx, dir, name)
	if errors.Is(e, os.ErrNotExist) {
		return true, nil
	}
	if e != nil {
		return false, e
	}
	if actual != version {
		return false, nil
	}
	recovery, e := openDeskRecovery(root, receipt)
	if e != nil {
		return false, e
	}
	defer recovery.Close()
	e = moveMaterialEntry(dir, name, recovery, "transcript.srt")
	return e == nil, e
}
