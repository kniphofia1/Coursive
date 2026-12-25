package canvas

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"regexp"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// AttachmentRef is portable. Only the daemon resolves identifiers to files.
type AttachmentRef struct {
	Source     string `json:"source"`
	Name       string `json:"name"`
	Size       int64  `json:"size"`
	Hash       string `json:"sha256,omitempty"`
	Owner      string `json:"owner,omitempty"`
	MaterialID string `json:"materialId,omitempty"`
	LocalOnly  bool   `json:"localOnly,omitempty"`
}

var attachmentHash = regexp.MustCompile("^[a-f0-9]{64}$")

func (l *Service) attachmentRoot(ctx context.Context, data, canvas string, create bool) (*os.Root, error) {
	base, rel := data, "agent/attachments/blobs"
	if canvas != "" {
		base = l.Root
	}
	root, err := os.OpenRoot(base)
	if err != nil {
		return nil, err
	}
	if canvas != "" {
		l.Entities.Lock()
		ref, e := l.CanvasRefLocked(ctx, root, canvas)
		l.Entities.Unlock()
		if e != nil {
			root.Close()
			return nil, e
		}
		rel = ref.Dir + "/study-assets/chat-attachments"
	}
	for _, seg := range strings.Split(rel, "/") {
		var child *os.Root
		if create {
			child, err = childMaterialDirectory(root, seg)
		} else {
			child, err = OpenMaterialDirectory(root, seg)
		}
		root.Close()
		if err != nil {
			return nil, err
		}
		root = child
	}
	return root, nil
}

