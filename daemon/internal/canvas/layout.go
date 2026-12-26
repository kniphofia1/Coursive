package canvas

import (
	"cmp"
	"math"
	"slices"
)

// All measurements are visual, in canvas units. Each formation travels as a
// unit, so a locked object cannot break a row or separate a comparison pair.
const gutter = 32

type LayoutHint struct {
	Mode    string    `json:"mode,omitempty"`
	Role    string    `json:"role,omitempty"`
	Anchor  string    `json:"anchor,omitempty"`
	Side    string    `json:"side,omitempty"`
	Section string    `json:"section,omitempty"`
	Origin  DeskPoint `json:"origin,omitzero"`
}
type LayoutBox struct {
	ID   string  `json:"id,omitempty"`
	Role string  `json:"role,omitempty"`
	X    float64 `json:"x"`
	Y    float64 `json:"y"`
	W    float64 `json:"w"`
	H    float64 `json:"h"`
}
type LayoutRequest struct {
	LayoutHint
	Items     []LayoutBox `json:"items"`
	Obstacles []LayoutBox `json:"obstacles"`
}

func (b LayoutBox) valid() bool {
	return finite(b.X) && finite(b.Y) && finite(b.W) && finite(b.H) && b.W > 0 && b.H > 0
}

func formation(items []LayoutBox, mode string) (LayoutBox, error) {
	cols := int(math.Ceil(math.Sqrt(float64(len(items)))))
	switch mode {
	case "", "grid":
	case "flow":
		cols = len(items)
	case "vertical":
		cols = 1
	case "compare", "workbench":
		cols = 2
	default:
		return LayoutBox{}, ErrStudyInvalid
	}
	// Workbench has full-width rows above and below the two teaching columns.
	rows := [][]int{}
	if mode == "workbench" {
		var head, left, right, foot []int
		for i, b := range items {
			role := b.Role
			if role == "" {
				role = []string{"main", "notes", "sandbox", "quiz"}[min(i, 3)]
			}
			switch role {
			case "main":
				head = append(head, i)
			case "notes":
				left = append(left, i)
			case "sandbox":
				right = append(right, i)
			case "quiz":
				foot = append(foot, i)
			default:
				return LayoutBox{}, ErrStudyInvalid
			}
		}
		for _, i := range head {
			rows = append(rows, []int{i})
		}
		for i := 0; i < max(len(left), len(right)); i++ {
			pair := []int{-1, -1}
			if i < len(left) {
				pair[0] = left[i]
			}
			if i < len(right) {
				pair[1] = right[i]
			}
			rows = append(rows, pair)
		}
		for _, i := range foot {
			rows = append(rows, []int{i})
		}
	} else {
		for i, b := range items {
			if b.Role != "" {
				return LayoutBox{}, ErrStudyInvalid
			}
			if i%cols == 0 {
				rows = append(rows, []int{})
			}
			rows[len(rows)-1] = append(rows[len(rows)-1], i)
		}
	}
	widths := make([]float64, cols)
	total := LayoutBox{}
	for _, row := range rows {
		if mode == "workbench" && len(row) == 1 {
			total.W = max(total.W, items[row[0]].W)
			continue
		}
		for j, i := range row {
			if i >= 0 {
				widths[j] = max(widths[j], items[i].W)
			}
		}
	}
	span := 0.0
	for _, w := range widths {
		if w > 0 {
			span += w + gutter
		}
	}
	span = max(0, span-gutter)
	total.W = max(total.W, span)
	for _, row := range rows {
		x, h := (total.W-span)/2, 0.0
		for j, i := range row {
			if i >= 0 {
				b := &items[i]
				if mode == "workbench" && len(row) == 1 {
					x = (total.W - b.W) / 2
				}
				b.X, b.Y = x, total.H
				h = max(h, b.H)
			}
			if widths[j] > 0 {
				x += widths[j] + gutter
			}
		}
		total.H += h + gutter
	}
	total.H -= gutter
	return total, nil
}

// Sweep forbidden intervals to find the nearest clear translation on an axis.
// Sorted endpoints bound the search even for thousands of adjacent obstacles.
func clearance(frame LayoutBox, walls []LayoutBox, horizontal bool) float64 {
	type interval struct{ lo, hi float64 }
	var spans []interval
	for _, b := range walls {
		x, y, w, h := b.X-frame.X, b.Y-frame.Y, b.W, b.H
		along, across := frame.W, frame.H
		if !horizontal {
			x, y, w, h, along, across = y, x, h, w, across, along
		}
		if y < across+gutter && y+h > -gutter {
			spans = append(spans, interval{x - along - gutter, x + w + gutter})
		}
	}
	slices.SortFunc(spans, func(a, b interval) int { return cmp.Compare(a.lo, b.lo) })
	var union interval
	for _, v := range spans {
		if v.lo >= union.hi || union.lo == union.hi {
			if union.lo < 0 && union.hi > 0 {
				break
			}
			union = v
		} else {
			union.hi = max(union.hi, v.hi)
		}
	}
	if union.lo >= 0 || union.hi <= 0 {
		return 0
	}
	if -union.lo < union.hi {
		return union.lo
	}
	return union.hi
}

