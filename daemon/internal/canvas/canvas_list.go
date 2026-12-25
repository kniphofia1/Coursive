package canvas

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

type CanvasSummary struct {
	ID            string   `json:"id"`
	BundleMode    string   `json:"bundle_mode,omitempty"` // Only on the import response.
	SpaceID       string   `json:"spaceId"`
	LectureID     string   `json:"lectureId,omitempty"`
	Kind          string   `json:"kind"`
	Title         string   `json:"title"`
	PackIDs       []string `json:"pack_ids"`
	Pinned        bool     `json:"pinned"`
	CardCount     int      `json:"card_count"`
	PendingDrafts int      `json:"pending_drafts"`
	UpdatedAt     int64    `json:"updated_at"`
	OpenedMillis  int64    `json:"-"`
	LastOpenedAt  int64    `json:"last_opened_at"`
}

// CanvasPatch changes a canvas's title, course or pin; LastOpenedAt records
// a visit on this device.
type CanvasPatch struct {
	Title        *string   `json:"title"`
	PackIDs      *[]string `json:"pack_ids"`
	Pinned       *bool     `json:"pinned"`
	LastOpenedAt *int64    `json:"last_opened_at"`
}

// UntitledCanvas names a canvas started without a title.
const UntitledCanvas = "未命名画布"

func HasCanvas(root *os.Root, dir string) (bool, error) {
	empty, err := canvasfiles.Empty(root, dir)
	return !empty, err
}

// canvasUpdated is the newest of the metadata time and the canvas files' times, in seconds.
func canvasUpdated(root *os.Root, ref canvasRef) int64 {
	at := ref.metaUpdated
	for _, rel := range []string{canvasfiles.Directory + "/changes", canvasfiles.Directory, "canvas.json"} {
		if st, err := root.Lstat(ref.Dir + "/" + rel); err == nil {
			at = max(at, st.ModTime().Unix())
		}
	}
	return at
}

func PendingDeskDrafts(root *os.Root, dir string, d StudyDocument) (int, error) {
	f, err := root.Open(dir + "/study-drafts")
	if errors.Is(err, os.ErrNotExist) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	defer f.Close()
	entries, err := f.ReadDir(-1)
	if err != nil {
		return 0, err
	}
	n := 0
	for _, e := range entries {
		if task, ok := strings.CutSuffix(e.Name(), ".json"); ok && NotebookID.MatchString(task) && DeskStatus(d, task).State == "pending" {
			n++
		}
	}
	return n, nil
}

func (l *Service) canvasSummaryLocked(root *os.Root, ref canvasRef, visits map[string]int64) (CanvasSummary, error) {
	s := CanvasSummary{ID: ref.id, Kind: ref.kind, Title: ref.title, PackIDs: []string{}, Pinned: ref.pinned, OpenedMillis: visits[ref.kind+"/"+ref.raw], LastOpenedAt: visits[ref.kind+"/"+ref.raw] / 1000}
	s.SpaceID = ref.space
	if ref.kind == "lecture" {
		s.LectureID = ref.raw
	}
	s.PackIDs = append(s.PackIDs, ref.packs...)
	d, err := ReadStudy(root, ref.Dir)
	if err != nil {
		return s, err
	}
	s.CardCount = len(d.Objects) + len(d.PluginObjects)
	if s.PendingDrafts, err = PendingDeskDrafts(root, ref.Dir, d); err != nil {
		return s, err
	}
	s.UpdatedAt = canvasUpdated(root, ref)
	return s, nil
}

func (l *Service) canvasVisits(ctx context.Context) (map[string]int64, error) {
	visits, err := l.Store.CanvasVisits(ctx)
	if err != nil {
		return nil, err
	}
	out := make(map[string]int64, len(visits))
	for _, v := range visits {
		out[v.Kind+"/"+v.ID] = v.OpenedAt
	}
	return out, nil
}

// skippedCanvas is a damaged or partly synced entry a listing leaves out.
func skippedCanvas(err error) bool {
	var syntax *json.SyntaxError
	var typ *json.UnmarshalTypeError
	return errors.Is(err, os.ErrNotExist) || errors.Is(err, ErrStudyInvalid) || errors.Is(err, ErrStudyLimit) ||
		errors.Is(err, ErrStudyConflict) || errors.As(err, &syntax) || errors.As(err, &typ)
}

func (l *Service) CanvasIDs(ctx context.Context, pack string) ([]string, error) {
	g := l.Native.Snapshot()
	ids := make([]string, 0, len(g.Canvases))
	for id, b := range g.Canvases {
		if pack == "" || slices.Contains(canvasPacks(g, b), pack) {
			ids = append(ids, id)
		}
	}
	slices.Sort(ids)
	return ids, ctx.Err()
}

