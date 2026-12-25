package canvas

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/portable"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func ReadCanvasJSON(root *os.Root, rel string, limit int64) ([]byte, error) {
	st, err := root.Lstat(rel)
	if err != nil {
		return nil, err
	}
	if !st.Mode().IsRegular() {
		return nil, ErrStudyInvalid
	}
	if st.Size() > limit {
		return nil, ErrStudyLimit
	}
	return root.ReadFile(rel)
}

// bundleSelf stands for the exported canvas wherever a workspace id names it.
const bundleSelf = "bundle:self"

// bundleSnapshot names archive members independently of the canvas folder.
type bundleSnapshot struct {
	Title    string
	Revision int64
	Base     string
	err      error
	refs     map[string]string
	Json     map[string][]byte
	Files    map[string]func() (io.ReadCloser, error)
}

// remapJSON rewrites every string value; field is the key holding it.
func remapJSON(raw []byte, rewrite func(field, s string) (string, error)) ([]byte, error) {
	var v any
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	if err := dec.Decode(&v); err != nil {
		return nil, ErrStudyInvalid
	}
	if dec.Decode(new(any)) != io.EOF {
		return nil, ErrStudyInvalid
	}
	var visit func(v any, field string) (any, error)
	visit = func(v any, field string) (any, error) {
		switch a := v.(type) {
		case string:
			return rewrite(field, a)
		case map[string]any:
			for k, value := range a {
				next, err := visit(value, k)
				if err != nil {
					return nil, err
				}
				a[k] = next
			}
		case []any:
			for i, value := range a {
				next, err := visit(value, field)
				if err != nil {
					return nil, err
				}
				a[i] = next
			}
		}
		return v, nil
	}
	out, err := visit(v, "")
	if err != nil {
		return nil, err
	}
	return json.Marshal(out)
}

func pathField(field string) bool {
	return slices.Contains([]string{"path", "source", "resource", "image", "file"}, field)
}