func digestFile(f *os.File) (string, error) {
	h := sha256.New()
	if _, e := io.Copy(h, io.NewSectionReader(f, 0, LocalVideoLimit+1)); e != nil {
		return "", e
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func (l *Service) Attach(ctx context.Context, data, canvas, name string, src io.Reader) (AttachmentRef, error) {
	ref := AttachmentRef{Source: "chat", Owner: canvas, Name: name}
	if !ValidMaterialPath(name, false) || path.Base(name) != name {
		return ref, ErrStudyInvalid
	}
	if canvas != "" {
		ref.Source = "canvas"
	}
	root, e := l.attachmentRoot(ctx, data, canvas, true)
	if e != nil {
		return ref, e
	}
	defer root.Close()
	stage := ".incoming-" + StudyID()
	f, e := vault.At(root).OpenFile(stage, os.O_CREATE|os.O_WRONLY|os.O_EXCL, 0600)
	if e != nil {
		return ref, e
	}
	defer vault.At(root).Remove(stage)
	h := sha256.New()
	n, e := io.Copy(io.MultiWriter(f, h), io.LimitReader(LocalUploadReader{ctx, src}, StudyAssetLimit+1))
	if e == nil {
		e = f.Sync()
	}
	if e = errors.Join(e, f.Close()); e != nil {
		return ref, e
	}
	if n == 0 || n > StudyAssetLimit {
		return ref, ErrStudyLimit
	}
	ref.Size = n
	ref.LocalOnly = n > 20<<20
	ref.Hash = hex.EncodeToString(h.Sum(nil))
	dir, e := childMaterialDirectory(root, ref.Hash[:2])
	if e != nil {
		return ref, e
	}
	defer dir.Close()
	if err := moveMaterialEntry(root, stage, dir, ref.Hash); err != nil {
		existing, e := openRegularPath(dir, ref.Hash)
		if e != nil {
			return ref, err
		}
		defer existing.Close()
		if hash, e := digestFile(existing); e != nil || hash != ref.Hash {
			return ref, ErrStudyConflict
		}
	}
	return ref, nil
}

// A content identifier stays valid after renames within the same root.
// Resolve only within that root and never copy a library original.
func (l *Service) ReferenceMaterial(ctx context.Context, owner, rel string) (AttachmentRef, error) {
	f, e := l.OpenFolderMaterial(ctx, owner, rel)
	if e != nil {
		return AttachmentRef{}, e
	}
	defer f.Close()
	st, e := f.Stat()
	if e != nil {
		return AttachmentRef{}, e
	}
	id, e := digestFile(f)
	if e == nil {
		l.attachmentPaths.Store([2]string{owner, id}, rel)
	}
	return AttachmentRef{Source: "library", Name: path.Base(rel), Size: st.Size(), Owner: owner, MaterialID: id}, e
}

func (l *Service) OpenAttachment(ctx context.Context, data string, r AttachmentRef) (*os.File, error) {
	if !ValidMaterialPath(r.Name, false) || path.Base(r.Name) != r.Name {
		return nil, ErrStudyInvalid
	}
	if r.Source == "library" && attachmentHash.MatchString(r.MaterialID) {
		key := [2]string{r.Owner, r.MaterialID}
		// The cache is a hint, never authorization. Reopen under the owner's
		// root and verify just that file. A move falls back to discovery.
		if cached, ok := l.attachmentPaths.Load(key); ok {
			if f, e := l.OpenFolderMaterial(ctx, r.Owner, cached.(string)); e == nil {
				if hash, e := digestFile(f); e == nil && hash == r.MaterialID {
					return f, nil
				}
				f.Close()
			}
			l.attachmentPaths.Delete(key)
		}
		dirs := []string{""}
		for len(dirs) > 0 {
			listing, e := l.CanvasFolder(ctx, r.Owner, dirs[0])
			if e != nil {
				return nil, e
			}
			dirs = dirs[1:]
			for _, item := range listing.Items {
				if item.Directory {
					dirs = append(dirs, item.Path)
					continue
				}
				if item.Size != r.Size {
					continue
				}
				f, e := l.OpenFolderMaterial(ctx, r.Owner, item.Path)
				if e != nil {
					continue
				}
				if hash, e := digestFile(f); e == nil && hash == r.MaterialID {
					l.attachmentPaths.Store(key, item.Path)
					return f, nil
				}
				f.Close()
			}
		}
		return nil, os.ErrNotExist
	}
	if !attachmentHash.MatchString(r.Hash) || !(r.Source == "chat" && r.Owner == "" || r.Source == "canvas" && r.Owner != "") {
		return nil, ErrStudyInvalid
	}
	root, e := l.attachmentRoot(ctx, data, r.Owner, false)
	if e != nil {
		return nil, e
	}
	defer root.Close()
	f, e := openRegularPath(root, r.Hash[:2]+"/"+r.Hash)
	if e != nil {
		return nil, e
	}
	if hash, e := digestFile(f); e != nil || hash != r.Hash {
		f.Close()
		return nil, ErrStudyConflict
	}
	return f, nil
}

func (l *Service) PromoteMaterial(ctx context.Context, data string, r AttachmentRef, target string) (AttachmentRef, error) {
	f, e := l.OpenAttachment(ctx, data, r)
	if e != nil {
		return AttachmentRef{}, e
	}
	defer f.Close()
	id, e := digestFile(f)
	if e != nil {
		return AttachmentRef{}, e
	}
	name := r.Name
	for i := 0; i < 2; i++ {
		if existing, err := l.ReferenceMaterial(ctx, target, name); err == nil {
			if existing.MaterialID == id {
				return existing, nil
			}
			ext := path.Ext(name)
			name = strings.TrimSuffix(name, ext) + "-" + id[:12] + ext
			continue
		}
		if _, e = l.UploadFolderMaterial(ctx, target, name, f); e != nil {
			return AttachmentRef{}, e
		}
		g := l.Native.Snapshot()
		spaceID := target
		if b, ok := g.Canvases[target]; ok {
			spaceID = b.SpaceID
		}
		if _, e = l.RegisterMaterial(ctx, g.Spaces[spaceID], "materials/"+name); e != nil {
			return AttachmentRef{}, e
		}
		return l.ReferenceMaterial(ctx, target, name)
	}
	return AttachmentRef{}, ErrStudyConflict
}

// When the target is open the editor owns its pending changes. Return the
// imported cards for insertion through its undo stack instead of saving over it.
func (l *Service) PromoteCanvas(ctx context.Context, data string, r AttachmentRef, target string, editing bool) (StudyImport, error) {
	var out StudyImport
	kind, raw, e := l.ResolveCanvas(target)
	if e != nil {
		return out, e
	}
	f, e := l.OpenAttachment(ctx, data, r)
	if e != nil {
		return out, e
	}
	defer f.Close()
	id, e := digestFile(f)
	if e != nil {
		return out, e
	}
	key := "attachment-" + id + "-"
	var d StudyDocument
	if kind == "notebook" {
		d, e = l.NotebookCanvas(ctx, raw, nil)
	} else {
		d, e = l.StudyCanvas(ctx, raw)
	}
	if e != nil {
		return out, e
	}
	for _, o := range d.Objects {
		if strings.HasPrefix(o.ID, key) {
			out.Objects = append(out.Objects, o)
		}
	}
	if len(out.Objects) > 0 {
		return out, nil
	}
	if len(d.Layers) == 0 || d.Layers[0].Locked {
		return out, ErrStudyConflict
	}
	// Promotion explicitly publishes a Space material. Reuse its content
	// identity, including when the original was already added to the shelf.
	board, ok := l.Native.Snapshot().Canvases[target]
	if !ok {
		return out, ErrStudyConflict
	}
	root, dir, e := l.boardRoot(board)
	if e != nil {
		return out, e
	}
	defer root.Close()
	out, e = l.importMaterial(ctx, root, dir, r.Name, f)
	if e != nil {
		return out, e
	}
	y := 0.0
	for _, obj := range d.Objects {
		y = max(y, obj.Y+obj.H+32)
	}
	for i := range out.Objects {
		o := &out.Objects[i]
		o.ID = fmt.Sprintf("%s%d", key, i)
		o.Layer = d.Layers[0].ID
		o.Y = y
		y += o.H + 32
		d.Objects = append(d.Objects, *o)
	}
	if !editing {
		if kind == "notebook" {
			_, e = l.NotebookCanvas(ctx, raw, &d)
		} else {
			_, e = l.SaveStudyCanvas(ctx, raw, d)
		}
	}
	return out, e
}

func (l *Service) AttachmentPage(ctx context.Context, f *os.File, page int) (StudyPDFPage, []byte, error) {
	if _, e := f.Seek(0, io.SeekStart); e != nil {
		return StudyPDFPage{}, nil, e
	}
	dir, e := os.MkdirTemp("", "attachment-page-")
	if e != nil {
		return StudyPDFPage{}, nil, e
	}
	defer os.RemoveAll(dir)
	v, e := l.renderPage(ctx, f.Name(), dir, page, f)
	if e != nil {
		return v, nil, e
	}
	if path.Base(v.File) != v.File {
		return v, nil, ErrStudyInvalid
	}
	b, e := os.ReadFile(path.Join(dir, v.File))
	v.File = ""
	return v, b, e
}

// DeleteCanvasAttachment only unlinks a private blob in the selected canvas.
// Include inactive turns and archived sidecars. Never touch promoted assets.
func (l *Service) DeleteCanvasAttachment(ctx context.Context, canvas, id string) error {
	if !attachmentHash.MatchString(id) || canvas == "" {
		return ErrStudyInvalid
	}
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	ref, err := l.CanvasRefLocked(ctx, root, canvas)
	if err != nil {
		return err
	}
	if err = l.Native.Snapshot().WalkTrees(ref.id, func(_ spaces.Conversation, file string) error {
		if path.Ext(file) != ".json" {
			return nil
		}
		raw, e := ReadCanvasJSON(root, file, StudyDocumentLimit)
		if e != nil {
			return e
		}
		if !json.Valid(raw) {
			return ErrStudyInvalid
		}
		if bytes.Contains(raw, []byte(id)) {
			return ErrStudyConflict
		}
		return nil
	}); err != nil {
		return err
	}
	dir := ref.Dir + "/study-assets/chat-attachments/" + id[:2]
	if err = CheckedStudyDir(root, dir, false); err != nil {
		return err
	}
	name := dir + "/" + id
	st, err := root.Lstat(name)
	if err != nil {
		return err
	}
	if !st.Mode().IsRegular() {
		return ErrStudyInvalid
	}
	return vault.At(root).Remove(name)
}
