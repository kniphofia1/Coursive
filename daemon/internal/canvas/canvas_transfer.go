package canvas

import (
	"context"
	"encoding/json"
	"io/fs"
	"maps"
	"net/url"
	"os"
	"slices"
	"strings"
	"sync"
)

// A clipboard names an exact saved graph. A paste cannot silently pick up newer
// content from a different device. Only a live cut in the app requests a move.
type TransferRequest struct {
	Source     string     `json:"source"`
	SourceBase string     `json:"source_base"`
	Target     string     `json:"target"`
	TargetBase string     `json:"target_base"`
	Cards      []string   `json:"cards"`
	Ink        []string   `json:"ink"`
	Layer      string     `json:"layer"`
	At         *DeskPoint `json:"at"`
	Move       bool       `json:"move"`
	Child      string     `json:"child"`
	Undo       string     `json:"undo"`
}

type TransferResult struct {
	Source   string   `json:"source"`
	Target   string   `json:"target"`
	Cards    []string `json:"cards"`
	Receipt  string   `json:"receipt,omitempty"`
	Retained bool     `json:"retained,omitempty"`
}

type transferReceipt struct {
	TransferResult
	beforeSource, beforeTarget []byte
	sourceBase, targetBase     string
	child                      string
	files                      map[string]transferStamp
}

// A child may gain attachments, drafts or externally written files without a
// change to its document revision. Never discard them on an inverse split.
type transferStamp struct {
	Size, Modified int64
	Mode           fs.FileMode
}

func transferFiles(root *os.Root, dir string) (map[string]transferStamp, error) {
	stamps := map[string]transferStamp{}
	e := fs.WalkDir(root.FS(), dir, func(p string, d fs.DirEntry, e error) error {
		if e != nil {
			return e
		}
		if d.IsDir() {
			return nil
		}
		info, e := d.Info()
		if e != nil {
			return e
		}
		if !info.Mode().IsRegular() {
			return ErrStudyConflict
		}
		stamps[strings.TrimPrefix(p, dir+"/")] = transferStamp{info.Size(), info.ModTime().UnixNano(), info.Mode()}
		return nil
	})
	return stamps, e
}

type transferHistory struct {
	sync.Mutex
	entries []transferReceipt
}

func (h *transferHistory) remember(r transferReceipt) {
	h.Lock()
	defer h.Unlock()
	total := 0
	h.entries = append(h.entries, r)
	for i := len(h.entries) - 1; i >= 0; i-- {
		total += len(h.entries[i].beforeSource) + len(h.entries[i].beforeTarget)
		if total > 80<<20 || len(h.entries)-i > 40 {
			h.entries = slices.Delete(h.entries, 0, i+1)
			break
		}
	}
}

type transferBoard struct {
	canvasRef
	StudyDocument
}

func (l *Service) transferBoard(ctx context.Context, r *os.Root, id string) (transferBoard, error) {
	ref, e := l.CanvasRefLocked(ctx, r, id)
	if e != nil {
		return transferBoard{}, e
	}
	d, e := ReadStudy(r, ref.Dir)
	return transferBoard{ref, d}, e
}
func (l *Service) publishTransfer(ctx context.Context, r *os.Root, b transferBoard) (string, error) {
	id := ""
	if b.kind == "lecture" {
		id = b.raw
	}
	saved, e := l.SaveStudy(ctx, r, b.Dir, id, b.StudyDocument)
	return saved.BaseHash, e
}

type transferSelection struct {
	cards, ink               map[string]string
	left, top, right, bottom float64
}

func (s *transferSelection) include(b LayoutBox) {
	s.left, s.top = min(s.left, b.X), min(s.top, b.Y)
	s.right, s.bottom = max(s.right, b.X+b.W), max(s.bottom, b.Y+b.H)
}