// canvasRefsLocked resolves ids to canvases that hold a saved canvas, leaving
// out damaged or partly synced entries. The caller holds entities.
func (l *Service) canvasRefsLocked(ctx context.Context, root *os.Root, ids []string) ([]canvasRef, error) {
	var refs []canvasRef
	for _, id := range ids {
		ref, err := l.CanvasRefLocked(ctx, root, id)
		if skippedCanvas(err) {
			continue
		}
		if err != nil {
			return nil, err
		}
		if ref.kind == "lecture" {
			if ok, err := HasCanvas(root, ref.Dir); err != nil {
				return nil, err
			} else if !ok {
				continue
			}
		}
		refs = append(refs, ref)
	}
	return refs, nil
}

// ListCanvases lists notebooks and lecture canvases with a saved canvas,
// pinned first, then by latest visit and last change.
func (l *Service) ListCanvases(ctx context.Context, pack, q string, limit int) ([]CanvasSummary, error) {
	if limit < 0 {
		return nil, ErrStudyInvalid
	}
	visits, err := l.canvasVisits(ctx)
	if err != nil {
		return nil, err
	}
	ids, err := l.CanvasIDs(ctx, pack)
	if err != nil {
		return nil, err
	}
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	refs, err := l.canvasRefsLocked(ctx, root, ids)
	if err != nil {
		return nil, err
	}
	q = strings.ToLower(strings.TrimSpace(q))
	out := []CanvasSummary{}
	for _, ref := range refs {
		if !strings.Contains(strings.ToLower(ref.title), q) {
			continue
		}
		s, err := l.canvasSummaryLocked(root, ref, visits)
		if skippedCanvas(err) {
			continue
		}
		if err != nil {
			return nil, err
		}
		out = append(out, s)
	}
	sort.Slice(out, func(i, j int) bool {
		a, b := out[i], out[j]
		if a.Pinned != b.Pinned {
			return a.Pinned
		}
		if a.OpenedMillis != b.OpenedMillis {
			return a.OpenedMillis > b.OpenedMillis
		}
		if a.UpdatedAt != b.UpdatedAt {
			return a.UpdatedAt > b.UpdatedAt
		}
		return a.ID < b.ID
	})
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

// CanvasSummaryOf returns the summary of one canvas.
func (l *Service) CanvasSummaryOf(ctx context.Context, id string) (CanvasSummary, error) {
	visits, err := l.canvasVisits(ctx)
	if err != nil {
		return CanvasSummary{}, err
	}
	defer l.Entities.Acquire(l.boardKey(id))()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return CanvasSummary{}, err
	}
	defer root.Close()
	ref, err := l.CanvasRefLocked(ctx, root, id)
	if err != nil {
		return CanvasSummary{}, err
	}
	return l.canvasSummaryLocked(root, ref, visits)
}

func (l *Service) validateCanvasCourses(ctx context.Context, packs []string) error {
	if len(packs) > 32 {
		return ErrStudyLimit
	}
	for i, course := range packs {
		if course == "" || len(course) > 512 || slices.Contains(packs[:i], course) {
			return ErrStudyInvalid
		}
		if _, err := l.Store.Course(ctx, course); err != nil {
			return err
		}
	}
	return nil
}

// CreateCanvas starts a notebook associated with its selected courses.
func (l *Service) CreateCanvas(ctx context.Context, title string, packs []string) (CanvasSummary, error) {
	if strings.TrimSpace(title) == "" {
		title = UntitledCanvas
	}
	n, err := l.createNotebook(ctx, title, packs)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return CanvasSummary{}, ErrStudyInvalid
		}
		return CanvasSummary{}, err
	}
	return l.CanvasSummaryOf(ctx, n.ID)
}

func (l *Service) CreateDeskCanvas(ctx context.Context, operation, title string, packs []string) (CanvasSummary, error) {
	n, e := l.createNotebookID(ctx, vault.MaterialHash([]byte(operation))[:32], title, packs)
	if e != nil {
		return CanvasSummary{}, e
	}
	return l.CanvasSummaryOf(ctx, n.ID)
}

func (l *Service) PatchCanvas(ctx context.Context, id string, p CanvasPatch) (CanvasSummary, error) {
	kind, raw, err := l.ResolveCanvas(id)
	if err != nil {
		return CanvasSummary{}, err
	}
	if p.LastOpenedAt != nil {
		if *p.LastOpenedAt < 0 {
			return CanvasSummary{}, ErrStudyInvalid
		}
		if err := l.VisitCanvas(ctx, kind, raw); err != nil {
			return CanvasSummary{}, err
		}
	}
	if p.Title != nil || p.PackIDs != nil || p.Pinned != nil {
		if err := l.patchCanvasMeta(ctx, id, p); err != nil {
			return CanvasSummary{}, err
		}
	}
	return l.CanvasSummaryOf(ctx, id)
}

func (l *Service) patchCanvasMeta(ctx context.Context, id string, p CanvasPatch) error {
	course := ""
	if p.PackIDs != nil {
		if kind, _, e := l.ResolveCanvas(id); e != nil || kind == "lecture" {
			return ErrStudyInvalid
		}
		if err := l.validateCanvasCourses(ctx, *p.PackIDs); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ErrStudyInvalid
			}
			return err
		}
		if len(*p.PackIDs) > 0 {
			course = (*p.PackIDs)[0]
		}
	}
	title := ""
	if p.Title != nil {
		title = strings.TrimSpace(*p.Title)
		if title == "" || len(title) > 512 {
			return ErrStudyInvalid
		}
	}
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	ref, err := l.CanvasRefLocked(ctx, root, id)
	if err != nil {
		return err
	}
	return l.writeCanvasMeta(ctx, root, ref, p, title, course)
}

