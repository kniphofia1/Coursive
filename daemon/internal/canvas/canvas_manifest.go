package canvas

import (
	"context"
	"encoding/json"
	"errors"
	"math"
	"os"
	"path"
	"slices"
	"strings"
)

const DefaultManifestBytes = 6144

type ManifestViewport struct{ X, Y, W, H float64 }

type ManifestCard struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	Type  string `json:"type"`
	Group string `json:"group"`
}

type ManifestEdge struct {
	From     string `json:"from"`
	To       string `json:"to"`
	Label    string `json:"label"`
	FromEdge string `json:"from_edge,omitempty"`
	ToEdge   string `json:"to_edge,omitempty"`
}

type CanvasManifest struct {
	CanvasID  string         `json:"canvas_id"`
	Title     string         `json:"title"`
	CourseID  string         `json:"course_id"`
	Cards     []ManifestCard `json:"cards"`
	Edges     []ManifestEdge `json:"edges"`
	Files     []string       `json:"files"`
	Truncated bool           `json:"truncated"`
}

type rankedCard struct {
	item     ManifestCard
	inView   bool
	distance float64
}

func (v ManifestViewport) Valid() bool {
	return finite(v.X) && finite(v.Y) && finite(v.W) && finite(v.H) && v.W > 0 && v.H > 0
}

func ManifestLabel(s string) string {
	runes := []rune(s)
	if len(runes) > 80 {
		return string(runes[:79]) + "…"
	}
	return s
}

func rankedManifestCards(d StudyDocument, v *ManifestViewport) []rankedCard {
	visible := map[string]bool{}
	for _, layer := range d.Layers {
		visible[layer.ID] = layer.Visible
	}
	cards := make([]rankedCard, 0, len(d.Objects)+len(d.PluginObjects))
	add := func(card ManifestCard, x, y, w, h, angle float64) {
		if v == nil {
			cards = append(cards, rankedCard{item: card})
			return
		}
		cx, cy := x+w/2, y+h/2
		sin, cos := math.Sincos(angle)
		hw, hh := (math.Abs(cos)*w+math.Abs(sin)*h)/2, (math.Abs(sin)*w+math.Abs(cos)*h)/2
		in := cx+hw > v.X && cx-hw < v.X+v.W && cy+hh > v.Y && cy-hh < v.Y+v.H
		cards = append(cards, rankedCard{card, in, math.Hypot(cx-v.X-v.W/2, cy-v.Y-v.H/2)})
	}
	for _, o := range d.Objects {
		if !visible[o.Layer] || o.Type == "conversation" && o.Generation != "markdown-aside" && o.Generation != "selection-aside" {
			continue
		}
		title := o.HeaderTitle
		if title == "" {
			title = o.Title
		}
		add(ManifestCard{o.ID, ManifestLabel(title), o.Type, o.Layer}, o.X, o.Y, o.W, o.H, o.Rotation)
	}
	for _, o := range d.PluginObjects {
		g := o.Geometry
		add(ManifestCard{o.ID, ManifestLabel(o.Content.Title), o.Type, o.CreatedBy.PluginID}, g.X, g.Y, g.W, g.H, 0)
	}
	if v == nil {
		return cards
	}
	slices.SortFunc(cards, func(a, b rankedCard) int {
		if a.inView != b.inView {
			if a.inView {
				return -1
			}
			return 1
		}
		if a.distance < b.distance {
			return -1
		}
		if a.distance > b.distance {
			return 1
		}
		return strings.Compare(a.item.ID, b.item.ID)
	})
	return cards
}

// The budget measures the same escaped JSON as the HTTP encoder, including its newline.
func manifestItemFits[T any](items *[]T, item T, remaining *int) bool {
	b, _ := json.Marshal(item)
	cost := len(b)
	if len(*items) > 0 {
		cost++
	}
	if cost > *remaining {
		return false
	}
	*items = append(*items, item)
	*remaining -= cost
	return true
}

