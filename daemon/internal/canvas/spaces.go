package canvas

import (
	"context"
	"maps"
	"os"
	"slices"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

func (l *Service) PersonalSpace() string { return l.Native.Snapshot().Personal().ID }

type TimelineMaterial struct {
	ID            string `json:"id"`
	Title         string `json:"title"`
	LectureID     string `json:"lectureId"`
	DefaultCanvas string `json:"defaultCanvas"`
}

type Space struct {
	Personal      bool               `json:"personal,omitempty"`
	ID            string             `json:"spaceId"`
	Title         string             `json:"title"`
	CourseID      string             `json:"courseId,omitempty"`
	Capabilities  []string           `json:"capabilities"`
	State         string             `json:"state"`
	Roots         []string           `json:"materialRoots"`
	Materials     []TimelineMaterial `json:"timelineMaterials"`
	Canvases      []string           `json:"canvases"`
	Conversations []string           `json:"conversations"`
	References    []string           `json:"linkedCanvases"`
}

type SpaceAction struct {
	Action  string `json:"action"`
	Canvas  string `json:"canvasId,omitempty"`
	Path    string `json:"path,omitempty"`
	Confirm bool   `json:"confirm,omitempty"`
}

type SessionOwner struct{ Course, Canvas string }

func (l *Service) SpaceCourse(id string) (string, bool) {
	g := l.Native.Snapshot()
	s, ok := g.Spaces[id]
	if !ok {
		return "", false
	}
	if id == g.Personal().ID {
		return "", true
	}
	for _, src := range s.Sources {
		if src.LectureID == "" {
			return src.CourseID, true
		}
	}
	return "", true
}

func (l *Service) Spaces(ctx context.Context, sessions map[string]SessionOwner, id string, a SpaceAction) ([]*Space, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if a.Action != "" && a.Action != "impact" {
		if err := l.changeSpace(ctx, id, a); err != nil {
			return nil, err
		}
	}
	g := l.Native.Snapshot()
	if id != "" && g.Spaces[id].ID == "" {
		return nil, ErrStudyInvalid
	}
	home := g.Personal().ID
	byID := map[string]*Space{}
	out := []*Space{}
	ids := slices.Sorted(maps.Keys(g.Spaces))
	ids = append([]string{home}, slices.DeleteFunc(ids, func(k string) bool { return k == home })...)
	for _, key := range ids {
		s := g.Spaces[key]
		course, _ := l.SpaceCourse(s.ID)
		view := &Space{ID: s.ID, Title: s.Title, State: s.State, CourseID: course, Personal: key == home, Capabilities: s.Capabilities}
		byID[key] = view
		out = append(out, view)
	}
	owner := func(key string) *Space {
		if key == "" || g.Spaces[key].MergedInto == home {
			return byID[home]
		}
		return byID[key]
	}
	for _, key := range ids {
		s := g.Spaces[key]
		dest := owner(key)
		dest.Roots = append(dest.Roots, key)
		for _, src := range s.Sources {
			if src.LectureID == "" {
				continue
			}
			b := g.Canvases[src.CanvasID]
			dest.Materials = append(dest.Materials, TimelineMaterial{ID: src.CanvasID, Title: b.Title, LectureID: src.LectureID, DefaultCanvas: src.CanvasID})
		}
	}
	canvases, err := l.ListCanvases(ctx, "", "", 0)
	if err != nil {
		return nil, err
	}
	canvasOwners := map[string]*Space{}
	for _, c := range canvases {
		dest := owner(c.SpaceID)
		dest.Canvases = append(dest.Canvases, c.ID)
		canvasOwners[c.ID] = dest
		for _, pack := range c.PackIDs {
			if s, ok := g.Course(pack); ok && owner(s.ID) != dest {
				v := owner(s.ID)
				v.References = append(v.References, c.ID)
			}
		}
	}
	native := make(map[string]bool)
	for _, chat := range g.Conversations {
		if chat.Kind == "assistant" {
			native[chat.ID] = true
		}
		dest := owner(chat.SpaceID)
		dest.Conversations = append(dest.Conversations, chat.ID)
	}
	for key, session := range sessions {
		if native[key] {
			continue
		}
		dest := canvasOwners[session.Canvas]
		if dest == nil {
			s, _ := g.Course(session.Course)
			dest = owner(s.ID)
		}
		if !slices.Contains(dest.Conversations, key) {
			dest.Conversations = append(dest.Conversations, key)
		}
	}
	for _, v := range out {
		slices.Sort(v.Conversations)
		slices.Sort(v.Canvases)
		slices.Sort(v.References)
	}
	if id != "" {
		if a.Action == "impact" || a.Action == "trash" {
			if err := l.linkedCanvases(ctx, byID[id], canvases, canvasOwners); err != nil {
				return nil, err
			}
		}
		return []*Space{byID[id]}, nil
	}
	return out, nil
}

func (l *Service) changeSpace(ctx context.Context, id string, a SpaceAction) error {
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	g := l.Native.Snapshot()
	s, ok := g.Spaces[id]
	if !ok {
		return ErrStudyInvalid
	}
	home := g.Personal().ID
	switch a.Action {
	case "moveMaterial":
		if id == home || s.State != "active" || !ValidMaterialPath(a.Path, false) {
			return ErrStudyInvalid
		}
		return l.movePersonalMaterial(ctx, id, a.Path)
	case "moveCanvas":
		if s.State != "active" {
			return ErrStudyInvalid
		}
		ref, err := l.CanvasRefLocked(ctx, root, a.Canvas)
		if err != nil || ref.kind != "notebook" {
			return ErrStudyInvalid
		}
		if ref.space == id {
			return nil
		}
		links := []string{}
		for _, course := range ref.packs {
			if other, ok := g.Course(course); ok && other.ID != id {
				links = append(links, other.ID)
			}
		}
		err = l.Native.MoveCanvas(ctx, root, ref.id, id, links)
		if err == nil {
			l.published(root, ref.id, nil)
		}
		return err
	case "archive", "restore", "trash", "dissolve":
		if id == home || ((a.Action == "trash" || a.Action == "dissolve") && !a.Confirm) {
			return ErrStudyInvalid
		}
		next := map[string]string{"archive": "archived", "restore": "active", "trash": "trashed", "dissolve": "archived"}[a.Action]
		return l.Native.UpdateSpace(root, id, func(s *spaces.Space) error {
			if s.State != "active" && a.Action != "restore" && s.State != next {
				return ErrStudyConflict
			}
			s.State = next
			s.MergedInto = ""
			if a.Action == "dissolve" {
				s.MergedInto = home
			}
			return nil
		})
	default:
		return ErrStudyInvalid
	}
}

// Scan source references only for a lifecycle decision. Ordinary listing
// should not replay every canvas just to display the space picker.
func (l *Service) linkedCanvases(ctx context.Context, target *Space, canvases []CanvasSummary, owners map[string]*Space) error {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	lectures := map[string]bool{}
	for _, m := range target.Materials {
		lectures[m.LectureID] = true
	}
	for _, c := range canvases {
		if owners[c.ID] == target || slices.Contains(target.References, c.ID) {
			continue
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		l.Entities.Lock()
		ref, err := l.CanvasRefLocked(ctx, root, c.ID)
		var doc StudyDocument
		if err == nil {
			doc, err = ReadStudy(root, ref.Dir)
		}
		l.Entities.Unlock()
		if err != nil {
			return err
		}
		for _, o := range doc.Objects {
			if lectures[o.SourceLectureID] || o.Origin != nil && owners[o.Origin.CanvasID] == target ||
				slices.ContainsFunc(o.Sources, func(a StudyAnchor) bool { return lectures[a.SourceLectureID] || owners[a.WorkspaceID] == target }) {
				target.References = append(target.References, c.ID)
				break
			}
		}
	}
	return nil
}
