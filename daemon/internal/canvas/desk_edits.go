package canvas

import (
	"reflect"
	"slices"
)

func patchedDeskCard(before StudyObject, op DeskOperation) StudyObject {
	c := before
	for _, field := range op.Fields {
		switch field {
		case "title":
			c.Title = op.Title
			if c.HeaderTitle != "" {
				c.HeaderTitle = op.Title
			}
		case "text":
			c.Text = op.Text
		case "format":
			c.Format = op.Format
		case "x":
			c.X = *op.X
		case "y":
			c.Y = *op.Y
		case "width":
			c.W = *op.RequestedWidth
		case "height":
			c.H = *op.RequestedHeight
		case "layer":
			c.Layer = op.Layer
		case "sources":
			c.Sources = nil
			for _, proof := range op.Verified {
				c.Sources = append(c.Sources, proof.Anchor)
			}
		}
	}
	if c.Type == "widget" && (c.Text != before.Text || c.Format != before.Format) {
		c.Responses = nil
	}
	return c
}

func planDeskEdit(d *StudyDocument, draft *DeskDraft, op DeskOperation, capture bool) error {
	if draft.Edits == nil {
		draft.Edits = map[string]DeskEditSnapshot{}
	}
	before := DeskEditSnapshot{}
	if op.Op == "disconnect" {
		index := slices.IndexFunc(d.Connections, func(e StudyConnection) bool { return e.ID == op.ID })
		if index < 0 {
			return DeskError("连线不存在")
		}
		edge := d.Connections[index]
		if !editableEndpoints(d, edge) {
			return DeskError("连线端点不可编辑")
		}
		before.Edges = []StudyConnection{edge}
		before.Position = index
		d.Connections = slices.Delete(d.Connections, index, index+1)
	} else {
		index := slices.IndexFunc(d.Objects, func(o StudyObject) bool { return o.ID == op.ID })
		if index < 0 {
			return DeskError("卡片不存在")
		}
		card := d.Objects[index]
		if card.PositionLocked || !deskEditable(d, card.Layer) || deskAnchoredInk(d, card.ID) {
			return DeskError("卡片已锁定或包含手写")
		}
		before.Card = &card
		before.Position = index
		if op.Op == "update" {
			if len(op.Fields) == 0 || (op.Layer != "" && !deskEditable(d, op.Layer)) {
				return ErrStudyInvalid
			}
			for _, f := range op.Fields {
				switch f {
				case "width":
					if op.RequestedWidth == nil {
						return ErrStudyInvalid
					}
				case "height":
					if op.RequestedHeight == nil {
						return ErrStudyInvalid
					}
				case "x":
					if op.X == nil {
						return ErrStudyInvalid
					}
				case "y":
					if op.Y == nil {
						return ErrStudyInvalid
					}
				case "title", "text", "format", "layer", "sources":
				default:
					return ErrStudyInvalid
				}
			}
			patched := patchedDeskCard(card, op)
			if patched.Type == "widget" && !validWidgetSource(patched.Format, patched.Text) || patched.Type != "widget" && widgetFormat(patched.Format) {
				return ErrStudyInvalid
			}
			d.Objects[index] = patched
		} else {
			for index, e := range d.Connections {
				if e.From == op.ID || e.To == op.ID {
					if !editableEndpoints(d, e) {
						return DeskError("关联连线不可编辑")
					}
					before.Edges = append(before.Edges, e)
					before.EdgePositions = append(before.EdgePositions, index)
				}
			}
			d.Connections = slices.DeleteFunc(d.Connections, func(e StudyConnection) bool { return e.From == op.ID || e.To == op.ID })
			d.Objects = slices.Delete(d.Objects, index, index+1)
		}
	}
	if capture {
		draft.Edits[op.ID] = before
	} else if !reflect.DeepEqual(before, draft.Edits[op.ID]) {
		return DeskError("卡片或连线已改变")
	}
	return nil
}

func editableEndpoints(d *StudyDocument, e StudyConnection) bool {
	a, b := deskCard(d, e.From), deskCard(d, e.To)
	return a != nil && b != nil && deskEditable(d, a.Layer) && deskEditable(d, b.Layer)
}

func undoDeskEdit(d *StudyDocument, before DeskEditSnapshot, op DeskOperation) bool {
	card := deskCard(d, op.ID)
	switch op.Op {
	case "update":
		if card == nil || before.Card == nil || deskAnchoredInk(d, op.ID) || !deskEditable(d, card.Layer) || !deskEditable(d, before.Card.Layer) {
			return false
		}
		expected := patchedDeskCard(*before.Card, op)
		if !sameDeskCard(*card, expected) {
			return false
		}
		*card = *before.Card
		return true
	case "remove":
		if card != nil || before.Card == nil || !deskEditable(d, before.Card.Layer) {
			return false
		}
	case "disconnect":
		if len(before.Edges) != 1 {
			return false
		}
	}
	for _, e := range before.Edges {
		if slices.ContainsFunc(d.Connections, func(c StudyConnection) bool { return c.ID == e.ID }) {
			return false
		}
		for _, id := range []string{e.From, e.To} {
			if op.Op == "remove" && id == op.ID {
				continue
			}
			c := deskCard(d, id)
			if c == nil || !deskEditable(d, c.Layer) {
				return false
			}
		}
	}
	if op.Op == "remove" {
		d.Objects = slices.Insert(d.Objects, min(max(0, before.Position), len(d.Objects)), *before.Card)
	}
	if op.Op == "disconnect" {
		d.Connections = slices.Insert(d.Connections, min(max(0, before.Position), len(d.Connections)), before.Edges...)
	} else {
		for i, e := range before.Edges {
			at := len(d.Connections)
			if i < len(before.EdgePositions) {
				at = min(at, before.EdgePositions[i])
			}
			d.Connections = slices.Insert(d.Connections, at, e)
		}
	}
	return true
}

// The Flutter reader serializes its default page aspect even for plain notes.
func sameDeskCard(actual, expected StudyObject) bool {
	if actual.PageAspect == 0.75 && expected.PageAspect == 0 {
		expected.PageAspect = actual.PageAspect
	}
	return reflect.DeepEqual(actual, expected)
}