// portableCard turns a card into one a notebook on another library accepts:
// lecture-only types become text, linked notes carry their text, and files
// outside the canvas's own copies are dropped. A recording without its file
// becomes a text card with its title.
func (l *Service) portableCard(ctx context.Context, root *os.Root, ref canvasRef, c *StudyObject, withMedia bool, snap *bundleSnapshot) error {
	prefix := ref.Dir + "/study-assets/"
	member := func(p string) string {
		if strings.HasPrefix(p, "materials/") {
			g := l.Native.Snapshot()
			m, e := g.ResolveMaterial(ref.id, p)
			if e != nil {
				snap.err = e
				return ""
			}
			if !withMedia && portable.IsVideoFile(p) {
				return ""
			}
			name := "assets/media/" + m.Hash + strings.ToLower(path.Ext(p))
			snap.Files[name] = func() (io.ReadCloser, error) { return g.OpenMaterial(root, ref.id, p) }
			snap.refs[m.ID] = name
			return name
		}
		tail, ok := strings.CutPrefix(p, prefix)
		if !ok || !withMedia && portable.IsVideoFile(tail) {
			return ""
		}
		return "assets/" + tail
	}
	media := func(rel string, open func() (io.ReadCloser, error)) string {
		name := "assets/media/" + StudyHash(rel)[:16] + strings.ToLower(path.Ext(rel))
		snap.Files[name] = open
		return name
	}
	if e := l.identifyVideo(ctx, root, ref, c); e != nil {
		return e
	}
	if c.Generation == "linked-note" || c.Generation == "lesson-note" {
		if c.DocumentID != "" {
			n, err := l.Store.Note(ctx, c.DocumentID)
			if err == nil {
				c.Text = n.Body
			}
		}
		c.Generation, c.DocumentID = "", ""
	}
	switch c.Type {
	case "lecture":
		c.Type, c.Path = "video", ""
		if withMedia && ref.kind == "lecture" {
			assets, err := l.Store.Assets(ctx, ref.raw)
			if err != nil {
				return err
			}
			for _, a := range assets {
				if a.Kind != "video" || CheckedStudyDir(root, path.Dir(a.Path), false) != nil {
					continue
				}
				if st, err := root.Lstat(a.Path); err != nil || !st.Mode().IsRegular() {
					continue
				}
				rel := a.Path
				if local, ok := strings.CutPrefix(rel, l.Native.Snapshot().Spaces[ref.space].Dir()+"/"); ok && strings.HasPrefix(local, "materials/") {
					c.Path = member(local)
				} else {
					c.Path = media(rel, func() (io.ReadCloser, error) { return vault.OpenFile(root, rel) })
				}
				break
			}
		}
	case "video":
		if c.Path == "" && c.OriginalPath != "" && withMedia && ref.kind == "lecture" {
			lecture, rel := ref.raw, c.OriginalPath
			f, err := l.StudyCourseSource(ctx, lecture, rel)
			if err == nil {
				f.Close()
				c.Path = media(rel, func() (io.ReadCloser, error) { return l.StudyCourseSource(ctx, lecture, rel) })
			} else if ctx.Err() != nil {
				return ctx.Err()
			}
		} else {
			c.Path = member(c.Path)
		}
	case "note", "explanation", "knowledge", "practice":
		FlattenCard(c)
	default:
		c.Path = member(c.Path)
		c.Source = member(c.Source)
	}
	switch {
	case c.Type == "video" && c.Path == "":
		c.Source = ""
		if withMedia && c.MediaRef != nil {
			m := *c.MediaRef
			if f, _, e := l.BoundVideo(ctx, m); e == nil {
				ext := strings.ToLower(path.Ext(f.Name()))
				f.Close()
				c.Path = media(m.SHA256+ext, func() (io.ReadCloser, error) { f, _, e := l.BoundVideo(ctx, m); return f, e })
			}
		}
	case (c.Type == "image" || c.Type == "pdf") && c.Path == "", c.Type == "pdfdoc" && c.Source == "":
		c.Path, c.Source = "", ""
		FlattenCard(c)
	}
	c.OriginalPath, c.SourceLectureID, c.Origin = "", "", nil
	for i := range c.Sources {
		a := &c.Sources[i]
		a.SourceLectureID, a.OriginalPath = "", ""
		if a.WorkspaceID == ref.id || a.WorkspaceID == ref.raw {
			a.WorkspaceID = bundleSelf
		} else {
			a.WorkspaceID = ""
		}
	}
	if c.OriginAnchor != nil {
		p := member(c.OriginAnchor.Source)
		if p == "" {
			c.OriginAnchor = nil
		} else {
			c.OriginAnchor.Source = p
		}
	}
	return snap.err
}

