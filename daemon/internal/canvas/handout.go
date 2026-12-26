package canvas

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"math"
	"regexp"
	"strings"
	"sync"

	"golang.org/x/image/font"
	"golang.org/x/image/font/gofont/goregular"
	"golang.org/x/image/font/opentype"
)

// Measure on the unscaled 760-unit reading sheet. Use a full em for
// glyphs outside the bundled Latin face (including CJK and math).
var readingFont = sync.OnceValue(func() *opentype.Font {
	f, err := opentype.Parse(goregular.TTF)
	if err != nil {
		panic(err)
	}
	return f
})
var diagram = regexp.MustCompile(`[┌┬┐╔╦╗├┼┤└┴┘]|(?:[+][-═=]{2,}){2,}|(?:[-=]{3,}[+]){2,}`)

func readingWidth(face font.Face, line string) float64 {
	var width float64
	for _, r := range line {
		if r == '\t' {
			width += 32
			continue
		}
		advance, ok := face.GlyphAdvance(r)
		if !ok {
			width += 16
		} else {
			width += float64(advance) / 64
		}
	}
	return width
}

type handoutPart struct {
	text   string
	height int
}

// Break only between complete paragraphs. Tables, code and displayed
// equations stay together. Retain the exact source, including separators.
func handoutParts(face font.Face, text string) ([]handoutPart, error) {
	const limit = 2*720 - 72
	var parts []handoutPart
	start, block, used, h := 0, 0, 0, 0
	var fence string
	flush := func(end int) error {
		if h > limit {
			return errors.New("单段超过两屏，请用空行分段或缩短表格和例题")
		}
		if used+h > limit {
			parts = append(parts, handoutPart{text[start:block], used})
			start, used = block, 0
		}
		used += h
		block, h = end, 0
		return nil
	}
	offset := 0
	for line := range strings.SplitAfterSeq(text, "\n") {
		trimmed := strings.TrimSpace(line)
		if diagram.MatchString(line) {
			return nil, errors.New("请把字符图改为窄列 Markdown 表格或交互图卡")
		}
		if fence == "" && strings.HasPrefix(trimmed, "#") && offset > block {
			if err := flush(offset); err != nil {
				return nil, err
			}
		}
		offset += len(line)
		if fence == "" && trimmed == "" {
			h += 12
			if err := flush(offset); err != nil {
				return nil, err
			}
			continue
		}
		w := readingWidth(face, strings.TrimRight(line, "\r\n"))
		switch {
		case fence != "":
			if w > 700 {
				return nil, errors.New("代码或公式超过纸宽，请分行")
			}
			if trimmed == fence {
				fence = ""
			}
			h += 26
		case strings.HasPrefix(trimmed, "\x60\x60\x60"), strings.HasPrefix(trimmed, "~~~"):
			fence = trimmed[:len(trimmed)-len(strings.TrimLeft(trimmed, trimmed[:1]))]
			h += 32
		case trimmed == "$$":
			fence = "$$"
			h += 32
		case strings.HasPrefix(trimmed, "#"):
			h += 18 + 38*max(1, int(math.Ceil(w/480)))
		case strings.HasPrefix(trimmed, "|"):
			h += 14 + 26*max(1, int(math.Ceil(w/555)))
		default:
			h += 28 * max(1, int(math.Ceil(w/690)))
		}
	}
	if fence != "" {
		return nil, errors.New("请补齐代码或公式的结束标记")
	}
	if err := flush(len(text)); err != nil {
		return nil, err
	}
	parts = append(parts, handoutPart{text[start:], used})
	return parts, nil
}

// LayoutHandout runs before source resolution so each continuation gets
// its own verified evidence. Stable IDs also make retried requests identical.
func LayoutHandout(ops []DeskOperation) ([]DeskOperation, error) {
	face, err := opentype.NewFace(readingFont(), &opentype.FaceOptions{Size: 16, DPI: 72})
	if err != nil {
		return nil, err
	}
	defer face.Close()
	var out, edges []DeskOperation
	for _, op := range ops {
		if op.Op == "connect" {
			edges = append(edges, op)
			continue
		}
		if (op.Op != "add" && op.Op != "add_widget_card") || len(op.SourceTokens) == 0 {
			return nil, errors.New("讲义只可新增有本轮出处的文字卡、图卡和连线")
		}
		hint := LayoutHint{Mode: "flow"}
		if op.Layout != nil {
			hint.Origin, hint.Anchor, hint.Side, hint.Section = op.Layout.Origin, op.Layout.Anchor, op.Layout.Side, op.Layout.Section
		}
		op.Layout = &hint
		if op.Op == "add_widget_card" {
			out = append(out, op)
			continue
		}
		if len(op.Text) > 64000 || strings.TrimSpace(op.Text) == "" {
			return nil, errors.New("请按章节分批提交讲义")
		}
		parts, err := handoutParts(face, op.Text)
		if err != nil {
			return nil, err
		}
		prev := op.ID
		for i, part := range parts {
			card := op
			w, h := 760.0, float64(max(320, part.height+72))
			card.Format, card.Text, card.RequestedWidth, card.RequestedHeight = "markdown", part.text, &w, &h
			if i > 0 {
				key := sha256.Sum256([]byte(fmt.Sprintf("%s/%d", op.ID, i)))
				card.ID = fmt.Sprintf("part-%x", key[:12])
				card.Title = fmt.Sprintf("%s (%d/%d)", op.Title, i+1, len(parts))
				edges = append(edges, DeskOperation{Op: "connect", ID: fmt.Sprintf("next-%x", key[:12]), From: prev, To: card.ID, FromEdge: "right", ToEdge: "left"})
				prev = card.ID
			}
			out = append(out, card)
		}
	}
	if len(out)+len(edges) > 80 {
		return nil, errors.New("拆分后超过 80 项，请分批审核")
	}
	return append(out, edges...), nil
}