func selectTransfer(d StudyDocument, q TransferRequest) (transferSelection, error) {
	s := transferSelection{map[string]string{}, map[string]string{}, 1e10, 1e10, -1e10, -1e10}
	if q.SourceBase == "" || q.SourceBase != d.BaseHash {
		return s, ErrStudyConflict
	}
	for _, id := range q.Cards {
		s.cards[id] = StudyID()
	}
	for _, id := range q.Ink {
		s.ink[id] = StudyID()
	}
	for _, c := range d.Objects {
		if c.SectionID != "" && s.cards[c.SectionID] != "" {
			s.cards[c.ID] = StudyID()
		}
	}
	nc, ni := 0, 0
	for _, c := range d.Objects {
		if s.cards[c.ID] == "" {
			continue
		}
		if q.Move && (c.PositionLocked || !deskEditable(&d, c.Layer) || c.Type == "lecture" || c.Type == "conversation" || c.Generation == "import-pending" || c.Generation == "audio-recording") {
			return s, ErrStudyInvalid
		}
		nc++
		s.include(visualBox(c))
	}
	for _, v := range d.Strokes {
		if s.cards[v.Anchor] != "" {
			s.ink[v.ID] = StudyID()
		}
		if s.ink[v.ID] == "" {
			continue
		}
		if v.Anchor != "" && s.cards[v.Anchor] == "" || q.Move && !deskEditable(&d, v.Layer) {
			return s, ErrStudyInvalid
		}
		ni++
		if v.Anchor == "" {
			for _, p := range v.Points {
				s.include(LayoutBox{X: p[0], Y: p[1]})
			}
		}
	}
	if nc != len(s.cards) || ni != len(s.ink) || nc+ni == 0 || q.Child != "" && nc == 0 {
		return s, ErrStudyInvalid
	}
	return s, nil
}

// Transfer only owned identities. Unrecognized fields on historical links survive.
func remapReadingMarks(card *StudyObject, workspace string) {
	card.ReadingMarks = slices.Clone(card.ReadingMarks)
	for i, row := range card.ReadingMarks {
		var mark map[string]json.RawMessage
		var anchor map[string]json.RawMessage
		if json.Unmarshal(row, &mark) != nil || json.Unmarshal(mark["anchor"], &anchor) != nil || anchor == nil {
			continue
		}
		anchor["objectId"], _ = json.Marshal(card.ID)
		anchor["canvasId"], _ = json.Marshal(workspace)
		mark["anchor"], _ = json.Marshal(anchor)
		card.ReadingMarks[i], _ = json.Marshal(mark)
	}
}

func (l *Service) placeTransfer(ctx context.Context, r *os.Root, src transferBoard, dst *transferBoard, q TransferRequest, s transferSelection) ([]string, error) {
	if q.Layer == "" {
		for _, layer := range dst.Layers {
			if layer.Visible && !layer.Locked {
				q.Layer = layer.ID
				break
			}
		}
	}
	if !deskEditable(&dst.StudyDocument, q.Layer) {
		return nil, ErrStudyInvalid
	}
	dx, dy := 40-s.left, 70-s.top
	if q.At != nil {
		dx, dy = q.At.X-(s.left+s.right)/2, q.At.Y-(s.top+s.bottom)/2
	} else if q.Child == "" {
		walls := []LayoutBox{}
		for _, c := range dst.Objects {
			walls = append(walls, visualBox(c))
		}
		pos, e := SolveLayout(LayoutRequest{LayoutHint{Origin: DeskPoint{40, 70}}, []LayoutBox{{ID: "group", W: max(24, s.right-s.left), H: max(24, s.bottom-s.top)}}, walls})
		if e != nil {
			return nil, e
		}
		dx, dy = pos["group"].X-s.left, pos["group"].Y-s.top
	}
	copied := map[string]string{}
	var ids []string
	for _, c := range src.Objects {
		if s.cards[c.ID] == "" {
			continue
		}
		card, files, e := l.prepareCard(ctx, r, src.canvasRef, dst.canvasRef, c, src.Revision)
		if e != nil {
			return nil, e
		}
		// The single-card fork may flatten course-bound readers for a
		// notebook. That is never a safe way to remove the original.
		if q.Move && (c.Type != card.Type || c.Generation != card.Generation) {
			return nil, ErrStudyInvalid
		}
		if e = l.finishFork(ctx, r, dst.id, src.id, dst.Dir, &card, files, copied); e != nil {
			return nil, e
		}
		card.ID, card.Layer = s.cards[c.ID], q.Layer
		card.X, card.Y = c.X+dx, c.Y+dy
		remapReadingMarks(&card, dst.id)
		card.SectionID = s.cards[c.SectionID]
		card.PDFColumn = s.cards[c.PDFColumn]
		// Retain internal citations without claiming ownership of external files.
		for _, a := range c.Sources {
			if id := s.cards[a.ObjectID]; id != "" {
				a.ID, a.WorkspaceID, a.ObjectID = StudyID(), dst.id, id
				a.SourceLectureID, a.OriginalPath = "", ""
				card.Sources = append(card.Sources, a)
			}
		}
		if !q.Move {
			card.TermScope, card.TermSlug = "", ""
		}
		ids = append(ids, card.ID)
		dst.Objects = append(dst.Objects, card)
	}
	gestures := map[string]string{}
	for _, v := range src.Strokes {
		if s.ink[v.ID] == "" {
			continue
		}
		v.ID, v.Layer, v.Anchor = s.ink[v.ID], q.Layer, s.cards[v.Anchor]
		if v.Gesture != "" {
			if gestures[v.Gesture] == "" {
				gestures[v.Gesture] = StudyID()
			}
			v.Gesture = gestures[v.Gesture]
		}
		if v.Space == "pdf_page_norm" || v.Space == "md_doc_local" {
			dst.Strokes = append(dst.Strokes, v)
			continue
		}
		v.Points = slices.Clone(v.Points)
		for i := range v.Points {
			v.Points[i][0] += dx
			v.Points[i][1] += dy
		}
		dst.Strokes = append(dst.Strokes, v)
	}
	transferPresentation(src.StudyDocument, &dst.StudyDocument, s.ink, q.Layer, dx, dy)
	for _, edge := range src.Connections {
		if s.cards[edge.From] != "" && s.cards[edge.To] != "" {
			edge.ID, edge.From, edge.To = StudyID(), s.cards[edge.From], s.cards[edge.To]
			if edge.AnchorLink != nil {
				a := *edge.AnchorLink
				a.ID, a.Source.Card, a.Target.Card = edge.ID, edge.From, edge.To
				for _, p := range []*Locator{&a.Source, &a.Target} {
					p.StrokeIDs = slices.Clone(p.StrokeIDs)
					for i, id := range p.StrokeIDs {
						if v := s.ink[id]; v != "" {
							p.StrokeIDs[i] = v
						}
					}
				}
				edge.AnchorLink = &a
			}
			dst.Connections = append(dst.Connections, edge)
		}
	}
	dst.Version = max(dst.Version, src.Version)
	return ids, nil
}

