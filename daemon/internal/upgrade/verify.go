package upgrade

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path"
	"reflect"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/upgrade/internal/legacy"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

type Counts struct {
	Snapshots     int `json:"snapshotAnchors"`
	Files         int `json:"files"`
	Canvases      int `json:"canvases"`
	Cards         int `json:"cards"`
	Strokes       int `json:"strokes"`
	Conversations int `json:"conversations"`
	Materials     int `json:"materials"`
	Deduplicated  int `json:"deduplicated"`
	Links         int `json:"links"`
	Anchors       int `json:"anchors"`
	// Dangling counts anchors and links to a card or stroke deleted before
	// the upgrade; they stay as they were, as in any live library.
	Dangling int `json:"danglingAnchors,omitempty"`
}

type auditState struct {
	links  spaces.LinkCodec
	notes  func(string) bool
	boards map[string]*legacy.Board
	Counts
	graph   *spaces.Graph
	objects map[string]map[string]bool
	strokes map[string]map[string]bool
}

// Verify starts with fresh directory handles. Any edit to either side since
// staging invalidates the candidate, including an added or deleted file.
func Verify(ctx context.Context, source, shadow string) (Ledger, error) {
	return Inputs{}.Verify(ctx, source, shadow)
}

func (in Inputs) Verify(ctx context.Context, source, shadow string) (Ledger, error) {
	return in.verify(ctx, source, shadow, nil)
}

func (in Inputs) verify(ctx context.Context, source, shadow string, p Progress) (Ledger, error) {
	var l Ledger
	src, err := os.OpenRoot(source)
	if err != nil {
		return l, err
	}
	defer src.Close()
	dst, err := os.OpenRoot(shadow)
	if err != nil {
		return l, err
	}
	defer dst.Close()
	if err = spaces.Read(dst, ledgerName, &l); err != nil {
		return l, err
	}
	total := len(l.Inputs)
	half := total / 2
	progress(p, "verify", 0, total)
	t, closeSource, err := in.discoverProgress(ctx, src, l.LibraryID, func(n int) {
		if half > 0 {
			progress(p, "verify", min(n/2, half), total)
		}
	})
	if err != nil {
		return l, err
	}
	defer closeSource()
	plan, err := t.Plan()
	if err != nil {
		return l, err
	}
	if len(plan) != len(l.Inputs) || mappingHash(t, plan) != l.MappingDigest || !slices.Equal(t.Repairs, l.Repairs) {
		return l, errors.New("migration mapping changed")
	}
	for i, entry := range plan {
		stored := l.Inputs[i]
		if entry.File != stored.File || entry.To != stored.To || entry.Role != stored.Role || entry.Verbatim != stored.Verbatim || entry.External != stored.External {
			return l, fmt.Errorf("migration input changed: %s", entry.Name)
		}
	}
	l.Inputs = plan
	counts, err := audit(ctx, t, dst, l, nil, false, func(n int) {
		if total > 0 {
			progress(p, "verify", min(half+(n+1)/2, total), total)
		}
	})
	if err != nil {
		return l, err
	}
	if counts != l.Counts {
		return l, errors.New("migration counts changed")
	}
	progress(p, "verified", total, total)
	return l, nil
}