func (l *Service) writeCanvasMeta(ctx context.Context, root *os.Root, ref canvasRef, p CanvasPatch, title, course string) error {
	var links []string
	if p.PackIDs != nil {
		var err error
		links, err = l.linkCourses(ctx, *p.PackIDs)
		if err != nil {
			return err
		}
		links = slices.DeleteFunc(links, func(id string) bool { return id == ref.space })
	}
	return l.Native.UpdateCanvas(root, ref.id, func(c *spaces.Canvas) error {
		if p.Title != nil {
			c.Title = title
		}
		if p.Pinned != nil {
			c.Pinned = *p.Pinned
		}
		if p.PackIDs != nil {
			v := slices.Clone(*p.PackIDs)
			c.PackIDs = &v
			c.LinkedSpaces = links
		}
		c.Updated = time.Now().Unix()
		return nil
	})
}

// DeleteCanvas removes a notebook with its files, or a lecture canvas's
// cards, ink and drafts; the lecture and its media stay. With onlyEmpty it
// removes only an untitled notebook that was never saved.
func (l *Service) DeleteCanvas(ctx context.Context, id string, onlyEmpty bool) error {
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	ref, err := l.CanvasRefLocked(ctx, root, id)
	if err != nil {
		return err
	}
	if onlyEmpty {
		for _, conv := range l.Native.Snapshot().Conversations {
			if conv.CanvasID == id {
				return ErrStudyConflict
			}
		}
		if ref.kind != "notebook" || ref.title != UntitledCanvas {
			return ErrStudyConflict
		}
		d, err := ReadStudy(root, ref.Dir)
		if err != nil {
			return err
		}
		if d.Revision != 0 || len(d.Objects)+len(d.PluginObjects)+len(d.Strokes) != 0 {
			return ErrStudyConflict
		}
		for _, name := range []string{"study-assets", "study-drafts", "study-conversations"} {
			if _, err := root.Lstat(ref.Dir + "/" + name); err == nil {
				return ErrStudyConflict
			} else if !errors.Is(err, os.ErrNotExist) {
				return err
			}
		}
	}
	if onlyEmpty {
		// Finder and other native editors can add an original without taking entities.
		// Detach the notebook from its public path before testing the directory.
		// Never recursively remove materials, even if a writer still has it open.
		if err := vault.At(root).Remove(ref.Dir + "/materials"); err != nil && !errors.Is(err, os.ErrNotExist) {
			return ErrStudyConflict
		}
		stage := ref.Dir + ".cleanup-" + StudyID()
		if err = vault.At(root).Rename(ref.Dir, stage); err != nil {
			return err
		}
		if err := vault.At(root).Remove(stage + "/materials"); err != nil && !errors.Is(err, os.ErrNotExist) {
			return errors.Join(ErrStudyConflict, vault.At(root).Rename(stage, ref.Dir))
		}
		entries, err := fs.ReadDir(root.FS(), stage)
		if err != nil {
			return errors.Join(err, vault.At(root).Rename(stage, ref.Dir))
		}
		for _, entry := range entries {
			if entry.Name() != canvasfiles.Directory && entry.Name() != "canvas.json" {
				return errors.Join(ErrStudyConflict, vault.At(root).Rename(stage, ref.Dir))
			}
		}
		if err := vault.At(root).RemoveAll(stage); err != nil {
			return err
		}
	} else if ref.kind == "notebook" {
		err = l.Native.RemoveBoard(root, ref.id)
	} else {
		for _, name := range []string{canvasfiles.Directory, "study-drafts"} {
			if err = vault.At(root).RemoveAll(ref.Dir + "/" + name); err != nil {
				break
			}
		}
	}
	if err != nil {
		return err
	}
	if onlyEmpty && ref.kind == "notebook" {
		l.Native.ForgetCanvas(ref.id)
	}
	_, err = l.Store.DB.ExecContext(ctx, "DELETE FROM canvas_visits WHERE canvas_id=?", ref.id)
	return err
}

type canvasRef struct {
	id, space, kind, raw, Dir, title, course string
	packs                                    []string
	pinned                                   bool
	metaUpdated                              int64
}

// CompareCanvasCourses makes an approval and its undo conditional on the
// membership that was shown. Preserve concurrent edits to other metadata.
func (l *Service) CompareCanvasCourses(ctx context.Context, id string, before, after []string) error {
	if err := l.validateCanvasCourses(ctx, after); err != nil {
		return err
	}
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	ref, err := l.CanvasRefLocked(ctx, root, id)
	if err != nil {
		return err
	}
	if ref.kind == "lecture" || !slices.Equal(ref.packs, before) {
		return ErrStudyConflict
	}
	return l.writeCanvasMeta(ctx, root, ref, CanvasPatch{PackIDs: &after}, "", "")
}