func removeTransfer(src *transferBoard, s transferSelection, child, target, first string) {
	layer := ""
	src.Objects = slices.DeleteFunc(src.Objects, func(c StudyObject) bool {
		if s.cards[c.ID] == "" {
			return false
		}
		if layer == "" {
			layer = c.Layer
		}
		return true
	})
	src.InkBeautify = slices.DeleteFunc(src.InkBeautify, func(g InkBeautifyGroup) bool {
		return slices.ContainsFunc(g.SourceStrokeIDs, func(id string) bool { return s.ink[id] != "" })
	})
	src.Strokes = slices.DeleteFunc(src.Strokes, func(v StudyStroke) bool { return s.ink[v.ID] != "" })
	src.Connections = slices.DeleteFunc(src.Connections, func(edge StudyConnection) bool { return s.cards[edge.From] != "" || s.cards[edge.To] != "" })
	if child != "" {
		link := "coursive://canvas/" + url.PathEscape(target) + "/" + url.PathEscape(first)
		src.Objects = append(src.Objects, StudyObject{ID: StudyID(), Type: "text", Layer: layer, Title: child, Text: link, Portal: link, X: s.left, Y: s.top, W: 320, H: 142})
	}
}

func (l *Service) Transfer(ctx context.Context, active string, q TransferRequest) (TransferResult, error) {
	var receipt transferReceipt
	if q.Undo != "" {
		return l.undoTransfer(ctx, active, q.Undo)
	}
	if q.Source == "" || active != q.Source && active != q.Target || q.Source == q.Target || len(q.Cards) > 2000 || len(q.Ink) > 30000 {
		return TransferResult{}, ErrStudyInvalid
	}
	r, e := os.OpenRoot(l.Root)
	if e != nil {
		return TransferResult{}, e
	}
	defer r.Close()
	unlock := l.Entities.Acquire(l.boardKey(q.Source))
	src, e := l.transferBoard(ctx, r, q.Source)
	unlock()
	if e != nil {
		return TransferResult{}, e
	}
	if q.Child != "" {
		if !q.Move || q.Target != "" || active != q.Source {
			return TransferResult{}, ErrStudyInvalid
		}
	}
	sel, e := selectTransfer(src.StudyDocument, q)
	if e != nil {
		return TransferResult{}, e
	}
	if q.Child != "" {
		child, e := l.CreateCanvas(ctx, q.Child, src.packs)
		if e != nil {
			return TransferResult{}, e
		}
		q.Target, receipt.child = child.ID, child.Title
	}
	defer l.Entities.Acquire(l.boardKey(q.Source), l.boardKey(q.Target))()
	dst, e := l.transferBoard(ctx, r, q.Target)
	if e != nil {
		return TransferResult{}, e
	}
	if (q.TargetBase != "" && dst.BaseHash != q.TargetBase) || q.Child != "" && dst.Revision != 0 {
		return TransferResult{}, ErrStudyConflict
	}
	if current, e := l.transferBoard(ctx, r, q.Source); e != nil || current.BaseHash != src.BaseHash || current.Dir != src.Dir {
		return TransferResult{}, ErrStudyConflict
	}
	receipt.beforeTarget, e = json.Marshal(dst.StudyDocument)
	if e != nil {
		return TransferResult{}, e
	}
	receipt.Source, receipt.Target = q.Source, q.Target
	receipt.Cards, e = l.placeTransfer(ctx, r, src, &dst, q, sel)
	if e != nil {
		return TransferResult{}, e
	}
	if q.Move {
		receipt.beforeSource, e = json.Marshal(src.StudyDocument)
		if e != nil {
			return TransferResult{}, e
		}
		first := ""
		if len(receipt.Cards) > 0 {
			first = receipt.Cards[0]
		}
		removeTransfer(&src, sel, q.Child, q.Target, first)
		if e = ValidateStudy(src.StudyDocument, r, src.Dir, src.kind == "notebook"); e != nil {
			return TransferResult{}, e
		}
	}
	receipt.targetBase, e = l.publishTransfer(ctx, r, dst)
	if e != nil {
		return TransferResult{}, e
	}
	// The destination is durable before we ever publish a removal. A lost
	// connection or conflict here leaves two copies and an explicit warning.
	if q.Move {
		receipt.sourceBase, e = l.publishTransfer(ctx, r, src)
		if e != nil {
			receipt.Retained = true
			receipt.beforeSource = nil
			receipt.sourceBase = ""
		}
	}
	if receipt.child != "" {
		receipt.files, _ = transferFiles(r, dst.Dir)
	}
	receipt.Receipt = StudyID()
	l.transfers.remember(receipt)
	return receipt.TransferResult, nil
}