func SolveLayout(q LayoutRequest) (map[string]DeskPoint, error) {
	if len(q.Items) == 0 || len(q.Items) > 10000 || len(q.Obstacles) > 100000 {
		return nil, ErrStudyLimit
	}
	out := map[string]DeskPoint{}
	for _, b := range q.Items {
		if !b.valid() || !ValidStudyID(b.ID) {
			return nil, ErrStudyInvalid
		}
		if _, ok := out[b.ID]; ok {
			return nil, ErrStudyInvalid
		}
		out[b.ID] = DeskPoint{}
	}
	q.Items = slices.Clone(q.Items)
	frame, e := formation(q.Items, q.Mode)
	if e != nil {
		return nil, e
	}
	frame.X, frame.Y = q.Origin.X, q.Origin.Y
	if q.Anchor == "" && q.Side != "" {
		return nil, ErrStudyInvalid
	}
	found := q.Anchor == ""
	for _, b := range q.Obstacles {
		if !b.valid() {
			return nil, ErrStudyInvalid
		}
		if q.Anchor != "" && b.ID == q.Anchor {
			found = true
			frame.X, frame.Y = b.X, b.Y
			switch q.Side {
			case "", "right":
				frame.X += b.W + gutter
			case "left":
				frame.X -= frame.W + gutter
			case "below":
				frame.Y += b.H + gutter
			case "above":
				frame.Y -= frame.H + gutter
			default:
				return nil, ErrStudyInvalid
			}
		}
	}
	if !found {
		return nil, DeskError("排版锚点已改变")
	}
	dx, dy := clearance(frame, q.Obstacles, true), clearance(frame, q.Obstacles, false)
	// Keep relative placement on the requested side of a named anchor.
	if (q.Anchor == "" && math.Abs(dx) < math.Abs(dy)) || q.Side == "above" || q.Side == "below" {
		frame.X += dx
	} else {
		frame.Y += dy
	}
	for _, b := range q.Items {
		p := DeskPoint{frame.X + b.X, frame.Y + b.Y}
		if !finite(p.X) || !finite(p.Y) {
			return nil, ErrStudyInvalid
		}
		out[b.ID] = p
	}
	return out, nil
}

func visualBox(c StudyObject) LayoutBox {
	sn, cs := math.Sincos(c.Rotation)
	w, h := math.Abs(cs)*c.W+math.Abs(sn)*c.H, math.Abs(sn)*c.W+math.Abs(cs)*c.H
	return LayoutBox{ID: c.ID, X: c.X + (c.W-w)/2, Y: c.Y + (c.H-h)/2, W: w, H: h}
}

func layoutDraft(d StudyDocument, ops []DeskOperation) error {
	var groups []LayoutHint
	sets := map[LayoutHint][]LayoutBox{}
	var walls []LayoutBox
	for _, op := range ops {
		if op.Layout == nil {
			if op.X != nil && op.Y != nil && op.Width > 0 && op.Height > 0 {
				walls = append(walls, visualBox(DeskNote(op)))
			}
			continue
		}
		if op.X != nil || op.Y != nil || !slices.Contains([]string{"add", "add_widget_card", "add_quiz_card", "upsert_term_card"}, op.Op) {
			return ErrStudyInvalid
		}
		hint := *op.Layout
		role := hint.Role
		hint.Role = ""
		if _, ok := sets[hint]; !ok {
			groups = append(groups, hint)
		}
		sets[hint] = append(sets[hint], LayoutBox{ID: op.ID, Role: role, W: op.Width, H: op.Height})
	}
	if len(groups) == 0 {
		return nil
	}
	visible := map[string]bool{}
	for _, layer := range d.Layers {
		visible[layer.ID] = layer.Visible
	}
	for _, c := range d.Objects {
		if visible[c.Layer] {
			walls = append(walls, visualBox(c))
		}
	}
	for _, s := range d.Strokes {
		if !visible[s.Layer] || s.Anchor != "" || len(s.Points) == 0 {
			continue
		}
		x, y := s.Points[0][0], s.Points[0][1]
		r, b := x, y
		for _, p := range s.Points[1:] {
			x, y, r, b = min(x, p[0]), min(y, p[1]), max(r, p[0]), max(b, p[1])
		}
		walls = append(walls, LayoutBox{X: x - s.Width, Y: y - s.Width, W: r - x + 2*s.Width, H: b - y + 2*s.Width})
	}
	for _, hint := range groups {
		q := LayoutRequest{LayoutHint: hint, Items: sets[hint], Obstacles: walls}
		if hint.Section != "" {
			frame := deskCard(&d, hint.Section)
			if frame == nil || frame.Section == nil || frame.Collapsed || frame.PositionLocked || !deskEditable(&d, frame.Layer) {
				return DeskError("分区已改变或锁定")
			}
			q.Origin = DeskPoint{frame.X + gutter, frame.Y + 2*gutter}
			q.Obstacles = slices.DeleteFunc(slices.Clone(walls), func(b LayoutBox) bool { return b.ID == hint.Section })
		}
		result, e := SolveLayout(q)
		if e != nil {
			return e
		}
		for i := range ops {
			op := &ops[i]
			if p, ok := result[op.ID]; ok {
				op.X, op.Y = &p.X, &p.Y
				walls = append(walls, visualBox(DeskNote(*op)))
			}
		}
	}
	return nil
}