func (l *Service) SnapshotBundle(ctx context.Context, id string, mode string) (bundleSnapshot, *os.Root, error) {
	if mode != ShareResults && mode != PrivateCopy && mode != OfflineArchive {
		return bundleSnapshot{}, nil, ErrStudyInvalid
	}
	withMedia := mode == OfflineArchive
	unlock := l.Entities.Acquire(l.boardKey(id))
	defer func() {
		if unlock != nil {
			unlock()
		}
	}()
	snap := bundleSnapshot{refs: map[string]string{}, Json: map[string][]byte{}, Files: map[string]func() (io.ReadCloser, error){}}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return snap, nil, err
	}
	fail := func(err error) (bundleSnapshot, *os.Root, error) {
		root.Close()
		return snap, nil, err
	}
	ref, err := l.CanvasRefLocked(ctx, root, id)
	if err != nil {
		return fail(err)
	}
	snap.Title = ref.title
	if snap.Title == "" {
		snap.Title = UntitledCanvas
	}
	d, err := ReadStudy(root, ref.Dir)
	if err != nil {
		return fail(err)
	}
	snap.Revision, snap.Base = d.Revision, d.BaseHash
	// The copy is immutable. Long fingerprint reads must not block handwriting.
	unlock()
	unlock = nil
	if mode == ShareResults {
		clean, err := l.shareResults(ctx, root, ref, d)
		if err != nil {
			return fail(err)
		}
		snap.Json["document.json"], err = json.Marshal(clean)
		if err != nil {
			return fail(err)
		}
		return snap, root, nil
	}
	for i := range d.Objects {
		if err = l.portableCard(ctx, root, ref, &d.Objects[i], withMedia, &snap); err != nil {
			return fail(err)
		}
	}
	d.Revision, d.BaseHash, d.DeskDecisions, d.AppliedRuns = 0, "", nil, nil
	if snap.Json["document.json"], err = json.Marshal(d); err != nil {
		return fail(err)
	}
	memory, err := ReadCanvasMemory(root, ref.Dir)
	if err != nil {
		return fail(err)
	}
	if ProjectCanvasMemory(&memory, d); len(memory.Cards) > 0 {
		memory.Revision, memory.Clusters = 0, nil
		if snap.Json["memory.json"], err = json.Marshal(memory); err != nil {
			return fail(err)
		}
	}
	// Copies under study-assets travel as they are, except JSON records that
	// name files by their library path.
	prefix := ref.Dir + "/study-assets/"
	rewrite := func(field, s string) (string, error) {
		if tail, ok := strings.CutPrefix(s, prefix); ok && pathField(field) {
			if !withMedia && portable.IsVideoFile(tail) {
				return "", nil
			}
			return "assets/" + tail, nil
		}
		switch field {
		case "materialId":
			return snap.refs[s], nil
		case "spaceId":
			return bundleSelf, nil
		case "canvasId", "workspace_id":
			if s == ref.id || s == ref.raw {
				return bundleSelf, nil
			}
			return "", nil
		case "source_lecture_id", "original_path":
			return "", nil
		}
		return s, nil
	}
	snap.Json["document.json"], err = remapJSON(snap.Json["document.json"], func(field, value string) (string, error) {
		if value == bundleSelf {
			return value, nil
		}
		return rewrite(field, value)
	})
	if err != nil {
		return fail(err)
	}
	err = walkCanvasFiles(root, ref.Dir+"/study-assets", func(file string) error {
		rel := strings.TrimPrefix(file, prefix)
		if strings.HasSuffix(rel, ".tmp") || !withMedia && portable.IsVideoFile(rel) {
			return nil
		}
		name := "assets/" + rel
		if !strings.HasPrefix(rel, "attachments/") || path.Ext(rel) != ".json" {
			snap.Files[name] = func() (io.ReadCloser, error) { return root.Open(file) }
			return nil
		}
		raw, err := ReadCanvasJSON(root, file, StudyAttachmentLimit)
		if err == nil {
			snap.Json[name], err = remapJSON(raw, rewrite)
		}
		return err
	})
	if err != nil {
		return fail(err)
	}
	err = l.Native.Snapshot().WalkTrees(ref.id, func(conv spaces.Conversation, file string) error {
		name := conv.Key(l.Native.Snapshot().Format) + ".json"
		raw, err := ReadCanvasJSON(root, file, StudyDocumentLimit)
		if err == nil {
			// Exclude names and digests too, including inactive versions.
			var conversation map[string]any
			dec := json.NewDecoder(bytes.NewReader(raw))
			dec.UseNumber()
			if dec.Decode(&conversation) != nil || dec.Decode(new(any)) != io.EOF {
				return ErrStudyInvalid
			}
			for _, key := range []string{"turns", "inactiveTurns"} {
				turns, _ := conversation[key].([]any)
				for _, v := range turns {
					turn, _ := v.(map[string]any)
					delete(turn, "files")
				}
			}
			clean, e := json.Marshal(conversation)
			if e != nil {
				return e
			}
			snap.Json["conversations/"+name], err = remapJSON(clean, rewrite)
		}
		return err
	})
	if err != nil {
		return fail(err)
	}
	return snap, root, nil
}

// walkCanvasFiles visits the regular files under rel, skipping hidden names
// and refusing links.
func walkCanvasFiles(root *os.Root, rel string, visit func(string) error) error {
	if err := CheckedStudyDir(root, rel, false); errors.Is(err, os.ErrNotExist) {
		return nil
	} else if err != nil {
		return err
	}
	return fs.WalkDir(root.FS(), rel, func(file string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if file == rel+"/chat-attachments" && path.Base(rel) == "study-assets" {
			if entry.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if strings.HasPrefix(entry.Name(), ".") {
			if entry.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if entry.Type()&fs.ModeSymlink != 0 {
			return ErrStudyInvalid
		}
		if entry.IsDir() {
			return nil
		}
		if !entry.Type().IsRegular() {
			return ErrStudyInvalid
		}
		return visit(file)
	})
}