func ProjectManifest(id, course, title string, d StudyDocument, v *ManifestViewport, files []string, more bool, limit int) (CanvasManifest, error) {
	m := CanvasManifest{CanvasID: id, CourseID: course, Title: ManifestLabel(title), Cards: []ManifestCard{}, Edges: []ManifestEdge{}, Files: []string{}}
	header, _ := json.Marshal(m)
	remaining := limit - len(header) - 1
	if remaining < 0 {
		return m, ErrStudyLimit
	}
	// Reserve a share for each populated collection; then offer unused space back to cards.
	var deferredFiles []string
	fileBudget := remaining / 4
	for _, name := range files {
		if !manifestItemFits(&m.Files, name, &fileBudget) {
			deferredFiles = append(deferredFiles, name)
			continue
		}
	}
	remaining -= remaining/4 - fileBudget
	edgeReserve := 0
	if len(d.Connections) > 0 {
		edgeReserve = remaining / 4
	}
	remaining -= edgeReserve
	cards := rankedManifestCards(d, v)
	kept := map[string]bool{}
	i := 0
	for ; i < len(cards); i++ {
		c := cards[i].item
		if !manifestItemFits(&m.Cards, c, &remaining) {
			break
		}
		kept[c.ID] = true
	}
	remaining += edgeReserve
	// Prefer links among the nearest cards; revisit links with newly admitted endpoints below.
	added := map[string]bool{}
	addEdges := func() {
		for _, e := range d.Connections {
			if added[e.ID] || !kept[e.From] || !kept[e.To] {
				continue
			}
			edge := ManifestEdge{e.From, e.To, ManifestLabel(e.Label), e.FromEdge, e.ToEdge}
			if manifestItemFits(&m.Edges, edge, &remaining) {
				added[e.ID] = true
			}
		}
	}
	addEdges()
	for ; i < len(cards); i++ {
		c := cards[i].item
		if manifestItemFits(&m.Cards, c, &remaining) {
			kept[c.ID] = true
		}
	}
	addEdges()
	for _, name := range deferredFiles {
		if !manifestItemFits(&m.Files, name, &remaining) {
			more = true
		}
	}
	m.Truncated = more || len(m.Cards) < len(cards) || len(m.Edges) < len(d.Connections)
	return m, nil
}

// Read names through pinned directory handles; a renamed directory cannot redirect a walk to a sibling.
func ManifestFiles(ctx context.Context, root *os.Root) ([]string, bool, error) {
	files := []string{}
	const maxFiles = 1024
	more := false
	var visit func(*os.Root, string) error
	visit = func(dir *os.Root, prefix string) error {
		entries, err := dir.Open(".")
		if err != nil {
			return err
		}
		defer entries.Close()
		list, err := entries.ReadDir(-1)
		if err != nil {
			return err
		}
		slices.SortFunc(list, func(a, b os.DirEntry) int { return strings.Compare(a.Name(), b.Name()) })
		for _, entry := range list {
			if err := ctx.Err(); err != nil {
				return err
			}
			if more {
				return nil
			}
			rel := path.Join(prefix, entry.Name())
			if !ValidMaterialPath(rel, false) || entry.Type()&os.ModeSymlink != 0 {
				continue
			}
			if entry.IsDir() {
				sub, err := OpenMaterialDirectory(dir, entry.Name())
				if err != nil {
					return err
				}
				err = visit(sub, rel)
				sub.Close()
				if err != nil {
					return err
				}
			} else if entry.Type().IsRegular() {
				if len(files) == maxFiles {
					more = true
					return nil
				}
				files = append(files, rel)
			}
		}
		return nil
	}
	err := visit(root, "")
	return files, more, err
}

func (l *Service) CanvasManifest(ctx context.Context, id string, v *ManifestViewport, limit int) (CanvasManifest, error) {
	if (v != nil && !v.Valid()) || limit < 1024 || limit > 8192 {
		return CanvasManifest{}, ErrStudyInvalid
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return CanvasManifest{}, err
	}
	defer root.Close()
	l.Entities.Lock()
	ref, err := l.CanvasRefLocked(ctx, root, id)
	var doc StudyDocument
	var folder *os.Root
	if err == nil {
		doc, err = ReadStudy(root, ref.Dir)
	}
	if err == nil {
		folder, _, err = l.OpenCanvasFolderRoot(ctx, id, false)
		if errors.Is(err, os.ErrNotExist) {
			err = nil
		}
	}
	l.Entities.Unlock()
	if err != nil {
		return CanvasManifest{}, err
	}
	var names []string
	var more bool
	if folder != nil {
		defer folder.Close()
		names, more, err = ManifestFiles(ctx, folder)
		if err != nil {
			return CanvasManifest{}, err
		}
	}
	return ProjectManifest(ref.id, ref.course, ref.title, doc, v, names, more, limit)
}