func audit(ctx context.Context, t *legacy.Tree, dst *os.Root, l Ledger, outputs []legacy.File, checkInputs bool, onFile func(int)) (Counts, error) {
	var empty Counts
	if err := ctx.Err(); err != nil {
		return empty, err
	}
	if checkInputs {
		if err := t.CheckInputsProgress(ctx, onFile); err != nil {
			return empty, err
		}
	}
	if outputs == nil {
		var err error
		outputs, err = legacy.ScanProgress(ctx, dst, onFile)
		if err != nil {
			return empty, err
		}
	}
	outputs = slices.DeleteFunc(slices.Clone(outputs), func(f legacy.File) bool { return f.Name == ledgerName })
	if !slices.Equal(outputs, l.Outputs) {
		return empty, errors.New("shadow hash ledger mismatch")
	}
	index := map[string]legacy.File{}
	for _, f := range outputs {
		index[f.Name] = f
	}
	g, err := spaces.Open(dst)
	if err != nil {
		return empty, err
	}
	if g.Format != t.Format || len(g.Spaces) != len(t.DistinctSpaces()) || len(g.Canvases) != len(t.Boards) {
		return empty, errors.New("library identity or inventory mismatch")
	}
	var links spaces.LinkCodec
	if err = spaces.Read(dst, spaces.AliasesFile, &links); err != nil {
		return empty, err
	}
	if !reflect.DeepEqual(t.Links, links) {
		return empty, errors.New("alias table mismatch")
	}
	state := auditState{graph: g, links: t.Links, notes: t.NoteExists, boards: map[string]*legacy.Board{}, objects: map[string]map[string]bool{}, strokes: map[string]map[string]bool{}}
	state.Files = len(t.Files)
	media := map[string]string{}
	for _, m := range g.Materials {
		name := g.Spaces[m.SpaceID].Dir() + "/" + m.Path
		file := index[name]
		if file.Hash != m.Hash || file.Size != m.Size {
			return empty, fmt.Errorf("missing or corrupt material: %s", name)
		}
		if legacy.Media(name) {
			key := m.SpaceID + "/" + file.Hash
			if other := media[key]; other != "" {
				return empty, fmt.Errorf("duplicate media: %s and %s", name, other)
			}
			media[key] = name
		}
		state.Materials++
	}
	// Index every identity before resolving cross-canvas references.
	for _, board := range t.Boards {
		if err := ctx.Err(); err != nil {
			return empty, err
		}
		c, ok := g.Canvases[board.Canvas.ID]
		if !ok || c.SpaceID != board.Canvas.SpaceID {
			return empty, fmt.Errorf("lost canvas %q", board.Canvas.ID)
		}
		state.boards[c.ID] = board
		v, _, err := t.Original(board)
		if err != nil {
			return empty, err
		}
		if err = state.index(c.ID, v.Document); err != nil {
			return empty, err
		}
		if len(v.Document) > 0 {
			if err = t.IndexBoard(board, v.Document); err != nil {
				return empty, err
			}
		}
		state.Canvases++
	}
	for _, board := range t.Boards {
		if err := state.compareBoard(t, dst, board); err != nil {
			return empty, fmt.Errorf("canvas %s: %w", board.Canvas.ID, err)
		}
	}
	for _, item := range l.Inputs {
		if err := ctx.Err(); err != nil {
			return empty, err
		}
		file, ok := index[item.To]
		if item.Role == "history" || item.Role == "single" {
			continue
		}
		if !ok {
			return empty, fmt.Errorf("missing output: %s", item.To)
		}
		if item.Role == "duplicate" {
			state.Deduplicated++
		}
		if item.Role == "chat" || item.Role == "session" {
			if item.Chat == nil || g.Conversations[item.Chat.Key(g.Format)] != *item.Chat {
				return empty, errors.New("conversation ownership mismatch")
			}
			state.Conversations++
		}
		if item.Role == "recovery" || item.Verbatim {
			if file.Hash != item.Hash || file.Size != item.Size {
				return empty, errors.New("recovery bytes changed")
			}
			continue
		}
		if item.Role == "metadata" || item.Role == "receipt" {
			continue
		}
		ext := strings.ToLower(path.Ext(item.Name))
		if !slices.Contains([]string{".md", ".json", ".jsonl", ".txt", ".srt"}, ext) {
			if file.Hash != item.Hash {
				return empty, fmt.Errorf("binary content mismatch: %s", item.Name)
			}
			continue
		}
		data, err := dst.ReadFile(item.To)
		if err != nil {
			return empty, err
		}
		if item.Role == "session" {
			src, err := t.Source(item.Name).ReadFile(item.Name)
			if err != nil {
				return empty, err
			}
			expected, err := t.RewriteLog(item.Board, src)
			if err != nil || !bytes.Equal(expected, data) {
				return empty, fmt.Errorf("assistant transcript changed: %s", item.Name)
			}
			if err := spaces.ValidateAssistantLog(item.Chat.ID, data); err != nil {
				return empty, err
			}
		}
		if item.Role == "chat" {
			src, err := t.Root.ReadFile(item.Name)
			if err != nil {
				return empty, err
			}
			expected, err := t.Rewrite(item.Board, src)
			if err != nil || !bytes.Equal(data, expected) {
				return empty, fmt.Errorf("conversation changed: %s", item.Name)
			}
		}
		if ext == ".json" {
			if err = state.checkJSON(data); err != nil {
				return empty, fmt.Errorf("%s: %w", item.Name, err)
			}
		} else if ext == ".jsonl" {
			for _, line := range bytes.Split(data, []byte{'\n'}) {
				if len(bytes.TrimSpace(line)) > 0 {
					if err = state.checkJSON(line); err != nil {
						return empty, err
					}
				}
			}
		} else if err = state.checkLinks(string(data)); err != nil {
			return empty, err
		}
	}
	if state.Conversations != len(g.Conversations) {
		return empty, errors.New("conversation count mismatch")
	}
	return state.Counts, nil
}

func (a *auditState) index(id string, data []byte) error {
	var doc struct{ Objects, Strokes []struct{ ID string } }
	if len(data) > 0 {
		if err := json.Unmarshal(data, &doc); err != nil {
			return err
		}
	}
	a.objects[id] = map[string]bool{}
	a.strokes[id] = map[string]bool{}
	for _, card := range doc.Objects {
		if card.ID == "" || a.objects[id][card.ID] {
			return spaces.ErrGraph
		}
		a.objects[id][card.ID] = true
		a.Cards++
	}
	for _, stroke := range doc.Strokes {
		if stroke.ID == "" || a.strokes[id][stroke.ID] {
			return spaces.ErrGraph
		}
		a.strokes[id][stroke.ID] = true
		a.Strokes++
	}
	return nil
}