func (l *Service) undoTransfer(ctx context.Context, active, key string) (TransferResult, error) {
	l.transfers.Lock()
	var receipt transferReceipt
	for _, r := range l.transfers.entries {
		if r.Receipt == key {
			receipt = r
			break
		}
	}
	l.transfers.Unlock()
	if receipt.Receipt == "" || active != receipt.Source && active != receipt.Target {
		return TransferResult{}, ErrStudyConflict
	}
	defer l.Entities.Acquire(l.boardKey(receipt.Source), l.boardKey(receipt.Target))()
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return TransferResult{}, e
	}
	defer root.Close()
	load := func(id, base string, data []byte) (transferBoard, error) {
		b, e := l.transferBoard(ctx, root, id)
		if e != nil || b.BaseHash != base {
			return b, ErrStudyConflict
		}
		var prior StudyDocument
		if e = json.Unmarshal(data, &prior); e != nil {
			return b, e
		}
		prior.Version = max(prior.Version, b.Version)
		prior.BaseHash, prior.Revision = b.BaseHash, b.Revision
		b.StudyDocument = prior
		return b, nil
	}
	dst, e := load(receipt.Target, receipt.targetBase, receipt.beforeTarget)
	if e != nil {
		return TransferResult{}, e
	}
	if receipt.child != "" {
		files, err := transferFiles(root, dst.Dir)
		if err != nil || !maps.Equal(files, receipt.files) || dst.title != receipt.child || dst.kind != "notebook" {
			return TransferResult{}, ErrStudyConflict
		}
		for _, c := range l.Native.Snapshot().Conversations {
			if c.CanvasID == dst.id {
				return TransferResult{}, ErrStudyConflict
			}
		}
	}
	// Inverse publication order protects the only copy during undo as well.
	if receipt.sourceBase != "" {
		src, e := load(receipt.Source, receipt.sourceBase, receipt.beforeSource)
		if e != nil {
			return TransferResult{}, e
		}
		if _, e = l.publishTransfer(ctx, root, src); e != nil {
			return TransferResult{}, e
		}
	}
	if receipt.child != "" {
		if e = l.Native.RemoveBoard(root, dst.id); e == nil {
			e = l.DropSummary(context.WithoutCancel(ctx), dst.id)
		}
	} else {
		_, e = l.publishTransfer(ctx, root, dst)
	}
	if e != nil {
		return TransferResult{}, e
	}
	l.transfers.Lock()
	l.transfers.entries = slices.DeleteFunc(l.transfers.entries, func(r transferReceipt) bool { return r.Receipt == key })
	l.transfers.Unlock()
	return receipt.TransferResult, nil
}
