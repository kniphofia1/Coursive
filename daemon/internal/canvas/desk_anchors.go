package canvas

import (
	"encoding/json"
	"reflect"
	"slices"
	"strings"
)

func (op DeskOperation) anchor() (AnchorLink, bool) {
	if op.Source == nil || op.Target == nil || op.Source.CanvasID != "" || op.Target.CanvasID != "" {
		return AnchorLink{}, false
	}
	a := AnchorLink{ID: op.ID, Source: *op.Source, Target: *op.Target, Relation: op.Relation, Preview: op.Preview}
	return a, a.Valid()
}

func verifyEndpoint(d *StudyDocument, l *Locator, capture bool) bool {
	c := deskCard(d, l.Card)
	if c == nil || !deskEditable(d, c.Layer) {
		return false
	}
	switch l.Kind {
	case "text":
		if l.Quote == "" {
			return false
		}
		exact, ok := l.Relocate(c.Text)
		if !ok || !capture && (exact.Start != l.Start || exact.End != l.End) {
			return false
		}
		*l = exact
	case "quiz_item":
		// A native quiz gets its blocks during acceptance. Verify again then.
		return c.Generation == "desk-quiz" && (*l.Item < len(c.Blocks) || capture && len(c.Blocks) == 0 && *l.Item < 30)
	case "media":
		return c.Type == "video" || c.Type == "lecture" || c.Type == "audio"
	case "pdf":
		return (c.Type == "pdf" || c.Type == "pdfdoc") && (c.PageCount <= 0 || l.Page <= c.PageCount)
	}
	return true
}

func planAnchor(d *StudyDocument, op DeskOperation, capture bool) error {
	a, ok := op.anchor()
	if !ok || len(d.Objects) == 0 || deskCard(d, a.ID) != nil || a.Source.Card == a.Target.Card || !verifyEndpoint(d, &a.Source, capture) || !verifyEndpoint(d, &a.Target, capture) {
		return DeskError("锚点或引文已改变，请重新定位")
	}
	for _, other := range d.Objects {
		for _, v := range other.AnchorLinks {
			var id struct {
				ID string `json:"id"`
			}
			if json.Unmarshal(v, &id) != nil || id.ID == a.ID {
				return DeskError("锚点标识已占用")
			}
		}
	}
	c := deskCard(d, a.Source.Card)
	if c.PositionLocked || len(c.AnchorLinks) >= 256 {
		return ErrStudyInvalid
	}
	raw, err := json.Marshal(a)
	if err != nil || len(raw) > 16384 {
		return ErrStudyInvalid
	}
	c.AnchorLinks = append(slices.Clone(c.AnchorLinks), raw)
	if capture {
		*op.Source = a.Source
		*op.Target = a.Target
	}
	return nil
}

func undoAnchor(d *StudyDocument, op DeskOperation) bool {
	a, ok := op.anchor()
	if !ok {
		return false
	}
	c := deskCard(d, a.Source.Card)
	if c == nil || c.PositionLocked || !deskEditable(d, c.Layer) {
		return false
	}
	want, _ := json.Marshal(a)
	var expected any
	if json.Unmarshal(want, &expected) != nil {
		return false
	}
	for i, v := range c.AnchorLinks {
		var current any
		if json.Unmarshal(v, &current) == nil && reflect.DeepEqual(current, expected) {
			c.AnchorLinks = slices.Delete(slices.Clone(c.AnchorLinks), i, i+1)
			if len(c.AnchorLinks) == 0 {
				c.AnchorLinks = nil
			}
			return true
		}
	}
	return false
}

func linkedTarget(d *StudyDocument, id string) bool {
	for _, c := range d.Objects {
		for _, edge := range c.Links() {
			if edge.Target.Card == id && edge.Target.CanvasID == "" {
				return true
			}
		}
	}
	return false
}

func termUpdate(op DeskOperation) DeskOperation {
	op.Op = "update"
	op.Fields = []string{"title", "text"}
	if len(op.Verified) > 0 {
		op.Fields = append(op.Fields, "sources")
	}
	return op
}

func planTerm(d *StudyDocument, draft *DeskDraft, op DeskOperation, capture bool) error {
	if !ValidTerm(op.Scope, op.Slug) || strings.TrimSpace(op.Title) == "" || strings.TrimSpace(op.Text) == "" || len(op.Text) > 64000 || len(op.Title) > 960 {
		return ErrStudyInvalid
	}
	for _, c := range d.Objects {
		if c.TermScope == op.Scope && c.TermSlug == op.Slug && c.ID != op.ID {
			return DeskError("同名词条已存在，请沿用原卡片标识")
		}
	}
	if c := deskCard(d, op.ID); c != nil {
		if c.Type != "text" || c.TermScope != op.Scope || c.TermSlug != op.Slug {
			return DeskError("词条标识不匹配")
		}
		return planDeskEdit(d, draft, termUpdate(op), capture)
	}
	if op.X == nil || op.Y == nil || !finite(*op.X) || !finite(*op.Y) || !deskEditable(d, op.Layer) {
		return ErrStudyInvalid
	}
	d.Objects = append(d.Objects, DeskNote(op))
	return nil
}