func (a *auditState) compareBoard(t *legacy.Tree, dst *os.Root, b *legacy.Board) error {
	c := a.graph.Canvases[b.Canvas.ID]
	dir, err := vault.Directory(dst, c.Dir(a.graph.Spaces[c.SpaceID]), false)
	if err != nil {
		return err
	}
	defer dir.Close()
	original, draft, err := t.Original(b)
	if err != nil {
		return err
	}
	if len(draft) > 0 {
		got, e := dir.ReadFile("drafts/recovered.json")
		if e != nil {
			return e
		}
		want, e := t.Rewrite(b, draft)
		if e != nil || !bytes.Equal(got, want) {
			return errors.New("missing independent draft")
		}
	}
	v, err := canvasfiles.Current(dir)
	if err != nil {
		return err
	}
	if v.Incomplete {
		return canvasfiles.ErrIncomplete
	}
	if len(original.Heads) > 0 {
		mapped := []string{}
		for _, head := range original.Heads {
			mapped = append(mapped, c.Revisions[head])
		}
		slices.Sort(mapped)
		if !slices.Equal(mapped, v.Heads) {
			return errors.New("lost revision head")
		}
	}
	if len(original.Document) == 0 && len(v.Document) == 0 {
		return nil
	}
	want, err := t.Rewrite(b, original.Document)
	if err != nil {
		return err
	}
	var before, after map[string]any
	if err = json.Unmarshal(want, &before); err != nil {
		return err
	}
	if err = json.Unmarshal(v.Document, &after); err != nil {
		return err
	}
	for _, k := range []string{"camera", "viewport", "selection", "hover", "base_hash", "render_cache", "storage_format"} {
		delete(before, k)
	}
	if !reflect.DeepEqual(before, after) {
		return errors.New("document content mismatch")
	}
	return a.checkJSON(v.Document)
}

func (a *auditState) checkJSON(raw []byte) error {
	var data any
	if err := json.Unmarshal(raw, &data); err != nil {
		return err
	}
	return a.check(data)
}
func (a *auditState) check(v any) error {
	switch x := v.(type) {
	case map[string]any:
		if id, ok := x["objectId"].(string); ok {
			canvas, _ := x["canvasId"].(string)
			space, _ := x["spaceId"].(string)
			snapshot, _ := x["snapshotMaterialId"].(string)
			if snapshot != "" {
				board := a.boards[canvas]
				m, ok := a.graph.Materials[snapshot]
				full, _ := x["snapshotPage"].(bool)
				if !ok || board == nil || board.Snapshot(x) != snapshot || full != board.CapturedPage(x) || m.SpaceID != space || m.SpaceID != board.Canvas.SpaceID {
					return fmt.Errorf("invalid historical capture for %q", id)
				}
				a.Snapshots++
			}
			if a.graph.Canvases[canvas].SpaceID != space || space == "" {
				return fmt.Errorf("unresolved anchor %q on %q", id, canvas)
			}
			// The selected card was deleted before the upgrade; the anchor
			// keeps naming it and never binds to another card.
			dangling := snapshot == "" && !a.objects[canvas][id]
			if m, ok := x["materialId"].(string); ok && a.graph.Materials[m].SpaceID != space {
				return fmt.Errorf("unresolved anchor material %q", m)
			}
			if ids, ok := x["stroke_ids"].([]any); ok && snapshot == "" {
				for _, v := range ids {
					s, ok := v.(string)
					if !ok {
						return fmt.Errorf("unresolved stroke %v", v)
					}
					dangling = dangling || !a.strokes[canvas][s]
				}
			}
			if dangling {
				a.Dangling++
			}
			a.Anchors++
		}
		for _, field := range x {
			if err := a.check(field); err != nil {
				return err
			}
		}
	case []any:
		for _, item := range x {
			if err := a.check(item); err != nil {
				return err
			}
		}
	case string:
		return a.checkLinks(x)
	}
	return nil
}
func (a *auditState) checkLinks(text string) error {
	// Verbatim quotes retain their original spelling. Resolve them through
	// the same persisted aliases used for external links.
	resolved, err := a.links.Rewrite(text)
	if err != nil {
		return err
	}
	return (spaces.LinkCodec{}).Check(resolved, func(host, id, object string) bool {
		a.Links++
		switch host {
		case "space":
			return a.graph.Spaces[id].ID != "" && object == ""
		case "canvas":
			if a.graph.Canvases[id].ID == "" {
				return false
			}
			if object != "" && !a.objects[id][object] {
				a.Dangling++
			}
			return true
		case "material":
			return a.graph.Materials[id].ID != "" && object == ""
		case "note":
			return a.notes(id) && object == ""
		}
		return false
	})
}
